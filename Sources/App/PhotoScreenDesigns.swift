import SwiftUI
import UIKit

/// 写真の画面(G2)の見た目の案。0.21 で NOLI さんに選んでもらうための2案。
/// A: 写真を画面いっぱいに出し、ボタンを写真の上に浮かべる
/// B: 写真を高さいっぱいに出し、ボタンを右(縦向きでは下)の細い列にまとめる
enum PhotoDesign: String {
    case current, a, b

    static var chosen: PhotoDesign {
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-design"), i + 1 < args.count, let d = PhotoDesign(rawValue: args[i + 1]) { return d }
        return PhotoDesign(rawValue: UserDefaults.standard.string(forKey: "photoDesign") ?? "") ?? .current
    }
}

/// 透けたガラスのような背景(iPadOS 26 ではガラス、それより前はすりガラス)
struct GlassBackground: ViewModifier {
    var cornerRadius: CGFloat = 22

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            content.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
    }
}

extension View {
    func glass(_ r: CGFloat = 22) -> some View { modifier(GlassBackground(cornerRadius: r)) }
}

/// 案A・案Bで使う、文字と絵の小さめのボタン
struct ToolButtonStyle: ButtonStyle {
    var prominent = false
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        ToolButtonBody(configuration: configuration, prominent: prominent, compact: compact)
    }
}

private struct ToolButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let prominent: Bool
    let compact: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .font(compact ? .callout.weight(.semibold) : .body.weight(.semibold))
            .labelStyle(compact ? AnyLabelStyle(VerticalToolLabel()) : AnyLabelStyle(TitleAndIconLabelStyle()))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, minHeight: compact ? 58 : 52)
            .padding(.horizontal, 10)
            .foregroundStyle(prominent ? Color.white : (isEnabled ? Color.primary : Color.secondary))
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(prominent ? Color.accentColor.opacity(isEnabled ? 1 : 0.4) : Color.white.opacity(configuration.isPressed ? 0.22 : 0.10))
            )
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct VerticalToolLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 4) {
            configuration.icon.font(.title3)
            configuration.title.font(.caption.weight(.semibold))
        }
    }
}

private struct AnyLabelStyle: LabelStyle {
    private let make: (Configuration) -> AnyView
    init<S: LabelStyle>(_ s: S) { make = { AnyView(s.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}

/// 案A・案Bの印刷ボタン(押せないときの文字は、これまでと同じ)
struct DesignPrintButton: View {
    @ObservedObject var model: AppModel
    @ObservedObject var printer: PrintService
    let ids: [String]
    var compact = false

    var body: some View {
        Button {
            model.requestPrint(ids)
        } label: {
            Label(printer.filmLeft == 0 ? "フィルムがありません" : (model.simpleMode ? "シンプルで印刷" : "印刷"),
                  systemImage: "printer.fill")
        }
        .buttonStyle(ToolButtonStyle(prominent: true, compact: compact))
        .disabled(ids.isEmpty || printer.filmLeft == 0 || printer.isRunning)
    }
}

/// カメラと Link+ の状態を1行に小さくまとめたもの(案Aの写真の上に浮かべる)
struct CompactStatus: View {
    @ObservedObject var camera: CameraService
    @ObservedObject var printer: PrintService

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Circle().fill(camera.state.color).frame(width: 10, height: 10)
                Text(camera.state == .connected ? "カメラ" : camera.state.text)
            }
            Divider().frame(height: 16)
            Button { printer.refreshInfo() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "film")
                    if let f = printer.filmLeft {
                        Text("\(f)")
                            .foregroundStyle(PrinterLevels.film(f).textColor)
                    } else {
                        Text("—")
                    }
                    Image(systemName: printer.charging ? "battery.100.bolt" : "battery.75")
                    if let b = printer.batteryPercent {
                        Text("\(b)%")
                            .foregroundStyle(PrinterLevels.battery(b, charging: printer.charging).textColor)
                    } else {
                        Text("—")
                    }
                }
            }
            .buttonStyle(.plain)
        }
        .font(.subheadline.weight(.semibold).monospacedDigit())
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .glass(18)
    }
}

// MARK: 案A 写真を画面いっぱいに

struct PhotoScreenA: View {
    @EnvironmentObject var model: AppModel
    let photo: StoredPhoto

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PhotoImage(photo: photo, url: model.store.url(for: photo), maxPixel: 2400)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            VStack(spacing: 0) {
                HStack(alignment: .top) {
                    Button {
                        model.backToWaiting()
                    } label: {
                        Image(systemName: "chevron.backward")
                            .font(.title3.weight(.semibold))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .glass(22)
                    CompactStatus(camera: model.camera, printer: model.printer)
                    Spacer()
                    Text(photo.receivedAt.formatted(date: .omitted, time: .shortened))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .glass(18)
                    Button {
                        model.showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.title3.weight(.semibold))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .glass(22)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                LowLevelBanner(model: model, printer: model.printer)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                Spacer()
                HStack(spacing: 10) {
                    Button { model.showBrowser = true } label: { Label("写真一覧", systemImage: "square.grid.2x2") }
                        .buttonStyle(ToolButtonStyle(compact: true))
                    Button { model.cropTarget = photo } label: { Label("切り抜き", systemImage: "crop") }
                        .buttonStyle(ToolButtonStyle(compact: true))
                    DesignPrintButton(model: model, printer: model.printer, ids: [photo.id], compact: true)
                        .frame(minWidth: 150)
                }
                .padding(10)
                .frame(maxWidth: 520)
                .glass(24)
                .padding(.bottom, 14)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

// MARK: 案B 写真を高さいっぱいに、ボタンは細い列

struct PhotoScreenB: View {
    @EnvironmentObject var model: AppModel
    let photo: StoredPhoto

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            if wide {
                HStack(spacing: 0) {
                    PhotoImage(photo: photo, url: model.store.url(for: photo), maxPixel: 2400)
                        .padding(10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    controls(wide: true)
                        .frame(width: 200)
                        .padding(.vertical, 12)
                        .padding(.trailing, 12)
                }
            } else {
                VStack(spacing: 0) {
                    PhotoImage(photo: photo, url: model.store.url(for: photo), maxPixel: 2400)
                        .padding(10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    controls(wide: false)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                }
            }
        }
        .background(Color.black)
    }

    @ViewBuilder
    private func controls(wide: Bool) -> some View {
        let buttons = Group {
            DesignPrintButton(model: model, printer: model.printer, ids: [photo.id])
            Button { model.cropTarget = photo } label: { Label("切り抜き", systemImage: "crop") }
                .buttonStyle(ToolButtonStyle())
            Button { model.showBrowser = true } label: { Label("写真一覧", systemImage: "square.grid.2x2") }
                .buttonStyle(ToolButtonStyle())
            Button { model.backToWaiting() } label: { Label("撮影待ちへ", systemImage: "camera") }
                .buttonStyle(ToolButtonStyle())
        }
        if wide {
            VStack(spacing: 10) {
                VStack(spacing: 2) {
                    Text("受け取った時刻").font(.caption).foregroundStyle(.secondary)
                    Text(photo.receivedAt.formatted(date: .omitted, time: .standard))
                        .font(.title3.weight(.semibold).monospacedDigit())
                }
                .padding(.bottom, 4)
                Spacer(minLength: 0)
                buttons
                Text("点線の中が印刷されます")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .glass(22)
        } else {
            HStack(spacing: 10) { buttons }
                .padding(10)
                .glass(22)
        }
    }
}

// MARK: 案A 撮影待ち

struct WaitingScreenA: View {
    @EnvironmentObject var model: AppModel
    @Binding var confirmDisconnect: Bool

    var body: some View {
        WaitingContentA(model: model, camera: model.camera, store: model.store, confirmDisconnect: $confirmDisconnect)
    }
}

private struct WaitingContentA: View {
    @ObservedObject var model: AppModel
    @ObservedObject var camera: CameraService
    @ObservedObject var store: PhotoStore
    @Binding var confirmDisconnect: Bool

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                LowLevelBanner(model: model, printer: model.printer)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                ScrollView {
                    VStack(spacing: 22) {
                        Spacer(minLength: 24)
                        ZStack {
                            Circle().fill(camera.state.color.opacity(0.15)).frame(width: 150, height: 150)
                            Image(systemName: "camera.viewfinder")
                                .font(.system(size: 72, weight: .regular))
                                .foregroundStyle(camera.state.color)
                        }
                        if camera.state == .searching || camera.state == .connecting {
                            ProgressView().controlSize(.large)
                        }
                        Text(camera.state == .connected ? "カメラで撮影してください" : camera.state.text)
                            .font(.largeTitle.weight(.bold))
                            .multilineTextAlignment(.center)
                        Text(camera.state == .connected
                             ? "撮ると、ここに写真が出ます。シャッターはカメラで押します。"
                             : "カメラの電源を入れて、テザー撮影の接続セットを選んでください。見つかると自動でつながります。")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 560)
                        if camera.needsManualIP {
                            ManualIPWarning(ip: camera.ipText).frame(maxWidth: 640)
                        }
                        if let last = store.photos.last {
                            lastCard(last)
                        }
                        Spacer(minLength: 24)
                    }
                    .padding(.horizontal, 24)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            CompactStatus(camera: camera, printer: model.printer)
            Spacer()
            if camera.isOn {
                Button { confirmDisconnect = true } label: {
                    Label("接続を切る", systemImage: "wifi.slash")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14).frame(height: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.red)
                .glass(22)
            } else {
                Button { camera.start() } label: {
                    Label("カメラとつなぐ", systemImage: "wifi")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14).frame(height: 44)
                }
                .buttonStyle(.plain)
                .glass(22)
            }
            Button { model.showSettings = true } label: {
                Image(systemName: "gearshape")
                    .font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .glass(22)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private func lastCard(_ p: StoredPhoto) -> some View {
        VStack(spacing: 12) {
            Button { model.show(p.id) } label: {
                PhotoImage(photo: p, url: model.store.url(for: p), maxPixel: 900, showFrame: false)
                    .frame(height: 200)
            }
            .buttonStyle(.plain)
            HStack(spacing: 10) {
                Button { model.show(p.id) } label: { Label("最後の1枚", systemImage: "photo") }
                    .buttonStyle(ToolButtonStyle())
                Button { model.showBrowser = true } label: { Label("写真一覧(\(store.photos.count))", systemImage: "square.grid.2x2") }
                    .buttonStyle(ToolButtonStyle())
            }
        }
        .padding(14)
        .frame(maxWidth: 460)
        .glass(24)
    }
}
