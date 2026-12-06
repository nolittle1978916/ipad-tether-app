import Foundation
import Network

// カメラとの「会話」(PTP/IP)を行う部品。
// この版は「読むだけ」: カメラの設定を変える命令(SetDevicePropValue など)や、撮影の命令は送らない。

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    func fire() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if fired { return false }
        fired = true
        return true
    }
}

private final class WorkBox: @unchecked Sendable {
    var item: DispatchWorkItem?
}

/// 1本の TCP 接続の上で、PTP/IP のパケットを1つずつ送り・受け取る。
final class PTPLink: @unchecked Sendable {
    let label: String
    private let conn: NWConnection
    private let queue: DispatchQueue
    private var stream = PTPIPStream()

    init(label: String, host: String, port: UInt16, queue: DispatchQueue) {
        self.label = label
        self.queue = queue
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let params = NWParameters(tls: nil, tcp: tcp)
        conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? 15740, using: params)
    }

    func start(timeout: TimeInterval) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let once = OnceFlag()
            conn.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if once.fire() { cont.resume() }
                case .failed(let e):
                    if once.fire() { cont.resume(throwing: PTPError.connect("\(e)")) }
                case .waiting(let e):
                    if case .posix(let code) = e, code == .ECONNREFUSED {
                        if once.fire() {
                            self?.conn.cancel()
                            cont.resume(throwing: PTPError.connect("拒否されました(入口が閉じています)"))
                        }
                    }
                case .cancelled:
                    if once.fire() { cont.resume(throwing: PTPError.closed(self?.label ?? "")) }
                default:
                    break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                if once.fire() {
                    self?.conn.cancel()
                    cont.resume(throwing: PTPError.timeout("\(self?.label ?? "")への接続"))
                }
            }
        }
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            conn.send(content: data, completion: .contentProcessed({ error in
                if let error = error {
                    cont.resume(throwing: PTPError.closed("送信に失敗: \(error)"))
                } else {
                    cont.resume()
                }
            }))
        }
    }

    /// 次の1パケットを受け取る。timeout が nil なら、いつまでも待つ。
    /// 時間切れのときは、この接続を閉じる。
    func nextPacket(timeout: TimeInterval?) async throws -> PTPIPPacket {
        while true {
            if let p = try stream.nextPacket() { return p }
            let chunk = try await receiveChunk(timeout: timeout)
            stream.append(chunk)
        }
    }

    /// PTP/IP のパケットとしては読まず、届いたバイトをそのまま受け取る(ライブビューの映像の入口用)。
    /// 時間切れのときは、この接続を閉じる。
    func receiveRaw(timeout: TimeInterval?) async throws -> [UInt8] {
        try await receiveChunk(timeout: timeout)
    }

    private func receiveChunk(timeout: TimeInterval?) async throws -> [UInt8] {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[UInt8], Error>) in
            let once = OnceFlag()
            let box = WorkBox()
            if let t = timeout {
                let w = DispatchWorkItem { [weak self] in
                    if once.fire() {
                        self?.conn.cancel()
                        cont.resume(throwing: PTPError.timeout("\(self?.label ?? "")からの返事"))
                    }
                }
                box.item = w
                queue.asyncAfter(deadline: .now() + t, execute: w)
            }
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
                box.item?.cancel()
                guard once.fire() else { return }
                if let error = error {
                    cont.resume(throwing: PTPError.closed("\(self?.label ?? ""): \(error)"))
                } else if let data = data, !data.isEmpty {
                    cont.resume(returning: [UInt8](data))
                } else if isComplete {
                    cont.resume(throwing: PTPError.closed("\(self?.label ?? ""): 相手が閉じました"))
                } else {
                    cont.resume(returning: [])
                }
            }
        }
    }

    func cancel() { conn.cancel() }
}

/// カメラとの1回の「会話」。
///  1. 会話用の入口につなぐ(Init_Command)。
///  2. 通知用の入口につなぐ(Init_Event)。
///  3. セッションを開く(OpenSession)。
///  4. カメラの情報を読む(GetDeviceInfo)。ライブビューの手がかりも探す。
///  5. 撮影を待つ。通知(ObjectAdded など)がきたら、または定期的な確認で新しい写真が見つかったら、JPEG を受け取る。
final class PTPSession: @unchecked Sendable {
    nonisolated(unsafe) static var propertyListLogged = false
    struct Config {
        var host: String
        var port: UInt16 = 15740
        var guid: [UInt8]
        var friendlyName: String = "iPad mini"
        var pollSeconds: Double = 2.0
        /// true: 富士式の挨拶・セッション番号1から・通知用の入口は使わない(libfuji の無線テザーの手順)。
        var fujiStyle: Bool = true
        /// ライブビューの「通知の入口」と「映像の入口」の番号(富士の資料どおり。試験用に変えられる)
        var eventPort: UInt16 = 55741
        var videoPort: UInt16 = 55742
        /// true: 会話のあと、ライブビューを試す(テスト8)。ここで使う命令は、OpenCapture を開く・閉じる・読むだけ。
        var liveProbe: Bool = true
        /// true: 撮影待ちの間、富士の「変わったこと」の一覧(0xD212)も読む(テスト7・8の調べもの用)。テスト10では読まない。
        var readFujiChanges: Bool = true
        /// つなぎ直しのとき: 切れる前に覚えていた写真の番号の一覧。nil なら初めての接続(カードにある写真は受け取らない)。
        /// 一覧があるときは、そこに無い番号を「切れている間に撮った写真」として受け取る。
        var previousHandles: Set<UInt32>? = nil
        /// つなぎ直しのときに、さかのぼって調べる写真の数の上限(カードの写真が多いときに時間がかからないように)
        var maxCatchUp: Int = 20
        /// 写真の一覧を読む命令の返事を待つ秒数(これを過ぎたら、切れたとみなす)
        var pollTimeout: TimeInterval = 5
        /// true: 定期確認の返事のコードと、かかった時間をくわしく記録する(テスト11: 電源を切るときの合図を調べる)
        var tracePolls: Bool = false
        /// 0xD212(変わったこと)を記録する上限の行数
        var maxFujiChangeLogs: Int = 120
        /// true: 0xD212 や写真の一覧の読み取りに「使用中(0x2019)」が返ったら、カメラの電源が切られたとみなし、
        /// 自分から「会話を終えます」(CloseSession)を送って切る(テスト11で、電源スイッチを切った瞬間にこの返事が来ると確かめた)
        var powerOffOnBusy: Bool = false
        /// true: 写真の一覧(0x1007)は、0xD212 に「変わったこと」が出たときだけ読む(0.20.5 の試し)。
        /// 写真を1枚でも受け取ると、電源を切ってもカメラが落ちない件で、毎回の一覧の読み取りがカメラを引き止めているかを確かめるため
        var listOnlyOnChange: Bool = false
        /// true: 写真を受け取ったら、カメラに「受け取り済み」を伝える(DeleteObject 0x100B をその番号に送る、0.21.1 の試し)。
        /// 富士のカメラは受け取った写真を「渡す待ちの列」に抱えたままにし、列が空でないと電源が落ちない、という見当を確かめるため。
        /// 同じ富士の X-H2S(ケーブル)では、列から外しても SD カードの写真は消えなかったという記録がある。無線の X-H2 では未確認
        var freeAfterReceive: Bool = true
        /// 0.21.2 の試し: 無線でつないでいる間も、カメラに SD カードへ記録させる(富士の設定項目 0xD20C「カードへの記録」)。
        /// 0 = 触らない(読んで記録に書くだけ)、1 = RAW+JPEG、2 = RAW だけ、3 = JPEG だけ、4 = 記録しない。
        /// 値の意味は富士の開発キット(XSDK_SetMediaRecord)の資料による。X-H2 の無線で効くかは未確認
        var cardRecord: Int = 0
        /// 大きい写真を受け取る前に、カメラの小さな見本の絵(GetThumb)を先に読んで渡す(0.21.2(31)、表示を早くするため)
        var previewThumb: Bool = false
        /// 0.21.4: 本番のライブビュー(1024×768)を使えるようにする。実際に流すかは setLive で決める
        var liveView: Bool = false
    }

    private enum LoopItem: Sendable {
        case event(UInt16, [UInt32])
        case tick
        case eventClosed
        /// 外から「会話を終える」と頼まれた(CloseSession を送ってから切る)
        case closeRequest
        /// ライブビューの「流す/止める・画質」が変わった
        case liveToggle
        /// ライブビューの次の1コマを取る
        case live
    }

    let config: Config
    var onLog: @Sendable (String) -> Void = { _ in }
    var onImage: @Sendable (Data, String) -> Void = { _, _ in }
    /// 小さな見本の絵(JPEG)。大きい写真が届く前に出す
    var onPreview: @Sendable (Data) -> Void = { _ in }
    /// ライブビューの映像(JPEG 1枚)が届いたとき
    var onLiveFrame: @Sendable (Data) -> Void = { _ in }
    /// ライブビューの様子(1秒あたりの枚数・1コマの大きさ・1コマにかかる時間)。約5秒ごと
    var onLiveStats: @Sendable (_ fps: Double, _ kb: Int, _ ms: Double) -> Void = { _, _, _ in }
    /// ライブビューが止まった(写真の受け取り・設定の切りかえ・失敗など)
    var onLiveStopped: @Sendable () -> Void = {}
    /// カメラの向き(0xD236。1=横、2=縦でシャッターが上、4=縦でシャッターが下。12/6 PC での解析)。変わったときだけ
    var onCameraOrientation: @Sendable (UInt16) -> Void = { _ in }
    /// 写真の画面で、カメラのシャッター半押しを感じたとき(12/6 NOLI さん「半押し2回でライブへ」)。
    /// 撮影後に止まった映像が戻った=1回目、映像中に 0xD224 が 0x0200 になった=2回目以降(PC での試験)
    var onHalfPress: @Sendable () -> Void = {}

    // 本番のライブビュー(0.21.4)。liveWanted/liveHigh は外から(lock)、それ以外は撮影待ちの会話の中だけで使う
    private var liveWanted = false
    private var liveHigh = false
    private var liveOpen = false
    private var liveOpenHigh = false
    private var liveTid: UInt32 = 0
    private var liveFails = 0
    private var liveNextTry = Date.distantPast
    /// 「次の1コマを取る」の繰り返しが動いているか(二重に動かさないため)
    private var liveLoop = false
    private var liveArmed = false
    private var liveStatAt = Date()
    private var liveStatFrames = 0
    private var liveStatBytes = 0
    private var liveStatTime = 0.0
    /// カメラの向きを読みに行く時刻・最後に読んだ値・読めるか(断られたらやめる)
    private var orientNextRead = Date.distantPast
    private var orientLast: UInt16 = 0
    private var orientOK = true
    /// 半押しを見張るか(外から、lock)。見張るときだけ 0xD224 を 0.1 秒おきに読む
    private var halfWatch = false
    private var halfNextRead = Date.distantPast
    private var halfLastOn = false
    private var halfOK = true
    /// 撮影のあとで映像が止まっている(0x2009)
    private var liveStalled = false
    private var halfWasWatching = false
    private var liveOpenedAt = Date.distantPast
    /// 半押しの見張り中に、撮影(全押し 0x0100、または映像の停止)が起きた。数えかけの半押しを取り消す
    var onShutterSeen: @Sendable () -> Void = {}

    /// ライブビューを流すか・画質(true=高)を決める。撮影待ちに入る前でも呼んでよい
    func setLive(_ on: Bool, high: Bool, armed: Bool) {
        lock.lock()
        liveArmed = armed
        let changed = liveWanted != on || liveHigh != high
        liveWanted = on; liveHigh = high
        let c = loopCont
        lock.unlock()
        if changed { c?.yield(.liveToggle) }
    }

    /// 半押しの見張りを入れる・切る(写真の画面にいるあいだだけ入れる)
    func setHalfWatch(_ on: Bool) {
        lock.lock(); halfWatch = on; lock.unlock()
    }
    private var halfWatching: Bool { lock.lock(); defer { lock.unlock() }; return halfWatch }

    private var liveRequest: (on: Bool, high: Bool, armed: Bool) {
        lock.lock(); defer { lock.unlock() }
        return (liveWanted, liveHigh, liveArmed)
    }
    var onFinished: @Sendable () -> Void = {}
    /// セッションが開けて、撮影待ちに入る直前(つながった)
    var onConnected: @Sendable () -> Void = {}
    /// 写真の番号の一覧を読むたびに、その一覧を知らせる(つなぎ直しのときに使う)
    var onHandles: @Sendable (Set<UInt32>) -> Void = { _ in }
    /// 「ファイル名|撮影日時」で、もう受け取った写真かを答える(二重に受け取らないため)
    var alreadyReceived: @Sendable (String) -> Bool = { _ in false }
    /// 受け取った写真の「ファイル名|撮影日時」を知らせる
    var onReceivedKey: @Sendable (String) -> Void = { _ in }
    /// 電源オフの合図で終わったか(onFinished のあとに読む)
    var endedByPowerOff: Bool { lock.lock(); defer { lock.unlock() }; return powerOffSeen }
    private var powerOffSeen = false

    private let queue = DispatchQueue(label: "PTPSession")
    private let lock = NSLock()
    private var task: Task<Void, Never>?
    private var links: [PTPLink] = []
    private var stopped = false
    private var started = Date()
    private var tid: UInt32 = 0
    private var finisher: (@Sendable () -> Void)?
    /// 富士式の会話のあとは、USB と同じ形のコンテナで命令する
    private var usbStyle = false
    /// 受け取りの途中で失敗した写真の番号(つなぎ直したあとに、もう一度受け取るため、一覧の知らせから外す)
    private var failedHandles = Set<UInt32>()
    /// 受け取りに失敗した回数(番号ごと)
    private var failTries: [UInt32: Int] = [:]
    /// 写真を受け取れなかったとき(3回試してもだめだったとき)。画面で知らせる
    var onTransferFailed: @Sendable (String) -> Void = { _ in }

    /// 次に受け取り直してよい時刻(番号ごと)。カメラが記録中などで続けて失敗しないよう、間をあける
    private var failNextTry: [UInt32: Date] = [:]

    /// 受け取りに失敗した写真を覚える(2秒後・5秒後に受け取り直す)。3回目ならあきらめて知らせる
    private func markFailed(_ handle: UInt32, _ why: String) {
        let n = (failTries[handle] ?? 0) + 1
        failTries[handle] = n
        if n >= 3 {
            // あきらめた写真は「受け取り直す」から外し、一覧の知らせに入れる
            // (つなぎ直すたびに受け取り直して、同じ知らせを何度も出さないため)
            failedHandles.remove(handle)
            failNextTry[handle] = nil
            log("写真(番号 \(handle))を3回受け取れませんでした。あきらめます: \(why)")
            onTransferFailed(why)
        } else {
            failedHandles.insert(handle)
            failNextTry[handle] = Date().addingTimeInterval(n == 1 ? 2 : 5)
            log("写真(番号 \(handle))を受け取れませんでした(\(n) 回目)。\(n == 1 ? 2 : 5) 秒後に受け取り直します: \(why)")
        }
    }

    /// 受け取り直す時刻が来た写真があるか
    private var retryDue: Bool {
        let now = Date()
        return failedHandles.contains { (failNextTry[$0] ?? .distantPast) <= now }
    }
    /// 撮影待ちの間だけ使える、待ち行列の入口(会話を終える頼みを入れるため)
    private var loopCont: AsyncStream<LoopItem>.Continuation?

    init(config: Config) { self.config = config }

    func start() {
        lock.lock()
        stopped = false
        started = Date()
        tid = 0
        usbStyle = false
        lock.unlock()
        task = Task { [self] in
            await run()
            onFinished()
        }
    }

    func stop() {
        lock.lock()
        stopped = true
        let l = links
        let f = finisher
        lock.unlock()
        task?.cancel()
        l.forEach { $0.cancel() }
        f?()
    }

    /// カメラに「会話を終えます」(CloseSession)を送ってから切る。撮影待ちに入る前なら、すぐに切る。
    func closeGracefully() {
        lock.lock()
        let c = loopCont
        lock.unlock()
        if let c = c {
            c.yield(.closeRequest)
        } else {
            stop()
        }
    }

    private var isStopped: Bool {
        lock.lock(); defer { lock.unlock() }
        return stopped
    }

    private func log(_ text: String) {
        lock.lock()
        let t = Date().timeIntervalSince(started)
        lock.unlock()
        onLog(String(format: "[%.1f秒] ", t) + text)
    }

    private func register(_ link: PTPLink) {
        lock.lock(); links.append(link); lock.unlock()
    }

    private func setFinisher(_ f: @escaping @Sendable () -> Void) {
        lock.lock(); finisher = f; lock.unlock()
    }

    private func closeAllLinks() {
        lock.lock()
        let l = links
        links = []
        finisher = nil
        lock.unlock()
        l.forEach { $0.cancel() }
    }

    private func currentTid() -> UInt32 {
        lock.lock(); defer { lock.unlock() }
        return tid
    }

    private func nextTid() -> UInt32 {
        lock.lock(); defer { lock.unlock() }
        tid += 1
        return tid
    }

    // MARK: - 1つの「命令と返事」

    private func setTid(_ v: UInt32) {
        lock.lock(); tid = v; lock.unlock()
    }

    private func transact(_ link: PTPLink, op: UInt16, params: [UInt32] = [], timeout: TimeInterval = 10, fixedTid: UInt32? = nil) async throws -> PTPResult {
        let id: UInt32
        if let f = fixedTid { setTid(f); id = f } else { id = nextTid() }
        if usbStyle {
            return try await transactUSB(link, op: op, tid: id, params: params, timeout: timeout)
        }
        try await link.send(PTPIPCodec.cmdRequest(op: op, tid: id, params: params))
        var data: [UInt8] = []
        var expected: UInt64 = 0
        while true {
            let p = try await link.nextPacket(timeout: timeout)
            guard let type = PTPIPType(rawValue: p.type) else {
                throw PTPError.protocolError("知らない種類のパケット(\(p.type))")
            }
            switch type {
            case .startData:
                expected = try PTPIPCodec.parseStartData(p.payload).total
            case .data, .endData:
                data.append(contentsOf: p.payload.dropFirst(4))
            case .cmdResponse:
                let r = try PTPIPCodec.parseCmdResponse(p.payload)
                if expected != 0 && UInt64(data.count) != expected {
                    log("注意: データの大きさが、予告(\(expected)バイト)と違います(\(data.count)バイト)")
                }
                return PTPResult(code: r.code, params: r.params, data: data)
            case .probeRequest:
                try await link.send(PTPIPCodec.probeResponse())
            default:
                log("会話の途中に、想定外のパケット(種類 \(p.type))が来ました: " + PTPNames.hexBytes(p.payload))
            }
        }
    }

    /// USB と同じ形のコンテナでの「命令と返事」。返事は「データ(種類2)」が0個以上、そのあと「返事(種類3)」。
    private func transactUSB(_ link: PTPLink, op: UInt16, tid: UInt32, params: [UInt32], timeout: TimeInterval) async throws -> PTPResult {
        try await link.send(PTPIPCodec.usbCommand(op: op, tid: tid, params: params))
        var data: [UInt8] = []
        while true {
            let p = try await link.nextPacket(timeout: timeout)
            let ctype = UInt16(p.type & 0xFFFF)
            let code = UInt16((p.type >> 16) & 0xFFFF)
            let body = p.payload.count >= 4 ? Array(p.payload.dropFirst(4)) : []
            switch ctype {
            case 2:
                data.append(contentsOf: body)
            case 3:
                var ps: [UInt32] = []
                var i = 0
                while i + 4 <= body.count {
                    ps.append(UInt32(body[i]) | (UInt32(body[i + 1]) << 8) | (UInt32(body[i + 2]) << 16) | (UInt32(body[i + 3]) << 24))
                    i += 4
                }
                return PTPResult(code: code, params: ps, data: data)
            default:
                log("会話の途中に、想定外のコンテナ(種類 \(ctype)、コード \(PTPNames.hex16(code)))が来ました: " + PTPNames.hexBytes(p.payload))
            }
        }
    }

    /// データを送る命令(SetDevicePropValue など)。USB と同じ形のコンテナのときだけ使える。
    private func transactOut(_ link: PTPLink, op: UInt16, params: [UInt32], payload: [UInt8], timeout: TimeInterval = 10) async throws -> PTPResult {
        guard usbStyle else { throw PTPError.protocolError("この接続の形では、データを送る命令に対応していません") }
        let id = nextTid()
        try await link.send(PTPIPCodec.usbCommand(op: op, tid: id, params: params))
        try await link.send(PTPIPCodec.usbData(op: op, tid: id, payload: payload))
        while true {
            let p = try await link.nextPacket(timeout: timeout)
            let ctype = UInt16(p.type & 0xFFFF)
            let code = UInt16((p.type >> 16) & 0xFFFF)
            let body = p.payload.count >= 4 ? Array(p.payload.dropFirst(4)) : []
            if ctype == 3 {
                var ps: [UInt32] = []
                var i = 0
                while i + 4 <= body.count {
                    ps.append(UInt32(body[i]) | (UInt32(body[i + 1]) << 8) | (UInt32(body[i + 2]) << 16) | (UInt32(body[i + 3]) << 24))
                    i += 4
                }
                return PTPResult(code: code, params: ps, data: [])
            }
            log("設定の書き込みの途中に、想定外のコンテナ(種類 \(ctype))が来ました: " + PTPNames.hexBytes(p.payload))
        }
    }

    /// 読めなかった(カメラが断った)ときは nil。通信が切れた・返事がないときは、会話を終えるため投げる
    private func readU16Prop(_ cmd: PTPLink, _ prop: UInt16) async throws -> UInt16? {
        let r = try await transact(cmd, op: 0x1015, params: [UInt32(prop)], timeout: 6)
        guard r.code == 0x2001, r.data.count >= 2 else { return nil }
        return UInt16(r.data[0]) | (UInt16(r.data[1]) << 8)
    }

    /// 通信が切れた・返事がないときは、会話を終えるため投げる(つながっている表示のまま止まらないように)
    private func writeU16Prop(_ cmd: PTPLink, _ prop: UInt16, _ value: UInt16) async throws -> PTPResult? {
        do {
            return try await transactOut(cmd, op: 0x1016, params: [UInt32(prop)], payload: [UInt8(value & 0xFF), UInt8(value >> 8)], timeout: 8)
        } catch {
            log("設定項目 \(PTPNames.hex16(prop)) を書けませんでした: \(error)。会話をやり直します")
            throw error
        }
    }

    static func cardRecordText(_ v: UInt16) -> String {
        switch v {
        case 1: return "1(RAW+JPEG を記録)"
        case 2: return "2(RAW だけ記録)"
        case 3: return "3(JPEG だけ記録)"
        case 4: return "4(記録しない)"
        default: return "\(v)(意味が分かりません)"
        }
    }

    /// 0xD20C(SD カードへの記録)を読み、設定で選ばれていれば書く。
    /// 書けなかったときは、富士の「操作の優先」0xD207 を PC(2)にして もう一度書き、優先は元の値にもどす
    /// (優先を PC のままにすると、カメラ側のダイヤルが効かなくなるおそれがあるため。推測)。
    private func applyCardRecord(_ cmd: PTPLink) async throws {
        let before = try await readU16Prop(cmd, 0xD20C)
        log("【SDカードへの記録】カメラの今の値(0xD20C): " + (before.map { PTPSession.cardRecordText($0) } ?? "読めませんでした"))
        let target = UInt16(clamping: config.cardRecord)
        guard config.cardRecord != 0 else {
            log("【SDカードへの記録】設定は「触らない」なので、読むだけにします")
            return
        }
        if before == target {
            log("【SDカードへの記録】すでに選んだ値です。書きかえません")
            return
        }
        var r = try await writeU16Prop(cmd, 0xD20C, target)
        log("【SDカードへの記録】\(PTPSession.cardRecordText(target)) に書きかえ: 返事 " + (r.map { codeText($0) } ?? "なし"))
        if r?.code != 0x2001 {
            // 優先(0xD207)は、元の値を読めたときだけ変える(元にもどせないと、カメラのダイヤルが効かなくなるおそれ。推測)
            if let prio = try await readU16Prop(cmd, 0xD207) {
                log("【SDカードへの記録】操作の優先(0xD207)の今の値: \(prio)。PC(2)にして、もう一度書きます")
                let pr = try await writeU16Prop(cmd, 0xD207, 2)
                log("【SDカードへの記録】操作の優先を PC に: 返事 " + (pr.map { codeText($0) } ?? "なし"))
                do {
                    r = try await writeU16Prop(cmd, 0xD20C, target)
                    log("【SDカードへの記録】もう一度書きかえ: 返事 " + (r.map { codeText($0) } ?? "なし"))
                } catch {
                    // 通信が切れていたら、もどす命令も届かない。次につないだときに、優先の値を記録に出して分かるようにする
                    throw error
                }
                if prio != 2 {
                    let back = try await writeU16Prop(cmd, 0xD207, prio)
                    log("【SDカードへの記録】操作の優先を元(\(prio))にもどす: 返事 " + (back.map { codeText($0) } ?? "なし"))
                }
            } else {
                log("【SDカードへの記録】操作の優先(0xD207)を読めないので、優先は変えずにあきらめます")
            }
        }
        let after = try await readU16Prop(cmd, 0xD20C)
        log("【SDカードへの記録】書いたあとの値: " + (after.map { PTPSession.cardRecordText($0) } ?? "読めませんでした") + (after == target ? " → 設定できました" : " → 設定できていません"))
    }

    private func codeText(_ r: PTPResult) -> String {
        let n = PTPNames.response(r.code)
        return PTPNames.hex16(r.code) + (n.isEmpty ? "" : "(\(n))")
    }

    // MARK: - 会話の本体

    private func run() async {
        let host = config.host
        let port = config.port
        var ticker: Task<Void, Never>?
        var reader: Task<Void, Never>?
        defer {
            ticker?.cancel()
            reader?.cancel()
            closeAllLinks()
        }
        do {
            // 1. 会話用の入口(挨拶がうまくいかないときは、つなぎ直して最大3回まで)
            var cmdLink: PTPLink?
            var connectedWithFuji = config.fujiStyle
            var ackInfo: (connection: UInt32, name: String)?
            var lastError: Error = PTPError.protocolError("挨拶ができませんでした")
            let styles: [Bool] = config.fujiStyle ? [true, true, false] : [false]
            for (index, fuji) in styles.enumerated() {
                if isStopped { throw PTPError.closed("止めました") }
                log("会話用の入口 \(host):\(port) につなぎます(\(index + 1)回目、挨拶の書き方: " + (fuji ? "富士式" : "標準") + ")")
                let link = PTPLink(label: "会話用の入口", host: host, port: port, queue: queue)
                register(link)
                do {
                    try await link.start(timeout: 8)
                    log("★ つながりました")
                    let hello = fuji ? PTPIPCodec.fujiInitCommandRequest(name: config.friendlyName)
                                     : PTPIPCodec.initCommandRequest(guid: config.guid, name: config.friendlyName)
                    log("送った挨拶(\(hello.count)バイト): " + PTPNames.hexBytes([UInt8](hello), limit: 40))
                    // 富士式で「いまは受け付けられない」(0x2019 など)と返されたときは、つなぎ直さず、同じ接続で挨拶を送り直す。
                    // (カメラの画面に確認が出ているときに、人が OK などを押す時間を取るため。libfuji の手順と同じ形)
                    var busyRounds = 0
                    try await link.send(hello)
                    var received = try await link.nextPacket(timeout: 6)
                    while fuji, PTPIPType(rawValue: received.type) == .initFail, busyRounds < 45 {
                        busyRounds += 1
                        if busyRounds == 1 {
                            log("カメラが「いまは受け付けられない」と返しました(" + PTPSession.initFailText(received.payload) + ")。カメラの画面に確認(OK・変更・再試行など)が出ていたら、押してください。接続は切らず、同じ接続で挨拶を送り直します(最大45秒)")
                        } else if busyRounds % 5 == 0 {
                            log("まだ受け付けられません(\(busyRounds)回目): " + PTPSession.initFailText(received.payload))
                        }
                        try await Task.sleep(nanoseconds: 1_000_000_000)
                        try await link.send(hello)
                        received = try await link.nextPacket(timeout: 6)
                    }
                    let ack = received
                    guard let ackType = PTPIPType(rawValue: ack.type) else {
                        throw PTPError.protocolError("知らない種類の返事(\(ack.type)): " + PTPNames.hexBytes(ack.payload))
                    }
                    if ackType == .initFail {
                        throw PTPError.protocolError("カメラに断られました(Init_Fail): " + PTPSession.initFailText(ack.payload))
                    }
                    guard ackType == .initCommandAck else {
                        throw PTPError.protocolError("最初の返事が想定と違います(種類 \(ack.type)): " + PTPNames.hexBytes(ack.payload))
                    }
                    if busyRounds > 0 { log("★ \(busyRounds)回断られたあと、カメラが受け入れました") }
                    log("カメラの返事(\(ack.payload.count + 8)バイト): " + PTPNames.hexBytes(ack.payload, limit: 40))
                    ackInfo = try PTPIPCodec.parseInitCommandAck(ack.payload)
                    cmdLink = link
                    connectedWithFuji = fuji
                    break
                } catch {
                    lastError = error
                    log("\(index + 1)回目の挨拶は失敗しました: \(error)")
                    link.cancel()
                    if index + 1 < styles.count {
                        try await Task.sleep(nanoseconds: 700_000_000)
                    }
                }
            }
            guard let cmd = cmdLink, let a = ackInfo else { throw lastError }
            lock.lock(); usbStyle = connectedWithFuji; lock.unlock()
            log("★★ カメラが受け入れました。接続番号 \(a.connection)、カメラの名前「\(a.name)」")

            // 2. 通知用の入口(富士式では使いません。標準の書き方のときだけ)
            var evLink: PTPLink?
            if !connectedWithFuji {
                do {
                    let ev = PTPLink(label: "通知用の入口", host: host, port: port, queue: queue)
                    register(ev)
                    try await ev.start(timeout: 8)
                    try await ev.send(PTPIPCodec.initEventRequest(connectionNumber: a.connection))
                    let eack = try await ev.nextPacket(timeout: 8)
                    if PTPIPType(rawValue: eack.type) == .initEventAck {
                        log("★ 通知用の入口もつながりました")
                        evLink = ev
                    } else {
                        log("通知用の入口の返事が想定と違います(種類 \(eack.type))。通知なしで続けます: " + PTPNames.hexBytes(eack.payload))
                        ev.cancel()
                    }
                } catch {
                    log("通知用の入口は使えませんでした(\(error))。通知なしで続けます")
                }
            }

            // 3. セッションを開く
            // 富士のカメラは、OpenSession の番号を 0 ではなく 1 から始める。また、挨拶のあと少し待つ必要がある(libfuji の記述)
            if connectedWithFuji { try await Task.sleep(nanoseconds: 100_000_000) }
            let open = try await transact(cmd, op: 0x1002, params: [1], fixedTid: connectedWithFuji ? 1 : 0)
            log("OpenSession の返事: \(codeText(open))")
            if open.code != 0x2001 && open.code != 0x201E {
                throw PTPError.protocolError("セッションを開けませんでした")
            }

            // 4. カメラの情報
            let infoRes = try await transact(cmd, op: 0x1001)
            log("GetDeviceInfo の返事: \(codeText(infoRes))、データ \(infoRes.data.count) バイト")
            var info: PTPDeviceInfo?
            var supportedProps = Set<UInt16>()
            var propReads = 0
            if infoRes.code == 0x2001 {
                do {
                    let d = try PTPIPCodec.parseDeviceInfo(infoRes.data)
                    info = d
                    supportedProps = Set(d.properties)
                    log("カメラ: \(d.manufacturer) \(d.model)、バージョン \(d.deviceVersion)")
                    log("対応している命令(\(d.operations.count)個): " + PTPNames.hex16List(d.operations))
                    log("対応している通知(\(d.events.count)個): " + PTPNames.hex16List(d.events))
                    // 長い一覧は、アプリを開いて最初の1回だけ記録する(記録をコピーして送るときに長くなりすぎないように)
                    if PTPSession.propertyListLogged {
                        log("対応している設定項目: \(d.properties.count)個(一覧は最初の接続のときに記録済み)")
                    } else {
                        PTPSession.propertyListLogged = true
                        log("対応している設定項目(\(d.properties.count)個): " + PTPNames.hex16List(d.properties))
                    }
                    log("画像の形式: " + PTPNames.hex16List(d.imageFormats))
                } catch {
                    log("カメラの情報を読み取れませんでした(\(error)): " + PTPNames.hexBytes(infoRes.data, limit: 64))
                }
            }
            if let d = info {
                // ライブビューの手がかり(読むだけ)
                let liveProps = d.properties.filter { $0 == 0xD173 || $0 == 0xD174 }
                let vendorOps = d.operations.filter { $0 >= 0x9000 && $0 < 0xA000 }
                log("【ライブビューの手がかり】設定項目 0xD173/0xD174(ライブビューの画質・大きさ)が、" + (liveProps.isEmpty ? "ありません" : "あります: " + PTPNames.hex16List(liveProps)))
                log("【ライブビューの手がかり】メーカー独自の命令(0x9xxx)は \(vendorOps.count) 個: " + PTPNames.hex16List(vendorOps))
                for prop in liveProps {
                    if let r = try? await transact(cmd, op: 0x1015, params: [UInt32(prop)]) {
                        log("設定項目 \(PTPNames.hex16(prop)) の今の値: \(codeText(r))、" + PTPNames.hexBytes(r.data))
                    }
                }
            }

            // 4b. SD カードへの記録(富士の設定項目 0xD20C)。0.21.2 の試し
            if supportedProps.contains(0xD20C) {
                try await applyCardRecord(cmd)
            } else if config.cardRecord != 0 {
                log("【SDカードへの記録】このカメラの接続では、設定項目 0xD20C がありません。設定できません")
            }

            // 5. いまカメラにある写真の一覧(最初の状態として覚える)
            var known = Set<UInt32>()
            var catchUp: [UInt32] = []
            var pollOK = true
            do {
                let st = try await transact(cmd, op: 0x1004)
                log("GetStorageIDs の返事: \(codeText(st))")
                // 12/6 点検: つないだ直後はカメラが忙しいことがあるので、少し待って3回まで読む
                var h = try await transact(cmd, op: 0x1007, params: [0xFFFF_FFFF, 0, 0])
                var listTries = 1
                while h.code != 0x2001 && listTries < 3 && !isStopped {
                    log("GetObjectHandles の返事: \(codeText(h))。\(listTries) 秒待って、もう一度読みます")
                    try await Task.sleep(nanoseconds: UInt64(listTries) * 1_000_000_000)
                    h = try await transact(cmd, op: 0x1007, params: [0xFFFF_FFFF, 0, 0])
                    listTries += 1
                }
                if h.code == 0x2019 && config.powerOffOnBusy {
                    // 撮影を待つ間と同じく、「使用中」が続くのは電源オフの合図とみなす(すぐつなぎ直さず、少し休む)
                    log("【電源オフの合図】写真の一覧の返事が「使用中(0x2019)」のままでした。カメラの電源が切られたとみなします")
                    lock.lock(); powerOffSeen = true; lock.unlock()
                    _ = try? await transact(cmd, op: 0x1003, timeout: 3)
                    throw PTPError.closed("カメラの電源が切られました")
                }
                if h.code == 0x2001 {
                    var r = ByteReader(h.data)
                    let handles = try r.u32Array()
                    known = Set(handles)
                    if let prev = config.previousHandles {
                        let fresh = handles.filter { !prev.contains($0) }.sorted()
                        log("つなぎ直しました。いまカメラにある写真の数: \(handles.count) 枚、切れる前に無かった番号: \(fresh.count) 個")
                        catchUp = Array(fresh.suffix(max(config.maxCatchUp, 0)))
                        if fresh.count > catchUp.count {
                            log("多いので、番号の大きいほうから \(catchUp.count) 個だけ調べます")
                        }
                    } else {
                        log("いまカメラにある写真の数: \(handles.count) 枚(受け取りません。目印として覚えます)")
                    }
                    onHandles(known.subtracting(catchUp).subtracting(failedHandles))
                } else {
                    // 12/6 点検: 一覧を読めないまま進むと、「つながっています」のまま写真が届かなくなる。つなぎ直す
                    log("GetObjectHandles の返事: \(codeText(h))。写真の一覧を読めないので、つなぎ直します")
                    throw PTPError.protocolError("写真の一覧を読めませんでした(\(codeText(h)))")
                }
            } catch let e as PTPError {
                throw e
            } catch {
                log("写真の一覧を読めませんでした(\(error))。つなぎ直します")
                throw PTPError.badData("写真の一覧を読めませんでした(\(error))")
            }

            onConnected()
            var shots = 0
            for handle in catchUp where handle != 0x8000_0001 {
                if isStopped { break }
                log("切れている間に撮った写真かもしれないので調べます(番号 \(handle))")
                shots += await fetchObject(cmd, handle: handle)
            }
            if !catchUp.isEmpty { onHandles(known.subtracting(failedHandles)) }

            // 5.5 ライブビューを試す(テスト8)
            if connectedWithFuji, config.liveProbe {
                try await liveViewProbe(cmd, host: host)
            }

            // 6. 撮影を待つ
            log("▶ カメラで撮影してください。半押し→離す→全押し、の順に試してください。通知が来たら、時刻つきで記録します")
            let (items, cont) = AsyncStream<LoopItem>.makeStream()
            setFinisher { cont.finish() }
            lock.lock(); loopCont = cont; lock.unlock()
            defer { lock.lock(); loopCont = nil; lock.unlock() }
            if connectedWithFuji && config.liveView { cont.yield(.liveToggle) }

            if let ev = evLink {
                reader = Task { [self] in
                    while !Task.isCancelled {
                        do {
                            let p = try await ev.nextPacket(timeout: nil)
                            switch PTPIPType(rawValue: p.type) {
                            case .event:
                                let e = try PTPIPCodec.parseEvent(p.payload)
                                cont.yield(.event(e.code, e.params))
                            case .probeRequest:
                                try await ev.send(PTPIPCodec.probeResponse())
                            default:
                                log("通知用の入口に、想定外のパケット(種類 \(p.type)): " + PTPNames.hexBytes(p.payload))
                            }
                        } catch {
                            cont.yield(.eventClosed)
                            return
                        }
                    }
                }
            }
            let pollNs = UInt64(config.pollSeconds * 1_000_000_000)
            ticker = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: pollNs)
                    cont.yield(.tick)
                }
            }

            // 富士式: 設定項目 0xD212 は「変わったこと」の一覧(読むだけ)。半押しなどの合図が出るかを調べる
            var fujiEventsOn = connectedWithFuji && config.readFujiChanges
            var fujiEventFails = 0
            var fujiEventLogs = 0
            var pollNotOK = 0
            var closing = false
            var powerOff = false
            // 調べもの(0.20.5): 写真を受け取ったあと、電源を切ってもカメラが落ちない件。
            // 30秒ごとに「定期確認がどう返っているか」を1行にまとめて記録する
            var beatStart = Date()
            var beatD212 = 0, beatD212Slow = 0, beatPoll = 0, beatPollSlow = 0
            var beatMaxD212 = 0.0, beatMaxPoll = 0.0
            var beatHandles = 0
            var listSkipNoted = false
            // 変化の知らせのあと、何回続けて一覧を読むか(写真がカードに書き終わるのが遅いときでも取りこぼさないように)
            var listBurst = 0
            for await item in items {
                if isStopped || Task.isCancelled { break }
                switch item {
                case .event(let code, let params):
                    let n = PTPNames.event(code)
                    let ps = params.map { String(format: "0x%X", $0) }.joined(separator: ",")
                    log("通知 \(PTPNames.hex16(code))" + (n.isEmpty ? "" : "(\(n))") + (ps.isEmpty ? "" : " 値: \(ps)"))
                    if code == 0x4002, let h = params.first, !known.contains(h) {
                        known.insert(h)
                        shots += await fetchObject(cmd, handle: h)
                    } else if code == 0x4006, let prop = params.first, let p16 = UInt16(exactly: prop),
                              supportedProps.contains(p16), propReads < 80 {
                        // 設定が変わった通知: 何の項目が、いくつに変わったかを読む(半押しの合図を探すため)
                        propReads += 1
                        if let r = try? await transact(cmd, op: 0x1015, params: [prop], timeout: 5) {
                            log("  → 設定項目 \(PTPNames.hex16(p16)) の値: \(codeText(r))、" + PTPNames.hexBytes(r.data))
                        }
                    }
                case .tick:
                    // ライブビューを始められなかった・止まったとき(シャッターのあとなど)は、2秒ごとに始め直す
                    if config.liveView && connectedWithFuji && !liveOpen && liveRequest.on && Date() >= liveNextTry {
                        liveNextTry = Date().addingTimeInterval(10)   // 連打するとカメラの状態が悪くなる(PC での解析)
                        cont.yield(.liveToggle)
                    }
                    if Date().timeIntervalSince(beatStart) >= 30 {
                        log(String(format: "【定期確認のまとめ 30秒】0xD212 %d 回(1秒以上 %d 回、最長 %.1f 秒)、写真の一覧 %d 回(1秒以上 %d 回、最長 %.1f 秒)、カメラ内の数 %d",
                                   beatD212, beatD212Slow, beatMaxD212, beatPoll, beatPollSlow, beatMaxPoll, beatHandles))
                        beatStart = Date()
                        beatD212 = 0; beatD212Slow = 0; beatPoll = 0; beatPollSlow = 0
                        beatMaxD212 = 0; beatMaxPoll = 0
                    }
                    var fujiChanged = false
                    if fujiEventsOn {
                        let t0 = Date()
                        let rr = try? await transact(cmd, op: 0x1015, params: [0xD212], timeout: 5)
                        let dt = Date().timeIntervalSince(t0)
                        beatD212 += 1; beatMaxD212 = max(beatMaxD212, dt)
                        if dt >= 1.0 { beatD212Slow += 1 }
                        if let r = rr {
                            if r.code == 0x2001 {
                                let text = PTPSession.fujiEventsText(r.data)
                                if !text.isEmpty { fujiChanged = true }
                                if !text.isEmpty, fujiEventLogs < config.maxFujiChangeLogs {
                                    fujiEventLogs += 1
                                    log("【カメラの変化(0xD212)】" + text)
                                }
                            } else if r.code == 0x2019 && config.powerOffOnBusy {
                                log("【電源オフの合図】0xD212 の返事が「使用中(0x2019)」でした。カメラの電源が切られたとみなします")
                                powerOff = true
                            } else {
                                fujiEventFails += 1
                                if fujiEventFails == 1 { log("設定項目 0xD212 の返事: \(codeText(r))") }
                                if fujiEventFails >= 3 { fujiEventsOn = false; log("0xD212 の読み取りは、やめます") }
                            }
                        } else {
                            fujiEventFails += 1
                            if fujiEventFails >= 3 { fujiEventsOn = false; log("0xD212 の読み取りは、やめます(返事がありません)") }
                        }
                    }
                    guard pollOK, !powerOff else { break }
                    if fujiChanged { listBurst = max(5, Int((10 / max(config.pollSeconds, 0.1)).rounded())) }  // 変化のあと約10秒は一覧を読む
                    // 受け取り直す時刻が来た写真があるときは、変化がなくても一覧を読む
                    if config.listOnlyOnChange && fujiEventsOn && listBurst <= 0 && !retryDue {
                        if !listSkipNoted {
                            listSkipNoted = true
                            log("【試し】写真の一覧は、カメラの変化(0xD212)が出たときだけ読みます")
                        }
                        break
                    }
                    listBurst -= 1
                    do {
                        let t0 = Date()
                        let h = try await transact(cmd, op: 0x1007, params: [0xFFFF_FFFF, 0, 0], timeout: config.pollTimeout)
                        let dt = Date().timeIntervalSince(t0)
                        beatPoll += 1; beatMaxPoll = max(beatMaxPoll, dt)
                        if dt >= 1.0 { beatPollSlow += 1 }
                        if config.tracePolls, h.code != 0x2001 || dt >= 1.0 {
                            log(String(format: "【定期確認】返事 %@、かかった時間 %.1f 秒", codeText(h), dt))
                        }
                        if h.code == 0x2019 && config.powerOffOnBusy {
                            log("【電源オフの合図】写真の一覧の返事が「使用中(0x2019)」でした。カメラの電源が切られたとみなします")
                            powerOff = true
                        } else if h.code != 0x2001 {
                            pollNotOK += 1
                            if pollNotOK <= 5 && !config.tracePolls { log("定期確認の返事: \(codeText(h))") }
                        }
                        if h.code == 0x2001 {
                            var r = ByteReader(h.data)
                            // 0x80000001 はライブビューの仮の番号なので、写真として扱わない
                            let all = try r.u32Array().filter { $0 != 0x8000_0001 }
                            beatHandles = all.count
                            // 12/6 点検: 受け取りに失敗した写真は、3回まで受け取り直す
                            let now = Date()
                            let retry = all.filter { failedHandles.contains($0) && (failNextTry[$0] ?? .distantPast) <= now }
                            let fresh = (all.filter { !known.contains($0) } + retry).sorted()
                            // 写真の受け取りを速くするため、受け取る間はライブビューを止める(Wi-Fi を取り合わないように)
                            for handle in fresh {
                                log("定期確認で、新しい写真を見つけました(番号 \(handle))")
                                known.insert(handle)
                                shots += await fetchObject(cmd, handle: handle)
                            }
                            known.formUnion(all)
                            onHandles(Set(all).subtracting(failedHandles))
                        }
                    } catch {
                        log("定期確認に失敗: \(error)")
                        throw error
                    }
                case .eventClosed:
                    if !isStopped { log("通知用の接続が閉じました。定期確認だけで続けます") }
                case .liveToggle:
                    // 12/6 PC での解析: 撮影のあとは、開いたまま待つ(閉じる・開き直すは断られ、状態が悪くなる)。
                    // シャッターを半押しすると、カメラ側で映像が戻る(NOLI さん「カメラ側でボタンを押したときだけでいい」)。
                    // そのため、ほかの画面に移っても閉じずに「取りに行くのを休む」だけにする。閉じるのは画質の切りかえと会話の終わりだけ
                    guard config.liveView, connectedWithFuji, !powerOff else { break }
                    let want = liveRequest
                    if liveOpen && want.on && want.high != liveOpenHigh && liveFails == 0 {
                        await closeLive(cmd, why: "画質を切りかえるため")
                    }
                    if want.on && !liveOpen {
                        if await openLive(cmd, high: want.high), !liveLoop { liveLoop = true; cont.yield(.live) }
                    } else if want.on && liveOpen && !liveLoop {
                        liveLoop = true
                        cont.yield(.live)
                    }
                case .live:
                    guard liveOpen, !powerOff, liveRequest.on else { liveLoop = false; halfWasWatching = false; break }
                    if try await liveFrame(cmd) {
                        cont.yield(.live)
                    } else {
                        // 撮影のあと(0x2009)は、半押しで戻るまで 0.5 秒おきに静かに見に行く(連打しない)
                        // 写真の画面で半押しを見張っている間は 0.25 秒おき(1回目の半押しのすぐあとの2回目を取りこぼさないため)
                        try await Task.sleep(nanoseconds: liveFails >= 3 ? (halfWatching ? 250_000_000 : 500_000_000) : 50_000_000)
                        cont.yield(.live)
                    }
                case .closeRequest:
                    powerOff = false
                    if liveOpen { await closeLive(cmd, why: "会話を終えるため") }
                    log("カメラに「会話を終えます」(CloseSession)を送ります")
                    do {
                        let r = try await transact(cmd, op: 0x1003, timeout: 3)
                        log("CloseSession の返事: \(codeText(r))")
                    } catch {
                        log("CloseSession の返事がありませんでした(\(error))")
                    }
                    log("接続を閉じます")
                    closing = true
                }
                if powerOff && !closing {
                    lock.lock(); powerOffSeen = true; lock.unlock()
                    log("カメラに「会話を終えます」(CloseSession)を送って、こちらから切ります")
                    do {
                        let r = try await transact(cmd, op: 0x1003, timeout: 3)
                        log("CloseSession の返事: \(codeText(r))")
                    } catch {
                        log("CloseSession の返事がありませんでした(\(error))")
                    }
                    closing = true
                }
                if closing { break }
            }
            if closing {
                lock.lock(); stopped = true; lock.unlock()
            }
            log(isStopped ? "止めました(受け取った写真: \(shots) 枚)" : "終わりました")
        } catch {
            if isStopped {
                log("止めました")
            } else {
                log("✖ 途中で止まりました: \(error)")
            }
        }
    }

    // MARK: - 本番のライブビュー(0.21.4)
    // 手順は PC での解析(X-H2 実機・無線・ファーム 5.20)どおり:
    //  開く前: 0xD174(大きさ 1=1024×768)と 0xD173(画質 1=高 / 3=低)を、GetDevicePropDesc を読んでから書く
    //  開く: InitiateOpenCapture(0x101C, [0,0])
    //  1コマ: GetObjectInfo → GetObject → DeleteObject(どれも仮の番号 0x80000001)
    //  閉じる: TerminateOpenCapture(0x1018, [開いたときの番号])

    private func openLive(_ cmd: PTPLink, high: Bool) async -> Bool {
        liveStalled = false
        liveOpenedAt = Date()
        do {
            // つなぎ直した直後は、前のライブビューの1コマ(0x80000001)が残っていて、設定の書き込みが断られることがある。先に消す
            _ = try? await transact(cmd, op: 0x100B, params: [0x8000_0001, 0], timeout: 5)
            for (prop, value) in [(UInt16(0xD174), UInt16(1)), (UInt16(0xD173), UInt16(high ? 1 : 3))] {
                _ = try await transact(cmd, op: 0x1014, params: [UInt32(prop)], timeout: 5)
                let w = try await transactOut(cmd, op: 0x1016, params: [UInt32(prop)], payload: [UInt8(value & 0xFF), UInt8(value >> 8)], timeout: 5)
                if w.code != 0x2001 { log("【ライブビュー】設定 \(PTPNames.hex16(prop)) を \(value) にできませんでした: \(codeText(w))(このまま続けます)") }
            }
            let t = currentTid() + 1
            let r = try await transact(cmd, op: 0x101C, params: [0, 0], timeout: 8)
            guard r.code == 0x2001 else {
                log("【ライブビュー】始められませんでした(InitiateOpenCapture: \(codeText(r)))")
                onLiveStopped()
                return false
            }
            liveOpen = true; liveOpenHigh = high; liveTid = t; liveFails = 0
            liveStatAt = Date(); liveStatFrames = 0; liveStatBytes = 0; liveStatTime = 0
            log("【ライブビュー】始めました(1024×768、画質 " + (high ? "高" : "低") + ")")
            return true
        } catch {
            log("【ライブビュー】始める途中で失敗しました: \(error)")
            onLiveStopped()
            return false
        }
    }

    private func closeLive(_ cmd: PTPLink, why: String) async {
        guard liveOpen else { return }
        liveOpen = false
        onLiveStopped()
        do {
            let r = try await transact(cmd, op: 0x1018, params: [liveTid], timeout: 5)
            log("【ライブビュー】止めました(\(why)): \(codeText(r))")
        } catch {
            log("【ライブビュー】止める命令に返事がありませんでした(\(why)): \(error)")
        }
    }

    /// 1コマ取る。取れたら true。通信が切れたときは投げる(会話をやり直すため)
    private func liveFrame(_ cmd: PTPLink) async throws -> Bool {
        let t0 = Date()
        // 見張りを入れた直後は「止まっていた」をいったん忘れる。見張っていない間(写真の受け取り中など)に
        // 半押しで戻っていた分を、1回目の半押しと数えないため(1回だけで戻ってしまうのを防ぐ)
        let watchNow = halfWatching
        if watchNow && !halfWasWatching { liveStalled = false; halfLastOn = false }
        halfWasWatching = watchNow
        let info = try await transact(cmd, op: 0x1008, params: [0x8000_0001], timeout: 5)
        guard info.code == 0x2001 else {
            liveFails += 1
            // 撮影で止まった、とみなすのは 0x2009 が3回続いたときだけ。開いた直後(2秒)の 0x2009 は数えない
            // (一瞬の 0x2009 を「止まった→戻った=1回目の半押し」と数えないため)
            if info.code == 0x2009 && liveFails >= 3 && Date().timeIntervalSince(liveOpenedAt) > 2 && !liveStalled {
                liveStalled = true
                if watchNow { onShutterSeen() }
            }
            // シャッターを押すと 0x2009 になり、写真を受け取って「受け取り済み」を伝えるまで映像は来ない(PC での解析)
            if liveFails == 1 { log("【ライブビュー】映像が止まりました(\(codeText(info)))。撮影のあとは、カメラのシャッターを半押しすると戻ります") }
            return false
        }
        let g = try await transact(cmd, op: 0x1009, params: [0x8000_0001], timeout: 5)
        _ = try await transact(cmd, op: 0x100B, params: [0x8000_0001, 0], timeout: 5)
        guard g.code == 0x2001, g.data.count > 2, g.data[0] == 0xFF, g.data[1] == 0xD8 else {
            liveFails += 1
            if liveFails == 1 { log("【ライブビュー】映像の形が違います: \(codeText(g))、\(g.data.count) バイト") }
            return false
        }
        if liveFails >= 3 { log("【ライブビュー】映像が戻りました") }
        liveFails = 0
        let watching = halfWatching
        if liveStalled {
            liveStalled = false
            // 撮影のあと、止まっていた映像が戻った = 1回目の半押し(このとき 0xD224 には出ない、PC での試験)
            // 半押しを押したまま映像が戻ったときに、同じ半押しを 0xD224 でもう1回数えないよう、「押されている」から始める
            halfLastOn = true
            if watching { log("【半押し】映像が戻りました(1回目の半押し)"); onHalfPress() }
        }
        onLiveFrame(Data(g.data))
        // 写真の画面にいる間は、半押し(0xD224 が 0x0200)を 0.1 秒おきに読む。印は 0.2〜0.4 秒しか続かない(PC での試験)。
        // AF-ON(0x0800 / 0x8800)と全押し(0x0100)は数えない
        if watching && halfOK && Date() >= halfNextRead {
            halfNextRead = Date().addingTimeInterval(0.1)
            if let v = try await readU16Prop(cmd, 0xD224) {
                let on = (v & 0x0200) != 0 && (v & 0x0100) == 0
                if (v & 0x0100) != 0 { onShutterSeen() }
                if on && !halfLastOn { log("【半押し】0xD224 = 0x" + String(v, radix: 16)); onHalfPress() }
                halfLastOn = on
            } else {
                halfOK = false
                log("【半押し】0xD224 は読めませんでした。半押しでライブに戻る動きは使えません")
            }
        } else if !watching {
            halfLastOn = false
        }
        // カメラを縦に構えたかを、2 秒おきに読む(変化の通知 0xD212 には出ないため。映像の合間に読んでよい、PC での解析)
        if orientOK && Date() >= orientNextRead {
            orientNextRead = Date().addingTimeInterval(2)
            if let v = try await readU16Prop(cmd, 0xD236) {
                if v != orientLast {
                    orientLast = v
                    log("【ライブビュー】カメラの向き: " + (v == 1 ? "横" : v == 2 ? "縦(シャッターが上)" : v == 4 ? "縦(シャッターが下)" : "その他(\(v))"))
                    onCameraOrientation(v)
                }
            } else {
                orientOK = false
                log("【ライブビュー】カメラの向き(0xD236)は読めませんでした。映像は横のまま出します")
            }
        }
        liveStatFrames += 1
        liveStatBytes += g.data.count
        liveStatTime += Date().timeIntervalSince(t0)
        let span = Date().timeIntervalSince(liveStatAt)
        if span >= 5 {
            let fps = Double(liveStatFrames) / span
            let kb = liveStatBytes / max(liveStatFrames, 1) / 1024
            let ms = liveStatTime / Double(max(liveStatFrames, 1)) * 1000
            onLiveStats(fps, kb, ms)
            log(String(format: "【ライブビュー】%.1f 枚/秒、1コマ平均 %d KB、1コマの取得 %.0f ミリ秒", fps, kb, ms))
            liveStatAt = Date(); liveStatFrames = 0; liveStatBytes = 0; liveStatTime = 0
        }
        return true
    }

    // MARK: - ライブビューの試し(テスト8)

    private final class LiveStats: @unchecked Sendable {
        private let lock = NSLock()
        private var frames = 0
        private var bytes = 0
        private var badLogged = false
        private var firstLogged = false
        func add(_ n: Int) { lock.lock(); frames += 1; bytes += n; lock.unlock() }
        var snapshot: (frames: Int, bytes: Int) { lock.lock(); defer { lock.unlock() }; return (frames, bytes) }
        func shouldLogBad() -> Bool { lock.lock(); defer { lock.unlock() }; if badLogged { return false }; badLogged = true; return true }
        func markFirst() -> Bool { lock.lock(); defer { lock.unlock() }; if firstLogged { return false }; firstLogged = true; return true }
    }

    /// JPEG の横×縦を読む(読めなければ nil)
    static func jpegSize(_ d: [UInt8]) -> (width: Int, height: Int)? {
        var i = 2
        while i + 9 < d.count {
            if d[i] != 0xFF { i += 1; continue }
            let m = d[i + 1]
            if m == 0xFF { i += 1; continue }
            if m == 0xD8 || m == 0x01 || (m >= 0xD0 && m <= 0xD7) { i += 2; continue }
            let len = (Int(d[i + 2]) << 8) | Int(d[i + 3])
            if m >= 0xC0 && m <= 0xCF && m != 0xC4 && m != 0xC8 && m != 0xCC {
                let h = (Int(d[i + 5]) << 8) | Int(d[i + 6])
                let w = (Int(d[i + 7]) << 8) | Int(d[i + 8])
                return (w, h)
            }
            i += 2 + len
        }
        return nil
    }

    /// 映像の入口から、「18バイトの頭+JPEG」の繰り返しを読む(富士の資料にある形)。
    private func readLiveFrames(_ video: PTPLink, seconds: Double, stats: LiveStats) async {
        var buf: [UInt8] = []
        let end = Date().addingTimeInterval(seconds)
        var lastShown = Date.distantPast
        var chunkLogs = 0
        while Date() < end, !isStopped, !Task.isCancelled {
            let remain = max(end.timeIntervalSinceNow, 0.2)
            let chunk: [UInt8]
            do {
                chunk = try await video.receiveRaw(timeout: min(remain, 3))
            } catch {
                log("映像の入口からの受信が終わりました: \(error)")
                return
            }
            if chunkLogs < 3 {
                chunkLogs += 1
                log("映像の入口から \(chunk.count) バイト届きました。先頭: " + PTPNames.hexBytes(chunk, limit: 24))
            }
            buf.append(contentsOf: chunk)
            while buf.count >= 18 {
                let len = Int(buf[0]) | (Int(buf[1]) << 8) | (Int(buf[2]) << 16) | (Int(buf[3]) << 24)
                if len < 18 || len > 16 * 1024 * 1024 {
                    log("映像の形が想定と違います(先頭の長さ \(len))。先頭: " + PTPNames.hexBytes(buf, limit: 24))
                    return
                }
                if buf.count < len { break }
                let frame = Array(buf[18..<len])
                buf.removeFirst(len)
                stats.add(frame.count)
                if frame.count >= 2 && frame[0] == 0xFF && frame[1] == 0xD8 {
                    if stats.markFirst() {
                        let sizeText = PTPSession.jpegSize(frame).map { "\($0.width)×\($0.height)" } ?? "大きさ不明"
                        log("★★★ ライブビューの映像(1枚目)が届きました: \(frame.count / 1024) KB、\(sizeText)")
                    }
                    let now = Date()
                    if now.timeIntervalSince(lastShown) > 0.15 {
                        lastShown = now
                        onLiveFrame(Data(frame))
                    }
                } else if stats.shouldLogBad() {
                    log("映像の1枚目が JPEG の形ではありません。先頭: " + PTPNames.hexBytes(frame, limit: 24))
                }
            }
        }
    }

    /// ライブビューが使えるかを、本物のカメラで調べる。
    /// 使う命令: 設定項目の読み取り、InitiateOpenCapture(0x101C)、GetObject(仮の番号 0x80000001)、
    /// その仮の番号の DeleteObject、TerminateOpenCapture(0x1018)。撮影済みの写真を消す命令は使わない。
    private func liveViewProbe(_ cmd: PTPLink, host: String) async throws {
        log("【テスト8:ライブビューの試し】カメラの「リモート撮影」の入口(InitiateOpenCapture)を開いて、映像が来るかを調べます。電源を入れ直せば、カメラは元にもどるはずです(推測)")
        // 1. 手がかりの設定項目(読むだけ)
        for prop: UInt16 in [0xDF00, 0xDF01, 0xDF24, 0xDF25] {
            let r = try await transact(cmd, op: 0x1015, params: [UInt32(prop)], timeout: 6)
            log("設定項目 \(PTPNames.hex16(prop)) の読み取り: \(codeText(r))、" + PTPNames.hexBytes(r.data))
        }
        // 2. 入口を開く。TerminateOpenCapture に渡す番号は、この命令の番号(libgphoto2 と同じ考え方)
        let initTid = currentTid() + 1
        let ir = try await transact(cmd, op: 0x101C, params: [0, 0], timeout: 10)
        log("InitiateOpenCapture(番号 \(initTid))の返事: \(codeText(ir))" + (ir.params.isEmpty ? "" : "、値 " + ir.params.map { String(format: "0x%X", $0) }.joined(separator: ",")))
        guard ir.code == 0x2001 else {
            log("→ いまの接続の状態では、ライブビューの入口を開けませんでした(カメラが断りました)。ライブビューの試しは、ここまでです")
            return
        }
        try await Task.sleep(nanoseconds: 100_000_000)

        var failure: Error?
        var links: [PTPLink] = []
        do {
            // 3. 道A: 仮の番号 0x80000001 の「写真」として、ライブビューの1枚を取る(libgphoto2 の USB での方法)
            var got = 0
            var attempts = 0
            let t0 = Date()
            while attempts < 12, Date().timeIntervalSince(t0) < 5, !isStopped {
                attempts += 1
                let gr = try await transact(cmd, op: 0x1009, params: [0x8000_0001], timeout: 8)
                if gr.code == 0x2001, gr.data.count >= 2, gr.data[0] == 0xFF, gr.data[1] == 0xD8 {
                    got += 1
                    if got == 1 {
                        log("★★★ 仮の番号 0x80000001 から、映像が届きました: \(gr.data.count / 1024) KB")
                    }
                    onLiveFrame(Data(gr.data))
                    // 仮の番号だけを消す(撮影済みの写真の番号は消さない)
                    let d = try await transact(cmd, op: 0x100B, params: [0x8000_0001], timeout: 5)
                    if got == 1 { log("DeleteObject(0x80000001)の返事: \(codeText(d))") }
                    if got >= 20 { break }
                } else {
                    if attempts <= 3 {
                        log("GetObject(0x80000001)の返事: \(codeText(gr))、データ \(gr.data.count) バイト " + PTPNames.hexBytes(gr.data, limit: 16))
                    }
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
            }
            log("道A(0x80000001)の結果: 映像 \(got) 枚(\(attempts) 回試しました)")

            // 4. 道B: 富士の資料にある、通知の入口・映像の入口につなぐ
            var evLink: PTPLink?
            var videoLink: PTPLink?
            do {
                let l = PTPLink(label: "通知の入口", host: host, port: config.eventPort, queue: queue)
                register(l); links.append(l)
                try await l.start(timeout: 4)
                log("★ 通知の入口(\(config.eventPort))につながりました")
                evLink = l
            } catch {
                log("通知の入口(\(config.eventPort))には、つながりません: \(error)")
            }
            do {
                let l = PTPLink(label: "映像の入口", host: host, port: config.videoPort, queue: queue)
                register(l); links.append(l)
                try await l.start(timeout: 4)
                log("★ 映像の入口(\(config.videoPort))につながりました")
                videoLink = l
            } catch {
                log("映像の入口(\(config.videoPort))には、つながりません: \(error)")
            }
            let stats = LiveStats()
            var evTask: Task<Void, Never>?
            if let ev = evLink {
                evTask = Task { [self] in
                    var n = 0
                    while n < 5, !Task.isCancelled, !isStopped {
                        do {
                            let c = try await ev.receiveRaw(timeout: 6)
                            n += 1
                            log("通知の入口から \(c.count) バイト: " + PTPNames.hexBytes(c, limit: 40))
                        } catch {
                            return
                        }
                    }
                }
            }
            if let v = videoLink {
                await readLiveFrames(v, seconds: 6, stats: stats)
                let snap = stats.snapshot
                log("道B(映像の入口)の結果: 映像 \(snap.frames) 枚、合計 \(snap.bytes / 1024) KB")
            }
            evTask?.cancel()
        } catch {
            failure = error
            log("ライブビューの試しの途中で止まりました: \(error)")
        }
        links.forEach { $0.cancel() }
        if let f = failure { throw f }

        // 5. 入口を閉じる
        let tr = try await transact(cmd, op: 0x1018, params: [initTid], timeout: 8)
        log("TerminateOpenCapture(番号 \(initTid))の返事: \(codeText(tr))")
        log("【ライブビューの試しは終わりました】このあと、カメラで撮影して、写真が届くかも見ます")
    }

    /// Init_Fail の理由番号を、読みやすくする(富士独自の番号は、公開資料にもとづく)
    static func initFailText(_ payload: [UInt8]) -> String {
        let hex = PTPNames.hexBytes(payload)
        guard payload.count >= 4 else { return hex }
        let code = UInt32(payload[0]) | (UInt32(payload[1]) << 8) | (UInt32(payload[2]) << 16) | (UInt32(payload[3]) << 24)
        switch code {
        case 0x2019: return "理由 0x2019 = 富士の「使用中(DeviceBusy)」。" + hex
        case 0x201D: return "理由 0x201D = 富士の「パラメータが違う(挨拶の版が違う)」。" + hex
        default: return String(format: "理由 0x%X。", code) + hex
        }
    }

    /// 富士の「変わったこと」の一覧(最初の2バイトが件数、そのあとは「項目2バイト+値4バイト」の繰り返し)を読みやすくする。
    /// 件数が0なら空の文字列を返す。
    static func fujiEventsText(_ d: [UInt8]) -> String {
        guard d.count >= 2 else { return d.isEmpty ? "" : PTPNames.hexBytes(d) }
        let n = Int(d[0]) | (Int(d[1]) << 8)
        if n == 0 { return "" }
        var out: [String] = []
        var i = 2
        for _ in 0..<n {
            guard i + 6 <= d.count else { break }
            let code = UInt16(d[i]) | (UInt16(d[i + 1]) << 8)
            let v = UInt32(d[i + 2]) | (UInt32(d[i + 3]) << 8) | (UInt32(d[i + 4]) << 16) | (UInt32(d[i + 5]) << 24)
            out.append(String(format: "0x%04X=0x%X", code, v))
            i += 6
        }
        return "\(n)件: " + out.joined(separator: " ")
    }

    /// 写真1枚の情報を読み、JPEG なら受け取る。受け取れたら 1、そうでなければ 0 を返す。
    /// 0.21.1 の試し: 受け取り済みの写真を、カメラの「渡す待ちの列」から外してもらう(設定でオンのときだけ)
    private func freeFromQueue(_ cmd: PTPLink, handle: UInt32, name: String) async {
        guard config.freeAfterReceive else { return }
        do {
            let r = try await transact(cmd, op: 0x100B, params: [handle, 0], timeout: 10)
            log("カメラに「受け取り済み」を伝えました(\(name)、番号 \(handle)、DeleteObject): 返事 \(codeText(r))")
        } catch {
            log("「受け取り済み」を伝えられませんでした(\(name)、番号 \(handle)): \(error)")
        }
    }

    private func fetchObject(_ cmd: PTPLink, handle: UInt32) async -> Int {
        do {
            let ir = try await transact(cmd, op: 0x1008, params: [handle])
            guard ir.code == 0x2001 else {
                log("GetObjectInfo(番号 \(handle))の返事: \(codeText(ir))")
                markFailed(handle, "写真の情報を読めませんでした(\(codeText(ir)))")
                return 0
            }
            var o = PTPObjectInfo()
            do {
                o = try PTPIPCodec.parseObjectInfo(ir.data)
                log("写真の情報: ファイル名「\(o.filename)」、形式 \(PTPNames.hex16(o.format))、\(o.size / 1024) KB、\(o.width)×\(o.height)、撮影 \(o.captureDate)")
            } catch {
                log("写真の情報を読み取れませんでした(\(error))。中身: " + PTPNames.hexBytes(ir.data, limit: 80) + "。そのまま受け取りを試します")
            }
            let key = o.filename.isEmpty ? "" : "\(o.filename)|\(o.captureDate)"
            if !key.isEmpty && alreadyReceived(key) {
                log("この写真(\(o.filename))は、もう受け取っています。飛ばします")
                await freeFromQueue(cmd, handle: handle, name: o.filename)
                return 0
            }
            let lower = o.filename.lowercased()
            let isJPEG = o.format == 0x3801 || lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") || o.filename.isEmpty
            guard isJPEG else {
                log("JPEG ではないので、受け取りません(RAW などは対象外)")
                await freeFromQueue(cmd, handle: handle, name: o.filename)
                return 0
            }
            if config.previewThumb {
                let tt = Date()
                if let th = try? await transact(cmd, op: 0x100A, params: [handle], timeout: 30) {  // 短いと、待ち切れずに通信を切ってしまい、写真の受け取りまで失敗するため
                    let ok = th.code == 0x2001 && th.data.count >= 2 && th.data[0] == 0xFF && th.data[1] == 0xD8
                    log(String(format: "小さな見本の絵(GetThumb): 返事 %@、%d バイト、%.2f 秒%@", codeText(th), th.data.count, Date().timeIntervalSince(tt), ok ? "。先に出します" : "。JPEG ではないので出しません"))
                    if ok { onPreview(Data(th.data)) }
                } else {
                    log("小さな見本の絵(GetThumb): 返事がありません")
                }
            }
            let t0 = Date()
            var gr = try await transact(cmd, op: 0x1009, params: [handle], timeout: 30)
            if gr.code != 0x2001 {
                log("GetObject の返事: \(codeText(gr))。1MBずつ受け取る方法(GetPartialObject)を試します")
                var all: [UInt8] = []
                var offset: UInt32 = 0
                var last = PTPResult(code: 0, params: [], data: [])
                while true {
                    last = try await transact(cmd, op: 0x101B, params: [handle, offset, 0x100000], timeout: 30)
                    guard last.code == 0x2001 else { break }
                    all.append(contentsOf: last.data)
                    offset += UInt32(last.data.count)
                    if last.data.count < 0x100000 || (o.size > 0 && UInt32(all.count) >= o.size) || all.count > 64 * 1024 * 1024 { break }
                }
                if last.code != 0x2001 && all.isEmpty {
                    log("GetPartialObject の返事: \(codeText(last))")
                    markFailed(handle, "写真を受け取れませんでした(\(codeText(last)))")
                    return 0
                }
                gr = PTPResult(code: 0x2001, params: [], data: all)
            }
            let sec = max(Date().timeIntervalSince(t0), 0.001)
            let kb = gr.data.count / 1024
            log(String(format: "★★★ 写真を受け取りました: %d KB、%.1f 秒、%.1f MB/秒", kb, sec, Double(gr.data.count) / 1_048_576 / sec))
            if gr.data.count >= 2 && gr.data[0] == 0xFF && gr.data[1] == 0xD8 {
                if !key.isEmpty { onReceivedKey(key) }
                failedHandles.remove(handle); failTries[handle] = nil; failNextTry[handle] = nil
                onImage(Data(gr.data), "\(o.filename)  \(o.width)×\(o.height)  \(kb) KB  受信 \(String(format: "%.1f", sec)) 秒")
                await freeFromQueue(cmd, handle: handle, name: o.filename)
                return 1
            } else {
                log("受け取ったデータが JPEG の形ではありません: " + PTPNames.hexBytes(gr.data))
                markFailed(handle, "受け取ったデータが写真の形ではありませんでした")
                return 0
            }
        } catch {
            markFailed(handle, "\(error)")
            log("写真の受け取りに失敗: \(error)")
            return 0
        }
    }
}
