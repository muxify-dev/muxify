import AppKit
import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

final class SidebarFormatContextTests: XCTestCase {
    private func window(_ id: String = "@1", remote: Bool = false) -> TmuxWindow {
        .fixture(id: id, sessionName: "app-feature", index: 2, paneTitle: "Task", path: "/trees/feature/src", command: "sleep",
                 agent: "codex", isRemote: remote, topicID: "topic", sessionPath: "/trees/feature")
    }

    func testContextsKeepBranchAndDefaultSummaryAndIncludeHiddenPanes() throws {
        var record = TopicRecord(id: "topic", title: "Task", slug: "task")
        record.sessions = [.object(["repository_path": .string("/app"), "worktree_path": .string("/trees/feature")])]
        let window = window()
        let pane = TmuxPane(id: "%1", windowID: "@1", index: 3, isActive: true, title: "Agent task",
                            path: "/trees/feature/src", command: "sleep", agent: "codex", agentStatus: "working", unread: true)
        let agents = Agent.list(panes: [pane], windows: [window])
        let branches = TopicBranches(records: [record], paths: [window.sessionPath, pane.path].map(Folder.local)) {
            $0 == "/trees/feature/.git/HEAD" ? "ref: refs/heads/feature" : nil
        }
        let model = BoardModel(records: [record], windows: [window], config: Config(), selection: TopicSelection(),
                                agents: agents, panes: nil)
        let contexts = SidebarFormatContexts(model: model, windows: [window], panes: [pane], agents: agents,
                                             branches: branches, records: [record], sessionPaths: [], tabCounts: ["@1": 4])
        let topic = try XCTUnwrap(contexts.topics[.topic("topic")])
        XCTAssertEqual(SidebarFormats.defaults.text(for: .topic, in: topic, mode: .board).summary, "app-feature · 1 Window")
        XCTAssertEqual(try SidebarFormat("#{S:#{branch}}").expand(in: topic), "feature")
        XCTAssertEqual(try SidebarFormat("#{P:#{session_name}/#{window_index}/#{pane_index}/#{branch}/#{tab_count}}").expand(in: topic),
                       "app-feature/2/3/feature/4")
        XCTAssertEqual(try SidebarFormat("#{pane_count}/#{agent_count}/#{agents_working}/#{agents_unread}").expand(in: topic), "1/1/1/1")
    }

    func testADormantBoardSessionShowsTheSessionThatItRemembers() throws {
        let windows: [JSONValue] = [.object(["name": .string("shell")]), .object(["name": .string("logs")])]
        let dormant = BoardSession(id: "g1", order: 0, session: .object(["name": .string("notes"), "base_name": .string("notes"),
                                                                     "windows": .array(windows)]))
        let model = BoardModel(records: [], boardSessions: [dormant], windows: [], config: Config(), selection: TopicSelection())
        let contexts = SidebarFormatContexts(model: model, windows: [], panes: [], agents: [], branches: TopicBranches(), records: [],
                                             boardSessions: [dormant], sessionPaths: [], tabCounts: [:])
        let text = SidebarFormats.defaults.text(for: .session, in: try XCTUnwrap(contexts.dormantBoardSessions["g1"]), mode: .board)
        XCTAssertEqual(text.title, "notes")
        XCTAssertEqual(text.summary, "2 Windows")
    }

    func testAgentDefaultsKeepGroupTextAndHideItInScopedSections() throws {
        for hasTopic in [true, false] {
            var window = window()
            if !hasTopic { window.topicID = nil }
            let records = hasTopic ? [TopicRecord(id: "topic", title: "Task", slug: "task")] : []
            let pane = TmuxPane(id: "%1", windowID: window.id, title: "Agent task", command: "sleep",
                                agent: "codex", agentStatus: "working", unread: false)
            let agents = Agent.list(panes: [pane], windows: [window])
            for mode in [SidebarMode.board, .sessions] {
                for scope in [Config.Sidebar.AgentsScope.all, .active, .window] {
                    var config = Config()
                    config.sidebar.agentsScope = .init(scope)
                    let model = BoardModel(records: records, windows: [window], config: config,
                                            selection: TopicSelection(), location: WindowID(rawValue: window.id).map(Location.window), mode: mode, agents: agents)
                    let contexts = SidebarFormatContexts(model: model, windows: [window], panes: [pane], agents: agents,
                                                         branches: TopicBranches(), records: records, sessionPaths: [], tabCounts: [:])
                    let context = try XCTUnwrap(contexts.panes[pane.id])
                    let text = config.sidebar.formats.text(for: .agent, in: context, mode: mode)
                    XCTAssertEqual(text.title, "Agent task")
                    let group = mode == .sessions ? "app-feature" : (hasTopic ? "Task" : "No Topic")
                    XCTAssertEqual(text.summary, scope == .all ? group : "")
                    config.sidebar.formats.agent.title = .init(try SidebarFormat("#{window_name}"))
                    config.sidebar.formats.agent.summary = .init(try SidebarFormat("#{session_name} / #{topic_title}"))
                    let custom = config.sidebar.formats.text(for: .agent, in: context, mode: mode)
                    XCTAssertEqual(custom.title, "shell")
                    XCTAssertEqual(custom.summary, "app-feature / " + (hasTopic ? "Task" : ""))
                }
            }
        }
    }

    func testAgentFormatUsesItsOwnPaneWhileAnotherPaneIsActive() throws {
        let window = window()
        let panes = [
            TmuxPane(id: "%1", windowID: window.id, index: 0, isActive: false, title: "Agent task",
                     path: "/agent", command: "sleep", agent: "codex", agentStatus: "working", unread: false),
            TmuxPane(id: "%2", windowID: window.id, index: 1, isActive: true, title: "Other task",
                     path: "/other", command: "zsh", agent: "claude", agentStatus: "done", unread: false),
        ]
        let records = [TopicRecord(id: "topic", title: "Task", slug: "task")]
        let agents = Agent.list(panes: panes, windows: [window])
        var config = Config()
        config.sidebar.agentsScope = .init(.window)
        let model = BoardModel(records: records, windows: [window], config: config,
                                selection: TopicSelection(), location: WindowID(rawValue: window.id).map(Location.window), agents: agents)
        let contexts = SidebarFormatContexts(model: model, windows: [window], panes: panes, agents: agents,
                                             branches: TopicBranches(), records: records, sessionPaths: [], tabCounts: [:])
        var formats = SidebarFormats.defaults
        formats.agent.title = .init(try SidebarFormat("#{topic_title} / #{window_name}"))
        formats.agent.summary = .init(try SidebarFormat("#{pane_label} / #{pane_current_path} / #{agent_status}"))
        let text = formats.text(for: .agent, in: try XCTUnwrap(contexts.panes["%1"]), mode: .board)
        XCTAssertEqual(text.title, "Task / shell")
        XCTAssertEqual(text.summary, "Agent task / /agent / working")
        // The Agents header names the Window, not its active Pane, with the title of the Window's own format.
        guard case .window(let id, _) = model.agentsScope else { return XCTFail("the Window scope is \(model.agentsScope)") }
        XCTAssertEqual(id, window.id)
        formats.window.title = .init(try SidebarFormat("#{window_index}:#{window_name}"))
        XCTAssertEqual(formats.windowRow(in: try XCTUnwrap(contexts.windows[id]), mode: .board).text.title, "2:shell")
    }

    func testRemoteContextsDoNotExposeLocalBranches() throws {
        let window = window(remote: true)
        let branches = TopicBranches(paths: [window.sessionPath].map(Folder.local)) {
            $0 == window.sessionPath + "/.git/HEAD" ? "ref: refs/heads/local" : nil
        }
        XCTAssertEqual(branches[.local(window.sessionPath)], "local")
        let pane = TmuxPane(id: "%1", windowID: window.id, path: window.sessionPath, command: "sleep",
                            agent: "codex", agentStatus: "working", unread: false)
        let model = BoardModel(records: [], windows: [window], config: Config(), selection: TopicSelection())
        let contexts = SidebarFormatContexts(model: model, windows: [window], panes: [pane], agents: [], branches: branches,
                                             records: [], sessionPaths: [], tabCounts: [:], isOnThisMac: false, features: [.git])
        XCTAssertEqual(try SidebarFormat("#{branch}").expand(in: XCTUnwrap(contexts.sessions["$1"])), "")
        XCTAssertEqual(try SidebarFormat("#{branch}").expand(in: XCTUnwrap(contexts.panes["%1"])), "")
    }

    func testWindowAgentScopeWithNoSelectionShowsEveryAgent() {
        var config = Config()
        config.sidebar.agentsScope = .init(.window)
        let windows = [window(), window("@2")]
        let panes = [TmuxPane(id: "%1", windowID: "@1", command: "sleep", agent: "codex", agentStatus: "working", unread: false),
                     TmuxPane(id: "%2", windowID: "@2", command: "sleep", agent: "claude", agentStatus: "done", unread: false)]
        let agents = Agent.list(panes: panes, windows: windows)
        let model = BoardModel(records: [], windows: windows, config: config, selection: TopicSelection(), agents: agents)
        XCTAssertEqual(model.agentsScope, .everyAgent)
        XCTAssertEqual(Set(model.visibleAgents.map(\.paneID)), ["%1", "%2"])
    }

    func testTopicTagsGiveAnAgentTheTagsOfItsTopicInTheConfigsOrder() throws {
        let config = try Config.load(path: "/config") { _ in """
        topics:
          tags:
            work: {color: blue}
            personal: {}
        sidebar:
          agents_scope: all
          formats:
            agent:
              title: '#{topic_tags}'
        """ }.get()
        XCTAssertEqual(config.problems, [])
        var record = TopicRecord(id: "topic", title: "Task", slug: "task")
        record.tags = [try XCTUnwrap(Tag(name: "personal")), try XCTUnwrap(Tag(name: "work"))]
        let window = window()
        let pane = TmuxPane(id: "%1", windowID: window.id, title: "Agent task", command: "sleep", agent: "claude", agentStatus: "working", unread: false)
        let agents = Agent.list(panes: [pane], windows: [window])
        let model = BoardModel(records: [record], windows: [window], config: config, selection: TopicSelection(), agents: agents)
        let contexts = SidebarFormatContexts(model: model, windows: [window], panes: [pane], agents: agents, branches: TopicBranches(),
                                             records: [record], sessionPaths: [], tabCounts: [:], config: config)
        XCTAssertEqual(config.sidebar.formats.text(for: .agent, in: try XCTUnwrap(contexts.panes["%1"]), mode: .board).title, "#work #personal")
    }

    func testCustomAgentFormatsOfTheConfigFollowTheModeInAScopedSectionAndAnEmptySummaryShowsNone() throws {
        func load(_ text: String) throws -> Config {
            let config = try Config.load(path: "/config") { _ in text }.get()
            XCTAssertEqual(config.problems, [])
            return config
        }
        let perMode = try load("""
        sidebar:
          agents_scope: window
          formats:
            agent:
              title:
                board: '#{topic_title}'
                sessions: '#{window_name}'
              summary: '#{session_name} / #{agent_status}'
        """)
        let noSummary = try load("""
        sidebar:
          agents_scope: window
          formats:
            agent:
              title: '#{window_name}'
              summary: ''
        """)
        let window = window()
        let records = [TopicRecord(id: "topic", title: "Format Topic", slug: "format-topic")]
        let pane = TmuxPane(id: "%1", windowID: window.id, title: "Agent task", command: "sleep", agent: "claude", agentStatus: "working", unread: false)
        let agents = Agent.list(panes: [pane], windows: [window])
        func text(_ config: Config, _ mode: SidebarMode) throws -> SidebarFormats.Text {
            let model = BoardModel(records: records, windows: [window], config: config, selection: TopicSelection(),
                                    location: WindowID(rawValue: window.id).map(Location.window), mode: mode, agents: agents)
            let contexts = SidebarFormatContexts(model: model, windows: [window], panes: [pane], agents: agents, branches: TopicBranches(),
                                                 records: records, sessionPaths: [], tabCounts: [:], config: config)
            return config.sidebar.formats.text(for: .agent, in: try XCTUnwrap(contexts.panes["%1"]), mode: mode)
        }
        XCTAssertEqual(try text(perMode, .board), SidebarFormats.Text(title: "Format Topic", summary: "app-feature / working"))
        XCTAssertEqual(try text(perMode, .sessions), SidebarFormats.Text(title: "shell", summary: "app-feature / working"))
        XCTAssertEqual(try text(noSummary, .board), SidebarFormats.Text(title: "shell", summary: ""))
    }

    /// A store whose Config file the test writes, on a link with two Topics: the Session of `layout` has a Window of two
    /// Panes, which its card lists as Pane rows, and the Session of `other` has a Window of one Pane, a Window row.
    @MainActor private func layoutStore() throws -> (WorkspaceStore, write: (String) throws -> Void) {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-formats-\(UUID().uuidString).yaml").path
        try "".write(toFile: path, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }
        _ = NSApplication.shared
        let windows: [TmuxWindow] = [.fixture(id: "@1", sessionID: "$1", sessionName: "layout", index: 0, paneCount: 2, topicID: "layout",
                                              activePaneID: "%1"),
                                     .fixture(id: "@2", sessionID: "$2", sessionName: "other", index: 0, topicID: "other", activePaneID: "%3")]
        let panes = [TmuxPane(id: "%1", windowID: "@1", index: 0, isActive: true, path: "/work", command: "zsh", agent: "", agentStatus: "", unread: false),
                     TmuxPane(id: "%2", windowID: "@1", index: 1, isActive: false, path: "/work", command: "zsh", agent: "", agentStatus: "", unread: false),
                     TmuxPane(id: "%3", windowID: "@2", index: 0, isActive: true, path: "/work", command: "zsh", agent: "", agentStatus: "", unread: false)]
        let link = FakeEnvironmentLink()
        link.initial = [.topics(TopicContents(records: [TopicRecord(id: "layout", title: "layout"), TopicRecord(id: "other", title: "other")])),
                        .snapshot(TmuxSnapshot(windows: windows, clients: [], panes: panes, serverRunning: true, serverID: "test"))]
        let configStore = ConfigStore(path: path)
        let store = WorkspaceStore(configStore: configStore, defaults: isolatedDefaults(), visitStore: isolatedVisits()) { _ in link }
        store.startLinkForTesting()
        return (store, { text in
            try text.write(toFile: path, atomically: true, encoding: .utf8)
            configStore.reload()
        })
    }

    @MainActor func testAReloadedTopicSummaryReachesTheClosedCard() throws {
        let (store, write) = try layoutStore()
        try write("sidebar:\n  formats:\n    topic:\n      summary: 'Custom: #{window_count} Windows'\n")
        let row = try XCTUnwrap(store.board.rows.first { $0.id == .topic("layout") })
        XCTAssertEqual(store.cardText(row).summary, "Custom: 1 Windows")
    }

    @MainActor func testReloadedWindowAndPaneFormatsReachTheirRowsInEachMode() throws {
        let (store, write) = try layoutStore()
        try write("""
        sidebar:
          panes: true
          formats:
            window:
              title:
                board: 'Window Board #{window_index}'
                sessions: 'Window Sessions #{window_index}'
              summary: 'Window Summary'
            pane:
              title: 'Pane Format #{pane_index}'
              summary: 'Pane Summary'
        """)
        for (mode, title) in [(SidebarMode.board, "Window Board 0"), (.sessions, "Window Sessions 0")] {
            store.sidebarMode = mode
            let items = ["$1", "$2"].flatMap { store.board.sessionChildren[$0]?.items ?? [] }
            let window = try XCTUnwrap(items.lazy.compactMap { item -> SidebarRowState.Window? in
                guard case .window = item else { return nil }
                return store.sidebarRowState(item).window
            }.first, "no Window row in \(mode)")
            XCTAssertEqual(window.content.text, SidebarFormats.Text(title: title, summary: "Window Summary"), "\(mode)")
            let pane = try XCTUnwrap(items.lazy.compactMap { item -> SidebarRowState.Pane? in
                guard case .pane = item else { return nil }
                return store.sidebarRowState(item).pane
            }.first, "no Pane row in \(mode)")
            XCTAssertEqual(pane.formatted, SidebarFormats.Text(title: "Pane Format 0", summary: "Pane Summary"), "\(mode)")
        }
    }
}
