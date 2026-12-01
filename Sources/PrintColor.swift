import Foundation
import CoreGraphics
import CoreText

// 印刷の色の補正(テスト12)。
// これまでの印刷(補正なし)は、色がうすめで、明るい灰色が白にとけて見えた(NOLI さんの実機の印刷で確認、2026年11月30日)。
// 公式アプリは、送る画像に色の補正をしている(記録から分かった)が、写真1枚分の記録だけでは、式を正しく取り出せなかった。
// そこで、強さの違う補正を3つ作り、同じ写真を1枚のフィルムに4つ並べて印刷して(補正なし・弱・中・強)、
// NOLI さんが見て選べるようにする。ここにある数字は、見比べのための仮の値で、選んだ結果を見て決め直す。

/// 補正の数字。
struct ColorParams: Equatable {
    /// 明るいほうを縮め始める入力の位置(0〜1)
    var knee: Double
    /// 入力が真っ白(1.0)のとき、出力をどこまで下げるか(0〜1)。1.0 なら縮めない
    var white: Double
    /// 色の濃さ(1.0 で変えない)
    var saturation: Double
    /// 中くらいの明るさの所に、緑を足す量(0〜1。0.02 で 255 段階のおよそ5)。赤紫がかる分を打ち消すため
    var greenLift: Double

    static let identity = ColorParams(knee: 1.0, white: 1.0, saturation: 1.0, greenLift: 0.0)
    var isIdentity: Bool { white >= 1.0 && saturation == 1.0 && greenLift == 0.0 }
}

/// 画面で選ぶ補正の種類
enum PrintCorrection: Int, CaseIterable, Identifiable {
    case none = 0
    case weak
    case medium
    case strong
    /// 同じ写真を、補正なし・弱・中・強の4つ並べて、1枚のフィルムに印刷する
    case sheet

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .none: return "補正なし"
        case .weak: return "弱"
        case .medium: return "中"
        case .strong: return "強"
        case .sheet: return "4つ並べて見比べ"
        }
    }

    /// 画面や記録で呼ぶときの印(印刷した絵には入れない)
    var letter: String {
        switch self {
        case .none: return "A"
        case .weak: return "B"
        case .medium: return "C"
        case .strong: return "D"
        case .sheet: return ""
        }
    }

    var params: ColorParams {
        switch self {
        case .none, .sheet: return .identity
        case .weak: return ColorParams(knee: 0.60, white: 0.92, saturation: 1.10, greenLift: 0.010)
        case .medium: return ColorParams(knee: 0.55, white: 0.84, saturation: 1.20, greenLift: 0.020)
        case .strong: return ColorParams(knee: 0.50, white: 0.76, saturation: 1.30, greenLift: 0.035)
        }
    }

    /// 見比べシートに並べる順(左上 A、右上 B、左下 C、右下 D)
    static let sheetCells: [PrintCorrection] = [.none, .weak, .medium, .strong]
}

enum PrintColor {
    /// 明るいほうを縮める曲線。0〜255 の入力に対する 0〜1 の出力
    static func toneCurve(_ p: ColorParams) -> [Double] {
        var lut = [Double](repeating: 0, count: 256)
        let knee = min(max(p.knee, 0.0), 0.999)
        let white = min(max(p.white, 0.0), 1.0)
        let slope = (white - knee) / (1.0 - knee)
        for i in 0..<256 {
            let x = Double(i) / 255.0
            lut[i] = x <= knee ? x : knee + (x - knee) * slope
        }
        return lut
    }

    /// 8 ビットの RGBX(右端の1バイトは使わない)の画像の中身を、その場で補正する
    static func apply(_ p: ColorParams, ctx: CGContext) {
        guard !p.isIdentity, let base = ctx.data else { return }
        apply(p, rgbx: base.assumingMemoryBound(to: UInt8.self),
              width: ctx.width, height: ctx.height, bytesPerRow: ctx.bytesPerRow)
    }

    static func apply(_ p: ColorParams, rgbx: UnsafeMutablePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int) {
        if p.isIdentity { return }
        let lut = toneCurve(p)
        for y in 0..<height {
            var px = rgbx + y * bytesPerRow
            for _ in 0..<width {
                var r = lut[Int(px[0])]
                var g = lut[Int(px[1])]
                var b = lut[Int(px[2])]
                let l = 0.299 * r + 0.587 * g + 0.114 * b
                // 色の濃さ: 明るさ(l)はそのままで、色の差だけ広げる
                r = l + p.saturation * (r - l)
                g = l + p.saturation * (g - l)
                b = l + p.saturation * (b - l)
                // 中くらいの明るさだけ、緑を足す(真っ黒と真っ白の近くにはほとんど足さない)
                let mid = 4.0 * l * (1.0 - l)
                g += p.greenLift * mid * mid
                px[0] = UInt8(max(0, min(255, Int((r * 255.0).rounded()))))
                px[1] = UInt8(max(0, min(255, Int((g * 255.0).rounded()))))
                px[2] = UInt8(max(0, min(255, Int((b * 255.0).rounded()))))
                px += 4
            }
        }
    }

    // MARK: 見比べシート

    /// 写真を、印刷と同じ切り取り(横長は 4:3、縦長は 3:4)にして、4つのコマに同じ絵を並べ、
    /// 各コマに補正なし(左上)・弱(右上)・中(左下)・強(右下)をかけた1枚の絵にする。文字・枠・すき間は入れない。
    /// 横長なら 1600×1200、縦長なら 1200×1600。
    static func makeCompareSheet(from img: CGImage) -> CGImage? {
        let w = img.width
        let h = img.height
        let landscape = w >= h
        var cw: Int
        var ch: Int
        if landscape {
            if w * 3 >= h * 4 { ch = h; cw = h * 4 / 3 } else { cw = w; ch = w * 3 / 4 }
        } else {
            if w * 4 >= h * 3 { ch = h; cw = h * 3 / 4 } else { cw = w; ch = w * 4 / 3 }
        }
        cw = max(cw, 1)
        ch = max(ch, 1)
        guard let cropped = img.cropping(to: CGRect(x: (w - cw) / 2, y: (h - ch) / 2, width: cw, height: ch)) else { return nil }

        let sheetW = landscape ? 1600 : 1200
        let sheetH = landscape ? 1200 : 1600
        let cellW = sheetW / 2
        let cellH = sheetH / 2
        let space = PrintImage.srgb
        guard let sheet = CGContext(data: nil, width: sheetW, height: sheetH, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        sheet.interpolationQuality = .high
        sheet.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        sheet.fill(CGRect(x: 0, y: 0, width: sheetW, height: sheetH))

        // コマのあいだに、すき間や枠や文字は入れない(NOLI さんの希望: 端まで目いっぱい、文字も枠もなし)。
        // どのコマかは、位置で見分ける: 左上=補正なし、右上=弱、左下=中、右下=強
        for (i, kind) in PrintCorrection.sheetCells.enumerated() {
            guard let c = CGContext(data: nil, width: cellW, height: cellH, bitsPerComponent: 8,
                                    bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            c.interpolationQuality = .high
            c.draw(cropped, in: CGRect(x: 0, y: 0, width: cellW, height: cellH))
            apply(kind.params, ctx: c)
            guard let cell = c.makeImage() else { return nil }
            let col = i % 2
            let row = i / 2            // 0 が上の段
            sheet.draw(cell, in: CGRect(x: col * cellW, y: sheetH - (row + 1) * cellH, width: cellW, height: cellH))
        }
        return sheet.makeImage()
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
