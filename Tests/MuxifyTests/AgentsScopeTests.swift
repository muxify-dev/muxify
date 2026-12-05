import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

final class AgentsScopeTests: XCTestCase {
    private let alpha = TopicRecord(id: "a", title: "Alpha")
    private let beta = TopicRecord(id: "b", title: "Beta")

    private func window(_ id: String, session: String, topic: String?) -> TmuxWindow {
        .fixture(id: id, sessionID: session, sessionName: "name-" + session, name: "agent", paneTitle: "agent", path: "/work/app",
                 command: "sleep", agent: "codex", topicID: topic, sessionPath: "/work/app")
    }

    private func agent(_ id: String, in window: TmuxWindow, _ status: AgentStatus = .done, unread: Bool = false) -> Agent {
        Agent(paneID: id, kind: .codex, status: status, unread: unread, windowID: window.id,
              sessionID: window.sessionID, sessionName: window.sessionName, windowIndex: window.index, windowTitle: window.displayTitle, label: "Agent")
    }

    private func model(_ records: [TopicRecord], _ windows: [TmuxWindow], _ agents: [Agent], selected: String,
                       mode: SidebarMode = .board, scope: Config.Sidebar.AgentsScope = .active) -> BoardModel {
        var config = Config()
        config.sidebar.agentsScope = .init(scope)
        var selection = TopicSelection()
        selection.windowID = selected
        return BoardModel(records: records, windows: windows, config: config, selection: selection,
                        location: selection.windowLocation, mode: mode, agents: agents)
    }

    func testAnEmptyTopicPageScopesAgentsToItsTopic() {
        let inBeta = window("@1", session: "$1", topic: "b")
        var config = Config()
        config.sidebar.agentsScope = .init(.active)
        let model = BoardModel(records: [alpha, beta], windows: [inBeta], config: config,
                                selection: TopicSelection(), location: .emptyTopic(.topic("a")),
                                agents: [agent("%1", in: inBeta)])
        XCTAssertEqual(model.activeTopic, .topic("a"))
        XCTAssertEqual(model.agentsScope, .topic(.topic("a"), title: "Alpha"))
        XCTAssertTrue(model.visibleAgents.isEmpty)
    }

    func testTopicsModeListsOnlyTheAgentsOfTheActiveTopicOrNoTopic() {
        let inAlpha = window("@1", session: "$1", topic: "a")
        let inBeta = window("@2", session: "$2", topic: "b")
        let loose = window("@3", session: "$3", topic: nil)
        let windows = [inAlpha, inBeta, loose]
        let agents = [agent("%1", in: inAlpha), agent("%2", in: inBeta, .blocked, unread: true), agent("%3", in: loose)]

        let onAlpha = model([alpha, beta], windows, agents, selected: "@1")
        XCTAssertEqual(onAlpha.visibleAgents.map(\.paneID), ["%1"])
        XCTAssertEqual(onAlpha.agentsScope, .topic(.topic("a"), title: "Alpha"))
        XCTAssertEqual(onAlpha.agentGroups, [:], "the header names the Topic, so rows show the Agent only")
        XCTAssertEqual(onAlpha.rows.first { $0.id == .topic("b") }?.mark, .agent(.blocked))

        let onBeta = model([alpha, beta], windows, agents, selected: "@2")
        XCTAssertEqual(onBeta.visibleAgents.map(\.paneID), ["%2"])
        XCTAssertEqual(onBeta.agentsScope.name, "Beta")

        let onNoTopic = model([alpha, beta], windows, agents, selected: "@3")
        XCTAssertEqual(onNoTopic.visibleAgents.map(\.paneID), ["%3"])
        XCTAssertEqual(onNoTopic.agentsScope, .topic(.noTopic, title: "No Topic"))
    }

    func testAnUnknownTopicOptionScopesToNoTopic() {
        let orphan = window("@1", session: "$1", topic: "missing")
        let loose = window("@2", session: "$2", topic: nil)
        let blocked = agent("%2", in: loose, .blocked, unread: true)
        let scoped = model([alpha], [orphan, loose], [agent("%1", in: orphan), blocked], selected: "@1")
        XCTAssertEqual(scoped.visibleAgents.map(\.paneID), ["%2", "%1"])
        XCTAssertEqual(scoped.agentsScope.name, "No Topic")

        let elsewhere = window("@3", session: "$3", topic: "a")
        let onAlpha = model([alpha], [orphan, loose, elsewhere], [blocked], selected: "@3")
        XCTAssertEqual(onAlpha.visibleAgents, [])
        XCTAssertEqual(onAlpha.sessionMarks["$2"], .blocked)
    }

    func testOrderStaysNotificationsThenWorkingInsideTheScope() {
        let inAlpha = window("@1", session: "$1", topic: "a")
        let inBeta = window("@2", session: "$2", topic: "b")
        let agents = [agent("%1", in: inAlpha), agent("%2", in: inAlpha, .working), agent("%3", in: inAlpha, .failed, unread: true),
                      agent("%4", in: inBeta, .blocked, unread: true), agent("%5", in: inBeta, .working)]
        XCTAssertEqual(model([alpha, beta], [inAlpha, inBeta], agents, selected: "@1").visibleAgents.map(\.paneID), ["%3", "%2", "%1"])
    }

    func testSessionsModeListsOnlyTheAgentsOfTheSelectedWindowsSession() {
        let first = window("@1", session: "$1", topic: "a")
        let second = window("@2", session: "$1", topic: "a")
        let other = window("@3", session: "$2", topic: "a")
        let windows = [first, second, other]
        let agents = [agent("%1", in: first), agent("%2", in: second), agent("%3", in: other, .blocked, unread: true)]

        let onFirst = model([alpha], windows, agents, selected: "@1", mode: .sessions)
        XCTAssertEqual(onFirst.visibleAgents.map(\.paneID), ["%1", "%2"])
        XCTAssertEqual(onFirst.agentsScope, .session(id: "$1", name: "name-$1"))
        XCTAssertEqual(onFirst.sessionMarks, ["$2": .blocked])

        let onOther = model([alpha], windows, agents, selected: "@3", mode: .sessions)
        XCTAssertEqual(onOther.visibleAgents.map(\.paneID), ["%3"])
        XCTAssertEqual(onOther.agentsScope.name, "name-$2")
    }

    func testSessionsModeScopesBySessionWhenTheConfigTurnsTopicsOff() {
        let first = window("@1", session: "$1", topic: "a")
        let other = window("@2", session: "$2", topic: "a")
        var config = Config()
        config.sidebar.board = false
        var selection = TopicSelection()
        selection.windowID = "@1"
        let scoped = BoardModel(records: [alpha], windows: [first, other], config: config, selection: selection,
                        location: selection.windowLocation,
                                 mode: .board, agents: [agent("%1", in: first), agent("%2", in: other)])
        XCTAssertEqual(scoped.mode, .sessions)
        XCTAssertEqual(scoped.visibleAgents.map(\.paneID), ["%1"])
    }

    func testAllListsEveryAgentInBothModes() {
        let inAlpha = window("@1", session: "$1", topic: "a")
        let inBeta = window("@2", session: "$2", topic: "b")
        let loose = window("@3", session: "$3", topic: nil)
        let agents = [agent("%1", in: inAlpha), agent("%2", in: inBeta), agent("%3", in: loose)]
        for mode in [SidebarMode.board, .sessions] {
            let every = model([alpha, beta], [inAlpha, inBeta, loose], agents, selected: "@1", mode: mode, scope: .all)
            XCTAssertEqual(every.agentsScope, .everyAgent, "\(mode)")
            XCTAssertNil(every.agentsScope.name, "\(mode)")
            XCTAssertEqual(every.visibleAgents.map(\.paneID), ["%1", "%2", "%3"], "\(mode)")
            let groups = mode == .board ? ["%1": "Alpha", "%2": "Beta", "%3": "No Topic"] : ["%1": "name-$1", "%2": "name-$2", "%3": "name-$3"]
            XCTAssertEqual(every.agentGroups, groups, "\(mode)")
        }
    }

    /// `agents_scope: window` lists only the selected Window's Agents, in each mode, and the header names that Window.
    func testWindowScopeListsOnlyTheSelectedWindowsAgentsInBothModes() {
        let first = window("@1", session: "$1", topic: "a")
        let second = window("@2", session: "$1", topic: "a")
        let windows = [first, second]
        let agents = [agent("%1", in: first), agent("%2", in: second, .working)]
        for mode in [SidebarMode.board, .sessions] {
            let onFirst = model([alpha], windows, agents, selected: "@1", mode: mode, scope: .window)
            XCTAssertEqual(onFirst.visibleAgents.map(\.paneID), ["%1"], "\(mode)")
            XCTAssertEqual(onFirst.agentsScope, .window(id: "@1", title: first.displayTitle), "\(mode)")
            let onSecond = model([alpha], windows, agents, selected: "@2", mode: mode, scope: .window)
            XCTAssertEqual(onSecond.visibleAgents.map(\.paneID), ["%2"], "\(mode)")
            XCTAssertEqual(onSecond.agentsScope, .window(id: "@2", title: second.displayTitle), "\(mode)")
        }
    }
}
