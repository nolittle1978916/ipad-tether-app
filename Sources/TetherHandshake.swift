import Foundation
import Network

/// 富士フイルムのワイヤレステザー撮影の「出会い」の手順を試す(非公式の解析資料にもとづく仮説)。
///  1. iPad が TCP 51560 で待ち受ける。
///  2. iPad がカメラの UDP 51562 に「ここにいるよ」(PCSS)を送る(1秒おき)。
///     住所が空欄のときや、カメラの住所が変わっていたときのために、iPad と同じ Wi-Fi の
///     全部の住所(1〜254)にも同じ「ここにいるよ」を送る。
///  3. カメラが iPad の 51560 につないできて、自分の住所・名前・命令用ポートを名乗る。
///  4. iPad が「HTTP/1.1 200 OK」と返す。
///  5. iPad がカメラの命令用ポート(通常 55740)につなぎに行く。
/// ここでは 5 の「つながるか」までを確かめる。
final class TetherHandshake: ObservableObject, @unchecked Sendable {
    @Published var lines: [String] = []
    @Published var isRunning = false
    /// テスト7用: 記録を別の画面にも流す
    var logSink: ((String) -> Void)?
    /// テスト7用: カメラが名乗ったあとに、「ここの住所とポートで会話を始めて」と知らせる
    var onCameraAnnounced: ((String, UInt16) -> Void)?
    var onFinished: (() -> Void)?
    /// テスト10用: true なら、カメラが名乗ったあとも待ち受けを閉じない(カメラがもう一度名乗ったときにも返事をする)。
    /// 前の版は90秒で待ち受けを閉じていた。130秒で切れた件の原因の候補なので、テスト10では閉じない。
    var keepListening = false
    /// カメラが見つからないとき、あきらめるまでの秒数
    var giveUpSeconds: Double = 90

    private let queue = DispatchQueue(label: "TetherHandshake")
    private var listener: NWListener?
    private var udp: NWConnection?
    private var timer: DispatchSourceTimer?
    private var clients: [NWConnection] = []
    private var probes: [NWConnection] = []
    private var sweep: [NWConnection] = []
    private var runID = 0
    private var startedAt = Date()
    private var gotCamera = false
    private var active = false

    /// 画面のボタンから呼ぶ(メインスレッド)。
    func start(cameraHost rawHost: String) {
        let cameraHost = rawHost.trimmingCharacters(in: .whitespaces)
        lines = []
        isRunning = true
        queue.async { [self] in begin(cameraHost) }
    }

    func stop() {
        queue.async { [self] in
            guard active else { return }
            log("止めました")
            finishRun()
        }
    }

    // MARK: - ここから下は queue の上で動く

    private func log(_ text: String) {
        let t = Int(Date().timeIntervalSince(startedAt))
        let line = "[\(t)秒] \(text)"
        DispatchQueue.main.async { [weak self] in self?.lines.append(line) }
        logSink?(line)
    }

    private func teardown() {
        timer?.cancel(); timer = nil
        listener?.cancel(); listener = nil
        udp?.cancel(); udp = nil
        clients.forEach { $0.cancel() }; clients = []
        probes.forEach { $0.cancel() }; probes = []
        sweep.forEach { $0.cancel() }; sweep = []
    }

    private func finishRun() {
        teardown()
        active = false
        DispatchQueue.main.async { [weak self] in
            self?.isRunning = false
            self?.onFinished?()
        }
    }

    private func begin(_ cameraHost: String) {
        teardown()
        runID += 1
        let id = runID
        startedAt = Date()
        gotCamera = false
        active = true

        guard let (ip, _) = NetworkScanner.localIPv4() else {
            log("このiPadの Wi-Fi の住所が取れませんでした。Wi-Fi につながっていますか?")
            finishRun()
            return
        }
        let myIP = NetworkScanner.text(ip)
        if cameraHost.isEmpty {
            log("このiPadの住所: \(myIP) / カメラの住所: 指定なし(同じ Wi-Fi の全部の住所に送ります)")
        } else {
            log("このiPadの住所: \(myIP) / カメラの住所: \(cameraHost)(同じ Wi-Fi の全部の住所にも送ります)")
        }

        // 他の実行(テスト6など)が 51560 を使っていたら、先に止めてもらう
        if let old = TetherHandshake.swapCurrent(self) {
            old.stopForTakeover()
        }

        // 1. TCP 51560 で待ち受ける(使用中のときは、少し待って最大6回やり直す)
        startListener(cameraHost: cameraHost, id: id, attempt: 1)

        // 2. UDP 51562 に「ここにいるよ」を1秒おきに送る
        var u: NWConnection?
        if !cameraHost.isEmpty {
            let c = NWConnection(host: NWEndpoint.Host(cameraHost), port: NWEndpoint.Port(integerLiteral: 51562), using: .udp)
            c.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready: self?.log("UDP(51562)の準備ができました。1秒おきに「ここにいるよ」を送ります")
                case .failed(let e): self?.log("UDPが失敗: \(e)")
                case .waiting(let e): self?.log("UDPが待ち状態: \(e)")
                default: break
                }
            }
            c.start(queue: queue)
            armUDPReceive(c, label: cameraHost, id: id)
            udp = c
            u = c
        }
        // 同じ Wi-Fi の全部の住所(1〜254)用。カメラの住所が変わっていても、どれかに届く。
        let base = ip & 0xFFFF_FF00
        for last in 1...254 {
            let addr = base | UInt32(last)
            if addr == ip { continue }
            let text = NetworkScanner.text(addr)
            if text == cameraHost { continue }
            let c = NWConnection(host: NWEndpoint.Host(text), port: NWEndpoint.Port(integerLiteral: 51562), using: .udp)
            c.start(queue: queue)
            armUDPReceive(c, label: text, id: id)
            sweep.append(c)
        }
        log("同じ Wi-Fi の \(sweep.count) か所の住所(\(NetworkScanner.text(base + 1)) から \(NetworkScanner.text(base + 254)))にも送ります")

        let unicast = u
        let payload = Data("DISCOVERY * HTTP/1.1\r\nHOST: \(myIP)\r\nMX: 5\r\nSERVICE: PCSS/1.0\r\n".utf8)
        var sent = 0
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1.0, repeating: 1.0)
        t.setEventHandler { [weak self] in
            guard let self = self, id == self.runID, self.active else { return }
            let elapsed = Date().timeIntervalSince(self.startedAt)
            if self.keepListening && self.gotCamera { return }
            if elapsed > self.giveUpSeconds {
                if self.gotCamera {
                    self.log("\(Int(self.giveUpSeconds))秒たちました。終了します")
                } else {
                    self.log("\(Int(self.giveUpSeconds))秒たちました。カメラからの接続は来ませんでした。終了します")
                }
                self.finishRun()
                return
            }
            if self.gotCamera { return }
            sent += 1
            let n = sent
            if n == 1 || n % 15 == 0 {
                self.log("「ここにいるよ」を\(n)回送りました")
            }
            if let u = unicast {
                u.send(content: payload, completion: .contentProcessed({ [weak self] error in
                    if let error = error, n <= 3 { self?.log("UDP送信エラー: \(error)") }
                }))
            }
            for c in self.sweep {
                c.send(content: payload, completion: .idempotent)
            }
        }
        t.resume()
        timer = t
    }

    private func startListener(cameraHost: String, id: Int, attempt: Int) {
        guard id == runID, active else { return }
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let l = try NWListener(using: params, on: NWEndpoint.Port(integerLiteral: 51560))
            l.stateUpdateHandler = { [weak self] state in
                guard let self = self, id == self.runID, self.active else { return }
                switch state {
                case .ready:
                    self.log("待ち受けの準備ができました(TCP 51560)")
                case .failed(let e):
                    self.log("待ち受けに失敗(\(attempt)回目): \(e)")
                    l.cancel()
                    if attempt < 6 {
                        self.queue.asyncAfter(deadline: .now() + 1.0) {
                            self.startListener(cameraHost: cameraHost, id: id, attempt: attempt + 1)
                        }
                    } else {
                        self.log("待ち受けができませんでした。アプリを一度完全に終了して、開き直してください")
                    }
                case .waiting(let e):
                    self.log("待ち受けが待ち状態: \(e)")
                default:
                    break
                }
            }
            l.newConnectionHandler = { [weak self] conn in
                self?.accept(conn, cameraHost: cameraHost, id: id)
            }
            l.start(queue: queue)
            listener = l
        } catch {
            log("待ち受けを始められませんでした(\(attempt)回目): \(error)")
            if attempt < 6 {
                queue.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                    self?.startListener(cameraHost: cameraHost, id: id, attempt: attempt + 1)
                }
            }
        }
    }

    /// カメラが UDP で直接返事をしてきたときに記録する(原因を調べる手がかり)
    private func armUDPReceive(_ c: NWConnection, label: String, id: Int) {
        c.receiveMessage { [weak self] data, _, _, error in
            guard let self = self, id == self.runID, self.active else { return }
            if let data = data, !data.isEmpty {
                self.log("UDPの返事がありました。相手 \(label): " + TetherHandshake.show(data))
                self.armUDPReceive(c, label: label, id: id)
            } else if error == nil {
                self.armUDPReceive(c, label: label, id: id)
            }
        }
    }

    // 同じアプリの中で、テスト6とテスト7が同時に 51560 を使わないようにする
    private static let currentLock = NSLock()
    private static var current: TetherHandshake?

    private static func swapCurrent(_ new: TetherHandshake) -> TetherHandshake? {
        currentLock.lock()
        defer { currentLock.unlock() }
        let old = current
        current = new
        return (old === new) ? nil : old
    }

    private func stopForTakeover() {
        queue.sync {
            guard active else { return }
            log("別のテストが始まったので、こちらを止めます")
            finishRun()
        }
    }

    // 3. カメラがつないできた
    private func accept(_ conn: NWConnection, cameraHost: String, id: Int) {
        guard id == runID, active else { conn.cancel(); return }
        gotCamera = true
        clients.append(conn)
        log("★ カメラ(または誰か)がつないできました。相手: \(conn.endpoint)")
        conn.stateUpdateHandler = { [weak self] state in
            if case .failed(let e) = state { self?.log("つないできた相手との接続が失敗: \(e)") }
        }
        conn.start(queue: queue)
        receive(conn, cameraHost: cameraHost, id: id, answered: false)
    }

    private func receive(_ conn: NWConnection, cameraHost: String, id: Int, answered: Bool) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isComplete, error in
            guard let self = self, id == self.runID, self.active else { return }
            var didAnswer = answered
            if let data = data, !data.isEmpty {
                self.log("受け取ったデータ(\(data.count)バイト): " + TetherHandshake.show(data))
                if !didAnswer {
                    didAnswer = true
                    self.reply(conn, data: data, cameraHost: cameraHost, id: id)
                }
            }
            if let error = error {
                self.log("受信エラー: \(error)")
                return
            }
            if isComplete {
                self.log("相手が接続を閉じました")
                return
            }
            self.receive(conn, cameraHost: cameraHost, id: id, answered: didAnswer)
        }
    }

    // 4. 「HTTP/1.1 200 OK」と返す
    private func reply(_ conn: NWConnection, data: Data, cameraHost: String, id: Int) {
        let text = String(decoding: data, as: UTF8.self)
        let tokens = text.components(separatedBy: CharacterSet(charactersIn: " :\r\n")).filter { !$0.isEmpty }
        var port = 55740
        if let i = tokens.firstIndex(of: "DSCPORT"), i + 1 < tokens.count, let p = Int(tokens[i + 1]) {
            port = p
            log("カメラが教えてきた命令用ポート: \(p)")
        } else {
            log("DSCPORT が見つからないので、命令用ポートは 55740 と仮定します")
        }
        var host = cameraHost
        if host.isEmpty { host = TetherHandshake.remoteHost(conn) }
        if let i = tokens.firstIndex(of: "DSC"), i + 1 < tokens.count {
            host = tokens[i + 1]
            log("カメラが名乗った住所: \(host)")
        }
        if let i = tokens.firstIndex(of: "CAMERANAME"), i + 1 < tokens.count {
            log("カメラが名乗った名前: \(tokens[i + 1])")
        }
        let response = Data("HTTP/1.1 200 OK\r\n".utf8)
        conn.send(content: response, completion: .contentProcessed({ [weak self] error in
            if let error = error {
                self?.log("返事の送信に失敗: \(error)")
            } else {
                self?.log("返事「HTTP/1.1 200 OK」を送りました")
            }
            // 5. 少し待ってから、命令用ポートへつなぎに行く
            self?.queue.asyncAfter(deadline: .now() + 1.0) {
                if let announce = self?.onCameraAnnounced, let p16 = UInt16(exactly: port) {
                    announce(host, p16)
                } else {
                    self?.probeCommandPort(host: host, port: port, id: id)
                }
            }
        }))
    }

    // 5. 命令用ポートにつながるか
    private func probeCommandPort(host: String, port: Int, id: Int) {
        guard id == runID, active, let p16 = UInt16(exactly: port), let p = NWEndpoint.Port(rawValue: p16) else { return }
        let c = NWConnection(host: NWEndpoint.Host(host), port: p, using: .tcp)
        var done = false
        let finish: (String) -> Void = { [weak self] text in
            if done { return }
            done = true
            c.stateUpdateHandler = nil
            self?.log(text)
            // つながったら、少しだけ相手の様子を見てから閉じる
            self?.queue.asyncAfter(deadline: .now() + 2.0) { c.cancel() }
        }
        c.stateUpdateHandler = { state in
            switch state {
            case .ready:
                finish("★★ 命令用ポート \(port) につながりました(開いています)")
            case .waiting(let error), .failed(let error):
                if case .posix(let code) = error, code == .ECONNREFUSED {
                    finish("命令用ポート \(port) は閉じています(拒否されました)")
                } else {
                    // その他の待ちは、タイムアウトまで様子を見る
                }
            default:
                break
            }
        }
        c.start(queue: queue)
        probes.append(c)
        log("命令用ポート \(host):\(port) へつなぎに行きます...")
        queue.asyncAfter(deadline: .now() + 6.0) { finish("命令用ポート \(port) から6秒間返事がありませんでした") }
    }

    /// つないできた相手の住所(例: "192.168.1.38:49152" から "192.168.1.38" を取り出す)
    private static func remoteHost(_ conn: NWConnection) -> String {
        var t = "\(conn.endpoint)"
        if let i = t.lastIndex(of: ":") { t = String(t[..<i]) }
        if let i = t.firstIndex(of: "%") { t = String(t[..<i]) }
        return t
    }

    private static func show(_ data: Data) -> String {
        let text = String(decoding: data.prefix(300), as: UTF8.self)
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\u{0}", with: "\\0")
        let hex = data.prefix(32).map { String(format: "%02x", $0) }.joined(separator: " ")
        return "「\(text)」 先頭のバイト: \(hex)"
    }
}
