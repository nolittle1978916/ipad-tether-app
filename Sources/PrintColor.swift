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

    /// 見比べシートで、各コマに付ける印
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
    /// 各コマに補正なし・弱・中・強をかけて、左上から A・B・C・D の印を付けた1枚の絵にする。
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

        let gap = 6
        for (i, kind) in PrintCorrection.sheetCells.enumerated() {
            let inner = CGSize(width: cellW - 2 * gap, height: cellH - 2 * gap)
            guard let c = CGContext(data: nil, width: Int(inner.width), height: Int(inner.height), bitsPerComponent: 8,
                                    bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            c.interpolationQuality = .high
            c.draw(cropped, in: CGRect(origin: .zero, size: inner))
            apply(kind.params, ctx: c)
            guard let cell = c.makeImage() else { return nil }
            let col = i % 2
            let row = i / 2            // 0 が上の段
            let x = col * cellW + gap
            let y = sheetH - (row + 1) * cellH + gap   // 下から数える座標
            sheet.draw(cell, in: CGRect(x: x, y: y, width: Int(inner.width), height: Int(inner.height)))
            // 印(黒い丸に白い文字)を、各コマの左上に
            let r: CGFloat = 46
            let cx = CGFloat(x) + 20 + r
            let cy = CGFloat(y) + inner.height - 20 - r
            sheet.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.75))
            sheet.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r))
            PrintImage.drawText(sheet, kind.letter, x: cx, y: cy, size: 62, color: CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        }
        return sheet.makeImage()
    }
}
