import Foundation

// テスト10の自動テスト(クラウドの Mac で実行)。にせのカメラ(Tests/fake_camera.py --drop-after ...)が途中で接続を切っても、
// 見張り(CameraKeeper)が自動でつなぎ直し、切れている間に撮った写真を受け取り、同じ写真を二度受け取らないかを確かめる。
// 使い方: reconnecttest <ポート番号> [renumber]

let args = CommandLine.arguments
let port = UInt16(args.count > 1 ? args[1] : "25745") ?? 25745
let renumber = args.count > 2 && args[2] == "renumber"

let lock = NSLock()
var logs: [String] = []
var notes: [String] = []
let gotTwo = DispatchSemaphore(value: 0)

var opts = CameraKeeper.Options(guid: Array(repeating: 0xCD, count: 16))
opts.friendlyName = "SelfTest"
opts.pollSeconds = 1.0
opts.pollTimeout = 3
let keeper = CameraKeeper(options: opts)
var searches = 0
keeper.discover = { found, _ in
    lock.lock(); searches += 1; lock.unlock()
    // 自動テストでは、探すとすぐに見つかったことにする(本物は TetherHandshake が探す)
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { found("127.0.0.1", port) }
}
keeper.onLog = { line in
    print(line)
    lock.lock(); logs.append(line); lock.unlock()
}
keeper.onImage = { _, note in
    lock.lock(); notes.append(note); let n = notes.count; lock.unlock()
    print("== 写真を受け取りました: \(note)")
    if n == 2 { gotTwo.signal() }
}
keeper.start()

var failures: [String] = []
func check(_ ok: Bool, _ what: String) {
    print(ok ? "  OK  \(what)" : "  NG  \(what)")
    if !ok { failures.append(what) }
}

let waited = gotTwo.wait(timeout: .now() + 60)
Thread.sleep(forTimeInterval: 4.0) // 3枚目が(まちがって)来ないかを見るための待ち
keeper.stop()
Thread.sleep(forTimeInterval: 1.0)

lock.lock()
let allLogs = logs.joined(separator: "\n")
let got = notes
let searchCount = searches
lock.unlock()

print("---- 確認 ----")
check(waited == .success, "時間内に写真が2枚届いた")
check(got.count == 2, "写真は、ちょうど2枚だけ届いた(届いた数: \(got.count))")
check(got.contains { $0.hasPrefix("DSCF0001.JPG") }, "1枚目(つながっている間に撮った写真)を受け取った")
check(got.contains { $0.hasPrefix("DSCF0002.JPG") }, "2枚目(切れている間に撮った写真)を、つなぎ直したあとに受け取った")
check(allLogs.contains("接続が切れました"), "切れたことに気づいた")
check(allLogs.contains("秒待ってから、探すところからやり直します"), "少し待ってからやり直した")
check(allLogs.contains("つながりました(2回目)"), "自動でつなぎ直せた")
check(searchCount >= 2, "探すところからやり直した(探した回数: \(searchCount))")
check(allLogs.contains("つなぎ直しました。いまカメラにある写真の数"), "つなぎ直したときに、切れる前の一覧と比べた")
check(!allLogs.contains("【カメラの変化(0xD212)】"), "テスト10では、0xD212 を読まない")
check(!allLogs.contains("【テスト8:ライブビューの試し】"), "テスト10では、ライブビューを試さない")
if renumber {
    check(allLogs.contains("この写真(DSCF0001.JPG)は、もう受け取っています。飛ばします"), "番号が変わっても、受け取り済みの写真は飛ばした")
}
check(allLogs.contains("止めました。つながった回数 2"), "止めたときに、まとめ(つながった回数など)を記録した")

if failures.isEmpty {
    print("RECONNECT TEST OK")
    exit(0)
} else {
    print("RECONNECT TEST FAILED: \(failures.count) 件")
    exit(1)
}
