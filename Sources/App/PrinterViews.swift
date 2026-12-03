import SwiftUI

/// 段階ごとの色(文字の色・背景の色)
extension LevelStage {
    var textColor: Color {
        switch self {
        case .unknown: return .gray
        case .normal: return .primary
        case .low: return .yellow
        case .veryLow: return .orange
        case .critical: return .white
        }
    }

    var fillColor: Color {
        switch self {
        case .unknown, .normal: return .clear
        case .low: return Color.yellow.opacity(0.22)
        case .veryLow: return Color.orange.opacity(0.25)
        case .critical: return .red
        }
    }
}

/// 上の帯の「Link+ フィルム N 枚 / 電池 N%」。押すと読み直す
struct PrinterStatusPill: View {
    @ObservedObject var printer: PrintService
    /// 右の細い列に入れるとき(案A): 縦に並べる
    var compact = false

    var body: some View {
        Button {
            printer.refreshInfo()
        } label: {
            content
            .padding(.horizontal, compact ? 10 : 12)
            .padding(.vertical, 6)
            .frame(maxWidth: compact ? .infinity : nil, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(anyCritical ? Color.red.opacity(0.28) : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(anyCritical ? Color.clear : Kizai.line, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(printer.isRunning)
        .accessibilityLabel("Link+ の状態。押すと読み直します")
    }

    @ViewBuilder
    private var content: some View {
        if compact {
            VStack(alignment: .leading, spacing: 4) {
                TText("Link+").font(.subheadline.weight(.bold))
                if printer.isReadingInfo {
                    ProgressView().controlSize(.small)
                    TText("読んでいます").font(.caption)
                } else if printer.filmLeft == nil && printer.batteryPercent == nil {
                    TText(printer.infoError.isEmpty ? "—" : "見つかりません").font(.caption).foregroundStyle(.gray)
                } else {
                    filmChip(.subheadline.weight(.semibold), pad: 4)
                    batteryChip(.subheadline.weight(.semibold), pad: 4)
                }
            }
        } else {
            HStack(spacing: 8) {
                TText("Link+").font(.headline)
                if printer.isReadingInfo {
                    ProgressView().controlSize(.small)
                    TText("読んでいます").font(.subheadline)
                } else if printer.filmLeft == nil && printer.batteryPercent == nil {
                    TText(printer.infoError.isEmpty ? "—" : "見つかりません(押すと読み直します)")
                        .font(.subheadline)
                        .foregroundStyle(.gray)
                } else {
                    filmChip
                    batteryChip
                    if let d = printer.infoDate {
                        TimelineView(.periodic(from: .now, by: 30)) { ctx in
                            TText(ago(d, now: ctx.date))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private var anyCritical: Bool {
        PrinterLevels.film(printer.filmLeft) == .critical
            || PrinterLevels.battery(printer.batteryPercent, charging: printer.charging) == .critical
    }

    private var filmChip: some View { filmChip(.headline, pad: 8) }
    private var batteryChip: some View { batteryChip(.headline, pad: 8) }

    private func filmChip(_ f: Font, pad: CGFloat) -> some View {
        let st = PrinterLevels.film(printer.filmLeft)
        let text = printer.filmLeft.map { $0 <= 0 ? "フィルムなし" : (pad < 8 ? "フィルム\($0)枚" : "フィルム \($0) 枚") } ?? "フィルム ?"
        return TText(text)
            .font(f)
            .foregroundStyle(st.textColor)
            .padding(.horizontal, pad).padding(.vertical, 2)
            .background(Capsule().fill(st.fillColor))
    }

    private func batteryChip(_ f: Font, pad: CGFloat) -> some View {
        let st = PrinterLevels.battery(printer.batteryPercent, charging: printer.charging)
        let p = printer.batteryPercent
        let icon = printer.charging ? "bolt.fill" : batteryIcon(p)
        return HStack(spacing: 4) {
            TIcon(icon)
            TText(p.map { "\($0)%" } ?? "?")
        }
        .font(f)
        .foregroundStyle(printer.charging ? Color.green : st.textColor)
        .padding(.horizontal, pad).padding(.vertical, 2)
        .background(Capsule().fill(printer.charging ? Color.clear : st.fillColor))
    }

    private func batteryIcon(_ p: Int?) -> String {
        guard let p = p else { return "battery.0percent" }
        if p >= 88 { return "battery.100percent" }
        if p >= 63 { return "battery.75percent" }
        if p >= 38 { return "battery.50percent" }
        if p >= 13 { return "battery.25percent" }
        return "battery.0percent"
    }

    private func ago(_ d: Date, now: Date) -> String {
        let m = Int(now.timeIntervalSince(d) / 60)
        return m < 1 ? "いま" : "\(m)分前"
    }
}

/// 本当に少ないときの赤い帯。「あとで」で隠せる(さらに減ったら、また出る)
struct LowLevelBanner: View {
    @ObservedObject var model: AppModel
    @ObservedObject var printer: PrintService

    var body: some View {
        let key = PrinterLevels.warningKey(film: printer.filmLeft, battery: printer.batteryPercent, charging: printer.charging)
        if let w = PrinterLevels.warning(film: printer.filmLeft, battery: printer.batteryPercent, charging: printer.charging),
           key != model.dismissedWarningKey {
            HStack(spacing: 16) {
                TIcon("exclamationmark.triangle.fill")
                    .font(.system(size: 32))
                VStack(alignment: .leading, spacing: 2) {
                    // 縦向き(回した画面)では縦書きになるので、長い文は折り返す
                    TText(w.title, wrapAt: 16).font(.title3.bold())
                    TText(w.detail, wrapAt: 22).font(.subheadline)
                }
                Spacer()
                Button { model.dismissedWarningKey = key } label: { TText("あとで") }
                    .font(.headline)
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.25)))
                    .buttonStyle(.plain)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 22).padding(.vertical, 14)
            .frame(maxWidth: .infinity)
            .background(Color(red: 0.84, green: 0, blue: 0.08))
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

/// 印刷ボタン(フィルムが 0 枚と分かっているときは押せない)
struct PrintButton: View {
    @ObservedObject var model: AppModel
    @ObservedObject var printer: PrintService
    let ids: [String]
    var title: String?

    var body: some View {
        Button {
            model.requestPrint(ids)
        } label: {
            Label(printer.filmLeft == 0 ? "フィルムがありません"
                  : (title ?? (model.simpleMode ? "シンプルで印刷(確認用)" : "Design Print で印刷")),
                  systemImage: "printer.fill")
        }
        .buttonStyle(BigButtonStyle(prominent: true))
        .disabled(ids.isEmpty || printer.filmLeft == 0 || printer.isRunning)
    }
}

/// 印刷の確認の窓に出す、フィルム残りと電池
struct ConfirmLevelsView: View {
    @ObservedObject var printer: PrintService
    let count: Int

    var body: some View {
        VStack(spacing: 6) {
            if printer.isReadingInfo {
                Label("Link+ のフィルム残りと電池を読んでいます", systemImage: "hourglass").font(.headline)
            } else if let left = printer.filmLeft {
                let batt = printer.batteryPercent.map { "電池 \($0)%\(printer.charging ? "・充電中" : "")" } ?? ""
                // 仕様書 v2.1 画面7: 印刷後の残りまで見せる
                Text("残りフィルム \(left) 枚 → 印刷後 \(max(left - count, 0)) 枚")
                    .font(Kizai.gauge(20, weight: .semibold))
                    .foregroundStyle(PrinterLevels.film(left) == .critical ? Color.red : Kizai.textPrimary)
                if !batt.isEmpty {
                    Text(batt).font(.subheadline).foregroundStyle(Kizai.textSecondary)
                }
                if left < count {
                    Label(left <= 0 ? "フィルムがありません。交換してから印刷してください"
                          : "フィルムが \(count - left) 枚足りません。\(left) 枚まで印刷して止まります",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.headline)
                }
            } else {
                Text("フィルムの残りはまだ読めていません(印刷を始めると読みます)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if PrinterLevels.battery(printer.batteryPercent, charging: printer.charging) == .critical {
                Label("電池が少ないので、途中で止まるかもしれません", systemImage: "battery.25percent")
                    .foregroundStyle(.red)
                    .font(.headline)
            }
        }
        .multilineTextAlignment(.center)
    }
}

/// 確認の窓の「印刷する」(フィルム 0 枚と分かっていれば押せない)
struct ConfirmPrintButton: View {
    @ObservedObject var model: AppModel
    @ObservedObject var printer: PrintService

    var body: some View {
        Button {
            model.confirmPrint()
        } label: {
            Label("印刷する", systemImage: "printer.fill")
        }
        .buttonStyle(ToolButtonStyle(prominent: true))
        .disabled(printer.filmLeft == 0)
    }
}

/// 上の帯のすぐ下の行: 左にカメラの状態、その右に Link+ のフィルム残りと電池
struct StatusStrip: View {
    @ObservedObject var camera: CameraService
    @ObservedObject var printer: PrintService

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                CameraStatusPill(camera: camera)
                PrinterStatusPill(printer: printer)
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 8) {
                CameraStatusPill(camera: camera)
                PrinterStatusPill(printer: printer)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }
}
