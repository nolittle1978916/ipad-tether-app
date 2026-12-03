import SwiftUI
import UIKit

/// 読み込んだ写真の絵を覚えておく(何度も読み直さないため)
enum ImageCache {
    static let shared: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 60
        return c
    }()
}

/// 箱の中に、形を保ってぴったり入る位置と大きさ
func fitRect(_ size: CGSize, in box: CGSize) -> CGRect {
    guard size.width > 0, size.height > 0, box.width > 0, box.height > 0 else { return .zero }
    let s = min(box.width / size.width, box.height / size.height)
    let w = size.width * s, h = size.height * s
    return CGRect(x: (box.width - w) / 2, y: (box.height - h) / 2, width: w, height: h)
}

/// 印刷される所(crop)が箱いっぱいになるように、写真全体を置く四角(箱からはみ出してよい)
func focusRect(_ size: CGSize, crop: CropRect, in box: CGSize) -> CGRect {
    let cw = size.width * crop.w, ch = size.height * crop.h
    guard cw > 0, ch > 0 else { return fitRect(size, in: box) }
    let c = fitRect(CGSize(width: cw, height: ch), in: box)
    let s = c.width / cw
    return CGRect(x: c.minX - size.width * crop.x * s, y: c.minY - size.height * crop.y * s,
                  width: size.width * s, height: size.height * s)
}

/// 切り抜きの範囲を、画面の上の四角に直す
func frameRect(_ crop: CropRect, in fit: CGRect) -> CGRect {
    CGRect(x: fit.minX + crop.x * fit.width, y: fit.minY + crop.y * fit.height,
           width: crop.w * fit.width, height: crop.h * fit.height)
}

/// 写真1枚を、箱にぴったり入れて出す。印刷される範囲(黄色の点線)も重ねられる
struct PhotoImage: View {
    let photo: StoredPhoto
    let url: URL
    var maxPixel = 1600
    var showFrame = true
    /// 切り抜きの画面などで、覚えている範囲の代わりに出す範囲
    var cropOverride: CropRect?
    /// 案A(NOLI さん、2026-12-03): 写真全体ではなく、印刷される所(点線の中)を箱いっぱいに出す。はみ出た所は切る
    var focusCrop = false

    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geo in
            let fit = focusCrop
                ? focusRect(CGSize(width: photo.width, height: photo.height), crop: cropOverride ?? photo.effectiveCrop, in: geo.size)
                : fitRect(CGSize(width: photo.width, height: photo.height), in: geo.size)
            ZStack(alignment: .topLeading) {
                if let img = image {
                    Image(uiImage: img)
                        .resizable()
                        .frame(width: fit.width, height: fit.height)
                        .position(x: fit.midX, y: fit.midY)
                } else {
                    Rectangle()
                        .fill(Color.gray.opacity(0.25))
                        .frame(width: fit.width, height: fit.height)
                        .position(x: fit.midX, y: fit.midY)
                    ProgressView()
                        .position(x: fit.midX, y: fit.midY)
                }
                if showFrame {
                    let r = frameRect(cropOverride ?? photo.effectiveCrop, in: fit)
                    CropOutline(rect: r, fit: fit)
                }
            }
        }
        .clipped()
        .task(id: "\(photo.id)-\(maxPixel)") { await load() }
    }

    private func load() async {
        let key = "\(photo.id)-\(maxPixel)" as NSString
        if let c = ImageCache.shared.object(forKey: key) { image = c; return }
        let u = url, m = maxPixel
        let cg = await Task.detached(priority: .userInitiated) { PhotoStore.thumbnail(of: u, maxPixel: m) }.value
        if let cg = cg {
            let ui = UIImage(cgImage: cg)
            ImageCache.shared.setObject(ui, forKey: key)
            image = ui
        }
    }
}

/// 印刷される範囲: 外側を少し暗くして、黄色の点線で囲む
struct CropOutline: View {
    let rect: CGRect
    let fit: CGRect

    var body: some View {
        ZStack(alignment: .topLeading) {
            Path { p in
                p.addRect(fit)
                p.addRect(rect)
            }
            .fill(Color.black.opacity(0.45), style: FillStyle(eoFill: true))
            Rectangle()
                .stroke(Kizai.amber, style: StrokeStyle(lineWidth: 2.5, dash: [10, 6]))
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
        }
        .allowsHitTesting(false)
    }
}

/// カメラとの接続の状態(色つきの丸と文字)
struct CameraStatusPill: View {
    @ObservedObject var camera: CameraService
    /// 右の細い列に入れるとき(案A)
    var compact = false

    var body: some View {
        Group {
            if compact {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Circle().fill(camera.state.color).frame(width: 9, height: 9)
                            .shadow(color: camera.state.color.opacity(0.9), radius: 5)
                        TText("カメラ").font(.subheadline.weight(.bold))
                    }
                    TText(camera.state.shortText).font(.subheadline.weight(.semibold))
                }
            } else {
                HStack(spacing: 8) {
                    Circle().fill(camera.state.color).frame(width: 10, height: 10)
                        .shadow(color: camera.state.color.opacity(0.9), radius: 5)
                    TText(camera.state.text).font(.headline)
                }
            }
        }
        .padding(.horizontal, compact ? 10 : 14)
        .padding(.vertical, 8)
        .frame(maxWidth: compact ? .infinity : nil, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Kizai.line, lineWidth: 1))
    }
}

/// 大きめのボタン
struct BigButtonStyle: ButtonStyle {
    var prominent = false
    var tint: Color = Kizai.amberText

    func makeBody(configuration: Configuration) -> some View {
        BigButtonBody(configuration: configuration, prominent: prominent, tint: tint)
    }
}

/// 押せないときは、灰色にして押せないことが見て分かるようにする
private struct BigButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let prominent: Bool
    let tint: Color
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let t = isEnabled ? tint : Color.gray
        return configuration.label
            .font(.title3.bold())
            .frame(maxWidth: .infinity, minHeight: 64)
            .padding(.horizontal, 12)
            .foregroundStyle(prominent ? Color.black.opacity(isEnabled ? 1 : 0.6) : t)
            // 案1 機材ふう: 塗りつぶしは強い色のボタンだけ。ほかは細い線の枠
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    // 塗りつぶしは明るい琥珀色(黒い文字が読める)。枠だけのときは、文字の色(明るい表示では濃い色)
                    .fill(prominent ? (isEnabled ? Kizai.amber : Color.secondary.opacity(0.3)) : t.opacity(configuration.isPressed ? 0.18 : 0))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(prominent ? Color.clear : t.opacity(0.55), lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// 新しい写真が届いた知らせ(仕様書 v2.1 画面4: 画面は切りかえず、トーストを4秒だけ出す。押すとその写真へ)
struct NewPhotoBanner: View {
    @EnvironmentObject var model: AppModel
    @State private var visible = false

    var body: some View {
        Group {
            if visible, !model.newArrivals.isEmpty {
                Button {
                    model.goToNewest()
                } label: {
                    HStack(spacing: 10) {
                        TIcon("photo.badge.plus")
                        TText(text).font(.headline)
                    }
                    .foregroundStyle(Kizai.accentInk)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(Capsule().fill(Kizai.amber))
                    .shadow(radius: 6)
                }
                .buttonStyle(.plain)
                .disabled(model.printer.isRunning)
                .padding(.top, 16)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.24), value: visible)
        .task(id: model.newArrivals.count) {
            guard !model.newArrivals.isEmpty else { visible = false; return }
            visible = true
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled { visible = false }
        }
    }

    private var text: String {
        let t = model.newArrivals.last.flatMap { model.store.photo(id: $0) }?.receivedAt.jaTime ?? ""
        let n = model.newArrivals.count
        return (n > 1 ? "新しい写真が \(n) 枚届きました" : "新しい写真が届きました") + (t.isEmpty ? "" : " — \(t)")
    }
}

struct CopyButton: View {
    let title: String
    let action: () -> Void
    @State private var copied = false

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button {
            action()
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { copied = false }
        } label: {
            Text(copied ? "コピーしました ✓ ここに貼れます" : title)
        }
    }
}
