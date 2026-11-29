import XCTest
@testable import MuxifyCore

/// The order of the Board with one Bench line (ADR 0106). A Sidebar is written as its cards in order: `📌name` is
/// Pinned, `~name` is a Board Session, `|` is the Bench line. The cards before the line show; the cards after it wait.
final class BenchLineTests: XCTestCase {
    /// The transaction for `sidebar`, with each card and the line in the order that it has there.
    private func transaction(_ sidebar: String) -> TopicTransaction {
        var records: [TopicRecord] = [], boardSessions: [BoardSession] = [], line: Double?
        for (order, card) in sidebar.split(separator: " ").enumerated() {
            var name = String(card)
            if name == "|" {
                line = Double(order)
                continue
            }
            let pinned = name.hasPrefix("📌")
            if pinned { name.removeFirst() }
            if name.hasPrefix("~") {
                boardSessions.append(BoardSession(id: String(name.dropFirst()), order: Double(order), isPinned: pinned, isGuest: false))
                continue
            }
            var record = TopicRecord(id: name, title: name)
            record.order = Double(order)
            record.isPinned = pinned
            records.append(record)
        }
        var transaction = TopicTransaction(records: records)
        transaction.boardSessions = boardSessions
        transaction.benchLine = line
        return transaction
    }

    /// The Sidebar as the transaction's order shows it.
    private func sidebar(_ transaction: TopicTransaction) -> String {
        let all = transaction.entries
        let pinned = TopicOrder.sorted(all).filter(\.isPinned).map { "📌" + name($0) }
        let cut = TopicOrder.cut(all)
        return (pinned + cut.above.map(name) + ["|"] + cut.below.map(name)).joined(separator: " ")
    }

    private func name(_ entry: BoardCard) -> String {
        switch entry {
        case .topic(let record): return record.id
        case .session(let session): return "~" + session.id
        case .benchLine: return "|"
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
        board.addToBoard(BoardSession(id: "s", order: 0, isGuest: false, session: .object(["name": .string("s")])))
        let before = board.entries
        board.addToBoard(BoardSession(id: "s", order: 0, isGuest: false))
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
        var board = transaction("a ~s | b")
        XCTAssertTrue(board.boardSessions.contains { $0.id == "s" })
        board.raiseBenchLine()
        XCTAssertEqual(sidebar(board), "a | b")
        XCTAssertTrue(board.boardSessions.isEmpty, "the card left the Board, as Bench does it")
    }

    func testLowerTheLineUnbenchesTheFirstCardBelowIt() {
        var board = transaction("a | b c")
        board.lowerBenchLine()
        XCTAssertEqual(sidebar(board), "a b | c")
        board.lowerBenchLine()
        board.lowerBenchLine()
        XCTAssertEqual(sidebar(board), "a b c |", "with no card below it, Lower changes nothing")
    }

    /// The order of each card, by name: what a move of the line must not change when space exists.
    private func cardOrders(_ transaction: TopicTransaction) -> [String: Double] {
        Dictionary(uniqueKeysWithValues: transaction.records.map { ($0.id, $0.order ?? .nan) })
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

    func testTheLineRenumbersTheCardsOnlyWhenNoOrderFitsBetweenItsNeighbours() {
        var a = TopicRecord(id: "a", title: "a"), b = TopicRecord(id: "b", title: "b"), c = TopicRecord(id: "c", title: "c")
        a.order = 1
        b.order = 1.nextUp
        c.order = 6
        var board = TopicTransaction(records: [a, b, c])
        board.benchLine = 5
        XCTAssertEqual(sidebar(board), "a b | c")
        board.raiseBenchLine()
        XCTAssertEqual(sidebar(board), "a | b c", "no order fits between two neighbouring orders, so the cards are renumbered")
        XCTAssertEqual(Set(cardOrders(board).values).count, 3)
    }

    func testMoveTheLineAfterACard() throws {
        var board = transaction("a b | c d e")
        try board.moveBenchLine(after: .topic("d"))
        XCTAssertEqual(sidebar(board), "a b c d | e")
        try board.moveBenchLine(after: .topic("a"))
        XCTAssertEqual(sidebar(board), "a | b c d e")
        XCTAssertThrowsError(try board.moveBenchLine(after: .benchLine))
    }

    func testMovingTheLineAboveABoardSessionTakesItOffTheBoard() throws {
        var board = transaction("a ~s b | c")
        try board.moveBenchLine(after: .topic("a"))
        XCTAssertEqual(sidebar(board), "a | b c")
        XCTAssertTrue(board.boardSessions.isEmpty)
    }

    func testATradeBetweenAShownCardAndACardDeepInTheBenchSwapsTheTwo() throws {
        var board = transaction("a b | c d e f g h")
        try board.trade(.topic("a"), with: .topic("g"))
        XCTAssertEqual(sidebar(board), "g b | c d e f a h")
    }

    func testATradeThatSendsABoardSessionBelowTheLineTakesItOffTheBoard() throws {
        var board = transaction("a ~s | b")
        try board.trade(.session("s"), with: .topic("b"))
        XCTAssertEqual(sidebar(board), "a b |")
        XCTAssertTrue(board.boardSessions.isEmpty)
        XCTAssertThrowsError(try board.trade(.benchLine, with: .topic("a")))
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
        XCTAssertNotNil(board.benchLine)
    }

    /// Move Up and Move Down count the line as a neighbor: a step past it moves the card across.
    func testMoveStepsCountTheLineAsANeighbor() throws {
        var board = transaction("a b | c d")
        func step(_ id: String, _ step: TopicCards.Step, benchShown: Bool = true) throws {
            let outcome = TopicCards.step(.topic(id), step, in: board.entries, benchShown: benchShown)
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
        try board.apply(TopicCards.step(.session("s"), .down, in: board.entries), to: .session("s"))
        XCTAssertEqual(sidebar(board), "a | b")
        XCTAssertTrue(board.boardSessions.isEmpty)
    }
}
