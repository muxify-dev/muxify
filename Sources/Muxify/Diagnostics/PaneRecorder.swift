import Foundation
import MuxifyCore
import os

/// The last minutes of one native Pane, in memory: the bytes that tmux sent, and the bytes that Ghostty got, each with
/// its time. A drawing fault that goes away by itself can then be found: tmux, Muxify or Ghostty made it.
///
/// It records only while the Config's `diagnostics.record_panes` is on. A Pane can show secrets, so nothing goes to the
/// disk before the user saves the recording (`PaneRecordingFiles`), and `setOn(false)` empties every recorder. It holds
/// no typed key, only when one was typed. Any thread records.
///
/// While Diagnostics is on, it also counts what it gets, with or without `record_panes`: `takeMinute` gives the numbers
/// of every Pane for the Diagnostics log. They hold no text.
final class PaneRecorder: @unchecked Sendable {
    enum Event: Equatable {
        /// Output of the Pane, as tmux's control client gave it.
        case tmux(Data)
        /// tmux's answers to a read of the whole screen, one for each command of `ScreenRead`.
        case read([Data])
        /// tmux stopped the Pane's output, because the app was late to take it.
        case paused
        /// Bytes that go to Ghostty now, on the thread that gives them.
        case ghostty(Data)
        case resized(columns: Int, rows: Int)
        case key

        var isScreen: Bool {
            if case .ghostty(let bytes) = self { bytes.starts(with: Data("\u{1b}c".utf8)) } else { false }
        }

        var size: Int {
            switch self {
            case .tmux(let bytes), .ghostty(let bytes): bytes.count
            case .read(let replies): replies.reduce(0) { $0 + $1.count }
            case .paused, .resized, .key: 0
            }
        }
    }

    struct Entry: Equatable {
        /// Seconds since the system started, without its sleep.
        let time: TimeInterval
        let event: Event
    }

    static let byteLimit = 8 << 20
    static let age: TimeInterval = 5 * 60
    /// What an entry costs beside its bytes, so that many small ones are bounded too.
    private static let entryCost = 64

    private struct All {
        var isOn = false
        var counts = false
        /// The numbers of the Surfaces that closed in this minute.
        var closed: [Name: PaneMinute] = [:]
        let recorders = NSHashTable<PaneRecorder>.weakObjects()
    }

    private static let all = OSAllocatedUnfairLock(uncheckedState: All())

    static var isOn: Bool { all.withLockUnchecked { $0.isOn } }

    static func setOn(_ on: Bool) {
        let recorders = all.withLockUnchecked { all in
            all.isOn = on
            return all.recorders.allObjects
        }
        if !on { recorders.forEach { $0.clear() } }
    }

    /// A pane id is one of its tmux server's, so two Environments can have the same.
    struct Name: Hashable {
        let environment: String
        let pane: String
    }

    static func setCounts(_ on: Bool) {
        let recorders = all.withLockUnchecked { all in
            all.counts = on
            all.closed = [:]
            return all.recorders.allObjects
        }
        recorders.forEach { $0.minute.withLock { $0 = PaneMinute() } }
    }

    /// The `pane` records of the minute that ends now, one for each Pane in which something happened.
    static func takeMinute() -> [DiagnosticsRecord] {
        var (minutes, recorders) = all.withLockUnchecked { all in
            defer { all.closed = [:] }
            return (all.closed, all.recorders.allObjects)
        }
        for recorder in recorders {
            guard let name = recorder.name else { continue }
            minutes[name, default: PaneMinute()].add(recorder.minute.withLock { $0.take(at: recorder.now()) })
        }
        return minutes.sorted { ($0.key.environment, $0.key.pane) < ($1.key.environment, $1.key.pane) }
            .compactMap { $0.value.record(environment: $0.key.environment, pane: $0.key.pane) }
    }

    private struct Kept {
        var entries: [Entry] = []
        var cost = 0
    }

    private let kept = OSAllocatedUnfairLock(initialState: Kept())
    private let minute = OSAllocatedUnfairLock(initialState: PaneMinute())
    private let name: Name?
    private let byteLimit: Int
    /// The time of its entries.
    let now: @Sendable () -> TimeInterval

    // clock: the times of a recording are compared with each other only.
    init(name: Name? = nil, byteLimit: Int = PaneRecorder.byteLimit, now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.name = name
        self.byteLimit = byteLimit
        self.now = now
        Self.all.withLockUnchecked { $0.recorders.add(self) }
    }

    deinit {
        guard let name else { return }
        let last = minute.withLock { $0.take(at: now()) }
        Self.all.withLockUnchecked { if $0.counts { $0.closed[name, default: PaneMinute()].add(last) } }
    }

    var entries: [Entry] { kept.withLock { $0.entries } }

    func record(_ event: Event) {
        let (isOn, counts) = Self.all.withLockUnchecked { ($0.isOn, $0.counts) }
        guard isOn || counts else { return }
        let entry = Entry(time: now(), event: event)
        if counts { count(entry) }
        guard isOn else { return }
        kept.withLock { kept in
            kept.entries.append(entry)
            kept.cost += Self.cost(entry)
            trim(&kept, at: entry.time)
        }
        // The Config can turn it off between the look above and the append.
        if !Self.isOn { clear() }
    }

    private func count(_ entry: Entry) {
        minute.withLock { minute in
            switch entry.event {
            case .tmux(let bytes): minute.output(bytes: bytes.count, at: entry.time)
            case .read: minute.read()
            case .paused: minute.paused()
            case .key: minute.typed(at: entry.time)
            case .ghostty, .resized: break
            }
        }
    }

    /// Ghostty has read the bytes that the app had for it since `start`.
    func ghosttyRead(since start: TimeInterval) {
        guard Self.all.withLockUnchecked({ $0.counts }) else { return }
        let time = now() - start
        minute.withLock { $0.waited(time) }
    }

    private func clear() {
        kept.withLock { $0 = Kept() }
    }

    /// Drops the oldest entries, a part of the limit at a time, so that a long flood does not move the array for each
    /// new entry. The newest one always stays.
    private func trim(_ kept: inout Kept, at time: TimeInterval) {
        let isOld = kept.entries.first.map { time - $0.time > Self.age * 1.1 } ?? false
        guard isOld || kept.cost > byteLimit else { return }
        let target = kept.cost > byteLimit ? byteLimit / 10 * 9 : byteLimit
        var dropped = 0
        while dropped < kept.entries.count - 1,
              kept.cost > target || time - kept.entries[dropped].time > Self.age {
            kept.cost -= Self.cost(kept.entries[dropped])
            dropped += 1
        }
        kept.entries.removeFirst(dropped)
    }

    private static func cost(_ entry: Entry) -> Int { entry.event.size + entryCost }
}
