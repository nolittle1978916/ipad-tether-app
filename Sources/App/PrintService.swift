import SwiftUI
import UIKit

/// 本番アプリの印刷係。選んだ写真を、選んだ順に1枚ずつ Link+ で印刷する。
/// 1枚ごとに Link+ につなぎ直す(テスト10で、つなぎ直しながら3回続けて送れることを確かめたやり方)。
final class PrintService: ObservableObject, @unchecked Sendable {
    struct Job {
        let photoID: String
        let jpeg: Data
        let crop: CropRect?
    }

    enum Phase: Equatable {
        case idle
        case preparing
        case connecting
        case sending(Double)
        case printing
        case waitingNext
        case finished
        case failed(String)
        case stopped
    }

    @Published private(set) var isRunning = false
    @Published private(set) var phase: Phase = .idle
    /// いま何枚目か(1から)と、全部で何枚か
    @Published private(set) var current = 0
    @Published private(set) var total = 0
    @Published private(set) var printedCount = 0
    @Published private(set) var filmLeft: Int?
    @Published private(set) var message = ""
    @Published private(set) var lines: [String] = []

    /// 印刷の種類(本番は Design Print。設定の「確認用」でシンプルにできる)
    var mode: PrintMode = .design
    /// 色の補正(今夜のテスト12の結果で決める。決まるまでは補正なし)
    var correction: PrintCorrection = .none

    private var client: LinkPlusClient?
    private var ble: LinkPlusBLE?
    private var stopRequested = false

    private func add(_ line: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.lines.append(line)
            if self.lines.count > 3000 { self.lines.removeFirst(self.lines.count - 3000) }
        }
    }

    private func set(_ p: Phase, _ msg: String? = nil) {
        DispatchQueue.main.async { [weak self] in
            self?.phase = p
            if let m = msg { self?.message = m }
        }
    }

    func start(_ jobs: [Job]) {
        guard !isRunning, !jobs.isEmpty else { return }
        isRunning = true
        stopRequested = false
        total = jobs.count
        current = 0
        printedCount = 0
        lines = []
        phase = .preparing
        message = "印刷の準備をしています"
        let mode = self.mode
        let correction = self.correction
        Task { @MainActor in ScreenAwake.hold("print") }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            self.work(jobs, mode: mode, correction: correction)
            DispatchQueue.main.async { self.isRunning = false }
            Task { @MainActor in ScreenAwake.release("print") }
        }
    }

    func stop() {
        stopRequested = true
        add("「止める」が押されました")
        client?.abort("止めるボタンが押されました")
        ble?.disconnect()
    }

    /// 終わった・失敗した画面を閉じる
    func dismiss() {
        guard !isRunning else { return }
        phase = .idle
        message = ""
    }

    func copyLog() {
        UIPasteboard.general.string = lines.joined(separator: "\n")
    }

    private func work(_ jobs: [Job], mode: PrintMode, correction: PrintCorrection) {
        var done = 0
        for (i, job) in jobs.enumerated() {
            if stopRequested { break }
            DispatchQueue.main.async { [weak self] in self?.current = i + 1 }
            add("―― \(i + 1) / \(jobs.count) 枚目(写真 \(job.photoID)) ――")
            set(.preparing, "\(i + 1) 枚目の画像を作っています")
            let bytes: [UInt8]
            do {
                let prep = try PrintImage.prepare(source: job.jpeg, mode: mode, correction: correction, crop: job.crop)
                add("送る画像(\(mode.label)): " + prep.note)
                bytes = [UInt8](prep.jpeg)
            } catch {
                set(.failed("画像を作れませんでした: \(error)"), "\(i + 1) 枚目の画像を作れませんでした")
                return
            }
            if stopRequested { break }
            set(.connecting, "Link+ につないでいます(\(i + 1) / \(jobs.count) 枚目)")
            let ble = LinkPlusBLE()
            ble.onLog = { [weak self] line in self?.add(line) }
            self.ble = ble
            do {
                try ble.connect(timeout: 40)
                let client = LinkPlusClient(transport: ble) { [weak self] line in self?.add(line) }
                client.onProgress = { [weak self] sent, all in
                    let f = all > 0 ? Double(sent) / Double(all) : 0
                    self?.set(f >= 1 ? .printing : .sending(f), f >= 1 ? "印刷しています(\(i + 1) / \(jobs.count) 枚目)" : "画像を送っています(\(i + 1) / \(jobs.count) 枚目)")
                }
                self.client = client
                set(.sending(0), "画像を送っています(\(i + 1) / \(jobs.count) 枚目)")
                let r = try client.run(.print(jpeg: bytes, design: mode == .design))
                add("結果: " + r.summary)
                if r.filmAfter >= 0 {
                    DispatchQueue.main.async { [weak self] in self?.filmLeft = r.filmAfter }
                }
                if r.sentPrintCommand { done += 1 }
                DispatchQueue.main.async { [weak self] in self?.printedCount = done }
                ble.disconnect()
                self.client = nil
                self.ble = nil
                if r.filmAfter == 0 && i + 1 < jobs.count {
                    set(.failed("フィルムがなくなりました"), "フィルムがなくなりました。\(done) 枚印刷しました。残りは印刷していません")
                    return
                }
            } catch {
                ble.disconnect()
                self.client = nil
                self.ble = nil
                if stopRequested { break }
                add("失敗: \(error)")
                set(.failed("\(error)"), "\(i + 1) 枚目で止まりました。\(done) 枚印刷しました")
                return
            }
            if i + 1 < jobs.count && !stopRequested {
                set(.waitingNext, "次の写真の準備をしています")
                Thread.sleep(forTimeInterval: 3.0)
            }
        }
        if stopRequested {
            set(.stopped, "止めました。\(done) 枚印刷しました")
        } else {
            set(.finished, "\(done) 枚印刷しました")
        }
    }
}
