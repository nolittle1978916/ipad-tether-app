import SwiftUI

// iPad を縦にしたときも、横向きの画面の並び・大きさ・位置をそのまま保ち、文字の向きだけ変える
// (NOLI さんの依頼、2026-12-03。iPhone のカメラアプリのような作り)。
// 縦向きのときは、横向きの画面をまるごと時計回りに90度回して出す。
// 回した画面の中の文字は、1文字ずつ反時計回りに90度回して並べるので、見る人には縦書きで読める。

private struct TurnedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// true: いまは iPad が縦向きで、横向きの画面を回して出している
    var turned: Bool {
        get { self[TurnedKey.self] }
        set { self[TurnedKey.self] = newValue }
    }
}

/// 縦向きのときは、中身を横向きの大きさで並べてから、時計回りに90度回して出す
struct TurnedContainer<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        GeometryReader { g in
            let portrait = g.size.height > g.size.width
            if portrait {
                content()
                    .environment(\.turned, true)
                    .frame(width: g.size.height, height: g.size.width)
                    .rotationEffect(.degrees(90))
                    .frame(width: g.size.width, height: g.size.height)
            } else {
                content()
                    .environment(\.turned, false)
            }
        }
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
    }
}

/// 文字。回した画面の中では、1文字ずつ反時計回りに90度回して並べる(見る人には縦書き)
struct TText: View {
    let text: String
    /// 長い文で、回した画面のときに折り返す文字数(1行=見る人には縦の1列。列は右から左へ並ぶ)
    var wrapAt: Int?
    @Environment(\.turned) private var turned

    init(_ text: String, wrapAt: Int? = nil) {
        self.text = text
        self.wrapAt = wrapAt
    }

    private var lines: [String] {
        let chars = Array(text)
        guard let n = wrapAt, n > 0, chars.count > n else { return [text] }
        return stride(from: 0, to: chars.count, by: n).map { String(chars[$0..<min($0 + n, chars.count)]) }
    }

    var body: some View {
        if turned {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    HStack(spacing: 0) {
                        ForEach(Array(line.enumerated()), id: \.offset) { _, ch in
                            SwapSize {
                                Text(String(ch))
                                    .fixedSize()
                                    .rotationEffect(.degrees(-90))
                            }
                        }
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
        } else {
            Text(text)
        }
    }
}

/// 絵。回した画面の中では、反時計回りに90度回す
struct TIcon: View {
    let name: String
    @Environment(\.turned) private var turned

    init(_ name: String) { self.name = name }

    var body: some View {
        if turned {
            SwapSize {
                Image(systemName: name)
                    .rotationEffect(.degrees(-90))
            }
        } else {
            Image(systemName: name)
        }
    }
}

/// 絵と文字のボタンの中身(Label の代わり)。回した画面では、絵も文字も読める向きになる
struct TLabel: View {
    let text: String
    let systemImage: String

    init(_ text: String, systemImage: String) {
        self.text = text
        self.systemImage = systemImage
    }

    var body: some View {
        HStack(spacing: 8) {
            TIcon(systemImage)
            TText(text)
        }
    }
}

/// かたまり(窓など)を、回した画面の中でまるごと読める向きにもどす。
/// 中身は縦長の場所に並べ直されるので、文字は横書きのまま読める
struct UprightBlock<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @Environment(\.turned) private var turned

    var body: some View {
        if turned {
            GeometryReader { g in
                content()
                    .environment(\.turned, false)
                    .frame(width: g.size.height, height: g.size.width)
                    .rotationEffect(.degrees(-90))
                    .frame(width: g.size.width, height: g.size.height)
            }
        } else {
            content()
        }
    }
}

/// 中身の幅と高さを入れかえた大きさを、場所として取る(90度回した文字・絵が、となりと重ならないように)
struct SwapSize: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let v = subviews.first else { return .zero }
        let s = v.sizeThatFits(.unspecified)
        return CGSize(width: s.height, height: s.width)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let v = subviews.first else { return }
        v.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: .unspecified)
    }
}
