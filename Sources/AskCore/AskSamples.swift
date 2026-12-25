import Foundation

/// 試験用の質問。実際の質問は後で別の経路から受け取る。
public enum AskSamples {
    public struct Sample: Identifiable, Equatable, Sendable {
        public let id: String
        public let title: String
        public let text: String
        public let choices: [String]
    }

    public static let all: [Sample] = [
        Sample(id: "short", title: "短い 2 択", text: "明日の打ち合わせは何時にしますか？", choices: ["10時", "14時"]),
        Sample(id: "four", title: "4 択", text: "週末の買い物リストに「牛乳」を追加しておきますか？それとも今日の帰りに買うよう通知しますか？",
               choices: ["リストに追加", "帰りに通知", "両方", "しない"]),
        Sample(id: "long", title: "長い文", text: """
            プルリクエストのレビューで指摘が3件ありました。1件目は変数名、2件目はテストの追加、3件目はエラー処理の抜けです。\
            すべて直してから再レビューを依頼しますか？それとも急ぎの3件目だけ直して先にマージしますか？\
            直す範囲によっては今日中に終わらない可能性があります。
            """, choices: ["全部直す", "3件目だけ直す", "相談したい"])
    ]

    /// 届く長さの上限を調べるための質問。日本語 `length` 文字で、選択肢は 4 つとも上限の長さ。
    public static func lengthProbe(length: Int) -> (text: String, choices: [String]) {
        let pattern = Array("長さの試験です。この文が最後まで表示されていれば届いています。")
        let body = (0..<max(1, length - 6)).map { String(pattern[$0 % pattern.count]) }.joined()
        let text = String(format: "%03d字:", min(length, 999)) + body
        let choice = String(repeating: "選", count: AskProtocol.maxChoice - 2)
        return (String(text.prefix(length)), AskProtocol.marks.map { $0 + ":" + choice })
    }

    /// 質問ごとの ID（時刻と連番、32 文字以内）
    public static func makeID(now: Date = Date(), sequence: Int) -> String {
        let seconds = Int(now.timeIntervalSince1970)
        return "q\(seconds)-\(sequence % 1000)"
    }
}
