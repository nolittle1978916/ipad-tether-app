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
    struct Config {
        var host: String
        var port: UInt16 = 15740
        var guid: [UInt8]
        var friendlyName: String = "iPad mini"
        var pollSeconds: Double = 2.0
        /// true: 富士式の挨拶・セッション番号1から・通知用の入口は使わない(libfuji の無線テザーの手順)。
        var fujiStyle: Bool = true
    }

    private enum LoopItem: Sendable {
        case event(UInt16, [UInt32])
        case tick
        case eventClosed
    }

    let config: Config
    var onLog: @Sendable (String) -> Void = { _ in }
    var onImage: @Sendable (Data, String) -> Void = { _, _ in }
    var onFinished: @Sendable () -> Void = {}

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
                    log("対応している設定項目(\(d.properties.count)個): " + PTPNames.hex16List(d.properties))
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

            // 5. いまカメラにある写真の一覧(最初の状態として覚える)
            var known = Set<UInt32>()
            var pollOK = true
            do {
                let st = try await transact(cmd, op: 0x1004)
                log("GetStorageIDs の返事: \(codeText(st))")
                let h = try await transact(cmd, op: 0x1007, params: [0xFFFF_FFFF, 0, 0])
                if h.code == 0x2001 {
                    var r = ByteReader(h.data)
                    let handles = try r.u32Array()
                    known = Set(handles)
                    log("いまカメラにある写真の数: \(handles.count) 枚(受け取りません。目印として覚えます)")
                } else {
                    pollOK = false
                    log("GetObjectHandles の返事: \(codeText(h))。定期確認はやめて、通知だけで待ちます")
                }
            } catch {
                pollOK = false
                log("写真の一覧を読めませんでした(\(error))。定期確認はやめて、通知だけで待ちます")
            }

            // 6. 撮影を待つ
            log("▶ カメラで撮影してください。半押し→離す→全押し、の順に試してください。通知が来たら、時刻つきで記録します")
            let (items, cont) = AsyncStream<LoopItem>.makeStream()
            setFinisher { cont.finish() }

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

            var shots = 0
            // 富士式: 設定項目 0xD212 は「変わったこと」の一覧(読むだけ)。半押しなどの合図が出るかを調べる
            var fujiEventsOn = connectedWithFuji
            var fujiEventFails = 0
            var fujiEventLogs = 0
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
                    if fujiEventsOn {
                        if let r = try? await transact(cmd, op: 0x1015, params: [0xD212], timeout: 5) {
                            if r.code == 0x2001 {
                                let text = PTPSession.fujiEventsText(r.data)
                                if !text.isEmpty, fujiEventLogs < 120 {
                                    fujiEventLogs += 1
                                    log("【カメラの変化(0xD212)】" + text)
                                }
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
                    guard pollOK else { continue }
                    do {
                        let h = try await transact(cmd, op: 0x1007, params: [0xFFFF_FFFF, 0, 0])
                        if h.code == 0x2001 {
                            var r = ByteReader(h.data)
                            let fresh = try r.u32Array().filter { !known.contains($0) }.sorted()
                            for handle in fresh {
                                log("定期確認で、新しい写真を見つけました(番号 \(handle))")
                                known.insert(handle)
                                shots += await fetchObject(cmd, handle: handle)
                            }
                        }
                    } catch {
                        log("定期確認に失敗: \(error)")
                        throw error
                    }
                case .eventClosed:
                    if !isStopped { log("通知用の接続が閉じました。定期確認だけで続けます") }
                }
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
    private func fetchObject(_ cmd: PTPLink, handle: UInt32) async -> Int {
        do {
            let ir = try await transact(cmd, op: 0x1008, params: [handle])
            guard ir.code == 0x2001 else {
                log("GetObjectInfo(番号 \(handle))の返事: \(codeText(ir))")
                return 0
            }
            var o = PTPObjectInfo()
            do {
                o = try PTPIPCodec.parseObjectInfo(ir.data)
                log("写真の情報: ファイル名「\(o.filename)」、形式 \(PTPNames.hex16(o.format))、\(o.size / 1024) KB、\(o.width)×\(o.height)、撮影 \(o.captureDate)")
            } catch {
                log("写真の情報を読み取れませんでした(\(error))。中身: " + PTPNames.hexBytes(ir.data, limit: 80) + "。そのまま受け取りを試します")
            }
            let lower = o.filename.lowercased()
            let isJPEG = o.format == 0x3801 || lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") || o.filename.isEmpty
            guard isJPEG else {
                log("JPEG ではないので、受け取りません(RAW などは対象外)")
                return 0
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
                    return 0
                }
                gr = PTPResult(code: 0x2001, params: [], data: all)
            }
            let sec = max(Date().timeIntervalSince(t0), 0.001)
            let kb = gr.data.count / 1024
            log(String(format: "★★★ 写真を受け取りました: %d KB、%.1f 秒、%.1f MB/秒", kb, sec, Double(gr.data.count) / 1_048_576 / sec))
            if gr.data.count >= 2 && gr.data[0] == 0xFF && gr.data[1] == 0xD8 {
                onImage(Data(gr.data), "\(o.filename)  \(o.width)×\(o.height)  \(kb) KB  受信 \(String(format: "%.1f", sec)) 秒")
                return 1
            } else {
                log("受け取ったデータが JPEG の形ではありません: " + PTPNames.hexBytes(gr.data))
                return 0
            }
        } catch {
            log("写真の受け取りに失敗: \(error)")
            return 0
        }
    }
}
