import SwiftUI
import UIKit

/// 画面の写し(開発用)。クラウドの iPad mini(シミュレーター)で、各画面を縦・横で写して、
/// ボタンや文字が切れていないかを確かめるためのもの。iPad に入れる版(Release)では、いつも「使わない」。
/// 起動のときに「-uiShot 画面の名前」を渡したときだけ動く。カメラ・Link+ にはつながない。
@MainActor
enum UIShotFlag {
    static var preselect: [String] = []

    static var scene: String? {
        #if DEBUG
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-uiShot"), i + 1 < a.count { return a[i + 1] }
        #endif
        return nil
    }
    static var on: Bool { scene != nil }

    static func setUp(_ model: AppModel) {
        #if DEBUG
        guard let s = scene else { return }
        if model.store.photos.count < 3 {
            let sizes = [CGSize(width: 1600, height: 1200), CGSize(width: 1200, height: 1600), CGSize(width: 1600, height: 1067)]
            let colors: [UIColor] = [.systemTeal, .systemOrange, .systemPurple]
            let fmt = UIGraphicsImageRendererFormat()
            fmt.scale = 1
            for (i, size) in sizes.enumerated() {
                let img = UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
                    colors[i].setFill(); ctx.fill(CGRect(origin: .zero, size: size))
                    // 写真の上がどちらか分かるように、上の端に空色の帯を描く(向きの確認用)
                    UIColor(red: 0.5, green: 0.7, blue: 0.9, alpha: 1).setFill()
                    ctx.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height * 0.15))
                    UIColor.white.setFill()
                    ctx.fill(CGRect(x: size.width * 0.35, y: size.height * 0.35, width: size.width * 0.3, height: size.height * 0.3))
                }
                if let d = img.jpegData(compressionQuality: 0.8) { _ = model.store.add(jpeg: d) }
            }
        }
        let ids = model.store.photos.map(\.id)
        let empty = s.hasSuffix("-empty")
        let low = s.hasSuffix("-low")
        model.camera.debugSet(state: s.hasPrefix("off") ? .off : .connected, on: !s.hasPrefix("off"))
        model.printer.debugSet(film: empty ? 0 : (low ? 1 : 8), battery: low ? 12 : 80, charging: false)
        // 写真アプリへの保存の知らせ(残り少ない場面では、保存できない場合の出方を見る)
        model.libraryNote = low ? "写真アプリへの保存が許可されていません(iPad の「設定」→「プライバシーとセキュリティ」→「写真」で許可できます)" : "写真アプリにも保存しました"
        let base = low ? String(s.dropLast(4)) : (empty ? String(s.dropLast(6)) : s)
        switch base {
        case "last":
            if let id = ids.last { model.show(id) }
        case "arrival":
            // 写真の画面を見ている間に、新しい写真が届いたときの知らせの帯
            if ids.count >= 2 { model.show(ids[ids.count - 2]); model.newArrivals = [ids.last!] }
        case "incoming":
            // 写真が届く前の、小さな見本の絵(160×120 ほどに縮めて、粗さも見えるようにする)
            if let last = model.store.photos.last, let big = UIImage(contentsOfFile: model.store.url(for: last).path) {
                let small = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 120)).image { _ in
                    big.draw(in: CGRect(x: 0, y: 0, width: 160, height: 120))
                }
                if let ids2 = ids.dropLast().last { model.show(ids2) }
                model.incomingPreview = small
            }
        case "incoming-portrait":
            // 縦で撮った写真の見本の絵(120×160)。向きの確認用
            if ids.count >= 2, let p = model.store.photos.first(where: { $0.id == ids[ids.count - 2] }), let big = UIImage(contentsOfFile: model.store.url(for: p).path) {
                let small = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 160)).image { _ in
                    big.draw(in: CGRect(x: 0, y: 0, width: 120, height: 160))
                }
                model.incomingPreview = small
            }
        case "live":
            // ライブビューの見え方(空・地面・人の形を描いた 1024×768 の仮の絵)
            let r = UIGraphicsImageRenderer(size: CGSize(width: 1024, height: 768), format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }())
            let im = r.image { ctx in
                UIColor(red: 0.5, green: 0.7, blue: 0.9, alpha: 1).setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 1024, height: 420))
                UIColor(red: 0.3, green: 0.45, blue: 0.25, alpha: 1).setFill(); ctx.fill(CGRect(x: 0, y: 420, width: 1024, height: 348))
                UIColor(red: 0.8, green: 0.25, blue: 0.28, alpha: 1).setFill(); ctx.fill(CGRect(x: 450, y: 300, width: 130, height: 330))
                UIColor(red: 0.9, green: 0.75, blue: 0.62, alpha: 1).setFill(); ctx.cgContext.fillEllipse(in: CGRect(x: 470, y: 200, width: 90, height: 100))
            }
            if let cg = im.cgImage { model.camera.debugSetLive(cg.cropping(to: CGRect(x: 0, y: 43, width: 1024, height: 682)) ?? cg) }
        case "live-vertical":
            // カメラを縦(シャッターが上)に構えたときの映像の仮の絵: 映像の中では空が右、人は横に寝ている(1024×682)
            let r = UIGraphicsImageRenderer(size: CGSize(width: 1024, height: 682), format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }())
            let im = r.image { ctx in
                UIColor(red: 0.3, green: 0.45, blue: 0.25, alpha: 1).setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 1024, height: 682))
                UIColor(red: 0.5, green: 0.7, blue: 0.9, alpha: 1).setFill(); ctx.fill(CGRect(x: 600, y: 0, width: 424, height: 682))
                UIColor(red: 0.8, green: 0.25, blue: 0.28, alpha: 1).setFill(); ctx.fill(CGRect(x: 300, y: 276, width: 330, height: 130))
                UIColor(red: 0.9, green: 0.75, blue: 0.62, alpha: 1).setFill(); ctx.cgContext.fillEllipse(in: CGRect(x: 630, y: 296, width: 100, height: 90))
            }
            if let cg = im.cgImage { model.camera.debugSetLive(cg, turn: CameraService.turnAngle(for: 2)) }
        case "last-portrait-photo":
            if ids.count >= 2 { model.show(ids[ids.count - 2]) }
        case "browser":
            preselect = Array(ids.suffix(2))
            model.showBrowser = true
        case "crop":
            model.cropTarget = model.store.photos.last
        case "crop-portrait":
            // 縦で撮った写真の切り抜き(向きの確認用)
            if ids.count >= 2 { model.cropTarget = model.store.photos.first(where: { $0.id == ids[ids.count - 2] }) }
        case "confirm-portrait":
            // 縦で撮った写真の印刷の確認(向きの確認用)
            if ids.count >= 2 { model.pendingPrint = [ids[ids.count - 2]]; model.showConfirm = true }
        case "confirm1":
            model.pendingPrint = Array(ids.suffix(1)); model.showConfirm = true
        case "confirm-tone":
            model.toneBrightness = 3; model.toneSaturation = 10; model.toneContrast = -10
            model.pendingPrint = Array(ids.suffix(1)); model.showConfirm = true
        case "confirm3":
            model.pendingPrint = Array(ids.suffix(3)); model.showConfirm = true
        case "settings", "settings-camera":
            model.showSettings = true
        case "printing":
            if let id = ids.last { model.show(id) }
            model.printer.debugPhase(.sending(0.4), running: true, current: 2, total: 3, message: "写真を Link+ に送っています")
        case "printunknown":
            if let id = ids.last { model.show(id) }
            model.printer.debugPhase(.failed("印刷されたか分かりません"), running: false, current: 1, total: 1, message: "1 枚目は、印刷されたか確かめられませんでした",
                                     hint: "プリンターから写真が出てきたかを確かめてください。出ていなければ、写真を選び直して印刷してください。", unknown: true)
        case "storagefull":
            if let id = ids.last { model.show(id) }
            model.errorNote = "届いた写真を、アプリの中に保存できませんでした。iPad の空きが足りないかもしれません。写真は写真アプリに保存しました。\n\niPad の「設定」→「一般」→「iPad ストレージ」で空きを確かめてください。"
        case "printfail":
            if let id = ids.last { model.show(id) }
            model.printer.debugPhase(.failed("Link+ が見つかりません"), running: false, current: 1, total: 1,
                                     message: "Link+ が見つかりませんでした(40秒さがしました)")
        default:
            break   // waiting / off
        }
        #endif
    }
}
