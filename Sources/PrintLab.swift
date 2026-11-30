import SwiftUI
import UIKit

/// テスト9: Link+ に画像を送って印刷する(工程7 ゲートB・D)。
final class PrintLab: ObservableObject, @unchecked Sendable {
    enum Action {
        case preview(PrintMode)
        case info
        case sendOnly(PrintMode)
        case print(PrintMode)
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

    func run(_ action: Action, source: Data?, sendPreamble: Bool) {
        guard !isRunning else { return }
        lines = []
        resultText = ""
        isRunning = true
        // 通信のあいだ、iPad が画面を暗くしてアプリが止まらないようにする
        Task { @MainActor in UIApplication.shared.isIdleTimerDisabled = true }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            self.work(action, source: source, sendPreamble: sendPreamble)
            DispatchQueue.main.async { self.isRunning = false }
            Task { @MainActor in UIApplication.shared.isIdleTimerDisabled = false }
        }
    }

    private func setResult(_ s: String) {
        add("結果: " + s)
        DispatchQueue.main.async { [weak self] in self?.resultText = s }
    }

    private func work(_ action: Action, source: Data?, sendPreamble: Bool) {
        var job: LPJob = .infoOnly
        var mode: PrintMode?
        switch action {
        case .info:
            break
        case .preview(let m), .sendOnly(let m), .print(let m):
            mode = m
        }
        if let m = mode {
            guard let src = source else {
                setResult("元になる画像がありません(カメラから受け取った写真が、まだありません)")
                return
            }
            do {
                let prep = try PrintImage.prepare(source: src, mode: m)
                add("送る画像(\(m.label)): " + prep.note)
                let image = UIImage(data: prep.jpeg)
                DispatchQueue.main.async { [weak self] in
                    self?.preview = image
                    self?.previewNote = "\(m.label) 用 \(prep.width)×\(prep.height) / \(prep.jpeg.count / 1000) KB"
                }
                let bytes = [UInt8](prep.jpeg)
                switch action {
                case .sendOnly: job = .sendOnly(jpeg: bytes, design: m == .design)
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

        let ble = LinkPlusBLE()
        ble.onLog = { [weak self] line in self?.add(line) }
        self.ble = ble
        do {
            try ble.connect(timeout: 40)
            var opts = LinkPlusClient.Options()
            opts.sendPreamble = sendPreamble
            let client = LinkPlusClient(transport: ble, options: opts) { [weak self] line in self?.add(line) }
            self.client = client
            let result = try client.run(job)
            setResult(result.summary)
        } catch {
            setResult("失敗しました。\(error)")
        }
        ble.disconnect()
        self.client = nil
        self.ble = nil
    }

    func stop() {
        client?.abort("止めるボタンが押されました")
        ble?.disconnect()
    }

    func copyLog() {
        UIPasteboard.general.string = lines.joined(separator: "\n")
    }
}
