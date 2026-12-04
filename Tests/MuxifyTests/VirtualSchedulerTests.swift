import XCTest
@testable import Muxify
import MuxifyTestSupport

@MainActor
final class VirtualSchedulerTests: XCTestCase {
    func testAdvanceRunsDueWorkInTimeOrderAtItsOwnTime() {
        let scheduler = VirtualScheduler()
        let start = scheduler.now
        var ran: [(String, TimeInterval)] = []
        func record(_ name: String) { ran.append((name, scheduler.now.timeIntervalSince(start))) }
        scheduler.after(.seconds(3)) { record("3 s") }
        scheduler.after(.seconds(1)) { record("1 s") }
        scheduler.after(.seconds(1)) { record("1 s, second") }
        scheduler.after(.seconds(5)) { record("5 s") }

        scheduler.advance(by: .milliseconds(999))
        XCTAssertTrue(ran.isEmpty, "nothing is due before its time")

        scheduler.advance(by: .seconds(3))
        XCTAssertEqual(ran.map(\.0), ["1 s", "1 s, second", "3 s"])
        XCTAssertEqual(ran.map(\.1), [1, 1, 3], "each runs at its own time")
        XCTAssertEqual(scheduler.now.timeIntervalSince(start), 3.999, accuracy: 0.000_001)
        XCTAssertEqual(scheduler.pending, 1)
    }

    func testWorkThatFallsDueDuringAnAdvanceRunsInTheSameAdvance() {
        let scheduler = VirtualScheduler()
        var ran: [String] = []
        scheduler.after(.seconds(1)) {
            ran.append("first")
            scheduler.after(.seconds(1)) { ran.append("scheduled by the first") }
            scheduler.after(.seconds(5)) { ran.append("too late") }
        }
        scheduler.after(.milliseconds(1500)) { ran.append("between") }

        scheduler.advance(by: .seconds(2))

        XCTAssertEqual(ran, ["first", "between", "scheduled by the first"])
    }

    func testACancelledWorkNeverRuns() {
        let scheduler = VirtualScheduler()
        var ran: [String] = []
        let cancelled = scheduler.after(.seconds(1)) { ran.append("cancelled") }
        scheduler.after(.seconds(2)) { ran.append("kept") }

        cancelled.cancel()
        scheduler.advance(by: .seconds(3))

        XCTAssertEqual(ran, ["kept"])
        XCTAssertEqual(scheduler.pending, 0)
        cancelled.cancel()
    }

    func testEveryRepeatsAtItsIntervalUntilCancelled() {
        let scheduler = VirtualScheduler()
        let start = scheduler.now
        var ticks: [TimeInterval] = []
        let timer = scheduler.every(.seconds(2)) { ticks.append(scheduler.now.timeIntervalSince(start)) }

        scheduler.advance(by: .seconds(7))
        XCTAssertEqual(ticks, [2, 4, 6])

        timer.cancel()
        scheduler.advance(by: .seconds(10))
        XCTAssertEqual(ticks, [2, 4, 6])
        XCTAssertEqual(scheduler.pending, 0)
    }

    func testWorkCanCancelItsOwnTimer() {
        let scheduler = VirtualScheduler()
        var ticks = 0
        var timer: Scheduled?
        timer = scheduler.every(.seconds(1)) {
            ticks += 1
            if ticks == 2 { timer?.cancel() }
        }

        scheduler.advance(by: .seconds(10))

        XCTAssertEqual(ticks, 2)
    }

    func testSleepResumesWhenTheTimeIsAdvancedPastIt() async throws {
        let scheduler = VirtualScheduler()
        var woke = false
        let sleeper = Task {
            try await scheduler.sleep(for: .seconds(1))
            woke = true
        }
        await Task.yield()
        XCTAssertEqual(scheduler.pending, 1, "the sleep waits for the time")

        scheduler.advance(by: .milliseconds(500))
        await Task.yield()
        XCTAssertFalse(woke)

        scheduler.advance(by: .milliseconds(500))
        try await sleeper.value
        XCTAssertTrue(woke)
    }

    func testACancelledSleepThrowsAndLeavesNothingWaiting() async {
        let scheduler = VirtualScheduler()
        let sleeper = Task { try await scheduler.sleep(for: .seconds(60)) }
        await Task.yield()
        XCTAssertEqual(scheduler.pending, 1)

        sleeper.cancel()

        do {
            try await sleeper.value
            XCTFail("a cancelled sleep returned")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertEqual(scheduler.pending, 0)
    }

    func testASleepInACancelledTaskThrowsAtOnce() async {
        let scheduler = VirtualScheduler()
        let sleeper = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await scheduler.sleep(for: .seconds(60))
        }
        do {
            try await sleeper.value
            XCTFail("a sleep in a cancelled task returned")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertEqual(scheduler.pending, 0)
    }
}
