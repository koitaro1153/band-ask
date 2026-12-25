import Foundation

/// 1 つの質問について、送ってから答えが届くまでを記録する。
public struct AskTrace: Equatable, Sendable {
    public let question: AskQuestion
    public let bytes: Int
    public let sentAt: TimeInterval
    public private(set) var shownAt: TimeInterval?
    public private(set) var answeredAt: TimeInterval?
    public private(set) var answer: Int?

    public init(question: AskQuestion, bytes: Int, sentAt: TimeInterval) {
        self.question = question
        self.bytes = bytes
        self.sentAt = sentAt
    }

    /// 返事を当てはめる。別の質問の返事なら false。
    public mutating func apply(_ reply: AskReply, at time: TimeInterval) -> Bool {
        guard reply.id == question.id else { return false }
        switch reply {
        case .shown:
            if shownAt == nil { shownAt = time }
        case .answer(_, let index):
            guard index < question.choices.count else { return false }
            if shownAt == nil { shownAt = time }
            if answeredAt == nil {
                answeredAt = time
                answer = index
            }
        }
        return true
    }

    public var shownDelay: TimeInterval? { shownAt.map { $0 - sentAt } }
    public var answerDelay: TimeInterval? { answeredAt.map { $0 - sentAt } }

    public var answerText: String? {
        answer.map { AskProtocol.marks[$0] + " " + question.choices[$0] }
    }

    /// 記録用の 1 行
    public var summary: String {
        var parts = ["\(question.id)", "\(question.text.utf16.count)字/\(question.choices.count)択", "\(bytes)B"]
        parts.append(shownDelay.map { "表示 " + Self.seconds($0) } ?? "表示 未確認")
        parts.append(answerDelay.map { "答え " + Self.seconds($0) } ?? "答え 未着")
        if let answerText { parts.append(answerText) }
        return parts.joined(separator: " / ")
    }

    public static func seconds(_ value: TimeInterval) -> String { String(format: "%.2f秒", value) }
}
