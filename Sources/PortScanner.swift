import Foundation
import Network

/// 1台の機器について、TCP のポート番号 1〜65535 を順に調べて、「開いている入口」を探す。
/// 自分の機器(カメラ)にだけ使う。閉じている入口は、すぐ「閉じている」と返事が来る。
final class PortScanner: ObservableObject, @unchecked Sendable {
    @Published var progress: String = "まだ始めていません"
    @Published var openList: [String] = []
    @Published var isRunning = false

    private enum Outcome { case open, closed, silent }

    private let queue = DispatchQueue(label: "PortScanner")
    private let maxInFlight = 150
    private let timeoutSeconds = 2.0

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
    private var startedAt = Date()
    private var lastPublish = Date.distantPast
    private var aborted = false
    private var userStopped = false
    private var completed = true

    /// 画面のボタンから呼ぶ(メインスレッド)。
    func start(host rawHost: String) {
        let hostText = rawHost.trimmingCharacters(in: .whitespaces)
        if hostText.isEmpty {
            progress = "住所(IPアドレス)を入れてください"
            return
        }
        openList = []
        isRunning = true
        progress = "\(hostText) を調べています..."
        queue.async { [self] in
            raiseFileLimit()
            runID += 1
            host = hostText
            let special = [15740, 55740, 55741, 55742]
            var list = Array(1...1024)
            list += special
            list += (1025...65535).filter { !special.contains($0) }
            order = list
            nextIndex = 0
            inFlight = 0
            finished = 0
            openPorts = []
            closedCount = 0
            silentCount = 0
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
        let finish: (Outcome) -> Void = { [weak self] outcome in
            if done { return }
            done = true
            c.stateUpdateHandler = nil
            c.cancel()
            self?.handle(id: id, port: port, outcome: outcome)
        }
        c.stateUpdateHandler = { state in
            switch state {
            case .ready:
                finish(.open)
            case .waiting(let error), .failed(let error):
                if case .posix(let code) = error, code == .ECONNREFUSED {
                    finish(.closed)
                } else if case .failed = state {
                    finish(.silent)
                }
            default:
                break
            }
        }
        c.start(queue: queue)
        queue.asyncAfter(deadline: .now() + timeoutSeconds) { finish(.silent) }
    }

    private func handle(id: Int, port: Int, outcome: Outcome) {
        guard id == runID, !completed else { return }
        inFlight -= 1
        finished += 1
        switch outcome {
        case .open: openPorts.append(port)
        case .closed: closedCount += 1
        case .silent: silentCount += 1
        }
        // 最初の600個に、1つも返事(開いている/閉じている)が来なければ、届いていないと判断してやめる
        if finished == 600, closedCount + openPorts.count == 0 {
            aborted = true
        }
        publishIfNeeded(force: outcome == .open)
        fillSlots()
    }

    private func openLines() -> [String] {
        openPorts.sorted().map { "ポート \($0): 開いている" }
    }

    private func publishIfNeeded(force: Bool) {
        let now = Date()
        guard force || now.timeIntervalSince(lastPublish) > 0.5 else { return }
        lastPublish = now
        let text = "調べた数: \(finished) / \(order.count)(閉じている \(closedCount)、返事なし \(silentCount)、開いている \(openPorts.count))"
        let list = openLines()
        DispatchQueue.main.async { [weak self] in
            self?.progress = text
            self?.openList = list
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
            text = "最初の \(finished) 個に1つも返事がなかったため、途中でやめました。この住所の機器に届いていない可能性があります。カメラの電源・Wi-Fi・住所を確かめてください。"
        } else {
            text = "調べ終わりました(\(seconds)秒)。開いている \(openPorts.count) 個、閉じている \(closedCount) 個、返事なし \(silentCount) 個。"
            if openPorts.isEmpty {
                text += " 開いているポートは見つかりませんでした。"
            }
        }
        let list = openLines()
        DispatchQueue.main.async { [weak self] in
            self?.progress = text
            self?.openList = list
            self?.isRunning = false
        }
    }
}
