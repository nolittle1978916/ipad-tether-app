import SwiftUI
import UIKit

/// テスト9: Link+ に画像を送って印刷する(工程7 ゲートB・D)。
final class PrintLab: ObservableObject, @unchecked Sendable {
    enum Action {
        case preview(PrintMode)
        case info
        case sendOnly(PrintMode)
        case print(PrintMode)
        /// テスト10: 画像を送るだけ(印刷しない)を、決めた回数くり返す。毎回つなぎ直し、つながるまでの秒数を記録する
        case sendOnlyRepeat(PrintMode, Int)
    }

    @Published var lines: [String] = []
    @Published var isRunning = false
    @Published var preview: UIImage?
    @Published var previewNote = ""
    @Published var resultText = ""

    private var client: LinkPlusClient?
    private var ble: LinkPlusBLE?

    private func add(_ line: String) {
        DispatchQueue.main.async { [weak self] in self?.lines.append(line) }
    }

    func run(_ action: Action, source: Data?, sendPreamble: Bool, correction: PrintCorrection = .none) {
        guard !isRunning else { return }
        lines = []
        resultText = ""
        stopRequested = false
        isRunning = true
        // 通信のあいだ、iPad が画面を暗くしてアプリが止まらないようにする
        Task { @MainActor in ScreenAwake.hold("print") }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            self.work(action, source: source, sendPreamble: sendPreamble, correction: correction)
            DispatchQueue.main.async { self.isRunning = false }
            Task { @MainActor in ScreenAwake.release("print") }
        }
    }

    private func setResult(_ s: String) {
        add("結果: " + s)
        DispatchQueue.main.async { [weak self] in self?.resultText = s }
    }

    private func work(_ action: Action, source: Data?, sendPreamble: Bool, correction: PrintCorrection) {
        var job: LPJob = .infoOnly
        var mode: PrintMode?
        switch action {
        case .info:
            break
        case .preview(let m), .sendOnly(let m), .print(let m), .sendOnlyRepeat(let m, _):
            mode = m
        }
        if let m = mode {
            guard let src = source else {
                setResult("元になる画像がありません(カメラから受け取った写真が、まだありません)")
                return
            }
            do {
                let prep = try PrintImage.prepare(source: src, mode: m, correction: correction)
                add("送る画像(\(m.label)・色の補正: \(correction.label)): " + prep.note)
                let image = UIImage(data: prep.jpeg)
                DispatchQueue.main.async { [weak self] in
                    self?.preview = image
                    self?.previewNote = "\(m.label) 用 \(prep.width)×\(prep.height) / \(prep.jpeg.count / 1000) KB"
                }
                let bytes = [UInt8](prep.jpeg)
                switch action {
                case .sendOnly, .sendOnlyRepeat: job = .sendOnly(jpeg: bytes, design: m == .design)
                case .print: job = .print(jpeg: bytes, design: m == .design)
                default: break
                }
            } catch {
                setResult("画像づくりに失敗しました: \(error)")
                return
            }
            if case .preview = action {
                setResult("送る画像を作りました。画像は上に出ています(プリンターにはつないでいません)")
                return
            }
        }

        if case .sendOnlyRepeat(_, let count) = action {
            var ok = 0
            var times: [String] = []
            for i in 1...max(count, 1) {
                if stopRequested { add("止めるボタンが押されたので、くり返しをやめます"); break }
                add("―― 送るだけ(フィルムは使いません) \(i)/\(count) 回目 ――")
                let r = connectAndRun(job, sendPreamble: sendPreamble)
                if let t = r.connectSeconds { times.append(String(format: "%.1f", t)) }
                if r.ok { ok += 1 }
                add("\(i)回目: " + r.summary)
                Thread.sleep(forTimeInterval: 3.0)
            }
            setResult("送るだけを \(count) 回試し、\(ok) 回成功しました(フィルムは使っていません)。Link+ につながるまでの秒数: " + (times.isEmpty ? "なし" : times.joined(separator: "・")))
            return
        }
        let r = connectAndRun(job, sendPreamble: sendPreamble)
        setResult(r.summary)
    }

    private var stopRequested = false

    /// Link+ につないで1回分の仕事をし、切る。つながるまでの秒数も返す。
    private func connectAndRun(_ job: LPJob, sendPreamble: Bool) -> (ok: Bool, summary: String, connectSeconds: Double?) {
        let ble = LinkPlusBLE()
        ble.onLog = { [weak self] line in self?.add(line) }
        self.ble = ble
        var out: (ok: Bool, summary: String, connectSeconds: Double?) = (false, "", nil)
        do {
            let t0 = Date()
            try ble.connect(timeout: 40)
            let secs = Date().timeIntervalSince(t0)
            out.connectSeconds = secs
            add(String(format: "Link+ につながるまで %.1f 秒", secs))
            var opts = LinkPlusClient.Options()
            opts.sendPreamble = sendPreamble
            let client = LinkPlusClient(transport: ble, options: opts) { [weak self] line in self?.add(line) }
            self.client = client
            let result = try client.run(job)
            out.ok = true
            out.summary = result.summary
        } catch {
            out.summary = "失敗しました。\(error)"
        }
        ble.disconnect()
        self.client = nil
        self.ble = nil
        return out
    }

    func stop() {
        stopRequested = true
        client?.abort("止めるボタンが押されました")
        ble?.disconnect()
    }

    func copyLog() {
        UIPasteboard.general.string = lines.joined(separator: "\n")
    }
}
