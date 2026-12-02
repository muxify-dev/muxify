import XCTest
@testable import MuxifyCore

final class AgentKindTests: XCTestCase {
    func testTheBuiltInNamesKeepTheirKinds() {
        for kind in AgentKind.builtIn {
            XCTAssertEqual(AgentKind(rawValue: kind.rawValue), kind)
        }
        XCTAssertEqual(AgentKind(rawValue: "claude"), .claude)
    }

    func testAnyOtherValidNameIsANamedAgent() {
        XCTAssertEqual(AgentKind(rawValue: "membr"), .named("membr"))
        XCTAssertEqual(AgentKind(rawValue: "My_agent-2")?.displayName, "My_agent-2")
        XCTAssertEqual(AgentKind(rawValue: String(repeating: "a", count: 32)), .named(String(repeating: "a", count: 32)))
    }

    func testANameThatIsEmptyLongOrHasOtherCharactersIsNoAgent() {
        for name in ["", String(repeating: "a", count: 33), "has space", "dot.name", "slash/name", "ünï", "a;b"] {
            XCTAssertNil(AgentKind(rawValue: name), name)
        }
    }

    func testAKindEncodesAsItsName() throws {
        let data = try JSONEncoder().encode(["agent": AgentKind.named("membr"), "other": .claude])
        XCTAssertEqual(try JSONDecoder().decode([String: AgentKind].self, from: data), ["agent": .named("membr"), "other": .claude])
        XCTAssertThrowsError(try JSONDecoder().decode([String: AgentKind].self, from: Data(#"{"agent":"no way"}"#.utf8)))
    }

    func testAPaneWithANamedAgentRunsAnAgentUnlessItIsBackAtAShell() {
        func pane(command: String) -> TmuxPane {
            TmuxPane(id: "%1", windowID: "@1", command: command, agent: "membr", agentStatus: "", unread: false)
        }
        XCTAssertTrue(Agent.runs(in: pane(command: "node")))
        XCTAssertFalse(Agent.runs(in: pane(command: "zsh")))
    }
}
