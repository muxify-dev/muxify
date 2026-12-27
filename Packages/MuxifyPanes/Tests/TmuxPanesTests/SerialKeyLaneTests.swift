import PaneCore
@testable import TmuxPanes
import XCTest

final class SerialKeyLaneTests: XCTestCase {
    typealias Lane = KeyLane.Serial
    let pane = PaneID(rawValue: "%1")!
    var lane = Lane()
    var next = 1
    var now = 0
    var limit = 2048
    let text = Lane.Input.bytes([97])
    let enter = Lane.Input.key("Enter", modifiers: nil)
    let message = Lane.Input.message(id: "m", text: "example")

    func mark(_ number: Int = 0, server: Int = 10, pid: Int = 20, program: String = "cat") -> Lane.Event {
        .answer(.mark(PaneMark(number: number, serverPID: server, panePID: pid, program: program), guarded: true))
    }

    @discardableResult
    func step(_ event: Lane.Event) -> [Lane.Effect] {
        let effects = lane.step(event, on: pane, now: now, next: next, limit: limit)
        if lane.inFlight?.number == next { next += 1 }
        return effects
    }

    func attach() {
        XCTAssertEqual(step(.connected), [.read])
        XCTAssertEqual(step(mark()), [])
    }

    func testHoldOnlyTheMessageAndSendNewInputBeforeTheUserDecides() {
        attach()
        step(.typed(message))
        step(.lost)
        step(.typed(text))
        step(.typed(enter))
        step(.connected)
        XCTAssertEqual(step(mark()), [.burn(1), .dropped(.init(pane: pane, what: .keys(2)))])
        XCTAssertEqual(lane.held.map(\.id), ["m"])
        XCTAssertEqual(step(.typed(text)), [.deliver(.init(number: 2, input: text, at: 0))])
        XCTAssertEqual(step(.release("m")), [])
        XCTAssertEqual(step(mark(2)), [.deliver(.init(number: 3, input: message, at: 0))])
        XCTAssertEqual(step(mark(3)), [.delivered("m")])
    }

    func testAPasteNeverGoesAgain() {
        attach()
        step(.typed(.paste("example")))
        step(.lost)
        step(.connected)
        XCTAssertEqual(step(mark()), [.burn(1), .dropped(.init(pane: pane, what: .paste))])
        XCTAssertNil(lane.inFlight)
        XCTAssertEqual(lane.pending, 0)
    }
}

extension SerialKeyLaneTests {
    func testAConfirmedMessageLeavesOnceEvenAfterRespawn() {
        attach()
        step(.typed(message))
        step(.lost)
        step(.connected)
        XCTAssertEqual(step(mark(1, pid: 21)), [.delivered("m")])
        XCTAssertTrue(lane.held.isEmpty)
        XCTAssertEqual(step(mark(1)), [])
        XCTAssertEqual(lane.pending, 0)
    }

    func testRetryBurnThenTakeOneOfTwoMessages() {
        attach()
        step(.typed(message))
        step(.typed(.message(id: "n", text: "more")))
        step(.lost)
        step(.connected)
        XCTAssertEqual(step(.answer(.refused)), [.burn(1)])
        XCTAssertEqual(lane.held.map(\.id), ["m", "n"])
        step(.lost)
        XCTAssertEqual(step(.connected), [.burn(1), .read])
        step(.burned(.mark(.init(number: 1, serverPID: 10, panePID: 20, program: "cat"), guarded: true)))
        step(mark(1))
        XCTAssertEqual(step(.take("n")), [.taken("n")])
        XCTAssertEqual(step(.take("n")), [])
        step(.lost)
        XCTAssertEqual(step(.connected), [.read])
        XCTAssertEqual(step(.answer(.gone)), [.discarded("m", .paneGone)])
        XCTAssertEqual(lane.pending, 0)
    }

    func testARefusedMessageDoesNotBlockASecondOne() {
        attach()
        step(.typed(message))
        let second = Lane.Input.message(id: "n", text: "more")
        step(.typed(second))
        XCTAssertEqual(step(.answer(.refused)), [.burn(1)])
        XCTAssertEqual(lane.held.map(\.id), ["m", "n"])
        XCTAssertEqual(step(.release("n")), [.deliver(.init(number: 2, input: second, at: 0))])
        XCTAssertEqual(step(mark(2)), [.delivered("n")])
        XCTAssertEqual(lane.held.map(\.id), ["m"])
    }

    func testAReplyFromTheDeadConnectionDoesNotConfirmAClear() {
        attach()
        step(.typed(.clear))
        step(.lost)
        XCTAssertEqual(step(mark(1)), [])
        step(.connected)
        XCTAssertEqual(step(mark()), [.burn(1), .dropped(.init(pane: pane, what: .keys(1)))])
        step(.typed(.clear))
        XCTAssertEqual(step(mark(2)), [.cleared])
    }

    func testOnlyPlainBytesAndArrowsRepeatUnderTheSameNumber() {
        let arrows = Lane.Input.bytes(Array("é\u{1b}[A\u{1b}OD".utf8))
        attach()
        let original = step(.typed(arrows))
        step(.lost)
        step(.typed(.key("Up", modifiers: [])))
        step(.connected)
        now = 29_999
        XCTAssertEqual(step(mark()), original)
        step(.lost)
        step(.connected)
        now = 30_000
        XCTAssertEqual(step(mark()), [.burn(1), .dropped(.init(pane: pane, what: .keys(4)))])
    }

    func testInvalidBytesModifiersAndControlsDropAllKeys() {
        for input: Lane.Input in [.bytes([0xff]), .key("Up", modifiers: .shift), .key("x", modifiers: .control), .bytes([13])] {
            lane = Lane()
            attach()
            step(.lost)
            step(.typed(text))
            step(.typed(input))
            step(.connected)
            XCTAssertEqual(step(mark()), [.dropped(.init(pane: pane, what: .keys(2)))])
        }
    }

    func testSplitAtACharacterAndMergeOnlyAdjacentBytes() {
        limit = 2
        attach()
        step(.typed(enter))
        step(.typed(text))
        step(.typed(.bytes([0xc3, 0xa9])))
        step(.typed(.paste("longer")))
        XCTAssertEqual(step(mark(1)), [.deliver(.init(number: 2, input: text, at: 0))])
        XCTAssertEqual(step(mark(2)), [.deliver(.init(number: 3, input: .bytes([0xc3, 0xa9]), at: 0))])
        XCTAssertEqual(step(mark(3)), [.deliver(.init(number: 4, input: .paste("longer"), at: 0))])
    }

    func testANewDestinationThatNeverOpenedCannotTakeKeysFromTheSourcePane() {
        attach()
        step(.typed(text))
        XCTAssertEqual(step(.noDestination([text, message])), [.dropped(.init(pane: pane, what: .keys(1)))])
        XCTAssertEqual(lane.inFlight?.number, 1)
        XCTAssertEqual(lane.held.first?.reason, .noDestination)
        XCTAssertEqual(step(mark(1)), [])
    }

    func testGesturesDisappearEvenBehindAWrite() {
        let tap = Lane.Input.gesture([1])
        XCTAssertEqual(step(.typed(tap)), [.gesturesDropped(1)])
        attach()
        step(.typed(tap))
        step(.typed(tap))
        XCTAssertEqual(step(.lost), [.gesturesDropped(2)])
        XCTAssertEqual(lane.pending, 0)
        step(.connected)
        step(.typed(enter))
        XCTAssertEqual(step(mark()), [.deliver(.init(number: 2, input: enter, at: 0))])
    }
}

extension SerialKeyLaneTests {
    func testARefusedGestureDoesNotDropLaterKeys() {
        for reply in [Lane.Event.answer(.refused), mark()] {
            lane = Lane()
            next = 1
            attach()
            step(.typed(.gesture([1])))
            step(.typed(text))
            XCTAssertEqual(step(reply), [.gesturesDropped(1), .deliver(.init(number: 2, input: text, at: 0))])
        }
    }

    func testAReplacedPaneCannotReceiveAHeldMessage() {
        attach()
        step(.typed(message))
        step(.answer(.refused))
        step(.typed(text))
        XCTAssertEqual(step(mark(2, pid: 21)), [.discarded("m", .paneReplaced)])
        XCTAssertEqual(step(.release("m")), [])
    }
}
