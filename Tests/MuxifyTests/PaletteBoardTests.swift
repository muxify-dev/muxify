import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// The Commands that set which cards are above the Bench line, and in what order: Choose Unbenched…, Replace from
/// Bench, and Move Topic Up and Down with their keys.
@MainActor
final class PaletteBoardTests: XCTestCase {
    private typealias Topic = AppHarness

    /// The Board's rows of the Topics whose ids start with `prefix`, its Board Sessions and the Bench line.
    private func board(_ app: AppHarness, _ prefix: String) -> [String] {
        app.board.filter { $0.hasPrefix(prefix) || $0.hasPrefix("board session") || $0 == "bench line" }
    }

    /// The ids of the Topics whose ids start with `prefix`, in Board order.
    private func cards(_ app: AppHarness, _ prefix: String) throws -> [String] {
        try app.topics.read().records.filter { $0.id.hasPrefix(prefix) }.sorted { ($0.order ?? 0) < ($1.order ?? 0) }.map(\.id)
    }

    func testChooseUnbenchedChecksTheCardsThenGivesEachCheckedCardAPosition() async throws {
        let app = try AppHarness(self, topics: [
            Topic.topic("cu-p", order: -1, pinned: true), Topic.topic("cu-a", order: 0), Topic.topic("cu-b", order: 1),
            Topic.topic("cu-c", order: 2), Topic.topic("cu-d", order: 3),
        ], benchLineAfter: "cu-b")
        try await app.show(app.session("base"))
        XCTAssertEqual(board(app, "cu-"), ["cu-p", "cu-a", "cu-b", "bench line"])
        func rows() -> [String] { app.palette.rowIDs.filter { $0.hasPrefix("topic-cu-") } }
        func checked() -> [String] { rows().filter { app.palette.isChecked($0) == true } }

        app.palette.run("Choose Unbenched…")
        XCTAssertEqual(app.palette.breadcrumb?.contains("Choose Unbenched › Check"), true)
        XCTAssertEqual(rows(), ["topic-cu-a", "topic-cu-b", "topic-cu-c", "topic-cu-d"], "the step lists a Pinned Topic, or not in Board order")
        XCTAssertEqual(checked(), ["topic-cu-a", "topic-cu-b"], "the cards above the line do not start checked")
        app.palette.type("cu-c")
        XCTAssertEqual(rows(), ["topic-cu-c"], "the query did not narrow the rows")
        app.palette.press("topic-cu-c")
        app.palette.type("cu-d")
        XCTAssertEqual(rows(), ["topic-cu-d"], "the query did not narrow the rows")
        app.palette.press("topic-cu-d")
        app.palette.type("")
        XCTAssertEqual(rows().count, 4, "the empty query did not list every card")
        app.palette.space()
        XCTAssertEqual(checked(), ["topic-cu-b", "topic-cu-c", "topic-cu-d"], "Space in the empty field did not uncheck the first row")
        let note = try XCTUnwrap(app.palette.note)
        XCTAssertTrue(note.contains("3 checked: they go above the Bench line."), note)
        XCTAssertFalse(note.contains("Guest") || note.contains("Open Place"), note)
        app.palette.press("topic-cu-a")
        XCTAssertEqual(checked().count, 4, "a press did not check the row")

        func positions() -> [String] { app.palette.rowIDs.filter { $0.hasPrefix("position-topic-cu-") } }
        app.palette.accept()
        XCTAssertEqual(app.palette.breadcrumb?.contains("Position 1"), true)
        XCTAssertEqual(positions(), ["position-topic-cu-a", "position-topic-cu-b", "position-topic-cu-c", "position-topic-cu-d"],
                       "Position 1 does not list the checked cards in list order")
        app.palette.press("position-topic-cu-d")
        XCTAssertEqual(app.palette.breadcrumb?.contains("Position 2"), true)
        XCTAssertEqual(positions(), ["position-topic-cu-a", "position-topic-cu-b", "position-topic-cu-c"], "Position 2 does not list the cards left")
        app.palette.back()
        XCTAssertEqual(app.palette.breadcrumb?.contains("Position 1"), true, "Back did not go back one position")
        XCTAssertEqual(positions().count, 4)
        app.palette.press("position-topic-cu-c")
        app.palette.press("position-topic-cu-b")
        XCTAssertEqual(app.palette.breadcrumb?.contains("Position 3"), true)
        XCTAssertEqual(positions(), ["position-topic-cu-a", "position-topic-cu-d"], "Position 3 does not list the two cards left")
        app.palette.press("position-topic-cu-d")
        await app.sent(1)
        XCTAssertFalse(app.palette.isOpen, "Choose Unbenched did not close the palette")
        await app.until("the cards are not above the line in the order of the positions: \(board(app, "cu-"))") {
            self.board(app, "cu-") == ["cu-p", "cu-c", "cu-b", "cu-d", "cu-a", "bench line"]
        }
    }

    func testReplaceFromBenchPutsTheChosenCardInThePlaceOfTheActiveTopicAndGoesToIt() async throws {
        let app = try AppHarness(self, topics: [Topic.topic("rfb-a", order: 0), Topic.topic("rfb-b", order: 1),
                                                Topic.topic("rfb-c", order: 2), Topic.topic("rfb-d", order: 3)],
                                 benchLineAfter: "rfb-b")
        try await app.show(app.session("base"))
        let outgoing = try app.session("rfb-a", topic: "rfb-a")
        let incoming = try app.session("rfb-c", topic: "rfb-c")
        XCTAssertFalse(app.palette.offers("Replace from Bench…"), "Replace from Bench… is offered on No Topic")
        try await app.show(outgoing)
        app.palette.run("Replace from Bench…")
        XCTAssertEqual(app.palette.breadcrumb?.contains("rfb-a › Replace from Bench"), true)
        XCTAssertEqual(app.palette.rowIDs.filter { $0.hasPrefix("topic-rfb-") }, ["topic-rfb-c", "topic-rfb-d"], "the step lists more than the Bench")
        XCTAssertEqual(app.palette.note?.contains("rfb-a goes to the end of the Bench"), true, app.palette.note ?? "no note")
        app.palette.press("topic-rfb-c")
        await app.sent(1)
        XCTAssertFalse(app.palette.isOpen, "Replace from Bench did not close the palette")
        await app.until("the App Window did not go to the chosen card") { app.store.selectedWindowID == incoming }
        await app.until("the chosen card did not take the place of the Active Topic: \(board(app, "rfb-"))") {
            self.board(app, "rfb-") == ["rfb-c", "rfb-b", "bench line"]
        }
        try await app.show(outgoing)
        XCTAssertFalse(app.palette.offers("Replace from Bench…"), "Replace from Bench… is offered on a Benched card")
    }

    func testMoveTopicUpUnbenchesTheOpenedNoTopicSessionAndMoveTopicDownIsNotOffered() async throws {
        let app = try AppHarness(self, topics: [Topic.topic("mns-a", order: 0)])
        try await app.show(app.session("base"))
        XCTAssertEqual(try app.topics.read().boardSessions, [], "the No Topic Session starts on the Board")
        XCTAssertFalse(app.palette.offers("Move Topic Down"), "Move Topic Down is offered on the No Topic Session")
        app.palette.run("Move Topic Up")
        await app.sent(1)
        XCTAssertEqual(try app.topics.read().boardSessions.count, 1, "Move Topic Up did not make the No Topic Session a Board Session")
        await app.until("the Board Session is not last above the Bench line: \(board(app, "mns-"))") {
            self.board(app, "mns-") == ["mns-a", "board session base", "bench line"]
        }
        XCTAssertEqual(app.terminalWindow, app.store.selectedWindowID, "the App Window left the Session")
    }

    func testFastPressesOfMoveTopicUpOnTheNoTopicSessionUnbenchItAndThenMoveItAboveTheLastCard() async throws {
        let app = try AppHarness(self, topics: [Topic.topic("fns-a", order: 0), Topic.topic("fns-b", order: 1)])
        try await app.show(app.session("base"))
        app.keys.press("⌥⌘↑")
        app.keys.press("⌥⌘↑")
        await app.sent(2)
        await app.until("two presses did not unbench the Session and step it above fns-b: \(board(app, "fns-"))") {
            self.board(app, "fns-") == ["fns-a", "board session base", "fns-b", "bench line"]
        }
    }

    func testFastPressesOfMoveTopicUpEachMakeOneStep() async throws {
        let app = try AppHarness(self, topics: [Topic.topic("fast-a", order: -500), Topic.topic("fast-b", order: -499),
                                                Topic.topic("fast-c", order: -498)])
        try await app.showTopic("fast-cur")
        XCTAssertEqual(try cards(app, "fast-"), ["fast-a", "fast-b", "fast-c", "fast-cur"], "the Active Topic did not start last")
        for _ in 0..<3 { app.keys.press("⌥⌘↑") }
        await app.sent(3)
        XCTAssertEqual(try cards(app, "fast-"), ["fast-cur", "fast-a", "fast-b", "fast-c"],
                       "three presses of Move Topic Up, one right after the other, did not make three steps")
    }

    func testFastPressesOfMoveTopicDownPastTheEndStopWithoutAStepOrAnAlert() async throws {
        let app = try AppHarness(self, topics: [Topic.topic("end-a", order: -500), Topic.topic("end-z", order: -300)])
        try await app.showTopic("end-cur", order: -400)
        XCTAssertEqual(try cards(app, "end-"), ["end-a", "end-cur", "end-z"], "the Active Topic did not start in the middle")
        for _ in 0..<3 { app.keys.press("⌥⌘↓") }
        // The first press steps past end-z and the second across the Bench line. The third waits for their snapshot,
        // then has no card to pass: it is dropped, and Move Topic Down is not offered.
        await app.until("the presses did not stop at the end: \(app.link.requests)") {
            app.link.requests.count == 2 && !app.store.changingTopic && !app.store.canMoveActiveCard(.next)
        }
        XCTAssertEqual(try cards(app, "end-"), ["end-a", "end-z", "end-cur"], "Move Topic Down did not take the Active Topic past end-z")
        XCTAssertEqual(try app.record("end-a")?.order, -500, "a press past the end moved another card")
        XCTAssertEqual(try app.record("end-z")?.order, -300, "a press past the end moved another card")
        XCTAssertEqual(app.alerts, [], "a press past the end showed an alert")
        let benched = try app.record("end-cur")?.order
        app.keys.press("⌥⌘↑")
        await app.sent(3)
        XCTAssertEqual(app.link.requests.last, EnvironmentRequest(.unbenchTopic(), target: .topic(.id("end-cur"))),
                       "Move Topic Up did not run after the presses past the end")
        XCTAssertNotEqual(try app.record("end-cur")?.order, benched, "Move Topic Up did not change the order")
    }

    func testAMoveTopicUpPressQueuedBehindAPressPastTheEndStillMakesItsStep() async throws {
        let app = try AppHarness(self, topics: [Topic.topic("back-a", order: -500), Topic.topic("back-z", order: -300)])
        try await app.showTopic("back-cur", order: -400)
        // The first Down steps past back-z and the second across the Bench line; the third has no card to pass when it
        // runs. The Up press waits in the queue behind it, and makes its own step.
        for _ in 0..<3 { app.keys.press("⌥⌘↓") }
        app.keys.press("⌥⌘↑")
        await app.sent(3)
        XCTAssertEqual(app.link.requests.last, EnvironmentRequest(.unbenchTopic(), target: .topic(.id("back-cur"))),
                       "a Down press past the end dropped the Up press queued after it: \(app.link.requests)")
    }

    func testANoTopicSessionOpenedFromGoToShowsAsOneCardAfterTheOpenTopicsAndGoesWhenATopicWindowShows() async throws {
        let app = try AppHarness(self, topics: [Topic.topic("sw-slot-open"), Topic.topic("sw-slot-settled", settledAt: "2031-01-01T10:00:00Z")])
        let topicWindow = try app.session("sw-slot-open", topic: "sw-slot-open")
        let window = try app.session("sw-slot-outside")
        try app.session("sw-slot-other")
        let session = try XCTUnwrap(app.tmux.windows.first { $0.id == window }).sessionID
        func noTopic() -> [String] { app.board.filter { $0.hasPrefix("no topic session") } }
        try await app.show(topicWindow)
        XCTAssertEqual(app.store.board.groups.first { $0.kind == .settled }?.topics.map(\.title), ["sw-slot-settled"], "the Settled group does not show")
        XCTAssertEqual(noTopic(), [], "the No Topic slot is not empty while a Topic is active")

        app.palette.open(.goTo, query: "sw-slot-outside")
        app.palette.press("session:" + session)
        await app.until("the Terminal did not go to the No Topic Session") { app.terminalWindow == window }
        await app.until("opening a No Topic Session did not show its card: \(app.board)") { noTopic() == ["no topic session " + session] }
        let list = app.board
        XCTAssertLessThan(try XCTUnwrap(list.firstIndex(of: "sw-slot-open")), try XCTUnwrap(list.firstIndex(of: noTopic()[0])),
                          "the No Topic card is not after the open Topic: \(list)")
        XCTAssertNotNil(app.store.board.groups.first { $0.kind == .settled }, "the Settled group went")

        try await app.show(topicWindow)
        await app.until("showing a Topic Window did not remove the No Topic card: \(app.board)") { noTopic() == [] }
    }
}
