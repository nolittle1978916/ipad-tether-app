import SwiftUI
import UIKit

/// 本番アプリのいちばん外側
struct RootView: View {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TurnedContainer {
            RootContent(model: model, store: model.store, camera: model.camera, printer: model.printer)
        }
            .environmentObject(model)
            .tint(Kizai.amberText)
            .onAppear {
                if UIShotFlag.on { UIShotFlag.setUp(model); return }
                model.startCamera()
            }
            .onChange(of: scenePhase) { _, phase in
                if UIShotFlag.on { return }
                switch phase {
                case .active:
                    model.camera.note("アプリが前に戻りました")
                    model.camera.nudge()
                    model.wake()
                    model.printer.refreshInfo()
                case .background:
                    model.camera.note("アプリが裏に回りました(この間は写真を受け取れません)")
                default:
                    break
                }
            }
    }
}

struct RootContent: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: PhotoStore
    @ObservedObject var camera: CameraService
    @ObservedObject var printer: PrintService
    @State private var confirmDisconnect = false
    @Environment(\.turned) private var turned

    var body: some View {
        NavigationStack {
            Group {
                if let pv = model.incomingPreview, !model.isBusy {
                    IncomingPreviewScreen(image: pv)
                } else if model.screen == .last, let p = model.shownPhoto {
                    PhotoScreen(photo: p)
                } else {
                    WaitingView()
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                // カメラと Link+ の状態は、上の帯(ナビゲーションバー)ではなく、その下の専用の行に出す。
                // 上の帯に入れると、入りきらないときに iPad が自動で隠してしまうため(0.20.2 で Link+ が出なかった)
                VStack(spacing: 0) {
                    if turned { turnedHeader }
                    StatusStrip(camera: camera, printer: printer)
                    LowLevelBanner(model: model, printer: printer)
                }
            }
            // iPad 縦向き(画面を回しているとき)は、iPad の上の帯の代わりに、同じ並びの帯を自分で出す(文字を回すため)
            .toolbar(turned ? .hidden : .automatic, for: .navigationBar)
            .navigationTitle("テザープリント")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // 案1 機材ふう: 名前は字の間をあけた英字(NOLI さんが選んだ絵のとおり)
                ToolbarItem(placement: .principal) {
                    Text("TETHER PRINT").font(.subheadline.weight(.bold)).kerning(5)
                }
            }
            .toolbar {
                // iPadOS 26 では、絵と文字のボタンは絵だけになる(0.20.3 の実機で確認)。文字だけにして、何のボタンか読めるようにする
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if camera.isOn {
                        Button(role: .destructive) {
                            confirmDisconnect = true
                        } label: {
                            Text("接続を切る")
                        }
                    } else {
                        Button {
                            camera.start()
                        } label: {
                            Text("カメラとつなぐ")
                        }
                    }
                    Button {
                        model.showSettings = true
                    } label: {
                        Text("設定")
                    }
                }
            }
            .navigationDestination(isPresented: turned ? .constant(false) : $model.showBrowser) {
                BrowserView(store: store)
            }
        }
        // iPad 縦向きのときの写真一覧は、回さずにまっすぐの窓で出す(写真一覧は縦向きの並びにも対応しているため)
        .fullScreenCover(isPresented: turned ? $model.showBrowser : .constant(false)) {
            NavigationStack {
                BrowserView(store: store)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("戻る") { model.showBrowser = false }
                        }
                    }
            }
            .environmentObject(model)
            .environment(\.turned, false)
        }
        .overlay(alignment: .top) { NewPhotoBanner() }
        .overlay {
            if printer.phase != .idle {
                PrintProgressView(printer: printer)
            }
        }
        .overlay {
            if model.dimmed {
                DimOverlay()
            }
        }
        .simultaneousGesture(TapGesture().onEnded { model.touched() })
        .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in model.touched() })
        .confirmationDialog("カメラとの接続を切りますか?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("接続を切る", role: .destructive) { camera.stop() }
            Button("やめる", role: .cancel) {}
        } message: {
            Text("切ると、撮った写真は届かなくなります。もう一度つなぐときは、右上の「カメラとつなぐ」を押します。")
        }
        .sheet(item: $model.cropTarget) { p in
            CropView(photo: p)
                .environmentObject(model)
                .largeSheet()
                .environment(\.turned, false)   // 窓は iPad の向きのまま出るので、文字は回さない
        }
        .sheet(isPresented: $model.showConfirm) {
            ConfirmPrintView(ids: model.pendingPrint)
                .environmentObject(model)
                .largeSheet()
                .environment(\.turned, false)   // 窓は iPad の向きのまま出るので、文字は回さない
        }
        .sheet(isPresented: $model.showSettings) {
            SettingsView(model: model, camera: camera, store: store)
                .environmentObject(model)
                .largeSheet()
                .environment(\.turned, false)   // 窓は iPad の向きのまま出るので、文字は回さない
        }
        .animation(.easeInOut(duration: 0.2), value: model.newArrivals.count)
    }
}

extension RootContent {
    /// iPad 縦向きのときの上の帯(iPad の上の帯と同じ並び: 真ん中に名前、右に「接続を切る」「設定」)
    var turnedHeader: some View {
        ZStack {
            TText("TETHER PRINT").font(.subheadline.weight(.bold))
            HStack(spacing: 0) {
                Spacer()
                HStack(spacing: 4) {
                    if camera.isOn {
                        Button { confirmDisconnect = true } label: { TText("接続を切る") }
                            .foregroundStyle(.red)
                    } else {
                        Button { camera.start() } label: { TText("カメラとつなぐ") }
                    }
                    Button { model.showSettings = true } label: { TText("設定") }
                }
                .font(.body)
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .glass(22)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 56)
    }
}

/// 無操作5分で暗くする(ふれると明るくなる)
struct DimOverlay: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.turned) private var turned

    var body: some View {
        ZStack {
            Color.black.opacity(0.92).ignoresSafeArea()
            Text("画面にふれると明るくなります")
                .font(.title3)
                .foregroundStyle(.gray)
                .fixedSize()
                .rotationEffect(.degrees(turned ? -90 : 0))
        }
        .onTapGesture { model.wake() }
    }
}

// MARK: G1 撮影待ち

struct WaitingView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        WaitingContent(model: model, camera: model.camera, store: model.store)
    }
}

private struct WaitingContent: View {
    @ObservedObject var model: AppModel
    @ObservedObject var camera: CameraService
    @ObservedObject var store: PhotoStore

    var body: some View {
        // iPad 縦向きのときも、並びは横向きのまま、文字だけ縦書きにする(写真の画面と同じ。NOLI さん、2026-12-03)
        scroll
            .background(Color(uiColor: .systemBackground))
    }

    private var scroll: some View {
        ScrollView {
            VStack(spacing: 16) {
                Spacer(minLength: 16)
                ZStack {
                    Circle().fill(camera.state.color.opacity(0.15)).frame(width: 112, height: 112)
                    Image(systemName: "camera.viewfinder")
                        .font(.system(size: 54))
                        .foregroundStyle(camera.state.color)
                }
                if camera.state == .searching || camera.state == .connecting {
                    ProgressView().controlSize(.large)
                }
                TText(camera.state == .connected ? "カメラで撮影してください" : camera.state.text)
                    .font(.largeTitle.bold())
                    .multilineTextAlignment(.center)
                TText(camera.state == .connected
                     ? "撮ると、ここに写真が出ます。シャッターはカメラで押します。"
                     : "カメラの電源を入れて、テザー撮影の接続セットを選んでください。見つかると自動でつながります。",
                      wrapAt: 20)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 560)

                if camera.needsManualIP {
                    ManualIPWarning(ip: camera.ipText)
                        .frame(maxWidth: 640)
                }

                if let last = store.photos.last {
                    VStack(spacing: 12) {
                        Button { model.show(last.id) } label: {
                            PhotoImage(photo: last, url: model.store.url(for: last), maxPixel: 900, showFrame: false)
                                .frame(height: 150)
                        }
                        .buttonStyle(.plain)
                        HStack(spacing: 10) {
                            Button { model.show(last.id) } label: { TLabel("最後の1枚", systemImage: "photo") }
                                .buttonStyle(ToolButtonStyle())
                            Button { model.showBrowser = true } label: { TLabel("写真一覧(\(store.photos.count))", systemImage: "square.grid.2x2") }
                                .buttonStyle(ToolButtonStyle())
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: 460)
                    .glass(24)
                }
                Spacer(minLength: 16)
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity)
        }
    }
}

/// iPhone のテザリングで、iPad が IPv4 の住所をもらえていないときの案内
struct ManualIPWarning: View {
    let ip: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TLabel("iPad の住所が \(ip) になっています", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            TText("iPhone のテザリングでは、このままだとカメラが見つかりません。iPad の「設定」→「Wi-Fi」→ iPhone の名前の右の (i) →「IPを構成」→「手動」にして、次のとおり入れてください。", wrapAt: 24)
            TText("IPアドレス 172.20.10.14 / サブネットマスク 255.255.255.240 / ルーター 172.20.10.1(「DNSを構成」も手動で 172.20.10.1)", wrapAt: 24)
                .font(.body.monospaced())
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.orange.opacity(0.15)))
    }
}

// MARK: G3 印刷中

struct PrintProgressView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var printer: PrintService
    @Environment(\.turned) private var turned

    var body: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()
            VStack(spacing: 20) {
                Text(title)
                    .font(.largeTitle.bold())
                if printer.total > 1 {
                    Text("\(max(printer.current, 1)) / \(printer.total) 枚目")
                        .font(.title2)
                }
                switch printer.phase {
                case .sending(let f):
                    ProgressView(value: f).frame(maxWidth: 360)
                case .preparing, .connecting, .printing, .waitingNext:
                    ProgressView().controlSize(.large)
                default:
                    EmptyView()
                }
                Text(printer.message)
                    .font(.title3)
                    .multilineTextAlignment(.center)
                if let left = printer.filmLeft {
                    Text("フィルムの残り: \(left) 枚")
                        .font(.headline)
                        .foregroundStyle(left <= 1 ? .orange : .secondary)
                }
                if printer.isRunning {
                    Text("印刷が終わるまで、iPad とプリンターを離さないでください")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button { printer.stop() } label: { Label("止める", systemImage: "stop.fill") }
                        .buttonStyle(ToolButtonStyle())
                        .foregroundStyle(.red)
                        .frame(maxWidth: 260)
                } else {
                    if case .failed = printer.phase {
                        Text("Link+ の電源が入っているか、iPhone の公式アプリがつないでいないかを確かめてください。もう一度印刷するときは、写真を選び直してください。")
                            .font(.subheadline)
                            .multilineTextAlignment(.center)
                        CopyButton("記録をコピー") { printer.copyLog() }
                            .buttonStyle(ToolButtonStyle())
                            .frame(maxWidth: 260)
                    }
                    Button("閉じる") { model.closePrint() }
                        .buttonStyle(ToolButtonStyle(prominent: true))
                        .frame(maxWidth: 260)
                }
            }
            .padding(32)
            .frame(maxWidth: 560)
            // 後ろの写真が透けて文字が読みにくくならないよう、ガラスの下に濃い地を敷く
            .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(Color(uiColor: .systemBackground).opacity(0.85)))
            .glass(28)
            .padding(24)
            .rotationEffect(.degrees(turned ? -90 : 0))
        }
    }

    private var title: String {
        switch printer.phase {
        case .finished: return "印刷しました"
        case .failed: return "印刷できませんでした"
        case .stopped: return "止めました"
        default: return "印刷中"
        }
    }
}

extension View {
    /// iPad で窓を大きめ(画面いっぱいに近い大きさ)にする。写真とボタンが窓に収まるように
    @ViewBuilder
    func largeSheet() -> some View {
        if #available(iOS 18.0, *) {
            self.presentationSizing(.page)
        } else {
            self
        }
    }
}
