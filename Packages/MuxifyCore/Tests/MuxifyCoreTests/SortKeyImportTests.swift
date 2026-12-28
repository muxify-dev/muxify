import XCTest
@testable import MuxifyCore

/// The move from the `order` number to the sort key (ADR 0138): the Board shows what it showed, and an older build still reads `order`.
final class SortKeyImportTests: XCTestCase {
    private var root: URL!
    private var paths: MuxifyPaths!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-keys-" + UUID().uuidString)
        paths = MuxifyPaths(environment: ["XDG_STATE_HOME": root.path], home: "/nonexistent")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    /// A database as the build before the keys left it.
    private func oldDatabase() throws -> SQLiteConnection {
        try StateDatabase.open(paths, migrations: Array(StateDatabase.migrations.prefix(StateDatabase.migrations.count - 1)), imports: [])
    }

    private func topic(_ c: SQLiteConnection, _ id: String, order: Double, created: String? = nil, pinned: Bool = false, settled: Bool = false) throws {
        try c.execute(#"INSERT INTO topics (id, title, "order", created_at, pinned, settled_at) VALUES (?, ?, ?, ?, ?, ?)"#,
                      id, id, order, created, pinned, settled ? "2026-01-01T00:00:00Z" : nil)
    }

    /// The Board in the order of the keys.
    private func shown(_ contents: TopicContents) -> String {
        let cut = BenchLineCut(BoardCard.all(records: contents.records, boardSessions: contents.boardSessions), line: contents.benchLine?.place)
        func name(_ card: BoardCard) -> String {
            switch card {
            case .topic(let record): return record.id
            case .session(let session): return "~" + session.id
            }
        }
        return (cut.pinned.map { "📌" + name($0) } + cut.above.map(name) + ["|"] + cut.below.map(name)).joined(separator: " ")
    }

    /// The contents as an older build and the Mac's own UI read them: `order` only, with no key.
    private func byOrder(_ contents: TopicContents) -> TopicContents {
        var older = contents
        older.records = contents.records.map(\.withoutSortKey)
        older.boardSessions = contents.boardSessions.map(\.withoutSortKey)
        older.benchLine = contents.benchLine.map { BenchLinePlace(order: $0.order) }
        return older
    }

    /// The contents as the file holds them, before an import of this open has run.
    private func raw() throws -> TopicContents {
        try TopicTable.contents(try StateDatabase.open(paths, migrations: StateDatabase.migrations, imports: []))
    }

    private func assertKeysAndOrderAgree(_ contents: TopicContents, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(shown(byOrder(contents)), shown(contents), "the order that `order` gives is the order of the keys. \(message)", file: file, line: line)
        // The Pinned cards and the others are two lists, and a key gives a place only in its own (`BoardCard.sorted`).
        let cards = BoardCard.all(records: contents.records, boardSessions: contents.boardSessions).filter(\.isOpen)
        let pinned = cards.filter(\.isPinned).compactMap(\.sortKey)
        let others = (cards.filter { !$0.isPinned }.map(\.sortKey) + [contents.benchLine?.sortKey]).compactMap { $0 }
        XCTAssertEqual(Set(pinned).count, pinned.count, "no two Pinned cards share a key. \(message)", file: file, line: line)
        XCTAssertEqual(Set(others).count, others.count, "no two other cards share a key. \(message)", file: file, line: line)
    }

    private func legacyBoard(_ c: SQLiteConnection) throws {
        try topic(c, "p2", order: 5, created: "2026-01-01T00:00:00Z", pinned: true)
        try topic(c, "p1", order: 5, created: "2026-01-01T00:00:00Z", pinned: true)
        try topic(c, "a", order: 1, created: "2026-01-01T00:00:00Z")
        try topic(c, "b", order: 1, created: "2026-03-01T00:00:00Z")
        try topic(c, "c", order: 2)
        try topic(c, "d", order: 3, created: "2026-02-01T00:00:00Z")
        try topic(c, "e", order: 4, created: "2026-05-01T00:00:00Z")
        try topic(c, "f", order: 4, created: "2026-05-01T00:00:00Z")
        try topic(c, "z", order: 0, settled: true)
        try c.execute(#"INSERT INTO board_sessions (id, "order") VALUES ('s1', 2.5)"#)
        try c.execute(#"INSERT INTO bench_line ("order") VALUES (3.5)"#)
    }

    func testTheFirstOpenKeepsTheShownOrderOfABoardWithPinnedTiesNoTimeSessionsAndALine() throws {
        try legacyBoard(try oldDatabase())
        let contents = try TopicStore(paths: paths).read()
        XCTAssertEqual(shown(contents), "📌p1 📌p2 b a c ~s1 d | e f")
        XCTAssertTrue(contents.records.filter { $0.settledAt == nil }.allSatisfy { $0.sortKey != nil })
        XCTAssertNil(contents.records.first { $0.id == "z" }?.sortKey, "a Settled Topic needs no key")
        XCTAssertNotNil(contents.boardSessions.first?.sortKey)
        assertKeysAndOrderAgree(contents)
    }

    /// A Pinned card and a card that is not Pinned, made in the same second, have the same seed: the first import gives
    /// each card its own key.
    func testAPinnedAndAnUnpinnedCardOfOneSecondGetDifferentKeysAtTheFirstOpen() throws {
        let c = try oldDatabase()
        let created = "2026-04-01T10:00:00Z"
        try topic(c, "u1", order: 1, created: created)
        try topic(c, "u2", order: 2, created: created)
        try topic(c, "p1", order: 3, created: created, pinned: true)
        try topic(c, "p2", order: 4, created: created, pinned: true)
        try c.execute(#"INSERT INTO bench_line ("order") VALUES (5)"#)
        let contents = try TopicStore(paths: paths).read()
        XCTAssertEqual(shown(contents), "📌p1 📌p2 u1 u2 |")
        assertKeysAndOrderAgree(contents)
        XCTAssertEqual(Set(contents.records.compactMap(\.sortKey)).count, 4)
    }

    func testTheKeysSortAsTheNumbersDidNotMerelyAsTheCardsWithoutKeys() throws {
        try legacyBoard(try oldDatabase())
        let contents = try TopicStore(paths: paths).read()
        XCTAssertEqual(shown(byOrder(contents)), shown(contents))
    }

    func testTheImportIsIdempotent() throws {
        try legacyBoard(try oldDatabase())
        let first = try TopicStore(paths: paths).read()
        let again = try TopicStore(paths: paths).read()
        XCTAssertEqual(first, again)
        _ = try StateDatabase.open(paths)
        XCTAssertEqual(try TopicStore(paths: paths).read(), first)
    }

    func testAFreshDatabaseGetsAKeyForItsLineAndANewTopicLandsAboveIt() throws {
        let store = TopicStore(paths: paths)
        _ = try StateDatabase.open(paths)
        XCTAssertEqual(try store.read().benchLine?.order, -1)
        try store.write { try $0.create(TopicRecord(id: "a", title: "a")) }
        try store.write { try $0.create(TopicRecord(id: "b", title: "b")) }
        XCTAssertEqual(shown(try store.read()), "a b |")
    }

    /// An older build moves a card, adds a card below the line and moves the line. It writes `order` only; the
    /// line it writes has no key. The next open makes the keys follow, and the Board is the one the older build left.
    func testAnOlderBuildThatMovesCardsAndTheLineIsFollowedByTheKeysAtTheNextOpen() throws {
        try legacyBoard(try oldDatabase())
        let first = try TopicStore(paths: paths).read()
        let number = { (id: String) in first.records.first { $0.id == id }!.order! }
        let c = try StateDatabase.open(paths)
        try c.execute(#"UPDATE topics SET "order" = ? WHERE id = 'a'"#, (number("d") + first.benchLine!.order) / 2)
        try topic(c, "old", order: number("f") + 10)
        try c.execute(#"UPDATE topics SET "order" = ? WHERE id = 'e'"#, number("f") + 1)
        try c.execute(#"DELETE FROM bench_line"#)
        try c.execute(#"INSERT INTO bench_line ("order") VALUES (?)"#, number("d") + 0.9)
        let olderView = shown(byOrder(try raw()))

        let store = TopicStore(paths: paths)
        let after = try store.read()
        XCTAssertEqual(shown(after), olderView, "the Board is the one the older build left")
        assertKeysAndOrderAgree(after)
        for id in ["p1", "p2", "b", "c", "d"] {
            XCTAssertEqual(after.records.first { $0.id == id }?.sortKey, first.records.first { $0.id == id }?.sortKey, "\(id) was not moved")
        }
        XCTAssertEqual(after.boardSessions.first?.sortKey, first.boardSessions.first?.sortKey)

        try store.write { try $0.unbench(.topic("old")) }
        let unbenched = try store.read()
        XCTAssertTrue(shown(unbenched).contains("old |"), shown(unbenched))
        assertKeysAndOrderAgree(unbenched)

        try store.write { try $0.setNote(of: "b", "a note") }
        var noted = try store.read()
        noted.records[noted.records.firstIndex { $0.id == "b" }!].note = nil
        var expected = unbenched
        expected.records[expected.records.firstIndex { $0.id == "b" }!].note = nil
        XCTAssertEqual(noted, expected, "a save that moves nothing writes no key and no order")
    }

    /// An older build writes `order` while this build's connection is open. The next write of the open store catches up
    /// first, so its mirror does not put the old `order` back from stale keys.
    func testAWriteOfAnOpenStoreKeepsAnOlderBuildsMoveMadeSinceItsOpen() throws {
        try legacyBoard(try oldDatabase())
        let store = TopicStore(paths: paths)
        let first = try store.read()
        let number = { (id: String) in first.records.first { $0.id == id }!.order! }
        let older = try StateDatabase.open(paths, migrations: StateDatabase.migrations, imports: [])
        try older.execute(#"UPDATE topics SET "order" = ? WHERE id = 'a'"#, number("d") + 0.1)
        try topic(older, "old", order: number("f") + 10)
        let olderView = shown(byOrder(try raw()))

        try store.write { try $0.setNote(of: "b", "a note") }
        let after = try store.read()
        XCTAssertEqual(shown(byOrder(after)), olderView, "the older build's move stays")
        XCTAssertEqual(shown(after), olderView)
        assertKeysAndOrderAgree(after)
        XCTAssertEqual(after.records.first { $0.id == "a" }?.order, number("d") + 0.1)
        XCTAssertEqual(after.records.first { $0.id == "b" }?.note, "a note")

        // A second write with no other writer in between runs no catch-up and changes no key.
        try store.write { try $0.setNote(of: "c", "another") }
        var again = try store.read()
        again.records[again.records.firstIndex { $0.id == "c" }!].note = nil
        var expected = after
        expected.records[expected.records.firstIndex { $0.id == "c" }!].note = nil
        XCTAssertEqual(again, expected)
    }

    func testACardAnOlderBuildAddedLandsAtItsOrderPlaceAndTheKeysOfTheOthersStay() throws {
        try legacyBoard(try oldDatabase())
        let before = try TopicStore(paths: paths).read()
        let c = try StateDatabase.open(paths)
        // An older build adds a Topic and a Board Session: they have an `order` and no key.
        try topic(c, "old", order: 99)
        try c.execute(#"INSERT INTO board_sessions (id, "order") VALUES ('olds', -5)"#)
        _ = try StateDatabase.open(paths)
        let after = try TopicStore(paths: paths).read()
        XCTAssertEqual(shown(after), "📌p1 📌p2 ~olds b a c ~s1 d | e f old")
        assertKeysAndOrderAgree(after)
        for record in before.records { XCTAssertEqual(after.records.first { $0.id == record.id }?.sortKey, record.sortKey) }
        XCTAssertEqual(after.benchLine, before.benchLine)
    }

    func testAKeyThatDoesNotParseCountsAsNoKey() throws {
        try legacyBoard(try oldDatabase())
        let store = TopicStore(paths: paths)
        let first = try store.read()
        let c = try StateDatabase.open(paths)
        try c.execute("UPDATE topics SET sort_key = 'a 0' WHERE id = 'c'")
        let after = try TopicStore(paths: paths).read()
        XCTAssertNotNil(after.records.first { $0.id == "c" }?.sortKey)
        XCTAssertEqual(shown(after), shown(first))
        assertKeysAndOrderAgree(after)
    }

    func testAWriteKeepsOrderInStepWithTheKeysAndChangesOnlyTheCardsThatMove() throws {
        try legacyBoard(try oldDatabase())
        let store = TopicStore(paths: paths)
        _ = try store.read()
        try store.write { try $0.move(.topic("d"), to: .before(.topic("b"))) }
        let after = try store.read()
        XCTAssertEqual(shown(after), "📌p1 📌p2 d b a c ~s1 | e f")
        XCTAssertEqual(shown(byOrder(after)), shown(after), "an older build sorts by `order`: the same Board")
    }

    func testAMoveOfOneCardChangesTheOrderOfThatCardOnly() throws {
        let store = TopicStore(paths: paths)
        try store.write { transaction in
            for (id, order) in [("a", -500.0), ("z", -300.0)] {
                try transaction.create(TopicRecord(id: id, title: id))
                try transaction.update(id) { $0.order = order; $0.sortKey = SortKey(legacyOrder: order) }
            }
        }
        try store.write { transaction in
            try transaction.create(TopicRecord(id: "cur", title: "cur"))
            try transaction.update("cur") { $0.order = -400; $0.sortKey = SortKey(legacyOrder: -400) }
        }
        func orders() throws -> [String: Double?] { Dictionary(uniqueKeysWithValues: try store.read().records.map { ($0.id, $0.order) }) }
        XCTAssertEqual(try orders(), ["a": -500, "cur": -400, "z": -300])
        try store.write { try $0.move(.topic("cur"), to: .after(.topic("z"))) }
        let after = try orders()
        XCTAssertEqual(after["a"], -500)
        XCTAssertEqual(after["z"], -300)
        XCTAssertEqual(shown(try store.read()), "a z cur |")
    }

    /// 400 seeded operations on a Board: after each, the order that `order` gives is the order of the keys, and no card
    /// that the operation did not move got a new key. The choices come from a seed; the random digits of the new keys come
    /// from the system, and the properties do not depend on them.
    func testEveryOperationLeavesTheOrderThatAnOlderReaderSeesEqualToTheKeysAndMovesOnlyItsCards() throws {
        for seed in UInt64(1)...4 {
            var random = SeededRandom(state: seed)
            let store = TopicStore(paths: MuxifyPaths(environment: ["XDG_STATE_HOME": root.appendingPathComponent("seed\(seed)").path], home: "/nonexistent"))
            try store.write { transaction in
                for id in ["a", "b", "c", "d", "e", "f"] { try transaction.create(TopicRecord(id: id, title: id)) }
                try transaction.pin(.topic("a"), true)
                transaction.addToBoard(BoardSession(id: "s1", order: 0))
                transaction.addToBoard(BoardSession(id: "s2", order: 0))
                try transaction.moveBenchLine(after: .topic("d"))
            }
            var created = 0
            for step in 0..<100 {
                let before = try store.read()
                let cut = BenchLineCut(BoardCard.all(records: before.records, boardSessions: before.boardSessions), line: before.benchLine?.place)
                let cards = cut.pinned + cut.above + cut.below
                let unpinned = cut.above + cut.below
                func any(_ list: [BoardCard]) -> BoardCardID { list[Int(random.next() % UInt64(list.count))].id }
                var allowed: Set<BoardCardID>? = []
                var name = ""
                do {
                    try store.write { transaction in
                        switch random.next() % 12 {
                        case 0:
                            let id = any(cards), anchor = any(cards)
                            name = "move \(id) next to \(anchor)"
                            allowed = [id]
                            try transaction.move(id, to: random.next() % 2 == 0 ? .before(anchor) : .after(anchor))
                        case 1:
                            let id = any(cards)
                            name = "pin \(id)"
                            allowed = [id]
                            try transaction.pin(id, true)
                        case 2:
                            let id = any(cards)
                            name = "unpin \(id)"
                            allowed = [id]
                            try transaction.pin(id, false)
                        case 3:
                            let id = any(cut.above.isEmpty ? cards : cut.above)
                            name = "bench \(id)"
                            allowed = [id]
                            try transaction.bench(id)
                        case 4:
                            let id = any(cut.below.isEmpty ? cards : cut.below)
                            name = "unbench \(id)"
                            allowed = [id]
                            try transaction.unbench(id)
                        case 5: name = "raise the line"; transaction.raiseBenchLine()
                        case 6: name = "lower the line"; transaction.lowerBenchLine()
                        case 7:
                            let after: BoardCardID? = unpinned.isEmpty || random.next() % 5 == 0 ? nil : any(unpinned)
                            name = "move the line after \(String(describing: after))"
                            try transaction.moveBenchLine(after: after)
                        case 8:
                            let above = any(cut.above.isEmpty ? cards : cut.above), below = any(cut.below.isEmpty ? cards : cut.below)
                            name = "replace \(above) with \(below)"
                            allowed = [above, below]
                            try transaction.replaceFromBench(above, with: below)
                        case 9:
                            let chosen = unpinned.filter { _ in random.next() % 3 == 0 }.map(\.id)
                            name = "choose unbenched \(chosen)"
                            allowed = nil
                            try transaction.chooseUnbenched(chosen)
                        case 10:
                            created += 1
                            name = "create n\(created)"
                            allowed = [.topic("n\(created)")]
                            var record = TopicRecord(id: "n\(created)", title: "n")
                            record.isPinned = random.next() % 6 == 0
                            try transaction.create(record)
                        default:
                            created += 1
                            name = "add s\(created + 100)"
                            allowed = [.session("s\(created + 100)")]
                            transaction.addToBoard(BoardSession(id: "s\(created + 100)", order: 0))
                        }
                    }
                } catch is TopicOrder.Failure { continue }
                let after = try store.read()
                let context = "seed \(seed) step \(step): \(name)"
                assertKeysAndOrderAgree(after, context)
                if let allowed {
                    let oldKeys = Dictionary(uniqueKeysWithValues: BoardCard.all(records: before.records, boardSessions: before.boardSessions)
                        .filter(\.isOpen).map { ($0.id, $0.sortKey) })
                    for card in BoardCard.all(records: after.records, boardSessions: after.boardSessions) where card.isOpen {
                        if let old = oldKeys[card.id], old != card.sortKey {
                            XCTAssertTrue(allowed.contains(card.id), "\(card.id) got a new key that \(context) did not ask for")
                        }
                    }
                }
            }
        }
    }
}

/// A generator whose numbers come from a seed.
private struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
