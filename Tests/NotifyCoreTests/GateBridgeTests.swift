import Foundation
import NotifyCore
import XCTest

final class GateBridgeTests: XCTestCase {
    private let id = "0123456789abcdef"

    func testDecodesTheGateCardList() throws {
        let json = #"""
        {"cards":[{"id":"0123456789abcdef","type":"choice","title":"並べ方","body":"どちらにしますか？","source":{},
          "urgent":true,"status":"pending","createdAt":"2026-12-26T00:00:00.000Z","waiting":true,
          "options":[{"id":"A","label":"横並び"},{"id":"B","label":"縦並び","detail":"1列"}],"recommended":"B"}],
         "reasons":[],"now":"2026-12-26T00:00:01.000Z"}
        """#
        let list = try JSONDecoder().decode(GateBridge.CardList.self, from: Data(json.utf8))
        XCTAssertEqual(list.cards.first?.options?.map(\.label), ["横並び", "縦並び"])
        XCTAssertEqual(list.cards.first?.urgent, true)
    }

    func testMapsChoicePermissionAndReportCards() {
        let choice = GateBridge.bandQuestion(for: .init(id: id, type: "choice", title: "並べ方", body: "どちら？",
                                                        options: [.init(id: "A", label: "横"), .init(id: "B", label: "縦")]))
        XCTAssertEqual(choice?.text, "並べ方\nどちら？")
        XCTAssertEqual(choice?.choices, ["横", "縦"])
        XCTAssertEqual(choice?.answers, [GateBridge.Answer.choose("A"), GateBridge.Answer.choose("B")])

        let permission = GateBridge.bandQuestion(for: .init(id: id, type: "permission", title: "Bash を許可しますか", body: "  "))
        XCTAssertEqual(permission?.text, "Bash を許可しますか")
        XCTAssertEqual(permission?.choices, ["許可", "却下"])
        XCTAssertEqual(permission?.answers, [GateBridge.Answer.approve, GateBridge.Answer.reject])

        let report = GateBridge.bandQuestion(for: .init(id: id, type: "report", title: "完了"))
        XCTAssertEqual(report?.choices, ["確認済み", "問題あり"])
    }

    func testSkipsCardsTheBandCannotShow() {
        XCTAssertNil(GateBridge.bandQuestion(for: .init(id: id, type: "visual", title: "見た目")))
        let five = (0..<5).map { GateBridge.Card.Option(id: "\($0)", label: "\($0)") }
        XCTAssertNil(GateBridge.bandQuestion(for: .init(id: id, type: "choice", title: "5択", options: five)))
        XCTAssertNil(GateBridge.bandQuestion(for: .init(id: id, type: "choice", title: "なし")))
        XCTAssertNil(GateBridge.bandQuestion(for: .init(id: id, type: "other", title: "?")))
        XCTAssertNil(GateBridge.bandQuestion(for: .init(id: "XYZ", type: "permission", title: "ID が違う")))
    }

    func testEncodesTheAnswerBody() throws {
        let choose = String(decoding: try GateBridge.answerBody(cardID: id, answer: .choose("B")), as: UTF8.self)
        XCTAssertEqual(choose, #"{"answers":[{"answer":{"decision":"choose","option":"B"},"id":"0123456789abcdef"}]}"#)
        let approve = String(decoding: try GateBridge.answerBody(cardID: id, answer: .approve), as: UTF8.self)
        XCTAssertEqual(approve, #"{"answers":[{"answer":{"decision":"approve"},"id":"0123456789abcdef"}]}"#)
    }

    func testReadsTheDeliveryResult() {
        func body(_ text: String) -> Data { Data(text.utf8) }
        XCTAssertEqual(GateBridge.delivery(status: 200, body: body(#"{"results":[{"id":"x","ok":true}]}"#)), .accepted)
        XCTAssertEqual(GateBridge.delivery(status: 200, body: body(#"{"results":[{"id":"x","ok":false,"error":"answered"}]}"#)),
                       .settledElsewhere("answered"))
        XCTAssertEqual(GateBridge.delivery(status: 200, body: body(#"{"results":[{"id":"x","ok":false,"error":"cancelled"}]}"#)),
                       .settledElsewhere("cancelled"))
        XCTAssertEqual(GateBridge.delivery(status: 200, body: body(#"{"results":[{"id":"x","ok":false,"error":"invalid"}]}"#)),
                       .rejected("invalid"))
        XCTAssertEqual(GateBridge.delivery(status: 403, body: body("{}")), .rejected("HTTP 403"))
        XCTAssertEqual(GateBridge.delivery(status: 429, body: body("{}")), .retry)
        XCTAssertEqual(GateBridge.delivery(status: 502, body: body("")), .retry)
        XCTAssertEqual(GateBridge.delivery(status: 200, body: body("not json")), .retry)
    }
}

final class StandbyPlanTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    func testStopsAfterEightHours() {
        XCTAssertTrue(StandbyPlan.shouldContinue(startedAt: t0, now: t0 + 8 * 3600 - 1))
        XCTAssertFalse(StandbyPlan.shouldContinue(startedAt: t0, now: t0 + 8 * 3600))
    }

    func testFindsNewCardsAndCardsSettledElsewhere() {
        let a = "aaaaaaaaaaaaaaaa", b = "bbbbbbbbbbbbbbbb", c = "cccccccccccccccc"
        let cards: [GateBridge.Card] = [
            .init(id: a, type: "permission", title: "許可"),
            .init(id: b, type: "visual", title: "見た目"),
            .init(id: c, type: "report", title: "完了")
        ]
        XCTAssertEqual(StandbyPlan.newCards(cards, known: [c]).map(\.cardID), [a])

        let open = ChoiceQuestion(id: a, text: "許可", choices: ["許可", "却下"], postedAt: t0)
        var done = ChoiceQuestion(id: c, text: "完了", choices: ["確認済み", "問題あり"], postedAt: t0)
        done.compare(deliveredIndices: [1], at: t0 + 1)
        _ = done.decide(now: t0 + 1)
        let sample = ChoiceQuestion(id: "q1-1", text: "見本", choices: ["a", "b"], postedAt: t0)
        // a は Gate から消えた → ほかで答えた。c は決まり済み。見本は Gate のものではない
        XCTAssertEqual(StandbyPlan.vanished(local: [open, done, sample], gateCardIDs: [a, c], pendingCardIDs: [b]), [a])
        XCTAssertEqual(StandbyPlan.vanished(local: [open], gateCardIDs: [a], pendingCardIDs: [a]), [])
    }
}
