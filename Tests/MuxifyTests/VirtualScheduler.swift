import Foundation
import os

/// A scheduler whose time moves only when a test moves it. `advance(by:)` runs each piece of work that falls due in
/// time order, at its own time, so a test runs a timer or a delay at once instead of waiting for it.
///
/// A `sleep` that falls due is resumed, not run: its task goes on in a later job of the main queue. A synchronous test
/// lets it run with `waitForTheMainQueue()`; an async one with `await Task.yield()`, when the task is on the main actor.
@MainActor final class VirtualScheduler: Scheduler {
    private enum Job {
        case work(@MainActor () -> Void, repeating: Duration?)
        case sleep(CheckedContinuation<Void, Error>)
    }

    private struct Entry {
        let id: Int
        let due: Date
        let job: Job
    }

    private let time: OSAllocatedUnfairLock<Date>
    /// By `due`, then by when each was scheduled.
    private var entries: [Entry] = []
    private var nextID = 0

    init(now: Date = Date(timeIntervalSinceReferenceDate: 0)) {
        time = OSAllocatedUnfairLock(initialState: now)
    }

    nonisolated var now: Date { time.withLock { $0 } }

    /// The number of pieces of work and sleeps waiting.
    var pending: Int { entries.count }

    @discardableResult
    func after(_ delay: Duration, _ work: @escaping @MainActor () -> Void) -> Scheduled {
        schedule(.work(work, repeating: nil), in: delay)
    }

    func every(_ interval: Duration, _ work: @escaping @MainActor () -> Void) -> Scheduled {
        schedule(.work(work, repeating: interval), in: interval)
    }

    func sleep(for delay: Duration) async throws {
        let id = newID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                MainActor.assumeIsolated {
                    if Task.isCancelled { return continuation.resume(throwing: CancellationError()) }
                    insert(Entry(id: id, due: now.addingTimeInterval(delay.timeInterval), job: .sleep(continuation)))
                }
            }
        } onCancel: {
            Task { @MainActor in self.cancelSleep(id) }
        }
    }

    /// Moves the time on by `delay`, and runs each piece of work and resumes each sleep that falls due on the way, in
    /// time order. Work that the work schedules runs too when it falls due before the end.
    func advance(by delay: Duration) {
        let end = now.addingTimeInterval(delay.timeInterval)
        while let next = entries.first, next.due <= end {
            entries.removeFirst()
            time.withLock { $0 = next.due }
            switch next.job {
            case .work(let work, let interval):
                if let interval {
                    insert(Entry(id: next.id, due: next.due.addingTimeInterval(interval.timeInterval), job: next.job))
                }
                work()
            case .sleep(let continuation):
                continuation.resume()
            }
        }
        time.withLock { $0 = end }
    }

    private func newID() -> Int {
        defer { nextID += 1 }
        return nextID
    }

    private func schedule(_ job: Job, in delay: Duration) -> Scheduled {
        let id = newID()
        insert(Entry(id: id, due: now.addingTimeInterval(delay.timeInterval), job: job))
        return Scheduled { [weak self] in
            MainActor.assumeIsolated { self?.entries.removeAll { $0.id == id } }
        }
    }

    /// After every entry due at the same time or before, so equal times run in the order they were scheduled.
    private func insert(_ entry: Entry) {
        let index = entries.firstIndex { $0.due > entry.due } ?? entries.endIndex
        entries.insert(entry, at: index)
    }

    private func cancelSleep(_ id: Int) {
        guard let index = entries.firstIndex(where: { $0.id == id }), case .sleep(let continuation) = entries[index].job
        else { return }
        entries.remove(at: index)
        continuation.resume(throwing: CancellationError())
    }
}
