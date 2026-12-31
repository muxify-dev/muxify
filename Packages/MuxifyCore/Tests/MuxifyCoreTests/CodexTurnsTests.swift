import MuxifyTestSupport
import XCTest
@testable import MuxifyCore

final class CodexTurnsTests: XCTestCase {
    private let reported = Date(timeIntervalSince1970: 1_800_000_000)
    private var transcript = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        transcript = FileManager.default.temporaryDirectory.appendingPathComponent("rollout-\(UUID().uuidString).jsonl")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: transcript)
    }

    /// A record `seconds` after the report.
    private func record(_ type: String, _ seconds: Double, _ more: String = "") -> String {
        let at = reported.addingTimeInterval(seconds).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        return #"{"timestamp":"\#(at)","type":"event_msg","payload":{"type":"\#(type)"\#(more)}}"# + "\n"
    }

    /// The Pane with a report of `status`, after its Transcript has `records`.
    private func pane(_ status: String, reviews: Bool = false, reported: Date?, _ records: String) throws -> TmuxPane {
        try records.write(to: transcript, atomically: true, encoding: .utf8)
        var pane = TmuxPane(id: "%1", windowID: "@1", command: "codex", agent: "codex", agentStatus: status, unread: false,
                            agentConversation: "c-1")
        pane.agentTranscript = transcript.path
        pane.agentEvent = "PreToolUse"
        pane.agentReviews = reviews
        pane.agentReported = reported
        var snapshot = TmuxSnapshot(windows: [], clients: [], panes: [pane], serverRunning: true)
        CodexTurns.apply(to: &snapshot)
        return snapshot.panes[0]
    }

    func testATurnThatEndedAfterTheReportIsDone() throws {
        for (status, end) in [("working", "task_complete"), ("blocked", "turn_aborted")] {
            let shown = try pane(status, reviews: status == "working", reported: reported, record("task_started", -5) + record(end, 3))
            XCTAssertEqual(shown.agentStatus, "done", end)
            XCTAssertEqual(shown.agentEvent, end)
            XCTAssertFalse(shown.agentReviews)
        }
    }

    func testAnEndThatTheReportOrALaterTurnFollowsChangesNothing() throws {
        for (name, records) in [("an end before the report", record("task_complete", -3)),
                                ("a turn after the end", record("task_complete", 3) + record("task_started", 4)),
                                ("a message that names an end", record("agent_message", 3, #","message":"\"task_complete\"""#)),
                                ("a line that is not whole yet", String(record("task_complete", 3).dropLast(9)))] {
            let shown = try pane("working", reported: reported, records)
            XCTAssertEqual(shown.agentStatus, "working", name)
            XCTAssertEqual(shown.agentEvent, "PreToolUse", name)
        }
    }

    func testAReportWithNoTimeFromAnOlderExtensionStaysAsItIs() throws {
        XCTAssertEqual(try pane("working", reported: nil, record("task_complete", 3)).agentStatus, "working")
    }

    func testAnEndAfterALongTranscriptIsFound() throws {
        let long = record("agent_message", -1, #","message":"\#(String(repeating: "x", count: Int(CodexTurns.tailBytes)))""#)
        XCTAssertEqual(try pane("working", reported: reported, long + record("task_complete", 3)).agentStatus, "done")
    }

    func testAReviewIsInProgressUntilItsAnswerIsInTheTranscript() throws {
        let answer = #","guardian":{"id":"g-1"}"#
        XCTAssertTrue(try pane("working", reviews: true, reported: reported, record("raw_response_completed", -1, answer)).agentReviews)
        XCTAssertTrue(try pane("working", reviews: true, reported: reported, record("raw_response_completed", 1, #","guardian":null"#)).agentReviews)
        let shown = try pane("working", reviews: true, reported: reported, record("raw_response_completed", 1, answer))
        XCTAssertFalse(shown.agentReviews)
        XCTAssertEqual(shown.agentStatus, "working")
    }

    func testTheTimeOfAHookEventAloneIsNoChangeOfThePane() throws {
        XCTAssertEqual(try pane("working", reported: reported, ""), try pane("working", reported: reported.addingTimeInterval(9), ""))
    }
}
