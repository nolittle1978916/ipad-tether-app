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
        // NOLI さん 2026-12-04「A案を採用」。設定の切りかえはなくした(案B・案Cは画面の写しの確認用に残すだけ)
        return "keiki"
    }
    static var ginen: Bool { plan == "ginen" }
    /// 案C(仕様書 v3、2026-12-04 届いた案): 右に幅130の操作列。色も v3 の値
    static var v3: Bool { plan == "v3" }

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
    static var bgBase: Color { v3 ? dyn(0x090B0D, 0xEDECE7) : dyn(ginen ? 0x12100C : 0x0A0C0F, 0xF2F1EE) }
    /// レールの地(ダーク 白3% / ライト 黒4%)
    static var bgRail: Color { v3 ? dyn(0x121518, 0xF3F1EC) : dyn(0xFFFFFF, 0x000000, 0.03, 0.04) }
    /// 窓・行の地
    static var bgPanel: Color { v3 ? dyn(0x121518, 0xF3F1EC) : dyn(ginen ? 0x1B1813 : 0x15171B, 0xFFFFFF) }
    /// 見出し・数値
    static var textPrimary: Color { v3 ? dyn(0xF0EEE8, 0x252522) : dyn(0xE9E7E2, 0x17181B) }
    /// 補助の文字
    static var textSecondary: Color { v3 ? dyn(0xA8AFB4, 0x5C5F5D) : dyn(0xFFFFFF, 0x000000, 0.55, 0.60) }
    /// 枠・区切りの線
    static var line: Color { v3 ? dyn(0x363B40, 0xB4B2AB) : dyn(0xFFFFFF, 0x000000, 0.10, 0.10) }
    /// 琥珀(主ボタンの塗り・印刷される範囲の点線)。塗りに使うのでダークの値に固定
    static var amber: Color { v3 ? dyn(0xDBB174, 0x88602C) : hex(ginen ? 0xE8E2D2 : 0xF0A33C) }
    /// 琥珀(文字・選択中)。ライトでは読めるよう濃い色(#9A6414)
    static var amberText: Color { v3 ? dyn(0xDBB174, 0x88602C) : (ginen ? dyn(0xE8E2D2, 0x8A7F5C) : dyn(0xF0A33C, 0x9A6414)) }
    /// 琥珀の上の文字
    static var accentInk: Color { v3 ? dyn(0x20190F, 0xFFF9ED) : hex(ginen ? 0x1C1A14 : 0x17130B) }

    /// 案C: 印刷キーを押したときの色・ほかのボタンを押したときの面の色・警告帯の地
    static var amberPressed: Color { dyn(0xB88B4B, 0x6E471D) }
    static var pressSurface: Color { dyn(0x191D20, 0xE5E3DD) }
    static var alertBand: Color { hex(0xA9323A) }
    /// 案C: 状態の色(仕様書 v3 S2。通常・黄・オレンジ・赤)
    static var stNormal: Color { textPrimary }
    static var stYellow: Color { dyn(0xE6CC6E, 0x806300) }
    static var stOrange: Color { dyn(0xE7A568, 0x9D4A12) }
    static var stRed: Color { dyn(0xEF7D80, 0xAA2631) }
    /// ボタンの列の地と丸いボタン(NOLI さん 2026-12-04「案2 中くらいのグレー」。暗い表示だけグレー、明るい表示はこれまでの色)
    static var railFill: Color { dyn(0x4A4D52, 0xE8E7E4) }
    static var railButton: Color { dyn(0x5E6268, 0xFFFFFF) }
    /// 列の名前の文字(グレーの地でも読めるよう、暗い表示では少し明るく)
    static var railLabel: Color { dyn(0xFFFFFF, 0x000000, 0.82, 0.60) }
    /// 案C: 右の操作列の幅
    static let columnWidth: CGFloat = 130
    /// いまの案の、右の列の幅
    static var sideWidth: CGFloat { v3 ? columnWidth : railWidth }

    /// レールの幅・ボタンの大きさ(仕様書 §3.3)
    /// 12/6 NOLI さん「印刷とライブに戻るを大きめに」: 68 → 112(写真の左のはみ出し表示を小さくして作る)
    static let railWidth: CGFloat = 112
    static let bigButton: CGFloat = 84
    static let mainButton: CGFloat = 56
    static let subButton: CGFloat = 48

    /// 計器のような数字(等幅)
    static func gauge(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}
