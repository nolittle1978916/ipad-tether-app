import SwiftUI
import UIKit

/// テスト7: 出会いの手順(テスト6)のあと、カメラと「会話」して、写真を受け取れるかを調べる。
final class TetherLab: ObservableObject, @unchecked Sendable {
    @Published var lines: [String] = []
    @Published var isRunning = false
    @Published var image: UIImage?
    @Published var imageNote = ""
    @Published var receivedCount = 0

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
        isRunning = true
        session = nil
        handshake.logSink = { [weak self] line in self?.add("(出会い) " + line) }
        handshake.onCameraAnnounced = { [weak self] host, port in self?.startSession(host: host, port: port) }
        handshake.onFinished = { [weak self] in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if self.session == nil { self.isRunning = false }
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
                self.imageNote = note
                self.receivedCount += 1
            }
        }
        s.onFinished = { [weak self] in
            DispatchQueue.main.async { self?.isRunning = false }
        }
        DispatchQueue.main.async { [weak self] in self?.session = s }
        s.start()
    }

    func stop() {
        handshake.stop()
        session?.stop()
        isRunning = false
    }

    func copyLog() {
        UIPasteboard.general.string = lines.joined(separator: "\n")
    }
}
