import SwiftUI
import PhotosUI

/// テスト9の画面。Link+ に画像を送って、印刷できるかを調べる。
struct PrintTestView: View {
    @ObservedObject var lab: TetherLab
    @StateObject private var printLab = PrintLab()
    @State private var printSource = 0
    @State private var printModeIndex = 0
    @State private var pickedItem: PhotosPickerItem?
    @State private var pickedData: Data?
    @State private var showPrintButton = false
    @State private var showPrintConfirm = false
    @State private var usePreamble = false
    @State private var correctionIndex = 0

    private var currentMode: PrintMode { printModeIndex == 0 ? .simple : .design }
    private var currentCorrection: PrintCorrection { PrintCorrection(rawValue: correctionIndex) ?? .none }

    private func currentSource() -> Data? {
        switch printSource {
        case 0: return PrintImage.makeTestChart(portrait: false)
        case 1: return PrintImage.makeTestChart(portrait: true)
        case 2: return lab.lastPhotoData
        default: return pickedData
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("テスト9:Link+ に画像を送って、印刷できるか").font(.title2).bold()
            Text("このアプリの版: \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")").font(.footnote)
            Text("Link+ の電源を入れ、iPhone の公式アプリは閉じて(できれば iPhone の Bluetooth もオフにして)から使います。まず①で、つながるか・フィルムの残りが読めるかを調べます。②は、画像を最後まで送りますが、印刷の実行は送らないので、フィルムは減りません(プリンターが画像を受け取れるかを確かめられます)。③だけが、実際に印刷してフィルムを1枚使います。③のボタンは、下のスイッチをオンにすると出ます。")
            sourceSection
            Picker("印刷の種類", selection: $printModeIndex) {
                Text("シンプル(600×800)").tag(0)
                Text("Design Print(600×1600)").tag(1)
            }
            .pickerStyle(.segmented)
            correctionSection
            buttonsSection
            resultSection
        }
        .onChange(of: pickedItem) { _, newItem in
            guard let item = newItem else { return }
            Task {
                if let d = try? await item.loadTransferable(type: Data.self) {
                    await MainActor.run { pickedData = d }
                }
            }
        }
        .alert("フィルムを1枚使います", isPresented: $showPrintConfirm) {
            Button("印刷する", role: .destructive) {
                printLab.run(.print(currentMode), source: currentSource(), sendPreamble: usePreamble, correction: currentCorrection)
            }
            Button("やめる", role: .cancel) {}
        } message: {
            Text("\(currentMode.label)・色の補正「\(currentCorrection.label)」で印刷します。フィルムは1枚約120円です。よろしいですか?")
        }
    }

    private var sourceSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("印刷する絵", selection: $printSource) {
                Text("テスト画像(横長)").tag(0)
                Text("テスト画像(縦長)").tag(1)
                Text("カメラの最後の写真").tag(2)
                Text("写真アプリから").tag(3)
            }
            .pickerStyle(.segmented)
            if printSource == 0 || printSource == 1 {
                Text("向き・色・細かさを見るための図です。上下左右の文字と、4隅の色つき四角(左上=赤・右上=緑・左下=青・右下=黄)が入っています。")
                    .font(.footnote)
            } else if printSource == 2 {
                Text(lab.lastPhotoData == nil
                     ? "まだ受け取った写真がありません。テスト7・8でカメラから写真を受け取ると、ここで使えます。"
                     : "最後に受け取った写真を使います。")
                    .font(.footnote)
            } else {
                PhotosPicker(selection: $pickedItem, matching: .images) {
                    Text(pickedData == nil ? "写真を選ぶ" : "写真を選びなおす")
                }
                .buttonStyle(.bordered)
                Text(pickedData == nil ? "まだ選んでいません。" : "選んだ写真を使います。")
                    .font(.footnote)
            }
        }
    }

    private var correctionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("色の補正(テスト12)").font(.headline)
            Picker("色の補正", selection: $correctionIndex) {
                ForEach(PrintCorrection.allCases) { c in
                    Text(c.label).tag(c.rawValue)
                }
            }
            .pickerStyle(.menu)
            if currentCorrection == .sheet {
                Text("同じ写真を4つ、すき間なしで並べた絵を1枚のフィルムに印刷します(文字や枠は入りません)。写真が正しい向きに見えるようにフィルムを持ったとき、左上=補正なし、右上=弱、左下=中、右下=強です。1枚で4つを見比べられます。「写真アプリから」で、色の分かりやすい写真(空・緑・肌の色が入ったもの)を選ぶのがおすすめです。")
                    .font(.footnote)
            } else if currentCorrection == .none {
                Text("今までと同じ(補正をかけません)。")
                    .font(.footnote)
            } else {
                Text("明るい所をやわらげ、色を少し濃くし、赤紫がかりを少し打ち消します。弱・中・強は、その強さの違いです。")
                    .font(.footnote)
            }
        }
    }

    private var buttonsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button("送る画像を作って見る(プリンターにはつなぎません)") {
                printLab.run(.preview(currentMode), source: currentSource(), sendPreamble: usePreamble, correction: currentCorrection)
            }
            .buttonStyle(.bordered)
            .disabled(printLab.isRunning)
            Button("① Link+ につないで、情報を読む(フィルムは使いません)") {
                printLab.run(.info, source: nil, sendPreamble: usePreamble)
            }
            .buttonStyle(.borderedProminent)
            .disabled(printLab.isRunning)
            Button("② 画像を送るだけ(印刷しない・フィルムは使いません)") {
                printLab.run(.sendOnly(currentMode), source: currentSource(), sendPreamble: usePreamble, correction: currentCorrection)
            }
            .buttonStyle(.borderedProminent)
            .disabled(printLab.isRunning)
            Toggle("③ 実際に印刷するボタンを出す(フィルムを使います)", isOn: $showPrintButton)
            if showPrintButton {
                Button("③ 印刷する(フィルム1枚)") { showPrintConfirm = true }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(printLab.isRunning)
            }
            Toggle("公式アプリと同じ「前準備」も送る(②でうまくいかないときだけオン)", isOn: $usePreamble)
            HStack {
                Button("止める") { printLab.stop() }
                    .buttonStyle(.bordered)
                    .disabled(!printLab.isRunning)
                CopyButton("記録をコピー") { printLab.copyLog() }
                    .buttonStyle(.bordered)
            }
        }
    }

    private var resultSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !printLab.resultText.isEmpty {
                Text(printLab.resultText).bold()
            }
            if let img = printLab.preview {
                Text("プリンターに送る画像(\(printLab.previewNote))").font(.footnote)
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 360)
                    .border(Color.gray)
            }
            ForEach(Array(printLab.lines.enumerated()), id: \.offset) { item in
                Text(item.element)
                    .font(.system(.footnote, design: .monospaced))
            }
        }
    }
}
