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
    /// 案C: 接続を切る確かめは、右の列の中で行う
    @State private var confirmV3 = false
    @Environment(\.turned) private var turned
    /// ボタンの列を左に置く(iPad の画面側のカメラが左、または縦向きで上にあるとき)
    @Environment(\.railLeft) private var railLeft

    private var railEdge: Edge.Set { railLeft ? .leading : .trailing }
    private var farEdge: Edge.Set { railLeft ? .trailing : .leading }

    var body: some View {
        NavigationStack {
            // 仕様書 v2.1(NOLI さん 2026-12-04 採用): 写真エリアを全面に、右端に幅68の操作レールを重ねる。上の帯は作らない
            ZStack(alignment: railLeft ? .leading : .trailing) {
                Group {
                    if let pv = model.incomingPreview, !model.isBusy {
                        IncomingPreviewScreen(image: pv)
                    } else if model.screen == .last, let p = model.shownPhoto {
                        PhotoScreen(photo: p)
                    } else if Kizai.v3 {
                        WaitingV3(model: model, camera: camera, store: store)
                    } else {
                        WaitingView()
                            .padding(railEdge, Kizai.railWidth)
                    }
                }
                // 案C: 写真は右の列(幅130)に重ねない
                .padding(railEdge, Kizai.v3 ? Kizai.columnWidth : 0)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: railLeft ? .bottomTrailing : .bottomLeading) {
                    if !Kizai.v3 {
                        StatusOverlay(model: model, camera: camera, printer: printer,
                                      photo: (model.incomingPreview == nil && model.screen == .last) ? model.shownPhoto : nil)
                            .padding(farEdge, 24)
                            .padding(.bottom, 24)
                    }
                }
                .overlay(alignment: .top) {
                    if !Kizai.v3 {
                        LowLevelBanner(model: model, printer: printer)
                            .padding(railEdge, Kizai.railWidth)
                    }
                }
                if Kizai.v3 {
                    ColumnV3(model: model, camera: camera, printer: printer, store: store, confirmDisconnect: $confirmV3)
                } else {
                    Rail(model: model, camera: camera, printer: printer, confirmDisconnect: $confirmDisconnect)
                }
            }
            .background(Kizai.bgBase)
            // 横向きは画面のふちまで使う。縦向き(回した画面)では、回す前の位置で余白が計算されてずれるので、ここでは無視しない
            .ignoresSafeArea(edges: turned ? [] : .all)
            .toolbar(.hidden, for: .navigationBar)
            .statusBarHidden(true)
            .navigationDestination(isPresented: turned ? .constant(false) : $model.showBrowser) {
                BrowserView(store: store)
                    .statusBarHidden(true)   // 写真一覧でも iPad の時計・電池の帯を隠す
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
        // 案Cでは、新着は右の列の「新着 N枚」で知らせる
        .overlay(alignment: .top) { if !Kizai.v3 { NewPhotoBanner() } }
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
        // 仕様書 v2.1 画面2: キャンセルを先に(押し間違い防止)
        .alert("うまくいきませんでした", isPresented: Binding(get: { model.errorNote != nil }, set: { if !$0 { model.errorNote = nil } })) {
            Button("閉じる", role: .cancel) { model.errorNote = nil }
        } message: {
            Text(model.errorNote ?? "")
        }
        .alert("接続を切りますか?", isPresented: $confirmDisconnect) {
            Button("やめる", role: .cancel) {}
            Button("切る", role: .destructive) { camera.stop() }
        } message: {
            Text("切ると、カメラからの受信は止まります。もう一度つなぐには、ボタンの列の「接続」を押します。")
        }
        .sheet(item: $model.cropTarget) { p in
            CropView(photo: p)
                .environmentObject(model)
                .largeSheet()
                .environment(\.turned, false)   // 窓は iPad の向きのまま出るので、文字は回さない
        }
        // 0.21.3(43): 印刷の確認は画面いっぱい(写真をできるだけ大きく。NOLI さん「案1」)
        .fullScreenCover(isPresented: $model.showConfirm) {
            ConfirmPrintView(ids: model.pendingPrint)
                .environmentObject(model)
                .environment(\.turned, false)   // iPad の向きのまま出るので、文字は回さない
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
        // 0.21.4: ライブビューが来ていれば、撮影待ちの画面をライブビューにする(NOLI さん 12/6「案A」)
        if let img = camera.liveImage {
            LiveViewPane(image: img, turn: camera.liveTurn)
        } else {
            scroll
                .background(Kizai.bgBase)
        }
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
                     ? ((UserDefaults.standard.object(forKey: "liveOn") as? Bool ?? true)
                        ? "カメラのシャッターを半押しすると、ここにライブビューが出ます。撮ると写真が出ます。"
                        : "撮ると、ここに写真が出ます。シャッターはカメラで押します。")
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
                if printer.resultUnknown, case .failed = printer.phase {
                    // 12/6 点検: 印刷されたか分からないときは、印刷前の古い枚数を出さない(閉じると読み直す)
                    Text("フィルムの残り: 確かめられませんでした")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                } else if let left = printer.filmLeft {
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
                        // 仕様書 v2.1 §3.7: 原因→影響→次の手。フィルムを使っていないと言えるのは、印刷の命令を送る前に止まったときだけ
                        if printer.failedBeforePrint {
                            Text("この1枚のフィルムは使っていません。")
                                .font(.headline)
                                .foregroundStyle(Kizai.amberText)
                        }
                        Text(printer.failHint.isEmpty ? "Link+ の電源が入っているか、iPhone の公式アプリがつないでいないかを確かめてください。もう一度印刷するときは、写真を選び直してください。" : printer.failHint)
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
            .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(Kizai.bgPanel.opacity(0.92)))
            .glass(28)
            .padding(24)
            .rotationEffect(.degrees(turned ? -90 : 0))
        }
    }

    private var title: String {
        switch printer.phase {
        case .finished: return "印刷しました"
        case .failed: return printer.resultUnknown ? "印刷されたか分かりません" : "印刷できませんでした"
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


/// 撮影待ちの画面のライブビュー(1024×768)。印刷される所(チェキの形)を点線で出し、外は少し暗くする
/// 向き(12/6 NOLI さん): 写真の画面(PhotoScreen)と同じ決まりで回す。
/// - カメラ横: iPad 横はそのまま、iPad 縦は上が画面の左
/// - カメラ縦(turn が ±90): まず映像をまっすぐにしてから、縦で撮った写真と同じに出す(iPad 縦は上が画面の上、iPad 横は上が画面の左)
struct LiveViewPane: View {
    let image: CGImage
    /// 映像をまっすぐにする角度(CameraService.liveTurn)
    var turn: Int = 0
    @Environment(\.turned) private var turned

    var body: some View {
        GeometryReader { g in
            let stand = turn != 0
            let iw = CGFloat(image.width), ih = CGFloat(image.height)
            // まっすぐにしたあとの映像の縦横
            let uw = stand ? ih : iw, uh = stand ? iw : ih
            // 縦の映像は横に倒して出すので、入れる場所の縦横も入れかえて考える
            let aw = stand ? g.size.height : g.size.width, ah = stand ? g.size.width : g.size.height
            let scale = min(aw / uw, ah / uh)
            let w = uw * scale, h = uh * scale
            let c = CropMath.defaultCrop(width: Int(uw), height: Int(uh))
            let box = CGRect(x: CGFloat(c.x) * w, y: CGFloat(c.y) * h, width: CGFloat(c.w) * w, height: CGFloat(c.h) * h)
            let outer: Double = stand ? -90 : (turned ? 180 : 0)
            // 画面の上での映像の大きさ(「ライブ」の札を映像の左上に置くため)
            let sw = stand ? h : w, sh = stand ? w : h
            ZStack(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.medium)
                        .frame(width: iw * scale, height: ih * scale)
                        .rotationEffect(.degrees(Double(turn)))
                        .frame(width: w, height: h)
                    Path { p in
                        p.addRect(CGRect(x: 0, y: 0, width: w, height: h))
                        p.addRect(box)
                    }
                    .fill(Color.black.opacity(0.45), style: FillStyle(eoFill: true))
                    Rectangle()
                        .stroke(Kizai.amber, style: StrokeStyle(lineWidth: 2, dash: [10, 8]))
                        .frame(width: box.width, height: box.height)
                        .offset(x: box.minX, y: box.minY)
                }
                .frame(width: w, height: h)
                .rotationEffect(.degrees(outer))
                .frame(width: g.size.width, height: g.size.height)
                HStack(spacing: 6) {
                    Circle().fill(Color.red).frame(width: 9, height: 9)
                    TText("ライブ")
                }
                .font(Kizai.gauge(13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Capsule().fill(Color.black.opacity(0.55)))
                .padding(14)
                .offset(x: max(0, (g.size.width - sw) / 2), y: max(0, (g.size.height - sh) / 2))
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .background(Color.black)
        .accessibilityLabel("カメラのライブビュー")
    }
}
