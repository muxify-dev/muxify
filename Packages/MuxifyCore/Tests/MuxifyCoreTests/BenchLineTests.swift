import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// The order of the Board with one Bench line (ADR 0106). A Sidebar is written as its cards in order: `📌name` is
/// Pinned, `~name` is a Board Session, `|` is the Bench line. The cards before the line show; the cards after it wait.
final class BenchLineTests: XCTestCase {
    private func transaction(_ sidebar: String) -> TopicTransaction { SidebarNotation(sidebar).transaction }

    /// The Sidebar as the transaction's order shows it.
    private func sidebar(_ transaction: TopicTransaction) -> String {
        let cut = transaction.cut
        return (cut.pinned.map { "📌" + name($0) } + cut.above.map(name) + ["|"] + cut.below.map(name)).joined(separator: " ")
    }

    private func name(_ entry: BoardCard) -> String {
        switch entry {
        case .topic(let record): return record.id
        case .session(let session): return "~" + session.id
        }
    }

    private func settling(_ id: String, in transaction: inout TopicTransaction) throws {
        let before = transaction.records.first { $0.id == id }!
        var after = before
        after.settledAt = "2026-10-30T00:00:00Z"
        try transaction.apply(TopicRecordChange(before: before, after: after))
    }

    func testANewTopicLandsDirectlyAboveTheLine() throws {
        var board = transaction("📌notes a b | c d")
        try board.create(TopicRecord(id: "new", title: "new"))
        XCTAssertEqual(sidebar(board), "📌notes a b new | c d")
    }

    func testANewTopicInThePlaceOfABoardSessionTakesItsPlace() throws {
        var board = transaction("a ~s b | c")
        try board.create(TopicRecord(id: "new", title: "new"), replacingSession: "s")
        XCTAssertEqual(sidebar(board), "a new b | c")
        XCTAssertTrue(board.boardSessions.isEmpty)
    }

    func testANewBoardSessionLandsDirectlyAboveTheLineAndAnotherAddKeepsIt() {
        var board = transaction("a b | c")
        board.addToBoard(BoardSession(id: "s", order: 0, session: .object(["name": .string("s")])))
        let before = board.entries
        board.addToBoard(BoardSession(id: "s", order: 0))
        XCTAssertEqual(board.entries, before)
        XCTAssertEqual(sidebar(board), "a b ~s | c")
    }

    func testUnpinLandsLastAboveTheLine() throws {
        var board = transaction("📌notes 📌docs a b | c")
        try board.pin(.topic("docs"), false)
        XCTAssertEqual(sidebar(board), "📌notes a b docs | c")
        try board.pin(.topic("c"), true)
        XCTAssertEqual(sidebar(board), "📌notes 📌c a b docs |", "Pin takes a card from below the line too")
        try board.pin(.topic("c"), false)
        XCTAssertEqual(sidebar(board), "📌notes a b docs c |")
    }

    func testSettleAndForgetLeaveNoGapAndTheLineStays() throws {
        var board = transaction("a b | c d")
        try settling("a", in: &board)
        XCTAssertEqual(sidebar(board), "b | c d")
        try board.forget(["c"])
        XCTAssertEqual(sidebar(board), "b | d")
        board.takeOffBoard("nothing")
        XCTAssertEqual(sidebar(board), "b | d")
    }

    func testReopenBringsATopicBackAtTheTopOfTheBench() throws {
        var board = transaction("a | b")
        try settling("a", in: &board)
        let before = board.records.first { $0.id == "a" }!
        var after = before
        after.settledAt = nil
        try board.apply(TopicRecordChange(before: before, after: after))
        XCTAssertEqual(sidebar(board), "| a b")
    }

    func testBenchPutsTheCardFirstBelowTheLine() throws {
        var board = transaction("a b c | d")
        try board.bench(.topic("b"))
        XCTAssertEqual(sidebar(board), "a c | b d")
        XCTAssertThrowsError(try board.bench(.topic("d")), "a card below the line is benched already")
    }

    func testBenchTakesABoardSessionOffTheBoard() throws {
        var board = transaction("a ~s | b")
        try board.bench(.session("s"))
        XCTAssertEqual(sidebar(board), "a | b")
        XCTAssertTrue(board.boardSessions.isEmpty)
    }

    func testUnbenchPutsTheCardLastAboveTheLineAndNoOtherCardMoves() throws {
        var board = transaction("a b | c d e")
        try board.unbench(.topic("d"))
        XCTAssertEqual(sidebar(board), "a b d | c e")
        XCTAssertThrowsError(try board.unbench(.topic("a")), "a card above the line is unbenched already")
    }

    func testRaiseTheLineBenchesTheLastCardAboveIt() {
        var board = transaction("a b c | d")
        board.raiseBenchLine()
        XCTAssertEqual(sidebar(board), "a b | c d")
        board.raiseBenchLine()
        board.raiseBenchLine()
        board.raiseBenchLine()
        XCTAssertEqual(sidebar(board), "| a b c d", "with no card above it, Raise changes nothing")
    }

    func testRaiseTheLinePastADormantBoardSessionRemovesIt() {
        var board = transaction("a ~r ~s | b")
        XCTAssertTrue(board.boardSessions.contains { $0.id == "s" })
        board.raiseBenchLine()
        XCTAssertEqual(sidebar(board), "a ~r | b")
        XCTAssertEqual(board.boardSessions.map(\.id), ["r"], "the passed card left the Board, as Bench does it, and the one above it stays")
    }

    func testLowerTheLineUnbenchesTheFirstCardBelowIt() {
        var board = transaction("a | b c")
        board.lowerBenchLine()
        XCTAssertEqual(sidebar(board), "a b | c")
        board.lowerBenchLine()
        board.lowerBenchLine()
        XCTAssertEqual(sidebar(board), "a b c |", "with no card below it, Lower changes nothing")
    }

    /// The place of each card, by name: what a move of the line must not change. Its `order` mirror is tested with the
    /// import (`SortKeyImportTests`) and in `TopicStoreTests`.
    private func cardOrders(_ transaction: TopicTransaction) -> [String: SortKey] {
        Dictionary(uniqueKeysWithValues: transaction.entries.map { (name($0), $0.place) })
    }

    func testRaiseAndLowerChangeOnlyTheLineWhenAnOrderFitsBetweenItsNeighbours() throws {
        var board = transaction("a b c | d e")
        let before = cardOrders(board)
        board.raiseBenchLine()
        XCTAssertEqual(sidebar(board), "a b | c d e")
        XCTAssertEqual(cardOrders(board), before)
        board.lowerBenchLine()
        board.lowerBenchLine()
        XCTAssertEqual(sidebar(board), "a b c d | e")
        XCTAssertEqual(cardOrders(board), before)
        try board.moveBenchLine(after: nil)
        XCTAssertEqual(sidebar(board), "| a b c d e")
        XCTAssertEqual(cardOrders(board), before)
        try board.moveBenchLine(after: .topic("e"))
        XCTAssertEqual(sidebar(board), "a b c d e |")
        XCTAssertEqual(cardOrders(board), before)
    }

    func testTheLineNeverChangesACardEvenWhenNoNumberFitsBetweenItsNeighbours() {
        var a = TopicRecord(id: "a", title: "a"), b = TopicRecord(id: "b", title: "b"), c = TopicRecord(id: "c", title: "c")
        a.order = 1
        b.order = 1.nextUp
        c.order = 6
        var board = TopicTransaction(records: [a, b, c])
        board.benchLine = BenchLinePlace(order: 5)
        let before = cardOrders(board)
        XCTAssertEqual(sidebar(board), "a b | c")
        board.raiseBenchLine()
        XCTAssertEqual(sidebar(board), "a | b c", "a key fits between the keys of two neighbouring numbers")
        XCTAssertEqual(cardOrders(board), before)
    }

    func testMoveTheLineAfterACard() throws {
        var board = transaction("a b | c d e")
        try board.moveBenchLine(after: .topic("d"))
        XCTAssertEqual(sidebar(board), "a b c d | e")
        try board.moveBenchLine(after: .topic("a"))
        XCTAssertEqual(sidebar(board), "a | b c d e")
        try board.moveBenchLine(after: nil)
        XCTAssertEqual(sidebar(board), "| a b c d e", "no card puts the line above every card")
        XCTAssertThrowsError(try board.moveBenchLine(after: .topic("gone")))
    }

    func testMovingTheLineAboveABoardSessionTakesItOffTheBoard() throws {
        var board = transaction("a ~s b | c")
        try board.moveBenchLine(after: .topic("a"))
        XCTAssertEqual(sidebar(board), "a | b c")
        XCTAssertTrue(board.boardSessions.isEmpty)
    }

    func testAMoveNextToACardAcrossTheLineLeavesTheLineWhereItIs() throws {
        var board = transaction("a b | c d e f g h")
        try board.move(.topic("a"), to: .after(.topic("g")))
        XCTAssertEqual(sidebar(board), "b | c d e f g a h", "the card goes to the Bench, and one card fewer shows")
        try board.move(.topic("h"), to: .before(.topic("b")))
        XCTAssertEqual(sidebar(board), "h b | c d e f g a", "the card goes above the line, and one more card shows")
    }

    func testAMoveThatSendsABoardSessionBelowTheLineTakesItOffTheBoard() throws {
        var board = transaction("a ~s | b")
        try board.move(.session("s"), to: .after(.topic("b")))
        XCTAssertEqual(sidebar(board), "a | b")
        XCTAssertTrue(board.boardSessions.isEmpty)
        XCTAssertThrowsError(try board.move(.topic("gone"), to: .before(.topic("a"))))
    }

    func testReplaceFromBenchPutsTheReplacedCardAtTheEndOfTheList() throws {
        var board = transaction("a b | c d")
        try board.replaceFromBench(.topic("a"), with: .topic("d"))
        XCTAssertEqual(sidebar(board), "d b | c a")
        XCTAssertThrowsError(try board.replaceFromBench(.topic("c"), with: .topic("a")), "the card to replace is below the line")
        XCTAssertThrowsError(try board.replaceFromBench(.topic("d"), with: .topic("b")), "the card to put in is above the line")
    }

    func testChooseUnbenchedPutsTheChosenCardsAboveTheLineInThatOrder() throws {
        var board = transaction("📌p a b c | d e")
        try board.chooseUnbenched([.topic("e"), .topic("a")])
        XCTAssertEqual(sidebar(board), "📌p e a | b c d")

        var none = transaction("a b | c")
        try none.chooseUnbenched([])
        XCTAssertEqual(sidebar(none), "| a b c")

        XCTAssertThrowsError(try board.chooseUnbenched([.topic("b"), .topic("b")]))
        XCTAssertThrowsError(try board.chooseUnbenched([.topic("p")]), "a Pinned card is neither above nor below the line")
        XCTAssertThrowsError(try board.chooseUnbenched([.topic("gone")]))
    }

    func testChooseUnbenchedTakesTheBoardSessionsThatItDoesNotChooseOffTheBoard() throws {
        var board = transaction("~keep ~drop a | ~below")
        try board.chooseUnbenched([.session("keep"), .topic("a")])
        XCTAssertEqual(sidebar(board), "~keep a | ~below")
        XCTAssertEqual(board.boardSessions.map(\.id).sorted(), ["below", "keep"], "only a card that crossed the line leaves")
    }

    func testABenchKeepsTheStoredLine() throws {
        var board = transaction("a b | c d")
        try board.bench(.topic("a"))
        XCTAssertEqual(sidebar(board), "b | a c d")
        XCTAssertEqual(board.benchLine?.place, SortKey(legacyOrder: 2), "Bench writes only the card: the line keeps its place")
    }

    /// Move Up and Move Down count the line as a neighbor: a step past it moves the card across.
    func testMoveStepsCountTheLineAsANeighbor() throws {
        var board = transaction("a b | c d")
        func step(_ id: String, _ step: TopicCards.Step, benchShown: Bool = true) throws {
            let outcome = TopicCards.step(.topic(id), step, in: board.cut, benchShown: benchShown)
            try board.apply(outcome, to: .topic(id))
        }
        try step("b", .down)
        XCTAssertEqual(sidebar(board), "a | b c d", "Down from the last card above the line benches it")
        try step("b", .up)
        XCTAssertEqual(sidebar(board), "a b | c d", "Up from the first card below the line unbenches it")
        try step("c", .down)
        XCTAssertEqual(sidebar(board), "a b | d c")
        try step("c", .up, benchShown: false)
        XCTAssertEqual(sidebar(board), "a b c | d", "a hidden Bench has no card to reorder with, so Up unbenches")
    }

    func testMovingABoardSessionPastTheLineTakesItOffTheBoard() throws {
        var board = transaction("a ~s | b")
        try board.apply(TopicCards.step(.session("s"), .down, in: board.cut), to: .session("s"))
        XCTAssertEqual(sidebar(board), "a | b")
        XCTAssertTrue(board.boardSessions.isEmpty)
    }

    /// What the transaction writes for `body`: each card's order and the line's, by name, for the entries that changed.
    private func writes(_ transaction: TopicTransaction, _ body: (inout TopicTransaction) throws -> Void) rethrows -> [String: SortKey] {
        var after = transaction
        try body(&after)
        func orders(_ transaction: TopicTransaction) -> [String: SortKey] {
            var orders = cardOrders(transaction)
            orders["|"] = transaction.benchLine?.place
            return orders
        }
        let before = orders(transaction)
        return orders(after).filter { before[$0.key] != $0.value }
    }

    func testANewTopicWritesOnlyTheNewTopicWhenAnOrderFits() throws {
        let board = transaction("📌notes a b c | d e f")
        let written = try writes(board) { try $0.create(TopicRecord(id: "new", title: "new")) }
        XCTAssertEqual(Array(written.keys), ["new"], "no other card and not the line is written")
        var after = board
        try after.create(TopicRecord(id: "new", title: "new"))
        XCTAssertEqual(sidebar(after), "📌notes a b c new | d e f")
    }

    func testUnpinAndUnbenchWriteOnlyTheMovedCardWhenAnOrderFits() throws {
        let board = transaction("📌notes 📌docs a b | c d e")
        XCTAssertEqual(Array(try writes(board) { try $0.pin(.topic("docs"), false) }.keys), ["docs"])
        XCTAssertEqual(Array(try writes(board) { try $0.unbench(.topic("d")) }.keys), ["d"])
        XCTAssertEqual(Array(try writes(board) { try $0.bench(.topic("a")) }.keys), ["a"])
    }

    func testANewBoardSessionWritesOnlyItself() {
        let board = transaction("a b | c")
        XCTAssertEqual(Array(writes(board) { $0.addToBoard(BoardSession(id: "s", order: 99)) }.keys), ["~s"],
                       "the order that the Board Session carries is ignored: it gets the order of its place")
    }

    func testNoCardIsRenumberedWhenAKeyFitsAboveTheLine() throws {
        var a = TopicRecord(id: "a", title: "a"), b = TopicRecord(id: "b", title: "b"), c = TopicRecord(id: "c", title: "c")
        a.order = 1
        b.order = 1.nextUp
        c.order = 6
        var board = TopicTransaction(records: [a, b, c])
        board.benchLine = BenchLinePlace(order: 5)
        try board.create(TopicRecord(id: "new", title: "new"))
        XCTAssertEqual(sidebar(board), "a b new | c", "no order fits between 1.nextUp and the line at 5? one does, so the line and c stay")
        XCTAssertEqual(board.records.first { $0.id == "c" }?.order, 6)
        XCTAssertEqual(board.benchLine?.place, SortKey(legacyOrder: 5))
    }

    func testALegacyBoardSessionImportLandsLastAboveTheLineWhateverItsOldOrder() {
        var board = transaction("a b | c d")
        board.addToBoard(BoardSession(id: "old", order: -50))
        board.addToBoard(BoardSession(id: "older", order: 500))
        XCTAssertEqual(sidebar(board), "a b ~old ~older | c d")
    }

    /// An older Muxify's Lock in tmux becomes a Board Session of the state database, last above the line, and the Session
    /// points at it; a new Topic then lands directly above the line, under that Board Session.
    func testAnImportedLegacyLockIsABoardSessionAboveTheLineAndANewTopicLandsUnderIt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-bench-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TopicStore(paths: MuxifyPaths(environment: ["XDG_STATE_HOME": root.path], home: "/nonexistent"))
        try store.write { board in
            for id in ["pin", "existing", "benched"] { try board.create(TopicRecord(id: id, title: id)) }
            try board.pin(.topic("pin"), true)
            try board.bench(.topic("benched"))
        }
        var snapshot = TmuxSnapshot(windows: [.fixture(id: "@5", sessionID: "$5", sessionName: "locked", legacyLockOrder: 2)],
                                    clients: [], panes: [], serverRunning: true, serverID: "test")
        var commands: [[String]] = []
        XCTAssertTrue(try BoardSession.importLegacy(from: &snapshot, into: store) { commands.append($0) })
        XCTAssertEqual(commands, [["set-option", "-t", "$5", "@muxify_session_id", "$5"], ["set-option", "-u", "-t", "$5", BoardSession.legacyOption]])
        XCTAssertEqual(snapshot.windows.first?.savedSessionID, "$5", "the Session does not point at its Board Session")
        XCTAssertNil(snapshot.windows.first?.legacyLockOrder)
        XCTAssertEqual(try store.write { sidebar($0) }, "📌pin existing ~$5 | benched")
        let created = try store.write { board -> String in
            try board.create(TopicRecord(id: "new", title: "new"))
            return sidebar(board)
        }
        XCTAssertEqual(created, "📌pin existing ~$5 new | benched")
    }
}
