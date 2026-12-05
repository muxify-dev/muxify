import Foundation
import SwiftUI

/// The app's one source of time: the time now, work after a delay, work at an interval, and a sleep. The app runs on
/// `SystemScheduler`; a test gives a model a `VirtualScheduler` and moves its time on, so it runs timers and delays at
/// once instead of waiting for them. `scripts/check-clock.sh` keeps `Date()`, `asyncAfter`, `Timer` and `Task.sleep`
/// out of the rest of the app.
@MainActor protocol Scheduler: AnyObject {
    /// The time now, in place of `Date()`. Readable on any thread, as the links and the Listener read it off the main
    /// one.
    nonisolated var now: Date { get }
    /// Runs `work` once, `delay` from now, unless it is cancelled first.
    @discardableResult
    func after(_ delay: Duration, _ work: @escaping @MainActor () -> Void) -> Scheduled
    /// Runs `work` each `interval`, the first time one `interval` from now, until it is cancelled.
    func every(_ interval: Duration, _ work: @escaping @MainActor () -> Void) -> Scheduled
    /// Returns after `delay`, or throws `CancellationError` when the task is cancelled first.
    func sleep(for delay: Duration) async throws
}

/// Work that a scheduler runs later. `cancel()` stops it before it runs (again); after that, or after it ran, it does
/// nothing. Call it on the main thread, where the scheduler runs its work.
final class Scheduled {
    private var stop: (() -> Void)?

    init(cancel: @escaping () -> Void) { stop = cancel }

    func cancel() {
        stop?()
        stop = nil
    }
}

extension Duration {
    /// The duration in seconds, for the APIs of Foundation and Dispatch.
    var timeInterval: TimeInterval {
        let (seconds, attoseconds) = components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
}

private struct SchedulerKey: EnvironmentKey {
    static let defaultValue: any Scheduler = SystemScheduler.shared
}

extension EnvironmentValues {
    /// The scheduler of the views' delays and animations' steps: the system's, unless a test sets its own.
    var scheduler: any Scheduler {
        get { self[SchedulerKey.self] }
        set { self[SchedulerKey.self] = newValue }
    }
}
