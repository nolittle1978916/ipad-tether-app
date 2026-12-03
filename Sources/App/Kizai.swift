import SwiftUI
import UIKit

/// 見た目「計器」(黒×琥珀)。2026-12-04、NOLI さんが受け取ったデザイン案(仕様書 v2.1)を全部取り入れる、と決めたもの。
/// 色の値は仕様書 §3.2 の変数表のとおり。琥珀(accent)は「押せる主ボタン・選択中・強調数字」の3つにだけ使う。
enum Kizai {
    /// 色の案(設定で切りかえ。NOLI さん 2026-12-04「両方を実際のアプリで試したい」)
    /// keiki = 案A「計器」(黒×琥珀、既定) / ginen = 案B「銀塩」(暖黒×霜色)。仕様書 §3.5 の変数5個だけを差しかえる
    static var plan: String {
        #if DEBUG
        // 画面の写し(開発用)で、銀塩の色を写すとき
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-plan"), i + 1 < a.count { return a[i + 1] }
        #endif
        return UserDefaults.standard.string(forKey: "colorPlan") ?? "keiki"
    }
    static var ginen: Bool { plan == "ginen" }

    private static func hex(_ v: UInt32) -> Color {
        Color(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255)
    }

    private static func dyn(_ dark: UInt32, _ light: UInt32, _ da: CGFloat = 1, _ la: CGFloat = 1) -> Color {
        Color(uiColor: UIColor { t in
            let v = t.userInterfaceStyle == .light ? light : dark
            let a = t.userInterfaceStyle == .light ? la : da
            return UIColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: a)
        })
    }

    /// 下地(ダーク #0A0C0F 青みのある黒 / ライト #F2F1EE)
    static var bgBase: Color { dyn(ginen ? 0x12100C : 0x0A0C0F, 0xF2F1EE) }
    /// レールの地(ダーク 白3% / ライト 黒4%)
    static let bgRail = dyn(0xFFFFFF, 0x000000, 0.03, 0.04)
    /// 窓・行の地
    static var bgPanel: Color { dyn(ginen ? 0x1B1813 : 0x15171B, 0xFFFFFF) }
    /// 見出し・数値
    static let textPrimary = dyn(0xE9E7E2, 0x17181B)
    /// 補助の文字
    static let textSecondary = dyn(0xFFFFFF, 0x000000, 0.55, 0.60)
    /// 枠・区切りの線
    static let line = dyn(0xFFFFFF, 0x000000, 0.10, 0.10)
    /// 琥珀(主ボタンの塗り・印刷される範囲の点線)。塗りに使うのでダークの値に固定
    static var amber: Color { hex(ginen ? 0xE8E2D2 : 0xF0A33C) }
    /// 琥珀(文字・選択中)。ライトでは読めるよう濃い色(#9A6414)
    static var amberText: Color { ginen ? dyn(0xE8E2D2, 0x8A7F5C) : dyn(0xF0A33C, 0x9A6414) }
    /// 琥珀の上の文字
    static var accentInk: Color { hex(ginen ? 0x1C1A14 : 0x17130B) }

    /// レールの幅・ボタンの大きさ(仕様書 §3.3)
    static let railWidth: CGFloat = 68
    static let mainButton: CGFloat = 56
    static let subButton: CGFloat = 48

    /// 計器のような数字(等幅)
    static func gauge(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}
