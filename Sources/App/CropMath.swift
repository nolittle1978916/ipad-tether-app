import Foundation
import CoreGraphics

/// 切り抜きの範囲。元の写真の幅・高さを 1 としたときの割合で持つ(左上が 0,0)。
/// 形はいつもチェキの形(横長の写真なら 横4:縦3、縦長の写真なら 横3:縦4)。
/// UIKit を使わない(クラウドの Mac の自動テストでも動かすため)。
struct CropRect: Codable, Equatable {
    var x: Double
    var y: Double
    var w: Double
    var h: Double
}

enum CropMath {
    /// いちばん小さくできる大きさ(いちばん大きい枠に対する割合)。小さすぎると印刷が粗くなるため
    static let minScale = 0.3

    /// 切り抜きの形(ピクセルで 横÷縦)。横長(正方形を含む)は 4/3、縦長は 3/4
    static func aspect(width: Int, height: Int) -> Double {
        width >= height ? 4.0 / 3.0 : 3.0 / 4.0
    }

    /// その形で写真に入る、いちばん大きい枠の大きさ(割合)
    static func maxSize(width: Int, height: Int) -> (w: Double, h: Double) {
        let W = Double(max(width, 1)), H = Double(max(height, 1))
        let a = aspect(width: width, height: height)
        // ピクセルでの幅 = a × ピクセルでの高さ
        if W / H >= a {
            // 写真のほうが横に長い → 高さいっぱい
            let wpx = H * a
            return (wpx / W, 1.0)
        } else {
            let hpx = W / a
            return (1.0, hpx / H)
        }
    }

    /// 最初の枠: 真ん中で、いちばん大きい(公式アプリと同じ切り取り)
    static func defaultCrop(width: Int, height: Int) -> CropRect {
        let m = maxSize(width: width, height: height)
        return CropRect(x: (1 - m.w) / 2, y: (1 - m.h) / 2, w: m.w, h: m.h)
    }

    /// 形を保ったまま、大きさを決まりの範囲に入れ、写真の外にはみ出さないように直す
    static func clamp(_ r: CropRect, width: Int, height: Int) -> CropRect {
        let m = maxSize(width: width, height: height)
        var s = r.w / m.w
        if !s.isFinite { s = 1 }
        s = min(max(s, minScale), 1.0)
        let w = m.w * s, h = m.h * s
        // 真ん中を保って大きさを変え、そのあと内側に押し込む
        let cx = r.x + r.w / 2, cy = r.y + r.h / 2
        var x = cx - w / 2, y = cy - h / 2
        x = min(max(x, 0), 1 - w)
        y = min(max(y, 0), 1 - h)
        return CropRect(x: x, y: y, w: w, h: h)
    }

    /// 枠を動かす(dx, dy は写真の幅・高さに対する割合)
    static func moved(_ r: CropRect, dx: Double, dy: Double, width: Int, height: Int) -> CropRect {
        clamp(CropRect(x: r.x + dx, y: r.y + dy, w: r.w, h: r.h), width: width, height: height)
    }

    /// 枠を広げる・狭める(factor > 1 で広がる)。真ん中を保つ
    static func scaled(_ r: CropRect, by factor: Double, width: Int, height: Int) -> CropRect {
        let f = factor.isFinite && factor > 0 ? factor : 1
        let w = r.w * f, h = r.h * f
        let cx = r.x + r.w / 2, cy = r.y + r.h / 2
        return clamp(CropRect(x: cx - w / 2, y: cy - h / 2, w: w, h: h), width: width, height: height)
    }

    /// 元の写真の上での、切り取るピクセルの範囲(左上が原点)。形が崩れないように丸める
    static func pixelRect(_ r: CropRect, width: Int, height: Int) -> CGRect {
        let c = clamp(r, width: width, height: height)
        let a = aspect(width: width, height: height)
        let W = Double(width), H = Double(height)
        var hpx = (c.h * H).rounded()
        var wpx = (hpx * a).rounded()
        if wpx > W { wpx = W; hpx = (wpx / a).rounded() }
        wpx = max(wpx, 1); hpx = max(hpx, 1)
        var x = (c.x * W).rounded(), y = (c.y * H).rounded()
        x = min(max(x, 0), W - wpx)
        y = min(max(y, 0), H - hpx)
        return CGRect(x: x, y: y, width: wpx, height: hpx)
    }
}
