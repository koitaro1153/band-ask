import AskCore
import Foundation
import XCTest

final class AskProtocolTests: XCTestCase {
    func testEncodesQuestionInTheBandFormat() throws {
        let question = try AskQuestion(id: "q-1", text: "晴れますか？", choices: ["はい", "いいえ"])
        let json = String(decoding: try question.encoded(), as: UTF8.self)
        XCTAssertEqual(json, #"{"c":["はい","いいえ"],"id":"q-1","q":"晴れますか？","t":"q","v":1}"#)
        XCTAssertEqual(String(decoding: try AskQuestion.cancel(id: "q-1"), as: UTF8.self), #"{"id":"q-1","t":"x","v":1}"#)
    }

    func testRejectsWhatTheBandWouldRejectInTheSameWay() {
        func invalid(_ id: String = "q", _ text: String = "質問", _ choices: [String] = ["a", "b"]) -> AskQuestion.Invalid? {
            do { _ = try AskQuestion(id: id, text: text, choices: choices); return nil }
            catch { return error as? AskQuestion.Invalid }
        }
        XCTAssertEqual(invalid(""), .id)
        XCTAssertEqual(invalid("a b"), .id)
        XCTAssertEqual(invalid(String(repeating: "x", count: 33)), .id)
        XCTAssertEqual(invalid("q", "  \n"), .emptyQuestion)
        XCTAssertEqual(invalid("q", String(repeating: "あ", count: 401)), .questionTooLong(401))
        XCTAssertEqual(invalid("q", "質問", ["一つ"]), .choiceCount(1))
        XCTAssertEqual(invalid("q", "質問", ["1", "2", "3", "4", "5"]), .choiceCount(5))
        XCTAssertEqual(invalid("q", "質問", ["ok", " "]), .emptyChoice(1))
        XCTAssertEqual(invalid("q", "質問", ["ok", String(repeating: "い", count: 41)]), .choiceTooLong(1))
        // 絵文字は UTF-16 で 2 つと数える（バンドの JavaScript と同じ）
        XCTAssertEqual(invalid("q", String(repeating: "😀", count: 201)), .questionTooLong(402))
        XCTAssertNil(invalid("q", String(repeating: "あ", count: 400), ["1", "2", "3", String(repeating: "い", count: 40)]))
    }

    func testDecodesReplies() {
        XCTAssertEqual(AskReply.decode(Data(#"{"v":1,"t":"r","id":"q-1"}"#.utf8)), .shown(id: "q-1"))
        XCTAssertEqual(AskReply.decode(Data(#"{"v":1,"t":"a","id":"q-1","i":3}"#.utf8)), .answer(id: "q-1", index: 3))
        for bad in [#"{"v":2,"t":"r","id":"q"}"#, #"{"v":1,"t":"a","id":"q"}"#, #"{"v":1,"t":"a","id":"q","i":4}"#,
                    #"{"v":1,"t":"a","id":"q","i":-1}"#, #"{"v":1,"t":"z","id":"q"}"#, #"{"v":1,"t":"r","id":""}"#,
                    #"{"ack":3}"#, "not json"] {
            XCTAssertNil(AskReply.decode(Data(bad.utf8)), bad)
        }
    }

    func testSamplesAndLengthProbesAreValid() throws {
        for (index, sample) in AskSamples.all.enumerated() {
            _ = try AskQuestion(id: "s\(index)", text: sample.text, choices: sample.choices)
        }
        for length in [50, 100, 200, 300, 400] {
            let probe = AskSamples.lengthProbe(length: length)
            let question = try AskQuestion(id: "len\(length)", text: probe.text, choices: probe.choices)
            XCTAssertEqual(question.text.utf16.count, length - 1)
            XCTAssertTrue(question.text.hasPrefix(String(format: "%03d字:", length)))
            XCTAssertEqual(question.choices.map(\.count), [40, 40, 40, 40])
        }
        XCTAssertLessThanOrEqual(AskSamples.makeID(now: Date(timeIntervalSince1970: 4_000_000_000), sequence: 123_456).count, 32)
    }
}

final class AskTraceTests: XCTestCase {
    func testRecordsShownAndAnswerOnce() throws {
        let question = try AskQuestion(id: "q-1", text: "質問", choices: ["はい", "いいえ"])
        var trace = AskTrace(question: question, bytes: 80, sentAt: 10)
        XCTAssertFalse(trace.apply(.shown(id: "other"), at: 10.1))
        XCTAssertTrue(trace.apply(.shown(id: "q-1"), at: 10.25))
        XCTAssertTrue(trace.apply(.shown(id: "q-1"), at: 11))
        XCTAssertFalse(trace.apply(.answer(id: "q-1", index: 2), at: 12))
        XCTAssertTrue(trace.apply(.answer(id: "q-1", index: 1), at: 14.5))
        XCTAssertTrue(trace.apply(.answer(id: "q-1", index: 0), at: 20))
        XCTAssertEqual(trace.shownDelay ?? 0, 0.25, accuracy: 1e-9)
        XCTAssertEqual(trace.answerDelay ?? 0, 4.5, accuracy: 1e-9)
        XCTAssertEqual(trace.answerText, "B いいえ")
        XCTAssertEqual(trace.summary, "q-1 / 2字/2択 / 80B / 表示 0.25秒 / 答え 4.50秒 / B いいえ")
    }

    func testAnAnswerWithoutShownStillCounts() throws {
        let question = try AskQuestion(id: "q-1", text: "質問", choices: ["はい", "いいえ"])
        var trace = AskTrace(question: question, bytes: 80, sentAt: 0)
        XCTAssertEqual(trace.summary, "q-1 / 2字/2択 / 80B / 表示 未確認 / 答え 未着")
        _ = trace.apply(.answer(id: "q-1", index: 0), at: 3)
        XCTAssertEqual(trace.shownDelay, 3)
        XCTAssertEqual(trace.answer, 0)
    }
}
