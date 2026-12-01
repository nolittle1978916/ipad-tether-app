import SwiftUI
import CoreBluetooth
import Network

final class BluetoothScanner: NSObject, ObservableObject, CBCentralManagerDelegate, @unchecked Sendable {
    @Published var found: [String] = []
    @Published var status: String = "まだ始めていません"
    private var central: CBCentralManager?
    private var seen: [UUID: String] = [:]

    func start() {
        found = []
        seen = [:]
        status = "Bluetoothを準備しています..."
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            status = "探しています(10秒間)..."
            central.scanForPeripherals(withServices: nil, options: nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                guard let self = self else { return }
                self.central?.stopScan()
                self.status = "終わりました。見つかった数: \(self.found.count)"
            }
        case .unauthorized:
            status = "Bluetoothの許可がありません"
        case .poweredOff:
            status = "Bluetoothがオフになっています"
        case .unsupported:
            status = "この機器ではBluetoothが使えません"
        default:
            status = "状態番号: \(central.state.rawValue)"
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? "(名前なし)"
        if seen[peripheral.identifier] == nil {
            seen[peripheral.identifier] = name
            found.append("\(name)   電波の強さ \(RSSI)")
        }
    }
}

final class CameraProbe: ObservableObject, @unchecked Sendable {
    @Published var lines: [String] = []
    private var connections: [NWConnection] = []

    func start(host: String) {
        connections.forEach { $0.cancel() }
        connections = []
        lines = ["\(host) に接続を試しています(10秒)..."]
        for port in [15740, 55740, 55741, 55742] {
            guard let p = NWEndpoint.Port(rawValue: UInt16(port)) else { continue }
            let c = NWConnection(host: NWEndpoint.Host(host), port: p, using: .tcp)
            c.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    self?.lines.append("ポート \(port): つながりました")
                    c.cancel()
                case .waiting(let error):
                    self?.lines.append("ポート \(port): つながっていません(\(error.localizedDescription) / \(error))")
                case .failed(let error):
                    self?.lines.append("ポート \(port): 失敗(\(error.localizedDescription) / \(error))")
                default:
                    break
                }
            }
            c.start(queue: .main)
            connections.append(c)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            self?.connections.forEach { $0.cancel() }
            self?.lines.append("10秒たちました。")
        }
    }
}

struct ContentView: View {
    @StateObject private var ble = BluetoothScanner()
    @StateObject private var probe = CameraProbe()
    @StateObject private var scanner = NetworkScanner()
    @StateObject private var portScanner = PortScanner()
    @StateObject private var handshake = TetherHandshake()
    @StateObject private var lab = TetherLab()
    @StateObject private var lab10 = Test10Lab()
    @StateObject private var lab11 = Test10Lab(investigatePowerOff: true)
    @State private var count = 0
    @State private var host = ""
    @State private var scanHost = "192.168.1.38"
    @State private var handshakeHost = "192.168.1.38"
    @State private var labHost = "192.168.1.38"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("テザープリント(練習版)").font(.largeTitle).bold()

                Test11View(lab: lab11)

                Divider()
                Text("ここから下は、これまでのテスト10・1〜9です(テスト11と同時には使わないでください)").font(.footnote)

                Test10View(lab: lab10)

                Divider()

                Text("テスト1:画面が出て、ボタンが押せれば成功").font(.title2).bold()
                Button("押してみる") { count += 1 }
                    .buttonStyle(.borderedProminent)
                Text("押した回数: \(count)")

                Divider()

                Text("テスト2:Bluetoothで Link+ を探す").font(.title2).bold()
                Text("Link+ の電源を入れてから押してください。")
                Button("探す(10秒)") { ble.start() }
                    .buttonStyle(.borderedProminent)
                Text(ble.status)
                ForEach(Array(ble.found.enumerated()), id: \.offset) { item in
                    Text(item.element)
                }

                Divider()

                Text("テスト3:Wi-Fi で X-H2 に届くか").font(.title2).bold()
                Text("カメラの画面に出ている IP アドレスを入れてから押してください。")
                TextField("例: 192.168.1.23", text: $host)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("カメラへ接続を試す") { probe.start(host: host) }
                    .buttonStyle(.borderedProminent)
                ForEach(Array(probe.lines.enumerated()), id: \.offset) { item in
                    Text(item.element)
                }

                Divider()

                Text("テスト4:同じ Wi-Fi の中から、カメラを探す").font(.title2).bold()
                Text("カメラの IP アドレスが分からないときに使います。1回目は、カメラを Wi-Fi につないだ状態で押します。2回目は、カメラの電源を切ってから押します。「前回いて、今いない機器」が、カメラです。")
                Button("ネットワークを探す(約6秒)") { scanner.start() }
                    .buttonStyle(.borderedProminent)
                ForEach(Array(scanner.lines.enumerated()), id: \.offset) { item in
                    Text(item.element)
                }

                Divider()

                Text("テスト5:1台の機器の「開いている入口」を調べる").font(.title2).bold()
                Text("テスト4で見つかった、カメラらしい機器の住所を入れて押します。自分のカメラにだけ使ってください。カメラの電源を入れ、シャッター半押しで起こしてから押します。調べている間は、このアプリを開いたままにしてください。")
                TextField("例: 192.168.1.38", text: $scanHost)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("よく使う入口だけ調べる(1〜3分)") { portScanner.start(host: scanHost, full: false) }
                    .buttonStyle(.borderedProminent)
                    .disabled(portScanner.isRunning)
                Button("全部調べる(65535個・数分以上)") { portScanner.start(host: scanHost, full: true) }
                    .buttonStyle(.bordered)
                    .disabled(portScanner.isRunning)
                Button("止める") { portScanner.stop() }
                    .buttonStyle(.bordered)
                    .disabled(!portScanner.isRunning)
                Text(portScanner.progress)
                ForEach(Array(portScanner.openList.enumerated()), id: \.offset) { item in
                    Text(item.element).bold()
                }
                ForEach(Array(portScanner.notes.enumerated()), id: \.offset) { item in
                    Text(item.element).foregroundColor(.secondary)
                }

                Divider()

                Text("テスト6:カメラに「ここにいるよ」と知らせて、カメラからつないでもらう").font(.title2).bold()
                Text("富士フイルムのワイヤレステザー撮影は、カメラのほうから、パソコン(今回はこのiPad)につなぎに来る方式だという資料があります。その手順を試します。カメラを起こして撮影画面にし、テザー撮影用の接続セットを選んだ状態で押してください。最大90秒、アプリを開いたままにしてください。")
                TextField("例: 192.168.1.38", text: $handshakeHost)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                HStack {
                    Button("始める(最大90秒)") { handshake.start(cameraHost: handshakeHost) }
                        .buttonStyle(.borderedProminent)
                        .disabled(handshake.isRunning)
                    Button("止める") { handshake.stop() }
                        .buttonStyle(.bordered)
                        .disabled(!handshake.isRunning)
                }
                ForEach(Array(handshake.lines.enumerated()), id: \.offset) { item in
                    Text(item.element)
                        .font(.system(.footnote, design: .monospaced))
                }

                Divider()

                Text("テスト7・8:カメラと「会話」して、写真を受け取れるか・ライブビューが使えるかを調べる").font(.title2).bold()
                Text("テスト6と同じ準備(カメラを起こして、テザー撮影用の接続セットを選ぶ)をしてから押します。出会いの手順のあと、カメラと会話を始め、カメラの情報を読みます。そのあと、カメラで撮影すると、写真がここに届くかを調べます。このテストは、カメラの設定を変えず、読むだけです。")
                Text("0.8版からは、カメラとの会話のあと、自動で「ライブビューの試し(テスト8)」をします(10〜20秒)。カメラの「リモート撮影」の入口を開いて、映像が来るかを調べます。撮影済みの写真は消しません。終わるとカメラにもどすので、そのあとで撮影を試せます。もし画面や撮影がおかしくなったら、カメラの電源を入れ直してください。")
                Text("撮影を待つ間に、カメラで「シャッターを半押し→離す→全押し」を順に試してください。半押しのときに、カメラから何か合図が来るかを記録します。最後に「記録をコピー」を押して、内容をチャットに貼ってください。")
                Text("カメラの住所の欄は、空欄でもかまいません。カメラの住所が変わっていても見つかるように、同じ Wi-Fi の全部の住所に「ここにいるよ」を送ります。「始める」を押したあとは、止めずに最大90秒待ってください。")
                TextField("例: 192.168.1.38", text: $labHost)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                HStack {
                    Button("始める") { lab.start(cameraHost: labHost) }
                        .buttonStyle(.borderedProminent)
                        .disabled(lab.isRunning)
                    Button("止める") { lab.stop() }
                        .buttonStyle(.bordered)
                        .disabled(!lab.isRunning)
                    CopyButton("記録をコピー") { lab.copyLog() }
                        .buttonStyle(.bordered)
                }
                Text("ライブビューの映像: \(lab.liveFrameCount) 枚届きました")
                if let live = lab.liveImage {
                    Image(uiImage: live)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 260)
                }
                Text("受け取った写真: \(lab.receivedCount) 枚")
                if let img = lab.image {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 420)
                    Text(lab.imageNote).font(.footnote)
                }
                ForEach(Array(lab.lines.enumerated()), id: \.offset) { item in
                    Text(item.element)
                        .font(.system(.footnote, design: .monospaced))
                }

                Divider()

                PrintTestView(lab: lab)
            }
            .padding(24)
        }
    }
}
