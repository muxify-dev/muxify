import Foundation

/// What one store's connection last saw of the Board's rows, to find the write of an older build (ADR 0138). An older
/// build writes `order` and no key, so the keys of the rows it moved are stale until `importSortKeys` walks the Board.
/// The walk reads every record, so it runs only when the rows changed: `PRAGMA data_version` says that another
/// connection committed, and a compare of the Board's columns says whether the commit touched the Board. Used only
/// inside `StateConnection.use`, which holds the lock.
final class BoardWatch: @unchecked Sendable {
    /// The Board's rows at one data version.
    struct Look: Equatable {
        let version: Int
        let rows: [[SQLiteValue]]
    }

    private var seen: Look?

    /// True when another connection changed the Board's rows since the last look. A commit that left them alone is
    /// remembered, so the next call is one `PRAGMA` again.
    func hasChanged(_ connection: SQLiteConnection) throws -> Bool {
        let version = try Self.version(connection)
        if version == seen?.version { return false }
        let rows = try TopicTable.boardRows(connection)
        guard let seen, seen.rows == rows else { return true }
        self.seen = Look(version: version, rows: rows)
        return false
    }

    /// The Board as it is now. Take it inside the write transaction, and `saw` it after the commit.
    func look(_ connection: SQLiteConnection) throws -> Look {
        Look(version: try Self.version(connection), rows: try TopicTable.boardRows(connection))
    }

    func saw(_ look: Look) { seen = look }

    private static func version(_ connection: SQLiteConnection) throws -> Int {
        try connection.query("PRAGMA data_version") { $0.int(0) }.first ?? 0
    }
}

extension TopicTable {
    /// The columns that `importSortKeys` reads and an older build writes, of every Board row, in id order. Two Boards
    /// with the same rows give the same value, and any change of an `order`, a key, a Pin, a Settle, a new row or a
    /// removed row gives another.
    static func boardRows(_ connection: SQLiteConnection) throws -> [[SQLiteValue]] {
        func rows(_ sql: String, _ width: Int32) throws -> [[SQLiteValue]] {
            try connection.query(sql) { row in (0..<width).map { row.value($0) } }
        }
        return try rows(#"SELECT id, "order", sort_key, pinned, settled_at IS NULL FROM topics ORDER BY id"#, 5)
            + rows(#"SELECT id, "order", sort_key, pinned FROM board_sessions ORDER BY id"#, 4)
            + rows(#"SELECT "order", sort_key FROM bench_line"#, 2)
    }
}
