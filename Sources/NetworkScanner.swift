import Foundation
import Network

/// 同じ Wi-Fi(/24 の範囲)の機器に、ポート 15740 へつなぎに行って、カメラを探す。
final class NetworkScanner: ObservableObject, @unchecked Sendable {
    @Published var lines: [String] = []
    private var connections: [NWConnection] = []
    private var reported = Set<String>()

    func start() {
        connections.forEach { $0.cancel() }
        connections = []
        reported = []

        guard let (ip, _) = Self.localIPv4() else {
            lines = ["このiPadのWi-Fiの住所(IPアドレス)が取れませんでした。Wi-Fiにつながっていますか?"]
            return
        }
        let base = ip & 0xFFFF_FF00
        lines = [
            "このiPadの住所: \(Self.text(ip))",
            "同じネットワーク(\(Self.text(base + 1)) から \(Self.text(base + 254)))を調べています(約6秒)..."
        ]

        guard let port = NWEndpoint.Port(rawValue: 15740) else { return }
        for last in 1...254 {
            let addr = base | UInt32(last)
            if addr == ip { continue }
            let hostText = Self.text(addr)
            let c = NWConnection(host: NWEndpoint.Host(hostText), port: port, using: .tcp)
            c.stateUpdateHandler = { [weak self] state in
                guard let self = self else { return }
                switch state {
                case .ready:
                    self.report(hostText, "\(hostText): ポート 15740 が開いています ← カメラの可能性が高い")
                    c.cancel()
                case .waiting(let error), .failed(let error):
                    if case .posix(let code) = error, code == .ECONNREFUSED {
                        self.report(hostText, "\(hostText): 機器はいますが、ポート 15740 は閉じています")
                        c.cancel()
                    }
                default:
                    break
                }
            }
            c.start(queue: .main)
            connections.append(c)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self = self else { return }
            self.connections.forEach { $0.cancel() }
            self.lines.append("調べ終わりました。見つかった機器の数: \(self.reported.count)")
        }
    }

    private func report(_ host: String, _ message: String) {
        if reported.contains(host) { return }
        reported.insert(host)
        lines.append(message)
    }

    static func text(_ v: UInt32) -> String {
        "\(v >> 24).\((v >> 16) & 255).\((v >> 8) & 255).\(v & 255)"
    }

    /// Wi-Fi(en0)の IPv4 アドレスとサブネットマスクを返す。
    static func localIPv4() -> (UInt32, UInt32)? {
        var addrs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrs) == 0, let first = addrs else { return nil }
        defer { freeifaddrs(addrs) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let p = ptr {
            let ifa = p.pointee
            if let sa = ifa.ifa_addr,
               sa.pointee.sa_family == sa_family_t(AF_INET),
               let namePtr = ifa.ifa_name,
               String(cString: namePtr) == "en0",
               let nm = ifa.ifa_netmask {
                let ip = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
                }
                let mask = nm.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
                }
                return (ip, mask)
            }
            ptr = ifa.ifa_next
        }
        return nil
    }
}
