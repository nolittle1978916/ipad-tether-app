import SwiftUI
import UIKit

/// テスト7・8: 出会いの手順(テスト6)のあと、カメラと「会話」して、写真を受け取れるか・ライブビューが使えるかを調べる。
final class TetherLab: ObservableObject, @unchecked Sendable {
    @Published var lines: [String] = []
    @Published var isRunning = false
    @Published var image: UIImage?
    @Published var imageNote = ""
    @Published var receivedCount = 0
    /// 最後に受け取った写真の JPEG(テスト9の印刷に使える)
    @Published var lastPhotoData: Data?
    /// ライブビュー(テスト8)で届いた映像の、いちばん新しい1枚と、届いた数
    @Published var liveImage: UIImage?
    @Published var liveFrameCount = 0

    private let handshake = TetherHandshake()
    private var session: PTPSession?

    // このアプリ専用の、決まった識別番号(16バイト)
    private static let guid: [UInt8] = [0x69, 0x50, 0x61, 0x64, 0x4D, 0x69, 0x6E, 0x69, 0x54, 0x65, 0x74, 0x68, 0x65, 0x72, 0x00, 0x01]

    private func add(_ line: String) {
        DispatchQueue.main.async { [weak self] in self?.lines.append(line) }
    }

    func start(cameraHost: String) {
        lines = []
        image = nil
        imageNote = ""
        receivedCount = 0
        liveImage = nil
        liveFrameCount = 0
        isRunning = true
        // 撮影のあいだ、iPad が自動で画面を暗くして通信が切れることを防ぐ(130秒で切れた原因の候補)
        Task { @MainActor in UIApplication.shared.isIdleTimerDisabled = true }
        session = nil
        handshake.logSink = { [weak self] line in self?.add("(出会い) " + line) }
        handshake.onCameraAnnounced = { [weak self] host, port in self?.startSession(host: host, port: port) }
        handshake.onFinished = { [weak self] in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if self.session == nil {
                    self.isRunning = false
                    Task { @MainActor in UIApplication.shared.isIdleTimerDisabled = false }
                }
            }
        }
        handshake.start(cameraHost: cameraHost)
    }

    private func startSession(host: String, port: UInt16) {
        let cfg = PTPSession.Config(host: host, port: port, guid: TetherLab.guid, friendlyName: "iPad mini")
        let s = PTPSession(config: cfg)
        s.onLog = { [weak self] line in self?.add(line) }
        s.onImage = { [weak self] data, note in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.image = UIImage(data: data)
                self.lastPhotoData = data
                self.imageNote = note
                self.receivedCount += 1
            }
        }
        s.onLiveFrame = { [weak self] data in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let img = UIImage(data: data) { self.liveImage = img }
                self.liveFrameCount += 1
            }
        }
        s.onFinished = { [weak self] in
            DispatchQueue.main.async {
                self?.isRunning = false
            }
            Task { @MainActor in UIApplication.shared.isIdleTimerDisabled = false }
        }
        DispatchQueue.main.async { [weak self] in self?.session = s }
        s.start()
    }

    func stop() {
        handshake.stop()
        session?.stop()
        isRunning = false
        Task { @MainActor in UIApplication.shared.isIdleTimerDisabled = false }
    }

    func copyLog() {
        UIPasteboard.general.string = lines.joined(separator: "\n")
    }
}
