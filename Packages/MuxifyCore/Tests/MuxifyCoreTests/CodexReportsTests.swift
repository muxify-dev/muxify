import XCTest
@testable import MuxifyCore

final class CodexReportsTests: XCTestCase {
    private let first = "01a13784-4701-7cc1-9e20-657cdcab1649"
    private let second = "01a13784-4701-7cc1-9e20-757cdcab1649"

    private func pane(_ id: String, conversation: String, command: String = "codex", agent: String = "", status: String = "") -> String {
        ["P", id, "@1", command, agent, status, "0", "", "0", "1", "/work", conversation, "/dev/ttys001"]
            .joined(separator: Tmux.separator)
    }

    private func report(_ id: String, status: String?, version: Int = 1, transcript: String? = nil) -> String {
        var json: [String: Any] = ["version": version, "conversation": id, "status": status as Any? ?? NSNull()]
        json["transcript"] = transcript
        return "D" + Tmux.separator + String(decoding: try! JSONSerialization.data(withJSONObject: json), as: UTF8.self)
    }

    func testDaemonReportsFollowEachPaneConversationInsteadOfReportOrder() {
        let snapshot = Tmux.parseSnapshot([
            pane("%1", conversation: String(first.prefix(29)) + "... ⠋ Working | first task"),
            pane("%2", conversation: "Action required | " + String(second.prefix(29)) + "... | second task"),
            report(second, status: "blocked"), report(first, status: "working"),
        ].joined(separator: "\n"))
        XCTAssertEqual(snapshot.panes.map(\.agent), ["codex", "codex"])
        XCTAssertEqual(snapshot.panes.map(\.agentStatus), ["working", "blocked"])
        XCTAssertEqual(snapshot.panes.map(\.agentConversation), [first, second])
        XCTAssertEqual(snapshot.panes.map(\.label), ["Working | first task", "Action required | second task"])
    }

    func testTitleCanArriveAfterReportAndMultiplePanesCanShowOneConversation() {
        let rows = [pane("%1", conversation: first + " | task"), pane("%2", conversation: first + " | task")]
        let snapshot = Tmux.parseSnapshot(([report(first, status: "done")] + rows).joined(separator: "\n"))
        XCTAssertEqual(snapshot.panes.map(\.agentStatus), ["done", "done"])
        XCTAssertEqual(snapshot.panes.map(\.agentConversation), [first, first])
    }

    func testNewCodexAndChangedConversationDoNotUseOldPaneOptions() {
        let snapshot = Tmux.parseSnapshot([
            pane("%1", conversation: "codex", agent: "codex", status: "blocked"),
            pane("%2", conversation: second, agent: "codex", status: "done"),
            report(first, status: "working"),
        ].joined(separator: "\n"))
        XCTAssertEqual(snapshot.panes.map(\.agent), ["codex", "codex"])
        XCTAssertEqual(snapshot.panes.map(\.agentStatus), ["", ""])
        XCTAssertEqual(snapshot.panes.map(\.agentConversation), ["", ""])
    }

    func testStaleTitleDoesNotIdentifyShellOrAnotherProgram() {
        let snapshot = Tmux.parseSnapshot([
            pane("%1", conversation: first, command: "zsh", agent: "codex", status: "done"),
            pane("%2", conversation: first, command: "vim", agent: "codex", status: "blocked"),
            report(first, status: "done"),
        ].joined(separator: "\n"))
        XCTAssertEqual(snapshot.panes.map(Agent.runs(in:)), [false, false])
    }

    func testAmbiguousTruncatedIdentifierDoesNotChooseAReport() {
        let collision = String(first.prefix(29)) + "0000000"
        let snapshot = Tmux.parseSnapshot([
            pane("%1", conversation: String(first.prefix(29)) + "... | task"),
            report(first, status: "working"), report(collision, status: "blocked"),
        ].joined(separator: "\n"))
        XCTAssertEqual(snapshot.panes[0].agentConversation, "")
        XCTAssertEqual(snapshot.panes[0].agentStatus, "")
    }

    func testUnsupportedAndInvalidReportsCannotSupplyIdentityOrStatus() {
        let snapshot = Tmux.parseSnapshot([
            pane("%1", conversation: first),
            report(first, status: "done", version: 2),
            report("../../" + first, status: "blocked"),
            "D" + Tmux.separator + "not JSON",
        ].joined(separator: "\n"))
        XCTAssertEqual(snapshot.panes[0].agentConversation, "")
        XCTAssertEqual(snapshot.panes[0].agentStatus, "")
    }

    func testReportTranscriptReachesItsPaneAndAReportWithoutOneStillJoins() {
        let path = "/elsewhere/rollout-2026-10-18T09-00-00-\(first).jsonl"
        let snapshot = Tmux.parseSnapshot([
            pane("%1", conversation: first + " | one"), pane("%2", conversation: second + " | two"),
            report(first, status: "working", transcript: path), report(second, status: "done"),
        ].joined(separator: "\n"))
        XCTAssertEqual(snapshot.panes.map(\.agentTranscript), [path, ""])
        XCTAssertEqual(snapshot.panes.map(\.agentStatus), ["working", "done"])
    }

    func testTheEventAndAReviewInProgressReachThePane() {
        let json = #"{"version":1,"conversation":"\#(first)","status":"working","event":"PermissionRequest","at":1800000000.5,"review":true}"#
        let shown = Tmux.parseSnapshot([pane("%1", conversation: first), "D" + Tmux.separator + json].joined(separator: "\n")).panes[0]
        XCTAssertEqual(shown.agentEvent, "PermissionRequest")
        XCTAssertTrue(shown.agentReviews)
        XCTAssertEqual(shown.agentReported, Date(timeIntervalSince1970: 1_800_000_000.5))
    }

    func testPaneOptionTranscriptIsRead() {
        let row = ["P", "%1", "@1", "claude", "claude", "done", "0", "c-1", "0", "1", "/work", "title", "/dev/ttys001", "/t/c-1.jsonl"]
            .joined(separator: Tmux.separator)
        XCTAssertEqual(Tmux.parseSnapshot(row).panes[0].agentTranscript, "/t/c-1.jsonl")
    }

    func testSessionEndKeepsIdentityWithoutInventingStatus() {
        let snapshot = Tmux.parseSnapshot([
            pane("%1", conversation: first), report(first, status: nil),
        ].joined(separator: "\n"))
        XCTAssertEqual(snapshot.panes[0].agentConversation, first)
        XCTAssertEqual(snapshot.panes[0].agentStatus, "")
        XCTAssertTrue(Agent.runs(in: snapshot.panes[0]))
    }

    func testFinalInventoryReadsOnlyReportsForItsLiveCodexPanes() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let directory = home.appendingPathComponent(".local/state/muxify/codex")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let long = "/" + String(repeating: "d", count: 600) + "/rollout-\(first).jsonl"
        for id in [first, second] {
            let json = report(id, status: "working", transcript: long).components(separatedBy: Tmux.separator)[1]
            try json.write(to: directory.appendingPathComponent(id + ".json"), atomically: true, encoding: .utf8)
        }
        let inventory = pane("%1", conversation: String(first.prefix(29)) + "... ⠋ Working")
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = home.path
        environment["TMUX"] = nil
        environment["TMUX_PANE"] = nil
        let output = try CommandRunner().run(CommandInvocation(executable: "/bin/sh", arguments: [
            "-c", "printf '%s\\n' \"$1\" | /bin/sh -c " + Tmux.shellQuote(Tmux.reportsForInventoryScript),
            "verify", inventory,
        ]), environment: environment)
        XCTAssertFalse(output.contains(second))
        let snapshot = Tmux.parseSnapshot(inventory + "\n" + output)
        XCTAssertEqual(snapshot.panes[0].agentConversation, first)
        XCTAssertEqual(snapshot.panes[0].agentStatus, "working")
        XCTAssertEqual(snapshot.panes[0].agentTranscript, long, "a report longer than 600 bytes is read whole")
    }
}
