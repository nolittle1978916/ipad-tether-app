import SwiftUI
import UIKit

// MARK: G4 ほかの写真を見る(2枚並べが基本。1枚ずつにも切りかえられる)

struct BrowserView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var store: PhotoStore
    // 選んだ写真(選んだ順)・ページ・見え方は AppModel に持つ(iPad を回しても消えないように)
    private var perPage: Int { model.browserPerPage }
    private var page: Int {
        get { model.browserPage }
        nonmutating set { model.browserPage = newValue }
    }
    private var selected: [String] {
        get { model.browserSelected }
        nonmutating set { model.browserSelected = newValue }
    }

    /// 新しい順
    private var photos: [StoredPhoto] { Array(store.photos.reversed()) }

    private var pages: [[StoredPhoto]] {
        stride(from: 0, to: photos.count, by: perPage).map { Array(photos[$0..<min($0 + perPage, photos.count)]) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if photos.isEmpty {
                Spacer()
                Text("まだ写真がありません").font(.title2).foregroundStyle(.secondary)
                Spacer()
            } else {
                TabView(selection: $model.browserPage) {
                    ForEach(Array(pages.enumerated()), id: \.offset) { i, group in
                        PageView(group: group, selected: $model.browserSelected)
                            .tag(i)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                pageBar
                actionBar
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                StatusStrip(camera: model.camera, printer: model.printer)
                LowLevelBanner(model: model, printer: model.printer)
            }
        }
        .background(Kizai.bgBase)
        .navigationTitle("写真を選ぶ")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("見え方", selection: $model.browserPerPage) {
                    Text("2枚ずつ").tag(2)
                    Text("1枚ずつ").tag(1)
                }
                .pickerStyle(.segmented)
                .frame(width: 240)
            }
        }
        .onChange(of: perPage) { old, new in
            // 見え方を変えても、いま見ている写真の近くにとどまる
            page = min(page * old / max(new, 1), max(pages.count - 1, 0))
        }
        .onChange(of: store.photos.count) { _, _ in
            selected = selected.filter { store.photo(id: $0) != nil }
        }
        .onAppear {
            if UIShotFlag.on, selected.isEmpty { selected = UIShotFlag.preselect }
        }
    }

    private var pageBar: some View {
        HStack(spacing: 20) {
            Button {
                withAnimation { page = max(page - 1, 0) }
            } label: {
                Label("新しいほう", systemImage: "chevron.left")
            }
            .disabled(page == 0)
            Text("\(min(page + 1, max(pages.count, 1))) / \(max(pages.count, 1))")
                .font(.headline.monospacedDigit())
            Button {
                withAnimation { page = min(page + 1, pages.count - 1) }
            } label: {
                Label("古いほう", systemImage: "chevron.right")
                    .labelStyle(TrailingIconLabelStyle())
            }
            .disabled(page >= pages.count - 1)
        }
        .font(.title3)
        .padding(.vertical, 8)
    }

    private var actionBar: some View {
        HStack(spacing: 14) {
            Text(selected.isEmpty ? "写真を押すと選べます" : "\(selected.count) 枚選んでいます")
                .font(.headline)
                .frame(minWidth: 180, alignment: .leading)
            if !selected.isEmpty {
                Button { selected = [] } label: { Label("選ぶのをやめる", systemImage: "xmark") }
                    .buttonStyle(ToolButtonStyle())
                    .frame(maxWidth: 200)
            }
            Button {
                if let id = selected.first, let p = store.photo(id: id) { model.cropTarget = p }
            } label: {
                Label("切り抜き", systemImage: "crop")
            }
            .buttonStyle(ToolButtonStyle())
            .frame(maxWidth: 180)
            .disabled(selected.count != 1)
            DesignPrintButton(model: model, printer: model.printer, ids: selected,
                              title: selected.count > 1 ? "\(selected.count) 枚を印刷" : "印刷")
                .frame(maxWidth: 220)
        }
        .padding(10)
        .glass(22)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
    }
}

private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) { configuration.title; configuration.icon }
    }
}

/// G4 の1ページ(2枚、または1枚)
private struct PageView: View {
    @EnvironmentObject var model: AppModel
    let group: [StoredPhoto]
    @Binding var selected: [String]

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            let layout = wide ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(spacing: 16))
            layout {
                ForEach(group) { p in
                    PhotoCard(photo: p, order: selected.firstIndex(of: p.id).map { $0 + 1 }) {
                        if let i = selected.firstIndex(of: p.id) {
                            selected.remove(at: i)
                        } else {
                            selected.append(p.id)
                        }
                    }
                }
            }
            .padding(16)
        }
    }
}

/// 選べる写真1枚。選ぶと、選んだ順の番号が右上に出る
private struct PhotoCard: View {
    @EnvironmentObject var model: AppModel
    let photo: StoredPhoto
    let order: Int?
    let toggle: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            PhotoImage(photo: photo, url: model.store.url(for: photo), maxPixel: 1400)
                .padding(6)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(order != nil ? Kizai.amber : Color.clear, lineWidth: 5)
                )
            ZStack {
                Circle()
                    .fill(order != nil ? Kizai.amber : Color.black.opacity(0.45))
                    .frame(width: 48, height: 48)
                Circle()
                    .stroke(Color.white, lineWidth: 3)
                    .frame(width: 48, height: 48)
                if let n = order {
                    Text("\(n)").font(.title2.bold()).foregroundStyle(.white)
                }
            }
            .padding(16)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: 切り抜き(枠を指で動かす・2本指で広げる・元に戻す)

struct CropView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let photo: StoredPhoto

    @State private var crop: CropRect = CropRect(x: 0, y: 0, w: 1, h: 1)
    @State private var dragBase: CropRect?
    @State private var pinchBase: CropRect?

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                NewPhotoBanner()
                Text("琥珀色の枠を指で動かせます。2本指で広げたり、せばめたりできます。枠の中が印刷されます。")
                    .font(.title3)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
                GeometryReader { geo in
                    let fit = fitRect(CGSize(width: photo.width, height: photo.height), in: geo.size)
                    PhotoImage(photo: photo, url: model.store.url(for: photo), maxPixel: 2000, showFrame: true, cropOverride: crop)
                        .contentShape(Rectangle())
                        .gesture(dragGesture(fit: fit).simultaneously(with: pinchGesture))
                }
                .padding(.horizontal, 16)
                HStack(spacing: 10) {
                    Button {
                        crop = CropMath.defaultCrop(width: photo.width, height: photo.height)
                    } label: { Label("元に戻す(真ん中)", systemImage: "arrow.counterclockwise") }
                    .buttonStyle(ToolButtonStyle())
                    Button { dismiss() } label: { Label("やめる", systemImage: "xmark") }
                        .buttonStyle(ToolButtonStyle())
                    Button {
                        let def = CropMath.defaultCrop(width: photo.width, height: photo.height)
                        model.store.setCrop(crop == def ? nil : crop, for: photo.id)
                        dismiss()
                    } label: { Label("決める", systemImage: "checkmark") }
                    .buttonStyle(ToolButtonStyle(prominent: true))
                }
                .padding(10)
                .glass(22)
                .frame(maxWidth: 640)
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
            .padding(.top, 8)
            .navigationTitle("切り抜き")
            .navigationBarTitleDisplayMode(.inline)
        }
        .onAppear { crop = photo.effectiveCrop }
        .interactiveDismissDisabled()
    }

    private func dragGesture(fit: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { v in
                guard fit.width > 0, fit.height > 0 else { return }
                let base = dragBase ?? crop
                if dragBase == nil { dragBase = crop }
                crop = CropMath.moved(base, dx: v.translation.width / fit.width, dy: v.translation.height / fit.height,
                                      width: photo.width, height: photo.height)
            }
            .onEnded { _ in dragBase = nil }
    }

    private var pinchGesture: some Gesture {
        MagnifyGesture()
            .onChanged { v in
                let base = pinchBase ?? crop
                if pinchBase == nil { pinchBase = crop }
                crop = CropMath.scaled(base, by: v.magnification, width: photo.width, height: photo.height)
            }
            .onEnded { _ in pinchBase = nil }
    }
}

// MARK: 印刷前の確認の窓(印刷される写真と範囲を必ず出す)

struct ConfirmPrintView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let ids: [String]

    private var photos: [StoredPhoto] { ids.compactMap { model.store.photo(id: $0) } }
    /// 0.21.3(45) NOLI さん「切り抜きは印刷を一度押した後に出して」: 切り抜きはこの画面から開く
    @State private var cropPhoto: StoredPhoto?
    /// 切り抜きを決めたら、点線をすぐ描き直すため
    @State private var storeTick = 0

    // 0.21.3(43) NOLI さん「案1 写真を大きく・右に操作」: 画面いっぱいに写真、右の帯(縦向きでは下)に枚数・色の手直し・ボタン
    var body: some View {
        GeometryReader { g in
            let _ = storeTick
            let wide = g.size.width >= g.size.height
            Group {
                if wide {
                    HStack(spacing: 0) {
                        photoArea
                        Rectangle().fill(Kizai.line).frame(width: 1)
                        panel.frame(width: 300)
                    }
                } else {
                    VStack(spacing: 0) {
                        photoArea
                        Rectangle().fill(Kizai.line).frame(height: 1)
                        bottomPanel.frame(height: min(470, g.size.height * 0.42))
                    }
                }
            }
        }
        .background(Kizai.bgBase.ignoresSafeArea())
        .statusBarHidden(true)
        .onReceive(model.store.$photos) { _ in storeTick &+= 1 }
        .sheet(item: $cropPhoto) { p in
            CropView(photo: p)
                .environmentObject(model)
                .largeSheet()
        }
    }

    // MARK: 写真(できるだけ大きく)

    private var photoArea: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            if photos.count == 1, let p = photos.first {
                PhotoImage(photo: p, url: model.store.url(for: p), maxPixel: 2400)
                    .modifier(TonePreview(tone: model.tone))
                    .padding(12)
            } else {
                // 何枚でも全部が見えるように、入りきらない分は下に並べる
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12)], spacing: 12) {
                        ForEach(Array(photos.enumerated()), id: \.element.id) { i, p in
                            VStack(spacing: 6) {
                                PhotoImage(photo: p, url: model.store.url(for: p), maxPixel: 1200)
                                    .aspectRatio(CGFloat(max(p.width, 1)) / CGFloat(max(p.height, 1)), contentMode: .fit)
                                    .modifier(TonePreview(tone: model.tone))
                                HStack(spacing: 12) {
                                    Text("\(i + 1) 枚目").font(.headline).foregroundStyle(.white)
                                    Button { cropPhoto = p } label: { Label("切り抜き", systemImage: "crop") }
                                        .buttonStyle(ToolButtonStyle(small: true))
                                        .frame(width: 140)
                                }
                            }
                        }
                    }
                    .padding(12)
                }
            }
            NewPhotoBanner()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    // MARK: 右の帯

    /// 横向き: 右の帯に縦一列。縦向き: 下の帯を左右に分け、左に枚数とボタン、右に色の手直し(3つとも隠れないように)
    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    info
                    Divider().overlay(Kizai.line)
                    toneBox
                }
                .padding(20)
            }
            actions
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
        }
        .foregroundStyle(Kizai.textPrimary)
        .background(Kizai.bgPanel)
    }

    private var bottomPanel: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                info
                Spacer(minLength: 0)
                actions
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Rectangle().fill(Kizai.line).frame(width: 1)
            ScrollView {
                toneBox.padding(20)
            }
            .frame(maxWidth: .infinity)
        }
        .foregroundStyle(Kizai.textPrimary)
        .background(Kizai.bgPanel.ignoresSafeArea())
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("印刷の確認").font(.headline).foregroundStyle(Kizai.textSecondary)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("フィルムを").font(.title3.weight(.semibold))
                Text("\(photos.count)").font(Kizai.gauge(30, weight: .bold)).foregroundStyle(Kizai.amberText)
                Text("枚使います").font(.title3.weight(.semibold))
            }
            CompactLevels(printer: model.printer, count: photos.count)
            Text("点線の内側が印刷されます。端の約2%は切れます。")
                .font(.footnote).foregroundStyle(Kizai.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var toneBox: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("色の手直し").font(.headline)
                Spacer()
                Button("元に戻す") {
                    model.toneBrightness = 0; model.toneContrast = 0; model.toneSaturation = 0
                }
                .buttonStyle(ToolButtonStyle(small: true))
                .frame(width: 104)
                .disabled(model.tone.isNeutral)
            }
            // 明るさ・コントラスト・彩度の順(NOLI さん指定)
            ToneStepRow(title: "明るさ", value: $model.toneBrightness)
            ToneStepRow(title: "コントラスト", value: $model.toneContrast)
            ToneStepRow(title: "彩度", value: $model.toneSaturation)
            Text("この印刷だけに使い、印刷が始まると 0 にもどります。写真の色は目安です。")
                .font(.caption).foregroundStyle(Kizai.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var actions: some View {
        VStack(spacing: 10) {
            // 写真の大きさは変えない(NOLI さん)ので、切り抜きは「やめる」と横に並べて帯の中に置く
            HStack(spacing: 10) {
                Button { dismiss() } label: { Label("やめる", systemImage: "xmark") }
                    .buttonStyle(ToolButtonStyle())
                if photos.count == 1, let p = photos.first {
                    Button { cropPhoto = p } label: { Label("切り抜き", systemImage: "crop") }
                        .buttonStyle(ToolButtonStyle())
                }
            }
            ConfirmPrintButton(model: model, printer: model.printer)
        }
    }
}

/// 右の帯に出す、フィルム残りと電池(Link+ の様子が変わったら出し直す)
private struct CompactLevels: View {
    @ObservedObject var printer: PrintService
    let count: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if printer.isReadingInfo {
                Label("フィルム残りを読んでいます", systemImage: "hourglass").font(.subheadline)
            } else if let left = printer.filmLeft {
                Text("残り \(left) 枚 → 印刷後 \(max(left - count, 0)) 枚")
                    .font(Kizai.gauge(17, weight: .semibold))
                    .foregroundStyle(PrinterLevels.film(left) == .critical ? Color.red : Kizai.textPrimary)
                if let b = printer.batteryPercent {
                    Text("電池 \(b)%\(printer.charging ? "・充電中" : "")").font(.subheadline).foregroundStyle(Kizai.textSecondary)
                }
                if left < count {
                    Label(left <= 0 ? "フィルムがありません。交換してから印刷してください"
                          : "フィルムが \(count - left) 枚足りません。\(left) 枚まで印刷して止まります",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("フィルムの残りは、まだ読めていません(印刷を始めると読みます)")
                    .font(.subheadline).foregroundStyle(Kizai.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if PrinterLevels.battery(printer.batteryPercent, charging: printer.charging) == .critical {
                Label("電池が少ないので、途中で止まるかもしれません", systemImage: "battery.25percent")
                    .font(.subheadline).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// 色の手直しの1行(名前、−、値、+)
private struct ToneStepRow: View {
    let title: String
    @Binding var value: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Kizai.textSecondary)
            HStack(spacing: 8) {
                Button { value = max(PrintTone.range.lowerBound, value - 1) } label: { Image(systemName: "minus") }
                    .buttonStyle(ToolButtonStyle(small: true))
                    .frame(width: 64)
                    .disabled(value <= PrintTone.range.lowerBound)
                    .accessibilityLabel("\(title)を下げる")
                Text(value == 0 ? "0" : (value > 0 ? "+\(value)" : "\(value)"))
                    .font(Kizai.gauge(22, weight: .bold))
                    .foregroundStyle(value == 0 ? Kizai.textPrimary : Kizai.amberText)
                    .frame(maxWidth: .infinity)
                Button { value = min(PrintTone.range.upperBound, value + 1) } label: { Image(systemName: "plus") }
                    .buttonStyle(ToolButtonStyle(small: true))
                    .frame(width: 64)
                    .disabled(value >= PrintTone.range.upperBound)
                    .accessibilityLabel("\(title)を上げる")
            }
        }
    }
}

// MARK: 印刷の色の手直し(明るさ・コントラスト・彩度)。ふだんは閉じておき、必要なときだけ開く

/// 見本の絵に、手直しのおおよその見え方をつける(印刷する画像と同じ計算ではないので、目安)
struct TonePreview: ViewModifier {
    let tone: PrintTone

    func body(content: Content) -> some View {
        content
            .brightness(0.012 * Double(tone.brightness))
            .contrast(tone.contrastFactor)
            .saturation(tone.saturationFactor)
    }
}
