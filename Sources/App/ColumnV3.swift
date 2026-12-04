import SwiftUI

// 案C(デザイン仕様書 v3、2026-12-04 に NOLI さんが受け取った案)の右の操作列。幅130。
// 上から: カメラの状態 → フィルム・電池の数字 → 状況の枠(または赤い警告帯) → 四角いボタン(96×76)→ 印刷キー(96×104)
//        → 受信時刻・保存 → 新着(96×44)→ 設定(96×44)。
// ボタンの名前は縦書き。iPad を縦にしたときも、列は同じ辺(下)のまま、文字だけ読める向きにする(Turned.swift の仕組み)。

/// 縦書きの名前。横向きの画面では1文字ずつ縦に並べ、回した画面では TText(見る人には縦書き)にする
struct VLabel: View {
    let text: String
    @Environment(\.turned) private var turned

    init(_ text: String) { self.text = text }

    var body: some View {
        if turned {
            TText(text)
        } else {
            VStack(spacing: -1) {
                ForEach(Array(text.enumerated()), id: \.offset) { _, ch in
                    Text(String(ch))
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
        }
    }
}

/// 案Cの四角いボタン(副操作 96×76・角丸5、設定 96×44、切断は赤い枠)。押すと面の色が変わる
struct ColumnButtonStyle: ButtonStyle {
    enum Kind { case sub, confirm, destructive, settings, newArrival }
    var kind: Kind = .sub
    var height: CGFloat = 76

    func makeBody(configuration: Configuration) -> some View {
        ColumnButtonBody(configuration: configuration, kind: kind, height: height)
    }
}

private struct ColumnButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: ColumnButtonStyle.Kind
    let height: CGFloat
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let fg: Color = !isEnabled ? Kizai.textSecondary.opacity(0.6)
            : (kind == .destructive ? Kizai.stRed : (kind == .confirm || kind == .newArrival ? Kizai.amberText : Kizai.textPrimary))
        let stroke: Color = !isEnabled ? Kizai.line
            : (kind == .destructive ? Kizai.stRed.opacity(0.8) : (kind == .confirm || kind == .newArrival ? Kizai.amberText.opacity(0.8) : Kizai.line))
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(fg)
            .frame(width: 96, height: height)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(configuration.isPressed ? Kizai.pressSurface : (kind == .confirm && isEnabled ? Kizai.amber.opacity(0.12) : Kizai.bgBase)))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).stroke(stroke, lineWidth: 1))
            .animation(configuration.isPressed ? .none : .easeOut(duration: 0.1), value: configuration.isPressed)
            .contentShape(Rectangle())
    }
}

/// 案Cの印刷キー(96×104・角丸14)。押すと一段濃い琥珀色
struct PrintKeyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PrintKeyBody(configuration: configuration)
    }
}

private struct PrintKeyBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .font(.system(size: 21, weight: .bold))
            .foregroundStyle(isEnabled ? Kizai.accentInk : Kizai.textSecondary)
            .frame(width: 96, height: 104)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isEnabled ? (configuration.isPressed ? Kizai.amberPressed : Kizai.amber) : Kizai.bgBase))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(isEnabled ? Color.clear : Kizai.line, lineWidth: 1))
            .animation(configuration.isPressed ? .none : .easeOut(duration: 0.1), value: configuration.isPressed)
            .contentShape(Rectangle())
    }
}

/// 絵(左)と縦書きの名前(右)
private struct IconVLabel: View {
    let icon: String
    let text: String
    var iconSize: CGFloat = 19

    var body: some View {
        HStack(spacing: 12) {
            TIcon(icon).font(.system(size: iconSize, weight: .regular))
            VLabel(text)
        }
    }
}

/// 案Cの右の操作列
struct ColumnV3: View {
    @Environment(\.railLeft) private var railLeft
    @ObservedObject var model: AppModel
    @ObservedObject var camera: CameraService
    @ObservedObject var printer: PrintService
    @ObservedObject var store: PhotoStore
    /// 「接続を切る」を1回押したあと(列の中で確かめる。仕様書 v3 画面02)
    @Binding var confirmDisconnect: Bool
    @State private var blink = false

    private var onPhoto: Bool { model.screen == .last && model.shownPhoto != nil && model.incomingPreview == nil }

    var body: some View {
        VStack(spacing: 6) {
            cameraBlock
            levels
            statusBox
            buttons
            Spacer(minLength: 4)
            info
            newArrivalBox
            Button { model.showSettings = true } label: { IconVLabelH(icon: "slider.horizontal.3", text: "設定") }
                .buttonStyle(ColumnButtonStyle(kind: .settings, height: 44))
                .accessibilityLabel("設定")
        }
        .padding(.top, 14)
        .padding(.bottom, 8)
        .frame(width: Kizai.columnWidth)
        .frame(maxHeight: .infinity)
        .background(Kizai.bgRail)
        .overlay(alignment: railLeft ? .trailing : .leading) { Rectangle().fill(Kizai.line).frame(width: 0.75) }
        .onAppear { blink = true }
    }

    // MARK: カメラ

    private var cameraWord: String {
        switch camera.state {
        case .connected: return "接続済み"
        case .searching, .connecting: return "検索中"
        case .cameraOff: return "電源OFF"
        case .retrying: return "つなぎ直し中"
        case .off: return "未接続"
        }
    }

    private var cameraColor: Color {
        switch camera.state {
        case .connected: return Kizai.stNormal
        case .searching, .connecting, .retrying: return Kizai.stYellow
        case .cameraOff: return Kizai.stRed
        case .off: return Kizai.textSecondary
        }
    }

    private var searching: Bool {
        switch camera.state {
        case .searching, .connecting, .retrying: return true
        default: return false
        }
    }

    private var cameraBlock: some View {
        HStack(alignment: .center, spacing: 8) {
            Circle().fill(cameraColor).frame(width: 6, height: 6)
                .opacity(searching && blink ? 0.25 : 1)
                .animation(searching ? .easeInOut(duration: 0.8).repeatForever(autoreverses: true) : .default, value: blink)
            VStack(alignment: .leading, spacing: 1) {
                TText("X-H2").font(.system(size: 14, weight: .bold)).foregroundStyle(Kizai.textPrimary)
                TText(cameraWord).font(.system(size: 11, weight: .medium)).foregroundStyle(cameraColor)
            }
        }
        .frame(width: 96, height: 44, alignment: .leading)
    }

    // MARK: フィルム・電池(分からない値は「—」。0 と書かない)

    private func stageColor(_ s: LevelStage) -> Color {
        switch s {
        case .critical: return Kizai.stRed
        case .veryLow: return Kizai.stOrange
        case .low: return Kizai.stYellow
        case .normal: return Kizai.stNormal
        case .unknown: return Kizai.textSecondary
        }
    }

    private var levels: some View {
        let fs = PrinterLevels.film(printer.filmLeft)
        let bs = PrinterLevels.battery(printer.batteryPercent, charging: printer.charging)
        return HStack(alignment: .bottom, spacing: 6) {
            VStack(alignment: .leading, spacing: 0) {
                TText("フィルム").font(.system(size: 10, weight: .medium)).foregroundStyle(Kizai.textSecondary)
                TText(printer.filmLeft.map { String(format: "%02d", max(0, $0)) } ?? "—")
                    .font(Kizai.gauge(24, weight: .medium)).foregroundStyle(stageColor(fs))
            }
            VStack(alignment: .leading, spacing: 0) {
                TText(printer.charging ? "電池 充電中" : "電池").font(.system(size: 10, weight: .medium)).foregroundStyle(Kizai.textSecondary)
                    .lineLimit(1).fixedSize()
                TText(printer.batteryPercent.map { "\($0)%" } ?? "—")
                    .font(Kizai.gauge(18, weight: .medium)).foregroundStyle(stageColor(bs))
            }
        }
        .frame(width: 104, height: 50, alignment: .leading)
    }

    // MARK: 状況の枠(赤い警告があるときは、幅いっぱいの赤い帯)

    @ViewBuilder
    private var statusBox: some View {
        if let w = PrinterLevels.warning(film: printer.filmLeft, battery: printer.batteryPercent, charging: printer.charging), !confirmDisconnect {
            VStack(spacing: 2) {
                TText(printer.filmLeft == 0 ? "フィルム0枚" : (PrinterLevels.film(printer.filmLeft) == .critical ? "フィルム残り少" : "電池残り少"))
                    .font(.system(size: 14, weight: .bold))
                TText(printer.filmLeft == 0 ? "交換してください" : (w.title.contains("電池") && PrinterLevels.film(printer.filmLeft) != .critical ? "充電してください" : "替えを用意"))
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(.white)
            .frame(width: Kizai.columnWidth, height: 72)
            .background(Kizai.alertBand)
        } else {
            VStack(spacing: 3) {
                ForEach(Array(statusLines.enumerated()), id: \.offset) { i, line in
                    TText(line)
                        .font(i == 0 ? .system(size: 12, weight: .semibold) : Kizai.gauge(i == 1 && statusIsNumber ? 17 : 11, weight: .medium))
                        .foregroundStyle(i == 0 ? Kizai.textSecondary : Kizai.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .frame(width: 96, height: 72)
        }
    }

    private var statusIsNumber: Bool {
        printer.isRunning || onPhoto
    }

    private var statusLines: [String] {
        if confirmDisconnect { return ["カメラとの", "接続を", "切りますか"] }
        if printer.isRunning { return ["印刷中", "\(max(printer.current, 1)) / \(max(printer.total, 1))"] }
        if model.incomingPreview != nil { return ["受信中", "写真が", "届いています"] }
        if onPhoto, let p = model.shownPhoto, let i = store.photos.firstIndex(where: { $0.id == p.id }) {
            return ["写真", String(format: "%02d / %02d", i + 1, store.photos.count)]
        }
        switch camera.state {
        case .connected: return ["撮影待ち", "カメラで", "撮影"]
        case .searching, .connecting, .retrying: return ["カメラを", "検索中"]
        case .cameraOff: return ["カメラの", "電源OFF"]
        case .off: return ["カメラと", "未接続"]
        }
    }

    // MARK: ボタン

    @ViewBuilder
    private var buttons: some View {
        if confirmDisconnect {
            Button { confirmDisconnect = false } label: { IconVLabel(icon: "arrow.left", text: "戻る") }
                .buttonStyle(ColumnButtonStyle(kind: .confirm))
            TText("自動受信を", wrapAt: 8).font(.system(size: 11)).foregroundStyle(Kizai.textSecondary)
            TText("停止します").font(.system(size: 11)).foregroundStyle(Kizai.textSecondary)
            Spacer().frame(height: 12)
            Button {
                confirmDisconnect = false
                camera.stop()
            } label: { VLabel("接続を切る") }
                .buttonStyle(ColumnButtonStyle(kind: .destructive, height: 104))
        } else if onPhoto, let p = model.shownPhoto {
            Button { model.cropTarget = p } label: { IconVLabel(icon: "crop", text: "切り抜き") }
                .buttonStyle(ColumnButtonStyle())
            Button { model.showBrowser = true } label: { IconVLabel(icon: "square.grid.2x2", text: "写真一覧") }
                .buttonStyle(ColumnButtonStyle())
            Button { model.backToWaiting() } label: { IconVLabel(icon: "camera.viewfinder", text: "撮影待ち") }
                .buttonStyle(ColumnButtonStyle())
            Button { model.requestPrint([p.id]) } label: {
                IconVLabel(icon: "printer", text: printer.filmLeft == 0 ? "なし" : (model.simpleMode ? "簡易" : "印刷"), iconSize: 21)
            }
            .buttonStyle(PrintKeyStyle())
            .disabled(printer.filmLeft == 0 || printer.isRunning)
        } else if model.incomingPreview != nil && !model.isBusy {
            ProgressView().controlSize(.regular).tint(Kizai.amberText).frame(height: 76)
        } else {
            Button { if let last = store.photos.last { model.show(last.id) } } label: { IconVLabel(icon: "photo", text: "写真表示") }
                .buttonStyle(ColumnButtonStyle())
                .disabled(store.photos.isEmpty)
            Button { model.showBrowser = true } label: { IconVLabel(icon: "square.grid.2x2", text: "写真一覧") }
                .buttonStyle(ColumnButtonStyle())
                .disabled(store.photos.isEmpty)
            Spacer().frame(height: 8)
            if camera.isOn {
                TText(camera.state == .connected ? "自動受信" : "").font(.system(size: 11)).foregroundStyle(Kizai.textSecondary)
                TText(camera.state == .connected ? "待機中" : "").font(.system(size: 11)).foregroundStyle(Kizai.textSecondary)
                Button { confirmDisconnect = true } label: { VLabel("接続を切る") }
                    .buttonStyle(ColumnButtonStyle(kind: .destructive, height: 104))
            } else {
                Button { camera.start() } label: { IconVLabel(icon: "link", text: "接続") }
                    .buttonStyle(ColumnButtonStyle(kind: .confirm, height: 104))
            }
        }
    }

    // MARK: 受信時刻・保存(列の下、ボタンとは離す)

    @ViewBuilder
    private var info: some View {
        let p: StoredPhoto? = onPhoto ? model.shownPhoto : store.photos.last
        if let p {
            VStack(spacing: 2) {
                TText(onPhoto ? "受信" : "最終").font(.system(size: 11)).foregroundStyle(Kizai.textSecondary)
                TText(p.receivedAt.jaTime).font(Kizai.gauge(13, weight: .medium)).foregroundStyle(Kizai.textPrimary)
                if model.libraryNote == "写真アプリにも保存しました" {
                    TText("保存済み").font(.system(size: 11)).foregroundStyle(Kizai.textSecondary)
                } else if !model.libraryNote.isEmpty {
                    TText("保存できず").font(.system(size: 11)).foregroundStyle(Kizai.stOrange)
                }
            }
            .frame(width: 96)
        }
    }

    // MARK: 新着(独立した 96×44。0枚は空欄、100枚以上は 99+。印刷中は押せない)

    @ViewBuilder
    private var newArrivalBox: some View {
        let n = model.newArrivals.count
        if n > 0 {
            Button { model.goToNewest() } label: {
                HStack(spacing: 8) {
                    TText("新着").font(.system(size: 12, weight: .semibold))
                    TText(n > 99 ? "99+" : "\(n)枚").font(Kizai.gauge(15, weight: .bold))
                }
            }
            .buttonStyle(ColumnButtonStyle(kind: .newArrival, height: 44))
            .disabled(printer.isRunning)
        } else {
            Color.clear.frame(width: 96, height: 44)
        }
    }
}

/// 設定ボタン用(絵と名前を横に並べる。名前は2文字なので縦書き)
private struct IconVLabelH: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(spacing: 14) {
            TIcon(icon).font(.system(size: 16))
            VLabel(text).font(.system(size: 13, weight: .semibold))
        }
    }
}

/// 案Cの撮影待ち(仕様書 v3 画面01): 最後の1枚を中央に小さく。押すと写真の画面
struct WaitingV3: View {
    @ObservedObject var model: AppModel
    @ObservedObject var camera: CameraService
    @ObservedObject var store: PhotoStore

    var body: some View {
        VStack(spacing: 18) {
            if camera.needsManualIP {
                ManualIPWarning(ip: camera.ipText).frame(maxWidth: 640)
            }
            if let last = store.photos.last {
                Button { model.show(last.id) } label: {
                    PhotoImage(photo: last, url: store.url(for: last), maxPixel: 900, showFrame: false)
                        .frame(width: 300, height: 220)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("最後の1枚を開く")
            } else {
                TIcon("camera.viewfinder").font(.system(size: 54, weight: .light)).foregroundStyle(Kizai.textSecondary)
                TText(camera.state == .connected ? "カメラで撮影してください" : camera.state.text)
                    .font(.title2.weight(.semibold)).foregroundStyle(Kizai.textPrimary)
                TText(camera.state == .connected
                      ? "撮ると、ここに写真が出ます。シャッターはカメラで押します。"
                      : "カメラの電源を入れて、テザー撮影の接続セットを選んでください。見つかると自動でつながります。",
                      wrapAt: 20)
                    .font(.body).foregroundStyle(Kizai.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 520)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Kizai.bgBase)
    }
}
