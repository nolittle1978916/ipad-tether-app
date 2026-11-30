import SwiftUI
import UIKit

/// テスト10: カメラとつなぎっぱなしにできるか(切れたら自動でつなぎ直すか)と、
/// カメラとつないだまま Link+ に画像を送れるか(印刷はしない)を調べる。フィルムは使わない。
final class Test10Lab: ObservableObject, @unchecked Sendable {
    @Published var lines: [String] = []
    @Published var isRunning = false
    @Published var phaseText = "まだ始めていません"
    @Published var phaseColor: Color = .gray
    @Published var connectedSince: Date?
    @Published var image: UIImage?
    @Published var imageNote = ""
    @Published var lastPhotoData: Data?
    @Published var receivedCount = 0
    @Published var summary = ""

    private var keeper: CameraKeeper?
    private var handshake: TetherHandshake?
    private var hostHint = ""
    private var startedAt = Date()

    // このアプリ専用の、決まった識別番号(16バイト)。テスト7と同じ
    private static let guid: [UInt8] = [0x69, 0x50, 0x61, 0x64, 0x4D, 0x69, 0x6E, 0x69, 0x54, 0x65, 0x74, 0x68, 0x65, 0x72, 0x00, 0x01]

    func add(_ line: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.lines.append(line)
            if self.lines.count > 3000 { self.lines.removeFirst(self.lines.count - 3000) }
        }
    }

    /// 時刻つきで記録する(アプリが裏に回った、など)
    func note(_ text: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        add("[\(f.string(from: Date()))] " + text)
    }

    func start() {
        guard !isRunning else { return }
        lines = []
        image = nil
        imageNote = ""
        receivedCount = 0
        summary = ""
        connectedSince = nil
        isRunning = true
        startedAt = Date()
        Task { @MainActor in ScreenAwake.hold("test10") }
        note("テスト10を始めます。この版では、カメラが名乗ったあとも待ち受けを閉じません")
        let k = CameraKeeper(options: CameraKeeper.Options(guid: Test10Lab.guid))
        k.discover = { [weak self] found, gaveUp in
            DispatchQueue.main.async {
                guard let self = self, self.isRunning else { return }
                // 探すたびに新しい「出会い係」を作る(前の回の知らせと混ざらないように)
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
        k.onPhase = { [weak self, weak k] phase in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch phase {
                case .stopped:
                    self.phaseText = "止まっています"; self.phaseColor = .gray; self.connectedSince = nil
                case .searching:
                    self.phaseText = "カメラを探しています"; self.phaseColor = .yellow; self.connectedSince = nil
                case .connecting:
                    self.phaseText = "カメラと挨拶しています"; self.phaseColor = .yellow
                case .connected:
                    self.phaseText = "つながっています(撮影できます)"; self.phaseColor = .green; self.connectedSince = Date()
                case .waitingRetry(let s):
                    self.phaseText = String(format: "切れました。%.0f 秒後につなぎ直します", s); self.phaseColor = .orange; self.connectedSince = nil
                }
                self.summary = k?.summaryText() ?? self.summary
            }
        }
        k.onImage = { [weak self, weak k] data, note in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.image = UIImage(data: data)
                self.lastPhotoData = data
                self.imageNote = note
                self.receivedCount += 1
                self.summary = k?.summaryText() ?? self.summary
            }
        }
        keeper = k
        k.start()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        keeper?.stop()
        keeper = nil
        Task { @MainActor in ScreenAwake.release("test10") }
    }

    /// アプリが前に戻ってきたとき
    func nudge() { keeper?.nudge() }

    func copyLog() {
        UIPasteboard.general.string = lines.joined(separator: "\n")
    }
}

struct Test10View: View {
    @ObservedObject var lab: Test10Lab
    @StateObject private var printLab = PrintLab()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("テスト10:つなぎっぱなしの確認(フィルムは使いません)").font(.title2).bold()
            Text("このアプリの版: \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")").font(.footnote)
            Text("カメラとつないだままにして、切れても自動でつなぎ直すか、カメラとつないだまま Link+ に画像を送れるかを調べます。Link+ には「送るだけ」で、印刷の命令は送りません。カメラの設定を変える命令も、写真を消す命令も使いません。")
            HStack {
                Button("始める") { lab.start() }
                    .buttonStyle(.borderedProminent)
                    .disabled(lab.isRunning)
                Button("止める") { lab.stop() }
                    .buttonStyle(.bordered)
                    .disabled(!lab.isRunning)
                Button("記録をコピー") {
                    var all = lab.lines
                    if !printLab.lines.isEmpty {
                        all.append("==== Link+(送るだけ)の記録 ====")
                        all.append(contentsOf: printLab.lines)
                    }
                    UIPasteboard.general.string = all.joined(separator: "\n")
                }
                .buttonStyle(.bordered)
            }
            HStack(spacing: 8) {
                Circle().fill(lab.phaseColor).frame(width: 16, height: 16)
                Text(lab.phaseText).bold()
            }
            if let since = lab.connectedSince {
                TimelineView(.periodic(from: since, by: 1)) { ctx in
                    Text("つながっている時間: \(Int(ctx.date.timeIntervalSince(since))) 秒")
                }
            }
            if !lab.summary.isEmpty {
                Text(lab.summary).font(.footnote)
            }
            Text("受け取った写真: \(lab.receivedCount) 枚")
            if let img = lab.image {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 300)
                Text(lab.imageNote).font(.footnote)
            }

            Divider()
            Text("カメラとつないだまま、Link+ に送る(印刷しない)").font(.headline)
            Text("上の「始める」で緑になってから押してください。最後に受け取った写真(まだ無ければテスト画像)を Design Print 用の画像にして、Link+ に3回「送るだけ」をします。フィルムは減りません。送っている間にカメラで1枚撮って、写真が届くかも見てください。")
            HStack {
                Button("Link+ に3回送るだけ(フィルムは使いません)") {
                    let src = lab.lastPhotoData ?? PrintImage.makeTestChart(portrait: false)
                    lab.note("Link+ に3回送るだけ、を始めます")
                    printLab.run(.sendOnlyRepeat(.design, 3), source: src, sendPreamble: false)
                }
                .buttonStyle(.borderedProminent)
                .disabled(printLab.isRunning)
                Button("止める") { printLab.stop() }
                    .buttonStyle(.bordered)
                    .disabled(!printLab.isRunning)
            }
            if !printLab.resultText.isEmpty {
                Text(printLab.resultText).bold()
            }
            ForEach(Array(printLab.lines.suffix(40).enumerated()), id: \.offset) { item in
                Text(item.element).font(.system(.footnote, design: .monospaced))
            }

            Divider()
            Text("記録(新しいものが下。画面には最後の300行だけ出します。「記録をコピー」では全部コピーします)").font(.footnote)
            ForEach(Array(lab.lines.suffix(300).enumerated()), id: \.offset) { item in
                Text(item.element).font(.system(.footnote, design: .monospaced))
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard lab.isRunning else { return }
            switch phase {
            case .active:
                lab.note("アプリが前に戻りました")
                lab.nudge()
            case .inactive:
                lab.note("アプリが一時的に止まりました(通知センターなど)")
            case .background:
                lab.note("アプリが裏に回りました(この間は写真を受け取れません)")
            @unknown default:
                break
            }
        }
    }
}
