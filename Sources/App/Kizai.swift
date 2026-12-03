import SwiftUI

/// 見た目「案1 機材ふう」(NOLI さんが選んだ、2026-12-03): 黒地に琥珀色、細い線の枠、計器のような数字
enum Kizai {
    /// 琥珀色(印刷ボタン・時刻・印刷される範囲の線)
    static let amber = Color(red: 1.0, green: 0.69, blue: 0.0)
    /// 文字や小さなボタンに使う琥珀色。明るい表示(白地)では、読めるよう濃い茶色寄りにする
    static let amberText = Color(uiColor: UIColor { t in
        t.userInterfaceStyle == .dark ? UIColor(red: 1.0, green: 0.69, blue: 0.0, alpha: 1) : UIColor(red: 0.60, green: 0.36, blue: 0.0, alpha: 1)
    })
    /// 細い線の色(明るい表示でも暗い表示でも見える)
    static let line = Color.primary.opacity(0.22)
    /// 計器のような数字
    static func gauge(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}
