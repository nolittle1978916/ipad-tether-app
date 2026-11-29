import Foundation
import Network

/// 同じ Wi-Fi(/24 の範囲)の機器に、いくつかのポートへつなぎに行って、カメラを探す。
/// 2回続けて実行すると、前回との違い(いなくなった機器・増えた機器)も表示する。
final class NetworkScanner: ObservableObject, @unchecked Sendable {
    @Published var lines: [String] = []
    private var connections: [NWConnection] = []
    private var results: [UInt32: [UInt16: Bool]] = [:]
    private var previousHosts: Set<UInt32>? = nil
    private let ports: [UInt16] = [15740, 55740]

    func start() {
        connections.forEach { $0.cancel() }
        connections = []
        results = [:]

        guard let (ip, _) = Self.localIPv4() else {
            lines = ["このiPadのWi-Fiの住所(IPアドレス)が取れませんでした。Wi-Fiにつながっていますか?"]
            return
        }
        let base = ip & 0xFFFF_FF00
        lines = [
            "このiPadの住所: \(Self.text(ip))",
            "同じネットワーク(\(Self.text(base + 1)) から \(Self.text(base + 254)))を調べています(約6秒)..."
        ]

        for last in 1...254 {
            let addr = base | UInt32(last)
            if addr == ip { continue }
            let hostText = Self.text(addr)
            for portNumber in ports {
                guard let port = NWEndpoint.Port(rawValue: portNumber) else { continue }
                let c = NWConnection(host: NWEndpoint.Host(hostText), port: port, using: .tcp)
                c.stateUpdateHandler = { [weak self] state in
                    guard let self = self else { return }
                    switch state {
                    case .ready:
                        self.record(addr, portNumber, true)
                        c.cancel()
                    case .waiting(let error), .failed(let error):
                        if case .posix(let code) = error, code == .ECONNREFUSED {
                            self.record(addr, portNumber, false)
                            c.cancel()
                        }
                    default:
                        break
                    }
                }
                c.start(queue: .main)
                connections.append(c)
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            self?.finish()
        }
    }

    private func record(_ host: UInt32, _ port: UInt16, _ isOpen: Bool) {
        var entry = results[host] ?? [:]
        if entry[port] == true { return }
        entry[port] = isOpen
        results[host] = entry
    }

    private func label(_ port: UInt16, _ value: Bool?) -> String {
        guard let value = value else { return "\(port)=返事なし" }
        let word = value ? "開いている" : "閉じている"
        return "\(port)=\(word)"
    }

    private func finish() {
        connections.forEach { $0.cancel() }
        let hosts = results.keys.sorted()
        var out: [String] = ["調べ終わりました。見つかった機器の数: \(hosts.count)"]
        for h in hosts {
            let state = results[h] ?? [:]
            let parts = ports.map { label($0, state[$0]) }
            let anyOpen = state.values.contains(true)
            out.append("\(Self.text(h)): " + parts.joined(separator: " / ") + (anyOpen ? "  ← カメラの可能性が高い" : ""))
        }
        if let prev = previousHosts {
            let now = Set(hosts)
            let gone = prev.subtracting(now).sorted().map { Self.text($0) }
            let added = now.subtracting(prev).sorted().map { Self.text($0) }
            out.append("前回との違い:")
            out.append("・前回いて、今いない機器: " + (gone.isEmpty ? "なし" : gone.joined(separator: ", ")))
            out.append("・前回いなくて、今いる機器: " + (added.isEmpty ? "なし" : added.joined(separator: ", ")))
        }
        previousHosts = Set(hosts)
        lines.append(contentsOf: out)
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
