import Foundation

/// テスト10(本番のカメラ係の試作): カメラを探してつなぎ、切れたら自動でつなぎ直し続ける。
///  - 探す方法は外から渡す(アプリでは TetherHandshake、自動テストでは「すぐ見つかった」ことにする)。
///  - 切れたら、1・2・4・8・15秒…と間をあけて、探すところからやり直す。
///  - つなぎ直したら、切れる前に覚えていた写真の番号と比べて、切れている間に撮った写真も受け取る。
///  - 同じ写真(ファイル名と撮影日時が同じ)は、二度受け取らない。
/// UIKit を使わない(クラウドの Mac の自動テストでも動かすため)。
final class CameraKeeper: @unchecked Sendable {
    enum Phase: Equatable {
        case stopped
        case searching
        case connecting
        case connected
        case waitingRetry(seconds: Double)
        /// カメラの電源が切られた(電源オフの合図)。しばらく待ってから、また探し始める
        case cameraOff
    }

    struct Options {
        var guid: [UInt8]
        var friendlyName = "iPad mini"
        var pollSeconds = 2.0
        var pollTimeout: TimeInterval = 5
        var maxBackoff = 15.0
        /// テスト11: 富士の「変わったこと」(0xD212)も読む
        var readFujiChanges = false
        /// テスト11: 定期確認の返事と時間をくわしく記録する
        var tracePolls = false
        /// true: 切れても、つなぎ直さない(テスト11で、電源を切ったあとに探し続けないため)
        var noReconnect = false
        /// true: 「使用中(0x2019)」の返事を電源オフの合図とみなし、自分から会話を終える(本番アプリ)
        var powerOffOnBusy = false
        /// 0.20.5 の試し: 写真の一覧は、0xD212 に変化が出たときだけ読む
        var listOnlyOnChange = false
        /// 0.21.1 の試し: 受け取ったら、カメラに「受け取り済み」を伝える
        var freeAfterReceive = true
        /// 0.21.2 の試し: SD カードへの記録(0 = 触らない、1 = RAW+JPEG)
        var cardRecord = 0
        var previewThumb = false
        /// 0.21.4: ライブビュー(1024×768)を使えるようにする
        var liveView = false
        /// 電源オフの合図のあと、探すのを休む秒数(すぐ探すと、カメラが電源を落とせないため。テスト10・11で確かめた)
        var quietAfterPowerOff: Double = 20
    }

    /// 探し始める。見つかったら found(住所, ポート)、あきらめたら gaveUp() を呼んでもらう。
    var discover: (_ found: @escaping @Sendable (String, UInt16) -> Void, _ gaveUp: @escaping @Sendable () -> Void) -> Void = { _, _ in }
    /// 探すのをやめる
    var stopDiscovery: () -> Void = {}

    var onLog: @Sendable (String) -> Void = { _ in }
    var onImage: @Sendable (Data, String) -> Void = { _, _ in }
    var onPreview: @Sendable (Data) -> Void = { _ in }
    var onPhase: @Sendable (Phase) -> Void = { _ in }
    var onLiveFrame: @Sendable (Data) -> Void = { _ in }
    var onLiveStats: @Sendable (Double, Int, Double) -> Void = { _, _, _ in }
    var onLiveStopped: @Sendable () -> Void = {}
    var onCameraOrientation: @Sendable (UInt16) -> Void = { _ in }
    var onHalfPress: @Sendable () -> Void = {}
    var onShutterSeen: @Sendable () -> Void = {}
    var onTransferFailed: @Sendable (String) -> Void = { _ in }
    private var halfWatch = false
    private var liveOn = false
    private var liveHigh = true
    private var liveArmed = false

    /// ライブビューを流すか・画質(true=高)・設定でオンか。つなぎ直したあとも覚えておく
    func setLive(_ on: Bool, high: Bool, armed: Bool) {
        queue.async {
            self.liveOn = on; self.liveHigh = high; self.liveArmed = armed
            self.session?.setLive(on, high: high, armed: armed)
        }
    }

    /// 写真の画面で、半押しを見張る(PTPSession.setHalfWatch)
    func setHalfWatch(_ on: Bool) {
        queue.async {
            self.halfWatch = on
            self.session?.setHalfWatch(on)
        }
    }

    let options: Options
    private let queue = DispatchQueue(label: "CameraKeeper")
    private var running = false
    private var generation = 0
    private var session: PTPSession?
    private var phase: Phase = .stopped
    private var lastHandles: Set<UInt32>?
    private var receivedKeys = Set<String>()
    private var failures = 0
    private var connectedAt: Date?
    private var startedAt = Date()
    private var retryWork: DispatchWorkItem?

    // 記録用の数
    private(set) var connectCount = 0
    private(set) var dropCount = 0
    private(set) var longestSeconds: Double = 0
    private(set) var receivedCount = 0

    init(options: Options) { self.options = options }

    private func log(_ text: String) {
        let t = Date().timeIntervalSince(startedAt)
        onLog(String(format: "[%.0f秒] 【見張り】", t) + text)
    }

    private func setPhase(_ p: Phase) {
        phase = p
        onPhase(p)
    }

    func start() {
        queue.async { [self] in
            guard !running else { return }
            running = true
            startedAt = Date()
            failures = 0
            log("始めます。カメラを探します")
            beginSearch()
        }
    }

    /// graceful が true なら、カメラに「会話を終えます」(CloseSession)を送ってから切る
    func stop(graceful: Bool = false) {
        queue.async { [self] in
            guard running else { return }
            running = false
            generation += 1
            retryWork?.cancel(); retryWork = nil
            stopDiscovery()
            let s = session
            session = nil
            if graceful { s?.closeGracefully() } else { s?.stop() }
            setPhase(.stopped)
            log("止めました。" + summaryText())
        }
    }

    /// アプリが前に戻ってきたときなど: 待ち時間の途中なら、すぐにやり直す
    func nudge() {
        queue.async { [self] in
            guard running, case .waitingRetry = phase else { return }
            retryWork?.cancel(); retryWork = nil
            log("待ち時間を飛ばして、すぐにやり直します")
            beginSearch()
        }
    }

    func summaryText() -> String {
        String(format: "つながった回数 %d、切れた回数 %d、いちばん長く続いた時間 %.0f 秒、受け取った写真 %d 枚",
               connectCount, dropCount, longestSeconds, receivedCount)
    }

    // MARK: - ここから下は queue の上で動く

    private func beginSearch() {
        guard running else { return }
        generation += 1
        let gen = generation
        setPhase(.searching)
        stopDiscovery()
        discover({ [weak self] host, port in
            self?.queue.async { self?.found(host: host, port: port, gen: gen) }
        }, { [weak self] in
            self?.queue.async { self?.searchGaveUp(gen: gen) }
        })
    }

    private func searchGaveUp(gen: Int) {
        guard running, gen == generation, phase == .searching else { return }
        log("カメラが見つかりませんでした")
        scheduleRetry()
    }

    private func found(host: String, port: UInt16, gen: Int) {
        guard running, gen == generation else { return }
        if session != nil {
            // つながっている間に、カメラがもう一度名乗った(待ち受けを閉じていないので届く)
            log("カメラがもう一度名乗りました(\(host):\(port))。いまの接続はそのまま使います")
            return
        }
        guard phase == .searching else { return }
        setPhase(.connecting)
        log("カメラが見つかりました(\(host):\(port))。会話を始めます")
        var cfg = PTPSession.Config(host: host, port: port, guid: options.guid, friendlyName: options.friendlyName,
                                    pollSeconds: options.pollSeconds)
        cfg.liveProbe = false
        cfg.readFujiChanges = options.readFujiChanges
        cfg.tracePolls = options.tracePolls
        cfg.powerOffOnBusy = options.powerOffOnBusy
        cfg.listOnlyOnChange = options.listOnlyOnChange
        cfg.freeAfterReceive = options.freeAfterReceive
        cfg.cardRecord = options.cardRecord
        cfg.previewThumb = options.previewThumb
        cfg.liveView = options.liveView
        cfg.maxFujiChangeLogs = 400
        cfg.previousHandles = lastHandles
        cfg.pollTimeout = options.pollTimeout
        let s = PTPSession(config: cfg)
        s.onLog = { [weak self] line in self?.onLog(line) }
        s.alreadyReceived = { [weak self] key in
            guard let self = self else { return false }
            return self.queue.sync { self.receivedKeys.contains(key) }
        }
        s.onReceivedKey = { [weak self] key in
            guard let self = self else { return }
            self.queue.sync { _ = self.receivedKeys.insert(key) }
        }
        s.onHandles = { [weak self] hs in
            guard let self = self else { return }
            self.queue.async { if gen == self.generation { self.lastHandles = hs } }
        }
        s.onLiveFrame = { [weak self] data in self?.onLiveFrame(data) }
        s.onLiveStats = { [weak self] f, k, m in self?.onLiveStats(f, k, m) }
        s.onLiveStopped = { [weak self] in self?.onLiveStopped() }
        s.onCameraOrientation = { [weak self] v in self?.onCameraOrientation(v) }
        s.onHalfPress = { [weak self] in self?.onHalfPress() }
        s.onShutterSeen = { [weak self] in self?.onShutterSeen() }
        s.onTransferFailed = { [weak self] why in self?.onTransferFailed(why) }
        s.setHalfWatch(halfWatch)
        s.setLive(liveOn, high: liveHigh, armed: liveArmed)
        s.onPreview = { [weak self] data in
            self?.onPreview(data)
        }
        s.onImage = { [weak self] data, note in
            guard let self = self else { return }
            self.queue.async { self.receivedCount += 1 }
            self.onImage(data, note)
        }
        s.onConnected = { [weak self] in
            guard let self = self else { return }
            self.queue.async {
                guard gen == self.generation else { return }
                self.connectCount += 1
                self.failures = 0
                self.connectedAt = Date()
                self.setPhase(.connected)
                self.log("つながりました(\(self.connectCount)回目)")
            }
        }
        s.onFinished = { [weak self, weak s] in
            guard let self = self else { return }
            let off = s?.endedByPowerOff ?? false
            self.queue.async { self.sessionEnded(gen: gen, powerOff: off) }
        }
        session = s
        s.start()
    }

    private func sessionEnded(gen: Int, powerOff: Bool = false) {
        guard gen == generation else { return }
        session = nil
        guard running else { return }
        if let at = connectedAt {
            let secs = Date().timeIntervalSince(at)
            longestSeconds = max(longestSeconds, secs)
            dropCount += 1
            log(String(format: "接続が切れました(つながっていた時間 %.0f 秒)。", secs) + summaryText())
        } else {
            log("会話を始められませんでした")
        }
        connectedAt = nil
        if powerOff && !options.noReconnect {
            stopDiscovery()
            failures = 0
            setPhase(.cameraOff)
            log(String(format: "カメラの電源が切られました。%.0f 秒休んでから、また探し始めます(カメラの電源を入れると、自動でつながります)", options.quietAfterPowerOff))
            let w = DispatchWorkItem { [weak self] in
                guard let self = self, self.running, gen == self.generation else { return }
                self.retryWork = nil
                self.beginSearch()
            }
            retryWork = w
            queue.asyncAfter(deadline: .now() + options.quietAfterPowerOff, execute: w)
            return
        }
        if options.noReconnect {
            log("この試しでは、つなぎ直しません")
            running = false
            stopDiscovery()
            setPhase(.stopped)
            log("止めました。" + summaryText())
            return
        }
        scheduleRetry()
    }

    private func scheduleRetry() {
        guard running else { return }
        stopDiscovery()
        failures += 1
        let wait = min(pow(2.0, Double(failures - 1)), options.maxBackoff)
        setPhase(.waitingRetry(seconds: wait))
        log(String(format: "%.0f 秒待ってから、探すところからやり直します", wait))
        let gen = generation
        let w = DispatchWorkItem { [weak self] in
            guard let self = self, self.running, gen == self.generation else { return }
            self.retryWork = nil
            self.beginSearch()
        }
        retryWork = w
        queue.asyncAfter(deadline: .now() + wait, execute: w)
    }
}
