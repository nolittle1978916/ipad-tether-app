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
        let landscape = ProcessInfo.processInfo.arguments.contains("-landscape")
        if let ws = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            ws.requestGeometryUpdate(.iOS(interfaceOrientations: landscape ? .landscapeRight : .portrait)) { err in
                print("UISHOT rotate error: \(err)")
            }
        }
        if model.store.photos.count < 3 {
            let sizes = [CGSize(width: 1600, height: 1200), CGSize(width: 1200, height: 1600), CGSize(width: 1600, height: 1067)]
            let colors: [UIColor] = [.systemTeal, .systemOrange, .systemPurple]
            let fmt = UIGraphicsImageRendererFormat()
            fmt.scale = 1
            for (i, size) in sizes.enumerated() {
                let img = UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
                    colors[i].setFill(); ctx.fill(CGRect(origin: .zero, size: size))
                    UIColor.white.setFill()
                    ctx.fill(CGRect(x: size.width * 0.35, y: size.height * 0.35, width: size.width * 0.3, height: size.height * 0.3))
                }
                if let d = img.jpegData(compressionQuality: 0.8) { _ = model.store.add(jpeg: d) }
            }
        }
        let ids = model.store.photos.map(\.id)
        let low = s.hasSuffix("-low")
        model.camera.debugSet(state: s.hasPrefix("off") ? .off : .connected, on: !s.hasPrefix("off"))
        model.printer.debugSet(film: low ? 1 : 8, battery: low ? 12 : 80, charging: false)
        let base = low ? String(s.dropLast(4)) : s
        switch base {
        case "last":
            if let id = ids.last { model.show(id) }
        case "last-portrait-photo":
            if ids.count >= 2 { model.show(ids[ids.count - 2]) }
        case "browser":
            preselect = Array(ids.suffix(2))
            model.showBrowser = true
        case "crop":
            model.cropTarget = model.store.photos.last
        case "confirm1":
            model.pendingPrint = Array(ids.suffix(1)); model.showConfirm = true
        case "confirm3":
            model.pendingPrint = Array(ids.suffix(3)); model.showConfirm = true
        case "settings":
            model.showSettings = true
        case "printing":
            if let id = ids.last { model.show(id) }
            model.printer.debugPhase(.sending(0.4), running: true, current: 2, total: 3, message: "写真を Link+ に送っています")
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
