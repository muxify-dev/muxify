import Foundation

/// The Topic records, the Bench line's place and the Board Sessions at one moment.
public struct TopicContents: Equatable, Sendable {
    /// The Topic records, in id order.
    public var records: [TopicRecord]
    /// The Bench line (ADR 0106, 0138). Nil for a reader that has none stored yet, as before a Mac's first `bench_line`
    /// event: every card is above the line then.
    public var benchLine: BenchLinePlace?
    /// The Board Sessions, live or Dormant, in id order.
    public var boardSessions: [BoardSession] = []

    public init(records: [TopicRecord], benchLine: BenchLinePlace? = nil, boardSessions: [BoardSession] = []) {
        self.records = records
        self.benchLine = benchLine
        self.boardSessions = boardSessions
    }

    /// The Sort key of the last card above the Bench line, which a new card of any shown machine goes after (ADR 0152).
    /// Nil with no such card, and from a Host that sends no keys.
    public var lastKeyAbove: SortKey? {
        let cut = BenchLineCut(BoardCard.all(records: records, boardSessions: boardSessions), line: benchLine?.place)
        return cut.cards.allSatisfy { $0.sortKey != nil } ? cut.above.last?.sortKey : nil
    }
}

/// The Topic records in the state database: the `topics`, `bench_line` (one row) and `board_sessions` tables (`TopicTable`). It
/// keeps no records of its own: every read and write goes to the database, so the app and the command line tool can
/// both write. Each store has its own connection, which its copies share.
public struct TopicStore: Sendable {
    public let paths: MuxifyPaths
    /// The Request that the command line runs through this store. Each write puts its `started` row in the ledger, in
    /// the transaction of the records, so the row is there exactly when the records changed. Nil in the app.
    public let request: PendingRequest?
    private let database: StateConnection
    private let watch: BoardWatch

    public init(paths: MuxifyPaths, request: PendingRequest? = nil) {
        self.paths = paths
        self.request = request
        let watch = BoardWatch()
        self.watch = watch
        database = StateConnection(paths: paths) { watch.saw(try watch.look($0)) }
    }

    public enum Failure: Error, CustomStringConvertible {
        /// A record made in memory that the table cannot hold: an id that is not a filename, or an order that is not
        /// a finite number.
        case invalidRecord(String, String)

        public var description: String {
            switch self {
            case .invalidRecord(let id, let reason): return "The Topic record \(id) is not valid: \(reason)."
            }
        }
    }

    /// The records, the Bench line and the Board Sessions as the database has them now, with their keys in step with an
    /// older build's write (`BoardWatch`). Without a state folder there is nothing to read, and the read creates nothing.
    public func read() throws -> TopicContents {
        try database.use(creating: false) { connection in
            if try watch.hasChanged(connection) {
                do {
                    watch.saw(try connection.transaction {
                        try TopicTable.importSortKeys(connection)
                        return try watch.look(connection)
                    })
                } catch let error as SQLiteError where error.isBusy {
                    // A writer holds the file: show the Board as it is, and the next read or write catches up.
                }
            }
            return try TopicTable.contents(connection)
        } ?? TopicContents(records: [])
    }

    /// Moves whenever another connection, in this process or another, commits a change to the database, and stays
    /// the same otherwise; a write through this store does not move it. Nil until there is a state folder, and when
    /// the database cannot be read. It is one `PRAGMA data_version`, so a watcher can poll it often.
    public func changeToken() -> Int? {
        try? database.use(creating: false) { connection in
            try connection.query("PRAGMA data_version") { $0.int(0) }.first
        } ?? nil
    }

    /// Runs `body` on the records as they are now, in one database transaction, and writes what `body` changed:
    /// a new record is inserted, a removed one deleted, and a changed one updates only the columns that differ, so a
    /// field that another writer changed meanwhile keeps its value unless `body` changed it too. A write that changes
    /// nothing writes nothing.
    @discardableResult
    public func write<T>(_ body: (inout TopicTransaction) throws -> T) throws -> T {
        try database.use(creating: true) { connection in
            let (result, look) = try connection.transaction {
                if try watch.hasChanged(connection) { try TopicTable.importSortKeys(connection) }
                let start = try TopicTable.contents(connection)
                var transaction = TopicTransaction(records: start.records)
                transaction.boardSessions = start.boardSessions
                transaction.benchLine = start.benchLine
                let result = try body(&transaction)
                try TopicTable.save(from: start, to: TopicContents(records: transaction.records, benchLine: transaction.benchLine,
                                                                   boardSessions: transaction.boardSessions), connection)
                if let request { try RequestTable.start(request, now: Date(), connection) }
                return (result, try watch.look(connection))
            }
            watch.saw(look)
            return result
        }!
    }

    /// Checks a record made in memory before it goes into the table.
    static func check(_ record: TopicRecord) throws {
        guard TopicRecord.isValidID(record.id) else { throw Failure.invalidRecord(record.id, "the id must be a filename") }
        if let order = record.order, !order.isFinite { throw Failure.invalidRecord(record.id, "the order must be a finite number") }
    }
}

/// The records as one write found them in its transaction. Its changes are written when the write's body returns.
public struct TopicTransaction {
    public private(set) var records: [TopicRecord]
    /// The Board Sessions, live or Dormant, which share the records' order.
    public internal(set) var boardSessions: [BoardSession] = []
    /// The Bench line, which shares the records' order.
    public internal(set) var benchLine: BenchLinePlace?

    init(records: [TopicRecord]) {
        self.records = records
    }

    public enum Failure: Error, CustomStringConvertible {
        case topicUnavailable(String)

        public var description: String {
            switch self {
            case .topicUnavailable: return "The Topic is no longer in the Topic records."
            }
        }
    }

    /// The cards, in no order.
    public var entries: [BoardCard] {
        BoardCard.all(records: records, boardSessions: boardSessions)
    }

    /// The Board as the order operations take it.
    var cut: BenchLineCut<BoardCard> { BenchLineCut(entries, line: benchLine?.place) }

    /// Adds a new Topic directly above the Bench line. In the place of the Board Session `replacedSession`, whose card
    /// leaves the Board, it takes that card's place: among the Pinned cards, above the line, or below it. A Pinned
    /// record goes last among the Pinned cards. An id that a record has is taken.
    public mutating func create(_ record: TopicRecord, replacingSession replacedSession: String? = nil, after shared: SortKey? = nil) throws {
        try TopicStore.check(record)
        guard !records.contains(where: { $0.id == record.id }) else {
            throw CocoaError(.fileWriteFileExists)
        }
        if let replaced = boardSessions.first(where: { $0.id == replacedSession }) {
            var placed = record
            placed.order = replaced.order
            placed.sortKey = replaced.sortKey
            placed.isPinned = replaced.isPinned
            return put(BoardChange([.topic(placed)], endedSessions: [replaced.id]))
        }
        put(record.isPinned ? TopicOrder.inserting(.topic(record), in: cut) : TopicOrder.placingLastAbove(.topic(record), in: cut, after: shared))
    }

    public mutating func update(_ id: String, _ mutate: (inout TopicRecord) throws -> Void) throws {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw Failure.topicUnavailable(id) }
        var record = records[index]
        try mutate(&record)
        try TopicStore.check(record)
        records[index] = record
    }

    /// The app's save of a Topic's remembered Sessions: a plain update of `sessions`, with no check of what another
    /// writer put there since the app's snapshot, so the last write wins. False, and nothing written, when the Topic is
    /// gone from the records or Settled. A save never brings a forgotten Topic back. A save never changes what Settle
    /// remembered: the Settle of another process saves the record before it stops the Sessions, so a writer that read
    /// the Topic as open sees them stop and would save no Sessions over Settle's.
    public mutating func remember(_ sessions: [JSONValue], of id: String) throws -> Bool {
        guard let record = records.first(where: { $0.id == id }), record.settledAt == nil else { return false }
        try update(id) { $0.sessions = sessions }
        return true
    }

    /// Writes what a plan changed from the record it read, onto the record as it is now: for each column,
    /// `after` when it differs from `before`, else the value in the database. When two writers change one column, the last write wins for that column. A Topic that is
    /// not in the database is created only when the plan read no previous record, as `create` does, in the place of
    /// the Board Session `endedSession`. When the record is there, that card just leaves the Board: its Session went
    /// into the Topic.
    public mutating func apply(_ change: TopicRecordChange, endingSession endedSession: String? = nil, after shared: SortKey? = nil) throws {
        guard let current = records.first(where: { $0.id == change.after.id }) else {
            guard change.before == nil else { throw Failure.topicUnavailable(change.after.id) }
            return try create(change.after, replacingSession: endedSession, after: shared)
        }
        if let endedSession { takeOffBoard(endedSession) }
        let before = TopicTable.values(of: change.before ?? TopicRecord(id: current.id))
        let after = TopicTable.values(of: change.after)
        var merged = TopicTable.values(of: current)
        for column in TopicTable.columns where after[column] != before[column] {
            merged[column] = after[column]
        }
        let record = TopicTable.record(id: current.id, merged)
        try TopicStore.check(record)
        if current.settledAt != nil, record.settledAt == nil {
            return put(TopicOrder.inserting(.topic(record), in: cut))
        }
        put(BoardChange([.topic(record)]))
    }

    /// Sets the Topic Note of the open Topic `id`, and nothing else in it. Nil, or text with no words, clears it. The
    /// Note is one line, so its lines join with a space.
    public mutating func setNote(of id: String, _ note: String?) throws {
        guard let index = records.firstIndex(where: { $0.id == id && $0.settledAt == nil }) else { throw Failure.topicUnavailable(id) }
        let line = (note ?? "").split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        records[index].note = line.isEmpty ? nil : line
    }

    public mutating func forget(_ ids: [String]) throws {
        if let missing = ids.first(where: { id in !records.contains { $0.id == id } }) { throw Failure.topicUnavailable(missing) }
        let forgotten = Set(ids)
        records.removeAll { forgotten.contains($0.id) }
    }

    public mutating func move(_ id: BoardCardID, to placement: TopicPlacement) throws {
        put(try TopicOrder.moving(id, to: placement, in: cut))
    }

    /// Writes what one step of a card does (`TopicCards.step`), with the operation that each effect already has.
    /// `atEnd` and `hidden` change nothing. A new Board Session comes through `addToBoard`.
    public mutating func apply(_ outcome: TopicCards.Outcome, to id: BoardCardID) throws {
        switch outcome {
        case .reorder(let placement): try move(id, to: placement)
        case .bench: try bench(id)
        case .unbench: try unbench(id)
        case .unbenchSession, .atEnd, .hidden: break
        }
    }

    /// Puts the card at the key a peer chose (`TopicOrder.putting`).
    public mutating func place(_ id: BoardCardID, at key: SortKey) throws {
        put(try TopicOrder.putting(id, at: key, in: cut))
    }

    /// Pin or Unpin of a Topic or a Board Session. Unpin puts the card last above the Bench line.
    public mutating func pin(_ id: BoardCardID, _ pinned: Bool, after shared: SortKey? = nil) throws {
        put(try TopicOrder.pinning(id, pinned, in: cut, after: shared))
    }

    /// Choose Unbenched: `chosen` go above the Bench line in this order, and every other card goes below it.
    public mutating func chooseUnbenched(_ chosen: [BoardCardID]) throws {
        put(try TopicOrder.choosingUnbenched(chosen, in: cut))
    }

    /// Bench: the card above the Bench line goes first below it, and a Board Session leaves the Board.
    public mutating func bench(_ id: BoardCardID) throws {
        put(try TopicOrder.benching(id, in: cut))
    }

    /// Unbench: the card below the Bench line goes last above it.
    public mutating func unbench(_ id: BoardCardID, after shared: SortKey? = nil) throws {
        put(try TopicOrder.unbenching(id, in: cut, after: shared))
    }

    /// Raise the Bench line past the last card above it. A Board Session that it passes leaves the Board.
    public mutating func raiseBenchLine() {
        put(TopicOrder.raisingBenchLine(in: cut))
    }

    /// Lower the Bench line past the first card below it.
    public mutating func lowerBenchLine() {
        put(TopicOrder.loweringBenchLine(in: cut))
    }

    /// Moves the Bench line to directly after the card `id`, or, with no `id`, above the first card that is not Pinned.
    public mutating func moveBenchLine(after id: BoardCardID?) throws {
        put(try TopicOrder.movingBenchLine(after: id, in: cut))
    }

    public mutating func replaceFromBench(_ card: BoardCardID, with benched: BoardCardID) throws {
        put(try TopicOrder.replacingFromBench(card, with: benched, in: cut))
    }

    /// Add a No Topic Session to the Board: its new Board Session goes directly above the Bench line, whatever order it
    /// carries, as an older Muxify's imported Lock does. A Board Session with that id keeps its place, so a second add of
    /// the same Session changes nothing.
    public mutating func addToBoard(_ session: BoardSession, after shared: SortKey? = nil) {
        guard !boardSessions.contains(where: { $0.id == session.id }) else { return }
        put(TopicOrder.placingLastAbove(.session(session), in: cut, after: shared))
    }

    /// Takes the Board Session's card off the Board, when its Session went into a Topic or ended.
    public mutating func takeOffBoard(_ id: String) {
        boardSessions.removeAll { $0.id == id }
    }

    /// Saves a Board Session's Remembered Session, with the same rule as `remember(_:of:)`: the last write wins, and
    /// False, with nothing written, when the card has left the Board meanwhile.
    public mutating func remember(_ session: JSONValue, ofBoardSession id: String) -> Bool {
        guard let index = boardSessions.firstIndex(where: { $0.id == id }) else { return false }
        boardSessions[index].session = session
        return true
    }

    /// Writes the change into the transaction.
    private mutating func put(_ change: BoardChange) {
        for record in change.entries.records {
            if let index = records.firstIndex(where: { $0.id == record.id }) { records[index] = record }
            else { records.append(record) }
        }
        for boardSession in change.entries.boardSessions {
            if let index = boardSessions.firstIndex(where: { $0.id == boardSession.id }) { boardSessions[index] = boardSession }
            else { boardSessions.append(boardSession) }
        }
        if let key = change.benchLine { benchLine = BenchLinePlace(order: benchLine?.order ?? 0, sortKey: key) }
        boardSessions.removeAll { change.endedSessions.contains($0.id) }
    }
}

/// A plan's record: `before` is the record the plan read, nil for a new Topic, and `after` is what it made.
public struct TopicRecordChange: Sendable {
    public var before: TopicRecord?
    public var after: TopicRecord

    public init(before: TopicRecord?, after: TopicRecord) {
        self.before = before
        self.after = after
    }
}
