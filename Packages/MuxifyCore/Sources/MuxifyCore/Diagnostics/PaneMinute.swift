import Foundation

/// What one native Pane got and drew over a minute, for its `pane` record. It holds counts and times only: never the
/// text of a Pane, or which key was typed.
public struct PaneMinute: Equatable, Sendable {
    /// A key with no output for this long is not timed: its program may show nothing for it.
    public static let echoLimit: TimeInterval = 2

    private var bytes = 0
    private var outputs = 0
    private var reads = 0
    private var pauses = 0
    private var longestWait: TimeInterval = 0
    private var echoes: [TimeInterval] = []
    private var silentKeys = 0
    /// When the first key was typed that no output followed yet.
    private var typedAt: TimeInterval?

    public init() {}

    public mutating func output(bytes count: Int, at time: TimeInterval) {
        bytes += count
        outputs += 1
        guard let typedAt else { return }
        endSilence(at: time)
        if self.typedAt != nil { echoes.append(time - typedAt) }
        self.typedAt = nil
    }

    public mutating func read() { reads += 1 }
    public mutating func paused() { pauses += 1 }

    /// Ghostty has read bytes that waited for it this long.
    public mutating func waited(_ time: TimeInterval) { longestWait = max(longestWait, time) }

    public mutating func typed(at time: TimeInterval) {
        endSilence(at: time)
        typedAt = typedAt ?? time
    }

    private mutating func endSilence(at time: TimeInterval) {
        guard let typedAt, time - typedAt > Self.echoLimit else { return }
        silentKeys += 1
        self.typedAt = nil
    }

    /// The minute so far, and starts the next one. A key that still waits for its output goes to the next one.
    public mutating func take(at time: TimeInterval) -> PaneMinute {
        endSilence(at: time)
        var ended = self
        self = PaneMinute()
        swap(&typedAt, &ended.typedAt)
        return ended
    }

    /// Adds the numbers of the same Pane from another Surface, such as the one before a Window switch.
    public mutating func add(_ other: PaneMinute) {
        bytes += other.bytes
        outputs += other.outputs
        reads += other.reads
        pauses += other.pauses
        longestWait = max(longestWait, other.longestWait)
        echoes += other.echoes
        silentKeys += other.silentKeys
    }

    /// Nil when nothing happened.
    public func record(environment: String, pane: String) -> DiagnosticsRecord? {
        guard self != PaneMinute() else { return nil }
        func ms(_ time: TimeInterval) -> String { DiagnosticsRecord.decimal(time * 1000) }
        var record = DiagnosticsRecord(.pane, [
            ("environment", environment), ("pane", pane), ("bytes", "\(bytes)"), ("outputs", "\(outputs)"),
            ("reads", "\(reads)"), ("pauses", "\(pauses)"), ("wait_ms.max", ms(longestWait)),
        ])
        if !echoes.isEmpty {
            let sorted = echoes.sorted()
            record.append("echoes", "\(sorted.count)")
            record.append("echo_ms.p50", ms(sorted[(sorted.count - 1) / 2]))
            record.append("echo_ms.max", ms(sorted[sorted.count - 1]))
        }
        if silentKeys > 0 { record.append("silent_keys", "\(silentKeys)") }
        return record
    }
}
