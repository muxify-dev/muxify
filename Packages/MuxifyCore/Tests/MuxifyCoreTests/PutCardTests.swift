import XCTest
@testable import MuxifyCore

/// "Put this card at this key" (ADR 0139): the card takes the key that a peer chose on the shared scale. A Sidebar is
/// written as in `BenchLineTests`, and the word at position `n` has the key `n` (1 to 9), so `2V` is between the cards at
/// 2 and 3.
final class PutCardTests: XCTestCase {
    private func board(_ sidebar: String) -> TopicTransaction {
        var notation = SidebarNotation(sidebar)
        for index in notation.records.indices { notation.records[index].sortKey = SortKey(String(Int(notation.records[index].order!) + 1)) }
        for index in notation.boardSessions.indices { notation.boardSessions[index].sortKey = SortKey(String(Int(notation.boardSessions[index].order) + 1)) }
        if let line = notation.line { notation.line?.sortKey = SortKey(String(Int(line.order) + 1)) }
        return notation.transaction
    }

    private func sidebar(_ transaction: TopicTransaction) -> String {
        let cut = transaction.cut
        func name(_ card: BoardCard) -> String {
            switch card {
            case .topic(let record): record.id
            case .session(let session): "~" + session.id
            }
        }
        return (cut.pinned.map { "📌" + name($0) } + cut.above.map(name) + ["|"] + cut.below.map(name)).joined(separator: " ")
    }

    private func key(_ id: String, in transaction: TopicTransaction) -> SortKey? {
        transaction.entries.first { $0.id == .topic(id) }?.sortKey
    }

    private func key(_ text: String) -> SortKey { SortKey(text)! }

    func testACardTakesTheKeyAboveTheLineAndKeepsItExactly() throws {
        var board = board("a b c | d e")
        try board.place(.topic("d"), at: key("2V"))
        XCTAssertEqual(sidebar(board), "a b d c | e")
        XCTAssertEqual(self.key("d", in: board), key("2V"), "the key is the peer's, with no random digits")
    }

    func testAKeyPastTheLinePutsTheCardOnTheBenchAndAKeyBeforeItBringsItBack() throws {
        var board = board("a b c | d e")
        try board.place(.topic("b"), at: key("5V"))
        XCTAssertEqual(sidebar(board), "a c | d b e", "a move across the line, as Bench makes it")
        try board.place(.topic("b"), at: key("1V"))
        XCTAssertEqual(sidebar(board), "a b c | d e")
    }

    func testAKeyAtTheLinesKeyPutsTheCardLastAboveTheLine() throws {
        var board = board("a b c | d e")
        try board.place(.topic("a"), at: key("4"))
        XCTAssertEqual(sidebar(board), "b c a | d e")
        let landed = try XCTUnwrap(self.key("a", in: board))
        XCTAssertTrue(key("3") < landed && landed < key("4"), "\(landed)")
    }

    func testAKeyThatAnotherCardHasGivesAKeyRightAfterThatCard() throws {
        var board = board("a b c | d e")
        try board.place(.topic("d"), at: key("2"))
        XCTAssertEqual(sidebar(board), "a b d c | e")
        let landed = try XCTUnwrap(self.key("d", in: board))
        XCTAssertTrue(key("2") < landed && landed < key("3"), "\(landed)")
        let keys = board.entries.compactMap(\.sortKey) + [board.benchLine?.sortKey].compactMap { $0 }
        XCTAssertEqual(Set(keys).count, keys.count, "the keys stay unique")

        try board.place(.topic("a"), at: key("6"))
        XCTAssertEqual(sidebar(board), "b d c | e a", "a tie with the last card of the Bench goes after it")
    }

    func testAPinnedCardStaysPinnedAndMovesAmongThePinnedCardsOnly() throws {
        var board = board("📌p 📌q 📌r a | b")
        try board.place(.topic("r"), at: key("1V"))
        XCTAssertEqual(sidebar(board), "📌p 📌r 📌q a | b")
        try board.place(.topic("p"), at: key("9"))
        XCTAssertEqual(sidebar(board), "📌r 📌q 📌p a | b", "a key past the line does not unpin")
        try board.place(.topic("p"), at: key("1V"))
        XCTAssertEqual(sidebar(board), "📌r 📌p 📌q a | b", "a tie with a Pinned card is after it")
    }

    func testAPinnedCardsTieIsOnlyWithOtherPinnedCards() throws {
        var board = board("📌p 📌q a | b")
        try board.place(.topic("q"), at: key("3"))
        XCTAssertEqual(sidebar(board), "📌p 📌q a | b", "the key of a card that is not Pinned is not a tie")
        XCTAssertEqual(self.key("q", in: board), key("3"))
    }

    // MARK: A new card after the last one of every shown machine (ADR 0152)

    func testANewCardGoesAfterTheSharedKeyAndNoOtherCardMoves() throws {
        var board = board("a b | c")
        let before = board.entries, line = board.benchLine
        try board.create(TopicRecord(id: "new", title: "new"), after: key("2V"))
        XCTAssertEqual(sidebar(board), "a b new | c")
        let landed = try XCTUnwrap(self.key("new", in: board))
        XCTAssertTrue(key("2V") < landed && landed < key("3"), "\(landed) is after the other machine's card and above this line at 3")
        XCTAssertEqual(board.entries.filter { $0.id != .topic("new") }, before)
        XCTAssertEqual(board.benchLine, line)
    }

    func testASharedKeyPastTheLineTakesTheLineAndTheBenchedCardsItPassesAlong() throws {
        var board = board("a b | c d e")
        try board.create(TopicRecord(id: "new", title: "new"), after: key("5V"))
        XCTAssertEqual(sidebar(board), "a b new | c d e", "every Benched card stays on the Bench, in its order")
        let new = try XCTUnwrap(self.key("new", in: board)), line = try XCTUnwrap(board.benchLine?.sortKey)
        XCTAssertTrue(key("5V") < new && new < line, "\(new), \(line)")
        XCTAssertEqual(self.key("e", in: board), key("6"), "a Benched card past the shared key keeps its key")
        XCTAssertTrue(try XCTUnwrap(self.key("d", in: board)) < key("6"))
        XCTAssertEqual(self.key("a", in: board), key("1"))
    }

    func testASharedKeyAtTheLineOrPastEveryCardStillPutsTheCardAfterIt() throws {
        for shared in ["3", "4", "5", "zz"] {
            var board = board("a b | c d")
            try board.create(TopicRecord(id: "new", title: "new"), after: key(shared))
            XCTAssertEqual(sidebar(board), "a b new | c d", shared)
            XCTAssertTrue(key(shared) < (try XCTUnwrap(self.key("new", in: board))), shared)
            let keys = board.entries.compactMap(\.sortKey) + [board.benchLine?.sortKey].compactMap { $0 }
            XCTAssertEqual(Set(keys).count, keys.count, "\(shared): the keys stay unique")
        }
    }

    func testASharedKeyBeforeTheLastCardAboveChangesNothingAboutThePlace() throws {
        var board = board("a b | c")
        try board.create(TopicRecord(id: "new", title: "new"), after: key("1V"))
        XCTAssertEqual(sidebar(board), "a b new | c")
        XCTAssertTrue(key("2") < (try XCTUnwrap(self.key("new", in: board))))
    }

    func testUnbenchUnpinAndANewBoardSessionGoAfterTheSharedKeyToo() throws {
        var board = board("📌p a | b c")
        try board.unbench(.topic("c"), after: key("4V"))
        XCTAssertEqual(sidebar(board), "📌p a c | b")
        XCTAssertTrue(key("4V") < (try XCTUnwrap(self.key("c", in: board))))

        var pins = self.board("📌p a | b")
        try pins.pin(.topic("p"), false, after: key("2V"))
        XCTAssertEqual(sidebar(pins), "a p | b")
        XCTAssertTrue(key("2V") < (try XCTUnwrap(self.key("p", in: pins))))

        var sessions = self.board("a | b")
        sessions.addToBoard(BoardSession(id: "s", order: 0), after: key("7"))
        XCTAssertEqual(sidebar(sessions), "a ~s | b")
        XCTAssertTrue(key("7") < (try XCTUnwrap(sessions.boardSessions.first?.sortKey)))
    }

    func testCreateInThePlaceOfABoardSessionKeepsThatPlace() throws {
        var board = board("a ~s b | c")
        try board.create(TopicRecord(id: "new", title: "new"), replacingSession: "s", after: key("8"))
        XCTAssertEqual(sidebar(board), "a new b | c")
    }

    func testTheLastKeyAboveIsOfAKeyedCardAboveTheLineThatIsNotPinned() {
        func last(_ sidebar: String, unkeyed: Bool = false) -> SortKey? {
            let board = board(sidebar)
            var contents = TopicContents(records: board.records, benchLine: board.benchLine, boardSessions: board.boardSessions)
            if unkeyed { for index in contents.records.indices { contents.records[index].sortKey = nil } }
            return contents.lastKeyAbove
        }
        XCTAssertEqual(last("📌p a b | c"), key("3"))
        XCTAssertNil(last("📌p | c"))
        XCTAssertNil(last("a b | c", unkeyed: true), "an older Host sends no keys")
    }

    func testASecondPutOfTheSameKeyChangesNothing() throws {
        for requested in ["2V", "2", "4", "6", "5V"] {
            var board = board("a b c | d e")
            try board.place(.topic("d"), at: key(requested))
            let first = (sidebar(board), board.entries, board.benchLine)
            try board.place(.topic("d"), at: key(requested))
            XCTAssertEqual(sidebar(board), first.0, requested)
            XCTAssertEqual(board.entries, first.1, "\(requested): the same keys")
            XCTAssertEqual(board.benchLine, first.2)
        }
    }

    func testAKeyThatTheCardHasWritesNothing() {
        let board = board("a b c | d e")
        let change = try? TopicOrder.putting(.topic("b"), at: key("2"), in: board.cut)
        XCTAssertEqual(change, BoardChange())
    }

    func testABoardSessionPutPastTheLineLeavesTheBoard() throws {
        var board = board("a ~s b | c")
        try board.place(.session("s"), at: key("5"))
        XCTAssertEqual(sidebar(board), "a b | c")
        XCTAssertTrue(board.boardSessions.isEmpty)

        var above = self.board("a ~s b | c")
        try above.place(.session("s"), at: key("3V"))
        XCTAssertEqual(sidebar(above), "a b ~s | c")
    }

    func testACardThatIsNotThereOrIsSettledIsTheMovesError() throws {
        var board = board("a b | c")
        let moveError = (try? TopicOrder.moving(.topic("nope"), to: .after(.topic("a")), in: board.cut)) == nil
        XCTAssertTrue(moveError)
        XCTAssertThrowsError(try board.place(.topic("nope"), at: key("2V"))) { error in
            XCTAssertEqual("\(error)", TopicOrder.Failure.sourceUnavailable.description, "the error of a move of a card that is gone")
        }
        let before = board.records.first { $0.id == "a" }!
        var settled = before
        settled.settledAt = "2026-10-30T00:00:00Z"
        try board.apply(TopicRecordChange(before: before, after: settled))
        XCTAssertThrowsError(try board.place(.topic("a"), at: key("2V")))
    }

    /// The 2 random digits of a new key can be the ones that the card has now: 1 time in 3782 when it returns to the same
    /// neighbors. The card changed all the same, so the change must hold it.
    func testAReturningCardIsInTheChangeWhenItsNewKeyIsItsOldKey() throws {
        let same = SortKey.DigitSource { 1 }
        func cut(_ cards: [BoardCard]) -> BenchLineCut<BoardCard> { BenchLineCut(cards, line: key("5")) }
        var first = TopicRecord(id: "first")
        first.sortKey = key("2")
        var returning = TopicRecord(id: "returning")
        let old = try XCTUnwrap(TopicOrder.inserting(.topic(returning), in: cut([.topic(first)]), digits: same).entries.records.first)
        returning.sortKey = old.sortKey
        XCTAssertEqual(TopicOrder.inserting(.topic(returning), in: cut([.topic(first)]), digits: same).entries.records, [old],
                       "a Settled Topic that Reopen brings back to its old key")

        first.isPinned = true
        let pinned = try XCTUnwrap(TopicOrder.pinning(.topic("returning"), true, in: cut([.topic(first), .topic(returning)]), digits: same)
            .entries.records.first)
        returning.sortKey = pinned.sortKey
        XCTAssertEqual(try TopicOrder.pinning(.topic("returning"), true, in: cut([.topic(first), .topic(returning)]), digits: same).entries.records,
                       [pinned], "a card that Pin gives the key it has")
    }
}
