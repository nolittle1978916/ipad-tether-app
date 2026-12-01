import Foundation

// テスト11の自動テスト(クラウドの Mac で実行)。
//  graceful: にせのカメラ(--poweroff-after)が「電源を切った」ふりをしたあと、
//            定期確認の返事と 0xD212 の変化が記録されるか、「会話を終える」で CloseSession を送ってから切れるかを確かめる。
//  drop:     にせのカメラ(--drop-after)が接続を切ったとき、つなぎ直さずに止まるかを確かめる。
// 使い方: powerofftest <ポート番号> graceful|drop

let args = CommandLine.arguments
let port = UInt16(args.count > 1 ? args[1] : "25747") ?? 25747
let mode = args.count > 2 ? args[2] : "graceful"

let lock = NSLock()
var logs: [String] = []
var searches = 0
var phases: [CameraKeeper.Phase] = []

var opts = CameraKeeper.Options(guid: Array(repeating: 0xCE, count: 16))
opts.friendlyName = "SelfTest"
opts.pollSeconds = 1.0
opts.pollTimeout = 3
opts.readFujiChanges = true
opts.tracePolls = true
opts.noReconnect = true
if mode == "auto" {
    // 本番アプリと同じ: 「使用中」を電源オフの合図とみなし、自分から会話を終えて、しばらく休んでから探し直す
    opts.pollSeconds = 1.0
    opts.tracePolls = false
    opts.noReconnect = false
    opts.powerOffOnBusy = true
    opts.quietAfterPowerOff = 4
}
let keeper = CameraKeeper(options: opts)
keeper.discover = { found, _ in
    lock.lock(); searches += 1; lock.unlock()
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { found("127.0.0.1", port) }
}
keeper.onLog = { line in
    print(line)
    lock.lock(); logs.append(line); lock.unlock()
}
keeper.onPhase = { p in lock.lock(); phases.append(p); lock.unlock() }
keeper.start()

var failures: [String] = []
func check(_ ok: Bool, _ what: String) {
    print(ok ? "  OK  \(what)" : "  NG  \(what)")
    if !ok { failures.append(what) }
}
func logText() -> String { lock.lock(); defer { lock.unlock() }; return logs.joined(separator: "\n") }

if mode == "auto" {
    var waited = 0.0
    while waited < 30, !logText().contains("カメラの電源が切られました") { Thread.sleep(forTimeInterval: 0.5); waited += 0.5 }
    Thread.sleep(forTimeInterval: 2.0)
    lock.lock(); let n1 = searches; let ph1 = phases; lock.unlock()
    let all1 = logText()
    print("---- 確認(電源オフの合図のあと、休んでいる間)----")
    check(all1.contains("【電源オフの合図】0xD212 の返事が「使用中(0x2019)」"), "0xD212 の「使用中」を電源オフの合図として受け取った")
    check(all1.contains("カメラに「会話を終えます」(CloseSession)を送って、こちらから切ります"), "自分から会話を終えた")
    check(all1.contains("CloseSession の返事: 0x2001"), "カメラが CloseSession を受け付けた")
    check(ph1.contains(.cameraOff), "状態が「カメラの電源が切れました」になった")
    check(n1 == 1, "休んでいる間は探さない(探した回数: \(n1))")
    Thread.sleep(forTimeInterval: 5.0)
    lock.lock(); let n2 = searches; lock.unlock()
    print("---- 確認(休んだあと)----")
    check(n2 >= 2, "休んだあと、また探し始めた(探した回数: \(n2))")
    check(logText().contains("つながりました(2回目)"), "カメラの電源が入っていれば、また自動でつながる")
    keeper.stop()
} else if mode == "graceful" {
    // 「電源を切った」ふりのあと、busy が2回ほど記録されるのを待ってから、「会話を終える」を押したことにする
    var waited = 0.0
    while waited < 30, !logText().contains("【定期確認】返事 0x2019") { Thread.sleep(forTimeInterval: 0.5); waited += 0.5 }
    Thread.sleep(forTimeInterval: 2.0)
    keeper.stop(graceful: true)
    Thread.sleep(forTimeInterval: 2.0)
    let all = logText()
    print("---- 確認 ----")
    check(all.contains("つながりました(1回目)"), "つながった")
    check(all.contains("【定期確認】返事 0x2019"), "電源を切ったふりのあと、定期確認の返事(0x2019)を記録した")
    check(all.contains("【カメラの変化(0xD212)】1件: 0xD20E=0x1"), "電源を切ったふりのあと、0xD212 の変化を記録した")
    check(all.contains("カメラに「会話を終えます」(CloseSession)を送ります"), "「会話を終える」で CloseSession を送った")
    check(all.contains("CloseSession の返事: 0x2001"), "カメラが CloseSession を受け付けた")
    check(all.contains("止めました。つながった回数 1"), "止めたときに、まとめを記録した")
    check(!all.contains("つながりました(2回目)"), "つなぎ直していない")
} else {
    var waited = 0.0
    while waited < 30, !logText().contains("この試しでは、つなぎ直しません") { Thread.sleep(forTimeInterval: 0.5); waited += 0.5 }
    Thread.sleep(forTimeInterval: 4.0)
    let all = logText()
    lock.lock(); let n = searches; let ph = phases; lock.unlock()
    print("---- 確認 ----")
    check(all.contains("接続が切れました"), "カメラ側から切れたことに気づいた")
    check(all.contains("この試しでは、つなぎ直しません"), "つなぎ直さないと記録した")
    check(n == 1, "探したのは1回だけ(探した回数: \(n))")
    check(ph.last == .stopped, "最後は「止まっています」になった")
    keeper.stop()
}

if failures.isEmpty {
    print("POWEROFF TEST OK (\(mode))")
    exit(0)
} else {
    print("POWEROFF TEST FAILED (\(mode)): \(failures.count) 件")
    exit(1)
}
