import Foundation

/// The Topic records, the Bench line and the Board Sessions in the state database: the `topics`, `bench_line` and
/// `board_sessions` tables, how a record maps to a row, and the one-time import of `topics.json`.
enum TopicTable {
    /// One row for each Topic, keyed by its id. Each scalar field has a column; `sessions` and `tags` are JSON text,
    /// written whole. The slug is not UNIQUE: two Topics made at the same moment may share one. No build writes
    /// `outcome` now, and it stays because an older build still reads it.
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

    /// One row for each Board Session, keyed by its id, which the live Session has in `@muxify_session_id`. `guest`
    /// is the Guest mark of an older Muxify, kept for it (ADR 0106; step 7 adds `pinned`), and `session` its Remembered Session as JSON text, written whole.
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
    /// them. The schema changes only by adding (ADR 0079), and the removal waits for protocol 3 (ADR 0106). The new code
    /// reads and writes none of them, except `importBenchLine`.
    static let benchLineMigration = StateDatabase.Migration(
        #"CREATE TABLE bench_line ("order" REAL NOT NULL)"#
    )

    /// The columns of a record besides `id`, in the order `values(of:)` gives them.
    static let columns = ["title", "slug", "order", "created_at", "settled_at", "session_order",
                          "pinned", "guest", "unread", "note", "sessions", "tags"]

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
            "guest": SQLiteValue(record.isGuest),
            "unread": SQLiteValue(record.isUnread),
            "note": SQLiteValue(record.note),
            "sessions": .text(json(record.sessions)),
            "tags": .text(json(record.tags.sorted().map(\.name))),
        ]
    }

    /// The record that a row holds. A `sessions` or `tags` value that is not a JSON array reads as empty, and a tag
    /// that is not a Tag is left out, so a row that `sqlite3` changed by hand still reads.
    static func record(id: String, _ values: [String: SQLiteValue]) -> TopicRecord {
        var record = TopicRecord(id: id, title: values["title"]?.text, slug: values["slug"]?.text)
        record.order = values["order"]?.real
        record.createdAt = values["created_at"]?.text
        record.settledAt = values["settled_at"]?.text
        record.hasManualSessionOrder = values["session_order"]?.text == "manual"
        record.isPinned = values["pinned"]?.isTrue ?? false
        record.isGuest = values["guest"]?.isTrue ?? false
        record.isUnread = values["unread"]?.isTrue ?? false
        record.note = values["note"]?.text
        record.sessions = decoded([JSONValue].self, values["sessions"]) ?? []
        record.tags = Set((decoded([JSONValue].self, values["tags"]) ?? []).compactMap { $0.string.flatMap(Tag.init(typed:)) })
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

    /// Every record in id order, by bytes, and the Board Sessions in id order. A Board Session's `session` that is not JSON reads as an empty object.
    static func contents(_ connection: SQLiteConnection) throws -> TopicContents {
        let records = try connection.query("SELECT id, \(quoted.joined(separator: ", ")) FROM topics ORDER BY id") { row in
            record(id: row.text(0) ?? "", Dictionary(uniqueKeysWithValues: columns.enumerated().map { ($1, row.value(Int32($0 + 1))) }))
        }
        let benchLine = try connection.query(#"SELECT "order" FROM bench_line LIMIT 1"#) { $0.double(0) }.first
        let boardSessions = try connection.query(#"SELECT id, "order", pinned, guest, session FROM board_sessions ORDER BY id"#) { row in
            BoardSession(id: row.text(0) ?? "", order: row.double(1), isPinned: row.value(2).isTrue, isGuest: row.value(3).isTrue,
                         session: decoded(JSONValue.self, row.value(4)) ?? .object([:]))
        }
        return TopicContents(records: records, benchLine: benchLine, boardSessions: boardSessions)
    }

    static func insert(_ record: TopicRecord, _ connection: SQLiteConnection) throws {
        let values = values(of: record)
        let marks = Array(repeating: "?", count: columns.count + 1).joined(separator: ", ")
        let statement = try connection.prepare("INSERT INTO topics (id, \(quoted.joined(separator: ", "))) VALUES (\(marks))")
        try statement.bind([record.id] + columns.map { values[$0] })
        while try statement.step() {}
    }

    /// Writes what changed from `start` to `end`: new records and Board Sessions are inserted, removed ones
    /// deleted, and a changed record or Board Session updates only the columns whose values differ. Nothing changed
    /// writes nothing.
    static func save(from start: TopicContents, to end: TopicContents, _ connection: SQLiteConnection) throws {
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
            let changed = columns.filter { $0 != "guest" && was[$0] != now[$0] }
            guard !changed.isEmpty else { continue }
            let sets = changed.map { "\"\($0)\" = ?" }.joined(separator: ", ")
            let statement = try connection.prepare("UPDATE topics SET \(sets) WHERE id = ?")
            try statement.bind(changed.map { now[$0] } + [record.id])
            while try statement.step() {}
        }
        if let order = end.benchLine, order != start.benchLine {
            try connection.execute("DELETE FROM bench_line")
            try connection.execute(#"INSERT INTO bench_line ("order") VALUES (?)"#, order)
        }
        let boardSessions = Dictionary(start.boardSessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let boardSessionIDs = Set(end.boardSessions.map(\.id))
        for id in boardSessions.keys.sorted() where !boardSessionIDs.contains(id) {
            try connection.execute("DELETE FROM board_sessions WHERE id = ?", id)
        }
        for boardSession in end.boardSessions {
            guard let old = boardSessions[boardSession.id] else {
                try connection.execute(#"INSERT INTO board_sessions (id, "order", pinned, guest, session) VALUES (?, ?, ?, ?, ?)"#,
                                       boardSession.id, boardSession.order, boardSession.isPinned, boardSession.isGuest,
                                       json(boardSession.session))
                continue
            }
            if old.order != boardSession.order {
                try connection.execute(#"UPDATE board_sessions SET "order" = ? WHERE id = ?"#, boardSession.order, boardSession.id)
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

    /// The first Bench line of an Environment, from the three sections that ADR 0106 replaces. It runs on every open and
    /// does nothing once `bench_line` has its row, so a second run changes nothing. The cut is the old rule on the stored
    /// order of the old Board: a card that is not a Guest takes an In Play place while `places` remain, an Open Place
    /// row takes one too, a Board Session past the last place counts as a Guest, and a Guest is above the line. The line goes after the last card
    /// above; a Benched card that the stored order puts before it shows too, so no card is lost. The Open Places are
    /// dropped, and so is a `bench-line` row of `open_places` from an earlier step. A fresh database has no card, so its
    /// line is one row with the order -1.
    static func importBenchLine(_ connection: SQLiteConnection, _ paths: MuxifyPaths, report: (String) -> Void) throws {
        guard try connection.query("SELECT COUNT(*) FROM bench_line") { $0.int(0) }.first == 0 else { return }
        let contents = try contents(connection)
        let openPlaces = try connection.query(#"SELECT "order" FROM open_places WHERE id <> 'bench-line'"#) { $0.double(0) }
        var places = Config.Topics.importedInPlayDefault
        if case .success(let config) = Config.load(path: paths.configFile.path, read: { try? String(contentsOfFile: $0, encoding: .utf8) }) {
            places = config.topics.importedInPlay ?? places
        }
        let cards = BoardCard.all(records: contents.records, boardSessions: contents.boardSessions)
        let above = TopicOrder.cardsAboveInTheOldSections(cards, openPlaceOrders: openPlaces, places: places)
        let change = TopicOrder.placingFirstBenchLine(after: above, in: cards)
        for entry in change.entries {
            switch entry {
            case .topic(let record):
                try connection.execute(#"UPDATE topics SET "order" = ? WHERE id = ?"#, record.order, record.id)
            case .session(let boardSession):
                try connection.execute(#"UPDATE board_sessions SET "order" = ? WHERE id = ?"#, boardSession.order, boardSession.id)
            case .benchLine(let order):
                try connection.execute(#"INSERT INTO bench_line ("order") VALUES (?)"#, order)
            }
        }
    }

    /// `topics.json` as an older Muxify wrote it: an object with a `records` array. Its `open_places` array is not
    /// imported, since no card fills an Open Place any more (ADR 0106).
    private struct RecordsFile: Decodable {
        let records: [Entry]
    }

    /// One entry of `records`: a record, or why it is not one, with its id when it has a string id.
    private struct Entry: Decodable {
        let record: Result<TopicRecord, Error>
        let id: String?

        private enum Key: String, CodingKey { case id }

        init(from decoder: Decoder) throws {
            record = Result { try TopicRecord(from: decoder) }
            id = try? decoder.container(keyedBy: Key.self).decode(String.self, forKey: .id)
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
            }
        }
        try StateDatabase.renameToMigrated(url)
    }
}
