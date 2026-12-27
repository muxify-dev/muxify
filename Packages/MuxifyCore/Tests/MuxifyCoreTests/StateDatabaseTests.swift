import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

final class StateDatabaseTests: XCTestCase {
    private var root: URL!
    private var paths: MuxifyPaths!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-state-" + UUID().uuidString)
        paths = MuxifyPaths(environment: ["XDG_STATE_HOME": root.path], home: "/nonexistent")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testOpeningAnEmptyStateFolderCreatesTheDatabaseInWALModeWithATenSecondBusyTimeout() throws {
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.state.path))
        let connection = try StateDatabase.open(paths)
        XCTAssertEqual(paths.stateDatabase, root.appendingPathComponent("muxify/muxify.db"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.stateDatabase.path))
        XCTAssertEqual(try connection.query("PRAGMA journal_mode") { $0.text(0) }, ["wal"])
        XCTAssertEqual(try connection.query("PRAGMA busy_timeout") { $0.int(0) }, [10_000])
        XCTAssertEqual(try StateDatabase.userVersion(connection), StateDatabase.migrations.count)
    }

    func testOpeningAppliesOnlyTheMigrationsPastTheStoredVersion() throws {
        var applied: [String] = []
        let first = StateDatabase.Migration { connection in
            applied.append("first")
            try connection.execute("CREATE TABLE first (id TEXT PRIMARY KEY)")
        }
        _ = try StateDatabase.open(paths, migrations: [first], imports: [])
        XCTAssertEqual(applied, ["first"])

        let second = StateDatabase.Migration { connection in
            applied.append("second")
            try connection.execute("ALTER TABLE first ADD COLUMN note TEXT")
        }
        let connection = try StateDatabase.open(paths, migrations: [first, second], imports: [])
        XCTAssertEqual(applied, ["first", "second"])
        XCTAssertEqual(try StateDatabase.userVersion(connection), 2)
        try connection.execute("INSERT INTO first (id, note) VALUES (?, ?)", "t", "kept")

        _ = try StateDatabase.open(paths, migrations: [first, second], imports: [])
        XCTAssertEqual(applied, ["first", "second"])
    }

    func testStepSevenKeepsEveryBoardSessionOfAStepSixDatabaseAndReadsItAsNotPinned() throws {
        let stepSix = try StateDatabase.open(paths, migrations: Array(StateDatabase.migrations.prefix(6)), imports: [])
        XCTAssertEqual(try StateDatabase.userVersion(stepSix), 6)
        try stepSix.execute(#"INSERT INTO board_sessions (id, "order", guest, session) VALUES (?, ?, ?, ?)"#, "s1", 1.0, true, #"{"name":"notes"}"#)
        try stepSix.execute(#"INSERT INTO board_sessions (id, "order", guest, session) VALUES (?, ?, ?, ?)"#, "s2", 2.0, false, "{}")

        let connection = try StateDatabase.open(paths)
        XCTAssertEqual(try StateDatabase.userVersion(connection), StateDatabase.migrations.count)
        XCTAssertEqual(try TopicTable.contents(connection).boardSessions.map(\.withoutSortKey), [
            BoardSession(id: "s1", order: 1, isPinned: false, session: .object(["name": .string("notes")])),
            BoardSession(id: "s2", order: 2, isPinned: false),
        ])
        XCTAssertEqual(try connection.query(#"SELECT id, guest, session FROM board_sessions ORDER BY id"#) { $0.text(0) }, ["s1", "s2"],
                       "an older build reads the table by its named columns")
    }

    func testTheImportsRunAfterTheMigrationsOnEveryOpen() throws {
        let table = StateDatabase.Migration("CREATE TABLE moved (name TEXT)")
        var imports = 0
        let move: StateDatabase.Import = { connection, paths, _ in
            imports += 1
            XCTAssertEqual(paths, self.paths)
            try connection.execute("INSERT INTO moved (name) VALUES (?)", "run \(imports)")
        }
        _ = try StateDatabase.open(paths, migrations: [table], imports: [move])
        let connection = try StateDatabase.open(paths, migrations: [table], imports: [move])
        XCTAssertEqual(try connection.query("SELECT name FROM moved ORDER BY rowid") { $0.text(0) }, ["run 1", "run 2"])
    }

    func testANewerDatabaseOpensAndCanBeReadAndWritten() throws {
        let table = StateDatabase.Migration("CREATE TABLE topics (id TEXT PRIMARY KEY, title TEXT)")
        let newer = StateDatabase.Migration("ALTER TABLE topics ADD COLUMN future TEXT")
        let written = try StateDatabase.open(paths, migrations: [table, newer], imports: [])
        try written.execute("INSERT INTO topics (id, title, future) VALUES ('a', 'A', 'kept')")

        let older = try StateDatabase.open(paths, migrations: [table], imports: [])
        XCTAssertEqual(try StateDatabase.userVersion(older), 2)
        try older.execute("INSERT INTO topics (id, title) VALUES (?, ?)", "b", "B")
        try older.execute("UPDATE topics SET title = ? WHERE id = ?", "Renamed", "a")
        XCTAssertEqual(try older.query("SELECT id, title FROM topics ORDER BY id") { "\($0.text(0)!) \($0.text(1)!)" },
                       ["a Renamed", "b B"])
        XCTAssertEqual(try written.query("SELECT future FROM topics WHERE id = 'a'") { $0.text(0) }, ["kept"])
    }

    func testATransactionCommitsOnReturnAndRollsBackOnAThrow() throws {
        let connection = try StateDatabase.open(paths, migrations: [StateDatabase.Migration("CREATE TABLE notes (text TEXT)")],
                                                imports: [])
        struct Refused: Error {}
        XCTAssertThrowsError(try connection.transaction {
            try connection.execute("INSERT INTO notes (text) VALUES (?)", "dropped")
            throw Refused()
        }) { XCTAssertTrue($0 is Refused) }
        try connection.transaction {
            try connection.execute("INSERT INTO notes (text) VALUES (?)", "kept")
            XCTAssertThrowsError(try connection.transaction {
                try connection.execute("INSERT INTO notes (text) VALUES (?)", "inner")
                throw Refused()
            })
        }
        let other = try StateDatabase.open(paths, migrations: [StateDatabase.Migration("CREATE TABLE notes (text TEXT)")], imports: [])
        XCTAssertEqual(try other.query("SELECT text FROM notes") { $0.text(0) }, ["kept"])
    }

    func testAWriteThatWaitsOutTheBusyTimeoutFailsAsStoreBusy() throws {
        let holder = try StateDatabase.open(paths)
        let waiter = try StateDatabase.open(paths, migrations: [], imports: [], busyTimeout: 0.2)
        var busy: Error?
        try holder.transaction {
            XCTAssertThrowsError(try waiter.transaction {}) { busy = $0 }
        }
        let error = try XCTUnwrap(busy as? SQLiteError)
        XCTAssertTrue(error.isBusy)
        let failure = EnvironmentService(paths: paths).failure(error, phase: .nothingChanged)
        XCTAssertEqual(failure.kind, .storeBusy)
        XCTAssertEqual(failure.message, "Another Muxify process holds muxify.db for too long.")
        XCTAssertNoThrow(try waiter.transaction {})
    }

    func testAFailingStatementGivesSQLitesMessage() throws {
        let connection = try StateDatabase.open(paths)
        XCTAssertThrowsError(try connection.execute("SELECT * FROM missing")) { error in
            let failure = EnvironmentService(paths: paths).failure(error, phase: .nothingChanged)
            XCTAssertEqual(failure.kind, .storeFailed)
            XCTAssertEqual(failure.message,
                           "Muxify could not read or write its state in \(paths.stateDatabase.path). SQLite: no such table: missing.")
        }
    }

    // MARK: - The import of topics.json

    /// Opens the database as the app does, with the import's problem lines collected.
    private func open() throws -> (SQLiteConnection, [String]) {
        var problems: [String] = []
        let connection = try StateDatabase.open(paths, migrations: StateDatabase.migrations, imports: StateDatabase.imports,
                                                report: { problems.append($0) })
        return (connection, problems)
    }

    private var migratedFile: URL { paths.topicRecords.appendingPathExtension("migrated") }

    func testTheTopicsTableHoldsAColumnForEachFieldAndTheSlugIsNotUnique() throws {
        let (connection, _) = try open()
        let columns = try connection.query("SELECT name FROM pragma_table_info('topics') ORDER BY cid") { $0.text(0) ?? "" }
        var expected = ["id"] + TopicTable.columns
        expected.insert("outcome", at: 3)
        expected.insert("guest", at: 9)
        expected.insert("tags", at: expected.count - 1)
        XCTAssertEqual(columns, expected, "the dead outcome, guest and tags columns stay, since a migration never drops one (ADR 0132)")
        try connection.execute("INSERT INTO topics (id) VALUES ('no-tags')")
        XCTAssertEqual(try connection.query("SELECT tags FROM topics WHERE id = 'no-tags'") { $0.text(0) ?? "" }, ["[]"],
                       "an insert that leaves the column out gets its default")
        try connection.execute("DELETE FROM topics WHERE id = 'no-tags'")
        XCTAssertEqual(try connection.query("SELECT name FROM pragma_table_info('open_places') ORDER BY cid") { $0.text(0) ?? "" },
                       ["id", "order"])
        try connection.execute("INSERT INTO topics (id, slug) VALUES ('a', 'same'), ('b', 'same')")
        XCTAssertEqual(try TopicStore(paths: paths).read().records.map(\.slug), ["same", "same"])
    }

    func testTheImportMovesTheValidRecordsAndOpenPlacesAndRenamesTheFile() throws {
        try paths.seedTopicRecordsFile(entries: [
            ##"{"id":"b","title":"B","order":1,"pinned":true,"tags":["Backend","#ops"],"note":"Bisect","snoozed_until":"never"}"##,
            #"{"id":"a","title":"A","order":-1.7976931348623157e+308,"session_order":"manual","unread":true,"guest":true,"settled_at":"2026-10-01T00:00:00Z","outcome":"Done","created_at":"2026-09-01T00:00:00Z","slug":"a","sessions":[{"id":"s","future":{"large":18446744073709551615}}]}"#,
        ], openPlaces: #"[{"id":"p2","order":2.5},{"id":"p1","order":0.5}]"#)
        let (_, problems) = try open()
        XCTAssertEqual(problems, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.topicRecords.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: migratedFile.path), "the old file stays readable as topics.json.migrated")

        let contents = try TopicStore(paths: paths).read()
        XCTAssertEqual(contents.records.map(\.id), ["a", "b"])
        var a = TopicRecord(id: "a", title: "A", slug: "a")
        a.order = -.greatestFiniteMagnitude
        a.hasManualSessionOrder = true
        a.isUnread = true
        a.settledAt = "2026-10-01T00:00:00Z"
        a.createdAt = "2026-09-01T00:00:00Z"
        a.sessions = [.object(["id": .string("s"), "future": .object(["large": .unsignedInteger(UInt64.max)])])]
        var b = TopicRecord(id: "b", title: "B")
        b.order = 1
        b.isPinned = true
        b.note = "Bisect"
        XCTAssertNil(contents.records[0].sortKey, "a Settled Topic needs no key")
        XCTAssertNotNil(contents.records[1].sortKey)
        b.sortKey = contents.records[1].sortKey
        XCTAssertEqual(contents.records, [a, b])
        XCTAssertEqual(try paths.withStateDatabase { try $0.query("SELECT id FROM topics WHERE guest = 1") { $0.text(0) ?? "" } }, ["a"],
                       "the Guest mark of an old file stays in its column, for the import of the line and for an older build")
        XCTAssertEqual(contents.benchLine?.order, -1, "an Open Place of an older Muxify is no card: the line is the one that the import wrote")
    }

    func testTheImportSkipsAnInvalidEntryAndARepeatedIDWithAProblemLineForEach() throws {
        try paths.seedTopicRecordsFile(entries: [
            #"{"id":"a","title":"A"}"#, #"{"id":"odd","title":7}"#, "42", #"{"id":"bad/id"}"#, #"{"id":"a","title":"Twin"}"#,
        ])
        let (_, problems) = try open()
        XCTAssertEqual(try TopicStore(paths: paths).read().records.map(\.title), ["A"], "the first entry with an id is the record")
        XCTAssertEqual(problems.count, 4, "\(problems)")
        let file = paths.topicRecords.path
        XCTAssertTrue(problems[0].hasPrefix("\(file): records[1] (id odd) is not a valid Topic record"), problems[0])
        XCTAssertTrue(problems[1].hasPrefix("\(file): records[2] is not a valid Topic record"), problems[1])
        XCTAssertTrue(problems[2].hasPrefix("\(file): records[3] (id bad/id) is not a valid Topic record"), problems[2])
        XCTAssertEqual(problems[3], "\(file): records[4] (id a) repeats the id of an earlier record, so Muxify did not import it")
        XCTAssertTrue(FileManager.default.fileExists(atPath: migratedFile.path), "the skipped entries stay readable there")
    }

    func testAFileThatIsNotARecordsFileStaysInPlaceAndNothingIsImported() throws {
        for text in [#"{"records":"gone"}"#, "[]", "{"] {
            try? FileManager.default.removeItem(at: root)
            try FileManager.default.createDirectory(at: paths.state, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: paths.topicRecords)
            let (_, problems) = try open()
            XCTAssertEqual(problems.count, 1, "\(text): \(problems)")
            XCTAssertTrue(problems.first?.hasPrefix("\(paths.topicRecords.path) is not a Topic records file") == true, "\(problems)")
            XCTAssertEqual(try Data(contentsOf: paths.topicRecords), Data(text.utf8), "the file is left for the user")
            XCTAssertFalse(FileManager.default.fileExists(atPath: migratedFile.path))
            let contents = try TopicStore(paths: paths).read()
            XCTAssertEqual(contents.records, [])
            XCTAssertEqual(contents.benchLine?.order, -1)
        }
    }

    // MARK: - The Bench line

    /// A step-7 database, as an older Muxify left it, with `config` as the Config file when given.
    private func stepSevenDatabase(config: String? = nil) throws -> SQLiteConnection {
        if let config {
            let file = root.appendingPathComponent("config.yaml")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try Data(config.utf8).write(to: file)
            paths = MuxifyPaths(environment: ["XDG_STATE_HOME": root.path, "MUXIFY_CONFIG": file.path], home: "/nonexistent")
        }
        let connection = try StateDatabase.open(paths, migrations: Array(StateDatabase.migrations.prefix(7)), imports: [])
        XCTAssertEqual(try StateDatabase.userVersion(connection), 7)
        return connection
    }

    private func insertTopic(_ connection: SQLiteConnection, _ id: String, order: Double, guest: Bool = false, pinned: Bool = false) throws {
        try connection.execute(#"INSERT INTO topics (id, title, "order", guest, pinned) VALUES (?, ?, ?, ?, ?)"#, id, id, order, guest, pinned)
    }

    private func cardIDs(_ contents: TopicContents) -> [String] {
        let cut = BenchLineCut(BoardCard.all(records: contents.records, boardSessions: contents.boardSessions), line: contents.benchLine?.place)
        func name(_ card: BoardCard) -> String {
            switch card {
            case .topic(let record): return record.id
            case .session(let session): return "~" + session.id
            }
        }
        return (cut.pinned + cut.above).map(name) + ["|"] + cut.below.map(name)
    }

    func testStepEightTurnsTheThreeSectionsIntoOneLineAfterTheLastGuestAndKeepsEveryCardInOrder() throws {
        let old = try stepSevenDatabase(config: "topics:\n  in_play: 3\n")
        // Two places, an Open Place, four Guests (two Topics, two Board Sessions), then 36 Benched cards.
        try insertTopic(old, "place0", order: 0)
        try insertTopic(old, "place1", order: 1)
        try old.execute(#"INSERT INTO open_places (id, "order") VALUES ('free', 2)"#)
        try insertTopic(old, "guest0", order: 3, guest: true)
        try old.execute(#"INSERT INTO board_sessions (id, "order", guest) VALUES ('g1', 4, 1), ('g2', 5, 1)"#)
        try insertTopic(old, "guest3", order: 6, guest: true)
        for index in 0..<36 { try insertTopic(old, String(format: "bench%02d", index), order: Double(7 + index)) }
        try insertTopic(old, "pinned", order: 0, pinned: true)
        let ordersBefore = try old.query(#"SELECT "order" FROM topics ORDER BY id"#) { $0.double(0) }
        XCTAssertEqual(ordersBefore.count, 41, "39 Topics and the Pinned one, besides the two Board Sessions")

        let connection = try StateDatabase.open(paths)
        let contents = try TopicTable.contents(connection)
        var expected = ["pinned", "place0", "place1", "guest0", "~g1", "~g2", "guest3", "|"]
        expected.insert(contentsOf: (0..<36).map { String(format: "bench%02d", $0) }, at: expected.endIndex)
        XCTAssertEqual(cardIDs(contents), expected, "the line is after the sixth card, and the 42 cards keep their order")
        XCTAssertEqual(contents.records.count + contents.boardSessions.count, 42 + 1, "the 42 cards and the Pinned one; no Open Place")
        XCTAssertEqual(BenchLineCut(BoardCard.all(records: contents.records, boardSessions: contents.boardSessions), line: contents.benchLine?.place)
            .above.count, 6)
        XCTAssertEqual(contents.records.map(\.order), ordersBefore, "no card gets another order")

        let second = try StateDatabase.open(paths)
        XCTAssertEqual(try TopicTable.contents(second), contents, "a second open changes nothing")
        XCTAssertEqual(try second.query("SELECT COUNT(*) FROM bench_line") { $0.int(0) }, [1])
    }

    func testTheImportReadsInPlayFromTheConfigAndNeverAgain() throws {
        let old = try stepSevenDatabase(config: "topics:\n  in_play: 1\n")
        for (index, id) in ["a", "b", "c"].enumerated() { try insertTopic(old, id, order: Double(index)) }
        let first = try TopicTable.contents(try StateDatabase.open(paths))
        XCTAssertEqual(cardIDs(first), ["a", "|", "b", "c"])
        try Data("topics:\n  in_play: 3\n".utf8).write(to: root.appendingPathComponent("config.yaml"))
        XCTAssertEqual(cardIDs(try TopicTable.contents(try StateDatabase.open(paths))), ["a", "|", "b", "c"], "the Config is read once")
    }

    func testAnOlderWriterThatSavesAfterTheImportLosesNoCard() throws {
        let old = try stepSevenDatabase()
        for (index, id) in ["a", "b", "c", "d"].enumerated() { try insertTopic(old, id, order: Double(index)) }
        let imported = try TopicTable.contents(try StateDatabase.open(paths))
        // The older build knows no bench_line: it writes its guest marks and an Open Place, and adds a Topic.
        try old.execute("UPDATE topics SET guest = 1 WHERE id = 'd'")
        try old.execute(#"INSERT INTO open_places (id, "order") VALUES ('free', 9)"#)
        try insertTopic(old, "late", order: 10)
        let after = try TopicTable.contents(try StateDatabase.open(paths))
        XCTAssertEqual(Set(cardIDs(after)), Set(cardIDs(imported) + ["late"]))
        XCTAssertEqual(after.benchLine, imported.benchLine, "the older writer leaves the line where it was")
    }

    func testAFreshDatabaseHasOneLineAndNoCard() throws {
        let connection = try StateDatabase.open(paths)
        XCTAssertEqual(try connection.query(#"SELECT "order" FROM bench_line"#) { $0.double(0) }, [-1])
        XCTAssertEqual(cardIDs(try TopicTable.contents(connection)), ["|"])
    }

    // MARK: - The import of the Muxify Worktree record files

    /// Writes `text` as `worktrees/<name>.json`, as an older Muxify wrote each record.
    private func seedWorktreeFile(_ name: String, _ text: String) throws -> URL {
        try FileManager.default.createDirectory(at: paths.worktrees, withIntermediateDirectories: true)
        let file = paths.worktrees.appendingPathComponent(name + ".json")
        try Data(text.utf8).write(to: file)
        return file
    }

    private func worktreeFile(id: String, path: String, environment: String? = nil, createdAt: String = "2026-09-01T10:00:00Z") -> String {
        let place = environment.map { #""environment":"\#($0)","# } ?? ""
        return #"{"id":"\#(id)",\#(place)"repository":"/src/app","name":"fix","path":"\#(path)","branch":"fix","base":"abc","created_at":"\#(createdAt)"}"#
    }

    func testTheImportMovesEachValidWorktreeRecordFileAndRenamesIt() throws {
        let local = try seedWorktreeFile("one", worktreeFile(id: "one", path: "/src/trees/one", createdAt: "2026-09-02T10:00:00Z"))
        let remote = try seedWorktreeFile("two", worktreeFile(id: "two", path: "/home/me/trees/two", environment: "box"))
        let (_, problems) = try open()
        XCTAssertEqual(problems, [])
        for file in [local, remote] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path + ".migrated"), "the old file stays readable as <id>.json.migrated")
        }
        let store = MuxifyWorktreeStore(paths: paths)
        XCTAssertEqual(try store.all(), [
            MuxifyWorktreeRecord(id: "one", repository: "/src/app", name: "fix", path: "/src/trees/one", branch: "fix",
                                 base: "abc", createdAt: Date(timeIntervalSince1970: 1_788_343_200)),
        ], "a Remote Environment's record is no record of this Mac")
        XCTAssertEqual(try store.waiting(for: "box"), [
            MuxifyWorktreeRecord(id: "two", repository: "/src/app", name: "fix", path: "/home/me/trees/two", branch: "fix",
                                 base: "abc", createdAt: Date(timeIntervalSince1970: 1_788_256_800)),
        ], "it waits to move to its Host")
    }

    func testTheImportSkipsAnUndecodableWorktreeFileWithAProblemLineAndLeavesIt() throws {
        let good = try seedWorktreeFile("good", worktreeFile(id: "good", path: "/src/trees/good"))
        let bad = try seedWorktreeFile("bad", #"{"id":"bad","path":7}"#)
        let twin = try seedWorktreeFile("twin", worktreeFile(id: "twin", path: "/src/trees/good"))
        let (_, problems) = try open()
        XCTAssertEqual(try MuxifyWorktreeStore(paths: paths).all().map(\.id), ["good"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: good.path + ".migrated"))
        XCTAssertEqual(problems.count, 2, "\(problems)")
        XCTAssertTrue(problems[0].hasPrefix("\(bad.path) is not a Muxify Worktree record"), problems[0])
        XCTAssertTrue(problems[1].hasPrefix("\(twin.path) repeats the id or the path"), problems[1])
        XCTAssertEqual(try Data(contentsOf: bad), Data(#"{"id":"bad","path":7}"#.utf8), "the file is left for the user")
        XCTAssertTrue(FileManager.default.fileExists(atPath: twin.path))
    }

    func testTheImportLeavesTheWorktreeCheckoutFoldersUntouched() throws {
        let checkout = paths.worktrees.appendingPathComponent("app/fix")
        try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: true)
        try Data("work".utf8).write(to: checkout.appendingPathComponent("notes.json"))
        let named = paths.worktrees.appendingPathComponent("odd.json", isDirectory: true)
        try FileManager.default.createDirectory(at: named, withIntermediateDirectories: true)
        _ = try seedWorktreeFile("one", worktreeFile(id: "one", path: checkout.path))
        let (_, problems) = try open()
        XCTAssertEqual(problems, [])
        XCTAssertEqual(try Data(contentsOf: checkout.appendingPathComponent("notes.json")), Data("work".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: checkout.path), ["notes.json"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: named.path), "a folder named like a record file is a checkout")
        XCTAssertEqual(try MuxifyWorktreeStore(paths: paths).all().map(\.id), ["one"])
    }

    // MARK: - Browser History

    private func seedBrowserHistoryFile(_ text: String) throws {
        try FileManager.default.createDirectory(at: paths.state, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: paths.browserHistory)
    }

    func testStoredTabsUseBrowserHistoryTitlesAfterOpeningQueuedPages() throws {
        let history = BrowserHistoryStore(paths: paths)
        let known = "https://example.com/docs"
        let entry = HistoryEntry(key: TabURL.matchKey(known), url: known, title: "Reference", topics: [])
        let stored = StoredBrowser(tabURLs: ["https://other.test/", "about:blank"], activeTab: 1)
        let requests = ["https://EXAMPLE.com/docs/#part"]
        XCTAssertEqual(stored.agentTabs(opening: requests, history: history).map(\.title), ["", ""])
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.state.path))
        try FileManager.default.createDirectory(at: paths.state, withIntermediateDirectories: true)
        XCTAssertEqual(stored.agentTabs(opening: requests, history: history).map(\.title), ["", ""])
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.stateDatabase.path))
        try history.save([entry], removing: [])
        XCTAssertEqual(stored.agentTabs(opening: requests, history: history).map(\.title), ["", "Reference"])
        XCTAssertEqual(stored.agentTabs(opening: requests, history: nil).map(\.title), ["", ""])
        let titled = StoredBrowser(tabURLs: ["https://other.test/", "about:blank"], titles: ["Other", ""], activeTab: 1)
        XCTAssertEqual(titled.agentTabs(opening: requests, history: history).map(\.title), ["Other", "Reference"])
        XCTAssertEqual(titled.agentTabs(opening: requests, history: nil).map(\.title), ["Other", ""], "the stored title needs no History")
    }

    func testTabSummariesPreferTheStoredTitleToBrowserHistoryAndToNothingAndServeAChangedTitleAtOnce() throws {
        let github = "https://github.com/", example = "https://example.com/"
        func entry(_ url: String, _ title: String) -> HistoryEntry { HistoryEntry(key: TabURL.matchKey(url), url: url, title: title, topics: []) }
        func window(_ titles: [String]) -> TmuxWindow {
            TmuxWindow.fixture(id: "@1", storedBrowser: StoredBrowser(tabURLs: [github, example], titles: titles))
        }
        try BrowserHistoryStore(paths: paths).save([entry(github, "GitHub history"), entry(example, "Example history")], removing: [])
        let summaries = TabSummaries(paths: paths)
        func titles(_ window: TmuxWindow, history: Bool = true) -> [String] { summaries.tabs(of: window, history: history).map(\.title) }

        XCTAssertEqual(titles(window(["GitHub stored", ""])), ["GitHub stored", "Example history"])
        XCTAssertEqual(titles(window(["GitHub stored", ""]), history: false), ["GitHub stored", ""], "a stored title needs no History")
        XCTAssertEqual(titles(window(["GitHub renamed", ""])), ["GitHub renamed", "Example history"], "a new title is not served from the cache")
        XCTAssertEqual(titles(window([])), ["GitHub history", "Example history"])
    }

    func testTabSummariesReadBrowserHistoryOnlyForAURLWithNoTitleWhenItsWindowsTabsChange() throws {
        let history = BrowserHistoryStore(paths: paths)
        let github = "https://github.com/", example = "https://example.com/"
        func entry(_ url: String, _ title: String) -> HistoryEntry { HistoryEntry(key: TabURL.matchKey(url), url: url, title: title, topics: []) }
        func window(_ urls: [String], active: Int = 0) -> TmuxWindow {
            TmuxWindow.fixture(id: "@1", storedBrowser: StoredBrowser(tabURLs: urls, activeTab: active))
        }
        try history.save([entry(github, "GitHub")], removing: [])
        let summaries = TabSummaries(paths: paths)
        func titles(_ window: TmuxWindow, history: Bool = true) -> [String] { summaries.tabs(of: window, history: history).map(\.title) }

        let stored = window([github, example]), ids = stored.storedBrowser.tabs.tabs.map(\.id)
        XCTAssertEqual(summaries.tabs(of: stored, history: true),
                       [TabSummary(id: ids[0], url: github, title: "GitHub", active: true), TabSummary(id: ids[1], url: example, title: "", active: false)])
        try history.save([entry(github, "GitHub renamed"), entry(example, "Example")], removing: [])
        XCTAssertEqual(titles(window([github, example])), ["GitHub", ""], "the same Tabs read nothing")
        XCTAssertEqual(titles(window([github, example], active: 1)), ["GitHub", "Example"], "a change reads only the URL with no title")
        XCTAssertEqual(titles(window([example])), ["Example"])
        XCTAssertEqual(titles(window([github, example])), ["GitHub renamed", "Example"], "a URL that left every Tab is read again")
        XCTAssertEqual(titles(window([github, example]), history: false), ["", ""], "with Browser History off, no titles")
    }

    func testTheImportMovesACurrentAndALegacyBrowserHistoryFileAndRenamesIt() throws {
        let current = #"[{"key":"https://a.test","url":"https://a.test/","title":"A","folded":{"score":2,"at":800000000},"#
            + #""recent":[{"at":810000000,"weight":1},{"at":810000100,"weight":2}],"topics":["t","u"]},"#
            + #"{"key":"https://b.test","url":"https://b.test","title":"","recent":[],"topics":[]}]"#
        let legacy = #"[{"key":"https://a.test","url":"https://a.test","title":"A","score":3.5,"lastVisit":800000000,"topics":["t"]}]"#
        let expected: [(String, [HistoryEntry])] = [
            (current, [
                HistoryEntry(key: "https://a.test", url: "https://a.test/", title: "A",
                             folded: .init(score: 2, at: Date(timeIntervalSinceReferenceDate: 800_000_000)),
                             recent: [.init(at: Date(timeIntervalSinceReferenceDate: 810_000_000), weight: 1),
                                      .init(at: Date(timeIntervalSinceReferenceDate: 810_000_100), weight: 2)],
                             topics: ["t", "u"]),
                HistoryEntry(key: "https://b.test", url: "https://b.test", title: "", topics: []),
            ]),
            (legacy, [
                HistoryEntry(key: "https://a.test", url: "https://a.test", title: "A",
                             folded: .init(score: 3.5, at: Date(timeIntervalSinceReferenceDate: 800_000_000)), topics: ["t"]),
            ]),
        ]
        for (text, entries) in expected {
            try? FileManager.default.removeItem(at: root)
            try seedBrowserHistoryFile(text)
            let (_, problems) = try open()
            XCTAssertEqual(problems, [])
            XCTAssertEqual(try BrowserHistoryStore(paths: paths).entries().sorted { $0.key < $1.key }, entries)
            XCTAssertFalse(FileManager.default.fileExists(atPath: paths.browserHistory.path))
            XCTAssertEqual(try Data(contentsOf: paths.browserHistory.appendingPathExtension("migrated")), Data(text.utf8),
                           "the old file stays readable as browser-history.json.migrated")
        }
    }

    func testABrowserHistoryFileThatDoesNotDecodeStaysInPlaceWithAProblemLine() throws {
        let text = #"[{"key":"https://a.test","url":7}]"#
        try seedBrowserHistoryFile(text)
        let (_, problems) = try open()
        XCTAssertEqual(problems.count, 1, "\(problems)")
        XCTAssertTrue(problems.first?.hasPrefix("\(paths.browserHistory.path) is not a Browser History file") == true, "\(problems)")
        XCTAssertEqual(try Data(contentsOf: paths.browserHistory), Data(text.utf8), "the file is left for the user")
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.browserHistory.appendingPathExtension("migrated").path))
        XCTAssertEqual(try BrowserHistoryStore(paths: paths).entries(), [], "nothing is imported from it")
    }

    func testAnImportedEntryLeavesTheRowOfItsKeyAsItIs() throws {
        let store = BrowserHistoryStore(paths: paths)
        let row = HistoryEntry(key: "https://a.test", url: "https://a.test", title: "Newer", recent: [.init(at: Date(timeIntervalSince1970: 1_800_000_000), weight: 2)], topics: [])
        try store.save([row], removing: [])
        try seedBrowserHistoryFile(#"[{"key":"https://a.test","url":"https://a.test","title":"Older","recent":[],"topics":[]}]"#)
        _ = try open()
        XCTAssertEqual(try store.entries(), [row])
    }

    /// A second open finds no old file, so a change after the first import stays.
    func testASecondOpenImportsNothing() throws {
        let cases: [(file: String, seed: () throws -> Void, change: () throws -> Void, state: () throws -> String)] = [
            ("topics.json", { try self.paths.seedTopicRecordsFile(entries: [#"{"id":"a","title":"A"}"#]) },
             { try TopicStore(paths: self.paths).write { try $0.update("a") { $0.title = "Changed" } } },
             { let contents = try TopicStore(paths: self.paths).read(); return "\(contents.records.map(\.title))" }),
            ("a Worktree record file", { _ = try self.seedWorktreeFile("one", self.worktreeFile(id: "one", path: "/src/trees/one")) },
             { try MuxifyWorktreeStore(paths: self.paths).remove("one") },
             { "\(try MuxifyWorktreeStore(paths: self.paths).all())" }),
            ("browser-history.json", { try self.seedBrowserHistoryFile(#"[{"key":"https://a.test","url":"https://a.test","title":"A","recent":[],"topics":[]}]"#) },
             { try BrowserHistoryStore(paths: self.paths).clear(since: nil) },
             { "\(try BrowserHistoryStore(paths: self.paths).entries())" }),
        ]
        for (file, seed, change, state) in cases {
            try? FileManager.default.removeItem(at: root)
            try seed()
            _ = try open()
            try change()
            let changed = try state()
            let (_, problems) = try open()
            XCTAssertEqual(problems, [], file)
            XCTAssertEqual(try state(), changed, "the second open did not read \(file) again")
        }
    }
}
