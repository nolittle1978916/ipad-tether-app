import SwiftUI

// 操作レール(仕様書 v2.1 §3.1・§3.3): 画面の右端、幅68。丸いボタン(主56・副48、間隔12)と、下に小さな名前(10pt・字間1.4)。
// 切断はレールの末端に、ほかのボタンから32以上離して置く(押し間違い防止)。

/// 丸いボタンの形。押すと 0.96 倍に縮んで明るくなる(押して120ms、離して200ms)
struct RailButtonStyle: ButtonStyle {
    var main = false
    var destructive = false
    var big = false

    func makeBody(configuration: Configuration) -> some View {
        RailButtonBody(configuration: configuration, main: main, destructive: destructive, big: big)
    }
}

private struct RailButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let main: Bool
    let destructive: Bool
    let big: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let size = big ? Kizai.bigButton : (main ? Kizai.mainButton : Kizai.subButton)
        configuration.label
            .font(.system(size: big ? 32 : (main ? 22 : 19), weight: .semibold))
            .foregroundStyle(main ? (isEnabled ? Kizai.accentInk : Kizai.textSecondary)
                             : (destructive ? Color(red: 0.92, green: 0.34, blue: 0.34) : (isEnabled ? Kizai.textPrimary : Kizai.textSecondary)))
            .frame(width: size, height: size)
            .background(Circle().fill(main ? (isEnabled ? Kizai.amber : Kizai.railButton) : Kizai.railButton))
            .overlay(Circle().stroke(main ? Color.clear : Kizai.line, lineWidth: 1))
            .shadow(color: main && isEnabled ? Kizai.amber.opacity(0.35) : .clear, radius: 10)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .brightness(configuration.isPressed ? 0.08 : 0)
            .animation(configuration.isPressed ? .easeOut(duration: 0.12) : .easeOut(duration: 0.2), value: configuration.isPressed)
            .contentShape(Circle())
    }
}

/// 丸いボタンと、その下の名前
struct RailItem: View {
    let title: String
    let icon: String
    var main = false
    var destructive = false
    /// 大きいボタン(印刷・ライブに戻る)
    var big = false
    /// 絵の色を変える(ライブに戻るの赤い丸)
    var tint: Color? = nil
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    @Environment(\.turned) private var turned

    var body: some View {
        if turned {
            // 縦向き(回した画面)でも、見る人には横向きと同じ並び(丸の下に横書きの名前)に見えるよう、
            // ボタンと名前をひとかたまりで反時計回りに90度もどす(NOLI さん 2026-12-04)
            SwapSize {
                item(spacing: 2)
                    .environment(\.turned, false)
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: Kizai.railWidth)
        } else {
            item(spacing: 4)
                .frame(width: Kizai.railWidth)
        }
    }

    private func item(spacing: CGFloat) -> some View {
        VStack(spacing: spacing) {
            Button(action: action) {
                if let t = tint { TIcon(icon).foregroundStyle(isEnabled ? t : Kizai.textSecondary) } else { TIcon(icon) }
            }
                .buttonStyle(RailButtonStyle(main: main, destructive: destructive, big: big))
                .accessibilityLabel(title)
            TText(title)
                .font(.system(size: big ? 13 : 10, weight: .semibold))
                .kerning(1.4)
                .foregroundStyle(isEnabled ? Kizai.railLabel : Kizai.railLabel.opacity(0.5))
                .lineLimit(1)
                .fixedSize()
        }
        .fixedSize()
    }
}

/// 右端のレール
/// 12/6 NOLI さん「縦の時のメニューバーの表示順をさかさまに」: 縦向き(回した画面)では、列の並びを上下逆にする。
/// 列全体を上下に裏返し、中の1つ1つをもう一度裏返して元の向きにもどす(並びの順番だけが逆になる)
extension View {
    func railFlip(_ on: Bool) -> some View { scaleEffect(x: 1, y: on ? -1 : 1) }
}

struct Rail: View {
    @Environment(\.railLeft) private var railLeft
    @Environment(\.turned) private var turned
    @ObservedObject var model: AppModel
    @ObservedObject var camera: CameraService
    @ObservedObject var printer: PrintService
    @Binding var confirmDisconnect: Bool

    var body: some View {
        VStack(spacing: 12) {
            top
            Spacer(minLength: 12)
            // 0.21.3(45) NOLI さん「撮影時やプレビューでも電池の残りとあと何枚印刷できるかを出して」
            RailLinkGauges(printer: printer)
            Spacer().frame(height: 16)
            RailItem(title: "設定", icon: "gearshape") { model.showSettings = true }
                .railFlip(turned)
            Spacer().frame(height: 32)   // 切断は、ほかのボタンから離す
            if camera.isOn {
                RailItem(title: "切断", icon: "powerplug", destructive: true) { confirmDisconnect = true }
                    .railFlip(turned)
            } else {
                RailItem(title: "接続", icon: "link") { camera.start() }
                    .railFlip(turned)
            }
        }
        .railFlip(turned)
        .padding(.vertical, 20)
        .frame(width: Kizai.railWidth)
        .frame(maxHeight: .infinity)
        .background(Kizai.railFill)
        .overlay(alignment: railLeft ? .trailing : .leading) { Rectangle().fill(Kizai.line).frame(width: 1) }
    }

    @ViewBuilder
    private var top: some View {
        if model.incomingPreview != nil && !model.isBusy {
            RailUpright {
                VStack(spacing: 6) {
                    ProgressView().controlSize(.regular).tint(Kizai.amberText)
                    TText("受信中").font(.system(size: 10, weight: .semibold)).kerning(1.4).foregroundStyle(Kizai.railLabel)
                }
                .fixedSize()
            }
            .frame(height: Kizai.mainButton + 18)
            .railFlip(turned)
        } else if model.screen == .last, let p = model.shownPhoto {
            let noFilm = printer.filmLeft == 0
            RailItem(title: noFilm ? "NO FILM" : "PRINT", icon: "printer.fill", main: true, big: true) { model.requestPrint([p.id]) }
                .disabled(noFilm || printer.isRunning)
                .railFlip(turned)
            // 切り抜きは印刷の確認画面へ移した(0.21.3(45) NOLI さん「印刷を一度押した後に出して」)
            // 12/6 NOLI さん: 「待機」を「Go LIVE」にして、印刷(PRINT)と同じ大きさに(文字は英語で)
            RailItem(title: "Go LIVE", icon: "circle.fill", big: true, tint: Color(red: 0.92, green: 0.24, blue: 0.24)) { model.backToWaiting() }
                .railFlip(turned)
            RailItem(title: "一覧", icon: "square.grid.2x2") { model.showBrowser = true }
                .railFlip(turned)
        } else {
            RailItem(title: "一覧", icon: "square.grid.2x2") { model.showBrowser = true }
                .disabled(model.store.photos.isEmpty)
                .railFlip(turned)
        }
    }
}

/// 写真の上に重ねる小さな状態の行(写真のふちから24以上内側。仕様書 §3.3)
struct StatusOverlay: View {
    @ObservedObject var model: AppModel
    @ObservedObject var camera: CameraService
    @ObservedObject var printer: PrintService
    var photo: StoredPhoto?
    @State private var blink = false

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 6) {
                Circle().fill(dotColor).frame(width: 8, height: 8)
                    .opacity(searching && blink ? 0.25 : 1)
                    .animation(searching ? .easeInOut(duration: 0.8).repeatForever(autoreverses: true) : .default, value: blink)
                TText("カメラ \(camera.state.shortText)")
            }
            TText(linkText).foregroundStyle(linkColor)
            if let p = photo {
                TText("\(p.receivedAt.jaTime) 受信")
                if model.libraryNote == "写真アプリにも保存しました" {
                    TText("保存済み ✓")
                } else if !model.libraryNote.isEmpty {
                    TText("保存できません").foregroundStyle(.orange)
                }
            }
        }
        .font(Kizai.gauge(12, weight: .medium))
        .foregroundStyle(Color(red: 0xE9 / 255.0, green: 0xE7 / 255.0, blue: 0xE2 / 255.0))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Capsule().fill(Color.black.opacity(0.45)))
        .onAppear { blink = true }
    }

    private var searching: Bool { camera.state == .searching || camera.state == .connecting }

    private var dotColor: Color {
        switch camera.state {
        case .connected: return .green
        case .searching, .connecting: return Kizai.amber
        case .cameraOff: return Color(red: 0.92, green: 0.34, blue: 0.34)
        default: return .gray
        }
    }

    private var linkText: String {
        if !printer.infoError.isEmpty { return "Link+ 見つからない" }
        guard printer.filmLeft != nil || printer.batteryPercent != nil else { return "Link+ —" }
        let f = printer.filmLeft.map { $0 <= 0 ? "フィルムなし" : "フィルム\($0)枚" } ?? "フィルム?"
        let b = printer.batteryPercent.map { "\($0)%" } ?? "?"
        return "Link+ \(f) \(b)"
    }

    private var linkColor: Color {
        let a = PrinterLevels.film(printer.filmLeft), b = PrinterLevels.battery(printer.batteryPercent, charging: printer.charging)
        if a == .critical || b == .critical { return Color(red: 0.92, green: 0.34, blue: 0.34) }
        if a == .veryLow || b == .veryLow { return Color(red: 0.95, green: 0.60, blue: 0.29) }
        if a == .low || b == .low { return Color(red: 0.95, green: 0.79, blue: 0.30) }
        return Color(red: 0xE9 / 255.0, green: 0xE7 / 255.0, blue: 0xE2 / 255.0)
    }
}

/// 縦向き(回した画面)のとき、中身をひとかたまりで読める向きにもどす(横向きと同じ並びに見せる)
struct RailUpright<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @Environment(\.turned) private var turned

    var body: some View {
        if turned {
            SwapSize {
                content()
                    .environment(\.turned, false)
                    .rotationEffect(.degrees(-90))
            }
        } else {
            content()
        }
    }
}


/// 列の中の Link+ の様子(フィルムの残り枚数と電池)。色は 白→黄→オレンジ→赤(12/1 の決定)。押すと読み直す
struct RailLinkGauges: View {
    @ObservedObject var printer: PrintService
    @Environment(\.turned) private var turned

    var body: some View {
        Button { printer.refreshInfo() } label: {
            VStack(spacing: 8) {
                RailUpright {
                    VStack(spacing: 1) {
                        Text("Link+").font(.system(size: 10, weight: .bold)).foregroundStyle(Kizai.railLabel)
                        if printer.isReadingInfo && printer.infoDate == nil {
                            ProgressView().controlSize(.small).tint(Kizai.railLabel).frame(height: 24)
                        } else {
                            Text(filmText).font(Kizai.gauge(22, weight: .bold)).foregroundStyle(color(film))
                                .minimumScaleFactor(0.6).lineLimit(1)
                        }
                        Text(off ? "見つからない" : "のこり").minimumScaleFactor(0.7).lineLimit(1).font(.system(size: 10, weight: .semibold)).foregroundStyle(Kizai.railLabel)
                    }
                    .frame(width: 60, height: 56)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(film == .critical ? Color.red : Color.clear))
                }
                .railFlip(turned)
                RailUpright {
                    VStack(spacing: 2) {
                        Image(systemName: off ? "powersleep" : (printer.charging ? "bolt.fill" : batteryIcon))
                            .font(.system(size: 16, weight: .semibold))
                        Text(off ? "—" : (printer.batteryPercent.map { "\($0)%" } ?? "—"))
                            .font(Kizai.gauge(15, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7)
                        Text(printer.charging && !off ? "充電中" : "電池").font(.system(size: 10, weight: .semibold)).foregroundStyle(Kizai.railLabel)
                    }
                    .foregroundStyle(printer.charging && !off ? Color.green : color(battery))
                    .frame(width: 60, height: 56)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(battery == .critical ? Color.red : Color.clear))
                }
                .railFlip(turned)
            }
        }
        .buttonStyle(.plain)
        .disabled(printer.isRunning)
        .frame(width: Kizai.railWidth)
        .accessibilityLabel("Link+ のフィルムの残りと電池。押すと読み直します")
    }

    private var film: LevelStage { off ? .unknown : PrinterLevels.film(printer.filmLeft) }
    private var battery: LevelStage { off ? .unknown : PrinterLevels.battery(printer.batteryPercent, charging: printer.charging) }

    /// 最後に読みに行って見つからなかった(電源が切れている、など)。前の数字は古いので出さない
    private var off: Bool { !printer.infoError.isEmpty }

    private var filmText: String {
        guard !off, let n = printer.filmLeft else { return "—" }
        return "\(max(n, 0))枚"
    }

    /// 白(ふつう)→黄→オレンジ→赤。赤のときは赤い地に白い字
    private func color(_ st: LevelStage) -> Color {
        switch st {
        case .unknown: return Kizai.railLabel
        case .normal: return Kizai.textPrimary
        case .low: return Color(red: 0.95, green: 0.79, blue: 0.30)
        case .veryLow: return Color(red: 0.95, green: 0.60, blue: 0.29)
        case .critical: return .white
        }
    }

    private var batteryIcon: String {
        guard let p = printer.batteryPercent else { return "battery.0percent" }
        if p >= 88 { return "battery.100percent" }
        if p >= 63 { return "battery.75percent" }
        if p >= 38 { return "battery.50percent" }
        if p >= 13 { return "battery.25percent" }
        return "battery.0percent"
    }
}
