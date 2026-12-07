import XCTest
@testable import MuxifyCore

final class AgentPhaseTests: XCTestCase {
    private let start = AgentStart(kind: .claude, since: 1_800_000_000)
    private let codexTitle = "Fix the build | 019e5a3c-1b2d-7c4e-8f10-2a3b4c5d6e7f"

    private func pane(command: String = "2.1.337", agent: String = "", conversation: String = "", title: String = "",
                      adapter: String = "", start: AgentStart? = nil) -> TmuxPane {
        var pane = TmuxPane(id: "%1", windowID: "@1", command: command, agent: agent, agentStatus: "", unread: false,
                            agentConversation: conversation, agentAdapter: adapter)
        pane.title = title
        pane.agentStart = start
        return pane
    }

    func testAPaneWithNoAgentAndNoStartHasNoPhase() {
        XCTAssertEqual(pane().agentPhase, .none)
        XCTAssertEqual(pane(command: "zsh", agent: "claude", conversation: "left-behind").agentPhase, .none,
                       "an Agent killed without cleaning up leaves its options in a shell Pane")
    }

    func testAStartIsStartingUntilTheExtensionReportsAConversation() {
        XCTAssertEqual(pane(start: start).agentPhase, .starting(start))
        XCTAssertEqual(pane(agent: "claude", start: start).agentPhase, .starting(start), "an Extension that reports no conversation yet")
        XCTAssertEqual(pane(command: "zsh", start: start).agentPhase, .starting(start), "typed, and the shell has not started it")
    }

    func testAConversationTheExtensionReportedIsRunningEvenWhileAStartLingers() {
        XCTAssertEqual(pane(agent: "claude", conversation: "abc").agentPhase, .running(.claude, conversation: "abc"))
        XCTAssertEqual(pane(agent: "claude", conversation: "abc", start: start).agentPhase, .running(.claude, conversation: "abc"))
        XCTAssertEqual(pane(agent: "pi", conversation: "abc").agentPhase, .running(.pi, conversation: "abc"))
    }

    func testACodexThatShowsItsIdInTheTitleIsRunningWithNoConversationYet() {
        let codexStart = AgentStart(kind: .codex, since: 1_800_000_000)
        XCTAssertEqual(pane(command: "codex", agent: "codex", title: codexTitle).agentPhase, .running(.codex, conversation: nil))
        XCTAssertEqual(pane(command: "codex", agent: "codex", title: codexTitle, start: codexStart).agentPhase, .running(.codex, conversation: nil))
        XCTAssertEqual(pane(command: "codex", agent: "codex", title: "codex", start: codexStart).agentPhase, .starting(codexStart),
                       "before the title names a conversation")
        XCTAssertEqual(pane(command: "2.1.337", agent: "claude", title: codexTitle).agentPhase, .none,
                       "only Codex puts its id in its title")
    }

    func testAnAgentThatIsNotBuiltInIsOfferedOnlyWithAChatAdapter() {
        let adapter = #"["my-adapter"]"#
        XCTAssertEqual(pane(agent: "my-agent", conversation: "abc").chatPhase, .none)
        XCTAssertEqual(pane(agent: "my-agent", conversation: "abc", adapter: adapter).chatPhase, .running(.named("my-agent"), conversation: "abc"))
        XCTAssertEqual(pane(agent: "claude", conversation: "abc").chatPhase, .running(.claude, conversation: "abc"))
        XCTAssertEqual(pane(start: start).chatPhase, .starting(start))
    }

    func testTheStartTravelsWithThePaneAndAnOlderHostsPaneHasNone() throws {
        var shown = pane(start: start)
        shown.agentStarting = "claude 1"
        let encoded = try JSONEncoder().encode(shown)
        let read = try JSONDecoder().decode(TmuxPane.self, from: encoded)
        XCTAssertEqual(read.agentPhase, .starting(start))
        XCTAssertEqual(read.agentStarting, "", "the option that Muxify typed stays on the Host")

        var older = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        older["agent_start"] = nil
        let fromOlder = try JSONDecoder().decode(TmuxPane.self, from: JSONSerialization.data(withJSONObject: older))
        XCTAssertEqual(fromOlder.agentPhase, .none)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(pane()), as: UTF8.self).contains("agent_start"), "a Pane with no start leaves the key out")
    }

    func testTheCommandLinesKeepTheStartOnTheWire() throws {
        let moment = Date(timeIntervalSince1970: 1_800_000_000)
        let shown = TmuxPane(id: "%1", windowID: "@1", command: "2.1.337", agent: "", agentStatus: "", unread: false, tty: "/dev/pts/4")
        let lines = PaneCommandLines().updating(for: TmuxSnapshot(windows: [], clients: [], panes: [shown], serverRunning: true), now: moment) {
            "  500   500   500 pts/4    claude\n"
        }
        let read = try JSONDecoder().decode(PaneCommandLines.self, from: JSONEncoder().encode(lines))
        XCTAssertEqual(read, lines)
        var snapshot = TmuxSnapshot(windows: [], clients: [], panes: [shown], serverRunning: true)
        read.apply(to: &snapshot, now: moment)
        XCTAssertEqual(snapshot.panes[0].agentPhase, .starting(AgentStart(kind: .claude, since: 1_800_000_000)))
    }
}
