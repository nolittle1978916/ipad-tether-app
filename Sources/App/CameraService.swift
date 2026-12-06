import SwiftUI
import UIKit
import ImageIO

/// 本番アプリのカメラ係。テスト10で確かめた「つなぎっぱなし・切れたら自動でつなぎ直す」を使う。
/// 届いた写真は onPhoto で渡す。記録は「点検」で写せるように、最後の 3000 行だけ持つ。
final class CameraService: ObservableObject, @unchecked Sendable {
    enum State: Equatable {
        case off
        case searching
        case connecting
        case connected
        case retrying(Double)
        case cameraOff

        var text: String {
            switch self {
            case .off: return "カメラとつないでいません"
            case .searching: return "カメラを探しています"
            case .connecting: return "カメラと挨拶しています"
            case .connected: return "カメラとつながっています"
            case .retrying(let s): return String(format: "切れました。%.0f 秒後につなぎ直します", s)
            case .cameraOff: return "カメラの電源が切れました"
            }
        }

        /// 右の細い列に出す短い言い方(案A)
        var shortText: String {
            switch self {
            case .off: return "つないでいません"
            case .searching: return "探しています"
            case .connecting: return "挨拶しています"
            case .connected: return "つながっています"
            case .retrying: return "つなぎ直し中"
            case .cameraOff: return "電源オフ"
            }
        }

        var color: Color {
            switch self {
            case .off: return .gray
            case .searching, .connecting: return .yellow
            case .connected: return .green
            case .retrying: return .orange
            case .cameraOff: return .gray
            }
        }
    }

    @Published private(set) var state: State = .off
    @Published private(set) var isOn = false
    @Published private(set) var lines: [String] = []
    /// iPad の Wi-Fi の住所が 192.0.0.x(iPhone のテザリングで、IPv4 がもらえていない)
    @Published private(set) var needsManualIP = false
    @Published private(set) var ipText = ""
    /// ライブビューの最新の1コマ(0.21.4)。止まっているときは nil
    @Published private(set) var liveImage: CGImage?
    /// ライブビューの様子(例「26.1 枚/秒・160 KB・38 ms」)
    @Published private(set) var liveStatsText = ""
    /// ライブビューの映像を、まっすぐ(上が上)にするために回す角度(0 / 90 / -90 度、時計回りが +)。
    /// カメラを縦に構えたとき(0xD236 が 2 か 4)だけ 0 以外(12/6 NOLI さん「縦に撮ったら上を上に」)
    @Published private(set) var liveTurn = 0
    private var camOrient: UInt16 = 1

    /// 0xD236 の値 → 回す角度。写真の向き(EXIF)と見比べて覚えた値があればそれを使う。
    /// 覚える前の決め方(推測): シャッター(右手側)を上にすると、映像の右が空になるので左へ 90 度回す
    static func turnAngle(for v: UInt16) -> Int {
        guard v == 2 || v == 4 else { return 0 }
        if let a = UserDefaults.standard.object(forKey: "liveTurn\(v)") as? Int, a == 90 || a == -90 { return a }
        return v == 2 ? -90 : 90
    }

    private func setCamOrient(_ v: UInt16) {
        camOrient = v
        liveTurn = CameraService.turnAngle(for: v)
    }

    /// 縦に構えて撮った写真が届いたら、写真に書かれた向き(EXIF 6=右へ90度、8=左へ90度回すとまっすぐ)で、回す向きを覚え直す
    private func learnTurn(from jpeg: Data) {
        guard camOrient == 2 || camOrient == 4,
              let src = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let o = props[kCGImagePropertyOrientation] as? Int, o == 6 || o == 8 else { return }
        let a = o == 6 ? 90 : -90
        let other: UInt16 = camOrient == 2 ? 4 : 2
        if CameraService.turnAngle(for: camOrient) != a { add("【ライブビュー】縦に構えたときの回す向きを、写真の向きに合わせて直しました") }
        UserDefaults.standard.set(a, forKey: "liveTurn\(camOrient)")
        UserDefaults.standard.set(-a, forKey: "liveTurn\(other)")
        liveTurn = a
    }
    private let liveDecode = DispatchQueue(label: "liveDecode", qos: .userInteractive)
    private let liveLock = NSLock()
    private var liveBusy = false
    private var liveShown = false
    private var liveWant = false
    private var liveWantHigh = true
    private var liveArmed = true

    /// 画面がライブビューを出したいか(撮影待ちの画面にいるときだけ true)。armed は設定の「ライブビューを出す」
    /// watch: 写真の画面で半押しを見張る(映像は出さずに裏で流し続け、0xD224 を読む。12/6 NOLI さん「半押し2回でライブへ」)
    func setLive(_ on: Bool, high: Bool, armed: Bool, watch: Bool = false) {
        guard on != liveWant || high != liveWantHigh || armed != liveArmed || watch != halfWatch else { return }
        liveWant = on; liveWantHigh = high; liveArmed = armed; halfWatch = watch
        liveLock.lock(); liveShown = on; liveLock.unlock()
        if !on { liveImage = nil }
        keeper?.setHalfWatch(watch)
        keeper?.setLive(on || watch, high: high, armed: armed)
    }
    private var halfWatch = false
    /// カメラのシャッター半押しを感じたとき(メインスレッドで呼ぶ)
    var onHalfPress: () -> Void = {}
    /// 撮影(全押し・映像の停止)を感じたとき(メインスレッドで呼ぶ)
    var onShutterSeen: () -> Void = {}
    /// 写真を何度試しても受け取れなかったとき(メインスレッドで呼ぶ)
    var onTransferFailed: (String) -> Void = { _ in }

    /// 届いた JPEG を裏で絵にする。前の1コマをまだ絵にしている途中なら、この1コマは飛ばす(遅れをためないため)
    private func takeLiveFrame(_ data: Data) {
        liveLock.lock()
        if liveBusy || !liveShown { liveLock.unlock(); return }
        liveBusy = true
        liveLock.unlock()
        liveDecode.async { [weak self] in
            guard let self = self else { return }
            var img: CGImage?
            if let src = CGImageSourceCreateWithData(data as CFData, nil) {
                img = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            }
            // X-H2 の 1024×768 は、上下に黒い帯があり、絵は真ん中の 3:2(約 1024×680)。帯を切って、絵を大きく出す(PC での解析)
            if let full = img, full.width * 3 == full.height * 4 {
                let h = full.width * 2 / 3
                img = full.cropping(to: CGRect(x: 0, y: (full.height - h) / 2, width: full.width, height: h)) ?? full
            }
            DispatchQueue.main.async {
                self.liveLock.lock(); self.liveBusy = false; let shown = self.liveShown; self.liveLock.unlock()
                // 切れたあとに遅れて届いた絵は出さない(古いライブの絵が戻らないように)
                if shown, self.state == .connected, let img = img { self.liveImage = img }
            }
        }
    }

    #if DEBUG
    /// 画面の写し(クラウドの iPad で画面を確かめる)専用: 状態だけを決める
    func debugSet(state: State, on: Bool) { self.state = state; self.isOn = on }
    func debugSetLive(_ img: CGImage, turn: Int = 0) { liveImage = img; liveTurn = turn; liveStatsText = "26.0 枚/秒・160 KB・38 ms" }
    #endif

    /// 写真が届いたとき(メインスレッドで呼ぶ)
    var onPhoto: (Data) -> Void = { _ in }
    /// 大きい写真が届く前の、小さな見本の絵
    var onPreview: (Data) -> Void = { _ in }

    private var keeper: CameraKeeper?
    private var handshake: TetherHandshake?
    private var hostHint = ""
    private var ipTimer: Timer?

    // テスト7〜11と同じ、このアプリ専用の識別番号(16バイト)
    private static let guid: [UInt8] = [0x69, 0x50, 0x61, 0x64, 0x4D, 0x69, 0x6E, 0x69, 0x54, 0x65, 0x74, 0x68, 0x65, 0x72, 0x00, 0x01]

    private func add(_ line: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.lines.append(line)
            if self.lines.count > 3000 { self.lines.removeFirst(self.lines.count - 3000) }
        }
    }

    func note(_ text: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        add("[\(f.string(from: Date()))] " + text)
    }

    func start() {
        guard !isOn else { return }
        isOn = true
        note("カメラ係を始めます(版 \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")(\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?")))")
        Task { @MainActor in ScreenAwake.hold("camera") }
        checkIP()
        ipTimer?.invalidate()
        ipTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.checkIP() }

        var opts = CameraKeeper.Options(guid: CameraService.guid)
        // テスト11で確かめた電源オフの合図(0xD212 の「使用中」)を見るため、0xD212 も読む
        opts.readFujiChanges = true
        opts.powerOffOnBusy = true
        // 0.21.3(38): 試しの切りかえ2つは設定からなくし、いつもオン(NOLI さん「運用上不要な設定項目は消していい」)
        opts.listOnlyOnChange = true
        opts.freeAfterReceive = true
        note("写真の一覧はカメラの変化があったときだけ読み、受け取ったらカメラに「受け取り済み」を伝えます")
        opts.cardRecord = (UserDefaults.standard.object(forKey: "cardRecordRawJpeg") as? Bool ?? false) ? 1 : 0
        note(opts.cardRecord == 1 ? "【試し】つないだら、カメラに「SDカードにも RAW+JPEG を記録」を頼みます" : "SDカードへの記録の設定は、カメラのまま触りません(読んで記録に書くだけ)")
        // 0.21.2(31): 撮ってから表示までを早くする。カメラの様子を見に行く間隔を 2 秒→0.5 秒に
        opts.pollSeconds = 0.5
        opts.previewThumb = UserDefaults.standard.object(forKey: "previewThumb") as? Bool ?? true
        note(opts.previewThumb ? "写真が届く前に、カメラの小さな見本の絵を先に出します" : "小さな見本の絵は出しません(設定でオフ)")
        opts.tracePolls = true   // 0.20.5: 返事が遅い・普通でないときだけ記録(電源が落ちない件の調べもの)
        opts.liveView = true
        let k = CameraKeeper(options: opts)
        k.onLiveFrame = { [weak self] d in self?.takeLiveFrame(d) }
        k.onLiveStats = { [weak self] f, kb, ms in
            DispatchQueue.main.async { self?.liveStatsText = String(format: "%.1f 枚/秒・%d KB・%.0f ms", f, kb, ms) }
        }
        k.onLiveStopped = { [weak self] in DispatchQueue.main.async { self?.liveImage = nil } }
        k.onCameraOrientation = { [weak self] v in DispatchQueue.main.async { self?.setCamOrient(v) } }
        k.onHalfPress = { [weak self] in DispatchQueue.main.async { self?.onHalfPress() } }
        k.onShutterSeen = { [weak self] in DispatchQueue.main.async { self?.onShutterSeen() } }
        k.onTransferFailed = { [weak self] why in DispatchQueue.main.async { self?.onTransferFailed(why) } }
        k.setHalfWatch(halfWatch)
        k.setLive(liveWant || halfWatch, high: liveWantHigh, armed: liveArmed)
        k.discover = { [weak self] found, gaveUp in
            DispatchQueue.main.async {
                guard let self = self, self.isOn else { return }
                let hs = TetherHandshake()
                hs.keepListening = true
                hs.giveUpSeconds = 60
                hs.logSink = { [weak self] line in self?.add("(出会い) " + line) }
                hs.onCameraAnnounced = { [weak self] host, port in
                    DispatchQueue.main.async { self?.hostHint = host }
                    found(host, port)
                }
                hs.onFinished = { gaveUp() }
                self.handshake = hs
                hs.start(cameraHost: self.hostHint)
            }
        }
        k.stopDiscovery = { [weak self] in
            DispatchQueue.main.async {
                self?.handshake?.stop()
                self?.handshake = nil
            }
        }
        k.onLog = { [weak self] line in self?.add(line) }
        k.onPhase = { [weak self] phase in
            DispatchQueue.main.async {
                guard let self = self else { return }
                // 12/6 点検: つながりが切れたら、止まったライブの絵を「ライブ」のまま残さない
                if case .connected = phase {} else { self.liveImage = nil }
                switch phase {
                case .stopped: self.state = .off
                case .searching: self.state = .searching
                case .connecting: self.state = .connecting
                case .connected: self.state = .connected
                case .waitingRetry(let s): self.state = .retrying(s)
                case .cameraOff: self.state = .cameraOff
                }
            }
        }
        k.onPreview = { [weak self] data in
            DispatchQueue.main.async { self?.onPreview(data) }
        }
        k.onImage = { [weak self] data, note in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.add("写真を受け取りました: " + note)
                self.learnTurn(from: data)
                self.onPhoto(data)
            }
        }
        keeper = k
        k.start()
    }

    /// カメラとの接続を切る。カメラに「会話を終えます」を送ってから切る(テスト11で効き目を確かめる)
    /// 設定を変えたあとの、つなぎ直しの予定(「接続を切る」を押したら取り消す)
    private var pendingRestart: DispatchWorkItem?

    func stop() {
        pendingRestart?.cancel()
        pendingRestart = nil
        guard isOn else { return }
        isOn = false
        note("カメラとの接続を切ります(会話を終えると伝えてから切ります)")
        keeper?.stop(graceful: true)
        keeper = nil
        liveImage = nil
        state = .off
        ipTimer?.invalidate()
        ipTimer = nil
        Task { @MainActor in ScreenAwake.release("camera") }
    }

    /// アプリが前に戻ってきたとき
    func nudge() {
        keeper?.nudge()
        checkIP()
    }

    /// 設定のスイッチを切りかえたとき: つないでいれば、自分でつなぎ直して新しい設定を使う
    /// (0.21.2(30)。NOLI さんがスイッチだけ入れて、つなぎ直しが要ることに気づけなかったため)
    func restartForSettings(_ what: String) {
        guard isOn else {
            note("設定を変えました(\(what))。次につなぐときから使います")
            return
        }
        // カメラの電源が切られた直後(20秒休んでいる間)は、すぐ探すとカメラの電源が落ちなくなるので、20秒待ってからつなぐ
        let wait: Double = state == .cameraOff ? 20 : 1.5
        note(String(format: "設定を変えました(%@)。新しい設定で、%.0f 秒後にカメラとつなぎ直します", what, wait))
        stop()
        let item = DispatchWorkItem { [weak self] in
            self?.pendingRestart = nil
            self?.start()
        }
        pendingRestart = item
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: item)
    }

    func copyLog() {
        UIPasteboard.general.string = lines.joined(separator: "\n")
    }

    private func checkIP() {
        if let (ip, _) = NetworkScanner.localIPv4() {
            let t = NetworkScanner.text(ip)
            ipText = t
            needsManualIP = t.hasPrefix("192.0.0.")
        } else {
            ipText = ""
            needsManualIP = false
        }
    }
}
