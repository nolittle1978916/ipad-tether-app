import Foundation
import CoreBluetooth

// Link+ との Bluetooth(BLE)のつなぎ口。
//   探す → つなぐ → 通信の入口(特性)を見つける → 通知を受け取れるようにする、まで。
// 記録では、書き込みは「返事なしの書き込み」、返事は通知で届いていた。
// 通信の入口は、公開されている例(javl/InstaxBLE)のUUID 70954782-… を第一候補にし、
// 見つからなければ「返事なしで書ける入口」と「通知が出る入口」を探す。見つかった入口は全部記録に出す。

final class LinkPlusBLE: NSObject, LPTransport, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
    static let serviceUUID = CBUUID(string: "70954782-2D83-473D-9E5F-81E1D02D5273")
    static let writeUUID = CBUUID(string: "70954783-2D83-473D-9E5F-81E1D02D5273")
    static let notifyUUID = CBUUID(string: "70954784-2D83-473D-9E5F-81E1D02D5273")

    var onReceive: (([UInt8]) -> Void)?
    var onDisconnect: ((String) -> Void)?
    var onLog: ((String) -> Void)?

    private let queue = DispatchQueue(label: "linkplus.ble")
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var outbox: [[UInt8]] = []
    private var fragmentSize = 20
    private var pendingServices = 0
    private var seenNames: Set<String> = []
    private var finished = false
    private var failure: String?
    private var generation = 0
    private let done = DispatchSemaphore(value: 0)

    private func log(_ s: String) { onLog?(s) }

    // MARK: 接続(作業用の別スレッドから呼ぶ。つながるまで待つ)

    func connect(timeout: TimeInterval) throws {
        finished = false
        failure = nil
        queue.async { [weak self] in
            guard let self = self else { return }
            self.generation += 1
            self.central = CBCentralManager(delegate: self, queue: self.queue)
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            queue.async { [weak self] in self?.teardown() }
            throw LPError.timeout("Link+ につながりませんでした(\(Int(timeout))秒)。プリンターの電源が入っているか、iPhone の公式アプリがつないでいないかを確かめてください")
        }
        if let f = failure {
            queue.async { [weak self] in self?.teardown() }
            throw LPError.disconnected(f)
        }
    }

    func disconnect() {
        queue.async { [weak self] in self?.teardown() }
    }

    private func teardown() {
        finished = true
        central?.stopScan()
        if let p = peripheral, let c = central, p.state != .disconnected {
            c.cancelPeripheralConnection(p)
        }
        outbox = []
    }

    private func succeed() {
        guard !finished else { return }
        finished = true
        done.signal()
    }

    private func fail(_ why: String) {
        guard !finished else { return }
        finished = true
        failure = why
        log("失敗: " + why)
        done.signal()
    }

    // MARK: 送る

    func send(_ frame: [UInt8]) {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.outbox.append(contentsOf: LPCodec.split(frame, size: self.fragmentSize))
            self.pump()
        }
    }

    private func pump() {
        guard let p = peripheral, let w = writeChar else { return }
        while !outbox.isEmpty && p.canSendWriteWithoutResponse {
            let frag = outbox.removeFirst()
            p.writeValue(Data(frag), for: w, type: .withoutResponse)
        }
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        pump()
    }

    // MARK: CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            log("Bluetooth の準備ができました。Link+ を探します")
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        case .unauthorized:
            fail("Bluetooth の許可がありません(設定アプリでこのアプリの Bluetooth を許可してください)")
        case .poweredOff:
            fail("Bluetooth がオフです")
        case .unsupported:
            fail("この機器では Bluetooth が使えません")
        default:
            log("Bluetooth の状態番号: \(central.state.rawValue)")
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard !finished, self.peripheral == nil else { return }
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        let advertised = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        if !seenNames.contains(name + peripheral.identifier.uuidString) {
            seenNames.insert(name + peripheral.identifier.uuidString)
            log("見つけた機器: \(name.isEmpty ? "(名前なし)" : name)  電波 \(RSSI)")
        }
        let isLink = name.uppercased().hasPrefix("INSTAX-") || advertised.contains(LinkPlusBLE.serviceUUID)
        guard isLink else { return }
        log("Link+ らしい機器に接続します: \(name)")
        self.peripheral = peripheral
        peripheral.delegate = self
        central.stopScan()
        central.connect(peripheral, options: nil)
        let gen = generation
        queue.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self = self, gen == self.generation, !self.finished, self.writeChar == nil else { return }
            self.fail("接続や入口の確認に15秒以上かかりました")
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        log("Bluetooth でつながりました。通信の入口を探します")
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        fail("接続できませんでした: \(error?.localizedDescription ?? "理由不明")")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let why = error?.localizedDescription ?? "プリンター側から切れました"
        if !finished {
            fail("つながりが切れました: " + why)
        } else {
            log("Bluetooth の接続を閉じました")
        }
        onDisconnect?(why)
    }

    // MARK: CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let e = error { fail("サービスを調べられません: \(e.localizedDescription)"); return }
        let services = peripheral.services ?? []
        log("サービス \(services.count) 個: " + services.map { $0.uuid.uuidString }.joined(separator: ", "))
        pendingServices = services.count
        if services.isEmpty { fail("サービスが1つも見つかりません"); return }
        for s in services { peripheral.discoverCharacteristics(nil, for: s) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        pendingServices -= 1
        for c in service.characteristics ?? [] {
            var props: [String] = []
            if c.properties.contains(.read) { props.append("読む") }
            if c.properties.contains(.write) { props.append("返事つき書き込み") }
            if c.properties.contains(.writeWithoutResponse) { props.append("返事なし書き込み") }
            if c.properties.contains(.notify) { props.append("通知") }
            if c.properties.contains(.indicate) { props.append("インジケート") }
            log("  入口 \(c.uuid.uuidString)(サービス \(service.uuid.uuidString)): \(props.joined(separator: "・"))")
            if service.uuid == LinkPlusBLE.serviceUUID {
                if c.uuid == LinkPlusBLE.writeUUID { writeChar = c }
                if c.uuid == LinkPlusBLE.notifyUUID { notifyChar = c }
            }
        }
        if pendingServices <= 0 { chooseCharacteristics(peripheral) }
    }

    private func chooseCharacteristics(_ peripheral: CBPeripheral) {
        if writeChar == nil || notifyChar == nil {
            // 予備: Link+ らしい標準外のサービスから、書ける入口と通知の入口を探す
            for s in peripheral.services ?? [] {
                if s.uuid.uuidString.count <= 4 { continue }   // 標準のサービス(180A など)は除く
                for c in s.characteristics ?? [] {
                    if writeChar == nil && c.properties.contains(.writeWithoutResponse) { writeChar = c }
                    if notifyChar == nil && c.properties.contains(.notify) { notifyChar = c }
                }
            }
            if writeChar != nil && notifyChar != nil { log("予備の探し方で入口を選びました") }
        }
        guard let w = writeChar, let n = notifyChar else {
            fail("Link+ の通信の入口(書き込みと通知)が見つかりません")
            return
        }
        let mw = peripheral.maximumWriteValueLength(for: .withoutResponse)
        fragmentSize = max(20, min(mw, 244))
        log("書き込み \(w.uuid.uuidString) / 通知 \(n.uuid.uuidString)。1回に書ける量 \(mw) バイト → \(fragmentSize) バイトずつ送ります")
        peripheral.setNotifyValue(true, for: n)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if let e = error { fail("通知をオンにできません: \(e.localizedDescription)"); return }
        guard characteristic.uuid == notifyChar?.uuid, characteristic.isNotifying else { return }
        log("通知がオンになりました。準備完了")
        succeed()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let v = characteristic.value else { return }
        onReceive?([UInt8](v))
    }
}
