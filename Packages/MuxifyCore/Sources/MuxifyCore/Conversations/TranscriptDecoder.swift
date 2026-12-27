import Foundation

/// Turns a Transcript into Entries, Markers and Turn Spans as its bytes arrive, in pieces of any size.
/// `TranscriptReader` feeds it a whole file and `ConversationTail` feeds it the appends, so one pass numbers both.
struct TranscriptDecoder {
    private let decode: (([String: Any], inout TranscriptMemory) -> [TranscriptItem])?
    private var memory = TranscriptMemory()
    private var pending = Data()
    private var turn = 0
    private(set) var entries: [Entry] = []
    private(set) var markers: [Marker] = []
    private(set) var turns: [Int: TurnSpan] = [:]
    private var turnUpdates: [TurnSpan]?
    private var tasks: [TaskEvent]?
    /// The Entries that `takeEntries` gave away: the index of `entries[0]`.
    private var taken = 0

    var runningTurn: TurnSpan? {
        guard let span = turns[turn], span.end == nil else { return nil }
        return span
    }

    /// When the conversation last went on under another id, if it did.
    private(set) var continuedAt: Date?

    /// A decoder of the Transcript of `kind`. For OpenCode, whose export is one document, only `add` gives Entries. With
    /// `collectTasks` it keeps the task facts of the records for `takeTasks`.
    init(kind: AgentKind, collectTurnUpdates: Bool = false, collectTasks: Bool = false) {
        if case .jsonLines(let decode) = TranscriptFormat.of(kind) { self.decode = decode } else { decode = nil }
        turnUpdates = collectTurnUpdates ? [] : nil
        tasks = collectTasks ? [] : nil
    }

    /// Reads `data`, which continues the bytes before it. A line counts when its newline arrives. At `endOfInput` a last
    /// line without a newline counts too when it is complete JSON; one that is not stays, in case more comes.
    mutating func append(_ data: Data, endOfInput: Bool = false) {
        pending.append(data)
        var start = pending.startIndex
        while let newline = pending[start...].firstIndex(of: 0x0A) {
            _ = decodeLine(pending[start..<newline])
            start = newline + 1
        }
        pending.removeSubrange(..<start)
        if endOfInput, !pending.isEmpty, decodeLine(pending) { pending = Data() }
    }

    /// Numbers Entries, Markers and Turn Spans. A Marker's `before` and kind name it, even when a retry repeats it at a later time.
    mutating func add(_ items: [TranscriptItem]) {
        for item in items {
            switch item {
            case .turnStart(let at):
                turn += 1
                if let at { save(TurnSpan(turn: turn, started: at)) }
            case .turnEnd(let outcome, let at, let duration):
                guard let span = turns[turn] else { continue }
                let ended = at ?? span.ended
                let durationMs: Int?
                switch duration {
                case .recorded(let ms):
                    durationMs = ms
                case .elapsed:
                    durationMs = ended.flatMap {
                        Int(exactly: ($0.timeIntervalSince(span.started) * 1000).rounded()).flatMap { $0 >= 0 ? $0 : nil }
                    }
                }
                save(TurnSpan(turn: turn, started: span.started, ended: ended, durationMs: durationMs, end: outcome ?? span.end ?? .done))
            case .continued(let at):
                continuedAt = at ?? continuedAt
            case .task(let event):
                tasks?.append(event)
            case .marker(let kind, let at):
                let before = taken + entries.count
                if !markers.reversed().prefix(while: { $0.before == before }).contains(where: { $0.kind == kind }) {
                    markers.append(Marker(before: before, kind: kind, at: at))
                }
            case .entry(let part):
                entries.append(Entry(index: taken + entries.count, at: part.at, role: part.role, tool: part.tool, text: part.text, call: part.call,
                                     meta: part.meta, notice: part.notice, turn: turn))
            }
        }
    }

    private mutating func save(_ span: TurnSpan) {
        guard turns[span.turn] != span else { return }
        turns[span.turn] = span
        turnUpdates?.append(span)
    }

    /// The span changes in Transcript order. A turn can start and end between two reads.
    mutating func takeTurnUpdates() -> [TurnSpan] {
        guard let updates = turnUpdates, !updates.isEmpty else { return [] }
        turnUpdates = []
        return updates
    }

    /// The task facts since the last take, in Transcript order.
    mutating func takeTasks() -> [TaskEvent] {
        guard let events = tasks, !events.isEmpty else { return [] }
        tasks = []
        return events
    }

    /// The Entries decoded since the last take. A reader that folds them keeps no Entry, and the next ones keep their index.
    mutating func takeEntries() -> [Entry] {
        let new = entries
        taken += new.count
        entries = []
        return new
    }

    /// Gives the Entry at `index` the sub-agent threads that were found for it after it was decoded.
    mutating func attach(_ threads: [ThreadRef], toEntryAt index: Int) {
        entries[index - taken] = entries[index - taken].starting(threads)
    }

    /// Whether `line` was a JSON object, which a decoder then read.
    private mutating func decodeLine(_ line: Data) -> Bool {
        guard let decode, !line.isEmpty else { return false }
        // The parse of a line makes Foundation objects that are freed when the pool drains. Draining after each line keeps
        // a read of a big file from holding all of them at once.
        return pooled {
            guard let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return false }
            add(decode(record, &memory))
            return true
        }
    }

    private func pooled<T>(_ body: () -> T) -> T {
        #if canImport(ObjectiveC)
        return autoreleasepool(invoking: body)
        #else
        return body()
        #endif
    }
}
