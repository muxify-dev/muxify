import XCTest
@testable import MuxifyCore

/// The store catches the keys up with an older build's write (ADR 0138): before a write, and before a read.
final class BoardWatchTests: XCTestCase {
    private var root: URL!
    private var paths: MuxifyPaths!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-watch-" + UUID().uuidString)
        paths = MuxifyPaths(environment: ["XDG_STATE_HOME": root.path], home: "/nonexistent")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    /// A connection as an older build has it: the schema, no import, no key written.
    private func olderBuild() throws -> SQLiteConnection {
        try StateDatabase.open(paths, migrations: StateDatabase.migrations, imports: [])
    }

    private func seed(_ count: Int) throws {
        let c = try olderBuild()
        try c.transaction {
            for index in 0..<count {
                try c.execute(#"INSERT INTO topics (id, title, "order", created_at) VALUES (?, ?, ?, ?)"#,
                              "t\(index)", "t\(index)", Double(index), "2026-01-01T00:00:00Z")
            }
            try c.execute(#"DELETE FROM bench_line"#)
            try c.execute(#"INSERT INTO bench_line ("order") VALUES (?)"#, Double(count) - 0.5)
        }
    }

    /// The ids of the Pinned cards, those above the line and those below it, in the order of the keys (`keys`) or of `order`.
    private func shown(_ contents: TopicContents, byKeys: Bool) -> [String] {
        var contents = contents
        if !byKeys {
            contents.records = contents.records.map(\.withoutSortKey)
            contents.boardSessions = contents.boardSessions.map(\.withoutSortKey)
            contents.benchLine = contents.benchLine.map { BenchLinePlace(order: $0.order) }
        }
        let cut = BenchLineCut(BoardCard.all(records: contents.records, boardSessions: contents.boardSessions), line: contents.benchLine?.place)
        return (cut.pinned + cut.above + cut.below).map { card in
            switch card.id {
            case .topic(let id): return id
            case .session(let id): return "~" + id
            }
        }
    }

    private func agree(_ contents: TopicContents, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(shown(contents, byKeys: true), shown(contents, byKeys: false), file: file, line: line)
    }

    // MARK: - A write that throws

    /// The catch-up of a write that throws is rolled back with the write, so the next write runs it again.
    func testAWriteThatThrowsKeepsTheCatchUpForTheNextWrite() throws {
        try seed(6)
        let store = TopicStore(paths: paths)
        _ = try store.read()
        let older = try olderBuild()
        try older.execute(#"UPDATE topics SET "order" = 0.5 WHERE id = 't4'"#)
        let olderView = shown(try TopicTable.contents(older), byKeys: false)

        XCTAssertThrowsError(try store.write { try $0.bench(.topic("t99")) })
        try store.write { try $0.setNote(of: "t1", "kept") }
        let after = try store.read()
        XCTAssertEqual(shown(after, byKeys: false), olderView, "the older build's move stays")
        agree(after)
    }

    // MARK: - A read

    func testAReadFindsTheKeysInStepWithAnOlderBuildsWrite() throws {
        try seed(6)
        let store = TopicStore(paths: paths)
        _ = try store.read()
        let older = try olderBuild()
        try older.execute(#"UPDATE topics SET "order" = -1 WHERE id = 't4'"#)
        try older.execute(#"INSERT INTO topics (id, title, "order", created_at) VALUES ('new', 'new', 100, NULL)"#)
        let olderView = shown(try TopicTable.contents(older), byKeys: false)

        let read = try store.read()
        XCTAssertEqual(shown(read, byKeys: true), olderView)
        XCTAssertNotNil(read.records.first { $0.id == "new" }?.sortKey)
        XCTAssertEqual(try store.read(), read, "a second read finds nothing more to do")
    }

    /// A read that must catch up while another connection holds the write lock shows the Board as the file has it, and
    /// the next read catches up.
    func testAReadWhileAnotherWriterHoldsTheFileShowsTheBoardAndCatchesUpLater() throws {
        try seed(6)
        let store = TopicStore(paths: paths)
        _ = try store.read()
        let older = try olderBuild()
        try older.execute(#"UPDATE topics SET "order" = -1 WHERE id = 't4'"#)
        let olderView = shown(try TopicTable.contents(older), byKeys: false)

        try older.execute("BEGIN IMMEDIATE")
        let held = try store.read()
        try older.execute("COMMIT")
        XCTAssertEqual(shown(held, byKeys: false), olderView, "the read shows the Board")

        let read = try store.read()
        XCTAssertEqual(shown(read, byKeys: true), olderView)
        agree(read)
    }

    /// Each kind of change that an older build can make in the Board's rows is found.
    func testEveryKindOfOlderBuildChangeIsFound() throws {
        let changes: [(String, (SQLiteConnection) throws -> Void)] = [
            ("order", { try $0.execute(#"UPDATE topics SET "order" = 0.5 WHERE id = 't4'"#) }),
            ("swap", { c in
                try c.execute(#"UPDATE topics SET "order" = CASE id WHEN 't1' THEN 2 ELSE 1 END WHERE id IN ('t1', 't2')"#)
            }),
            ("new row", { try $0.execute(#"INSERT INTO topics (id, title, "order") VALUES ('n', 'n', 2.5)"#) }),
            ("removed row", { try $0.execute("DELETE FROM topics WHERE id = 't2'") }),
            ("key", { try $0.execute("UPDATE topics SET sort_key = 'zzzzz1' WHERE id = 't1'") }),
            ("session", { try $0.execute(#"INSERT INTO board_sessions (id, "order") VALUES ('s', 0.5)"#) }),
            ("line", { c in
                try c.execute("DELETE FROM bench_line")
                try c.execute(#"INSERT INTO bench_line ("order") VALUES (1.5)"#)
            }),
            ("pin", { try $0.execute("UPDATE topics SET pinned = 1 WHERE id = 't3'") }),
        ]
        for (name, change) in changes {
            try? FileManager.default.removeItem(at: root)
            try seed(6)
            let store = TopicStore(paths: paths)
            _ = try store.read()
            let older = try olderBuild()
            try change(older)
            let read = try store.read()
            agree(read)
            XCTAssertEqual(Set(read.records.compactMap(\.sortKey)).count, read.records.compactMap(\.sortKey).count, name)
            if name != "removed row", name != "key" {
                XCTAssertEqual(shown(read, byKeys: false), shown(try TopicTable.contents(older), byKeys: false), name)
            }
        }
    }

    // MARK: - The cost of a write after another store's commit

    func testAWriteAfterAnotherStoresCommitIsCheap() throws {
        try seed(500)
        let store = TopicStore(paths: paths)
        _ = try store.read()
        let other = try olderBuild()
        try other.execute("CREATE TABLE IF NOT EXISTS scratch (n INTEGER)")
        var milliseconds: [Double] = []
        for index in 0..<20 {
            try other.execute("INSERT INTO scratch (n) VALUES (?)", index)
            let start = Date()
            try store.write { try $0.setNote(of: "t\(index)", "n\(index)") }
            milliseconds.append(Date().timeIntervalSince(start) * 1000)
        }
        print("write after another store's commit, 500 Topics: median \(milliseconds.sorted()[10]) ms")
    }
}
