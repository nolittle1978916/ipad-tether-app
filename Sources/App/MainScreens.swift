import SwiftUI
import UIKit

/// 本番アプリのいちばん外側
struct RootView: View {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        RootContent(model: model, store: model.store, camera: model.camera, printer: model.printer)
            .environmentObject(model)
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

    var body: some View {
        NavigationStack {
            Group {
                if model.screen == .last, let p = model.shownPhoto {
                    switch PhotoDesign.chosen {
                    case .a: PhotoScreenA(photo: p)
                    case .b: PhotoScreenB(photo: p)
                    case .current: LastPhotoView(photo: p)
                    }
                } else if PhotoDesign.chosen == .a {
                    WaitingScreenA(confirmDisconnect: $confirmDisconnect)
                } else {
                    WaitingView()
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                // カメラと Link+ の状態は、上の帯(ナビゲーションバー)ではなく、その下の専用の行に出す。
                // 上の帯に入れると、入りきらないときに iPad が自動で隠してしまうため(0.20.2 で Link+ が出なかった)
                // 案A では、状態は画面の上に小さく浮かべるので、ここには出さない
                if PhotoDesign.chosen != .a {
                    VStack(spacing: 0) {
                        StatusStrip(camera: camera, printer: printer)
                        LowLevelBanner(model: model, printer: printer)
                    }
                }
            }
            .navigationTitle("テザープリント")
            .navigationBarTitleDisplayMode(.inline)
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
            .navigationDestination(isPresented: $model.showBrowser) {
                BrowserView(store: store)
            }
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
        }
        .sheet(isPresented: $model.showConfirm) {
            ConfirmPrintView(ids: model.pendingPrint)
                .environmentObject(model)
                .largeSheet()
        }
        .sheet(isPresented: $model.showSettings) {
            SettingsView(model: model, camera: camera, store: store)
                .environmentObject(model)
                .largeSheet()
        }
        .animation(.easeInOut(duration: 0.2), value: model.newArrivals.count)
    }
}

/// 無操作5分で暗くする(ふれると明るくなる)
struct DimOverlay: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ZStack {
            Color.black.opacity(0.92).ignoresSafeArea()
            Text("画面にふれると明るくなります")
                .font(.title3)
                .foregroundStyle(.gray)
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
        ScrollView {
            VStack(spacing: 28) {
                Spacer(minLength: 40)
                Image(systemName: "camera.viewfinder")
                    .font(.system(size: 110))
                    .foregroundStyle(camera.state.color)
                if camera.state == .searching || camera.state == .connecting {
                    ProgressView().controlSize(.large)
                }
                Text(camera.state == .connected ? "カメラで撮影してください" : camera.state.text)
                    .font(.largeTitle.bold())
                    .multilineTextAlignment(.center)
                Text(camera.state == .connected
                     ? "撮ると、ここに写真が出ます。シャッターはカメラで押します。"
                     : "カメラの電源を入れて、テザー撮影の接続セットを選んでください。見つかると自動でつながります。")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 560)

                if camera.needsManualIP {
                    ManualIPWarning(ip: camera.ipText)
                        .frame(maxWidth: 640)
                }

                if let last = store.photos.last {
                    VStack(spacing: 14) {
                        Button("最後の1枚を見る") { model.show(last.id) }
                            .buttonStyle(BigButtonStyle())
                        Button("ほかの写真を見る(\(store.photos.count) 枚)") { model.showBrowser = true }
                            .buttonStyle(BigButtonStyle())
                    }
                    .frame(maxWidth: 420)
                }
                Spacer(minLength: 40)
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
            Label("iPad の住所が \(ip) になっています", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            Text("iPhone のテザリングでは、このままだとカメラが見つかりません。iPad の「設定」→「Wi-Fi」→ iPhone の名前の右の (i) →「IPを構成」→「手動」にして、次のとおり入れてください。")
            Text("IPアドレス 172.20.10.14 / サブネットマスク 255.255.255.240 / ルーター 172.20.10.1(「DNSを構成」も手動で 172.20.10.1)")
                .font(.body.monospaced())
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.orange.opacity(0.15)))
    }
}

// MARK: G2 最後の1枚

struct LastPhotoView: View {
    @EnvironmentObject var model: AppModel
    let photo: StoredPhoto

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            let layout = wide ? AnyLayout(HStackLayout(spacing: 20)) : AnyLayout(VStackLayout(spacing: 16))
            layout {
                PhotoImage(photo: photo, url: model.store.url(for: photo), maxPixel: 2000)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                VStack(spacing: 14) {
                    Text("受け取った時刻 \(photo.receivedAt.formatted(date: .omitted, time: .standard))")
                        .font(.headline)
                    if !model.libraryNote.isEmpty {
                        Text(model.libraryNote)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    Text("黄色の点線の中が印刷されます")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    PrintButton(model: model, printer: model.printer, ids: [photo.id])
                    Button {
                        model.cropTarget = photo
                    } label: {
                        Label("切り抜き", systemImage: "crop")
                    }
                    .buttonStyle(BigButtonStyle())
                    Button {
                        model.showBrowser = true
                    } label: {
                        Label("ほかの写真を見る", systemImage: "square.grid.2x2")
                    }
                    .buttonStyle(BigButtonStyle())
                    Button {
                        model.backToWaiting()
                    } label: {
                        Label("撮影待ちにもどる", systemImage: "camera")
                    }
                    .buttonStyle(BigButtonStyle(tint: .secondary))
                }
                .frame(width: wide ? min(340, geo.size.width * 0.34) : nil)
                .frame(maxWidth: wide ? nil : 560)
            }
            .padding(20)
        }
    }
}

// MARK: G3 印刷中

struct PrintProgressView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var printer: PrintService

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
                    Button("止める") { printer.stop() }
                        .buttonStyle(BigButtonStyle(tint: .red))
                        .frame(maxWidth: 260)
                } else {
                    if case .failed = printer.phase {
                        Text("Link+ の電源が入っているか、iPhone の公式アプリがつないでいないかを確かめてください。もう一度印刷するときは、写真を選び直してください。")
                            .font(.subheadline)
                            .multilineTextAlignment(.center)
                        CopyButton("記録をコピー") { printer.copyLog() }
                            .buttonStyle(BigButtonStyle())
                            .frame(maxWidth: 260)
                    }
                    Button("閉じる") { model.closePrint() }
                        .buttonStyle(BigButtonStyle(prominent: true))
                        .frame(maxWidth: 260)
                }
            }
            .padding(32)
            .frame(maxWidth: 560)
            .background(RoundedRectangle(cornerRadius: 24).fill(Color(uiColor: .secondarySystemBackground)))
            .padding(24)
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
