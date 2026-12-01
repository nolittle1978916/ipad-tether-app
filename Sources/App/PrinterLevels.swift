import Foundation

/// Link+ のフィルム残りと電池の「段階」。色と赤い警告の決まりをここに集める(数字を変えるときはここだけ直す)。
/// 12/1 の案: フィルム 4枚以上=ふつう / 3枚=少なめ / 2枚=もうすぐ / 1枚以下=本当に少ない
///            電池 50%以上=ふつう / 30〜49%=少なめ / 16〜29%=もうすぐ / 15%以下=本当に少ない
enum LevelStage: Int, Comparable {
    case unknown = -1
    case normal = 0
    case low = 1
    case veryLow = 2
    case critical = 3

    static func < (a: LevelStage, b: LevelStage) -> Bool { a.rawValue < b.rawValue }
}

enum PrinterLevels {
    static let filmLow = 3
    static let filmVeryLow = 2
    static let filmCritical = 1
    static let batteryLow = 49
    static let batteryVeryLow = 29
    static let batteryCritical = 15

    static func film(_ left: Int?) -> LevelStage {
        guard let n = left, n >= 0 else { return .unknown }
        if n <= filmCritical { return .critical }
        if n <= filmVeryLow { return .veryLow }
        if n <= filmLow { return .low }
        return .normal
    }

    /// 充電中は、残りが少なくても「ふつう」の扱い(緑で出す)
    static func battery(_ percent: Int?, charging: Bool) -> LevelStage {
        guard let p = percent, p >= 0 else { return .unknown }
        if charging { return .normal }
        if p <= batteryCritical { return .critical }
        if p <= batteryVeryLow { return .veryLow }
        if p <= batteryLow { return .low }
        return .normal
    }

    /// 赤い警告の帯に出す文。出さないときは nil
    static func warning(film left: Int?, battery percent: Int?, charging: Bool) -> (title: String, detail: String)? {
        let f = film(left) == .critical
        let b = battery(percent, charging: charging) == .critical
        guard f || b else { return nil }
        var parts: [String] = []
        var todo: [String] = []
        if f, let n = left {
            parts.append(n <= 0 ? "フィルムがありません。" : "フィルムがあと \(n) 枚です。")
            todo.append(n <= 0 ? "フィルムを交換してください" : "交換のフィルムを用意してください")
        }
        if b, let p = percent {
            parts.append("電池が \(p)% です。")
            todo.append("Link+ を充電してください")
        }
        return (parts.joined(), todo.joined(separator: "。") + "。")
    }

    /// 警告を「あとで」で隠したあと、また出すかどうかを決めるための目印(減ったら変わる)
    static func warningKey(film left: Int?, battery percent: Int?, charging: Bool) -> String {
        let f = film(left) == .critical ? "f\(left ?? -1)" : ""
        let b = battery(percent, charging: charging) == .critical ? "b\((percent ?? 0) / 5)" : ""
        return f + b
    }
}
