import Foundation
import CoreGraphics
import ImageIO

// 本番アプリの、画面以外の部分の自動テスト(クラウドの Mac で動かす。カメラ・プリンター・フィルムは使わない)
//  1. 切り抜きの計算(形・はみ出し・大きさの範囲)
//  2. 切り抜きが、印刷用の画像に正しく反映されるか(4色に塗り分けた写真で確かめる)
//  3. 写真の保存係(保存・読み直し・切り抜きを覚える・全部消す)

var failures = 0
var passes = 0
func check(_ ok: Bool, _ what: String) {
    if ok { passes += 1; print("OK  " + what) } else { failures += 1; print("NG  " + what) }
}
func near(_ a: Double, _ b: Double, _ tol: Double = 1e-6) -> Bool { abs(a - b) <= tol }

// MARK: 1. 切り抜きの計算

print("== 切り抜きの計算")
do {
    // 横長 6000×4000(3:2)→ 枠は 4:3、高さいっぱい
    let W = 6000, H = 4000
    let d = CropMath.defaultCrop(width: W, height: H)
    check(near(d.h, 1.0), "横長の最初の枠は高さいっぱい")
    check(near(d.w * Double(W) / (d.h * Double(H)), 4.0 / 3.0), "横長の枠の形は 横4:縦3")
    check(near(d.x, (1 - d.w) / 2) && near(d.y, 0), "最初の枠は真ん中")

    // 縦長 4000×6000 → 枠は 3:4、高さいっぱい(幅 4000 に対して 3:4 の高さは 5333)
    let pd = CropMath.defaultCrop(width: 4000, height: 6000)
    check(near(pd.w * 4000 / (pd.h * 6000), 3.0 / 4.0), "縦長の枠の形は 横3:縦4")
    check(near(pd.w, 1.0), "縦長(2:3)の最初の枠は幅いっぱい")

    // 動かしても、はみ出さない
    let m = CropMath.moved(d, dx: 5, dy: 5, width: W, height: H)
    check(near(m.x + m.w, 1.0) && near(m.y + m.h, 1.0), "右下へ大きく動かしても、写真の中に収まる")
    let m2 = CropMath.moved(d, dx: -5, dy: -5, width: W, height: H)
    check(near(m2.x, 0) && near(m2.y, 0), "左上へ大きく動かしても、写真の中に収まる")

    // 広げすぎ・せばめすぎ
    let big = CropMath.scaled(d, by: 3, width: W, height: H)
    check(near(big.w, d.w) && near(big.h, d.h), "いちばん大きい枠より大きくはならない")
    let small = CropMath.scaled(d, by: 0.01, width: W, height: H)
    check(near(small.w, d.w * CropMath.minScale), "小さくしすぎない(いちばん大きい枠の 30% まで)")
    check(near(small.w * Double(W) / (small.h * Double(H)), 4.0 / 3.0), "小さくしても形は 4:3 のまま")

    // せばめてから右へ動かし、元に戻す
    let half = CropMath.scaled(d, by: 0.5, width: W, height: H)
    let right = CropMath.moved(half, dx: 1, dy: 0, width: W, height: H)
    check(near(right.x + right.w, 1.0), "せばめた枠を右端まで動かせる")
    check(CropMath.defaultCrop(width: W, height: H) == d, "元に戻すと真ん中の枠になる")

    // ピクセルの範囲: 形が 4:3 にそろい、写真の中に入る
    let px = CropMath.pixelRect(right, width: W, height: H)
    check(abs(px.width / px.height - 4.0 / 3.0) < 0.002, "ピクセルの範囲も 4:3(\(Int(px.width))×\(Int(px.height)))")
    check(px.maxX <= CGFloat(W) && px.maxY <= CGFloat(H) && px.minX >= 0 && px.minY >= 0, "ピクセルの範囲が写真の中に入る")

    // 正方形の写真は横長扱い(4:3)
    let sq = CropMath.defaultCrop(width: 1000, height: 1000)
    check(near(sq.w, 1.0) && near(sq.h, 0.75), "正方形の写真は 横4:縦3 の枠")
}

// MARK: 2. 切り抜きが印刷用の画像に反映されるか

print("== 切り抜きと印刷用の画像")

/// 左上 赤・右上 緑・左下 青・右下 黄 に塗り分けた JPEG
func quadrantJPEG(w: Int, h: Int) -> Data {
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: PrintImage.srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    func fill(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ x: Int, _ y: Int) {
        ctx.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
        ctx.fill(CGRect(x: x, y: y, width: w / 2, height: h / 2))
    }
    fill(1, 0, 0, 0, h / 2)        // 左上 赤(CGContext は下から数える)
    fill(0, 0.8, 0, w / 2, h / 2)  // 右上 緑
    fill(0, 0, 1, 0, 0)            // 左下 青
    fill(1, 1, 0, w / 2, 0)        // 右下 黄
    let img = ctx.makeImage()!
    let d = NSMutableData()
    let dest = CGImageDestinationCreateWithData(d, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
    CGImageDestinationFinalize(dest)
    return d as Data
}

/// 画像全体の平均の色
func meanColor(_ jpeg: Data) -> (Double, Double, Double)? {
    guard let src = CGImageSourceCreateWithData(jpeg as CFData, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
    let w = 60, h = 80
    var buf = [UInt8](repeating: 0, count: w * h * 4)
    guard let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                              space: PrintImage.srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    var r = 0.0, g = 0.0, b = 0.0
    for i in 0..<(w * h) { r += Double(buf[i * 4]); g += Double(buf[i * 4 + 1]); b += Double(buf[i * 4 + 2]) }
    let n = Double(w * h)
    return (r / n, g / n, b / n)
}

do {
    let W = 1600, H = 1200
    let photo = quadrantJPEG(w: W, h: H)
    // 左上の4分の1の、さらに内側(赤だけ)を切り抜く: 横4:縦3、いちばん大きい枠の 30%
    let def = CropMath.defaultCrop(width: W, height: H)
    var c = CropMath.scaled(def, by: 0.3, width: W, height: H)
    c = CropMath.moved(c, dx: -1, dy: -1, width: W, height: H)
    c = CropMath.moved(c, dx: 0.05, dy: 0.05, width: W, height: H)
    for mode in [PrintMode.design, PrintMode.simple] {
        do {
            let p = try PrintImage.prepare(source: photo, mode: mode, correction: .none, crop: c)
            check(p.width == mode.width && p.height == mode.height, "\(mode.label): 印刷用の大きさ \(p.width)×\(p.height)")
            if let (r, g, b) = meanColor(p.jpeg) {
                check(r > 200 && g < 60 && b < 60, "\(mode.label): 左上を切り抜くと、赤だけになる(平均 R\(Int(r)) G\(Int(g)) B\(Int(b)))")
            } else {
                check(false, "\(mode.label): 印刷用の画像を読めない")
            }
        } catch {
            check(false, "\(mode.label): 画像づくりに失敗 \(error)")
        }
    }
    // 右下(黄)
    let br = CropMath.moved(CropMath.scaled(def, by: 0.3, width: W, height: H), dx: 1, dy: 1, width: W, height: H)
    let pb = try PrintImage.prepare(source: photo, mode: .design, correction: .none, crop: br)
    if let (r, g, b) = meanColor(pb.jpeg) {
        check(r > 200 && g > 200 && b < 80, "右下を切り抜くと、黄だけになる(平均 R\(Int(r)) G\(Int(g)) B\(Int(b)))")
    }
    // 切り抜きなしは、今までどおり(4色すべてが入る)
    let pn = try PrintImage.prepare(source: photo, mode: .design, correction: .none, crop: nil)
    let pd = try PrintImage.prepare(source: photo, mode: .design, correction: .none)
    check(pn.jpeg == pd.jpeg, "切り抜きを渡さないときは、今までと同じ画像")
    // 縦長の写真でも切り抜きが効く
    let tall = quadrantJPEG(w: 1200, h: 1600)
    let tdef = CropMath.defaultCrop(width: 1200, height: 1600)
    let tc = CropMath.moved(CropMath.scaled(tdef, by: 0.3, width: 1200, height: 1600), dx: 1, dy: -1, width: 1200, height: 1600)
    let pt = try PrintImage.prepare(source: tall, mode: .design, correction: .none, crop: tc)
    if let (r, g, b) = meanColor(pt.jpeg) {
        check(g > 150 && r < 60 && b < 60, "縦長の写真で右上を切り抜くと、緑だけになる(平均 R\(Int(r)) G\(Int(g)) B\(Int(b)))")
    }
} catch {
    check(false, "画像づくりに失敗 \(error)")
}

// MARK: 2b. 明るさ・コントラスト・彩度の手直し

print("== 明るさ・コントラスト・彩度")
do {
    func px(_ r: UInt8, _ g: UInt8, _ b: UInt8, _ t: PrintTone) -> (Int, Int, Int) {
        var a: [UInt8] = [r, g, b, 0]
        a.withUnsafeMutableBufferPointer { PrintColor.apply(tone: t, rgbx: $0.baseAddress!, width: 1, height: 1, bytesPerRow: 4) }
        return (Int(a[0]), Int(a[1]), Int(a[2]))
    }
    check(px(120, 80, 40, PrintTone()) == (120, 80, 40), "手直しなしは、色を変えない")
    let up = px(128, 128, 128, PrintTone(brightness: 1)), dn = px(128, 128, 128, PrintTone(brightness: -1))
    check(up.0 > 128 && dn.0 < 128, "明るさ+1で明るく、-1で暗くなる(\(dn.0) / \(up.0))")
    check(px(255, 255, 255, PrintTone(brightness: 2)) == (255, 255, 255) && px(0, 0, 0, PrintTone(brightness: -2)) == (0, 0, 0), "白と黒の端は動かない")
    let s0 = px(180, 120, 90, PrintTone()), s1 = px(180, 120, 90, PrintTone(saturation: 2))
    check((s1.0 - s1.2) > (s0.0 - s0.2), "彩度+2で、色の差が広がる(\(s0) → \(s1))")
    check(px(128, 128, 128, PrintTone(saturation: 2)) == (128, 128, 128), "灰色は、彩度を上げても灰色のまま")
    let c1 = px(200, 200, 200, PrintTone(contrast: 2)), c2 = px(60, 60, 60, PrintTone(contrast: 2))
    check(c1.0 > 200 && c2.0 < 60, "コントラスト+2で、明るい所はより明るく、暗い所はより暗く")
    let c3 = px(200, 200, 200, PrintTone(contrast: -2))
    check(c3.0 < 200, "コントラスト-2で、明るい所が中間に寄る")
}

// MARK: 3. 写真の保存係

print("== 写真の保存係")
do {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("photostore-test-\(UUID().uuidString)")
    let store = PhotoStore(directory: dir)
    check(store.photos.isEmpty, "最初は空")
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    let a = store.add(jpeg: quadrantJPEG(w: 600, h: 400), date: t)
    let b = store.add(jpeg: quadrantJPEG(w: 400, h: 600), date: t)   // 同じ時刻
    let bad = store.add(jpeg: Data([1, 2, 3]), date: t)
    check(a != nil && b != nil, "写真を2枚保存できる")
    check(bad == nil, "写真でないデータは保存しない")
    check(a?.id != b?.id, "同じ時刻でも名前が重ならない(\(a?.id ?? "") / \(b?.id ?? ""))")
    check(a?.width == 600 && a?.height == 400 && b?.isPortrait == true, "幅・高さ・縦長かどうかを覚える")
    if let b = b {
        let c = CropMath.moved(CropMath.scaled(b.effectiveCrop, by: 0.5, width: b.width, height: b.height), dx: 1, dy: 1, width: b.width, height: b.height)
        store.setCrop(c, for: b.id)
    }
    // 読み直す(アプリを開き直したのと同じ)
    let again = PhotoStore(directory: dir)
    check(again.photos.count == 2, "開き直しても2枚ある")
    check(again.photos.last?.crop != nil, "開き直しても切り抜きを覚えている")
    check(again.photos.first?.crop == nil, "切り抜きを決めていない写真は真ん中のまま")
    if let p = again.photos.first {
        check(again.data(for: p)?.isEmpty == false, "保存した写真を読み出せる")
        check(PhotoStore.thumbnail(of: again.url(for: p), maxPixel: 200) != nil, "小さな絵を作れる")
    }
    again.setCrop(nil, for: again.photos.last!.id)
    check(again.photos.last?.crop == nil, "切り抜きを真ん中に戻せる")
    again.deleteAll()
    check(again.photos.isEmpty && PhotoStore(directory: dir).photos.isEmpty, "全部消せる(開き直しても空)")
    try? FileManager.default.removeItem(at: dir)
}

print("== フィルム残りと電池の色の段階・赤い警告")
do {
    let f: [(Int?, LevelStage)] = [(nil, .unknown), (10, .normal), (4, .normal), (3, .low), (2, .veryLow), (1, .critical), (0, .critical)]
    for (n, want) in f { check(PrinterLevels.film(n) == want, "フィルム \(n.map(String.init) ?? "不明") 枚 → 段階 \(want)") }
    let b: [(Int?, LevelStage)] = [(nil, .unknown), (100, .normal), (50, .normal), (49, .low), (30, .low), (29, .veryLow), (16, .veryLow), (15, .critical), (0, .critical)]
    for (p, want) in b { check(PrinterLevels.battery(p, charging: false) == want, "電池 \(p.map(String.init) ?? "不明")% → 段階 \(want)") }
    check(PrinterLevels.battery(10, charging: true) == .normal, "充電中は電池 10% でも赤にしない")
    check(PrinterLevels.warning(film: 5, battery: 80, charging: false) == nil, "十分あるときは警告を出さない")
    check(PrinterLevels.warning(film: 2, battery: 20, charging: false) == nil, "オレンジの段階では赤い警告を出さない")
    let w1 = PrinterLevels.warning(film: 1, battery: 80, charging: false)
    check(w1?.title == "フィルムがあと 1 枚です。", "フィルム1枚で警告: \(w1?.title ?? "なし")")
    let w0 = PrinterLevels.warning(film: 0, battery: 12, charging: false)
    check(w0?.title == "フィルムがありません。電池が 12% です。", "0枚と電池12%で警告: \(w0?.title ?? "なし")")
    check(w0?.detail.contains("充電") == true, "電池の警告には充電の案内がある")
    let k1 = PrinterLevels.warningKey(film: 1, battery: 80, charging: false)
    let k0 = PrinterLevels.warningKey(film: 0, battery: 80, charging: false)
    check(k1 != k0, "「あとで」のあと、フィルムが減ったら警告がまた出る")
    check(PrinterLevels.warningKey(film: 1, battery: 14, charging: false) == PrinterLevels.warningKey(film: 1, battery: 13, charging: false), "電池が1%減っただけでは、また出さない(5%ごと)")
}

print("\n合格 \(passes) 件、不合格 \(failures) 件")
if failures > 0 {
    print("APPLOGIC: FAILED")
    exit(1)
}
print("APPLOGIC: ALL PASSED")
