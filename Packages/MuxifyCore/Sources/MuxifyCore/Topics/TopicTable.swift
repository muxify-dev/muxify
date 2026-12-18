import Foundation

/// The Topic records, the Bench line and the Board Sessions in the state database: the `topics`, `bench_line` and
/// `board_sessions` tables, how a record maps to a row, and the one-time import of `topics.json`.
enum TopicTable {
    /// One row for each Topic, keyed by its id. Each scalar field has a column; `sessions` is JSON text,
    /// written whole. The slug is not UNIQUE: two Topics made at the same moment may share one. No build writes
    /// `outcome` or `tags` now, and they stay because an older build still reads them. `tags` keeps what the user
    /// set there, and its default `'[]'` keeps an insert valid (ADR 0132).
    static let migration = StateDatabase.Migration(
        """
        CREATE TABLE topics (
            id TEXT PRIMARY KEY NOT NULL,
            title TEXT,
            slug TEXT,
            outcome TEXT,
            "order" REAL,
            created_at TEXT,
            settled_at TEXT,
            session_order TEXT,
            pinned INTEGER NOT NULL DEFAULT 0,
            guest INTEGER NOT NULL DEFAULT 0,
            unread INTEGER NOT NULL DEFAULT 0,
            note TEXT,
            sessions TEXT NOT NULL DEFAULT '[]',
            tags TEXT NOT NULL DEFAULT '[]'
        )
        """,
        """
        CREATE TABLE open_places (
            id TEXT PRIMARY KEY NOT NULL,
            "order" REAL NOT NULL
        )
        """
    )

    /// One row for each Board Session, keyed by its id, which the live Session has in `@muxify_session_id`. `guest` is
    /// the Guest mark of an older Muxify: it stays for that build, and `guest` and `topics.guest` default to 0 (ADR
    /// 0106). `session` is its Remembered Session as JSON text, written whole. Step 7 adds `pinned`.
    static let boardSessionsMigration = StateDatabase.Migration(
        """
        CREATE TABLE board_sessions (
            id TEXT PRIMARY KEY NOT NULL,
            "order" REAL NOT NULL,
            guest INTEGER NOT NULL DEFAULT 0,
            session TEXT NOT NULL DEFAULT '{}'
        )
        """
    )

    /// Step 7: the Pin of a Board Session, as `topics` has it. An older build reads the table by its named columns, so it
    /// ignores this one.
    static let boardSessionPinsMigration = StateDatabase.Migration(
        "ALTER TABLE board_sessions ADD COLUMN pinned INTEGER NOT NULL DEFAULT 0"
    )

    /// Step 8: the Bench line of the Environment, one row with its place in the order of the cards (ADR 0106). The
    /// columns `topics.guest` and `board_sessions.guest` and the table `open_places` stay, since an older build reads
    /// them, and the removal waits for protocol 3. Only `importBenchLine` reads them.
    static let benchLineMigration = StateDatabase.Migration(
        #"CREATE TABLE bench_line ("order" REAL NOT NULL)"#
    )

    /// Step 10: the place of a card and of the Bench line in the Board's order, a string key (ADR 0138). `order` stays,
    /// and the Host keeps it in step with the key as the place of the card, so an older build and an older peer sort
    /// right. An older build ignores the new columns.
    static let sortKeyMigration = StateDatabase.Migration(
        "ALTER TABLE topics ADD COLUMN sort_key TEXT",
        "ALTER TABLE board_sessions ADD COLUMN sort_key TEXT",
        "ALTER TABLE bench_line ADD COLUMN sort_key TEXT"
    )

    /// The columns of a record besides `id`, in the order `values(of:)` gives them.
    static let columns = ["title", "slug", "order", "created_at", "settled_at", "session_order",
                          "pinned", "unread", "note", "sessions", "sort_key"]

    private static let quoted = columns.map { "\"\($0)\"" }

    // MARK: - A record as a row

    /// The record's value for each of `columns`.
    static func values(of record: TopicRecord) -> [String: SQLiteValue] {
        [
            "title": SQLiteValue(record.title),
            "slug": SQLiteValue(record.slug),
            "order": SQLiteValue(record.order),
            "created_at": SQLiteValue(record.createdAt),
            "settled_at": SQLiteValue(record.settledAt),
            "session_order": SQLiteValue(record.hasManualSessionOrder ? "manual" : nil),
            "pinned": SQLiteValue(record.isPinned),
            "unread": SQLiteValue(record.isUnread),
            "note": SQLiteValue(record.note),
            "sessions": .text(json(record.sessions)),
            "sort_key": SQLiteValue(record.sortKey?.rawValue),
        ]
    }

    /// The record that a row holds. A `sessions` value that is not a JSON array reads as empty, so a row that
    /// `sqlite3` changed by hand still reads.
    static func record(id: String, _ values: [String: SQLiteValue]) -> TopicRecord {
        var record = TopicRecord(id: id, title: values["title"]?.text, slug: values["slug"]?.text)
        record.order = values["order"]?.real
        record.createdAt = values["created_at"]?.text
        record.settledAt = values["settled_at"]?.text
        record.hasManualSessionOrder = values["session_order"]?.text == "manual"
        record.isPinned = values["pinned"]?.isTrue ?? false
        record.isUnread = values["unread"]?.isTrue ?? false
        record.note = values["note"]?.text
        record.sessions = decoded([JSONValue].self, values["sessions"]) ?? []
        record.sortKey = values["sort_key"]?.text.flatMap(SortKey.init)
        return record
    }

    private static func json<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // A `JSONValue` and an array of names always encode.
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }

    private static func decoded<T: Decodable>(_ type: T.Type, _ value: SQLiteValue?) -> T? {
        value?.text.flatMap { try? JSONDecoder().decode(type, from: Data($0.utf8)) }
    }

    // MARK: - Reads and writes

    /// Every record in id order, by bytes, the Bench line's place and the Board Sessions in id order. A Board Session's
    /// `session` that is not JSON reads as an empty object. Every open of the database leaves the Bench line a row
    /// (`importBenchLine`), so a read that finds none finds a database that something else changed.
    static func contents(_ connection: SQLiteConnection) throws -> TopicContents {
        let (records, boardSessions) = try cards(connection)
        guard let line = try connection.query(#"SELECT "order", sort_key FROM bench_line LIMIT 1"#) { ($0.double(0), $0.text(1)) }.first else {
            throw Failure.noBenchLine
        }
        return TopicContents(records: records, benchLine: BenchLinePlace(order: line.0, sortKey: line.1.flatMap(SortKey.init)),
                             boardSessions: boardSessions)
    }

    enum Failure: Error, CustomStringConvertible {
        case noBenchLine

        var description: String { "The state database has no Bench line row." }
    }

    /// The records and the Board Sessions, without the Bench line.
    static func cards(_ connection: SQLiteConnection) throws -> ([TopicRecord], [BoardSession]) {
        let records = try connection.query("SELECT id, \(quoted.joined(separator: ", ")) FROM topics ORDER BY id") { row in
            record(id: row.text(0) ?? "", Dictionary(uniqueKeysWithValues: columns.enumerated().map { ($1, row.value(Int32($0 + 1))) }))
        }
        let boardSessions = try connection.query(#"SELECT id, "order", pinned, session, sort_key FROM board_sessions ORDER BY id"#) { row in
            BoardSession(id: row.text(0) ?? "", order: row.double(1), sortKey: row.text(4).flatMap(SortKey.init), isPinned: row.value(2).isTrue,
                         session: decoded(JSONValue.self, row.value(3)) ?? .object([:]))
        }
        return (records, boardSessions)
    }

    static func insert(_ record: TopicRecord, _ connection: SQLiteConnection) throws {
        let values = values(of: record)
        let marks = Array(repeating: "?", count: columns.count + 1).joined(separator: ", ")
        let statement = try connection.prepare("INSERT INTO topics (id, \(quoted.joined(separator: ", "))) VALUES (\(marks))")
        try statement.bind([record.id] + columns.map { values[$0] })
        while try statement.step() {}
    }

    /// Writes what changed from `start` to `end`, with `order` mirrored from the keys (`OrderMirror`): new records and Board
    /// Sessions are inserted, removed ones deleted, and a changed record or Board Session updates only the columns whose
    /// values differ. Nothing changed writes nothing.
    static func save(from start: TopicContents, to unmirrored: TopicContents, _ connection: SQLiteConnection) throws {
        let end = OrderMirror.keeping(unmirrored, after: start)
        let before = Dictionary(start.records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let after = Set(end.records.map(\.id))
        for id in before.keys.sorted() where !after.contains(id) {
            try connection.execute("DELETE FROM topics WHERE id = ?", id)
        }
        for record in end.records {
            guard let old = before[record.id] else {
                try insert(record, connection)
                continue
            }
            let was = values(of: old), now = values(of: record)
            let changed = columns.filter { was[$0] != now[$0] }
            guard !changed.isEmpty else { continue }
            let sets = changed.map { "\"\($0)\" = ?" }.joined(separator: ", ")
            let statement = try connection.prepare("UPDATE topics SET \(sets) WHERE id = ?")
            try statement.bind(changed.map { now[$0] } + [record.id])
            while try statement.step() {}
        }
        if end.benchLine != start.benchLine {
            try connection.execute("DELETE FROM bench_line")
            if let line = end.benchLine {
                try connection.execute(#"INSERT INTO bench_line ("order", sort_key) VALUES (?, ?)"#, line.order, line.sortKey?.rawValue)
            }
        }
        let boardSessions = Dictionary(start.boardSessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let boardSessionIDs = Set(end.boardSessions.map(\.id))
        for id in boardSessions.keys.sorted() where !boardSessionIDs.contains(id) {
            try connection.execute("DELETE FROM board_sessions WHERE id = ?", id)
        }
        for boardSession in end.boardSessions {
            guard let old = boardSessions[boardSession.id] else {
                try connection.execute(#"INSERT INTO board_sessions (id, "order", sort_key, pinned, session) VALUES (?, ?, ?, ?, ?)"#,
                                       boardSession.id, boardSession.order, boardSession.sortKey?.rawValue, boardSession.isPinned,
                                       json(boardSession.session))
                continue
            }
            if old.order != boardSession.order {
                try connection.execute(#"UPDATE board_sessions SET "order" = ? WHERE id = ?"#, boardSession.order, boardSession.id)
            }
            if old.sortKey != boardSession.sortKey {
                try connection.execute("UPDATE board_sessions SET sort_key = ? WHERE id = ?", boardSession.sortKey?.rawValue, boardSession.id)
            }
            if old.isPinned != boardSession.isPinned {
                try connection.execute("UPDATE board_sessions SET pinned = ? WHERE id = ?", boardSession.isPinned, boardSession.id)
            }
            if old.session != boardSession.session {
                try connection.execute("UPDATE board_sessions SET session = ? WHERE id = ?", json(boardSession.session), boardSession.id)
            }
        }
    }

    // MARK: - The imports

    /// `topics.json` as an older Muxify wrote it: an object with a `records` array. Its `open_places` array is not
    /// imported, since no card fills an Open Place any more (ADR 0106).
    private struct RecordsFile: Decodable {
        let records: [Entry]
    }

    /// One entry of `records`: a record, or why it is not one, with its id when it has a string id, and the Guest mark
    /// that the record no longer holds, which `importBenchLine` still reads from the `guest` column.
    private struct Entry: Decodable {
        let record: Result<TopicRecord, Error>
        let id: String?
        let isGuest: Bool

        private enum Key: String, CodingKey { case id, guest }

        init(from decoder: Decoder) throws {
            record = Result { try TopicRecord(from: decoder) }
            let values = try? decoder.container(keyedBy: Key.self)
            id = try? values?.decode(String.self, forKey: .id)
            isGuest = (try? values?.decodeIfPresent(Bool.self, forKey: .guest)) == true
        }
    }

    /// Moves `topics.json` into the tables, when it is there, then renames it to `topics.json.migrated`. An entry that
    /// is not a valid record, or that repeats an id, stays behind with a problem line that names it. A file that is not
    /// a records file stays in place, and nothing moves.
    static func importRecordsFile(_ connection: SQLiteConnection, _ paths: MuxifyPaths, report: (String) -> Void) throws {
        let url = paths.topicRecords
        guard let data = FileManager.default.contents(atPath: url.path) else { return }
        let file: RecordsFile
        do { file = try JSONDecoder().decode(RecordsFile.self, from: data) } catch {
            report("\(url.path) is not a Topic records file, so Muxify imported nothing from it and left it in place: \(error)")
            return
        }
        var seen = Set(try connection.query("SELECT id FROM topics") { $0.text(0) ?? "" })
        for (index, entry) in file.records.enumerated() {
            let name = "\(url.path): records[\(index)]" + (entry.id.map { " (id \($0))" } ?? "")
            switch entry.record {
            case .failure(let error):
                report("\(name) is not a valid Topic record, so Muxify did not import it: \(error)")
            case .success(let record):
                guard seen.insert(record.id).inserted else {
                    report("\(name) repeats the id of an earlier record, so Muxify did not import it")
                    continue
                }
                try insert(record, connection)
                if entry.isGuest { try connection.execute("UPDATE topics SET guest = 1 WHERE id = ?", record.id) }
            }
        }
        try StateDatabase.renameToMigrated(url)
    }
}
