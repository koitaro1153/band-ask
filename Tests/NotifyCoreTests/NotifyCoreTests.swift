import Foundation
import NotifyCore
import XCTest

final class ChoiceNotificationsTests: XCTestCase {
    func testPostsChoicesInReverseOrderWithMarks() {
        let requests = ChoiceNotifications.requests(questionID: "q1", text: "明日の打ち合わせは何時にしますか？",
                                                    choices: ["10時", "14時", "あとで"])
        XCTAssertEqual(requests.map(\.identifier), ["q1.2", "q1.1", "q1.0"])
        XCTAssertEqual(requests.map(\.title), ["C｜あとで", "B｜14時", "A｜10時"])
        XCTAssertEqual(requests.last?.body, "これを消すと A で回答：明日の打ち合わせは何時にしますか？")
        XCTAssertEqual(Set(requests.map(\.threadIdentifier)), ["q1"])
    }

    func testShortensLongQuestionsInTheBody() {
        let text = String(repeating: "あ", count: 100)
        let body = ChoiceNotifications.requests(questionID: "q", text: text, choices: ["a", "b"])[0].body
        XCTAssertTrue(body.hasSuffix(String(repeating: "あ", count: 60) + "…"))
    }

    func testParsesIdentifiers() {
        XCTAssertEqual(ChoiceNotifications.parse("q1766650000-1.3")?.questionID, "q1766650000-1")
        XCTAssertEqual(ChoiceNotifications.parse("q1.3")?.index, 3)
        for bad in ["q1", "q1.4", "q1.-1", ".1", "q1.x", ""] {
            XCTAssertNil(ChoiceNotifications.parse(bad), bad)
        }
    }
}

final class ChoiceQuestionTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private func question() -> ChoiceQuestion {
        ChoiceQuestion(id: "q1", text: "質問", choices: ["A案", "B案", "C案"], postedAt: t0)
    }

    func testOneDismissalBecomesTheAnswerAfterTheSettleTime() {
        var q = question()
        XCTAssertEqual(q.decide(now: t0), .waiting)
        q.dismissed(index: 1, at: t0 + 10, source: .dismissAction)
        XCTAssertEqual(q.decide(now: t0 + 11), .waiting)
        XCTAssertEqual(q.decide(now: t0 + 12), .answered(index: 1))
        XCTAssertEqual(q.remainingIdentifiers, ["q1.0", "q1.2"])
        // 決まった後に別の通知が消えても答えは変わらない
        q.dismissed(index: 0, at: t0 + 13, source: .dismissAction)
        XCTAssertEqual(q.decide(now: t0 + 14), .answered(index: 1))
    }

    func testSeveralDismissalsInAMomentMeanClearAll() {
        var q = question()
        q.dismissed(index: 0, at: t0 + 10, source: .dismissAction)
        q.dismissed(index: 1, at: t0 + 10.3, source: .dismissAction)
        q.dismissed(index: 2, at: t0 + 10.5, source: .dismissAction)
        XCTAssertEqual(q.decide(now: t0 + 13), .clearedAll)
    }

    func testASecondDismissalAfterTheWindowDoesNotUndoTheAnswer() {
        var q = question()
        q.dismissed(index: 2, at: t0 + 10, source: .dismissAction)
        q.dismissed(index: 0, at: t0 + 15, source: .dismissAction)
        XCTAssertEqual(q.decide(now: t0 + 20), .answered(index: 2))
    }

    func testDuplicateDismissalsAreIgnored() {
        var q = question()
        q.dismissed(index: 1, at: t0 + 10, source: .dismissAction)
        q.dismissed(index: 1, at: t0 + 10.1, source: .dismissAction)
        q.dismissed(index: 7, at: t0 + 10.1, source: .dismissAction)
        XCTAssertEqual(q.dismissals.count, 1)
        XCTAssertEqual(q.decide(now: t0 + 13), .answered(index: 1))
    }

    func testComparisonWithTheDeliveredList() {
        var one = question()
        one.compare(deliveredIndices: [0, 2], at: t0 + 60)
        XCTAssertEqual(one.decide(now: t0 + 60), .answered(index: 1))
        XCTAssertEqual(one.dismissals.first?.source, .comparison)

        var all = question()
        all.compare(deliveredIndices: [], at: t0 + 60)
        XCTAssertEqual(all.decide(now: t0 + 60), .clearedAll)

        var two = question()
        two.compare(deliveredIndices: [2], at: t0 + 60)
        XCTAssertEqual(two.decide(now: t0 + 60), .ambiguous(missing: [0, 1]))

        var none = question()
        none.compare(deliveredIndices: [0, 1, 2], at: t0 + 60)
        XCTAssertEqual(none.decide(now: t0 + 60), .waiting)
    }

    func testSurvivesSavingAndLoading() throws {
        var q = question()
        q.dismissed(index: 0, at: t0 + 5, source: .dismissAction)
        _ = q.decide(now: t0 + 8)
        let loaded = try JSONDecoder().decode(ChoiceQuestion.self, from: JSONEncoder().encode(q))
        XCTAssertEqual(loaded, q)
        var copy = loaded
        XCTAssertEqual(copy.decide(now: t0 + 9), .answered(index: 0))
    }
}

final class WatchPlanTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    func testWatchesForTenMinutesAfterTheLatestOpenQuestion() {
        let first = ChoiceQuestion(id: "q1", text: "質問", choices: ["a", "b"], postedAt: t0)
        let second = ChoiceQuestion(id: "q2", text: "質問", choices: ["a", "b"], postedAt: t0 + 120)
        XCTAssertNil(WatchPlan.deadline(for: []))
        XCTAssertEqual(WatchPlan.deadline(for: [first]), t0 + 600)
        XCTAssertEqual(WatchPlan.deadline(for: [first, second]), t0 + 720)
        XCTAssertTrue(WatchPlan.shouldWatch([first], now: t0 + 599))
        XCTAssertFalse(WatchPlan.shouldWatch([first], now: t0 + 600))
        XCTAssertTrue(WatchPlan.shouldWatch([first, second], now: t0 + 700))
    }

    func testStopsOnceEveryQuestionIsDecided() {
        var question = ChoiceQuestion(id: "q1", text: "質問", choices: ["a", "b"], postedAt: t0)
        question.compare(deliveredIndices: [1], at: t0 + 30)
        XCTAssertEqual(question.decide(now: t0 + 30), .answered(index: 0))
        XCTAssertNil(WatchPlan.deadline(for: [question]))
        XCTAssertFalse(WatchPlan.shouldWatch([question], now: t0 + 31))
    }

    func testDoesNotCompareWhilePosting() {
        let question = ChoiceQuestion(id: "q1", text: "質問", choices: ["a", "b"], postedAt: t0)
        XCTAssertFalse(WatchPlan.canCompare(question, postingIDs: ["q1"]))
        XCTAssertTrue(WatchPlan.canCompare(question, postingIDs: ["q2"]))
        var decided = question
        decided.compare(deliveredIndices: [], at: t0 + 5)
        _ = decided.decide(now: t0 + 5)
        XCTAssertFalse(WatchPlan.canCompare(decided, postingIDs: []))
    }
}
