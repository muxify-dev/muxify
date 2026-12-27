import XCTest
import PaneCore
@testable import TmuxPanes

final class KeyLaneTests: XCTestCase {
    private let pane = PaneID(rawValue: "%1")!
    private let other = PaneID(rawValue: "%2")!
    private let start = Date(timeIntervalSinceReferenceDate: 0)
    private var outbox = KeyLane(token: "test")
    private let table = KeyTable(listKeys: "bind-key -T root x display-message x", prefixes: ["`"])

    private func mark(_ number: Int = 0, server: Int = 1, process: Int = 10, program: String = "fish") -> PaneMark {
        PaneMark(number: number, serverPID: server, panePID: process, program: program)
    }

    private func key(_ character: String, _ modifiers: TmuxKey.Modifiers = []) -> PaneInput {
        .keys([TmuxKey(character: character, modifiers: modifiers)!])
    }

    private let enter = PaneInput.keys([TmuxKey(special: .enter)!])
    private let up = PaneInput.keys([TmuxKey(special: .up)!])

    @discardableResult
    private func put(_ input: PaneInput, at time: TimeInterval = 0) -> [KeyBatch] {
        outbox.put(input, for: pane, at: start + time)
    }

    private func afterBreak(_ marks: [PaneID: PaneMark], at time: TimeInterval = 1) -> KeyLane.AfterBreak {
        outbox.afterBreak(marks, table: table, at: start + time)
    }

    private func inputs(_ batches: [KeyBatch]) -> [PaneInput] { batches.map(\.input) }

    /// The link is up, tmux told what the Pane is, and then the link ends.
    private func witnessThenBreak() {
        outbox.saw([pane: mark()])
        outbox.linkLost()
    }

    func testAnUnsafeEndingDropsTheWholeQueueWithoutRetainingInput() {
        witnessThenBreak()
        put(key("a"))
        put(enter)
        let result = afterBreak([pane: mark()])
        XCTAssertTrue(result.send.isEmpty)
        XCTAssertEqual(result.dropped, [.init(pane: pane, what: .keys(2))])
        XCTAssertEqual(result.burns.map(\.number), [2])
    }

    // MARK: - A live link

    func testEachBatchGoesAtOnceWithANumberThatOnlyGrowsAndTypesBehindTheOneBefore() {
        let first = put(key("a"))[0]
        let second = put(key("b"))[0]
        let elsewhere = outbox.put(key("c"), for: other, at: start)[0]
        XCTAssertEqual([first.number, second.number, elsewhere.number], [1, 2, 3])
        XCTAssertEqual([first.after, second.after, elsewhere.after], [0, 1, 0])
    }

    func testAnEmptyInputMakesNoBatch() {
        XCTAssertEqual(put(.keys([])) + put(.text("")) + put(.text("\0")) + put(.mouse(Data())), [])
    }

    func testALongTextIsCutBetweenCharacters() {
        let text = String(repeating: "é", count: KeyLane.textBytes) + "x"
        let pieces = put(.text(text)).map { batch -> String in
            guard case .text(let piece) = batch.input else { return "" }
            return piece
        }
        XCTAssertEqual(pieces.map(\.utf8.count), [KeyLane.textBytes, KeyLane.textBytes, 1])
        XCTAssertEqual(pieces.joined(), text)
    }

    func testABatchGoesOnlyWhenTheMarkCoversItsNumber() {
        put(key("a"))
        put(key("b"))
        XCTAssertEqual(outbox.answered(1, on: pane, mark: mark(1)), KeyLane.Answered())
        outbox.linkLost()
        XCTAssertEqual(inputs(afterBreak([pane: mark(1)]).send), [key("b")])
    }

    func testARefusalDropsAllUnconfirmedKeysAndBurnsEvenMouseNumbers() {
        put(key("a"))
        put(key("b"))
        put(.mouse(Data([1])))
        put(key("c"))
        let result = outbox.answered(2, on: pane, mark: mark(1))
        XCTAssertEqual(result.dropped, [.init(pane: pane, what: .keys(2))])
        XCTAssertEqual(result.burns.map(\.number), [4])
        XCTAssertEqual(put(key("d")).first?.after, 0)
    }

    func testEverythingGoesWhenThePaneHasGone() {
        put(key("a"))
        put(key("b"))
        XCTAssertEqual(outbox.answered(1, on: pane, mark: nil).discarded.map(\.reason), [.paneGone, .paneGone])
        XCTAssertEqual(afterBreak([:]), KeyLane.AfterBreak())
    }

    func testAnAnswerOfAConnectionThatEndedSaysNothing() {
        put(key("a"))
        outbox.linkLost()
        outbox.answered(1, on: pane, mark: mark(1))
        XCTAssertEqual(afterBreak([pane: mark()]).dropped.map(\.what), [.keys(1)], "no mark before the break: still unconfirmed")
    }

    // MARK: - A break

    func testASafeBatchGoesAgainWithTheSameNumberAndOneThatArrivedDoesNot() {
        outbox.saw([pane: mark()])
        let arrived = put(key("a"))[0]
        let lost = put(key("b"))[0]
        outbox.linkLost()
        let result = afterBreak([pane: mark(arrived.number)])
        XCTAssertEqual(result.send.map(\.number), [lost.number])
        XCTAssertEqual(result.send.map(\.after), [0])
        XCTAssertEqual(result.dropped, [])
    }

    func testKeysTypedWithNoLinkKeepTheirOrderAndGoAfterTheNewMarks() {
        witnessThenBreak()
        XCTAssertEqual(put(.text("ls ")), [], "nothing is sent before the marks of the new connection are back")
        XCTAssertEqual(put(up), [])
        XCTAssertEqual(put(.mouse(Data([1]))), [])
        let result = afterBreak([pane: mark()])
        XCTAssertEqual(inputs(result.send), [.text("ls "), up])
        XCTAssertEqual(result.send.map(\.after), [0, result.send[0].number])
    }

    func testAnArrowThatRepeatsABindingIsDropped() {
        witnessThenBreak()
        _ = outbox.put(up, for: pane, at: start, runsBinding: true)
        XCTAssertEqual(afterBreak([pane: mark()]).dropped.map(\.what), [.keys(1)])
    }

    func testAnUnsafeQueueDoesNotStopAnotherPane() {
        outbox.saw([pane: mark(), other: mark()])
        outbox.linkLost()
        put(.text("ls"))
        put(enter)
        put(key("q"))
        _ = outbox.put(up, for: other, at: start)
        let result = afterBreak([pane: mark(), other: mark()])
        XCTAssertEqual(inputs(result.send), [up])
        XCTAssertEqual(result.dropped, [.init(pane: pane, what: .keys(4))])
    }

    func testOnlyTextAndPlainArrowsThatTmuxGivesToTheProgramGoAgain() {
        let safe: [PaneInput] = [.text("a b é~"), key("%"), key(" "), up, .keys([TmuxKey(special: .left)!, TmuxKey(character: "z")!])]
        let risky: [PaneInput] = [
            enter, key("c", .control), key("b", .option), .keys([TmuxKey(special: .up, modifiers: .shift)!]),
            .keys([TmuxKey(special: .backspace)!]), .keys([TmuxKey(special: .escape)!]), .keys([TmuxKey(special: .tab)!]),
            .text("ls\n"), .text("a\tb"),
            // The prefix, and a key of the root table.
            key("`"), .text("a`b"), key("x"), .text("ax"),
        ]
        for (inputs, goes) in [(safe, true), (risky, false)] {
            for input in inputs {
                outbox = KeyLane(token: "test")
                witnessThenBreak()
                put(input)
                let result = afterBreak([pane: mark()])
                XCTAssertEqual(self.inputs(result.send), goes ? [input] : [])
                XCTAssertEqual(result.dropped.isEmpty, goes)
            }
        }
    }

    func testOnlyAQueueYoungerThanThirtySecondsCanGoAgain() {
        for age in [-1.0, 29.99, 30, 31] {
            outbox = KeyLane(token: "test")
            witnessThenBreak()
            put(.text("old"))
            put(.text("new"), at: 20)
            let result = afterBreak([pane: mark()], at: age)
            XCTAssertEqual(result.dropped.map(\.what), age == 29.99 ? [] : [.keys(6)])
            XCTAssertEqual(result.send.count, age == 29.99 ? 2 : 0)
        }
    }

    func testChangedProgramNoWitnessAndLowerNumberPreventReplay() {
        for previous in [mark(program: "other"), nil, mark(2)] {
            outbox = KeyLane(token: "test")
            if let previous { outbox.saw([pane: previous]) }
            outbox.linkLost()
            put(.text("a"))
            XCTAssertEqual(afterBreak([pane: mark()]).dropped.map(\.what), [.keys(1)])
        }
    }

    func testKeysForAGoneOrRestartedOrReplacedPaneAreThrownAway() {
        let cases: [([PaneID: PaneMark], KeyLane.DiscardReason)] = [
            ([:], .paneGone), ([pane: mark(server: 2)], .serverRestarted), ([pane: mark(process: 11)], .paneReplaced),
        ]
        for (marks, reason) in cases {
            outbox = KeyLane(token: "test")
            witnessThenBreak()
            put(.text("a"))
            let result = afterBreak(marks)
            XCTAssertEqual(result.discarded.map(\.reason), [reason])
            XCTAssertEqual(result.send, [])
            XCTAssertEqual(result.burns, reason == .paneReplaced ? [.init(pane: pane, number: 1)] : [],
                           "only a Pane that lives on can take a late line")
        }
    }

    func testABatchThatAReplacedPaneTookBeforeIsNotCalledThrownAway() {
        witnessThenBreak()
        put(.text("a"))
        XCTAssertEqual(afterBreak([pane: mark(1, process: 11)]).discarded, [])
    }

    func testABurnRepeatsUntilConfirmedWithoutAnotherNotice() {
        witnessThenBreak()
        put(enter)
        put(key("q"))
        let burn = KeyLane.Burn(pane: pane, number: 2)
        XCTAssertEqual(afterBreak([pane: mark()]).burns, [burn])
        outbox.linkLost()
        let retry = afterBreak([pane: mark(1)])
        XCTAssertEqual(retry.burns, [burn])
        XCTAssertTrue(retry.dropped.isEmpty)
        outbox.saw([pane: mark(2)])
        outbox.linkLost()
        XCTAssertTrue(afterBreak([pane: mark(2)]).burns.isEmpty)
        let next = put(key("z"))[0]
        XCTAssertEqual(next.number, 3)
        XCTAssertEqual(next.after, 0)
    }

    func testLongPasteLeavesOneNoticeWithNoLength() {
        witnessThenBreak()
        put(.paste(String(repeating: "a", count: KeyLane.textBytes + 1)))
        put(up)
        let result = afterBreak([pane: mark()])
        XCTAssertEqual(result.dropped.map(\.what), [.keys(1), .paste])
        XCTAssertEqual(result.burns.map(\.number), [3])
        XCTAssertTrue(result.send.isEmpty)
    }

    func testConfirmedEnterDoesNotBlockLaterSafeKeys() {
        witnessThenBreak()
        put(enter)
        put(up)
        let result = afterBreak([pane: mark(1)])
        XCTAssertEqual(inputs(result.send), [up])
        XCTAssertTrue(result.dropped.isEmpty)
    }

    // MARK: - Marks

    func testAMarkReadsFromItsLineAndAGonePaneHasNone() {
        XCTAssertEqual(PaneMark("7:1:10:a:b"), mark(7, program: "a:b"))
        XCTAssertEqual(PaneMark(":1:10:fish"), mark())
        XCTAssertNil(PaneMark(":1::"), "tmux answers this for a Pane that is gone")
        XCTAssertNil(PaneMark("can't find pane: %9"))
        XCTAssertEqual(PaneMark.panes(["%1:7:1:10:fish", "%2::1:10:fish", "junk"]), [pane: mark(7), other: mark()])
    }

    func testEachLaneCountsUnderItsOwnName() {
        XCTAssertEqual(KeyLane(token: "a1").option, "@muxify-mac-in-a1")
        XCTAssertNotEqual(KeyLane(token: "a1").option, KeyLane(token: "b2").option)
    }
}
