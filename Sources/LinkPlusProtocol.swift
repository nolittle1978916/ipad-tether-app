import Foundation

// instax mini Link+ との通信の「枠」(1通ぶんのまとまり)の作り方と読み方。
// 中身は、公式アプリの通信記録(560枠すべてで確認済み)にもとづく。
//   枠 = 見出し2B + 全体の長さ2B(上位が先) + 命令2B + 中身 + チェック1B
//   見出し: iPad→プリンター "Ab" (41 62) / プリンター→iPad "aB" (61 42)
//   チェック: 枠の全バイトを足して 255 で割った余りが 255 になるように決める

enum LPOp {
    static let versionInfo: UInt16 = 0x0000
    static let deviceInfo: UInt16 = 0x0001
    static let functionInfo: UInt16 = 0x0002
    static let bleSetup: UInt16 = 0x0103
    static let printStart: UInt16 = 0x1000
    static let printData: UInt16 = 0x1001
    static let printEnd: UInt16 = 0x1002
    static let printNow: UInt16 = 0x1080
    static let motion: UInt16 = 0x3000
    static let extra: UInt16 = 0x3010
    static let unknown3002: UInt16 = 0x3002
    static let led: UInt16 = 0x3003

    static func name(_ op: UInt16) -> String {
        switch op {
        case versionInfo: return "対応情報"
        case deviceInfo: return "機器情報"
        case functionInfo: return "状態"
        case bleSetup: return "接続設定"
        case printStart: return "画像送信の開始"
        case printData: return "画像データ"
        case printEnd: return "画像送信の終わり"
        case printNow: return "印刷の実行"
        case motion: return "傾き"
        case extra: return "追加情報"
        case unknown3002: return "命令3002"
        case led: return "ランプ設定"
        default: return "不明"
        }
    }
}

struct LPFrame {
    var op: UInt16
    var payload: [UInt8]
}

enum LPCodec {
    static let toPrinter: [UInt8] = [0x41, 0x62]
    static let fromPrinter: [UInt8] = [0x61, 0x42]

    static func checksum(_ bytes: [UInt8]) -> UInt8 {
        var sum = 0
        for b in bytes { sum += Int(b) }
        return UInt8((255 - (sum & 255)) & 255)
    }

    static func build(op: UInt16, payload: [UInt8] = [], header: [UInt8] = toPrinter) -> [UInt8] {
        let total = 7 + payload.count
        var f = header
        f.append(UInt8((total >> 8) & 255))
        f.append(UInt8(total & 255))
        f.append(UInt8((op >> 8) & 255))
        f.append(UInt8(op & 255))
        f.append(contentsOf: payload)
        f.append(checksum(f))
        return f
    }

    static func be32(_ v: Int) -> [UInt8] {
        return [UInt8((v >> 24) & 255), UInt8((v >> 16) & 255), UInt8((v >> 8) & 255), UInt8(v & 255)]
    }

    static func readBE32(_ b: [UInt8], at i: Int) -> Int? {
        guard i >= 0, i + 4 <= b.count else { return nil }
        return Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3])
    }

    static func readBE16(_ b: [UInt8], at i: Int) -> Int? {
        guard i >= 0, i + 2 <= b.count else { return nil }
        return Int(b[i]) << 8 | Int(b[i + 1])
    }

    /// 枠を、1回に書ける大きさ以下の断片に分ける(記録では 244 バイトずつ。911バイトの枠は 244+244+244+179)
    static func split(_ frame: [UInt8], size: Int) -> [[UInt8]] {
        let n = max(size, 1)
        var out: [[UInt8]] = []
        var i = 0
        while i < frame.count {
            let e = min(i + n, frame.count)
            out.append(Array(frame[i..<e]))
            i = e
        }
        return out
    }

    static func hex(_ bytes: [UInt8], limit: Int = 24) -> String {
        let head = bytes.prefix(limit).map { String(format: "%02x", $0) }.joined()
        return bytes.count > limit ? head + "…(\(bytes.count)バイト)" : head
    }

    static func fromHex(_ s: String) -> [UInt8] {
        var out: [UInt8] = []
        var cur: UInt8? = nil
        for ch in s {
            guard let v = ch.hexDigitValue else { continue }
            if let hi = cur { out.append(hi << 4 | UInt8(v)); cur = nil } else { cur = UInt8(v) }
        }
        return out
    }
}

/// 届いた断片(Bluetooth の通知1回ぶん)をつなぎ合わせて、完成した枠を取り出す。
/// 枠が複数の通知に分かれていても、1つの通知に複数の枠が入っていても、ごみが混じっていても読める。
struct LPStreamParser {
    let header: [UInt8]
    private var buf: [UInt8] = []
    private(set) var badChecksum = 0
    private(set) var skippedBytes = 0

    init(header: [UInt8] = LPCodec.fromPrinter) {
        self.header = header
    }

    mutating func feed(_ bytes: [UInt8]) -> [LPFrame] {
        buf.append(contentsOf: bytes)
        var out: [LPFrame] = []
        while true {
            guard let start = findHeader() else {
                // 見出しの1バイト目だけが末尾にあるかもしれないので、それだけ残す
                if let last = buf.last, last == header[0] {
                    skippedBytes += buf.count - 1
                    buf = [last]
                } else {
                    skippedBytes += buf.count
                    buf = []
                }
                break
            }
            if start > 0 {
                skippedBytes += start
                buf.removeFirst(start)
            }
            if buf.count < 4 { break }
            let len = Int(buf[2]) << 8 | Int(buf[3])
            if len < 7 || len > 4096 {
                skippedBytes += 1
                buf.removeFirst(1)
                continue
            }
            if buf.count < len { break }
            let frame = Array(buf[0..<len])
            var sum = 0
            for b in frame { sum += Int(b) }
            if sum & 255 != 255 {
                badChecksum += 1
                buf.removeFirst(2)
                continue
            }
            let op = UInt16(frame[4]) << 8 | UInt16(frame[5])
            out.append(LPFrame(op: op, payload: Array(frame[6..<(len - 1)])))
            buf.removeFirst(len)
        }
        return out
    }

    private func findHeader() -> Int? {
        var i = 0
        while i + 1 < buf.count {
            if buf[i] == header[0] && buf[i + 1] == header[1] { return i }
            i += 1
        }
        return nil
    }
}

/// プリンターとの「つなぎ口」。実機では Bluetooth(LinkPlusBLE)、自動テストでは、にせのプリンター。
protocol LPTransport: AnyObject {
    /// 完成した枠を1通送る(細かく分けて送るのは、つなぎ口の役目)
    func send(_ frame: [UInt8])
    /// 届いた断片(通知1回ぶん)を受け取る
    var onReceive: (([UInt8]) -> Void)? { get set }
    /// つながりが切れたときに呼ばれる
    var onDisconnect: ((String) -> Void)? { get set }
}

enum LPError: Error, CustomStringConvertible {
    case timeout(String)
    case printer(String)
    case disconnected(String)
    case refused(String)

    var description: String {
        switch self {
        case .timeout(let s): return "返事が来ませんでした: " + s
        case .printer(let s): return "プリンターがエラーを返しました: " + s
        case .disconnected(let s): return "つながりが切れました: " + s
        case .refused(let s): return "送らずにやめました: " + s
        }
    }
}
