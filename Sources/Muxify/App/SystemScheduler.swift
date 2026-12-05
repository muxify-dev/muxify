import Foundation

/// The real clock: the system's time, the main queue's delays and the main run loop's timers. It is the only file of
/// the app that may read `Date()` or start a timer or a delay itself (scripts/check-clock.sh).
@MainActor final class SystemScheduler: Scheduler {
    nonisolated static let shared = SystemScheduler()

    nonisolated init() {}

    nonisolated var now: Date { Date() }

    @discardableResult
    func after(_ delay: Duration, _ work: @escaping @MainActor () -> Void) -> Scheduled {
        let item = DispatchWorkItem { MainActor.assumeIsolated(work) }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay.timeInterval, execute: item)
        return Scheduled { item.cancel() }
    }

    func every(_ interval: Duration, _ work: @escaping @MainActor () -> Void) -> Scheduled {
        let timer = Timer.scheduledTimer(withTimeInterval: interval.timeInterval, repeats: true) { _ in
            MainActor.assumeIsolated(work)
        }
        return Scheduled { timer.invalidate() }
    }

    func sleep(for delay: Duration) async throws {
        try await Task.sleep(for: delay)
    }
}
