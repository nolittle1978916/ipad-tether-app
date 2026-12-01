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
