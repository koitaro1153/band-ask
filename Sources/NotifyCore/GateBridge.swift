import Foundation

/// Gate（ai-dev の approvals）のカードを、バンドに出す選択肢の質問に置き換える。
/// 画面: GET /api/cards、回答: POST /api/answers（Tailscale のログイン名で本人確認）。
public enum GateBridge {
    /// GET /api/cards の 1 件（使う項目だけ）
    public struct Card: Decodable, Equatable, Sendable {
        public struct Option: Decodable, Equatable, Sendable {
            public let id: String
            public let label: String

            public init(id: String, label: String) {
                self.id = id
                self.label = label
            }
        }

        public let id: String
        public let type: String
        public let title: String
        public let body: String?
        public let options: [Option]?
        public let urgent: Bool?

        public init(id: String, type: String, title: String, body: String? = nil,
                    options: [Option]? = nil, urgent: Bool? = nil) {
            self.id = id
            self.type = type
            self.title = title
            self.body = body
            self.options = options
            self.urgent = urgent
        }
    }

    public struct CardList: Decodable, Sendable {
        public let cards: [Card]
    }

    /// 選択肢ごとの Gate への答え
    public struct Answer: Codable, Equatable, Sendable {
        public let decision: String
        public let option: String?

        public static func choose(_ option: String) -> Self { Self(decision: "choose", option: option) }
        public static let approve = Self(decision: "approve", option: nil)
        public static let reject = Self(decision: "reject", option: nil)
    }

    /// バンドに出す形
    public struct BandQuestion: Equatable, Sendable {
        public let cardID: String
        public let text: String
        public let choices: [String]
        public let answers: [Answer]
    }

    /// バンドに出せるカードだけを置き換える。
    /// 出さない: 見た目（visual、画像を見る必要がある）、選択肢が 5 個以上、知らない種類。
    public static func bandQuestion(for card: Card) -> BandQuestion? {
        guard card.id.range(of: "^[a-f0-9]{16}$", options: .regularExpression) != nil else { return nil }
        let text = [card.title, card.body].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: "\n")
        switch card.type {
        case "choice":
            guard let options = card.options, ChoiceNotifications.choiceRange.contains(options.count) else { return nil }
            return BandQuestion(cardID: card.id, text: text, choices: options.map(\.label),
                                answers: options.map { .choose($0.id) })
        case "permission":
            return BandQuestion(cardID: card.id, text: text, choices: ["許可", "却下"], answers: [.approve, .reject])
        case "report":
            return BandQuestion(cardID: card.id, text: text, choices: ["確認済み", "問題あり"], answers: [.approve, .reject])
        default:
            return nil
        }
    }

    /// POST /api/answers の本文
    public static func answerBody(cardID: String, answer: Answer) throws -> Data {
        struct Entry: Encodable { let id: String; let answer: Answer }
        struct Body: Encodable { let answers: [Entry] }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(Body(answers: [Entry(id: cardID, answer: answer)]))
    }

    /// POST /api/answers の結果
    public enum Delivery: Equatable, Sendable {
        /// 受け付けられた
        case accepted
        /// もう決まっている（Gate の画面で答えた、取り消された、見つからない）ので送り直さない
        case settledElsewhere(String)
        /// 形が違うと言われた（送り直しても通らない）
        case rejected(String)
        /// 送り直す（つながらない、サーバーの不具合など）
        case retry
    }

    public static func delivery(status: Int, body: Data) -> Delivery {
        struct Result: Decodable { let ok: Bool; let error: String? }
        struct Results: Decodable { let results: [Result] }
        guard status == 200, let result = (try? JSONDecoder().decode(Results.self, from: body))?.results.first else {
            return (400..<500).contains(status) && status != 429 ? .rejected("HTTP \(status)") : .retry
        }
        if result.ok { return .accepted }
        switch result.error {
        case "answered", "cancelled", "not_found": return .settledElsewhere(result.error ?? "")
        default: return .rejected(result.error ?? "不明")
        }
    }
}

/// 待ち受けモード: オンの間は裏で動き続け、Gate からカードを取りに行く。
public enum StandbyPlan {
    /// 上限（8 時間）。過ぎたら自動でオフ。
    public static let maxDuration: TimeInterval = 8 * 60 * 60
    /// Gate にカードを取りに行く間隔（秒）
    public static let pollInterval: TimeInterval = 5

    public static func shouldContinue(startedAt: Date, now: Date) -> Bool {
        now.timeIntervalSince(startedAt) < maxDuration
    }

    /// Gate の一覧から消えた（ほかで答えた・取り消した）のに、こちらではまだ決まっていない質問
    public static func vanished(local: [ChoiceQuestion], gateCardIDs: Set<String>, pendingCardIDs: Set<String>) -> [String] {
        local.filter { $0.decided == nil && gateCardIDs.contains($0.id) && !pendingCardIDs.contains($0.id) }.map(\.id)
    }

    /// まだバンドに出していない、新しいカード
    public static func newCards(_ cards: [GateBridge.Card], known: Set<String>) -> [GateBridge.BandQuestion] {
        cards.filter { !known.contains($0.id) }.compactMap(GateBridge.bandQuestion(for:))
    }
}
