import Foundation

/// 案1: 答えを待つ間だけアプリを裏で動かし続け、数秒ごとに表示中の通知と見比べる。
/// バンドからの削除では customDismissAction の知らせが来ないため（実機で確認済み）。
public enum WatchPlan {
    /// 質問を出してから見張る長さ（秒）
    public static let window: TimeInterval = 10 * 60
    /// 見比べる間隔（秒）
    public static let interval: TimeInterval = 3

    /// 見張りを終える時刻。答えの決まっていない質問のうち、最後に出したものから `window` 後。なければ nil。
    public static func deadline(for questions: [ChoiceQuestion]) -> Date? {
        questions.filter { $0.decided == nil }.map { $0.postedAt + window }.max()
    }

    public static func shouldWatch(_ questions: [ChoiceQuestion], now: Date) -> Bool {
        guard let deadline = deadline(for: questions) else { return false }
        return now < deadline
    }

    /// 見比べてよい質問か。出している最中（まだ届いていない選択肢がある間）は、消えたと誤って判断しないよう除く。
    public static func canCompare(_ question: ChoiceQuestion, postingIDs: Set<String>) -> Bool {
        question.decided == nil && !postingIDs.contains(question.id)
    }
}
