import SwiftUI
import UIKit

/// 本番アプリの印刷係。選んだ写真を、選んだ順に1枚ずつ Link+ で印刷する。
/// 1枚ごとに Link+ につなぎ直す(テスト10で、つなぎ直しながら3回続けて送れることを確かめたやり方)。
final class PrintService: ObservableObject, @unchecked Sendable {
    struct Job {
        let photoID: String
        let jpeg: Data
        let crop: CropRect?
    }

    enum Phase: Equatable {
        case idle
        case preparing
        case connecting
        case sending(Double)
        case printing
        case waitingNext
        case finished
        case failed(String)
        case stopped
    }

    @Published private(set) var isRunning = false
    @Published private(set) var phase: Phase = .idle
    /// いま何枚目か(1から)と、全部で何枚か
    @Published private(set) var current = 0
    @Published private(set) var total = 0
    @Published private(set) var printedCount = 0
    @Published private(set) var filmLeft: Int?
    /// Link+ の電池(%)。読めていなければ nil
    @Published private(set) var batteryPercent: Int?
    @Published private(set) var charging = false
    /// 最後にフィルム・電池を読めた時刻
    @Published private(set) var infoDate: Date?
    /// フィルム・電池を読みに行っている最中か
    @Published private(set) var isReadingInfo = false
    /// 最後に読みに行って失敗したときの理由(成功したら空)
    @Published private(set) var infoError = ""
    @Published private(set) var message = ""
    @Published private(set) var lines: [String] = []
    /// 失敗した1枚について、印刷の命令をまだ送っていなかった(=その1枚のフィルムは使っていない、と言える)
    @Published private(set) var failedBeforePrint = false
    /// 失敗したときに、次に何をすればよいか(理由ごとに変える)。空なら決まりの文を出す
    @Published private(set) var failHint = ""
    /// 印刷されたかどうか分からない(印刷の実行を送ったあとで、つながりが切れた・確かめられなかった)
    @Published private(set) var resultUnknown = false

    #if DEBUG
    /// 画面の写し(クラウドの iPad で画面を確かめる)専用
    func debugSet(film: Int?, battery: Int?, charging: Bool) {
        filmLeft = film; batteryPercent = battery; self.charging = charging; infoDate = Date().addingTimeInterval(-120)
    }
    func debugPhase(_ p: Phase, running: Bool, current: Int, total: Int, message: String, hint: String = "", unknown: Bool = false) {
        phase = p; isRunning = running; self.current = current; self.total = total; self.message = message
        if case .failed = p { failedBeforePrint = !unknown }
        failHint = hint; resultUnknown = unknown
    }
    #endif

    /// 印刷の種類(本番は Design Print。設定の「確認用」でシンプルにできる)
    var mode: PrintMode = .design
    /// 色の補正(今夜のテスト12の結果で決める。決まるまでは補正なし)
    var correction: PrintCorrection = .none
    /// 明るさ・彩度の手直し(印刷の確認の窓で選ぶ)
    var tone = PrintTone()

    private var client: LinkPlusClient?
    private var ble: LinkPlusBLE?
    private var stopRequested = false
    /// Link+ との通信は1つずつ(読みに行っている最中に印刷を押されたら、読み終わってから印刷する)
    private let bleQueue = DispatchQueue(label: "linkplus", qos: .userInitiated)

    private func setFailedBeforePrint(_ v: Bool) {
        DispatchQueue.main.async { [weak self] in self?.failedBeforePrint = v }
    }
    private func setFailHint(_ hint: String, unknown: Bool = false) {
        DispatchQueue.main.async { [weak self] in self?.failHint = hint; self?.resultUnknown = unknown }
    }

    private func add(_ line: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.lines.append(line)
            if self.lines.count > 3000 { self.lines.removeFirst(self.lines.count - 3000) }
        }
    }

    private func set(_ p: Phase, _ msg: String? = nil) {
        DispatchQueue.main.async { [weak self] in
            self?.phase = p
            if let m = msg { self?.message = m }
        }
    }

    /// フィルム残りと電池だけを読む(フィルムは使わない)。印刷中・読んでいる最中は何もしない
    func refreshInfo(timeout: TimeInterval = 20) {
        guard !isRunning, !isReadingInfo else { return }
        isReadingInfo = true
        infoError = ""
        add("フィルム残りと電池を読みに行きます")
        bleQueue.async { [weak self] in
            guard let self = self else { return }
            let ble = LinkPlusBLE()
            ble.onLog = { [weak self] line in self?.add(line) }
            do {
                try ble.connect(timeout: timeout)
                let client = LinkPlusClient(transport: ble) { [weak self] line in self?.add(line) }
                let r = try client.run(.infoOnly)
                ble.disconnect()
                self.apply(r.info, filmOverride: nil)
                DispatchQueue.main.async { self.isReadingInfo = false }
            } catch {
                ble.disconnect()
                self.add("読めませんでした: \(error)")
                DispatchQueue.main.async {
                    self.isReadingInfo = false
                    self.infoError = "Link+ が見つかりませんでした(電源が切れているか、公式アプリがつないでいるかもしれません)"
                }
            }
        }
    }

    /// 読んだ情報を画面用に覚える
    private func apply(_ info: LPPrinterInfo, filmOverride: Int?) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let film = filmOverride ?? info.photosLeft
            if film >= 0 { self.filmLeft = film }
            if info.batteryPercent >= 0 { self.batteryPercent = info.batteryPercent }
            self.charging = info.charging
            self.infoDate = Date()
            self.infoError = ""
        }
    }

    func start(_ jobs: [Job]) {
        guard !isRunning, !jobs.isEmpty else { return }
        isRunning = true
        stopRequested = false
        total = jobs.count
        current = 0
        printedCount = 0
        lines = []
        phase = .preparing
        message = "印刷の準備をしています"
        let mode = self.mode
        let correction = self.correction
        let tone = self.tone
        Task { @MainActor in ScreenAwake.hold("print") }
        bleQueue.async { [weak self] in
            guard let self = self else { return }
            self.work(jobs, mode: mode, correction: correction, tone: tone)
            DispatchQueue.main.async { self.isRunning = false }
            Task { @MainActor in ScreenAwake.release("print") }
        }
    }

    func stop() {
        stopRequested = true
        add("「止める」が押されました")
        client?.abort("止めるボタンが押されました")
        ble?.disconnect()
    }

    /// 終わった・失敗した画面を閉じる
    func dismiss() {
        guard !isRunning else { return }
        let unknown: Bool
        if case .failed = phase { unknown = resultUnknown } else { unknown = false }
        phase = .idle
        message = ""
        // 印刷されたか分からなかったときは、フィルムの残りを読み直す(印刷前の古い枚数のままにしない)
        if unknown { refreshInfo(timeout: 10) }
    }

    func copyLog() {
        UIPasteboard.general.string = lines.joined(separator: "\n")
    }

    private func work(_ jobs: [Job], mode: PrintMode, correction: PrintCorrection, tone: PrintTone) {
        var done = 0
        let tAll = Date()
        // 0.21.2(31): どこに時間がかかっているかを見るため、印刷の記録に経過時間をつける
        func el() -> String { String(format: "[%.1f 秒] ", Date().timeIntervalSince(tAll)) }
        for (i, job) in jobs.enumerated() {
            if stopRequested { break }
            DispatchQueue.main.async { [weak self] in self?.current = i + 1 }
            add("―― \(i + 1) / \(jobs.count) 枚目(写真 \(job.photoID)) ――")
            set(.preparing, "\(i + 1) 枚目の画像を作っています")
            setFailedBeforePrint(true)
            setFailHint("")
            let bytes: [UInt8]
            do {
                let prep = try PrintImage.prepare(source: job.jpeg, mode: mode, correction: correction, crop: job.crop, tone: tone)
                add(el() + "送る画像(\(mode.label)): " + prep.note)
                bytes = [UInt8](prep.jpeg)
            } catch {
                setFailHint("この写真は、印刷用の画像にできませんでした。別の写真で試してください。")
                set(.failed("画像を作れませんでした: \(error)"), "\(i + 1) 枚目の画像を作れませんでした")
                return
            }
            if stopRequested { break }
            set(.connecting, "Link+ につないでいます(\(i + 1) / \(jobs.count) 枚目)")
            let ble = LinkPlusBLE()
            ble.onLog = { [weak self] line in self?.add(line) }
            self.ble = ble
            var connected = false
            var commandMaybeSent = false
            var printRefused = false
            do {
                try ble.connect(timeout: 40)
                connected = true
                add(el() + "Link+ につながりました")
                let client = LinkPlusClient(transport: ble) { [weak self] line in self?.add(line) }
                client.onProgress = { [weak self] sent, all in
                    let f = all > 0 ? Double(sent) / Double(all) : 0
                    self?.set(f >= 1 ? .printing : .sending(f), f >= 1 ? "印刷しています(\(i + 1) / \(jobs.count) 枚目)" : "画像を送っています(\(i + 1) / \(jobs.count) 枚目)")
                }
                // 印刷の実行を送る直前までは、失敗しても「フィルムは使っていません」と言える
                client.onBeforePrintCommand = { [weak self] in
                    commandMaybeSent = true
                    self?.setFailedBeforePrint(false)
                }
                // プリンターが印刷の実行を断ったときは、印刷されていない(フィルムは使っていない)
                client.onPrintCommandRefused = {
                    commandMaybeSent = false
                    printRefused = true
                }
                self.client = client
                set(.sending(0), "画像を送っています(\(i + 1) / \(jobs.count) 枚目)")
                let r = try client.run(.print(jpeg: bytes, design: mode == .design))
                add(el() + "結果: " + r.summary)
                // 印刷の前に読んだ電池と、印刷のあとのフィルム残りを覚える
                self.apply(r.info, filmOverride: r.filmAfter >= 0 ? r.filmAfter : nil)
                if r.sentPrintCommand { done += 1 }
                DispatchQueue.main.async { [weak self] in self?.printedCount = done }
                ble.disconnect()
                self.client = nil
                self.ble = nil
                // 印刷の実行は送ったが、フィルムが減ったのを確かめられなかった: 失敗とも成功とも言えない。
                // 続けて印刷せずに止め、プリンターを見てもらう(二重に印刷させない・続けて無駄にしない)
                if r.sentPrintCommand && !r.finishedPrinting {
                    setFailHint("プリンターから写真が出てきたかを確かめてください。出ていなければ、写真を選び直して印刷してください。", unknown: true)
                    let rest = jobs.count - (i + 1)
                    set(.failed("印刷されたか分かりません"), "\(i + 1) 枚目は、印刷されたか確かめられませんでした" + (rest > 0 ? "。残りの \(rest) 枚は印刷していません" : ""))
                    return
                }
                if r.filmAfter == 0 && i + 1 < jobs.count {
                    set(.failed("フィルムがなくなりました"), "フィルムがなくなりました。\(done) 枚印刷しました。残りは印刷していません")
                    return
                }
            } catch {
                ble.disconnect()
                self.client = nil
                self.ble = nil
                if stopRequested { break }
                add("失敗: \(error)")
                // 理由ごとに、次にすることを変える
                if !connected {
                    setFailHint("Link+ の電源が入っているか、iPad の Bluetooth がオンか、iPhone の公式アプリがつないでいないかを確かめてください。もう一度印刷するときは、写真を選び直してください。")
                } else if commandMaybeSent {
                    setFailHint("印刷の途中でつながりが切れました。プリンターから写真が出てきたかを確かめてください。出ていなければ、写真を選び直して印刷してください。", unknown: true)
                } else if case LPError.refused(let why) = error, why.contains("フィルム") {
                    // 12/6 点検: フィルムが 0 枚のときは、送る前に refused で止まる
                    setFailHint("フィルムがありません。新しいフィルムを入れてから、写真を選び直して印刷してください。")
                } else if case LPError.refused = error {
                    setFailHint("この写真は、印刷用の画像にできませんでした。別の写真で試してください。")
                } else if printRefused {
                    setFailHint("プリンターが印刷を受け付けませんでした。フィルムのふたが閉まっているかを確かめ、Link+ の電源を入れ直してから、写真を選び直して印刷してください。")
                } else if case LPError.printer(let why) = error, why.contains("フィルム") {
                    setFailHint("フィルムを確かめてください。もう一度印刷するときは、写真を選び直してください。")
                } else {
                    setFailHint("画像を送っている途中で止まりました。Link+ の電池と、iPad との距離を確かめてください。もう一度印刷するときは、写真を選び直してください。")
                }
                set(.failed("\(error)"), "\(i + 1) 枚目で止まりました。\(done) 枚印刷しました")
                return
            }
            if i + 1 < jobs.count && !stopRequested {
                set(.waitingNext, "次の写真の準備をしています")
                Thread.sleep(forTimeInterval: 3.0)
            }
        }
        if stopRequested {
            set(.stopped, "止めました。\(done) 枚印刷しました")
        } else {
            set(.finished, "\(done) 枚印刷しました")
        }
    }
}
