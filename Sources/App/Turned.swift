import SwiftUI
import UIKit

// iPad を縦にしたときも、横向きの画面の並び・大きさ・位置をそのまま保ち、文字の向きだけ変える
// (NOLI さんの依頼、2026-12-03。iPhone のカメラアプリのような作り)。
// 縦向きのときは、横向きの画面をまるごと時計回りに90度回して出す。
// 回した画面の中の文字は、1文字ずつ反時計回りに90度回して並べるので、見る人には縦書きで読める。

private struct TurnedKey: EnvironmentKey {
    static let defaultValue = false
}

private struct RailLeftKey: EnvironmentKey {
    static let defaultValue = false
}

/// ボタンの列を、iPad の画面側のカメラ(前のカメラ)がある辺に置くための、いまの向き(NOLI さん 2026-12-04)。
/// iPad mini 7 の前のカメラは、縦に持ったときの上の短い辺にある。
/// - 横向き: カメラが左右どちらでも、列は右(NOLI さん 2026-12-04「横向きさかさまはそのままでいい」)
/// - 縦向き(カメラが上): 列は上 / 上下さかさま(カメラが下): 列は下
@MainActor
final class CameraEdge: ObservableObject {
    static let shared = CameraEdge()
    @Published private(set) var orientation: UIInterfaceOrientation = .landscapeLeft
    private var token: NSObjectProtocol?

    private init() {
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        token = NotificationCenter.default.addObserver(forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in CameraEdge.shared.refreshSoon() }
        }
        refresh()
    }

    /// 画面が回り終わるまで少し時間がかかるので、何回か読み直す
    func refreshSoon() {
        refresh()
        for d in [0.15, 0.4, 0.8] {
            DispatchQueue.main.asyncAfter(deadline: .now() + d) { [weak self] in self?.refresh() }
        }
    }

    func refresh() {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive } ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard let o = scene?.interfaceOrientation, o != .unknown, o != orientation else { return }
        orientation = o
    }

    /// 横向きの画面(回す前)で、列を左に置くか
    var railLeft: Bool {
        #if DEBUG
        // 画面の写し(開発用)で、カメラの辺を決めて写すとき
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-camSide"), i + 1 < a.count { return a[i + 1] == "left" || a[i + 1] == "top" }
        #endif
        switch orientation {
        case .landscapeLeft: return false   // ホーム側(下の辺)が左 → カメラは右
        case .landscapeRight: return false  // カメラは左。ただし横向きは、いつも右に置く(NOLI さん「横向きさかさまはそのままでいい」)
        case .portrait: return true          // 縦向きは時計回りに90度回して出すので、左の列が上に来る
        case .portraitUpsideDown: return true   // 12/5 NOLI さん「縦もさかさまの縦も上に」
        default: return false
        }
    }
}

extension EnvironmentValues {
    /// true: ボタンの列を(回す前の横向きの画面で)左に置く
    var railLeft: Bool {
        get { self[RailLeftKey.self] }
        set { self[RailLeftKey.self] = newValue }
    }

    /// true: いまは iPad が縦向きで、横向きの画面を回して出している
    var turned: Bool {
        get { self[TurnedKey.self] }
        set { self[TurnedKey.self] = newValue }
    }
}

/// 縦向きのときは、中身を横向きの大きさで並べてから、時計回りに90度回して出す
struct TurnedContainer<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @ObservedObject private var edge = CameraEdge.shared

    var body: some View {
        // 中身は1つだけにして、大きさと回し方だけを変える(iPad を回しても、切り抜きの途中や選んだ写真が消えないように)
        GeometryReader { g in
            let portrait = g.size.height > g.size.width
            content()
                .environment(\.turned, portrait)
                .environment(\.railLeft, edge.railLeft)
                .frame(width: portrait ? g.size.height : g.size.width, height: portrait ? g.size.width : g.size.height)
                .rotationEffect(.degrees(portrait ? 90 : 0))
                .frame(width: g.size.width, height: g.size.height)
        }
        .ignoresSafeArea()   // 案A: 画面のふちまで使う(写真をできるだけ大きく)
        .background(Kizai.bgBase.ignoresSafeArea())
        .onAppear { edge.refreshSoon() }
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

    /// 折り返し。英数字のつながり(IP の住所 172.20.10.1 など)は、途中で切らない
    private var lines: [String] {
        guard let n = wrapAt, n > 0, text.count > n else { return [text] }
        var tokens: [String] = []
        var run = ""
        for ch in text {
            if ch.isASCII && (ch.isLetter || ch.isNumber || ".:/-+%_".contains(ch)) {
                run.append(ch)
            } else {
                if !run.isEmpty { tokens.append(run); run = "" }
                tokens.append(String(ch))
            }
        }
        if !run.isEmpty { tokens.append(run) }
        var out: [String] = []
        var cur = ""
        for t in tokens {
            if !cur.isEmpty && cur.count + t.count > n {
                out.append(cur)
                cur = ""
            }
            cur += t
        }
        if !cur.isEmpty { out.append(cur) }
        return out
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
