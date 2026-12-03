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
    /// 右の列の上の小さなボタン(接続を切る・設定)
    var small = false
    /// 赤い文字(接続を切る)
    var destructive = false

    func makeBody(configuration: Configuration) -> some View {
        ToolButtonBody(configuration: configuration, prominent: prominent, compact: compact, tall: tall, small: small, destructive: destructive)
    }
}

private struct ToolButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let prominent: Bool
    let compact: Bool
    var tall = false
    var small = false
    var destructive = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .font(small ? .footnote.weight(.semibold) : (compact ? .callout.weight(.semibold) : .body.weight(.semibold)))
            .labelStyle(compact ? AnyLabelStyle(VerticalToolLabel()) : AnyLabelStyle(TitleAndIconLabelStyle()))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, minHeight: small ? 38 : (compact ? 58 : 52), maxHeight: tall ? .infinity : nil)
            .padding(.horizontal, small ? 6 : 10)
            .foregroundStyle(prominent ? (isEnabled ? Color.black : Color.secondary) : (isEnabled ? (destructive ? Color.red : Color.primary) : Color.secondary))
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
    /// 絵の下に文字を置いた、背の高いボタン(案Aの右の列)
    var stacked = false

    private var text: String {
        printer.filmLeft == 0 ? (vertical || short ? "フィルムなし" : "フィルムがありません") : (title ?? (model.simpleMode ? "シンプルで印刷" : "印刷"))
    }

    var body: some View {
        Button {
            model.requestPrint(ids)
        } label: {
            if vertical {
                TategakiLabel(text: text, systemImage: "printer.fill")
            } else if stacked {
                VStack(spacing: 6) {
                    TIcon("printer.fill").font(.title)
                    TText(text).font(.title3.weight(.bold))
                }
            } else {
                TLabel(text, systemImage: "printer.fill")
            }
        }
        .buttonStyle(ToolButtonStyle(prominent: true, compact: compact, tall: vertical || stacked))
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
    /// 右の細い列(案A)では短くする
    var short = false
    @Environment(\.turned) private var turned

    var body: some View {
        if !note.isEmpty {
            let ok = note == "写真アプリにも保存しました"
            // 回した画面では、細い列に1行で入るよう短くする
            TLabel(ok ? (short ? "保存済み" : "写真アプリに保存済み") : (short ? "保存できません" : (turned ? "保存できません(設定に)" : "写真アプリに保存できません(理由は設定に)")),
                   systemImage: ok ? "checkmark.circle" : "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(ok ? Color.secondary : Color.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: 写真が届く前の見本の絵(0.21.2(31))
// 写真の画面と同じ場所に出す。右の列には「受け取り中」を出す(SideColumn)

struct IncomingPreviewScreen: View {
    @EnvironmentObject var model: AppModel
    let image: UIImage

    var body: some View {
        GeometryReader { area in
            let stand = image.size.height > image.size.width
            Image(uiImage: image)
                .resizable()
                .interpolation(.medium)
                .scaledToFit()
                .frame(width: stand ? area.size.height : area.size.width, height: stand ? area.size.width : area.size.height)
                .rotationEffect(.degrees(stand ? -90 : 0))
                .frame(width: area.size.width, height: area.size.height)
        }
        .clipped()
        .background(Color.black)
        // 押すと、見本の絵を閉じて元の画面にもどる
        .contentShape(Rectangle())
        .onTapGesture { model.clearIncoming() }
    }
}

// MARK: G2 写真の画面(案A、NOLI さん 2026-12-03: 印刷される所を画面の高さいっぱいに。ボタンは右の列 SideColumn)

struct PhotoScreen: View {
    @EnvironmentObject var model: AppModel
    let photo: StoredPhoto

    var body: some View {
        // 縦で撮った写真は横に倒して、横で撮った写真と同じ大きさで出す(写真の上が画面の左。NOLI さん、2026-12-03)
        GeometryReader { area in
            let stand = photo.height > photo.width
            PhotoImage(photo: photo, url: model.store.url(for: photo), maxPixel: 2400, focusCrop: true)
                .frame(width: stand ? area.size.height : area.size.width, height: stand ? area.size.width : area.size.height)
                .rotationEffect(.degrees(stand ? -90 : 0))
                .frame(width: area.size.width, height: area.size.height)
        }
        .clipped()
        .background(Color.black)
    }
}

/// 右の列の下半分: 写真の画面のボタン(案A)
struct PhotoSideControls: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.turned) private var turned
    let photo: StoredPhoto

    var body: some View {
        VStack(spacing: 8) {
            VStack(spacing: 2) {
                TText("受け取った時刻").font(.caption2).foregroundStyle(.secondary)
                TText(photo.receivedAt.jaTime)
                    .font(Kizai.gauge(turned ? 14 : 20, weight: .medium))
                    .foregroundStyle(Kizai.amberText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            LibraryNoteBadge(note: model.libraryNote, short: true)
                .font(.caption2)
                .multilineTextAlignment(.center)
            Spacer(minLength: 0)
            DesignPrintButton(model: model, printer: model.printer, ids: [photo.id], short: true, stacked: true)
                .frame(height: 96)
            Button { model.cropTarget = photo } label: { TLabel("切り抜き", systemImage: "crop") }
                .buttonStyle(ToolButtonStyle())
            Button { model.showBrowser = true } label: { TLabel("写真一覧", systemImage: "square.grid.2x2") }
                .buttonStyle(ToolButtonStyle())
            Button { model.backToWaiting() } label: { TLabel("撮影待ちへ", systemImage: "camera") }
                .buttonStyle(ToolButtonStyle())
            TText("点線の中が印刷されます", wrapAt: 6)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
    }
}
