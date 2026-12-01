import Foundation
import Photos

/// 写真アプリにも保存する係。「追加だけ」の許可を使う(写真アプリの中身は読まない)。
enum PhotoLibrarySaver {
    enum Outcome {
        case saved
        case notAllowed
        case failed(String)
    }

    static func save(jpeg: Data, completion: @escaping (Outcome) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async { completion(.notAllowed) }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                let req = PHAssetCreationRequest.forAsset()
                req.addResource(with: .photo, data: jpeg, options: nil)
            }, completionHandler: { ok, error in
                DispatchQueue.main.async {
                    completion(ok ? .saved : .failed(error?.localizedDescription ?? "理由は分かりません"))
                }
            })
        }
    }
}
