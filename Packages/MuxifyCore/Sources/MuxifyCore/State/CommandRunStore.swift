import Foundation

/// When each Command last ran, in the state database: the `command_runs` table.
enum CommandRunTable {
    /// One row for each Command that ran on this Mac, by its name in code. A Command is the user's, not an
    /// Environment's, so the table has no `environment`. `ran_at` is seconds since 1970.
    static let migration = StateDatabase.Migration(
        """
        CREATE TABLE command_runs (
            command TEXT PRIMARY KEY,
            ran_at REAL NOT NULL
        )
        """
    )

    static func times(_ connection: SQLiteConnection) throws -> [String: Date] {
        let rows = try connection.query("SELECT command, ran_at FROM command_runs") {
            ($0.text(0), Date(timeIntervalSince1970: $0.double(1)))
        }
        return Dictionary(rows.compactMap { name, date in name.map { ($0, date) } }, uniquingKeysWith: max)
    }

    static func add(_ name: String, at date: Date, _ connection: SQLiteConnection) throws {
        try connection.execute(
            """
            INSERT INTO command_runs (command, ran_at) VALUES (?, ?)
            ON CONFLICT (command) DO UPDATE SET ran_at = excluded.ran_at WHERE excluded.ran_at > command_runs.ran_at
            """,
            name, date.timeIntervalSince1970)
    }
}

/// The last run of each Command, which the Commands palette's `visit` tiebreak ranks by. Every App Window reads it
/// when its palette opens, so a Command run in one window ranks in the others too.
public struct CommandRunStore: Sendable {
    private let database: StateConnection

    public init(paths: MuxifyPaths) {
        database = StateConnection(paths: paths)
    }

    /// Without a state folder there is nothing to read, and the read creates nothing.
    public func times() throws -> [String: Date] {
        try database.use(creating: false) { try CommandRunTable.times($0) } ?? [:]
    }

    /// Saves one run. A Command keeps its newer time, so a writer with an older time changes nothing.
    public func add(_ name: String, at date: Date) throws {
        _ = try database.use(creating: true) { try CommandRunTable.add(name, at: date, $0) }
    }
}
