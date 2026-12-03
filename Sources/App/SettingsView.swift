import SwiftUI
import UIKit

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var camera: CameraService
    @ObservedObject var store: PhotoStore
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false
    @AppStorage("listOnlyOnChange") private var listOnlyOnChange = true
    @AppStorage("freeAfterReceive") private var freeAfterReceive = true
    @AppStorage("cardRecordRawJpeg") private var cardRecordRawJpeg = false
    @AppStorage("previewThumb") private var previewThumb = true
    @AppStorage("colorPlan") private var colorPlan = "keiki"

    private var version: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(v)(\(b))"
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            Form {
                Section("見た目") {
                    Picker("デザインの案", selection: $colorPlan) {
                        Text("案A 計器(丸いボタン・黒と琥珀色)").tag("keiki")
                        Text("案B 銀塩(案Aの色ちがい・霜色)").tag("ginen")
                        Text("案C v3(四角いボタンの太い列)").tag("v3")
                    }
                    Text("案Aと案Bは、並び・大きさが同じで色だけがちがいます。案Cは、右の列が太く、フィルム・電池の数字や新着の知らせが列の中に出ます。この設定の窓を閉じると切りかわります。いつでも戻せます。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("印刷") {
                    Picker("色の補正", selection: $model.correctionRaw) {
                        Text("純正ふう").tag(PrintCorrection.official.rawValue)
                        Text("補正なし").tag(PrintCorrection.none.rawValue)
                    }
                    Text("「純正ふう」は、公式アプリが印刷する画像の色の変え方を測って真似たものです(ふだんはこちら)。「補正なし」は、写真の色をそのまま送ります。純正の印刷より、暗く青紫っぽく出ます。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Toggle("シンプルで印刷する(確認用)", isOn: $model.simpleMode)
                    Text("ふだんは Design Print で印刷します。オンにすると、画質の低いシンプルで印刷します(調べるときだけ使います)。")
                        .font(.footnote).foregroundStyle(.secondary)
                }

                Section("写真の保存") {
                    Toggle("写真アプリにも保存する", isOn: $model.saveToLibrary)
                    if !model.libraryNote.isEmpty {
                        Text(model.libraryNote).font(.footnote).foregroundStyle(.secondary)
                    }
                    LabeledContent("アプリの中の写真", value: "\(store.photos.count) 枚")
                    Button("アプリの中の写真を全部消す", role: .destructive) { confirmDelete = true }
                        .disabled(store.photos.isEmpty)
                    Text("写真アプリに保存した写真は消えません。")
                        .font(.footnote).foregroundStyle(.secondary)
                }

                Section("カメラ") {
                    LabeledContent("状態", value: camera.state.text)
                    LabeledContent("iPad の住所", value: camera.ipText.isEmpty ? "分かりません" : camera.ipText)
                    if camera.isOn {
                        Button("カメラとの接続を切る", role: .destructive) { camera.stop() }
                    } else {
                        Button("カメラとつなぐ") { camera.start() }
                    }
                    CopyButton("カメラの記録をコピー") { camera.copyLog() }
                    CopyButton("印刷の記録をコピー") { model.printer.copyLog() }
                    Text("カメラの電源スイッチを切ると、アプリが気づいて自分から会話を終えます(カメラの電源はすぐ落ちます)。20秒たつと、また自動でカメラを探します。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Toggle("写真の一覧は、カメラに変化があったときだけ読む(試し)", isOn: $listOnlyOnChange)
                        .onChange(of: listOnlyOnChange) { _, v in camera.restartForSettings("写真の一覧の読み方: \(v ? "オン" : "オフ")") }
                    Text("撮ったあとに電源を切ってもカメラが落ちない件の試しです。オンは 0.20.5 の新しいやり方、オフはこれまでのやり方(2秒ごとに読む)です。切りかえると、アプリが自分でカメラとつなぎ直します。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Toggle("受け取ったら、カメラに「受け取り済み」を伝える", isOn: $freeAfterReceive)
                        .onChange(of: freeAfterReceive) { _, v in camera.restartForSettings("受け取り済みを伝える: \(v ? "オン" : "オフ")") }
                    Text(freeAfterReceive ? "オン(おすすめ):写真を受け取るたびにカメラに伝えるので、撮ったあとでもカメラの電源スイッチで電源が落ちます。「SDカードにも記録」をオンにしているときに、カードの写真が消えないかは、まだ確かめ中です。切りかえると、アプリが自分でカメラとつなぎ直します。" : "オフ:撮ったあとにカメラの電源スイッチを切っても、カメラの電源が落ちなくなります(カメラが「渡す待ち」の写真を持ったままになるため)。ふだんはオンにしてください。切りかえると、アプリが自分でカメラとつなぎ直します。")
                        .font(.footnote).foregroundStyle(freeAfterReceive ? Color.secondary : Color.orange)
                    Toggle("写真が届く前に、小さな見本の絵を先に出す", isOn: $previewThumb)
                        .onChange(of: previewThumb) { _, v in camera.restartForSettings("見本の絵を先に出す: \(v ? "オン" : "オフ")") }
                    Text("オン:撮ったあと、カメラが持っている小さな絵を先に出し、大きい写真が届いたら差しかえます。粗く見えるときはオフにしてください。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Toggle("SDカードにも RAW+JPEG を記録させる(試し)", isOn: $cardRecordRawJpeg)
                        .id("cardRecord")
                        .onChange(of: cardRecordRawJpeg) { _, v in camera.restartForSettings("SDカードにも RAW+JPEG: \(v ? "オン" : "オフ")") }
                    Text(cardRecordRawJpeg ? "オン:つなぐたびに、カメラに「SDカードにも RAW+JPEG を記録して」と頼みます。うまくいくかは、まだ確かめていません。消えてもいい試し撮りで、カードに残るかを確かめてください。切りかえると、アプリが自分でカメラとつなぎ直します。" : "オフ:カメラの設定のまま触りません(前にオンにしてカメラの設定が変わっていれば、カードへの記録は続きます)。切りかえると、アプリが自分でカメラとつなぎ直します。")
                        .font(.footnote).foregroundStyle(cardRecordRawJpeg ? Color.orange : Color.secondary)
                }

                Section("点検") {
                    NavigationLink("点検(これまでのテスト画面)") {
                        InspectionView(model: model)
                    }
                    Text("開いている間は、本番のカメラ係を止めます。閉じると、また自動でつなぎます。")
                        .font(.footnote).foregroundStyle(.secondary)
                }

                Section {
                    LabeledContent("このアプリの版", value: version)
                }
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("閉じる") { dismiss() }
                }
            }
            .confirmationDialog("アプリの中の写真を全部消しますか?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("\(store.photos.count) 枚を消す", role: .destructive) {
                    model.screen = .waiting
                    model.shownPhotoID = nil
                    model.newArrivals = []
                    store.deleteAll()
                    ImageCache.shared.removeAllObjects()
                }
                Button("やめる", role: .cancel) {}
            } message: {
                Text("写真アプリに保存した写真は消えません。元には戻せません。")
            }
            .task {
                // 画面の写し(開発用)で、カメラの設定のところまで送る
                if UIShotFlag.scene == "settings-camera" {
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    proxy.scrollTo("cardRecord", anchor: .center)
                }
            }
            }
        }
    }
}

/// 点検: これまでのテスト画面(テスト1〜12)。開いている間は、本番のカメラ係を止める
struct InspectionView: View {
    @ObservedObject var model: AppModel
    @State private var wasOn = false

    var body: some View {
        ContentView()
            .navigationTitle("点検")
            .onAppear {
                wasOn = model.camera.isOn
                if wasOn { model.camera.stop() }
            }
            .onDisappear {
                if wasOn { model.camera.start() }
            }
    }
}
