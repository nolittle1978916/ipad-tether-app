import Foundation

// 動作確認(クラウドの Mac で自動実行)。にせのカメラ(Tests/fake_camera.py)と会話して、
// 情報の読み取りと、写真の受け取りができるかを確かめる。
// 使い方: selftest <ポート番号> [live <通知の入口の番号> <映像の入口の番号>]
// live を付けたときは、にせカメラ(--live)のライブビューの入口からも、映像が届くかを確かめる。

let args = CommandLine.arguments
let port = UInt16(args.count > 1 ? args[1] : "25740") ?? 25740
let liveMode = args.count > 4 && args[2] == "live"
let eventPort = liveMode ? (UInt16(args[3]) ?? 25743) : 25743
let videoPort = liveMode ? (UInt16(args[4]) ?? 25744) : 25744

let lock = NSLock()
var logs: [String] = []
var images: [Data] = []
var liveFrames: [Data] = []
let sem = DispatchSemaphore(value: 0)

var cfg = PTPSession.Config(host: "127.0.0.1", port: port, guid: Array(repeating: 0xAB, count: 16), friendlyName: "SelfTest", pollSeconds: 1.0)
cfg.eventPort = eventPort
cfg.videoPort = videoPort
cfg.cardRecord = 1   // 0.21.2 の試し: SDカードへの記録を RAW+JPEG に書きかえる
let session = PTPSession(config: cfg)
session.onLog = { line in
    print(line)
    lock.lock(); logs.append(line); lock.unlock()
}
session.onImage = { data, _ in
    lock.lock(); images.append(data); lock.unlock()
    sem.signal()
}
session.onLiveFrame = { data in
    lock.lock(); liveFrames.append(data); lock.unlock()
}
session.start()

var failures: [String] = []
func check(_ ok: Bool, _ what: String) {
    print(ok ? "  OK  \(what)" : "  NG  \(what)")
    if !ok { failures.append(what) }
}

let waited = sem.wait(timeout: .now() + 40)
Thread.sleep(forTimeInterval: 3.0) // 2枚目が(まちがって)来ないかを見るための待ち
session.stop()
Thread.sleep(forTimeInterval: 0.5)

// にせカメラと同じ中身を作って、受け取った中身と比べる
var expected = Data([0xFF, 0xD8])
for i in 0..<(300_000 - 4) { expected.append(UInt8((i * 7 + 3) & 0xFF)) }
expected.append(contentsOf: [0xFF, 0xD9])

lock.lock()
let allLogs = logs.joined(separator: "\n")
let got = images
let live = liveFrames
lock.unlock()

print("---- 確認 ----")
check(waited == .success, "写真が時間内に届いた")
check(got.count == 1, "写真は、ちょうど1枚だけ届いた(受け取った数: \(got.count))")
check(got.first == expected, "届いた写真の中身が、にせカメラが出したものと同じ")
check(allLogs.contains("X-H2 (fake)"), "カメラのモデル名を読み取れた")
check(allLogs.contains("0xD173"), "ライブビューの手がかり(0xD173)を見つけられた")
check(allLogs.contains("接続番号 7"), "接続番号を読み取れた")
check(allLogs.contains("OpenSession の返事: 0x2001"), "OpenSession が成功した")
check(allLogs.contains("1回目の挨拶は失敗しました"), "1回目の挨拶が無視されても、つなぎ直せた")
check(allLogs.contains("挨拶の書き方: 富士式"), "富士式の挨拶で話しかけた")
check(allLogs.contains("いまは受け付けられない"), "「使用中」と返されても、つなぎ直さず挨拶を送り直した")
check(allLogs.contains("2回断られたあと、カメラが受け入れました"), "2回断られたあとで受け入れられた")
check(allLogs.contains("【カメラの変化(0xD212)】1件: 0xD21C=0x2"), "カメラの「変わったこと」の一覧(0xD212)を読めた")

// SDカードへの記録(0xD20C、0.21.2 の試し)
check(allLogs.contains("【SDカードへの記録】カメラの今の値(0xD20C): 4(記録しない)"), "SDカードへの記録の今の値(4)を読めた")
check(allLogs.contains("【SDカードへの記録】1(RAW+JPEG を記録) に書きかえ: 返事 0x2001"), "SDカードへの記録を RAW+JPEG に書きかえられた(データを送る命令が通った)")
check(allLogs.contains("書いたあとの値: 1(RAW+JPEG を記録) → 設定できました"), "書いたあとに読み直して、値が変わっていた")

// ライブビューの試し(テスト8)
check(allLogs.contains("【テスト8:ライブビューの試し】"), "ライブビューの試しが始まった")
check(allLogs.contains("設定項目 0xDF24 の読み取り: 0x200A"), "手がかりの設定項目(0xDF24)を読み、「未対応」という返事を受け取れた")
check(allLogs.contains("InitiateOpenCapture(番号"), "InitiateOpenCapture を送った")
if liveMode {
    check(allLogs.contains("GetObject(0x80000001)の返事: 0x2009"), "仮の番号 0x80000001 は、無効という返事を受け取れた")
    check(allLogs.range(of: "InitiateOpenCapture\\(番号 [0-9]+\\)の返事: 0x2001", options: .regularExpression) != nil, "InitiateOpenCapture が受け入れられた")
    check(allLogs.contains("★ 通知の入口(\(eventPort))につながりました"), "通知の入口につながった")
    check(allLogs.contains("★ 映像の入口(\(videoPort))につながりました"), "映像の入口につながった")
    check(allLogs.contains("通知の入口から 16 バイト"), "通知の入口から届いたものを記録できた")
    check(live.count >= 3, "ライブビューの映像が3枚以上届いた(届いた数: \(live.count))")
    check(live.allSatisfy { $0.count > 3000 && $0[0] == 0xFF && $0[1] == 0xD8 && $0[$0.count - 2] == 0xFF && $0[$0.count - 1] == 0xD9 }, "届いた映像は、どれも欠けも混ざりもない(途中で切って送っても、つなぎ合わせられた)")
    check(allLogs.contains("TerminateOpenCapture(番号") , "TerminateOpenCapture を送った")
    check(allLogs.range(of: "TerminateOpenCapture\\(番号 [0-9]+\\)の返事: 0x2001", options: .regularExpression) != nil, "TerminateOpenCapture に、入口を開いた命令の番号を渡せた(カメラが受け入れた)")
} else {
    check(allLogs.contains("InitiateOpenCapture(番号") && allLogs.contains("の返事: 0x2005"), "InitiateOpenCapture が断られても、そのまま撮影の待ちに進めた")
    check(live.isEmpty, "断られたときは、ライブビューの映像は届かない")
}

if failures.isEmpty {
    print("SELFTEST OK")
    exit(0)
} else {
    print("SELFTEST FAILED: \(failures.count) 件")
    exit(1)
}
