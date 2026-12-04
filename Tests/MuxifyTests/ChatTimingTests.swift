import XCTest
import MuxifyCore

final class ChatTimingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 100_000)

    func testWorkingUsesTheRunningTurnOrTheLastUserEntryThatOpensOne() {
        let promptAt = now.addingTimeInterval(-120)
        let started = now.addingTimeInterval(-180)
        let entries = [
            ConversationEntry(entry: Entry(index: 0, at: promptAt, role: .user, text: "go", turn: 1)),
            ConversationEntry(entry: Entry(index: 1, at: now, role: .user, text: "summary", meta: .compactSummary, turn: 1)),
        ]
        let turns = [1: TurnSpan(turn: 1, started: started)]
        XCTAssertEqual(ChatTiming.statusSince(.working, entries: entries, markers: [], turns: turns), started)
        XCTAssertEqual(ChatTiming.statusSince(.working, entries: [], markers: [], turns: turns), started)
        XCTAssertEqual(ChatTiming.statusSince(.working, entries: entries, markers: [], turns: [:]), promptAt)
        XCTAssertNil(ChatTiming.statusSince(.working, entries: [], markers: [], turns: [:]))
    }

    func testTheOtherStatusesUseTheNewerOfTheLastEntryAndMarkerTimes() {
        let entryAt = now.addingTimeInterval(-1)
        let entries = [
            ConversationEntry(entry: Entry(index: 0, at: entryAt, role: .assistant, text: "done", turn: 1)),
            ConversationEntry(entry: Entry(index: 1, at: nil, role: .notice, text: "result", turn: 1)),
        ]
        let markers = [Marker(before: 1, kind: .aborted, at: now), Marker(before: 2, kind: .resumed)]
        for status in [AgentStatus.done, .failed, .blocked] {
            XCTAssertEqual(ChatTiming.statusSince(status, entries: entries, markers: markers, turns: [:]), now)
            XCTAssertEqual(ChatTiming.statusSince(status, entries: entries, markers: [Marker(before: 1, kind: .resumed)], turns: [:]), entryAt)
        }
    }

    func testClockOffsetAndSinceWords() {
        XCTAssertEqual(ChatTiming.clockOffset(hostNow: now.addingTimeInterval(-120), receivedAt: now), -120)
        XCTAssertEqual(ChatTiming.clockOffset(hostNow: now.addingTimeInterval(120), receivedAt: now), 120)
        XCTAssertEqual(ChatTiming.clockOffset(hostNow: nil, receivedAt: now), 0)
        let cases: [(TimeInterval, String)] = [
            (-60, "just now"), (59, "just now"), (60, "1 min ago"), (3599, "59 min ago"),
            (3600, "1 h ago"), (86_399, "23 h ago"), (86_400, "1 d ago"),
        ]
        for (elapsed, words) in cases {
            XCTAssertEqual(ChatTiming.since(now.addingTimeInterval(-elapsed), now: now), words)
        }
    }

    func testTurnLineUsesTheMeasuredDurationAndLocalEndTime() throws {
        let ended = Date(timeIntervalSince1970: (16 * 60 + 27) * 60)
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 7200))
        let done = TurnSpan(turn: 1, started: ended.addingTimeInterval(-40), ended: ended, durationMs: 32_328, end: .done)
        let failed = TurnSpan(turn: 2, started: ended.addingTimeInterval(-95), ended: ended, end: .failed)
        let aborted = TurnSpan(turn: 3, started: ended.addingTimeInterval(-3870), ended: ended, end: .aborted)
        XCTAssertEqual(ChatTiming.turnLine(done, timeZone: zone), "Worked 32 s · 18:27")
        XCTAssertEqual(ChatTiming.turnLine(failed, timeZone: zone), "Failed after 1 min · 18:27")
        XCTAssertEqual(ChatTiming.turnLine(aborted, timeZone: zone), "Stopped after 1 h 4 min · 18:27")
        XCTAssertNil(ChatTiming.turnLine(TurnSpan(turn: 4, started: ended), timeZone: zone))
    }
}
