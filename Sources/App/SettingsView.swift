import SwiftUI
import UIKit

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var camera: CameraService
    @ObservedObject var store: PhotoStore
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false
    @AppStorage("cardRecordRawJpeg") private var cardRecordRawJpeg = false
    @AppStorage("previewThumb") private var previewThumb = true
    @AppStorage("liveOn") private var liveOn = true
    @AppStorage("liveHigh") private var liveHigh = true

    private var version: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(v)(\(b))"
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            Form {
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
                    Toggle("写真が届く前に、小さな見本の絵を先に出す", isOn: $previewThumb)
                        .onChange(of: previewThumb) { _, v in camera.restartForSettings("見本の絵を先に出す: \(v ? "オン" : "オフ")") }
                    Text("オン:撮ったあと、カメラが持っている小さな絵を先に出し、大きい写真が届いたら差しかえます。粗く見えるときはオフにしてください。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Toggle("SDカードにも RAW+JPEG を記録させる", isOn: $cardRecordRawJpeg)
                        .id("cardRecord")
                        .onChange(of: cardRecordRawJpeg) { _, v in camera.restartForSettings("SDカードにも RAW+JPEG: \(v ? "オン" : "オフ")") }
                    Text(cardRecordRawJpeg ? "オン:つなぐたびに、カメラに「SDカードにも RAW+JPEG を記録して」と頼みます(12/4に、カードに JPEG と RAW の両方が残ることを確認済み)。切りかえると、アプリが自分でカメラとつなぎ直します。" : "オフ:カメラの設定のまま触りません(前にオンにしてカメラの設定が変わっていれば、カードへの記録は続きます)。切りかえると、アプリが自分でカメラとつなぎ直します。")
                        .font(.footnote).foregroundStyle(.secondary)
                }

                Section("ライブビュー") {
                    Toggle("撮影待ちの画面にライブビューを出す", isOn: $liveOn)
                    Picker("画質(大きさは 1024×768)", selection: $liveHigh) {
                        Text("高(きれい・約24枚/秒)").tag(true)
                        Text("低(なめらか・約33枚/秒)").tag(false)
                    }
                    LabeledContent("さっきまでの様子", value: camera.liveStatsText.isEmpty ? "まだ測っていません" : camera.liveStatsText)
                    Text("撮影すると、カメラの仕組みでライブビューが止まります。撮影待ちの画面に戻ってカメラのシャッターを半押しすると、また出ます。この設定などを開いている間も止まります。写真の画面でカメラのシャッターを半押しで2回続けて押すと(1.5秒以内)、ライブビューに戻ります。1回だけなら戻りません。画質は、設定を閉じて撮影待ちの画面に戻ると切りかわります。")
                        .font(.footnote).foregroundStyle(.secondary)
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
