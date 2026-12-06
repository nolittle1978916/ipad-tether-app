import Foundation

// instax mini Link+ に、画像を送って印刷する手順(公式アプリの通信記録をなぞったもの)。
//   1) 機器情報・状態を読む(フィルムの残り枚数もここで分かる)
//   2) 接続設定 0x0103
//   3) 画像送信の開始 0x1000(中身: 02 08 [00=シンプル/01=Design Print] 00 + 画像の大きさ4バイト)
//   4) 画像を、プリンターが指定した大きさ(記録では900バイト)ずつ、番号つきで送る 0x1001(1つ送るたびに返事を待つ)
//   5) 画像送信の終わり 0x1002
//   6) 印刷の実行 0x1080(「送るだけ」のときは、ここを送らない=フィルムは使わない)
//   7) 状態 0x0002 を約0.85秒ごとに読み、フィルムの残りが1枚減ったら終わり

struct LPPrinterInfo {
    var model = ""
    var serial = ""
    var version = ""
    var imageWidth = 0
    var imageHeight = 0
    var batteryState = -1
    var batteryPercent = -1
    var photosLeft = -1
    var charging = false
    var printCount = -1
}

struct LPStatus {
    var photosLeft: Int
    var charging: Bool
    /// フィルム枚数の次からのバイト列(記録では 00 00 0c=待機, 00 00 10=画像を受け取り済み, 12 7f 10 / 12 7f 0c=印刷中)
    var tail: [UInt8]
    var raw: [UInt8]
}

enum LPJob {
    case infoOnly
    /// 画像を送るだけ。印刷の実行 0x1080 は送らない(フィルムは使わない)
    case sendOnly(jpeg: [UInt8], design: Bool)
    /// 画像を送って印刷する(フィルムを1枚使う)
    case print(jpeg: [UInt8], design: Bool)
}

struct LPJobResult {
    var info = LPPrinterInfo()
    var chunksSent = 0
    var chunkSize = 0
    var sentPrintCommand = false
    var finishedPrinting = false
    var filmBefore = -1
    var filmAfter = -1
    var statusTails: [String] = []
    var summary = ""
}

final class LinkPlusClient: @unchecked Sendable {
    struct Options {
        var replyTimeout: TimeInterval = 5
        var startTimeout: TimeInterval = 10
        var chunkTimeout: TimeInterval = 5
        var endTimeout: TimeInterval = 15
        var finishTimeout: TimeInterval = 60
        var pollInterval: TimeInterval = 0.85
        /// 公式アプリが印刷の前に送っていた 0x3010 / 0x3002 / 0x3003 も送る(通常は不要と推測。送らないとうまくいかないときの予備)
        var sendPreamble = false
    }

    var options: Options
    var onLog: (String) -> Void
    /// 印刷の実行を送る直前(ここから先で失敗すると、フィルムを使ったかどうか分からない)
    var onBeforePrintCommand: () -> Void = {}
    /// プリンターが印刷の実行を断ったとき(印刷はされていない)
    var onPrintCommandRefused: () -> Void = {}
    var onProgress: ((Int, Int) -> Void)?

    private let transport: LPTransport
    private let lock = NSLock()
    private let sem = DispatchSemaphore(value: 0)
    private var parser = LPStreamParser()
    private var inbox: [LPFrame] = []
    private var abortReason: String?

    init(transport: LPTransport, options: Options = Options(), onLog: @escaping (String) -> Void) {
        self.transport = transport
        self.options = options
        self.onLog = onLog
        transport.onReceive = { [weak self] bytes in self?.receive(bytes) }
        transport.onDisconnect = { [weak self] why in self?.connectionLost(why) }
    }

    // MARK: 受け取り

    private func receive(_ bytes: [UInt8]) {
        lock.lock()
        let frames = parser.feed(bytes)
        inbox.append(contentsOf: frames)
        lock.unlock()
        for _ in frames { sem.signal() }
    }

    /// 「止める」が押されたか(つながりが切れただけのときは false)
    private var stoppedByUser = false
    private var isAborted: Bool { lock.lock(); defer { lock.unlock() }; return stoppedByUser }

    /// 「止める」ボタンなど、使う人が止めたとき
    func abort(_ reason: String) {
        lock.lock()
        stoppedByUser = true
        if abortReason == nil { abortReason = reason }
        lock.unlock()
        sem.signal()
    }

    /// つながりが切れたとき(プリンターの電源・電池・距離など)
    private func connectionLost(_ reason: String) {
        lock.lock()
        if abortReason == nil { abortReason = reason }
        lock.unlock()
        sem.signal()
    }

    private func resetInbox() {
        lock.lock()
        inbox = []
        lock.unlock()
    }

    private func waitReply(_ op: UInt16, timeout: TimeInterval) throws -> LPFrame {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            lock.lock()
            if let reason = abortReason {
                lock.unlock()
                throw LPError.disconnected(reason)
            }
            if let i = inbox.firstIndex(where: { $0.op == op }) {
                let f = inbox[i]
                // 見つけた返事と、それより古い枠(ほかの命令の遅れた返事など)は捨てる
                inbox.removeFirst(i + 1)
                lock.unlock()
                return f
            }
            lock.unlock()
            let remain = deadline.timeIntervalSinceNow
            if remain <= 0 {
                throw LPError.timeout("\(String(format: "0x%04X", op)) \(LPOp.name(op)) (\(Int(timeout))秒)")
            }
            _ = sem.wait(timeout: .now() + remain)
        }
    }

    // MARK: 送る

    private func send(_ op: UInt16, _ payload: [UInt8], quiet: Bool) throws {
        lock.lock()
        let reason = abortReason
        lock.unlock()
        if let r = reason { throw LPError.disconnected(r) }
        let frame = LPCodec.build(op: op, payload: payload)
        if !quiet {
            onLog("→ \(String(format: "0x%04X", op)) \(LPOp.name(op)) \(LPCodec.hex(payload))")
        }
        transport.send(frame)
    }

    @discardableResult
    private func request(_ op: UInt16, _ payload: [UInt8] = [], timeout: TimeInterval, quiet: Bool = false) throws -> LPFrame {
        try send(op, payload, quiet: quiet)
        let r = try waitReply(op, timeout: timeout)
        if !quiet {
            onLog("← \(String(format: "0x%04X", op)) \(LPOp.name(op)) \(LPCodec.hex(r.payload))")
        }
        return r
    }

    // MARK: 読み取り

    static func parseStatus(_ p: [UInt8]) -> LPStatus? {
        guard p.count >= 3, p[1] == 2 else { return nil }
        return LPStatus(photosLeft: Int(p[2] & 15), charging: (p[2] & 0x80) != 0, tail: Array(p[3...]), raw: p)
    }

    private func text(_ p: [UInt8]) -> String {
        guard p.count >= 3 else { return "" }
        let n = min(Int(p[2]), p.count - 3)
        return String(decoding: p[3..<(3 + n)], as: UTF8.self)
    }

    func readStatus(quiet: Bool = false) throws -> LPStatus {
        let r = try request(LPOp.functionInfo, [0x02], timeout: options.replyTimeout, quiet: quiet)
        guard let st = LinkPlusClient.parseStatus(r.payload) else {
            throw LPError.printer("状態の返事が読めません: " + LPCodec.hex(r.payload))
        }
        return st
    }

    func readInfo() throws -> LPPrinterInfo {
        var info = LPPrinterInfo()
        try request(LPOp.versionInfo, [], timeout: options.replyTimeout)
        let modelReply = try request(LPOp.deviceInfo, [0x01], timeout: options.replyTimeout)
        info.model = text(modelReply.payload)
        let serialReply = try request(LPOp.deviceInfo, [0x02], timeout: options.replyTimeout)
        info.serial = text(serialReply.payload)
        let versionReply = try request(LPOp.deviceInfo, [0x03], timeout: options.replyTimeout)
        info.version = text(versionReply.payload)
        let t0 = try request(LPOp.functionInfo, [0x00], timeout: options.replyTimeout).payload
        if let w = LPCodec.readBE16(t0, at: 2), let h = LPCodec.readBE16(t0, at: 4) {
            info.imageWidth = w
            info.imageHeight = h
        }
        let t1 = try request(LPOp.functionInfo, [0x01], timeout: options.replyTimeout).payload
        if t1.count >= 4 {
            info.batteryState = Int(t1[2])
            info.batteryPercent = Int(t1[3])
        }
        let st = try readStatus()
        info.photosLeft = st.photosLeft
        info.charging = st.charging
        let t3 = try request(LPOp.functionInfo, [0x03], timeout: options.replyTimeout).payload
        if let n = LPCodec.readBE32(t3, at: 2) { info.printCount = n }
        return info
    }

    private func sendPreamble() throws {
        onLog("公式アプリと同じ前準備(0x3010 / 0x3002 / 0x3003)を送ります")
        try request(LPOp.extra, [0x00], timeout: options.replyTimeout)
        try request(LPOp.extra, [0x01], timeout: options.replyTimeout)
        try request(LPOp.unknown3002, [0x02, 0x03], timeout: options.replyTimeout)
        // 記録のとおりの「ランプの設定」(色の並び)
        let led = LPCodec.fromHex("001e0aff000000" + "111111222222333333444444555555666666777777888888999999aaaaaabbbbbbccccccddddddeeeeeeffffffeeeeeeddddddccccccbbbbbbaaaaaa999999888888777777666666555555444444333333222222111111")
        try request(LPOp.led, led, timeout: options.replyTimeout)
    }

    // MARK: 仕事の流れ

    func run(_ job: LPJob) throws -> LPJobResult {
        var result = LPJobResult()
        resetInbox()
        let t0 = Date()
        func since() -> String { String(format: "%.1f秒", Date().timeIntervalSince(t0)) }

        onLog("プリンターの情報を読みます")
        let info = try readInfo()
        result.info = info
        result.filmBefore = info.photosLeft
        let batt = info.batteryPercent >= 0 ? "\(info.batteryPercent)%" : "不明"
        onLog("機種 \(info.model) / 版 \(info.version) / 画像の大きさ(プリンター申告) \(info.imageWidth)×\(info.imageHeight) / 電池 \(batt)(状態番号 \(info.batteryState)) / フィルム残り \(info.photosLeft) 枚 / これまでの印刷回数 \(info.printCount)")

        let jpeg: [UInt8]
        let design: Bool
        let doPrint: Bool
        switch job {
        case .infoOnly:
            result.summary = "情報を読みました(フィルムは使っていません)"
            return result
        case .sendOnly(let j, let d):
            jpeg = j; design = d; doPrint = false
        case .print(let j, let d):
            jpeg = j; design = d; doPrint = true
        }
        if doPrint && info.photosLeft <= 0 {
            throw LPError.refused("プリンターのフィルムの残りが \(info.photosLeft) 枚です")
        }
        guard jpeg.count > 4, jpeg[0] == 0xFF, jpeg[1] == 0xD8 else {
            throw LPError.refused("送る画像が JPEG ではありません")
        }

        if options.sendPreamble { try sendPreamble() }

        // 接続設定(公式アプリが毎回送っていたもの。中身は記録のとおり)
        let setup = try request(LPOp.bleSetup, LPCodec.fromHex("000c000c00000190"), timeout: options.replyTimeout)
        if setup.payload.first != 0 {
            onLog("注意: 接続設定の返事の先頭が 00 ではありません(続けます)")
        }

        // 画像送信の開始
        let startPayload: [UInt8] = [0x02, 0x08, design ? 0x01 : 0x00, 0x00] + LPCodec.be32(jpeg.count)
        let start = try request(LPOp.printStart, startPayload, timeout: options.startTimeout)
        guard start.payload.count >= 5, start.payload[0] == 0 else {
            throw LPError.printer("画像送信の開始が受け付けられませんでした: " + LPCodec.hex(start.payload))
        }
        var chunk = LPCodec.readBE32(start.payload, at: 1) ?? 900
        if chunk < 16 || chunk > 4000 {
            onLog("注意: プリンターが言ってきた1回の量 \(chunk) が変なので 900 にします")
            chunk = 900
        }
        result.chunkSize = chunk
        onLog("プリンターが受け付けた(1回の量 \(chunk) バイト)。画像 \(jpeg.count) バイトを送ります [\(since())]")

        // 画像データ
        let total = (jpeg.count + chunk - 1) / chunk
        for i in 0..<total {
            let from = i * chunk
            let to = min(from + chunk, jpeg.count)
            var part = Array(jpeg[from..<to])
            if part.count < chunk { part.append(contentsOf: [UInt8](repeating: 0, count: chunk - part.count)) }
            let ack = try request(LPOp.printData, LPCodec.be32(i) + part, timeout: options.chunkTimeout, quiet: true)
            guard ack.payload.count >= 5, ack.payload[0] == 0, LPCodec.readBE32(ack.payload, at: 1) == i else {
                throw LPError.printer("\(i + 1)個目の画像データの返事がおかしい: " + LPCodec.hex(ack.payload))
            }
            result.chunksSent = i + 1
            onProgress?(i + 1, total)
            if (i + 1) % 20 == 0 || i + 1 == total {
                onLog("  画像データ \(i + 1)/\(total) 個 送信ずみ [\(since())]")
            }
        }

        // 画像送信の終わり
        let end = try request(LPOp.printEnd, [], timeout: options.endTimeout)
        guard end.payload.first == 0 else {
            throw LPError.printer("画像送信の終わりが受け付けられませんでした: " + LPCodec.hex(end.payload))
        }
        let afterEnd = try readStatus()
        result.statusTails.append(LPCodec.hex(afterEnd.tail))
        onLog("受け取り後の状態: 続きのバイト \(LPCodec.hex(afterEnd.tail))(記録では、受け取り後は 00 00 10)")

        if !doPrint {
            result.filmAfter = afterEnd.photosLeft
            result.summary = "画像 \(jpeg.count) バイトを最後まで送り、プリンターが受け取りました。印刷の実行は送っていません(フィルム残り \(afterEnd.photosLeft) 枚のまま)"
            return result
        }

        // 印刷の実行
        // すでに切れていれば、印刷の実行は送られない(フィルムは使っていない)。知らせる前に投げる
        lock.lock()
        let lostBefore = abortReason
        lock.unlock()
        if let r = lostBefore { throw LPError.disconnected(r) }
        onBeforePrintCommand()
        let printReply = try request(LPOp.printNow, [], timeout: options.replyTimeout)
        guard printReply.payload.first == 0 else {
            // プリンターが断った: 印刷はされていない(推測: 返事の先頭が 00 以外は「受け付けない」)
            onPrintCommandRefused()
            throw LPError.printer("印刷の実行が受け付けられませんでした: " + LPCodec.hex(printReply.payload))
        }
        result.sentPrintCommand = true
        onLog("印刷を実行しました [\(since())]。終わるまで状態を見ます(最大 \(Int(options.finishTimeout)) 秒)")

        let printStart = Date()
        var lastTail = ""
        var last = afterEnd
        var lostAfterPrint = false
        var statusMisses = 0
        while Date().timeIntervalSince(printStart) < options.finishTimeout {
            Thread.sleep(forTimeInterval: options.pollInterval)
            // 印刷の実行を送ったあとでつながりが切れても、失敗とは言えない(写真は出ているかもしれない)。
            // 投げずに「分からない」として返す(失敗と出して、もう一度印刷させないため)
            let st: LPStatus
            do { st = try readStatus(quiet: true) } catch {
                // 「止める」が押されたときは、これまでどおり止めたこととして投げる
                if isAborted { throw error }
                if case LPError.disconnected = error {
                    onLog("印刷の実行のあと、つながりが切れました(\(error))。印刷されたかは分かりません")
                    lostAfterPrint = true
                    break
                }
                // 返事が遅れた・読めなかっただけなら、時間いっぱいまで読み続ける
                statusMisses += 1
                if statusMisses <= 3 { onLog("印刷中の状態を読めませんでした(\(error))。読み続けます") }
                continue
            }
            last = st
            let tail = LPCodec.hex(st.tail)
            if tail != lastTail || st.photosLeft != result.filmBefore {
                onLog("  印刷開始から \(String(format: "%.1f", Date().timeIntervalSince(printStart))) 秒: フィルム残り \(st.photosLeft) 枚 / 続きのバイト \(tail)")
                lastTail = tail
                if !result.statusTails.contains(tail) { result.statusTails.append(tail) }
            }
            if result.filmBefore >= 0 && st.photosLeft < result.filmBefore {
                result.finishedPrinting = true
                break
            }
        }
        // 減りを確かめられなかったときは、印刷前の数のままかもしれないので、残りは「分からない」(-1)にする
        result.filmAfter = result.finishedPrinting ? last.photosLeft : -1
        if result.finishedPrinting {
            result.summary = "印刷が終わりました(フィルム残り \(result.filmBefore) → \(result.filmAfter) 枚)。フィルムが出てきます"
        } else if lostAfterPrint {
            result.summary = "印刷を実行しましたが、そのあとプリンターとのつながりが切れました(印刷されたかどうかは、プリンターを見て確かめてください)"
        } else {
            result.summary = "印刷を実行しましたが、\(Int(options.finishTimeout)) 秒のうちに、フィルムの減りを確認できませんでした(印刷されたかどうかは、プリンターを見て確かめてください)"
        }
        return result
    }
}
