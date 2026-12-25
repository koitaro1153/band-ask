import Foundation

/// 案C: 選択肢ごとに通知を出し、バンドで「消去」された 1 件を答えとみなす。
public enum ChoiceNotifications {
    public static let categoryID = "bandask.choice"
    public static let marks = ["A", "B", "C", "D"]
    public static let choiceRange = 2...4
    /// 本文に入れる質問の頭の長さ
    public static let excerptLength = 60

    public struct Request: Equatable, Sendable {
        public let identifier: String
        public let title: String
        public let body: String
        public let threadIdentifier: String
        public let index: Int
    }

    /// 出す通知。バンドは新しい順に並ぶので、D → C → B → A の順で返す（最後に出す A が一番上）。
    public static func requests(questionID: String, text: String, choices: [String]) -> [Request] {
        let excerpt = text.count > excerptLength ? String(text.prefix(excerptLength)) + "…" : text
        return choices.indices.reversed().map { index in
            Request(identifier: identifier(questionID: questionID, index: index),
                    title: marks[index] + "｜" + choices[index],
                    body: "これを消すと \(marks[index]) で回答：" + excerpt,
                    threadIdentifier: questionID,
                    index: index)
        }
    }

    public static func identifier(questionID: String, index: Int) -> String { "\(questionID).\(index)" }

    /// 通知の ID から (質問 ID, 番号) を読む
    public static func parse(_ identifier: String) -> (questionID: String, index: Int)? {
        guard let dot = identifier.lastIndex(of: "."),
              let index = Int(identifier[identifier.index(after: dot)...]),
              marks.indices.contains(index) else { return nil }
        let questionID = String(identifier[..<dot])
        return questionID.isEmpty ? nil : (questionID, index)
    }
}

/// 1 つの質問について、消された通知から答えを決める。
public struct ChoiceQuestion: Codable, Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        /// まだ決まらない（消されていない、または様子見の間）
        case waiting
        case answered(index: Int)
        /// 短い間に 2 件以上消えた（「すべて消去」など）ので答えにしない
        case clearedAll
        /// 一覧と見比べたが、どれか 1 つに決められない
        case ambiguous(missing: [Int])
    }

    public struct Dismissal: Codable, Equatable, Sendable {
        public let index: Int
        public let at: Date
        public let source: Source
    }

    public enum Source: String, Codable, Sendable {
        /// customDismissAction で iOS から届いた
        case dismissAction
        /// 表示中の通知の一覧と見比べて見つけた
        case comparison
    }

    /// 2 件目が来るか様子を見る時間（秒）。この間に 2 件以上消えたら「すべて消去」とみなす。
    public static let settleSeconds: TimeInterval = 2

    public let id: String
    public let text: String
    public let choices: [String]
    public let postedAt: Date
    public private(set) var dismissals: [Dismissal] = []
    public private(set) var decided: Decided?

    public enum Decided: Codable, Equatable, Sendable {
        case answered(Int), clearedAll, ambiguous([Int])
    }

    public init(id: String, text: String, choices: [String], postedAt: Date) {
        self.id = id
        self.text = text
        self.choices = choices
        self.postedAt = postedAt
    }

    /// 消された知らせを記録する。同じ番号の 2 回目や、決まった後の知らせは記録だけで答えは変えない。
    public mutating func dismissed(index: Int, at time: Date, source: Source) {
        guard choices.indices.contains(index), !dismissals.contains(where: { $0.index == index }) else { return }
        dismissals.append(Dismissal(index: index, at: time, source: source))
    }

    /// 表示中の通知の一覧（この質問の分）と見比べ、消えたものを記録する。
    public mutating func compare(deliveredIndices: Set<Int>, at time: Date) {
        for index in choices.indices where !deliveredIndices.contains(index) {
            dismissed(index: index, at: time, source: .comparison)
        }
    }

    /// 今の時点の判断。決まったら固定する。
    public mutating func decide(now: Date) -> Outcome {
        if let decided { return Self.outcome(decided) }
        guard let first = dismissals.min(by: { $0.at < $1.at }) else { return .waiting }
        let fromAction = dismissals.filter { $0.source == .dismissAction }
        let fromComparison = dismissals.filter { $0.source == .comparison }

        // 一覧との見比べだけで分かった場合は、時刻で「すべて消去」を見分けられない
        if fromAction.isEmpty {
            let missing = fromComparison.map(\.index).sorted()
            decided = missing.count == 1 ? .answered(missing[0])
                : missing.count == choices.count ? .clearedAll : .ambiguous(missing)
            return Self.outcome(decided!)
        }

        let window = dismissals.filter { $0.at.timeIntervalSince(first.at) <= Self.settleSeconds }
        if window.count >= 2 {
            decided = .clearedAll
        } else if now.timeIntervalSince(first.at) >= Self.settleSeconds {
            decided = .answered(first.index)
        } else {
            return .waiting
        }
        return Self.outcome(decided!)
    }

    /// 答えが決まった後に消す、残りの選択肢の通知
    public var remainingIdentifiers: [String] {
        choices.indices.filter { index in !dismissals.contains { $0.index == index } }
            .map { ChoiceNotifications.identifier(questionID: id, index: $0) }
    }

    private static func outcome(_ decided: Decided) -> Outcome {
        switch decided {
        case .answered(let index): return .answered(index: index)
        case .clearedAll: return .clearedAll
        case .ambiguous(let missing): return .ambiguous(missing: missing)
        }
    }
}
