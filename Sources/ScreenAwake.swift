import UIKit

/// 画面を自動で暗くしない(自動ロックしない)設定を、いくつもの部品で取り合わないための係。
/// どれか1つでも「起こしておいて」と頼んでいる間は、自動ロックを止めておく。
/// (前の版では、印刷テストが終わると自動ロックが戻り、テスト7を動かしていても画面が消える作りだった)
@MainActor
enum ScreenAwake {
    private static var holders = Set<String>()

    static func hold(_ who: String) {
        holders.insert(who)
        UIApplication.shared.isIdleTimerDisabled = true
    }

    static func release(_ who: String) {
        holders.remove(who)
        UIApplication.shared.isIdleTimerDisabled = !holders.isEmpty
    }
}
