import Foundation
import Combine
import CoreGraphics
import ImageIO

/// アプリの中に保存した1枚の写真
struct StoredPhoto: Identifiable, Codable, Equatable {
    let id: String
    let fileName: String
    let receivedAt: Date
    var width: Int
    var height: Int
    /// 切り抜きの範囲。nil なら真ん中で切り取る
    var crop: CropRect?

    var isPortrait: Bool { height > width }
    /// 実際に使う切り抜きの範囲
    var effectiveCrop: CropRect { crop ?? CropMath.defaultCrop(width: width, height: height) }
}

/// カメラから届いた写真(JPEG)を、アプリの中のフォルダに保存して一覧を持つ係。
/// 一覧は写真のフォルダの index.json に書き、アプリを開き直しても残る。
/// 写真アプリへの保存は、別の係(PhotoLibrarySaver)が行う。
/// メインスレッドから使う。UIKit を使わない(クラウドの Mac の自動テストでも動かすため)。
final class PhotoStore: ObservableObject {
    /// 古い順(最後が一番新しい)
    @Published private(set) var photos: [StoredPhoto] = []

    let directory: URL
    private var indexURL: URL { directory.appendingPathComponent("index.json") }

    init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        load()
    }

    /// アプリの「書類」フォルダの中の Photos フォルダ
    static func defaultDirectory() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return docs.appendingPathComponent("Photos", isDirectory: true)
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let list = try? JSONDecoder.store.decode([StoredPhoto].self, from: data) else {
            photos = []
            return
        }
        // ファイルが消えているものは外す
        photos = list.filter { FileManager.default.fileExists(atPath: url(for: $0).path) }
    }

    private func save() {
        if let data = try? JSONEncoder.store.encode(photos) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    func url(for p: StoredPhoto) -> URL { directory.appendingPathComponent(p.fileName) }

    func data(for p: StoredPhoto) -> Data? { try? Data(contentsOf: url(for: p)) }

    func photo(id: String) -> StoredPhoto? { photos.first { $0.id == id } }

    /// 写真を1枚加える。JPEG として読めなければ nil
    @discardableResult
    /// 最後の add が、iPad に書き込めずに失敗したか(空きがない など)。写真として読めなかったときは false
    private(set) var lastAddWriteFailed = false

    func add(jpeg: Data, date: Date = Date()) -> StoredPhoto? {
        lastAddWriteFailed = false
        guard let size = PhotoStore.pixelSize(of: jpeg) else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss-SSS"
        var base = f.string(from: date)
        // 同じ時刻の名前がすでにあれば、後ろに番号をつける
        var n = 1
        while photos.contains(where: { $0.id == base }) {
            n += 1
            base = f.string(from: date) + "-\(n)"
        }
        let p = StoredPhoto(id: base, fileName: base + ".jpg", receivedAt: date,
                            width: size.0, height: size.1, crop: nil)
        do {
            try jpeg.write(to: url(for: p), options: .atomic)
        } catch {
            lastAddWriteFailed = true
            return nil
        }
        photos.append(p)
        save()
        return p
    }

    /// 切り抜きの範囲を覚える(nil で真ん中に戻す)
    func setCrop(_ crop: CropRect?, for id: String) {
        guard let i = photos.firstIndex(where: { $0.id == id }) else { return }
        photos[i].crop = crop.map { CropMath.clamp($0, width: photos[i].width, height: photos[i].height) }
        save()
    }

    /// アプリの中の写真を全部消す(写真アプリに保存したものは消えない)
    func deleteAll() {
        for p in photos { try? FileManager.default.removeItem(at: url(for: p)) }
        photos = []
        save()
    }

    /// JPEG の幅と高さ(向きの情報を反映したもの)
    static func pixelSize(of data: Data) -> (Int, Int)? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        // 5〜8 は、90度回して見る写真
        return (5...8).contains(orientation) ? (h, w) : (w, h)
    }

    /// 小さな絵(向きを反映したもの)
    static func thumbnail(of url: URL, maxPixel: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
}

private extension JSONEncoder {
    static var store: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }
}

private extension JSONDecoder {
    static var store: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
