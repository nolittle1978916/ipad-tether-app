import Foundation
import CoreGraphics
import ImageIO
import CoreText

// Link+ に送る画像をつくる。公式アプリの送信画像(記録)と比べて分かった作り方:
//   元の写真を「右に90度回し」、4:3 に中央で切り取り、600×800(シンプル)または 600×1600(Design Print)に拡大縮小する。
//   JPEG は 4:2:0。記録の大きさは、シンプル 58,033 バイト / Design Print 110,803 バイト。
// 色の補正は、既定ではしない(テスト12で、補正なし・弱・中・強を印刷して見比べる。PrintColor.swift)。

enum PrintMode {
    case simple
    case design

    var width: Int { 600 }
    var height: Int { self == .simple ? 800 : 1600 }
    /// 送る JPEG の大きさの上限。公式アプリが実際に送った大きさ(記録)を超えないようにしている
    var sizeCap: Int { self == .simple ? 58_000 : 110_000 }
    var label: String { self == .simple ? "シンプル" : "Design Print" }
}

struct PreparedImage {
    var jpeg: Data
    var width: Int
    var height: Int
    var quality: Double
    var note: String
}

enum PrintImageError: Error, CustomStringConvertible {
    case unreadable
    case drawFailed
    case encodeFailed
    case tooLarge(Int)

    var description: String {
        switch self {
        case .unreadable: return "画像を読めませんでした"
        case .drawFailed: return "画像を描けませんでした"
        case .encodeFailed: return "JPEG にできませんでした"
        case .tooLarge(let n): return "画質を下げても、大きさの上限に収まりませんでした(最小で \(n) バイト)"
        }
    }
}

struct JPEGInfo {
    var width = 0
    var height = 0
    var isBaseline = false
    var isProgressive = false
    /// (成分番号, 横の比, 縦の比)
    var components: [(id: Int, h: Int, v: Int)] = []
    var markers: [UInt8] = []

    var is420: Bool {
        guard components.count == 3 else { return false }
        return components[0].h == 2 && components[0].v == 2
            && components[1].h == 1 && components[1].v == 1
            && components[2].h == 1 && components[2].v == 1
    }
    var hasICC: Bool { markers.contains(0xE2) }
}

enum PrintImage {
    static let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

    // MARK: 読む

    /// 向き情報(EXIF)を反映して、長いほうの辺が maxPixel 以下になるように読む
    static func decode(_ data: Data, maxPixel: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    // MARK: 作る

    static func prepare(source: Data, mode: PrintMode, correction: PrintCorrection = .none, crop: CropRect? = nil) throws -> PreparedImage {
        guard let img = decode(source, maxPixel: 2400) else { throw PrintImageError.unreadable }
        if correction == .sheet { return try prepareSheet(image: img, mode: mode) }
        return try prepare(image: img, mode: mode, correction: correction, crop: crop)
    }

    /// 同じ写真を、補正なし・弱・中・強の4つ並べた1枚(見比べシート)にして、印刷用の画像にする
    static func prepareSheet(source: Data, mode: PrintMode) throws -> PreparedImage {
        guard let img = decode(source, maxPixel: 2400) else { throw PrintImageError.unreadable }
        return try prepareSheet(image: img, mode: mode)
    }

    static func prepareSheet(image: CGImage, mode: PrintMode) throws -> PreparedImage {
        guard let sheet = PrintColor.makeCompareSheet(from: image) else { throw PrintImageError.drawFailed }
        var p = try prepare(image: sheet, mode: mode, correction: .none)
        p.note = "見比べシート(左上=補正なし・右上=弱・左下=中・右下=強。写真が正しい向きに見えるよう、フィルムを横向き=厚い余白が右にして見たときの並び。文字・枠なし)。" + p.note
        return p
    }

    /// crop: 切り抜きの範囲(本番アプリの編集画面で決めたもの)。nil なら、今までどおり真ん中で切り取る
    static func prepare(image img: CGImage, mode: PrintMode, correction: PrintCorrection, crop: CropRect? = nil) throws -> PreparedImage {
        let w = img.width
        let h = img.height
        let landscape = w >= h
        var cw: Int
        var ch: Int
        if landscape {
            // 横長 → 4:3(横:縦)に中央で切り取る
            if w * 3 >= h * 4 { ch = h; cw = h * 4 / 3 } else { cw = w; ch = w * 3 / 4 }
        } else {
            // 縦長 → 3:4 に中央で切り取る(縦長の扱いは、公式アプリでは未確認)
            if w * 4 >= h * 3 { ch = h; cw = h * 3 / 4 } else { cw = w; ch = w * 4 / 3 }
        }
        cw = max(cw, 1)
        ch = max(ch, 1)
        var x0 = (w - cw) / 2
        var y0 = (h - ch) / 2
        if let c = crop {
            let px = CropMath.pixelRect(c, width: w, height: h)
            x0 = Int(px.origin.x); y0 = Int(px.origin.y)
            cw = Int(px.width); ch = Int(px.height)
        }
        guard let cropped = img.cropping(to: CGRect(x: x0, y: y0, width: cw, height: ch)) else {
            throw PrintImageError.drawFailed
        }

        let W = mode.width
        let H = mode.height
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw PrintImageError.drawFailed
        }
        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        if landscape {
            // 右に90度回す: 元の左上 → 出力の右上、元の左下 → 出力の左上
            ctx.translateBy(x: 0, y: CGFloat(H))
            ctx.rotate(by: -CGFloat.pi / 2)
            ctx.scaleBy(x: CGFloat(H) / CGFloat(cw), y: CGFloat(W) / CGFloat(ch))
            ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: cw, height: ch))
        } else {
            ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: W, height: H))
        }
        // 色の補正(補正なしのときは何もしない)
        PrintColor.apply(correction.params, ctx: ctx)
        guard let out = ctx.makeImage() else { throw PrintImageError.drawFailed }

        // 上限に収まる、いちばん高い画質を探す(4:2:0 の標準 JPEG になるものだけ)。
        // 細かすぎて、最低の画質でも収まらないときは、少しずつぼかして、もう一度探す。
        var foundOpt: (Data, Double)?
        var smallest = Int.max
        var softNote = ""
        for scale in [1.0, 0.75, 0.55, 0.4] {
            let candidate: CGImage
            if scale == 1.0 {
                candidate = out
            } else if let soft = soften(out, scale: scale) {
                candidate = soft
            } else {
                continue
            }
            let r = fit(candidate, cap: mode.sizeCap)
            smallest = min(smallest, r.smallest)
            if let f = r.best {
                foundOpt = f
                if scale < 1.0 { softNote = "・細かすぎるので少しぼかしました" }
                break
            }
        }
        if foundOpt == nil && smallest == Int.max { throw PrintImageError.encodeFailed }
        guard let found = foundOpt else { throw PrintImageError.tooLarge(smallest) }
        let orient = landscape ? "横長の写真を右に90度回して" : "縦長の写真をそのまま"
        let colorNote = correction == .none || correction == .sheet ? "" : "・色の補正「\(correction.label)」"
        let note = "元 \(w)×\(h) → \(cw)×\(ch) に切り取り → \(orient) \(W)×\(H) / JPEG \(found.0.count) バイト(画質 \(String(format: "%.2f", found.1))\(softNote)\(colorNote))"
        return PreparedImage(jpeg: found.0, width: W, height: H, quality: found.1, note: note)
    }

    /// 上限(バイト)に収まる、いちばん高い画質を探す。収まるものがなければ best は nil
    static func fit(_ img: CGImage, cap: Int) -> (best: (Data, Double)?, smallest: Int) {
        var smallest = Int.max
        var q = 0.95
        var lastFail = 1.0
        var hit: (Data, Double)?
        while q >= 0.10 {
            if let d = encodeBaseline420(img, quality: q) {
                smallest = min(smallest, d.count)
                if d.count <= cap { hit = (d, q); break }
            }
            lastFail = q
            q -= 0.05
        }
        guard var found = hit else { return (nil, smallest) }
        // 見つかった画質と、その1段上の間を細かく調べる
        if found.1 < 0.95 {
            var qq = found.1 + 0.04
            while qq > found.1 && qq < lastFail + 0.001 {
                if let d = encodeBaseline420(img, quality: qq), d.count <= cap {
                    found = (d, qq)
                    break
                }
                qq -= 0.01
            }
        }
        return (found, smallest)
    }

    /// 画像を scale 倍に縮めてから元の大きさに戻す(細かい模様をぼかして、JPEG を小さくしやすくする)
    static func soften(_ img: CGImage, scale: Double) -> CGImage? {
        let w = img.width
        let h = img.height
        let sw = max(Int(Double(w) * scale), 8)
        let sh = max(Int(Double(h) * scale), 8)
        guard let c1 = CGContext(data: nil, width: sw, height: sh, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c1.interpolationQuality = .high
        c1.draw(img, in: CGRect(x: 0, y: 0, width: sw, height: sh))
        guard let small = c1.makeImage(),
              let c2 = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c2.interpolationQuality = .high
        c2.draw(small, in: CGRect(x: 0, y: 0, width: w, height: h))
        return c2.makeImage()
    }

    /// 標準(ベースライン)・4:2:0・余計な情報なし、の JPEG にする。条件に合わなければ nil
    static func encodeBaseline420(_ img: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, img, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        let stripped = stripMetadata([UInt8](data as Data))
        guard let info = parseJPEG(stripped), info.isBaseline, info.is420 else { return nil }
        return Data(stripped)
    }

    // MARK: JPEG の中身を調べる・余計な部分を外す

    static func parseJPEG(_ d: [UInt8]) -> JPEGInfo? {
        guard d.count > 4, d[0] == 0xFF, d[1] == 0xD8 else { return nil }
        var info = JPEGInfo()
        var i = 2
        while i + 3 < d.count {
            if d[i] != 0xFF { return nil }
            while i < d.count && d[i] == 0xFF { i += 1 }
            if i >= d.count { return nil }
            let m = d[i]
            i += 1
            info.markers.append(m)
            if m == 0xD9 { break }
            if m == 0x01 || (m >= 0xD0 && m <= 0xD8) { continue }
            guard i + 2 <= d.count else { return nil }
            let len = Int(d[i]) << 8 | Int(d[i + 1])
            guard len >= 2, i + len <= d.count else { return nil }
            let isSOF = (m >= 0xC0 && m <= 0xCF) && m != 0xC4 && m != 0xC8 && m != 0xCC
            if isSOF {
                info.isBaseline = (m == 0xC0)
                info.isProgressive = (m == 0xC2)
                if len >= 8 {
                    info.height = Int(d[i + 3]) << 8 | Int(d[i + 4])
                    info.width = Int(d[i + 5]) << 8 | Int(d[i + 6])
                    let n = Int(d[i + 7])
                    var k = i + 8
                    for _ in 0..<n {
                        guard k + 3 <= i + len else { break }
                        info.components.append((id: Int(d[k]), h: Int(d[k + 1] >> 4), v: Int(d[k + 1] & 15)))
                        k += 3
                    }
                }
            }
            if m == 0xDA { break }
            i += len
        }
        return info
    }

    /// 画像の復元に必要な部分(JFIF・量子化表・ハフマン表・SOF・DRI・SOS 以降)だけを残す。
    /// 色の情報(ICC)や撮影情報(EXIF)など、必要のない部分を外して小さくする。
    static func stripMetadata(_ d: [UInt8]) -> [UInt8] {
        guard d.count > 4, d[0] == 0xFF, d[1] == 0xD8 else { return d }
        var out: [UInt8] = [0xFF, 0xD8]
        var i = 2
        while i + 3 < d.count {
            guard d[i] == 0xFF else { return d }
            var j = i
            while j < d.count && d[j] == 0xFF { j += 1 }
            guard j < d.count else { return d }
            let m = d[j]
            if m == 0xDA {
                out.append(contentsOf: d[i...])   // SOS から最後までそのまま
                return out
            }
            if m == 0xD9 { out.append(contentsOf: [0xFF, 0xD9]); return out }
            if m == 0x01 || (m >= 0xD0 && m <= 0xD8) { i = j + 1; continue }
            guard j + 3 <= d.count else { return d }
            let len = Int(d[j + 1]) << 8 | Int(d[j + 2])
            guard len >= 2, j + 1 + len <= d.count else { return d }
            let keep = (m == 0xE0) || (m == 0xDB) || (m == 0xC4) || (m == 0xDD) || (m >= 0xC0 && m <= 0xCF)
            if keep {
                out.append(0xFF)
                out.append(m)
                out.append(contentsOf: d[(j + 1)..<(j + 1 + len)])
            }
            i = j + 1 + len
        }
        return out
    }

    // MARK: 内蔵のテスト画像

    /// 向き・色・細かさを見るための画像。横長(4:3, 1600×1200)と縦長(3:4, 1200×1600)がある。
    /// 上下左右の文字と、4隅の色つき四角(左上=赤・右上=緑・左下=青・右下=黄)が入っている。
    static func makeTestChart(portrait: Bool = false) -> Data {
        let W = portrait ? 1200 : 1600
        let H = portrait ? 1600 : 1200
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return Data() }
        func rgb(_ r: Int, _ g: Int, _ b: Int) -> CGColor {
            CGColor(red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
        }
        let fw = CGFloat(W)
        let fh = CGFloat(H)
        let cx = fw / 2
        // 配置(横長/縦長で変える所)
        let stripeX0: CGFloat = portrait ? 80 : 250
        let stripeStep: CGFloat = portrait ? 110 : 150
        let stripeGroupW: CGFloat = portrait ? 90 : 120
        let hStripeX: CGFloat = portrait ? 700 : 1050
        let yStripes: CGFloat = portrait ? 620 : 470
        let yBars: CGFloat = portrait ? 430 : 300
        let yGray: CGFloat = portrait ? 300 : 190
        let barsX: CGFloat = portrait ? 100 : 250
        let barW: CGFloat = portrait ? 125 : 137.5
        let grayX: CGFloat = portrait ? 105 : 250
        let grayW: CGFloat = portrait ? 90 : 100
        let titleY: CGFloat = portrait ? 1130 : 800
        let sideY: CGFloat = portrait ? 860 : 640

        // 背景(上が青空、下が砂色)
        let colors = [rgb(120, 180, 230), rgb(235, 220, 170)] as CFArray
        if let grad = CGGradient(colorsSpace: srgb, colors: colors, locations: [0, 1]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: fh), end: CGPoint(x: 0, y: 0), options: [])
        }
        // 枠
        ctx.setStrokeColor(rgb(0, 0, 0))
        ctx.setLineWidth(12)
        ctx.stroke(CGRect(x: 16, y: 16, width: fw - 32, height: fh - 32))

        // 4隅の色つき四角
        let corners: [(String, CGColor, CGPoint)] = [
            ("TL", rgb(230, 30, 30), CGPoint(x: 40, y: fh - 190)),
            ("TR", rgb(30, 180, 60), CGPoint(x: fw - 190, y: fh - 190)),
            ("BL", rgb(40, 70, 230), CGPoint(x: 40, y: 40)),
            ("BR", rgb(245, 215, 20), CGPoint(x: fw - 190, y: 40)),
        ]
        for (name, color, p) in corners {
            ctx.setFillColor(color)
            ctx.fill(CGRect(x: p.x, y: p.y, width: 150, height: 150))
            drawText(ctx, name, x: p.x + 75, y: p.y + 75, size: 60, color: name == "BR" ? rgb(0, 0, 0) : rgb(255, 255, 255))
        }

        // 上を示す三角と TOP
        ctx.setFillColor(rgb(0, 0, 0))
        ctx.move(to: CGPoint(x: cx, y: fh - 40))
        ctx.addLine(to: CGPoint(x: cx - 60, y: fh - 120))
        ctx.addLine(to: CGPoint(x: cx + 60, y: fh - 120))
        ctx.closePath()
        ctx.fillPath()
        drawText(ctx, "TOP", x: cx, y: fh - 190, size: 90, color: rgb(0, 0, 0))
        drawText(ctx, "BOTTOM", x: cx, y: 80, size: 70, color: rgb(0, 0, 0))
        drawText(ctx, "LEFT", x: 100, y: sideY, size: 60, color: rgb(0, 0, 0), center: false)
        drawText(ctx, "RIGHT", x: fw - 100, y: sideY, size: 60, color: rgb(0, 0, 0), center: false, rightAlign: true)

        // 中央の題
        drawText(ctx, "instax Link+", x: cx, y: titleY, size: 120, color: rgb(20, 20, 20))
        drawText(ctx, "PRINT TEST", x: cx, y: titleY - 110, size: 80, color: rgb(20, 20, 20))
        drawText(ctx, portrait ? "PORTRAIT" : "LANDSCAPE", x: cx, y: titleY - 200, size: 50, color: rgb(20, 20, 20))

        // 細かさを見る縞(縦縞と横縞。線の太さが 2,3,4,6,8 ピクセル)
        let pitches: [CGFloat] = [2, 3, 4, 6, 8]
        var gx: CGFloat = stripeX0
        for p in pitches {
            ctx.setFillColor(rgb(0, 0, 0))
            var x = gx
            while x < gx + stripeGroupW {
                ctx.fill(CGRect(x: x, y: yStripes, width: p, height: 110))
                x += p * 2
            }
            gx += stripeStep
        }
        var gy: CGFloat = yStripes
        for p in pitches {
            ctx.setFillColor(rgb(0, 0, 0))
            var y = gy
            while y < gy + 22 {
                ctx.fill(CGRect(x: hStripeX, y: y, width: 300, height: p))
                y += p * 2
            }
            gy += 22
        }

        // 色の帯(白・黄・水色・緑・赤紫・赤・青・黒)
        let bars = [rgb(255, 255, 255), rgb(255, 255, 0), rgb(0, 255, 255), rgb(0, 255, 0),
                    rgb(255, 0, 255), rgb(255, 0, 0), rgb(0, 0, 255), rgb(0, 0, 0)]
        for (i, c) in bars.enumerated() {
            ctx.setFillColor(c)
            ctx.fill(CGRect(x: barsX + CGFloat(i) * barW, y: yBars, width: barW, height: 130))
        }
        // 灰色の階段(11段)
        for i in 0..<11 {
            let v = Int(Double(i) * 25.5)
            ctx.setFillColor(rgb(v, v, v))
            ctx.fill(CGRect(x: grayX + CGFloat(i) * grayW, y: yGray, width: grayW, height: 90))
        }

        guard let img = ctx.makeImage() else { return Data() }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return Data() }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        CGImageDestinationFinalize(dest)
        return data as Data
    }

    static func drawText(_ ctx: CGContext, _ text: String, x: CGFloat, y: CGFloat, size: CGFloat, color: CGColor,
                         center: Bool = true, rightAlign: Bool = false) {
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        let attrs: [CFString: Any] = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color]
        guard let astr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary) else { return }
        let line = CTLineCreateWithAttributedString(astr)
        let b = CTLineGetBoundsWithOptions(line, [])
        var px = x
        if center { px = x - b.width / 2 } else if rightAlign { px = x - b.width }
        ctx.textPosition = CGPoint(x: px - b.origin.x, y: y - b.height / 2 - b.origin.y)
        CTLineDraw(line, ctx)
    }
}
