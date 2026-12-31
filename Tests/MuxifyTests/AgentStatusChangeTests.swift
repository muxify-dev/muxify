import MuxifyCore
import XCTest
@testable import MuxifyCore

final class AgentStatusChangeTests: XCTestCase {
    private func pane(_ id: String, _ status: String, conversation: String = "c-1", event: String = "") -> TmuxPane {
        var pane = TmuxPane(id: id, windowID: "@1", command: "codex", agent: "codex", agentStatus: status, unread: false,
                            agentConversation: conversation)
        pane.agentEvent = event
        return pane
    }

    func testEachChangeNamesTheAgentItsConversationAndTheEvent() {
        let changes = AgentStatusChange.list(
            from: [pane("%1", "working"), pane("%2", "done"), pane("%3", "blocked", conversation: "")],
            to: [pane("%1", "blocked", event: "PermissionRequest"), pane("%2", "done", event: "Stop"), pane("%3", "", conversation: ""), pane("%4", "working")])
        XCTAssertEqual(changes.map(\.text), ["status: codex c-1 working → blocked (PermissionRequest)", "status: codex %3 blocked → none"])
    }
}
