import SwiftUI
import UIKit

/// 0.21 の見た目(NOLI さんが案Bを選んだ、2026-12-02): 写真を高さいっぱいに出し、ボタンは横向きで右の細い列、縦向きで下の1列にまとめる。
/// どの画面も、同じボタンの形(ToolButtonStyle)と、透けたガラスの背景(glass)を使う。

extension Date {
    /// 時刻を、iPad の言語の設定に関係なく日本語の形(例 19:35:47)で出す
    var jaTime: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "H:mm:ss"
        return f.string(from: self)
    }
}

/// 透けたガラスのような背景(iPadOS 26 ではガラス、それより前はすりガラス)
struct GlassBackground: ViewModifier {
    var cornerRadius: CGFloat = 22

    func body(content: Content) -> some View {
        // 案1 機材ふう: ガラスをやめ、ほぼ黒の板に細い線の枠(角は小さめ)
        let r = min(cornerRadius, 12)
        content
            .background(RoundedRectangle(cornerRadius: r, style: .continuous).fill(Color(uiColor: .systemBackground)))
            .background(RoundedRectangle(cornerRadius: r, style: .continuous).fill(Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: r, style: .continuous).stroke(Kizai.line, lineWidth: 1))
    }
}

extension View {
    func glass(_ r: CGFloat = 22) -> some View { modifier(GlassBackground(cornerRadius: r)) }
}

/// 案A・案Bで使う、文字と絵の小さめのボタン
struct ToolButtonStyle: ButtonStyle {
    var prominent = false
    var compact = false
    /// 縦向きの写真の画面で、下の帯いっぱいの高さにする
    var tall = false

    func makeBody(configuration: Configuration) -> some View {
        ToolButtonBody(configuration: configuration, prominent: prominent, compact: compact, tall: tall)
    }
}

private struct ToolButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let prominent: Bool
    let compact: Bool
    var tall = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .font(compact ? .callout.weight(.semibold) : .body.weight(.semibold))
            .labelStyle(compact ? AnyLabelStyle(VerticalToolLabel()) : AnyLabelStyle(TitleAndIconLabelStyle()))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, minHeight: compact ? 58 : 52, maxHeight: tall ? .infinity : nil)
            .padding(.horizontal, 10)
            .foregroundStyle(prominent ? (isEnabled ? Color.black : Color.secondary) : (isEnabled ? Color.primary : Color.secondary))
            // 案1 機材ふう: 印刷は琥珀色で塗りつぶし、ほかは細い線の枠だけ。押すと琥珀色がにじむ
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(prominent
                          ? (isEnabled ? Kizai.amber.opacity(configuration.isPressed ? 0.7 : 1) : Color.secondary.opacity(0.22))
                          : Kizai.amber.opacity(configuration.isPressed ? 0.22 : 0))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(prominent && isEnabled ? Color.clear : Kizai.line, lineWidth: 1)
            )
            .shadow(color: prominent && isEnabled ? Kizai.amber.opacity(0.35) : .clear, radius: 12)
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
    var title: String? = nil
    /// 文字を縦書きにする(縦向きの写真の画面)
    var vertical = false
    /// 細い列に置くとき、フィルム切れの文字を短くする
    var short = false

    private var text: String {
        printer.filmLeft == 0 ? (vertical || short ? "フィルムなし" : "フィルムがありません") : (title ?? (model.simpleMode ? "シンプルで印刷" : "印刷"))
    }

    var body: some View {
        Button {
            model.requestPrint(ids)
        } label: {
            if vertical {
                TategakiLabel(text: text, systemImage: "printer.fill")
            } else {
                TLabel(text, systemImage: "printer.fill")
            }
        }
        .buttonStyle(ToolButtonStyle(prominent: true, compact: compact, tall: vertical))
        .disabled(ids.isEmpty || printer.filmLeft == 0 || printer.isRunning)
    }
}

/// 縦書きの文字(上に絵、その下に1文字ずつ)
struct TategakiLabel: View {
    let text: String
    let systemImage: String

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: systemImage).font(.body).padding(.bottom, 4)
            ForEach(Array(text.enumerated()), id: \.offset) { _, ch in
                Text(String(ch))
                    .font(text.count > 5 ? .footnote.weight(.semibold) : .body.weight(.semibold))
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 10)
    }
}

/// 写真アプリへの保存の結果を短く出す(0.20.5 までの写真の画面にあったもの。長い理由は設定の窓に出る)
struct LibraryNoteBadge: View {
    let note: String
    @Environment(\.turned) private var turned

    var body: some View {
        if !note.isEmpty {
            let ok = note == "写真アプリにも保存しました"
            // 回した画面では、細い列に1行で入るよう短くする
            TLabel(ok ? "写真アプリに保存済み" : (turned ? "保存できません(設定に)" : "写真アプリに保存できません(理由は設定に)"),
                   systemImage: ok ? "checkmark.circle" : "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(ok ? Color.secondary : Color.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: 写真が届く前の見本の絵(0.21.2(31))
// 写真の画面と同じ並び(左に写真、右に幅 200 の列)。列には「受け取り中」だけを出す

struct IncomingPreviewScreen: View {
    @EnvironmentObject var model: AppModel
    let image: UIImage

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                GeometryReader { area in
                    let stand = image.size.height > image.size.width
                    let inner = CGSize(width: area.size.width - 20, height: area.size.height - 20)
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.medium)
                        .scaledToFit()
                        .frame(width: stand ? inner.height : inner.width, height: stand ? inner.width : inner.height)
                        .rotationEffect(.degrees(stand ? -90 : 0))
                        .frame(width: area.size.width, height: area.size.height)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                VStack(spacing: 14) {
                    ProgressView().controlSize(.large)
                    TText("受け取り中…")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                }
                .frame(width: 200)
                .frame(maxHeight: .infinity)
                .padding(.trailing, 12)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .background(Color(uiColor: .systemBackground))
        // 押すと、見本の絵を閉じて元の画面にもどる
        .contentShape(Rectangle())
        .onTapGesture { model.clearIncoming() }
    }
}

// MARK: G2 写真の画面(写真を高さいっぱいに、ボタンは細い列)

struct PhotoScreen: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.turned) private var turned
    let photo: StoredPhoto

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            if wide {
                HStack(spacing: 0) {
                    // 横向き: 縦で撮った写真も横に倒して、横で撮った写真と同じ大きさで出す(写真の上が画面の左)。
                    // NOLI さんの依頼「縦で撮っても横で撮っても、表示の大きさを同じに」(2026-12-03、案A)
                    GeometryReader { area in
                        let stand = photo.height > photo.width
                        let inner = CGSize(width: area.size.width - 20, height: area.size.height - 20)
                        PhotoImage(photo: photo, url: model.store.url(for: photo), maxPixel: 2400)
                            .frame(width: stand ? inner.height : inner.width, height: stand ? inner.width : inner.height)
                            .rotationEffect(.degrees(stand ? -90 : 0))
                            .frame(width: area.size.width, height: area.size.height)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    controls(wide: true)
                        .frame(width: 200)
                        .padding(.vertical, 12)
                        .padding(.trailing, 12)
                }
            } else {
                // 縦向き: 横向きの並びを保ったまま、ボタンの列を下に回し、文字は縦書き(NOLI さんの縦向き案2、2026-12-02)。
                // 横長の写真は横に倒して大きく出す(写真の上が画面の左)。縦長の写真は、そのまま出す。
                // こうすると、iPad の向きによらず、縦で撮っても横で撮っても写真は同じ大きさで出る。
                VStack(spacing: 0) {
                    GeometryReader { area in
                        let lay = photo.width > photo.height
                        let inner = CGSize(width: area.size.width - 20, height: area.size.height - 20)
                        PhotoImage(photo: photo, url: model.store.url(for: photo), maxPixel: 2400)
                            .frame(width: lay ? inner.height : inner.width, height: lay ? inner.width : inner.height)
                            .rotationEffect(.degrees(lay ? -90 : 0))
                            .frame(width: area.size.width, height: area.size.height)
                    }
                    // 下の欄は、横向きの右の欄と同じ大きさのまま下に回す(NOLI さん、2026-12-03)。
                    // 欄の長さ=横向きの右の欄の高さ(画面の短い辺から上の帯などを引いたもの、約560)、欄の高さ=横向きの列の幅(200)
                    HStack {
                        Spacer(minLength: 0)
                        portraitControls
                            .frame(width: min(geo.size.width - 24, 560), height: 200)
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                }
            }
        }
        .background(Color(uiColor: .systemBackground))
    }

    private var portraitControls: some View {
        // ボタン1つの大きさは、横向きの列のボタン(幅 約176 × 高さ 52)を縦にしたもの(幅 52 × 高さ 176)
        HStack(spacing: 10) {
            DesignPrintButton(model: model, printer: model.printer, ids: [photo.id], vertical: true)
                .frame(width: 52, height: 176)
            Button { model.cropTarget = photo } label: { TategakiLabel(text: "切り抜き", systemImage: "crop") }
                .buttonStyle(ToolButtonStyle(tall: true))
                .frame(width: 52, height: 176)
            Button { model.showBrowser = true } label: { TategakiLabel(text: "写真一覧", systemImage: "square.grid.2x2") }
                .buttonStyle(ToolButtonStyle(tall: true))
                .frame(width: 52, height: 176)
            Button { model.backToWaiting() } label: { TategakiLabel(text: "撮影待ちへ", systemImage: "camera") }
                .buttonStyle(ToolButtonStyle(tall: true))
                .frame(width: 52, height: 176)
            Spacer(minLength: 8)
            VStack(alignment: .leading, spacing: 4) {
                Text("受け取った時刻").font(.caption).foregroundStyle(.secondary)
                Text(photo.receivedAt.jaTime)
                    .font(Kizai.gauge(22, weight: .medium))
                    .foregroundStyle(Kizai.amberText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                LibraryNoteBadge(note: model.libraryNote)
                Spacer(minLength: 0)
                Text("点線の中が印刷されます")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            .frame(width: 176, alignment: .leading)
        }
        .padding(12)
        .glass(22)
    }

    @ViewBuilder
    private func controls(wide: Bool) -> some View {
        let buttons = Group {
            DesignPrintButton(model: model, printer: model.printer, ids: [photo.id], short: true)
            Button { model.cropTarget = photo } label: { TLabel("切り抜き", systemImage: "crop") }
                .buttonStyle(ToolButtonStyle())
            Button { model.showBrowser = true } label: { TLabel("写真一覧", systemImage: "square.grid.2x2") }
                .buttonStyle(ToolButtonStyle())
            Button { model.backToWaiting() } label: { TLabel("撮影待ちへ", systemImage: "camera") }
                .buttonStyle(ToolButtonStyle())
        }
        if wide {
            VStack(spacing: 10) {
                VStack(spacing: 2) {
                    TText("受け取った時刻").font(.caption).foregroundStyle(.secondary)
                    TText(photo.receivedAt.jaTime)
                        // 縦向き(文字を縦に並べる)のときは、列に収まるよう小さめ
                        .font(Kizai.gauge(turned ? 17 : 26, weight: .medium))
                        .foregroundStyle(Kizai.amberText)
                }
                LibraryNoteBadge(note: model.libraryNote)
                    .multilineTextAlignment(.center)
                    .padding(.bottom, 4)
                Spacer(minLength: 0)
                buttons
                TText("点線の中が印刷されます")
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
