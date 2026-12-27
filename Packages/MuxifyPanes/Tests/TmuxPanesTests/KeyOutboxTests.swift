import XCTest
import PaneCore
@testable import TmuxPanes

final class KeyOutboxTests: XCTestCase {
    private let pane = PaneID(rawValue: "%1")!
    private let other = PaneID(rawValue: "%2")!
    private let start = Date(timeIntervalSinceReferenceDate: 0)
    private var outbox = KeyOutbox(token: "test")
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

    private func afterBreak(_ marks: [PaneID: PaneMark], at time: TimeInterval = 1) -> KeyOutbox.AfterBreak {
        outbox.afterBreak(marks, table: table, at: start + time)
    }

    private func inputs(_ batches: [KeyBatch]) -> [PaneInput] { batches.map(\.input) }

    /// The link is up, tmux told what the Pane is, and then the link ends.
    private func witnessThenBreak() {
        outbox.saw([pane: mark()])
        outbox.linkLost()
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
        let text = String(repeating: "é", count: KeyOutbox.textBytes) + "x"
        let pieces = put(.text(text)).map { batch -> String in
            guard case .text(let piece) = batch.input else { return "" }
            return piece
        }
        XCTAssertEqual(pieces.map(\.utf8.count), [KeyOutbox.textBytes, KeyOutbox.textBytes, 1])
        XCTAssertEqual(pieces.joined(), text)
    }

    func testABatchGoesOnlyWhenTheMarkCoversItsNumber() {
        put(key("a"))
        put(key("b"))
        XCTAssertEqual(outbox.answered(1, on: pane, mark: mark(1)), [])
        outbox.linkLost()
        XCTAssertEqual(inputs(afterBreak([pane: mark(1)]).send), [key("b")])
    }

    func testABatchThatTmuxDidNotTypeWaitsWithAllBehindItAndTheirMouseBytesGo() {
        put(key("a"))
        put(key("b"))
        put(.mouse(Data([1])))
        put(key("c"))
        outbox.answered(2, on: pane, mark: mark(1))
        XCTAssertEqual(outbox.held(on: pane)?.reason, .notTyped)
        XCTAssertEqual(inputs(outbox.held(on: pane)?.batches ?? []), [key("b"), key("c")])
        XCTAssertEqual(put(key("d")), [], "keys typed now wait behind the held ones")
        XCTAssertEqual(put(.mouse(Data([2]))), [])
        XCTAssertEqual(inputs(outbox.held(on: pane)?.batches ?? []), [key("b"), key("c"), key("d")])
    }

    func testEverythingGoesWhenThePaneHasGone() {
        put(key("a"))
        put(key("b"))
        XCTAssertEqual(outbox.answered(1, on: pane, mark: nil).map(\.reason), [.paneGone, .paneGone])
        XCTAssertEqual(afterBreak([:]), KeyOutbox.AfterBreak())
    }

    func testAnAnswerOfAConnectionThatEndedSaysNothing() {
        put(key("a"))
        outbox.linkLost()
        outbox.answered(1, on: pane, mark: mark(1))
        XCTAssertEqual(inputs(afterBreak([pane: mark()]).held), [key("a")], "no mark before the break: still unconfirmed")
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
        XCTAssertEqual(result.held, [])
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

    func testAnArrowThatRepeatsABindingWaits() {
        witnessThenBreak()
        _ = outbox.put(up, for: pane, at: start, repeatsBinding: true)
        XCTAssertEqual(inputs(afterBreak([pane: mark()]).held), [up])
        XCTAssertEqual(outbox.held(on: pane)?.reason, .riskyKeys)
    }

    func testEnterWaitsWithAllTypedAfterItAndWhatIsBeforeItGoes() {
        witnessThenBreak()
        put(.text("ls"))
        put(enter)
        put(key("q"))
        let result = afterBreak([pane: mark()])
        XCTAssertEqual(inputs(result.send), [.text("ls")])
        XCTAssertEqual(inputs(result.held), [enter, key("q")])
        XCTAssertEqual(outbox.held(on: pane)?.reason, .riskyKeys)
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
                outbox = KeyOutbox(token: "test")
                witnessThenBreak()
                put(input)
                let result = afterBreak([pane: mark()])
                XCTAssertEqual(self.inputs(goes ? result.send : result.held), [input], "\(input)")
                XCTAssertEqual(goes ? result.held : result.send, [], "\(input)")
            }
        }
    }

    func testABatchOlderThanThirtySecondsWaits() {
        witnessThenBreak()
        put(.text("old"), at: 0)
        put(.text("new"), at: 20)
        XCTAssertEqual(inputs(afterBreak([pane: mark()], at: 31).held), [.text("old"), .text("new")])
        XCTAssertEqual(outbox.held(on: pane)?.reason, .tooOld)

        outbox = KeyOutbox(token: "test")
        witnessThenBreak()
        put(.text("new"), at: 20)
        XCTAssertEqual(inputs(afterBreak([pane: mark()], at: 50).send), [.text("new")])
    }

    func testAPaneWhoseProgramChangedHoldsEvenPlainText() {
        witnessThenBreak()
        put(.text("y"))
        XCTAssertEqual(inputs(afterBreak([pane: mark(program: "rm")]).held), [.text("y")])
        XCTAssertEqual(outbox.held(on: pane)?.reason, .programChanged)
    }

    func testAPaneThatTmuxNeverDescribedHoldsItsKeys() {
        outbox.linkLost()
        put(.text("a"))
        _ = afterBreak([pane: mark()])
        XCTAssertEqual(outbox.held(on: pane)?.reason, .unwitnessed)
    }

    func testAPaneNumberThatWentBackHoldsItsKeys() {
        put(key("a"))
        outbox.answered(1, on: pane, mark: mark(1))
        put(key("b"))
        outbox.linkLost()
        _ = afterBreak([pane: mark(0)])
        XCTAssertEqual(outbox.held(on: pane)?.reason, .numberWentBack)
    }

    func testKeysForAGoneOrRestartedOrReplacedPaneAreThrownAway() {
        let cases: [([PaneID: PaneMark], KeyOutbox.DiscardReason)] = [
            ([:], .paneGone), ([pane: mark(server: 2)], .serverRestarted), ([pane: mark(process: 11)], .paneReplaced),
        ]
        for (marks, reason) in cases {
            outbox = KeyOutbox(token: "test")
            witnessThenBreak()
            put(.text("a"))
            let result = afterBreak(marks)
            XCTAssertEqual(result.discarded.map(\.reason), [reason])
            XCTAssertEqual(result.send + result.held, [])
            XCTAssertEqual(result.burns, reason == .paneReplaced ? [.init(pane: pane, number: 1)] : [],
                           "only a Pane that lives on can take a late line")
        }
    }

    func testABatchThatAReplacedPaneTookBeforeIsNotCalledThrownAway() {
        witnessThenBreak()
        put(.text("a"))
        XCTAssertEqual(afterBreak([pane: mark(1, process: 11)]).discarded, [])
    }

    // MARK: - Held keys

    /// A Pane with Enter and `q` held after a break.
    private func holdEnter() {
        witnessThenBreak()
        put(enter)
        put(key("q"))
        _ = afterBreak([pane: mark()])
    }

    func testHeldKeysGoOnceAndInOrderWhenTheHumanSaysSend() {
        holdEnter()
        let released = outbox.release(pane)
        XCTAssertEqual(inputs(released), [enter, key("q")])
        XCTAssertEqual(released.map(\.after), [0, released[0].number])
        XCTAssertNil(outbox.held(on: pane))
        XCTAssertEqual(outbox.release(pane), [])
    }

    func testASecondBreakAsksAgainAboutKeysThatWereSent() {
        holdEnter()
        _ = outbox.release(pane)
        outbox.linkLost()
        XCTAssertEqual(outbox.release(pane), [])
        XCTAssertEqual(inputs(afterBreak([pane: mark()]).held), [enter, key("q")])
    }

    func testAHeldBatchThatTheMarkCoversHasArrived() {
        holdEnter()
        outbox.linkLost()
        XCTAssertEqual(inputs(afterBreak([pane: mark(1)]).held), [key("q")])
    }

    func testDroppedKeysAreBurnedOnEachConnectionUntilAMarkShowsIt() {
        holdEnter()
        let burn = KeyOutbox.Burn(pane: pane, number: 2)
        XCTAssertEqual(outbox.drop(pane), burn)
        XCTAssertNil(outbox.held(on: pane))
        XCTAssertNil(outbox.drop(pane))
        outbox.linkLost()
        XCTAssertEqual(afterBreak([pane: mark()]).burns, [burn])
        outbox.linkLost()
        XCTAssertEqual(afterBreak([pane: mark(2)]).burns, [])
        outbox.linkLost()
        XCTAssertEqual(afterBreak([pane: mark(2)]).burns, [])
    }

    func testANumberIsNeverUsedAgain() {
        holdEnter()
        _ = outbox.drop(pane)
        let next = put(key("a"))[0]
        XCTAssertEqual(next.number, 3)
        XCTAssertEqual(next.after, 0)
    }

    // MARK: - Marks

    func testAMarkReadsFromItsLineAndAGonePaneHasNone() {
        XCTAssertEqual(PaneMark("7:1:10:a:b"), mark(7, program: "a:b"))
        XCTAssertEqual(PaneMark(":1:10:fish"), mark())
        XCTAssertNil(PaneMark(":1::"), "tmux answers this for a Pane that is gone")
        XCTAssertNil(PaneMark("can't find pane: %9"))
        XCTAssertEqual(PaneMark.panes(["%1:7:1:10:fish", "%2::1:10:fish", "junk"]), [pane: mark(7), other: mark()])
    }

    func testEachOutboxCountsUnderItsOwnName() {
        XCTAssertEqual(KeyOutbox(token: "a1").option, "@muxify-mac-in-a1")
        XCTAssertNotEqual(KeyOutbox(token: "a1").option, KeyOutbox(token: "b2").option)
    }
}
