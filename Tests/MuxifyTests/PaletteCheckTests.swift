import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

final class PaletteCheckTests: XCTestCase {
    func testReturnGoesOnWithTheCheckedCardsOnAnyRowElseWithTheRowsCard() {
        let draft = CheckDraft(action: .chooseUnbenched, checked: [.topic("a"), .session("$1")])
        XCTAssertEqual(draft.goingOn(from: .topic("z")), [.topic("a"), .session("$1")], "not with the highlighted card")
        XCTAssertEqual(CheckDraft(action: .chooseUnbenched).goingOn(from: .topic("z")), [.topic("z")])
    }

    func testChooseUnbenchedAsksForEveryCheckedCardUntilOneIsLeftAndKeepsTheListOrderOnReturn() {
        let cards: [TopicGroupID] = [.topic("a"), .session("$1"), .topic("b"), .topic("c")]
        var draft = OrderDraft(cards: cards)
        XCTAssertNil(draft.chosen)
        XCTAssertEqual(draft.position, 1)
        XCTAssertEqual(draft.remaining, cards, "the rows of Position 1 keep the list order")
        draft = draft.placing(.topic("b"))
        XCTAssertEqual(draft.position, 2)
        XCTAssertEqual(draft.remaining, [.topic("a"), .session("$1"), .topic("c")], "the rows of a position keep the list order")
        draft = draft.placing(.topic("c"))
        XCTAssertNil(draft.chosen)
        XCTAssertEqual(draft.placing(.session("$1")).chosen, [.topic("b"), .topic("c"), .session("$1"), .topic("a")],
                       "the last remaining card needs no choice")
        XCTAssertEqual(OrderDraft(cards: [.topic("a"), .topic("b")]).placing(.topic("b")).chosen, [.topic("b"), .topic("a")])
        XCTAssertEqual(OrderDraft(cards: [.topic("a")]).chosen, [.topic("a")])
    }

    func testCommandReturnGivesTheCardsWithNoPositionTheirListOrder() {
        let draft = OrderDraft(cards: [.topic("a"), .topic("b"), .topic("c"), .topic("d")]).placing(.topic("c"))
        XCTAssertEqual(draft.listOrdered, [.topic("c"), .topic("a"), .topic("b"), .topic("d")])
    }

    func testTheCheckNoteSaysWhereTheCheckedCardsGo() {
        XCTAssertEqual(CheckAction.chooseUnbenched.outcome(4),
                       "4 checked: they go above the Bench line. The unchecked cards that were above it go first below it, and a Board Session among them leaves the Board.")
        XCTAssertTrue(CheckAction.chooseUnbenched.outcome(1).hasPrefix("1 checked: it goes above the Bench line."))
        XCTAssertFalse(CheckAction.chooseUnbenched.outcome(0).contains("Guest"))
    }

    @MainActor
    func testChooseUnbenchedPutsTheCheckedBenchedCardsAboveTheLineAndCommandReturnAtAPositionEndsIt() async {
        // a b | c d
        let records = ["a", "b", "c", "d"].enumerated().map { index, id in
            var record = TopicRecord(id: id, title: id)
            record.order = Double(index)
            return record
        }
        let line = BenchLineFixture(records: records, above: 2)
        let link = FakeEnvironmentLink()
        link.initial = [.topics(TopicContents(records: line.records, benchLine: line.benchLine))]
        let store = store(on: link)
        store.palette.run(.chooseUnbenched)
        XCTAssertEqual(store.palette.breadcrumb, "Choose Unbenched › Check")
        func row(_ id: String) -> PickRow<PaletteItem>? { store.palette.results.rows.first { $0.id == id } }
        XCTAssertEqual(store.palette.results.rows.map(\.id), ["topic-a", "topic-b", "topic-c", "topic-d"])
        for id in ["topic-d", "topic-c"] { if let row = row(id) { store.palette.perform(.jumpTo, on: row) } }
        XCTAssertEqual(store.palette.results.rows.compactMap(store.palette.rowCheck), [true, true, true, true], "the presses did not check c and d")

        store.palette.acceptSelected()
        XCTAssertEqual(store.palette.breadcrumb?.hasSuffix("Position 1"), true, String(describing: store.palette.breadcrumb))
        guard let d = row("position-topic-d") else { return XCTFail("Position 1 does not list d: \(store.palette.results.rows.map(\.id))") }
        store.palette.perform(.jumpTo, on: d)
        XCTAssertEqual(store.palette.breadcrumb?.hasSuffix("Position 2"), true, String(describing: store.palette.breadcrumb))
        store.palette.acceptSelected(commandReturn: true)
        await eventually("Confirm sent no request") { link.requests.count == 1 && !store.changingTopic }
        XCTAssertEqual(link.requests, [EnvironmentRequest(.chooseUnbenched(["d", "a", "b", "c"].map { .topic(.id($0)) }))],
                       "d first, then the others in list order")
        XCTAssertFalse(store.palette.isOpen, "Confirm did not end the Command")
    }
}
