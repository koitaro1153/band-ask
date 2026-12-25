import Foundation

/// iPhone とバンドの質問アプリの間のメッセージ（版 1）。バンド側は `band/src/common/ask.js`。
///
/// iPhone → バンド
///   質問:     {"v":1,"t":"q","id":"q-1","q":"質問文","c":["選択肢1","選択肢2"]}
///   取り消し: {"v":1,"t":"x","id":"q-1"}
/// バンド → iPhone
///   表示した: {"v":1,"t":"r","id":"q-1"}
///   答え:     {"v":1,"t":"a","id":"q-1","i":0}   i は選択肢の番号（0 から）
public enum AskProtocol {
    public static let version = 1
    public static let packageName = "dev.bandask.ask"
    public static let maxQuestion = 400
    public static let maxChoice = 40
    public static let choiceRange = 2...4
    public static let marks = ["A", "B", "C", "D"]
}

public struct AskQuestion: Equatable, Sendable {
    public enum Invalid: Error, Equatable {
        case id, emptyQuestion, questionTooLong(Int), choiceCount(Int), emptyChoice(Int), choiceTooLong(Int)
    }

    public let id: String
    public let text: String
    public let choices: [String]

    /// バンド側と同じ条件で確かめる。通る値だけが作れる。
    public init(id: String, text: String, choices: [String]) throws {
        guard id.range(of: "^[A-Za-z0-9_-]{1,32}$", options: .regularExpression) != nil else { throw Invalid.id }
        // バンドの JavaScript は UTF-16 の長さで数えるので、こちらもそれに合わせる
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Invalid.emptyQuestion }
        guard text.utf16.count <= AskProtocol.maxQuestion else { throw Invalid.questionTooLong(text.utf16.count) }
        guard AskProtocol.choiceRange.contains(choices.count) else { throw Invalid.choiceCount(choices.count) }
        for (index, choice) in choices.enumerated() {
            guard !choice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Invalid.emptyChoice(index) }
            guard choice.utf16.count <= AskProtocol.maxChoice else { throw Invalid.choiceTooLong(index) }
        }
        self.id = id
        self.text = text
        self.choices = choices
    }

    /// バンドへ送る JSON（UTF-8）
    public func encoded() throws -> Data {
        try Self.encoder.encode(Wire(v: AskProtocol.version, t: "q", id: id, q: text, c: choices))
    }

    public static func cancel(id: String) throws -> Data {
        try encoder.encode(Wire(v: AskProtocol.version, t: "x", id: id, q: nil, c: nil))
    }

    private struct Wire: Encodable {
        let v: Int
        let t: String
        let id: String
        let q: String?
        let c: [String]?
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()
}

/// バンドから届く返事
public enum AskReply: Equatable, Sendable {
    case shown(id: String)
    case answer(id: String, index: Int)

    public var id: String {
        switch self {
        case .shown(let id), .answer(let id, _): return id
        }
    }

    /// 読めないものは nil（バンドは同じ通り道で他の形を送らないが、念のため）
    public static func decode(_ data: Data) -> AskReply? {
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data),
              wire.v == AskProtocol.version, !wire.id.isEmpty else { return nil }
        switch wire.t {
        case "r": return .shown(id: wire.id)
        case "a":
            guard let index = wire.i, (0..<AskProtocol.choiceRange.upperBound).contains(index) else { return nil }
            return .answer(id: wire.id, index: index)
        default: return nil
        }
    }

    private struct Wire: Decodable {
        let v: Int
        let t: String
        let id: String
        let i: Int?
    }
}
