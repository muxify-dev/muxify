import Foundation

/// Turns a Transcript into Entries and Markers as its bytes arrive, in pieces of any size. It keeps all that crosses a
/// line: what the vendor decoder remembers for later records, the turn, the next index, the last Marker and the partial last line.
/// `TranscriptReader` feeds it a whole file and `ConversationTail` feeds it the appends, so one pass numbers both.
struct TranscriptDecoder {
    private let decode: (([String: Any], inout TranscriptMemory) -> [TranscriptItem])?
    private var memory = TranscriptMemory()
    private var pending = Data()
    private var turn = 0
    private(set) var entries: [Entry] = []
    private(set) var markers: [Marker] = []

    /// A decoder of the Transcript of `kind`. For OpenCode, whose export is one document, only `add` gives Entries.
    init(kind: AgentKind) {
        if case .jsonLines(let decode) = TranscriptFormat.of(kind) { self.decode = decode } else { decode = nil }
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

    /// Numbers what a decoder read: each Entry gets its index and turn, and each Marker the index of the Entry after it. A
    /// Marker that repeats the one before it, with no Entry between, is dropped, so that a Marker's `before` and kind name it.
    mutating func add(_ items: [TranscriptItem]) {
        for item in items {
            switch item {
            case .turnStart:
                turn += 1
            case .marker(let kind):
                let marker = Marker(before: entries.count, kind: kind)
                if !markers.reversed().prefix(while: { $0.before == marker.before }).contains(marker) { markers.append(marker) }
            case .entry(let part):
                entries.append(Entry(index: entries.count, at: part.at, role: part.role, tool: part.tool, text: part.text, call: part.call,
                                     meta: part.meta, notice: part.notice, turn: turn))
            }
        }
    }

    /// Gives the Entry at `index` the sub-agent threads that were found for it after it was decoded.
    mutating func attach(_ threads: [ThreadRef], toEntryAt index: Int) {
        entries[index] = entries[index].starting(threads)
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
