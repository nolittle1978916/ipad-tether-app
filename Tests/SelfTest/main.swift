import Foundation

// 動作確認(クラウドの Mac で自動実行)。にせのカメラ(Tests/fake_camera.py)と会話して、
// 情報の読み取りと、写真の受け取りができるかを確かめる。
// 使い方: selftest <ポート番号>

let args = CommandLine.arguments
let port = UInt16(args.count > 1 ? args[1] : "25740") ?? 25740

let lock = NSLock()
var logs: [String] = []
var images: [Data] = []
let sem = DispatchSemaphore(value: 0)

let session = PTPSession(config: PTPSession.Config(host: "127.0.0.1", port: port, guid: Array(repeating: 0xAB, count: 16), friendlyName: "SelfTest", pollSeconds: 1.0))
session.onLog = { line in
    print(line)
    lock.lock(); logs.append(line); lock.unlock()
}
session.onImage = { data, _ in
    lock.lock(); images.append(data); lock.unlock()
    sem.signal()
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

if failures.isEmpty {
    print("SELFTEST OK")
    exit(0)
} else {
    print("SELFTEST FAILED: \(failures.count) 件")
    exit(1)
}
