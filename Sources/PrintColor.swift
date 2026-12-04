import Foundation
import CoreGraphics

// 印刷の色の補正(テスト12)。
// 公式アプリ「instax mini Link」は、Link+ に送る画像の色を、元の画像から大きく変えている(通信の記録で確認)。
// 補正なしで送ると、純正の印刷より、暗く青紫っぽく見える(NOLI さんの実機の印刷で確認、2026年11月30日〜12月1日)。
// そこで、NOLI さんが公式アプリで印刷した「色の表」の記録から、公式の色の変え方を測って作った表(OfficialLook)を使う。
// 前に作った弱・中・強の3つの補正と4つ並べのシートは、向きが逆だったので、なくした(履歴には残っている)。

/// 画面で選ぶ補正の種類
enum PrintCorrection: Int, CaseIterable, Identifiable {
    /// 何も変えない(今までと同じ)
    case none = 0
    /// 公式アプリの色の変え方を、測って真似たもの
    case official

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .none: return "補正なし"
        case .official: return "純正ふう"
        }
    }

    /// 色の表。補正なしのときは nil
    var lut: ColorLUT? {
        switch self {
        case .none: return nil
        case .official: return OfficialLook.lut
        }
    }
}

enum PrintColor {
    /// 8 ビットの RGBX(右端の1バイトは使わない)の画像の中身を、選んだ補正で、その場で変える
    static func apply(_ correction: PrintCorrection, ctx: CGContext) {
        guard let lut = correction.lut else { return }
        apply(lut: lut, ctx: ctx)
    }
}

// MARK: 純正アプリふうの色(色の表)

/// 3次元の色の表。赤・緑・青の各軸に n 個の節があり、各節に変換後の赤・緑・青(0〜255)が入っている。
/// 節のあいだは直線で補う(三線形補間)。純正アプリが送る画像の色の変え方を、色の表の印刷から測って作る。
struct ColorLUT {
    let n: Int
    /// n×n×n×3 個。並びは [赤の節][緑の節][青の節][赤,緑,青]
    let table: [Float]

    init?(n: Int, bytes: [UInt8]) {
        guard n >= 2, bytes.count == n * n * n * 3 else { return nil }
        self.n = n
        self.table = bytes.map { Float($0) }
    }

    init?(base64: String, n: Int) {
        guard let d = Data(base64Encoded: base64) else { return nil }
        self.init(n: n, bytes: [UInt8](d))
    }

    /// 何も変えない表
    static func identity(n: Int) -> ColorLUT {
        var bytes = [UInt8]()
        bytes.reserveCapacity(n * n * n * 3)
        for r in 0..<n {
            for g in 0..<n {
                for b in 0..<n {
                    for v in [r, g, b] { bytes.append(UInt8((Double(v) * 255.0 / Double(n - 1)).rounded())) }
                }
            }
        }
        return ColorLUT(n: n, bytes: bytes)!
    }

    /// 入力 0〜255 の色を、表で変換する(出力は 0〜255)
    func map(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let scale = Double(n - 1) / 255.0
        let fr = min(max(r, 0), 255) * scale
        let fg = min(max(g, 0), 255) * scale
        let fb = min(max(b, 0), 255) * scale
        let ir = min(Int(fr), n - 2), ig = min(Int(fg), n - 2), ib = min(Int(fb), n - 2)
        let tr = fr - Double(ir), tg = fg - Double(ig), tb = fb - Double(ib)
        var out = (0.0, 0.0, 0.0)
        for dr in 0...1 {
            for dg in 0...1 {
                for db in 0...1 {
                    let w = (dr == 1 ? tr : 1 - tr) * (dg == 1 ? tg : 1 - tg) * (db == 1 ? tb : 1 - tb)
                    let base = (((ir + dr) * n + (ig + dg)) * n + (ib + db)) * 3
                    out.0 += w * Double(table[base])
                    out.1 += w * Double(table[base + 1])
                    out.2 += w * Double(table[base + 2])
                }
            }
        }
        return out
    }
}

extension PrintColor {
    /// 8 ビットの RGBX の画像の中身を、色の表で、その場で変換する
    static func apply(lut: ColorLUT, ctx: CGContext) {
        guard let base = ctx.data else { return }
        apply(lut: lut, rgbx: base.assumingMemoryBound(to: UInt8.self),
              width: ctx.width, height: ctx.height, bytesPerRow: ctx.bytesPerRow)
    }

    static func apply(lut: ColorLUT, rgbx: UnsafeMutablePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int) {
        for y in 0..<height {
            var px = rgbx + y * bytesPerRow
            for _ in 0..<width {
                let o = lut.map(Double(px[0]), Double(px[1]), Double(px[2]))
                px[0] = UInt8(max(0, min(255, Int(o.0.rounded()))))
                px[1] = UInt8(max(0, min(255, Int(o.1.rounded()))))
                px[2] = UInt8(max(0, min(255, Int(o.2.rounded()))))
                px += 4
            }
        }
    }
}

// MARK: 明るさ・彩度の手直し(印刷の確認の窓で選ぶ。NOLI さん 2026-12-04「念のために彩度を少し上げる」「明るさを少し上下」)

/// 印刷の明るさ・コントラスト・彩度の段階。どれも -10〜+10(NOLI さん 2026-12-04「上下10段程度」)。0 は何も変えない
/// (NOLI さん 2026-12-04「コントラストを上下させられるボタンも」)
struct PrintTone: Equatable {
    var brightness = 0
    var saturation = 0
    var contrast = 0

    static let range = -10...10

    var isNeutral: Bool { brightness == 0 && saturation == 0 && contrast == 0 }

    /// 明るさ: 中間の明るさを1段で約1.5%動かす曲線(白と黒の端は動かさない)。±10段で約±18%
    var gamma: Double { pow(0.96, Double(brightness)) }
    /// 彩度: 1段で 4% 上げ下げ(±10段で ±40%)
    var saturationFactor: Double { 1 + 0.04 * Double(saturation) }
    /// コントラスト: 1段で 3%(中間の明るさを中心に、明暗の差を広げる・せばめる。±10段で ±30%)
    var contrastFactor: Double { 1 + 0.03 * Double(contrast) }

    var label: String {
        var parts: [String] = []
        if brightness != 0 { parts.append("明るさ\(brightness > 0 ? "+" : "")\(brightness)") }
        if contrast != 0 { parts.append("コントラスト\(contrast > 0 ? "+" : "")\(contrast)") }
        if saturation != 0 { parts.append("彩度\(saturation > 0 ? "+" : "")\(saturation)") }
        return parts.joined(separator: "・")
    }
}

extension PrintColor {
    /// 8 ビットの RGBX の画像を、その場で明るさ・彩度だけ変える
    static func apply(tone: PrintTone, ctx: CGContext) {
        guard !tone.isNeutral, let base = ctx.data else { return }
        apply(tone: tone, rgbx: base.assumingMemoryBound(to: UInt8.self), width: ctx.width, height: ctx.height, bytesPerRow: ctx.bytesPerRow)
    }

    static func apply(tone: PrintTone, rgbx: UnsafeMutablePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int) {
        guard !tone.isNeutral else { return }
        let g = tone.gamma
        var curve = [Double](repeating: 0, count: 256)
        let c = tone.contrastFactor
        for i in 0..<256 {
            let v = pow(Double(i) / 255, g)
            curve[i] = 255 * min(1, max(0, 0.5 + (v - 0.5) * c))
        }
        let k = tone.saturationFactor
        for y in 0..<height {
            var px = rgbx + y * bytesPerRow
            for _ in 0..<width {
                var r = curve[Int(px[0])], gg = curve[Int(px[1])], b = curve[Int(px[2])]
                if k != 1 {
                    let l = 0.299 * r + 0.587 * gg + 0.114 * b
                    r = l + (r - l) * k; gg = l + (gg - l) * k; b = l + (b - l) * k
                }
                px[0] = UInt8(max(0, min(255, Int(r.rounded()))))
                px[1] = UInt8(max(0, min(255, Int(gg.rounded()))))
                px[2] = UInt8(max(0, min(255, Int(b.rounded()))))
                px += 4
            }
        }
    }
}
