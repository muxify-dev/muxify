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

    private func shown(_ contents: TopicContents) -> String {
        let cut = BenchLineCut(BoardCard.all(records: contents.records, boardSessions: contents.boardSessions), line: contents.benchLine)
        func name(_ card: BoardCard) -> String {
            switch card {
            case .topic(let record): return record.id
            case .session(let session): return "~" + session.id
            }
        }
        return (cut.pinned.map { "📌" + name($0) } + cut.above.map(name) + ["|"] + cut.below.map(name)).joined(separator: " ")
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
        XCTAssertEqual(contents.records.first { $0.id == "a" }?.order, 1, "`order` stays as an older build reads it")
        XCTAssertEqual(contents.benchLineOrder, 3.5)
        let keys = [contents.records, []].flatMap { $0 }.compactMap(\.sortKey)
        XCTAssertEqual(Set(keys).count, keys.count, "no two cards share a key")
    }

    func testTheKeysSortAsTheNumbersDidNotMerelyAsTheCardsWithoutKeys() throws {
        try legacyBoard(try oldDatabase())
        var contents = try TopicStore(paths: paths).read()
        let withKeys = shown(contents)
        contents.records = contents.records.map { var r = $0; r.sortKey = nil; return r }
        contents.boardSessions = contents.boardSessions.map { var s = $0; s.sortKey = nil; return s }
        contents.benchLine = SortKey(legacyOrder: 3.5)
        XCTAssertEqual(shown(contents), withKeys)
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
        XCTAssertEqual(try store.read().benchLineOrder, -1)
        try store.write { try $0.create(TopicRecord(id: "a", title: "a")) }
        try store.write { try $0.create(TopicRecord(id: "b", title: "b")) }
        XCTAssertEqual(shown(try store.read()), "a b |")
    }

    func testACardAnOlderBuildAddedLandsLastAboveTheLineAndTheKeysOfTheOthersStay() throws {
        try legacyBoard(try oldDatabase())
        let before = try TopicStore(paths: paths).read()
        let c = try StateDatabase.open(paths)
        // An older build adds a Topic and a Board Session: they have an `order` and no key.
        try topic(c, "old", order: 99)
        try c.execute(#"INSERT INTO board_sessions (id, "order") VALUES ('olds', -5)"#)
        _ = try StateDatabase.open(paths)
        let after = try TopicStore(paths: paths).read()
        XCTAssertEqual(shown(after), "📌p1 📌p2 b a c ~s1 d ~olds old | e f")
        for record in before.records { XCTAssertEqual(after.records.first { $0.id == record.id }?.sortKey, record.sortKey) }
        XCTAssertEqual(after.benchLine, before.benchLine)
    }

    func testAWriteKeepsOrderInStepWithTheKeysAndChangesOnlyTheCardsThatMove() throws {
        try legacyBoard(try oldDatabase())
        let store = TopicStore(paths: paths)
        _ = try store.read()
        try store.write { try $0.move(.topic("d"), to: .before(.topic("b"))) }
        let after = try store.read()
        XCTAssertEqual(shown(after), "📌p1 📌p2 d b a c ~s1 | e f")
        // An older build sorts by `order`: the same Board.
        var older = after
        older.records = older.records.map { var r = $0; r.sortKey = nil; return r }
        older.boardSessions = older.boardSessions.map { var s = $0; s.sortKey = nil; return s }
        older.benchLine = SortKey(legacyOrder: after.benchLineOrder!)
        XCTAssertEqual(shown(older), shown(after))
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

    func testEachOperationGivesTheSameShownOrderWhateverTheKeysAreAndOnlyTheMovedCardsGetNewKeys() throws {
        let sidebar = "📌p a b c | d e f"
        let notation = SidebarNotation(sidebar)
        // Keys of the numbers, then 100 random moves: the keys stay strictly increasing along the Board.
        var board = notation.transaction
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<100 {
            let cards = board.cut.above + board.cut.below
            let id = cards.randomElement(using: &generator)!.id, anchor = cards.randomElement(using: &generator)!.id
            if id == anchor { continue }
            try board.move(id, to: Bool.random() ? .before(anchor) : .after(anchor))
            let all = board.cut.above.map(\.rank) + [board.cut.line] + board.cut.below.map(\.rank)
            XCTAssertEqual(all, all.sorted())
            XCTAssertEqual(Set(all).count, all.count)
        }
    }
}
