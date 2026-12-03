import SwiftUI
import UIKit

/// 見た目「計器」(黒×琥珀)。2026-12-04、NOLI さんが受け取ったデザイン案(仕様書 v2.1)を全部取り入れる、と決めたもの。
/// 色の値は仕様書 §3.2 の変数表のとおり。琥珀(accent)は「押せる主ボタン・選択中・強調数字」の3つにだけ使う。
enum Kizai {
    private static func dyn(_ dark: UInt32, _ light: UInt32, _ da: CGFloat = 1, _ la: CGFloat = 1) -> Color {
        Color(uiColor: UIColor { t in
            let v = t.userInterfaceStyle == .light ? light : dark
            let a = t.userInterfaceStyle == .light ? la : da
            return UIColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: a)
        })
    }

    /// 下地(ダーク #0A0C0F 青みのある黒 / ライト #F2F1EE)
    static let bgBase = dyn(0x0A0C0F, 0xF2F1EE)
    /// レールの地(ダーク 白3% / ライト 黒4%)
    static let bgRail = dyn(0xFFFFFF, 0x000000, 0.03, 0.04)
    /// 窓・行の地
    static let bgPanel = dyn(0x15171B, 0xFFFFFF)
    /// 見出し・数値
    static let textPrimary = dyn(0xE9E7E2, 0x17181B)
    /// 補助の文字
    static let textSecondary = dyn(0xFFFFFF, 0x000000, 0.55, 0.60)
    /// 枠・区切りの線
    static let line = dyn(0xFFFFFF, 0x000000, 0.10, 0.10)
    /// 琥珀(主ボタンの塗り・印刷される範囲の点線)。塗りに使うのでダークの値に固定
    static let amber = Color(red: 0xF0 / 255.0, green: 0xA3 / 255.0, blue: 0x3C / 255.0)
    /// 琥珀(文字・選択中)。ライトでは読めるよう濃い色(#9A6414)
    static let amberText = dyn(0xF0A33C, 0x9A6414)
    /// 琥珀の上の文字
    static let accentInk = Color(red: 0x17 / 255.0, green: 0x13 / 255.0, blue: 0x0B / 255.0)

    /// レールの幅・ボタンの大きさ(仕様書 §3.3)
    static let railWidth: CGFloat = 68
    static let mainButton: CGFloat = 56
    static let subButton: CGFloat = 48

    /// 計器のような数字(等幅)
    static func gauge(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}
