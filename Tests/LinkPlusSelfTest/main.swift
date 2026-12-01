import Foundation
import CoreGraphics
import ImageIO

// Link+ 印刷の動作確認(クラウドの Mac で自動実行。本物のプリンターとフィルムは使わない)。
//   1) 枠の作り方が、公式アプリの通信記録(本物)のバイト列と一致するか
//   2) 断片に分かれて届く返事を正しく読めるか
//   3) 画像づくり: 右に90度回る向き、大きさ、4:2:0 の標準 JPEG、上限の大きさ
//   4) にせのプリンターを相手に、情報の読み取り・画像だけ送る・印刷、と、失敗の場合(返事なし・エラー・切断・フィルムなし)
// 使い方: lp_selftest [出力フォルダ] [dump]  (出力フォルダを付けると、できた画像をそこに保存する。dump を付けると、画像を記録に文字で出す)

var failures: [String] = []
func check(_ ok: Bool, _ what: String) {
    print(ok ? "  OK  \(what)" : "  NG  \(what)")
    if !ok { failures.append(what) }
}
func section(_ s: String) { print("\n== \(s)") }

let outDir: String? = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : nil
if let d = outDir { try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true) }
let dumpImages = CommandLine.arguments.contains("dump")
func save(_ name: String, _ data: Data) {
    if let d = outDir {
        try? data.write(to: URL(fileURLWithPath: d + "/" + name))
    }
    if dumpImages {
        // 画像を見るために、記録に文字(base64)で出す(クラウドの記録から取り出す)
        let b64 = data.base64EncodedString()
        print("LPIMG-BEGIN \(name) \(data.count)")
        var i = b64.startIndex
        while i < b64.endIndex {
            let e = b64.index(i, offsetBy: 300, limitedBy: b64.endIndex) ?? b64.endIndex
            print("LPIMG " + b64[i..<e])
            i = e
        }
        print("LPIMG-END \(name)")
    }
}

func hex(_ s: String) -> [UInt8] { LPCodec.fromHex(s) }
func hexOf(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }

// MARK: 1) 記録(本物)と同じバイト列になるか

section("1) 枠の作り方(公式アプリの通信記録との一致)")
let ledColors = "111111222222333333444444555555666666777777888888999999aaaaaabbbbbbccccccddddddeeeeeeffffffeeeeeeddddddccccccbbbbbbaaaaaa999999888888777777666666555555444444333333222222111111"
let golden: [(String, UInt16, [UInt8], String)] = [
    ("対応情報 0000", 0x0000, [], "41620007000055"),
    ("機器情報 1", 0x0001, [1], "4162000800010152"),
    ("機器情報 2", 0x0001, [2], "4162000800010251"),
    ("機器情報 3", 0x0001, [3], "4162000800010350"),
    ("状態 0", 0x0002, [0], "4162000800020052"),
    ("状態 1", 0x0002, [1], "4162000800020151"),
    ("状態 2", 0x0002, [2], "4162000800020250"),
    ("状態 3", 0x0002, [3], "416200080002034f"),
    ("追加情報 0", 0x3010, [0], "4162000830100014"),
    ("追加情報 1", 0x3010, [1], "4162000830100113"),
    ("命令3002", 0x3002, [2, 3], "41620009300202031c"),
    ("ランプ 3003", 0x3003, hex("001e0aff000000" + ledColors), "416200653003001e0aff000000" + ledColors + "ca"),
    ("接続設定 0103", 0x0103, hex("000c000c00000190"), "4162000f0103000c000c00000190a0"),
    ("開始(シンプル 58033)", 0x1000, [0x02, 0x08, 0x00, 0x00] + LPCodec.be32(58033), "4162000f1000020800000000e2b1a0"),
    ("開始(Design 110803)", 0x1000, [0x02, 0x08, 0x01, 0x00] + LPCodec.be32(110803), "4162000f1000020801000001b0d3ae"),
    ("終わり 1002", 0x1002, [], "41620007100243"),
    ("印刷 1080", 0x1080, [], "416200071080c5"),
]
for (name, op, payload, expected) in golden {
    let built = hexOf(LPCodec.build(op: op, payload: payload))
    check(built == expected, "\(name): 記録と同じ枠(\(built.count / 2) バイト)")
}
// 画像データの枠: 長さ 0x038F=911, 見出し 41 62 03 8f 10 01, 先頭に番号
do {
    var chunk = [UInt8](repeating: 0x5A, count: 900)
    chunk[0] = 0xFF
    let f = LPCodec.build(op: LPOp.printData, payload: LPCodec.be32(0x40) + chunk)
    check(f.count == 911 && hexOf(Array(f[0..<10])) == "4162038f10010000" + "0040", "画像データの枠の見出し・長さ・番号が記録と同じ形(911バイト)")
    var sum = 0
    for b in f { sum += Int(b) }
    check(sum & 255 == 255, "画像データの枠のチェックが合う")
    let parts = LPCodec.split(f, size: 244)
    check(parts.map { $0.count } == [244, 244, 244, 179], "911バイトの枠を 244 バイトずつに分けると 244,244,244,179(記録と同じ)")
    check(Array(parts.joined()) == f, "分けた断片をつなぐと元の枠に戻る")
}

section("2) 届いた返事の読み方")
do {
    // 記録の返事(本物)
    var p = LPStreamParser()
    let f = p.feed(hex("6142000c10000000000384b9"))
    check(f.count == 1 && f[0].op == 0x1000 && hexOf(f[0].payload) == "0000000384", "開始の返事 00 00000384(=900)を読めた")
    let st = LinkPlusClient.parseStatus(hex("00023400000c00000000"))
    check(st?.photosLeft == 4 && st?.charging == false && hexOf(st?.tail ?? []) == "00000c00000000", "状態の返事 34 → フィルム残り 4 枚")
    let st2 = LinkPlusClient.parseStatus(hex("000235127f0c00000000"))
    check(st2?.photosLeft == 5 && hexOf(st2?.tail ?? []) == "127f0c00000000", "状態の返事(印刷中)を読めた")
}
do {
    // 切れ切れ・まとまって届く・ごみ・チェック違い
    let a = hexOf(LPCodec.build(op: 0x1001, payload: hex("0000000100"), header: LPCodec.fromPrinter))
    let b = hexOf(LPCodec.build(op: 0x1002, payload: hex("00"), header: LPCodec.fromPrinter))
    var bad = LPCodec.build(op: 0x1080, payload: hex("0010"), header: LPCodec.fromPrinter)
    bad[bad.count - 1] = bad[bad.count - 1] &+ 1
    let stream = hex("deadbeef61") + hex(a) + bad + hex(b) + hex(a)
    for size in [1, 2, 3, 5, 7, 20, 1000] {
        var p = LPStreamParser()
        var got: [LPFrame] = []
        for part in LPCodec.split(stream, size: size) { got.append(contentsOf: p.feed(part)) }
        check(got.count == 3 && got[0].op == 0x1001 && got[1].op == 0x1002 && got[2].op == 0x1001 && p.badChecksum == 1,
              "\(size)バイトずつ届いても(ごみ・チェック違い入りで)3枠を正しく読めた")
    }
}

// MARK: にせのプリンター

final class FakePrinter: LPTransport {
    var onReceive: (([UInt8]) -> Void)?
    var onDisconnect: ((String) -> Void)?

    // 設定
    var filmLeft = 6
    var chunkSize = 900
    var dropAckAtIndex: Int?
    var errorAtIndex: Int?
    var disconnectAtIndex: Int?
    var rejectStart = false
    var notifySize = 20
    var printStatusPolls = 3
    var neverFinish = false

    // 記録
    private(set) var received: [LPFrame] = []
    private(set) var image: [UInt8] = []
    private(set) var declaredSize = 0
    private(set) var designFlag = 255
    private(set) var startPayload: [UInt8] = []
    private(set) var indexErrors = 0
    private(set) var chunkLengths = Set<Int>()
    private(set) var gotPrint = false
    private(set) var padIsZero = true
    private(set) var parserBad = 0

    private var parser = LPStreamParser(header: LPCodec.toPrinter)
    private var expectedIndex = 0
    private var state = 0   // 0=待機 1=画像を受け取った 2=印刷中
    private var printPolls = 0
    private let queue = DispatchQueue(label: "fakeprinter")

    func send(_ frame: [UInt8]) {
        queue.async { [self] in
            // 実機と同じく、断片に分けて届く
            for part in LPCodec.split(frame, size: 244) {
                for f in parser.feed(part) {
                    received.append(f)
                    respond(f)
                }
            }
            parserBad = parser.badChecksum
        }
    }

    func drain() { queue.sync {} }

    func ops() -> [UInt16] { drain(); return received.map { $0.op } }
    func count(_ op: UInt16) -> Int { drain(); return received.filter { $0.op == op }.count }
    func first(_ op: UInt16) -> LPFrame? { drain(); return received.first { $0.op == op } }

    private func reply(_ op: UInt16, _ payload: [UInt8]) {
        let bytes = LPCodec.build(op: op, payload: payload, header: LPCodec.fromPrinter)
        for part in LPCodec.split(bytes, size: notifySize) { onReceive?(part) }
    }

    private func statusPayload() -> [UInt8] {
        var film = filmLeft
        var tail: [UInt8]
        switch state {
        case 1:
            tail = [0x00, 0x00, 0x10, 0, 0, 0, 0]
        case 2:
            printPolls += 1
            if neverFinish || printPolls <= printStatusPolls {
                tail = [0x12, 0x7f, 0x10, 0, 0, 0, 0]
            } else if printPolls <= printStatusPolls + 2 {
                tail = [0x12, 0x7f, 0x0c, 0, 0, 0, 0]
            } else {
                filmLeft -= 1
                film = filmLeft
                state = 0
                tail = [0x00, 0x00, 0x0c, 0, 0, 0, 0]
            }
        default:
            tail = [0x00, 0x00, 0x0c, 0, 0, 0, 0]
        }
        return [0x00, 0x02, UInt8(film & 15)] + tail
    }

    private func respond(_ f: LPFrame) {
        let p = f.payload
        switch f.op {
        case LPOp.versionInfo:
            reply(f.op, hex("000100020000000000"))
        case LPOp.deviceInfo:
            switch p.first ?? 0 {
            case 1: reply(f.op, [0x00, 0x01, 0x05] + Array("FI046".utf8))
            case 2: reply(f.op, [0x00, 0x02, 0x0a] + Array("A000000000".utf8))
            default: reply(f.op, [0x00, 0x03, 0x04] + Array("0000".utf8))
            }
        case LPOp.functionInfo:
            switch p.first ?? 0 {
            case 0: reply(f.op, hex("000002580320024b0004b00001000000"))
            case 1: reply(f.op, hex("000103640010"))
            case 2: reply(f.op, statusPayload())
            default: reply(f.op, hex("00030000000400000001"))
            }
        case LPOp.extra:
            reply(f.op, p.first == 0 ? hex("0000c5c0010500000000") : hex("0001000000050100010001000000"))
        case LPOp.unknown3002:
            reply(f.op, hex("0003"))
        case LPOp.led:
            reply(f.op, [0x00])
        case LPOp.bleSetup:
            reply(f.op, [0x00])
        case LPOp.printStart:
            startPayload = p
            if rejectStart { reply(f.op, [0x01, 0, 0, 0, 0]); return }
            designFlag = p.count > 2 ? Int(p[2]) : -1
            declaredSize = LPCodec.readBE32(p, at: 4) ?? 0
            image = []
            expectedIndex = 0
            reply(f.op, [0x00] + LPCodec.be32(chunkSize))
        case LPOp.printData:
            guard p.count >= 4, let idx = LPCodec.readBE32(p, at: 0) else { return }
            if idx != expectedIndex { indexErrors += 1 }
            if idx == disconnectAtIndex { onDisconnect?("にせのプリンターが切れました"); return }
            if idx == dropAckAtIndex { return }
            if idx == errorAtIndex { reply(f.op, [0x01] + LPCodec.be32(idx)); return }
            chunkLengths.insert(p.count - 4)
            image.append(contentsOf: p[4...])
            expectedIndex += 1
            reply(f.op, [0x00] + LPCodec.be32(idx))
        case LPOp.printEnd:
            if image.count >= declaredSize {
                padIsZero = image[declaredSize...].allSatisfy { $0 == 0 }
                image = Array(image[0..<declaredSize])
            }
            state = 1
            reply(f.op, [0x00])
        case LPOp.printNow:
            gotPrint = true
            if state == 1 { state = 2; printPolls = 0 }
            reply(f.op, [0x00, 0x10])
        default:
            break
        }
    }
}

final class LogBox {
    private let lock = NSLock()
    private(set) var lines: [String] = []
    func add(_ s: String) { lock.lock(); lines.append(s); lock.unlock() }
    func contains(_ s: String) -> Bool { lock.lock(); defer { lock.unlock() }; return lines.contains { $0.contains(s) } }
}

func makeClient(_ fake: FakePrinter, preamble: Bool = false, chunkTimeout: TimeInterval = 3) -> (LinkPlusClient, LogBox) {
    let log = LogBox()
    var o = LinkPlusClient.Options()
    o.replyTimeout = 3
    o.startTimeout = 3
    o.chunkTimeout = chunkTimeout
    o.endTimeout = 3
    o.finishTimeout = 10
    o.pollInterval = 0.02
    o.sendPreamble = preamble
    return (LinkPlusClient(transport: fake, options: o) { log.add($0) }, log)
}

func expectError(_ what: String, _ kind: String, _ body: () throws -> Void) {
    do {
        try body()
        check(false, "\(what): エラーになるはずが、ならなかった")
    } catch let e as LPError {
        let k: String
        switch e {
        case .timeout: k = "timeout"
        case .printer: k = "printer"
        case .disconnected: k = "disconnected"
        case .refused: k = "refused"
        }
        check(k == kind, "\(what): \(kind) のエラーになった(実際: \(k) / \(e))")
    } catch {
        check(false, "\(what): 想定外のエラー \(error)")
    }
}

// 画像づくり(会話のテストでも使うので、先に作る)
section("3) 画像づくり")
let chart = PrintImage.makeTestChart()
check(chart.count > 10_000, "内蔵のテスト画像ができた(\(chart.count) バイト)")
let chartInfo = PrintImage.parseJPEG([UInt8](chart))
check(chartInfo?.width == 1600 && chartInfo?.height == 1200, "内蔵のテスト画像は 1600×1200")
save("chart.jpg", chart)

// ImageIO が、画質ごとに 4:2:0 / 4:4:4 のどちらで書くかを記録に残す(調べるため)
if let cg = PrintImage.decode(chart, maxPixel: 2400) {
    var rows: [String] = []
    for q in [0.5, 0.7, 0.8, 0.9, 0.95, 1.0] {
        let d = NSMutableData()
        if let dest = CGImageDestinationCreateWithData(d, "public.jpeg" as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: q] as CFDictionary)
            CGImageDestinationFinalize(dest)
            let info = PrintImage.parseJPEG([UInt8](d as Data))
            let comps = (info?.components ?? []).map { "\($0.h)x\($0.v)" }.joined(separator: "/")
            rows.append("q\(q)=\(d.length)B[\(comps)]\(info?.hasICC == true ? "+ICC" : "")")
        }
    }
    print("  (参考) ImageIO の素の出力: " + rows.joined(separator: "  "))
}

let chartPortrait = PrintImage.makeTestChart(portrait: true)
let chartPortraitInfo = PrintImage.parseJPEG([UInt8](chartPortrait))
check(chartPortraitInfo?.width == 1200 && chartPortraitInfo?.height == 1600, "縦長のテスト画像は 1200×1600")
save("chart_portrait.jpg", chartPortrait)

let simpleP = try PrintImage.prepare(source: chart, mode: .simple)
let designP = try PrintImage.prepare(source: chart, mode: .design)
print("  シンプル: " + simpleP.note)
print("  Design  : " + designP.note)
save("simple_prepared.jpg", simpleP.jpeg)
save("design_prepared.jpg", designP.jpeg)
for (label, prep, mode) in [("シンプル", simpleP, PrintMode.simple), ("Design Print", designP, PrintMode.design)] {
    let bytes = [UInt8](prep.jpeg)
    let info = PrintImage.parseJPEG(bytes)
    check(info?.width == mode.width && info?.height == mode.height, "\(label): 大きさ \(mode.width)×\(mode.height)(実際 \(info?.width ?? 0)×\(info?.height ?? 0))")
    check(info?.isBaseline == true && info?.isProgressive == false, "\(label): 標準(ベースライン)の JPEG")
    check(info?.is420 == true, "\(label): 4:2:0")
    check(info?.hasICC == false && !(info?.markers.contains(0xE1) ?? true), "\(label): 色情報・撮影情報(ICC・EXIF)が入っていない")
    check(bytes.count <= mode.sizeCap, "\(label): \(bytes.count) バイト ≤ 上限 \(mode.sizeCap)")
    check(bytes.first == 0xFF && bytes[1] == 0xD8 && bytes[bytes.count - 2] == 0xFF && bytes.last == 0xD9, "\(label): 先頭が FFD8・末尾が FFD9")
}

// 向き: 4隅の色で確かめる
func quadrantJPEG(w: Int, h: Int, orientation: Int?) -> Data {
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: PrintImage.srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    func fill(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ x: Int, _ y: Int) {
        ctx.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
        ctx.fill(CGRect(x: x, y: y, width: w / 2, height: h / 2))
    }
    fill(1, 0, 0, 0, h / 2)        // 左上 赤
    fill(0, 0.8, 0, w / 2, h / 2)  // 右上 緑
    fill(0, 0, 1, 0, 0)            // 左下 青
    fill(1, 1, 0, w / 2, 0)        // 右下 黄
    let img = ctx.makeImage()!
    let d = NSMutableData()
    let dest = CGImageDestinationCreateWithData(d, "public.jpeg" as CFString, 1, nil)!
    var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.95]
    if let o = orientation { props[kCGImagePropertyOrientation] = o }
    CGImageDestinationAddImage(dest, img, props as CFDictionary)
    CGImageDestinationFinalize(dest)
    return d as Data
}

func cornerColors(_ jpeg: Data, inset: Double = 1.0 / 12) -> [String]? {
    guard let src = CGImageSourceCreateWithData(jpeg as CFData, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
    let w = img.width
    let h = img.height
    var buf = [UInt8](repeating: 0, count: w * h * 4)
    let ok: Bool = buf.withUnsafeMutableBytes { raw in
        guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: PrintImage.srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return true
    }
    guard ok else { return nil }
    func classify(_ x: Int, _ y: Int) -> String {
        let i = (y * w + x) * 4
        let r = Int(buf[i]), g = Int(buf[i + 1]), b = Int(buf[i + 2])
        let refs: [(String, Int, Int, Int)] = [("赤", 240, 30, 30), ("緑", 20, 190, 40), ("青", 30, 50, 240), ("黄", 250, 230, 10)]
        var best = ("?", Int.max)
        for (n, rr, gg, bb) in refs {
            let dist = (r - rr) * (r - rr) + (g - gg) * (g - gg) + (b - bb) * (b - bb)
            if dist < best.1 { best = (n, dist) }
        }
        return best.0
    }
    let mx = Int(Double(w) * inset)
    let my = Int(Double(h) * inset)
    // 順番: 左上, 右上, 左下, 右下(画面で見たとおり)
    return [classify(mx, my), classify(w - 1 - mx, my), classify(mx, h - 1 - my), classify(w - 1 - mx, h - 1 - my)]
}

do {
    let landscape = quadrantJPEG(w: 1500, h: 1000, orientation: nil)
    let exif6 = quadrantJPEG(w: 1500, h: 1000, orientation: 6)
    let portrait = quadrantJPEG(w: 1000, h: 1500, orientation: nil)
    let rotated = ["青", "赤", "黄", "緑"]   // 左上, 右上, 左下, 右下: 元の 左下→左上, 左上→右上, 右下→左下, 元の 右上→右下
    let upright = ["赤", "緑", "青", "黄"]
    if let p = try? PrintImage.prepare(source: landscape, mode: .simple) {
        let c = cornerColors(p.jpeg)
        check(c == rotated, "横長の写真は右に90度回る(出力の4隅 \(c ?? []) = 期待 \(rotated))")
        check(PrintImage.parseJPEG([UInt8](p.jpeg))?.width == 600 && PrintImage.parseJPEG([UInt8](p.jpeg))?.height == 800, "横長 → 600×800")
    } else { check(false, "横長の写真の変換に失敗") }
    if let p = try? PrintImage.prepare(source: landscape, mode: .design) {
        let c = cornerColors(p.jpeg)
        check(c == rotated, "Design Print でも同じ向きに回る(出力の4隅 \(c ?? []))")
        check(PrintImage.parseJPEG([UInt8](p.jpeg))?.height == 1600, "横長 → 600×1600")
    } else { check(false, "Design Print の変換に失敗") }
    if let p = try? PrintImage.prepare(source: exif6, mode: .simple) {
        let c = cornerColors(p.jpeg)
        check(c == rotated, "向き情報(EXIF 6=右に90度)つきの写真も、見た目のとおりに扱う(出力の4隅 \(c ?? []))")
    } else { check(false, "EXIF つきの写真の変換に失敗") }
    if let p = try? PrintImage.prepare(source: portrait, mode: .simple) {
        let c = cornerColors(p.jpeg)
        check(c == upright, "縦長の写真は回さない(出力の4隅 \(c ?? []))")
        save("portrait_prepared.jpg", p.jpeg)
    } else { check(false, "縦長の写真の変換に失敗") }
    if let p = try? PrintImage.prepare(source: landscape, mode: .simple) { save("quadrants_prepared.jpg", p.jpeg) }
    // 実際に印刷に使う内蔵のテスト画像でも、4隅の色で向きを確かめる
    if let p = try? PrintImage.prepare(source: chart, mode: .simple) {
        let c = cornerColors(p.jpeg, inset: 0.04)
        check(c == rotated, "横長のテスト画像(シンプル)の4隅: 左上=青・右上=赤・左下=黄・右下=緑(実際 \(c ?? []))")
    }
    if let p = try? PrintImage.prepare(source: chart, mode: .design) {
        let c = cornerColors(p.jpeg, inset: 0.04)
        check(c == rotated, "横長のテスト画像(Design Print)の4隅も同じ(実際 \(c ?? []))")
    }
    for mode in [PrintMode.simple, PrintMode.design] {
        if let p = try? PrintImage.prepare(source: chartPortrait, mode: mode) {
            let c = cornerColors(p.jpeg, inset: 0.04)
            check(c == upright, "縦長のテスト画像(\(mode.label))は回さない: 左上=赤・右上=緑・左下=青・右下=黄(実際 \(c ?? []))")
            check(p.jpeg.count <= mode.sizeCap, "縦長のテスト画像(\(mode.label)): \(p.jpeg.count) バイト ≤ \(mode.sizeCap)")
            if mode == .simple { save("portrait_chart_simple.jpg", p.jpeg) } else { save("portrait_chart_design.jpg", p.jpeg) }
        } else { check(false, "縦長のテスト画像の変換に失敗(\(mode.label))") }
    }
    check((try? PrintImage.prepare(source: Data([1, 2, 3]), mode: .simple)) == nil, "画像でないデータは断る")
}

// 細かい模様の画像でも、上限に収まるか(または、収まらないと正直に断るか)
func randomPhoto(w: Int, h: Int, cell: Int, smooth: Bool) -> Data {
    let cw = w / cell, chh = h / cell
    let small = CGContext(data: nil, width: cw, height: chh, bitsPerComponent: 8, bytesPerRow: 0,
                          space: PrintImage.srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    var seed: UInt64 = 12345
    func rnd() -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return CGFloat((seed >> 33) & 0xFFFF) / 65535 }
    for y in 0..<chh {
        for x in 0..<cw {
            small.setFillColor(CGColor(red: rnd(), green: rnd(), blue: rnd(), alpha: 1))
            small.fill(CGRect(x: x, y: y, width: 1, height: 1))
        }
    }
    let big = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: PrintImage.srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    big.interpolationQuality = smooth ? .high : .none
    big.draw(small.makeImage()!, in: CGRect(x: 0, y: 0, width: w, height: h))
    let d = NSMutableData()
    let dest = CGImageDestinationCreateWithData(d, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, big.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
    CGImageDestinationFinalize(dest)
    return d as Data
}
for (name, cell, smooth) in [("やわらかい細かい模様(葉っぱ程度)", 12, true), ("ごく細かい模様", 4, true), ("ホワイトノイズ(最悪の場合)", 1, false)] {
    let src = randomPhoto(w: 3000, h: 2000, cell: cell, smooth: smooth)
    for mode in [PrintMode.simple, PrintMode.design] {
        do {
            let p = try PrintImage.prepare(source: src, mode: mode)
            check(p.jpeg.count <= mode.sizeCap, "\(name)(元 \(src.count / 1000) KB)→ \(mode.label): \(p.jpeg.count) バイト、画質 \(String(format: "%.2f", p.quality)) で上限以内 [\(p.note.hasSuffix("ぼかしました)") ? "ぼかした" : "そのまま")]")
        } catch PrintImageError.tooLarge(let n) {
            check(false, "\(name)→ \(mode.label): ぼかしても上限に収まらなかった(最小 \(n) バイト)")
        } catch {
            check(false, "\(name)→ \(mode.label): 失敗 \(error)")
        }
    }
}

// MARK: 会話

section("4) にせのプリンターとの会話(フィルムは使わない)")

// ---------------------------------------------------------------------------
section("色の補正(テスト12): 補正なし・弱・中・強と、4つ並べて見比べるシート")

/// 画像の (x, y) の色。(0, 0) は左上
func pixelAt(_ img: CGImage, _ x: Int, _ y: Int) -> (Int, Int, Int) {
    var px = [UInt8](repeating: 0, count: 4)
    px.withUnsafeMutableBytes { buf in
        let c = CGContext(data: buf.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                          space: PrintImage.srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.interpolationQuality = .none
        c.draw(img, in: CGRect(x: -x, y: -(img.height - 1 - y), width: img.width, height: img.height))
    }
    return (Int(px[0]), Int(px[1]), Int(px[2]))
}

/// 写真のような、なめらかな色の変化の絵。中央に真っ白の四角を置く(補正の効き方を調べるため)
func makeGradientPhoto(w: Int, h: Int) -> CGImage {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                      space: PrintImage.srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let grad = CGGradient(colorsSpace: PrintImage.srgb,
                          colors: [CGColor(red: 0.10, green: 0.30, blue: 0.55, alpha: 1),
                                   CGColor(red: 0.85, green: 0.70, blue: 0.30, alpha: 1)] as CFArray,
                          locations: [0, 1])!
    c.drawLinearGradient(grad, start: .zero, end: CGPoint(x: w, y: h), options: [])
    c.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    c.fill(CGRect(x: w * 3 / 8, y: h * 3 / 8, width: w / 4, height: h / 4))
    return c.makeImage()!
}

/// JPEG の平均の明るさ(0〜255)
func meanBrightness(_ jpeg: Data) -> Double {
    guard let img = PrintImage.decode(jpeg, maxPixel: 4000) else { return -1 }
    var px = [UInt8](repeating: 0, count: 64 * 64 * 4)
    px.withUnsafeMutableBytes { buf in
        let c = CGContext(data: buf.baseAddress, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
                          space: PrintImage.srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.interpolationQuality = .high
        c.draw(img, in: CGRect(x: 0, y: 0, width: 64, height: 64))
    }
    var sum = 0.0
    for i in 0..<(64 * 64) { sum += (Double(px[i * 4]) + Double(px[i * 4 + 1]) + Double(px[i * 4 + 2])) / 3.0 }
    return sum / Double(64 * 64)
}

// 1) 明るいほうを縮める曲線
for kind in [PrintCorrection.weak, .medium, .strong] {
    let p = kind.params
    let lut = PrintColor.toneCurve(p)
    var monotone = true
    for i in 1..<256 where lut[i] < lut[i - 1] - 1e-12 { monotone = false }
    check(monotone, "「\(kind.label)」の明るさの曲線は、明るくなるほど下がらない")
    check(abs(lut[0]) < 1e-9, "「\(kind.label)」: 真っ黒は真っ黒のまま")
    check(abs(lut[255] - p.white) < 1e-9, "「\(kind.label)」: 真っ白は \(p.white) まで下がる")
    let kneeIdx = Int(p.knee * 255.0)
    check(abs(lut[kneeIdx - 5] - Double(kneeIdx - 5) / 255.0) < 1e-9, "「\(kind.label)」: 縮め始める位置より暗い所は変わらない")
}
check(PrintColor.toneCurve(.identity).enumerated().allSatisfy { abs($0.element - Double($0.offset) / 255.0) < 1e-12 }, "補正なしの曲線は、何も変えない")

// 2) 1画素ずつの確認
func correct(_ p: ColorParams, _ r: UInt8, _ g: UInt8, _ b: UInt8) -> (Int, Int, Int) {
    var px: [UInt8] = [r, g, b, 255]
    px.withUnsafeMutableBufferPointer { buf in
        PrintColor.apply(p, rgbx: buf.baseAddress!, width: 1, height: 1, bytesPerRow: 4)
    }
    return (Int(px[0]), Int(px[1]), Int(px[2]))
}
let strongP = PrintCorrection.strong.params
check(correct(.identity, 12, 200, 99) == (12, 200, 99), "補正なし: 色は1つも変わらない")
check(correct(strongP, 0, 0, 0) == (0, 0, 0), "強: 真っ黒は真っ黒のまま")
let whiteStrong = correct(strongP, 255, 255, 255)
check(abs(whiteStrong.0 - 194) <= 1 && whiteStrong.0 == whiteStrong.2 && whiteStrong.1 >= whiteStrong.0 && whiteStrong.1 - whiteStrong.0 <= 8,
      "強: 真っ白は約194に下がる(緑だけ少し高い・差は8以内): 実際 \(whiteStrong)")
let satOnly = ColorParams(knee: 1.0, white: 1.0, saturation: 1.5, greenLift: 0)
check(correct(satOnly, 100, 100, 100) == (100, 100, 100), "色の濃さだけ上げても、灰色は灰色のまま")
let before = (200, 100, 50)
let after = correct(satOnly, 200, 100, 50)
check((after.0 - after.2) > (before.0 - before.2), "色の濃さを上げると、色の差が広がる: \(before) → \(after)")
check(correct(satOnly, 255, 0, 0).0 == 255 && correct(satOnly, 255, 0, 0).1 == 0, "濃くしても、255 をこえず 0 を下回らない")
let midGrey = correct(strongP, 128, 128, 128)
check(midGrey.1 > midGrey.0 && midGrey.1 - midGrey.0 <= 12, "強: 中くらいの灰色は、緑が少しだけ高くなる: \(midGrey)")

// 3) 写真のような絵に、弱・中・強をかけて、印刷用の画像をつくる
let photoCG = makeGradientPhoto(w: 1600, h: 1200)
let photoJPEG = PrintImage.encodeBaseline420(photoCG, quality: 0.95)!
var brightness: [Double] = []
for kind in [PrintCorrection.none, .weak, .medium, .strong] {
    for mode in [PrintMode.simple, .design] {
        if let prep = try? PrintImage.prepare(source: photoJPEG, mode: mode, correction: kind) {
            let info = PrintImage.parseJPEG([UInt8](prep.jpeg))
            check(info?.width == mode.width && info?.height == mode.height && info?.isBaseline == true && info?.is420 == true
                  && prep.jpeg.count <= mode.sizeCap,
                  "「\(kind.label)」\(mode.label): 大きさ・標準 JPEG・4:2:0・上限内(\(prep.jpeg.count) バイト)")
            if mode == .design { brightness.append(meanBrightness(prep.jpeg)) }
        } else {
            check(false, "「\(kind.label)」\(mode.label): 画像がつくれない")
        }
    }
}
check(brightness.count == 4 && brightness[0] >= brightness[1] - 0.3 && brightness[1] >= brightness[2] - 0.3
      && brightness[2] >= brightness[3] - 0.3 && brightness[0] - brightness[3] >= 3,
      "強さが増すほど、全体は少し暗くなる(補正なし ≥ 弱 ≥ 中 ≥ 強): " + brightness.map { String(format: "%.1f", $0) }.joined(separator: " → "))
if let none1 = try? PrintImage.prepare(source: photoJPEG, mode: .design),
   let none2 = try? PrintImage.prepare(source: photoJPEG, mode: .design, correction: .none) {
    check(none1.jpeg == none2.jpeg, "補正の指定をしないときは、補正なしと完全に同じ画像")
}
if let weak = try? PrintImage.prepare(source: photoJPEG, mode: .design, correction: .weak) { save("corr_weak_design.jpg", weak.jpeg) }
if let strong = try? PrintImage.prepare(source: photoJPEG, mode: .design, correction: .strong) { save("corr_strong_design.jpg", strong.jpeg) }

// 4) 見比べシート(横長): 左上 A・右上 B・左下 C・右下 D に、補正なし・弱・中・強
if let sheet = PrintColor.makeCompareSheet(from: photoCG) {
    check(sheet.width == 1600 && sheet.height == 1200, "見比べシート(横長)は 1600×1200(実際 \(sheet.width)×\(sheet.height))")
    let expectedWhite = [255.0, 255.0 * 0.92, 255.0 * 0.84, 255.0 * 0.76]
    let centres = [(400, 300), (1200, 300), (400, 900), (1200, 900)]
    for (i, kind) in PrintCorrection.sheetCells.enumerated() {
        let px = pixelAt(sheet, centres[i].0, centres[i].1)
        check(abs(Double(px.0) - expectedWhite[i]) <= 2, "コマ \(kind.letter)(\(kind.label)): 真っ白の四角の赤が約 \(Int(expectedWhite[i]))(実際 \(px.0))")
    }
    // 文字・枠・すき間がない: コマの境目や四隅が、真っ白になっていない
    let seams = [(0, 0), (799, 300), (800, 300), (400, 599), (400, 600), (799, 899), (800, 899), (1599, 1199), (0, 1199), (1599, 0)]
    for (x, y) in seams {
        let px = pixelAt(sheet, x, y)
        check(!(px.0 > 250 && px.1 > 250 && px.2 > 250), "見比べシート: (\(x), \(y)) に白いすき間や枠がない(実際 \(px))")
    }
    // 各コマの左上の隅(印を付けていたあたり)は、写真のまま(黒い丸がない)
    for (i, kind) in PrintCorrection.sheetCells.enumerated() {
        let col = i % 2, row = i / 2
        let px = pixelAt(sheet, col * 800 + 40, row * 600 + 72)
        check(px.2 > 40 || px.0 > 60, "コマ \(kind.label): 左上に文字や印がない(実際 \(px))")
    }
    if let jpeg = PrintImage.encodeBaseline420(sheet, quality: 0.9) { save("sheet_photo_view.jpg", jpeg) }
} else {
    check(false, "見比べシート(横長)がつくれない")
}

// 5) 見比べシートを、印刷用の画像にする(シンプル・Design Print)
for mode in [PrintMode.simple, .design] {
    if let prep = try? PrintImage.prepare(source: photoJPEG, mode: mode, correction: .sheet) {
        let info = PrintImage.parseJPEG([UInt8](prep.jpeg))
        check(info?.width == mode.width && info?.height == mode.height && info?.isBaseline == true && info?.is420 == true
              && prep.jpeg.count <= mode.sizeCap && prep.note.contains("見比べシート"),
              "見比べシート \(mode.label): 大きさ・標準 JPEG・4:2:0・上限内(\(prep.jpeg.count) バイト)")
        save("sheet_photo_\(mode == .simple ? "simple" : "design").jpg", prep.jpeg)
    } else {
        check(false, "見比べシート \(mode.label): 画像がつくれない")
    }
}
if let prep = try? PrintImage.prepare(source: chart, mode: .design, correction: .sheet) { save("sheet_chart_design.jpg", prep.jpeg) }

// 6) 縦長の写真でも、見比べシートは縦長(1200×1600)になる
let portraitCG = makeGradientPhoto(w: 1200, h: 1600)
if let sheetP = PrintColor.makeCompareSheet(from: portraitCG) {
    check(sheetP.width == 1200 && sheetP.height == 1600, "見比べシート(縦長)は 1200×1600(実際 \(sheetP.width)×\(sheetP.height))")
} else {
    check(false, "見比べシート(縦長)がつくれない")
}
if let portraitJPEG = PrintImage.encodeBaseline420(portraitCG, quality: 0.95),
   let prep = try? PrintImage.prepare(source: portraitJPEG, mode: .design, correction: .sheet) {
    let info = PrintImage.parseJPEG([UInt8](prep.jpeg))
    check(info?.width == 600 && info?.height == 1600 && prep.jpeg.count <= PrintMode.design.sizeCap, "見比べシート(縦長)を Design Print 用にできる(\(prep.jpeg.count) バイト)")
}
check((try? PrintImage.prepare(source: Data([1, 2, 3]), mode: .design, correction: .sheet)) == nil, "画像でないデータは、見比べシートでも断る")

let simpleBytes = [UInt8](simpleP.jpeg)
let designBytes = [UInt8](designP.jpeg)

do {
    let fake = FakePrinter()
    let (client, log) = makeClient(fake)
    let r = try client.run(.infoOnly)
    check(r.info.model == "FI046" && r.info.photosLeft == 6, "情報の読み取り: 機種 \(r.info.model)・フィルム残り \(r.info.photosLeft) 枚")
    check(r.info.imageWidth == 600 && r.info.imageHeight == 800, "情報の読み取り: 画像の大きさ \(r.info.imageWidth)×\(r.info.imageHeight)")
    check(r.info.batteryPercent == 100 && r.info.printCount == 4 && r.info.version == "0000", "情報の読み取り: 電池 \(r.info.batteryPercent)%・印刷回数 \(r.info.printCount)")
    check(fake.count(LPOp.printStart) == 0 && fake.count(LPOp.printNow) == 0, "情報だけのときは、画像も印刷の命令も送らない")
    _ = log
}

for (label, bytes, design, flag) in [("シンプル", simpleBytes, false, 0), ("Design Print", designBytes, true, 1)] {
    let fake = FakePrinter()
    let (client, log) = makeClient(fake)
    do {
        let r = try client.run(.sendOnly(jpeg: bytes, design: design))
        let ops = fake.ops()
        let expectedChunks = (bytes.count + 899) / 900
        check(fake.count(LPOp.printNow) == 0 && !fake.gotPrint, "\(label) 送るだけ: 印刷の実行(0x1080)を送っていない")
        check(fake.count(LPOp.printData) == expectedChunks && r.chunksSent == expectedChunks, "\(label) 送るだけ: 画像データ \(expectedChunks) 個を送った")
        check(fake.image == bytes, "\(label) 送るだけ: プリンターが組み立てた画像が、送った JPEG と1バイトも違わない(\(bytes.count) バイト)")
        check(fake.padIsZero && fake.indexErrors == 0, "\(label) 送るだけ: 最後の余りは 0 で埋め、番号は 0 から順番どおり")
        check(fake.designFlag == flag && fake.declaredSize == bytes.count, "\(label) 送るだけ: 開始命令の種類=\(flag)・大きさ=\(bytes.count)")
        check(fake.startPayload.count == 8 && Array(fake.startPayload[0..<2]) == [0x02, 0x08], "\(label) 送るだけ: 開始命令の先頭は 02 08")
        let head = Array(ops.prefix(10))
        check(head == [0x0000, 0x0001, 0x0001, 0x0001, 0x0002, 0x0002, 0x0002, 0x0002, 0x0103, 0x1000], "\(label) 送るだけ: 命令の順番が記録と同じ(情報→接続設定→開始)")
        check(ops.suffix(2) == [0x1002, 0x0002], "\(label) 送るだけ: 最後は 終わり(0x1002)→状態の確認")
        check(r.filmBefore == 6 && r.filmAfter == 6 && r.statusTails.first == "00001000000000", "\(label) 送るだけ: フィルム 6 枚のまま、受け取り後の状態は 00 00 10")
        check(!r.finishedPrinting && !r.sentPrintCommand, "\(label) 送るだけ: 印刷していない")
        check(log.contains("印刷の実行は送っていません") || r.summary.contains("印刷の実行は送っていません"), "\(label) 送るだけ: 結果の文に「印刷の実行は送っていません」と出る")
    } catch {
        check(false, "\(label) 送るだけ: 失敗 \(error)")
    }
}

for (label, bytes, design, flag) in [("シンプル", simpleBytes, false, 0), ("Design Print", designBytes, true, 1)] {
    let fake = FakePrinter()
    let (client, _) = makeClient(fake)
    do {
        let r = try client.run(.print(jpeg: bytes, design: design))
        let ops = fake.ops()
        check(fake.count(LPOp.printNow) == 1, "\(label) 印刷: 印刷の実行(0x1080)を1回だけ送った")
        check(fake.image == bytes && fake.designFlag == flag, "\(label) 印刷: 画像は一致・種類=\(flag)")
        check(r.finishedPrinting && r.filmBefore == 6 && r.filmAfter == 5, "\(label) 印刷: フィルム 6 → 5 を確認して終わった(\(r.summary))")
        check(r.statusTails.contains("127f1000000000") && r.statusTails.contains("127f0c00000000"), "\(label) 印刷: 印刷中の状態(12 7f 10 → 12 7f 0c)を見た")
        if let i = ops.firstIndex(of: 0x1080), let e = ops.firstIndex(of: 0x1002) {
            check(e < i, "\(label) 印刷: 終わり(0x1002)のあとに印刷の実行(0x1080)")
        } else { check(false, "\(label) 印刷: 命令の順番が確認できない") }
    } catch {
        check(false, "\(label) 印刷: 失敗 \(error)")
    }
}

do {   // 印刷が終わったか確認できない場合
    let fake = FakePrinter()
    fake.neverFinish = true
    let (client, _) = makeClient(fake)
    client.options.finishTimeout = 0.5
    let r = try client.run(.print(jpeg: simpleBytes, design: false))
    check(r.sentPrintCommand && !r.finishedPrinting && r.summary.contains("確認できませんでした"), "終わりを確認できないときは、正直に「確認できませんでした」と言う")
}

do {   // 前準備(予備)
    let fake = FakePrinter()
    let (client, _) = makeClient(fake, preamble: true)
    _ = try client.run(.sendOnly(jpeg: simpleBytes, design: false))
    let ops = fake.ops()
    check(ops.contains(0x3010) && ops.contains(0x3002) && ops.contains(0x3003), "前準備をオンにすると 0x3010・0x3002・0x3003 も送る")
    if let led = fake.first(LPOp.led) {
        check(hexOf(led.payload) == "001e0aff000000" + ledColors, "前準備の 0x3003 の中身が記録と同じ")
    } else { check(false, "0x3003 が届いていない") }
    check((ops.firstIndex(of: 0x3003) ?? 999) < (ops.firstIndex(of: 0x0103) ?? 0), "前準備は接続設定(0x0103)より前")
}

do {   // 通知が1バイトずつ届いても動く
    let fake = FakePrinter()
    fake.notifySize = 1
    let (client, _) = makeClient(fake)
    let r = try client.run(.print(jpeg: simpleBytes, design: false))
    check(r.finishedPrinting && fake.image == simpleBytes, "返事が1バイトずつ届いても、最後まで印刷できる")
}

do {   // プリンターが指定した1回の量が 900 でないとき
    let fake = FakePrinter()
    fake.chunkSize = 500
    let (client, _) = makeClient(fake)
    let r = try client.run(.sendOnly(jpeg: simpleBytes, design: false))
    check(fake.chunkLengths == [500] && fake.image == simpleBytes && r.chunkSize == 500, "プリンターが 500 バイトずつと言ってきたら、それに従う")
}

expectError("フィルム 0 枚で印刷", "refused") {
    let fake = FakePrinter()
    fake.filmLeft = 0
    let (client, _) = makeClient(fake)
    _ = try client.run(.print(jpeg: simpleBytes, design: false))
}
do {
    let fake = FakePrinter()
    fake.filmLeft = 0
    let (client, _) = makeClient(fake)
    _ = try? client.run(.print(jpeg: simpleBytes, design: false))
    check(fake.count(LPOp.printStart) == 0 && fake.count(LPOp.printNow) == 0, "フィルム 0 枚のときは、画像も印刷の命令も送らない")
}
expectError("JPEG でないデータ", "refused") {
    let fake = FakePrinter()
    let (client, _) = makeClient(fake)
    _ = try client.run(.sendOnly(jpeg: [1, 2, 3, 4, 5, 6], design: false))
}
expectError("画像データの返事が来ない", "timeout") {
    let fake = FakePrinter()
    fake.dropAckAtIndex = 5
    let (client, _) = makeClient(fake, chunkTimeout: 0.4)
    _ = try client.run(.sendOnly(jpeg: simpleBytes, design: false))
}
do {
    let fake = FakePrinter()
    fake.dropAckAtIndex = 5
    let (client, _) = makeClient(fake, chunkTimeout: 0.4)
    _ = try? client.run(.print(jpeg: simpleBytes, design: false))
    check(fake.count(LPOp.printNow) == 0, "途中で返事が来なくなったら、印刷の実行は送らない(フィルムを使わない)")
}
expectError("画像データにエラーの返事", "printer") {
    let fake = FakePrinter()
    fake.errorAtIndex = 3
    let (client, _) = makeClient(fake)
    _ = try client.run(.sendOnly(jpeg: simpleBytes, design: false))
}
expectError("開始が受け付けられない", "printer") {
    let fake = FakePrinter()
    fake.rejectStart = true
    let (client, _) = makeClient(fake)
    _ = try client.run(.sendOnly(jpeg: simpleBytes, design: false))
}
expectError("途中でつながりが切れる", "disconnected") {
    let fake = FakePrinter()
    fake.disconnectAtIndex = 2
    let (client, _) = makeClient(fake)
    _ = try client.run(.sendOnly(jpeg: simpleBytes, design: false))
}
expectError("印刷中に「止める」", "disconnected") {
    let fake = FakePrinter()
    fake.neverFinish = true
    let (client, _) = makeClient(fake)
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) { client.abort("止めるボタン") }
    _ = try client.run(.print(jpeg: simpleBytes, design: false))
}

section("色の表(3次元の表。純正の色の補正の再現に使う)")

do {
    let id17 = ColorLUT.identity(n: 17)
    var worst = 0.0
    for (r, g, b) in [(0.0, 0.0, 0.0), (255.0, 255.0, 255.0), (17.0, 200.0, 99.0), (128.0, 64.0, 250.0), (1.0, 254.0, 3.0)] {
        let o = id17.map(r, g, b)
        worst = max(worst, abs(o.0 - r), abs(o.1 - g), abs(o.2 - b))
    }
    check(worst < 0.6, "何も変えない表は、色をほぼ変えない(節の値を整数にまるめるので 0.5 未満のずれは出る。最大のずれ \(worst))")

    // 全部を反転する表(255 から引く)。節のあいだも直線なので、どこでも 255-色 になるはず
    var inv = [UInt8]()
    for r in 0..<5 { for g in 0..<5 { for b in 0..<5 {
        for v in [r, g, b] { inv.append(UInt8(255 - Int((Double(v) * 255.0 / 4.0).rounded()))) }
    } } }
    let lut = ColorLUT(n: 5, bytes: inv)
    check(lut != nil, "5節の表を作れる")
    if let lut = lut {
        var w2 = 0.0
        for (r, g, b) in [(0.0, 0.0, 0.0), (255.0, 255.0, 255.0), (30.0, 100.0, 200.0), (127.5, 63.0, 250.0)] {
            let o = lut.map(r, g, b)
            w2 = max(w2, abs(o.0 - (255 - r)), abs(o.1 - (255 - g)), abs(o.2 - (255 - b)))
        }
        check(w2 < 1.0, "反転の表は、節のあいだでも 255-色 になる(最大のずれ \(w2))")
        let below = lut.map(-20, 300, 0)
        check(abs(below.0 - 255) < 0.01 && abs(below.1 - 0) < 0.01, "範囲の外の値は端に丸められる")
    }

    check(ColorLUT(n: 3, bytes: [UInt8](repeating: 0, count: 10)) == nil, "大きさの合わない表は受け付けない")
    check(ColorLUT(base64: "これは表ではない", n: 17) == nil, "文字として読めない表は受け付けない")
    let b64 = Data((0..<(3 * 3 * 3 * 3)).map { UInt8($0 * 3) }).base64EncodedString()
    check(ColorLUT(base64: b64, n: 3) != nil, "文字(base64)から表を読める")

    // 画像への当てはめ: 4×2 の画像で、反転の表を当てる
    if let lut = lut {
        var px: [UInt8] = []
        let samples: [(UInt8, UInt8, UInt8)] = [(0, 0, 0), (255, 255, 255), (10, 20, 30), (200, 100, 50),
                                                 (255, 0, 0), (0, 255, 0), (0, 0, 255), (128, 128, 128)]
        for s in samples { px += [s.0, s.1, s.2, 255] }
        px.withUnsafeMutableBufferPointer { buf in
            PrintColor.apply(lut: lut, rgbx: buf.baseAddress!, width: 4, height: 2, bytesPerRow: 16)
        }
        var bad = 0
        for (i, s) in samples.enumerated() {
            if abs(Int(px[i * 4]) - (255 - Int(s.0))) > 1 || abs(Int(px[i * 4 + 1]) - (255 - Int(s.1))) > 1
                || abs(Int(px[i * 4 + 2]) - (255 - Int(s.2))) > 1 || px[i * 4 + 3] != 255 { bad += 1 }
        }
        check(bad == 0, "画像に表を当てると、全部の点が反転する(外れた点 \(bad) 個。4つ目の値は変えない)")
    }
}

print("")
if failures.isEmpty {
    print("すべて合格しました")
    exit(0)
} else {
    print("不合格 \(failures.count) 件:")
    for f in failures { print("  - \(f)") }
    exit(1)
}
