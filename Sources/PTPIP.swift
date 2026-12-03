import Foundation

// PTP/IP(カメラと機器が TCP でやりとりする標準の会話の形)の部品。
// 画面や iPad 専用の部品は使わない(クラウドの Mac でも、そのまま動作確認できるようにするため)。

enum PTPIPType: UInt32 {
    case initCommandRequest = 1
    case initCommandAck = 2
    case initEventRequest = 3
    case initEventAck = 4
    case initFail = 5
    case cmdRequest = 6
    case cmdResponse = 7
    case event = 8
    case startData = 9
    case data = 10
    case cancel = 11
    case endData = 12
    case probeRequest = 13
    case probeResponse = 14
}

enum PTPError: Error, CustomStringConvertible {
    case connect(String)
    case timeout(String)
    case closed(String)
    case protocolError(String)
    case badData(String)

    var description: String {
        switch self {
        case .connect(let s): return "接続に失敗: \(s)"
        case .timeout(let s): return "時間切れ: \(s)"
        case .closed(let s): return "接続が閉じました: \(s)"
        case .protocolError(let s): return "想定外の返事: \(s)"
        case .badData(let s): return "データの読み取りに失敗: \(s)"
        }
    }
}

struct PTPIPPacket {
    let type: UInt32
    let payload: [UInt8]
}

struct PTPResult {
    let code: UInt16
    let params: [UInt32]
    let data: [UInt8]
}

// MARK: - 書く・読む道具(PTP は小さい桁が先)

struct ByteWriter {
    private(set) var bytes: [UInt8] = []
    mutating func u8(_ v: UInt8) { bytes.append(v) }
    mutating func u16(_ v: UInt16) {
        bytes.append(UInt8(v & 0xff))
        bytes.append(UInt8((v >> 8) & 0xff))
    }
    mutating func u32(_ v: UInt32) {
        for i in 0..<4 { bytes.append(UInt8((v >> (8 * UInt32(i))) & 0xff)) }
    }
    mutating func raw(_ b: [UInt8]) { bytes.append(contentsOf: b) }
}

struct ByteReader {
    let bytes: [UInt8]
    private(set) var pos = 0
    init(_ bytes: [UInt8]) { self.bytes = bytes }
    var remaining: Int { bytes.count - pos }

    mutating func u8() throws -> UInt8 {
        guard remaining >= 1 else { throw PTPError.badData("足りません(1バイト)") }
        let v = bytes[pos]
        pos += 1
        return v
    }
    mutating func u16() throws -> UInt16 {
        guard remaining >= 2 else { throw PTPError.badData("足りません(2バイト)") }
        let v = UInt16(bytes[pos]) | (UInt16(bytes[pos + 1]) << 8)
        pos += 2
        return v
    }
    mutating func u32() throws -> UInt32 {
        guard remaining >= 4 else { throw PTPError.badData("足りません(4バイト)") }
        var v: UInt32 = 0
        for i in 0..<4 { v |= UInt32(bytes[pos + i]) << (8 * UInt32(i)) }
        pos += 4
        return v
    }
    mutating func u64() throws -> UInt64 {
        guard remaining >= 8 else { throw PTPError.badData("足りません(8バイト)") }
        var v: UInt64 = 0
        for i in 0..<8 { v |= UInt64(bytes[pos + i]) << (8 * UInt64(i)) }
        pos += 8
        return v
    }
    mutating func take(_ n: Int) throws -> [UInt8] {
        guard n >= 0, remaining >= n else { throw PTPError.badData("足りません(\(n)バイト)") }
        let r = Array(bytes[pos..<(pos + n)])
        pos += n
        return r
    }
    /// PTP の文字列: 最初の1バイトが文字数(終わりの 0 を含む)、そのあとに UTF-16 の文字。
    mutating func ptpString() throws -> String {
        let n = Int(try u8())
        if n == 0 { return "" }
        let raw = try take(n * 2)
        var units: [UInt16] = []
        for i in 0..<n { units.append(UInt16(raw[2 * i]) | (UInt16(raw[2 * i + 1]) << 8)) }
        if units.last == 0 { units.removeLast() }
        return String(decoding: units, as: UTF16.self)
    }
    /// UTF-16 の文字が、0 で終わるまで続く形(PTP/IP の名前)。
    mutating func utf16Z() throws -> String {
        var units: [UInt16] = []
        while true {
            let u = try u16()
            if u == 0 { break }
            units.append(u)
            if units.count > 512 { throw PTPError.badData("名前が長すぎます") }
        }
        return String(decoding: units, as: UTF16.self)
    }
    mutating func u16Array() throws -> [UInt16] {
        let n = Int(try u32())
        guard n >= 0, n <= 100_000, remaining >= n * 2 else { throw PTPError.badData("配列の長さが変です(\(n))") }
        var a: [UInt16] = []
        a.reserveCapacity(n)
        for _ in 0..<n { a.append(try u16()) }
        return a
    }
    mutating func u32Array() throws -> [UInt32] {
        let n = Int(try u32())
        guard n >= 0, n <= 1_000_000, remaining >= n * 4 else { throw PTPError.badData("配列の長さが変です(\(n))") }
        var a: [UInt32] = []
        a.reserveCapacity(n)
        for _ in 0..<n { a.append(try u32()) }
        return a
    }
}

// MARK: - 届いた順に並べ直して、1パケットずつ取り出す

struct PTPIPStream {
    private var buf: [UInt8] = []
    private var start = 0

    mutating func append(_ chunk: [UInt8]) { buf.append(contentsOf: chunk) }

    private func le32(_ i: Int) -> UInt32 {
        UInt32(buf[i]) | (UInt32(buf[i + 1]) << 8) | (UInt32(buf[i + 2]) << 16) | (UInt32(buf[i + 3]) << 24)
    }

    mutating func nextPacket() throws -> PTPIPPacket? {
        let avail = buf.count - start
        guard avail >= 8 else { return nil }
        let len = Int(le32(start))
        let type = le32(start + 4)
        guard len >= 8, len <= 256 * 1024 * 1024 else {
            throw PTPError.protocolError("パケットの長さが変です(\(len))")
        }
        guard avail >= len else { return nil }
        let payload = Array(buf[(start + 8)..<(start + len)])
        start += len
        if start == buf.count {
            buf.removeAll(keepingCapacity: true)
            start = 0
        } else if start > 1_048_576 {
            buf.removeFirst(start)
            start = 0
        }
        return PTPIPPacket(type: type, payload: payload)
    }
}

// MARK: - 機器の情報(GetDeviceInfo の答え)

struct PTPDeviceInfo {
    var standardVersion: UInt16 = 0
    var vendorExtensionID: UInt32 = 0
    var vendorExtensionVersion: UInt16 = 0
    var vendorExtensionDesc = ""
    var functionalMode: UInt16 = 0
    var operations: [UInt16] = []
    var events: [UInt16] = []
    var properties: [UInt16] = []
    var captureFormats: [UInt16] = []
    var imageFormats: [UInt16] = []
    var manufacturer = ""
    var model = ""
    var deviceVersion = ""
}

struct PTPObjectInfo {
    var storageID: UInt32 = 0
    var format: UInt16 = 0
    var size: UInt32 = 0
    var width: UInt32 = 0
    var height: UInt32 = 0
    var filename = ""
    var captureDate = ""
}

enum PTPIPCodec {
    static func packet(_ type: PTPIPType, _ payload: [UInt8]) -> Data {
        var w = ByteWriter()
        w.u32(UInt32(8 + payload.count))
        w.u32(type.rawValue)
        w.raw(payload)
        return Data(w.bytes)
    }

    static func utf16Z(_ s: String) -> [UInt8] {
        var out: [UInt8] = []
        for u in s.utf16 {
            out.append(UInt8(u & 0xff))
            out.append(UInt8(u >> 8))
        }
        out.append(0)
        out.append(0)
        return out
    }

    static func initCommandRequest(guid: [UInt8], name: String) -> Data {
        var w = ByteWriter()
        w.raw(Array((guid + Array(repeating: 0, count: 16)).prefix(16)))
        w.raw(utf16Z(name))
        w.u32(0x0001_0000) // PTP/IP のバージョン 1.0
        return packet(.initCommandRequest, w.bytes)
    }

    /// 富士フイルム式の最初の挨拶(libfuji などの公開資料にもとづく)。
    /// 標準の「GUID、名前、版」の並びではなく、「版、GUID、名前(54バイト固定)」で、全体は82バイト。
    static let fujiProtocolVersion: UInt32 = 0x8F53_E4F2
    static let fujiGuid: [UInt8] = [0xAD, 0xA5, 0x48, 0x5D, 0x87, 0xB2, 0x7F, 0x0B,
                                    0xD3, 0xD5, 0xDE, 0xD0, 0x00, 0x00, 0x00, 0x00]
    static func fujiInitCommandRequest(name: String) -> Data {
        var w = ByteWriter()
        w.u32(fujiProtocolVersion)
        w.raw(fujiGuid)
        var nameBytes = Array(utf16Z(name).prefix(52))
        while nameBytes.count < 54 { nameBytes.append(0) }
        w.raw(nameBytes)
        return packet(.initCommandRequest, w.bytes)
    }

    static func initEventRequest(connectionNumber: UInt32) -> Data {
        var w = ByteWriter()
        w.u32(connectionNumber)
        return packet(.initEventRequest, w.bytes)
    }

    static func cmdRequest(op: UInt16, tid: UInt32, params: [UInt32]) -> Data {
        var w = ByteWriter()
        w.u32(1) // データの向き: なし、またはカメラから受け取る
        w.u16(op)
        w.u32(tid)
        for p in params.prefix(5) { w.u32(p) }
        return packet(.cmdRequest, w.bytes)
    }

    /// 富士式: 挨拶(Init)のあとの「命令」は、PTP/IP の形ではなく、USB と同じ形のコンテナで送る。
    /// 長さ(4) + 種類(2: 1=命令) + 命令コード(2) + 番号(4) + 引数(4×個数)
    static func usbCommand(op: UInt16, tid: UInt32, params: [UInt32]) -> Data {
        var w = ByteWriter()
        let ps = Array(params.prefix(5))
        w.u32(UInt32(12 + 4 * ps.count))
        w.u16(1)
        w.u16(op)
        w.u32(tid)
        for p in ps { w.u32(p) }
        return Data(w.bytes)
    }

    /// USB と同じ形の「データ」コンテナ(種類2)。SetDevicePropValue などで、命令のすぐあとに送る
    static func usbData(op: UInt16, tid: UInt32, payload: [UInt8]) -> Data {
        var w = ByteWriter()
        w.u32(UInt32(12 + payload.count))
        w.u16(2)
        w.u16(op)
        w.u32(tid)
        var bytes = w.bytes
        bytes.append(contentsOf: payload)
        return Data(bytes)
    }

    static func probeResponse() -> Data { packet(.probeResponse, []) }

    static func parseInitCommandAck(_ payload: [UInt8]) throws -> (connection: UInt32, name: String) {
        var r = ByteReader(payload)
        let conn = try r.u32()
        _ = try r.take(16)
        let name = (try? r.utf16Z()) ?? ""
        return (conn, name)
    }

    static func parseCmdResponse(_ payload: [UInt8]) throws -> (code: UInt16, tid: UInt32, params: [UInt32]) {
        var r = ByteReader(payload)
        let code = try r.u16()
        let tid = try r.u32()
        var params: [UInt32] = []
        while r.remaining >= 4 && params.count < 5 { params.append(try r.u32()) }
        return (code, tid, params)
    }

    static func parseEvent(_ payload: [UInt8]) throws -> (code: UInt16, tid: UInt32, params: [UInt32]) {
        try parseCmdResponse(payload)
    }

    static func parseStartData(_ payload: [UInt8]) throws -> (tid: UInt32, total: UInt64) {
        var r = ByteReader(payload)
        let tid = try r.u32()
        let total = try r.u64()
        return (tid, total)
    }

    static func parseDeviceInfo(_ bytes: [UInt8]) throws -> PTPDeviceInfo {
        var r = ByteReader(bytes)
        var d = PTPDeviceInfo()
        d.standardVersion = try r.u16()
        d.vendorExtensionID = try r.u32()
        d.vendorExtensionVersion = try r.u16()
        d.vendorExtensionDesc = try r.ptpString()
        d.functionalMode = try r.u16()
        d.operations = try r.u16Array()
        d.events = try r.u16Array()
        d.properties = try r.u16Array()
        d.captureFormats = (try? r.u16Array()) ?? []
        d.imageFormats = (try? r.u16Array()) ?? []
        d.manufacturer = (try? r.ptpString()) ?? ""
        d.model = (try? r.ptpString()) ?? ""
        d.deviceVersion = (try? r.ptpString()) ?? ""
        return d
    }

    static func parseObjectInfo(_ bytes: [UInt8]) throws -> PTPObjectInfo {
        var r = ByteReader(bytes)
        var o = PTPObjectInfo()
        o.storageID = try r.u32()
        o.format = try r.u16()
        _ = try r.u16() // 保護の状態
        o.size = try r.u32()
        _ = try r.u16() // 縮小画像の形式
        _ = try r.u32() // 縮小画像の大きさ
        _ = try r.u32()
        _ = try r.u32()
        o.width = try r.u32()
        o.height = try r.u32()
        _ = try r.u32() // ビット深度
        _ = try r.u32() // 親
        _ = try r.u16() // 関連の種類
        _ = try r.u32()
        _ = try r.u32() // 連番
        o.filename = (try? r.ptpString()) ?? ""
        o.captureDate = (try? r.ptpString()) ?? ""
        return o
    }
}

// MARK: - 記録用の名前

enum PTPNames {
    static func op(_ c: UInt16) -> String {
        switch c {
        case 0x1001: return "GetDeviceInfo"
        case 0x1002: return "OpenSession"
        case 0x1003: return "CloseSession"
        case 0x1004: return "GetStorageIDs"
        case 0x1005: return "GetStorageInfo"
        case 0x1006: return "GetNumObjects"
        case 0x1007: return "GetObjectHandles"
        case 0x1008: return "GetObjectInfo"
        case 0x1009: return "GetObject"
        case 0x100A: return "GetThumb"
        case 0x100B: return "DeleteObject"
        case 0x100E: return "InitiateCapture"
        case 0x1014: return "GetDevicePropDesc"
        case 0x1015: return "GetDevicePropValue"
        case 0x1016: return "SetDevicePropValue"
        default: return ""
        }
    }
    static func response(_ c: UInt16) -> String {
        switch c {
        case 0x2001: return "OK"
        case 0x2002: return "GeneralError"
        case 0x2003: return "SessionNotOpen"
        case 0x2005: return "OperationNotSupported"
        case 0x2006: return "ParameterNotSupported"
        case 0x2019: return "DeviceBusy"
        case 0x201E: return "SessionAlreadyOpen"
        default: return ""
        }
    }
    static func event(_ c: UInt16) -> String {
        switch c {
        case 0x4002: return "ObjectAdded(写真が増えた)"
        case 0x4003: return "ObjectRemoved"
        case 0x4004: return "StoreAdded"
        case 0x4006: return "DevicePropChanged(設定が変わった)"
        case 0x4008: return "ObjectInfoChanged"
        case 0x400D: return "CaptureComplete(撮影が終わった)"
        default: return ""
        }
    }
    static func hex16(_ c: UInt16) -> String { String(format: "0x%04X", c) }
    static func hex16List(_ a: [UInt16]) -> String { a.map { hex16($0) }.joined(separator: " ") }
    static func hexBytes(_ b: [UInt8], limit: Int = 32) -> String {
        let s = b.prefix(limit).map { String(format: "%02x", $0) }.joined(separator: " ")
        return b.count > limit ? s + " …" : s
    }
}
