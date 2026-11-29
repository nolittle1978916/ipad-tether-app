import Foundation
import Network

/// 1台の機器について、TCP のポート番号を順に調べて、「開いている入口」を探す。
/// 自分の機器(カメラ)にだけ使う。閉じている入口は、すぐ「閉じている」と返事が来る。
/// 返事の種類(閉じている/返事なし/エラーの種類)も数えて、画面に出す。
final class PortScanner: ObservableObject, @unchecked Sendable {
    @Published var progress: String = "まだ始めていません"
    @Published var openList: [String] = []
    @Published var notes: [String] = []
    @Published var isRunning = false

    private enum Outcome { case open, closed, silent }

    private let queue = DispatchQueue(label: "PortScanner")
    private let maxInFlight = 30
    private let timeoutSeconds = 3.0

    // 以下は queue の上でだけ触る
    private var runID = 0
    private var host = ""
    private var order: [Int] = []
    private var nextIndex = 0
    private var inFlight = 0
    private var finished = 0
    private var openPorts: [Int] = []
    private var closedCount = 0
    private var silentCount = 0
    private var kinds: [String: Int] = [:]
    private var startedAt = Date()
    private var lastPublish = Date.distantPast
    private var aborted = false
    private var userStopped = false
    private var completed = true

    /// 画面のボタンから呼ぶ(メインスレッド)。full が true なら 1〜65535 を全部調べる。
    func start(host rawHost: String, full: Bool) {
        let hostText = rawHost.trimmingCharacters(in: .whitespaces)
        if hostText.isEmpty {
            progress = "住所(IPアドレス)を入れてください"
            return
        }
        openList = []
        notes = []
        isRunning = true
        progress = "\(hostText) を調べています..."
        queue.async { [self] in
            raiseFileLimit()
            runID += 1
            host = hostText
            order = PortScanner.makeOrder(full: full)
            nextIndex = 0
            inFlight = 0
            finished = 0
            openPorts = []
            closedCount = 0
            silentCount = 0
            kinds = [:]
            startedAt = Date()
            lastPublish = Date.distantPast
            aborted = false
            userStopped = false
            completed = false
            fillSlots()
        }
    }

    func stop() {
        queue.async { [self] in
            guard !completed else { return }
            aborted = true
            userStopped = true
            if inFlight == 0 { complete() }
        }
    }

    // MARK: - ここから下は queue の上で動く

    private static func makeOrder(full: Bool) -> [Int] {
        // まず、これまでの調べで答えが分かっている入口と、カメラで使われそうな入口
        let first = [15740, 55740, 55741, 55742,
                     1900, 2869, 5000, 5353, 5555, 7676, 8000, 8080, 8443,
                     49152, 49153, 49154, 52235]
        var seen = Set<Int>()
        var list: [Int] = []
        for p in first + Array(1...1024) {
            if seen.insert(p).inserted { list.append(p) }
        }
        if full {
            for p in 1025...65535 {
                if seen.insert(p).inserted { list.append(p) }
            }
        }
        return list
    }

    private static func describe(_ error: NWError) -> String {
        switch error {
        case .posix(let code): return "エラー番号 \(code.rawValue)"
        case .dns(let n): return "DNSエラー \(n)"
        case .tls(let n): return "TLSエラー \(n)"
        @unknown default: return "その他のエラー"
        }
    }

    private func raiseFileLimit() {
        var lim = rlimit()
        if getrlimit(RLIMIT_NOFILE, &lim) == 0 {
            let want: rlim_t = 4096
            lim.rlim_cur = min(want, lim.rlim_max)
            _ = setrlimit(RLIMIT_NOFILE, &lim)
        }
    }

    private func fillSlots() {
        let id = runID
        while !aborted, inFlight < maxInFlight, nextIndex < order.count {
            let port = order[nextIndex]
            nextIndex += 1
            launch(port: port, id: id)
        }
        if inFlight == 0 && (aborted || nextIndex >= order.count) {
            complete()
        }
    }

    private func launch(port: Int, id: Int) {
        guard let p = NWEndpoint.Port(rawValue: UInt16(port)) else {
            finished += 1
            silentCount += 1
            return
        }
        inFlight += 1
        let c = NWConnection(host: NWEndpoint.Host(host), port: p, using: .tcp)
        var done = false
        var note = "状態の変化なし(返事が来ない)"
        let finish: (Outcome, String) -> Void = { [weak self] outcome, text in
            if done { return }
            done = true
            c.stateUpdateHandler = nil
            c.cancel()
            self?.handle(id: id, port: port, outcome: outcome, kind: text)
        }
        c.stateUpdateHandler = { state in
            switch state {
            case .ready:
                finish(.open, "つながった(開いている)")
            case .waiting(let error):
                if case .posix(let code) = error, code == .ECONNREFUSED {
                    finish(.closed, "拒否された(閉じている)")
                } else {
                    note = "待ち状態: " + PortScanner.describe(error)
                }
            case .failed(let error):
                if case .posix(let code) = error, code == .ECONNREFUSED {
                    finish(.closed, "拒否された(閉じている)")
                } else {
                    finish(.silent, "失敗: " + PortScanner.describe(error))
                }
            default:
                break
            }
        }
        c.start(queue: queue)
        queue.asyncAfter(deadline: .now() + timeoutSeconds) { finish(.silent, note) }
    }

    private func handle(id: Int, port: Int, outcome: Outcome, kind: String) {
        guard id == runID, !completed else { return }
        inFlight -= 1
        finished += 1
        kinds[kind, default: 0] += 1
        switch outcome {
        case .open: openPorts.append(port)
        case .closed: closedCount += 1
        case .silent: silentCount += 1
        }
        // 最初の120個に、1つも返事(開いている/閉じている)が来なければ、届いていないと判断してやめる
        if finished == 120, closedCount + openPorts.count == 0 {
            aborted = true
        }
        publishIfNeeded(force: outcome == .open)
        fillSlots()
    }

    private func openLines() -> [String] {
        openPorts.sorted().map { "ポート \($0): 開いている" }
    }

    private func kindLines() -> [String] {
        kinds.sorted { $0.value > $1.value }.map { "返事の種類 「\($0.key)」: \($0.value)個" }
    }

    private func publishIfNeeded(force: Bool) {
        let now = Date()
        guard force || now.timeIntervalSince(lastPublish) > 0.5 else { return }
        lastPublish = now
        let seconds = Int(now.timeIntervalSince(startedAt))
        let text = "調べた数: \(finished) / \(order.count)(\(seconds)秒経過)"
        let list = openLines()
        let kindText = kindLines()
        DispatchQueue.main.async { [weak self] in
            self?.progress = text
            self?.openList = list
            self?.notes = kindText
        }
    }

    private func complete() {
        guard !completed else { return }
        completed = true
        let seconds = Int(Date().timeIntervalSince(startedAt))
        var text: String
        if userStopped {
            text = "止めました(\(seconds)秒、調べた数 \(finished))。開いている \(openPorts.count) 個。"
        } else if aborted {
            text = "最初の \(finished) 個に、閉じている/開いているの返事が1つもなかったため、途中でやめました。カメラが眠っていないか(シャッター半押しで起こせます)、Wi-Fi につながっているかを確かめて、もう一度試してください。"
        } else {
            text = "調べ終わりました(\(seconds)秒)。開いている \(openPorts.count) 個、閉じている \(closedCount) 個、返事なし \(silentCount) 個。"
            if openPorts.isEmpty {
                text += " 開いているポートは見つかりませんでした。"
            }
        }
        let list = openLines()
        let kindText = kindLines()
        DispatchQueue.main.async { [weak self] in
            self?.progress = text
            self?.openList = list
            self?.notes = kindText
            self?.isRunning = false
        }
    }
}
