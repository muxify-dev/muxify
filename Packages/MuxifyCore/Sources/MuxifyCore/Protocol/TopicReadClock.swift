import Foundation

/// Where one read of the subscribed Topics spent its time, so a slow read's log line names its slow part: the Config,
/// tmux, the Browser Tabs, and the rest, which is the records, the branch files and the details made from them. The
/// read's tmux and Tabs calls go through the wrappers that `timing` gives.
final class TopicReadClock: @unchecked Sendable {
    /// A finished read.
    struct Reading: Equatable {
        var seconds: TimeInterval
        var topics: Int
        var config: TimeInterval = 0
        var tmux: TimeInterval = 0
        var tmuxCalls = 0
        var tabs: TimeInterval = 0

        /// `topic read 2.3 s for 2 Topics: tmux 1.9 in 4 calls, Browser Tabs 0.1, config 0.0, records and the rest 0.3`.
        var line: String {
            let rest = seconds - config - tmux - tabs
            return "topic read \(LogFigures.seconds(seconds)) s for \(LogFigures.count(topics, "Topic")): "
                + "tmux \(LogFigures.seconds(tmux)) in \(LogFigures.count(tmuxCalls, "call")), Browser Tabs \(LogFigures.seconds(tabs)), "
                + "config \(LogFigures.seconds(config)), records and the rest \(LogFigures.seconds(rest))"
        }
    }

    private let lock = NSLock()
    private let started = DispatchTime.now()
    private var reading: Reading

    init(topics: Int) {
        reading = Reading(seconds: 0, topics: topics)
    }

    func config<T>(_ read: () async throws -> T) async rethrows -> T {
        let start = DispatchTime.now()
        defer { add { $0.config += Self.seconds(since: start) } }
        return try await read()
    }

    func timing(_ tmux: any TmuxRunning) -> any TmuxRunning { TimedTmux(tmux: tmux, clock: self) }

    func timing(_ tabs: @escaping @Sendable (TmuxWindow) -> [TabSummary]) -> @Sendable (TmuxWindow) -> [TabSummary] {
        { [self] window in
            let start = DispatchTime.now()
            defer { add { $0.tabs += Self.seconds(since: start) } }
            return tabs(window)
        }
    }

    func finished() -> Reading {
        lock.lock()
        defer { lock.unlock() }
        var finished = reading
        finished.seconds = Self.seconds(since: started)
        return finished
    }

    fileprivate func tmuxCall<T>(_ call: () throws -> T) rethrows -> T {
        let start = DispatchTime.now()
        defer { add { $0.tmux += Self.seconds(since: start); $0.tmuxCalls += 1 } }
        return try call()
    }

    private func add(_ change: (inout Reading) -> Void) {
        lock.lock()
        change(&reading)
        lock.unlock()
    }

    private static func seconds(since start: DispatchTime) -> TimeInterval {
        Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e9
    }
}

/// The Host's tmux, with each call timed by a `TopicReadClock`.
private struct TimedTmux: TmuxRunning, @unchecked Sendable {
    let tmux: any TmuxRunning
    let clock: TopicReadClock

    func run(_ arguments: [String]) throws -> String { try clock.tmuxCall { try tmux.run(arguments) } }
    func snapshot() throws -> TmuxSnapshot { try clock.tmuxCall { try tmux.snapshot() } }
    func reportColours(beforeTypingInto target: String) { tmux.reportColours(beforeTypingInto: target) }
}

/// The log lines of slow Topic reads. A busy Mac reads again on each change, and the phone keeps only the first 100
/// lines that a Connection's server writes, so a line comes no sooner than `interval` after the one before. That line
/// says how many slow reads it held back, and the slowest of them.
final class SlowReadLines: @unchecked Sendable {
    private let slow: TimeInterval
    private let interval: TimeInterval
    private let log: (String) -> Void
    /// Seconds on a clock that only goes forward.
    private let now: () -> TimeInterval
    private let lock = NSLock()
    private var lastLine: TimeInterval?
    private var held = 0
    private var slowestHeld: TimeInterval = 0

    init(slow: TimeInterval, interval: TimeInterval = 60,
         now: @escaping () -> TimeInterval = { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 },
         log: @escaping (String) -> Void) {
        self.slow = slow
        self.interval = interval
        self.now = now
        self.log = log
    }

    func offer(_ reading: TopicReadClock.Reading) {
        guard reading.seconds >= slow else { return }
        let now = now()
        lock.lock()
        if let lastLine, now - lastLine < interval {
            held += 1
            slowestHeld = max(slowestHeld, reading.seconds)
            lock.unlock()
            return
        }
        let heldBack = held == 0 ? ""
            : "; \(LogFigures.count(held, "slow read")) not logged since the line before, the slowest \(LogFigures.seconds(slowestHeld)) s"
        lastLine = now
        held = 0
        slowestHeld = 0
        lock.unlock()
        log(reading.line + heldBack)
    }
}
