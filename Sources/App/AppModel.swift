import SwiftUI
import Combine
import UIKit

/// 本番アプリ全体の状態。カメラ係・写真の保存係・印刷係をつなぐ。
@MainActor
final class AppModel: ObservableObject {
    enum Screen { case waiting, last }

    let store = PhotoStore(directory: PhotoStore.defaultDirectory())
    let camera = CameraService()
    let printer = PrintService()

    /// G1(撮影待ち)か G2(最後の1枚)か
    @Published var screen: Screen = .waiting
    /// G2 に出している写真
    @Published var shownPhotoID: String?
    /// G4(ほかの写真を見る)を開いているか
    @Published var showBrowser = false {
        // 写真一覧を閉じたら、選んだ写真とページを最初にもどす(iPad を回しただけでは消えないよう、ここで持つ)
        didSet { if !showBrowser && oldValue { browserSelected = []; browserPage = 0 } }
    }
    @Published var browserSelected: [String] = []
    @Published var browserPage = 0
    @Published var browserPerPage = 2
    /// 切り抜きの画面で開いている写真
    @Published var cropTarget: StoredPhoto?
    /// 印刷前の確認の窓に出している写真(選んだ順)
    @Published var pendingPrint: [String] = []
    @Published var showConfirm = false
    @Published var showSettings = false
    /// 画面を変えずに知らせるだけにした、新しい写真
    @Published var newArrivals: [String] = []
    /// 無操作5分で画面を暗くしているか
    @Published var dimmed = false
    @Published var libraryNote = ""
    /// 赤い警告を「あとで」で隠したときの目印(フィルムや電池がさらに減ると変わり、また出る)
    @Published var dismissedWarningKey = ""

    // 設定(iPad の中に覚える)
    @Published var saveToLibrary = UserDefaults.standard.object(forKey: "saveToLibrary") as? Bool ?? true {
        didSet { UserDefaults.standard.set(saveToLibrary, forKey: "saveToLibrary") }
    }
    /// シンプルで印刷(調べもの用)。0.21.3(41) で設定からなくした(NOLI さん 2026-12-04「2つとも消す」)。いつも Design Print
    let simpleMode = false
    /// 色の補正。保存の名前を変えた(前の版の「弱・中・強」の保存値を、そのまま読まないため)。まだ選んでいなければ「純正ふう」
    /// 0.21.3(41) で「補正なし」を設定からなくした(NOLI さん 2026-12-04)。いつも「純正ふう」
    let correctionRaw = PrintCorrection.official.rawValue

    /// 印刷の明るさ・彩度・コントラスト(どれも -2〜+2)。印刷の確認の窓で、その回だけ少し直すためのもの。
    /// 直したまま忘れて次の印刷まで変わらないよう、印刷を始めたら 0 にもどす(NOLI さん 2026-12-04「実際に印刷するときはちょっと修正することがあるかも」)
    @Published var toneBrightness = 0
    @Published var toneSaturation = 0
    @Published var toneContrast = 0
    var tone: PrintTone { PrintTone(brightness: toneBrightness, saturation: toneSaturation, contrast: toneContrast) }

    private var lastTouch = Date()
    private var dimTimer: Timer?
    static let dimAfter: TimeInterval = 5 * 60

    init() {
        camera.onPhoto = { [weak self] data in
            Task { @MainActor in self?.cancelHalfPress(); self?.receive(data) }
        }
        camera.onHalfPress = { [weak self] in
            Task { @MainActor in self?.cameraHalfPressed() }
        }
        camera.onShutterSeen = { [weak self] in
            Task { @MainActor in self?.cancelHalfPress() }
        }
        camera.onTransferFailed = { [weak self] why in
            Task { @MainActor in
                self?.clearIncoming()
                self?.errorNote = "カメラから写真を受け取れませんでした(3回試しました)。写真はカメラの SD カードに残っているか確かめてください。\n\n理由: \(why)"
            }
        }
        camera.onPreview = { [weak self] data in
            Task { @MainActor in self?.showIncoming(data) }
        }
        // カメラとの接続が切れたら、見本の絵を消す(受け取り中のまま残らないように)
        stateWatch = camera.$state.dropFirst().sink { [weak self] st in
            guard st != .connected, !UIShotFlag.on else { return }
            Task { @MainActor in self?.clearIncoming() }
        }
        dimTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkDim() }
        }
    }

    var shownPhoto: StoredPhoto? { shownPhotoID.flatMap { store.photo(id: $0) } }
    var newestPhoto: StoredPhoto? { store.photos.last }

    /// 操作の途中か(このときは、新しい写真が届いても画面を変えない)
    var isBusy: Bool { showBrowser || cropTarget != nil || showConfirm || showSettings || printer.isRunning || printer.phase != .idle }

    func startCamera() {
        camera.start()
        // アプリを開いたら、Link+ のフィルム残りと電池を1回読む(少し待ってから)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.printer.refreshInfo() }
        startLinkWatch()
        startLiveWatch()
    }

    /// 0.21.4 ライブビュー(NOLI さん 12/6「案A 待ち画面がライブ」「画質は設定で切りかえ」、最初は高):
    /// 撮影待ちの画面を出していて、ほかの操作をしていないときだけ流す。0.25 秒ごとに見直す(変わったときだけ伝える)
    private var liveWatch: Timer?
    private func startLiveWatch() {
        guard liveWatch == nil else { return }
        liveWatch = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let d = UserDefaults.standard
            let enabled = d.object(forKey: "liveOn") as? Bool ?? true
            let high = d.object(forKey: "liveHigh") as? Bool ?? true
            let free = self.incomingPreview == nil && !self.isBusy && UIApplication.shared.applicationState == .active
            let want = enabled && self.screen == .waiting && free
            // 12/6 NOLI さん: 写真の画面では、カメラで半押しを2回続けたらライブへ戻す。そのために裏で見張る
            // (一覧・確認・切り抜き・設定・印刷中・受け取り中は見張らない)
            let watch = enabled && self.screen == .last && free
            if !watch { self.halfFirstAt = nil }
            self.camera.setLive(want, high: high, armed: enabled, watch: watch)
        }
    }

    /// 1回目の半押しを感じた時刻。2回目がこの時間内に来たらライブへ戻す
    private var halfFirstAt: Date?
    /// 「続けて」とみなす間(秒)。試験では 1回目と2回目の間は約 0.7 秒(推測で余裕をみて 1.5 秒)
    static let halfPressWindow: TimeInterval = 1.5

    /// カメラの半押しを感じたとき。2回続けたらライブへ、1回だけなら何もしない(NOLI さん「連続じゃないときは戻さない」)
    func cameraHalfPressed() {
        guard screen == .last, incomingPreview == nil, !isBusy else { halfFirstAt = nil; return }
        let now = Date()
        if let t = halfFirstAt, now.timeIntervalSince(t) <= AppModel.halfPressWindow {
            halfFirstAt = nil
            // 2回目の半押しが、そのまま撮影(全押し)になることがある。0.5 秒待って、撮影でなければライブへ
            halfSwitch?.cancel()
            let w = DispatchWorkItem { [weak self] in
                guard let self = self, self.screen == .last, self.incomingPreview == nil, !self.isBusy else { return }
                self.camera.note("カメラで半押しが2回続いたので、ライブビューに戻ります")
                self.backToWaiting()
            }
            halfSwitch = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
        } else {
            halfFirstAt = now
        }
    }

    private var halfSwitch: DispatchWorkItem?

    /// 撮影を感じたら、数えかけの半押しと、切りかえの予定を取り消す
    func cancelHalfPress() {
        halfFirstAt = nil
        halfSwitch?.cancel()
        halfSwitch = nil
    }

    /// 0.21.3(45) NOLI さん「指定した画面で Link+ の電源が入っていれば表示させておける」:
    /// 撮影待ち・写真の画面にいる間は、1分ごとにフィルム残りと電池を読み直す(読めなければ「見つからない」と出す)。
    /// 印刷・確認・切り抜き・一覧・設定の最中は読まない。印刷と同じ順番待ちの列で動くので、印刷とぶつからない
    private var linkWatch: Timer?
    func startLinkWatch() {
        guard linkWatch == nil else { return }
        linkWatch = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            guard UIApplication.shared.applicationState == .active, !self.isBusy else { return }
            self.printer.refreshInfo(timeout: 10)
        }
    }

    /// フィルムが 0 枚と分かっているとき(印刷ボタンを押せなくする)
    var filmEmpty: Bool { printer.filmLeft == 0 }

    /// 大きい写真が届く前に出す、カメラの小さな見本の絵(0.21.2(31))
    @Published var incomingPreview: UIImage?
    private var incomingTimer: Timer?
    private var incomingSeq = 0
    private var stateWatch: AnyCancellable?
    /// 困ったことを、窓で知らせる(写真を保存できなかった など)。nil で閉じる
    @Published var errorNote: String?

    func showIncoming(_ data: Data) {
        guard !isBusy, let img = UIImage(data: data) else { return }
        wake()
        incomingSeq += 1
        incomingPreview = img
        incomingTimer?.invalidate()
        // 届かなかったときに、見本の絵が出たままにならないように(20秒で消す)
        incomingTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.clearIncoming() }
        }
    }

    /// 見本の絵を消す(押したとき・切れたとき・時間切れ)
    func clearIncoming() {
        incomingTimer?.invalidate()
        incomingPreview = nil
    }

    func receive(_ data: Data) {
        guard let p = store.add(jpeg: data) else {
            incomingPreview = nil
            incomingTimer?.invalidate()
            if store.lastAddWriteFailed {
                // iPad の空きがない など。写真を失わないよう、写真アプリには保存を試みる(設定がオフでも)
                camera.note("届いた写真を iPad に書き込めませんでした(\(data.count) バイト)。空きが足りないかもしれません")
                PhotoLibrarySaver.save(jpeg: data) { [weak self] outcome in
                    let saved: Bool
                    if case .saved = outcome { saved = true } else { saved = false }
                    self?.errorNote = "届いた写真を、アプリの中に保存できませんでした。iPad の空きが足りないかもしれません。" +
                        (saved ? "写真は写真アプリに保存しました。" : "写真アプリにも保存できませんでした。写真はカメラの SD カードに残っているか確かめてください。") +
                        "\n\niPad の「設定」→「一般」→「iPad ストレージ」で空きを確かめてください。"
                }
            } else {
                camera.note("届いたデータを写真として読めませんでした(\(data.count) バイト)")
                errorNote = "カメラから届いたデータを、写真として読めませんでした。写真はカメラの SD カードに残っているか確かめてください。"
            }
            return
        }
        if saveToLibrary {
            PhotoLibrarySaver.save(jpeg: data) { [weak self] outcome in
                switch outcome {
                case .saved: self?.libraryNote = "写真アプリにも保存しました"
                case .notAllowed: self?.libraryNote = "写真アプリへの保存が許可されていません(iPad の「設定」→「プライバシーとセキュリティ」→「写真」で許可できます)"
                case .failed(let why): self?.libraryNote = "写真アプリに保存できませんでした: \(why)"
                }
            }
        }
        // 0.21.2(31): 画面に出す大きさの絵を、先に裏で作ってから画面を切りかえる
        // (切りかえてから作ると、灰色の待ちの絵が一瞬出るため。その間は見本の絵を出したままにする)
        let t0 = Date()
        let seqAtArrival = incomingSeq
        Task { @MainActor [weak self] in
            let cg = await Task.detached(priority: .userInitiated) { PrintImage.decode(data, maxPixel: 2400) }.value
            guard let self = self else { return }
            if let cg = cg {
                ImageCache.shared.setObject(UIImage(cgImage: cg), forKey: "\(p.id)-2400" as NSString)
            }
            self.camera.note(String(format: "画面に出す絵を作りました(%.2f 秒)", Date().timeIntervalSince(t0)))
            // この写真のあとに次の写真の見本が出ていたら、それは消さない
            if self.incomingSeq == seqAtArrival { self.clearIncoming() }
            self.wake()
            if self.isBusy {
                self.newArrivals.append(p.id)
            } else {
                self.shownPhotoID = p.id
                self.screen = .last
            }
        }
    }

    /// 知らせの帯を押したとき: いちばん新しい写真の G2 へ
    func goToNewest() {
        guard !printer.isRunning else { return }
        newArrivals = []
        cropTarget = nil
        showConfirm = false
        showSettings = false
        showBrowser = false
        if printer.phase != .idle { printer.dismiss() }
        if let p = newestPhoto {
            shownPhotoID = p.id
            screen = .last
        }
    }

    func backToWaiting() {
        screen = .waiting
    }

    func show(_ id: String) {
        shownPhotoID = id
        screen = .last
    }

    func requestPrint(_ ids: [String]) {
        guard !ids.isEmpty, !printer.isRunning, !filmEmpty else { return }
        pendingPrint = ids
        showConfirm = true
    }

    var printMode: PrintMode { simpleMode ? .simple : .design }

    func confirmPrint() {
        let ids = pendingPrint
        showConfirm = false
        var jobs: [PrintService.Job] = []
        for id in ids {
            guard let p = store.photo(id: id), let d = store.data(for: p) else { continue }
            jobs.append(.init(photoID: id, jpeg: d, crop: p.crop))
        }
        guard !jobs.isEmpty else { return }
        printer.mode = printMode
        printer.correction = PrintCorrection(rawValue: correctionRaw) ?? .official
        printer.tone = tone
        toneBrightness = 0; toneSaturation = 0; toneContrast = 0
        printer.start(jobs)
    }

    /// 印刷の画面を閉じたとき
    func closePrint() {
        printer.dismiss()
        if !newArrivals.isEmpty { goToNewest() }
    }

    // MARK: 無操作5分で暗くする

    func touched() {
        lastTouch = Date()
        if dimmed { dimmed = false }
    }

    func wake() {
        lastTouch = Date()
        dimmed = false
    }

    private func checkDim() {
        if printer.isRunning { lastTouch = Date(); return }
        if !dimmed && Date().timeIntervalSince(lastTouch) >= AppModel.dimAfter {
            dimmed = true
        }
    }
}
