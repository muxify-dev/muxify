import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// The JSON of every frame of the Host Server protocol is a contract (ADR 0086's change rule): these strings are
/// pinned, and every release's fixtures folder must still decode.
final class ProtocolWireTests: XCTestCase {
    private static let build = "muxify 1a2b3c4 1763100000"

    /// What a Host Server declared before `bench-line`, which `6-go-to` pins.
    private static let goToCapabilities = ["request", "snapshot", "topic-detail", "ranked-session-paths", "browser-tabs", "status-line", "board", "go-to"]

    private static let requestID = RequestID("3f2b8c1e-7a4d-4e9b-9c0a-5d6e7f8a9b0c")!

    /// The Conversation Feed (`conversation`), pinned in `8-conversation`. The phone copies these frames. A client that
    /// declared the capability subscribes to a Pane and gets a `head` and the Entries after `after`, one of them cut at 4 KiB
    /// and one that starts a sub-agent; a Marker comes before the Entry it names. A slash command, its output and two task notices follow as `command`, `command_output`
    /// and `notice` Entries. It subscribes to the sub-agent by its
    /// thread, from the Entry that it holds. A `/clear` gives a `head` with a new id, and Entries from 0. Older Entries and
    /// a whole Entry come as `conversation_entries`. A client that did not declare it is answered `unsupported`. An Agent
    /// with a Chat Adapter has `verbs` in its head; `say` answers the index of the Entry that its text made, or `unavailable`
    /// while the Adapter cannot run.
    private func conversationFrames() throws -> [Data] {
        let capabilities = Self.goToCapabilities + ["bench-line", "conversation"]
        let parent = "3b6a1f52-0c1d-4e8a-9d7e-5a2f4c8b1e90", cleared = "c41d90aa-62b7-4f0e-8a15-7e3d9b20f6c4", thread = "a7c3e9d2b14f"
        func at(_ time: String) -> Date { try! Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(time) }
        let failures = (1...90).map { "--- FAIL: TestParse/nested_\($0) (0.00s)\n    parser_test.go:88: got [1 2 3] → want [1 2 4]" }
        let output = "FAIL\tgithub.com/acme/parser\t0.412s\n" + failures.joined(separator: "\n") + "\n→ exit status 1\n"
        let cut = ConversationFeed.clip(Entry(index: 3, at: at("2026-11-28T09:14:09.402Z"), role: .toolResult, tool: "Bash", text: output,
                                              call: "toolu_01LT4HPbXaezhdjMAefxw5do", turn: 1), to: ConversationFeed.clipBytes)
        precondition(cut.clipped != nil, "the fixture's output is long enough to be cut")
        let started = ThreadRef(id: thread, kind: .claude, title: "Find callers of Parse")
        let entries = [
            ConversationEntry(entry: Entry(index: 0, at: at("2026-11-28T09:14:03.120Z"), role: .user, text: "Fix the failing test in parser_test.go", turn: 1)),
            ConversationEntry(entry: Entry(index: 1, at: at("2026-11-28T09:14:05.871Z"), role: .assistant, text: "I will run the test first.", turn: 1)),
            ConversationEntry(entry: Entry(index: 2, at: at("2026-11-28T09:14:06.033Z"), role: .toolCall, tool: "Bash",
                                           text: #"{"command":"go test ./parser/..."}"#, call: "toolu_01LT4HPbXaezhdjMAefxw5do", turn: 1)),
            cut,
            ConversationEntry(entry: Entry(index: 4, at: at("2026-11-28T09:14:12.560Z"), role: .toolCall, tool: "Agent",
                                           text: #"{"description":"Find callers of Parse","prompt":"List every caller of Parse"}"#,
                                           call: "toolu_01HGFknBnTTa2hkvQmqjTndF", threads: [started], turn: 1)),
        ]
        let aborted = Marker(before: 5, kind: .aborted)
        // What the harness wrote after the abort: a command opens turn 2, its output and the notices open none.
        let harness = [
            ConversationEntry(entry: Entry(index: 5, at: at("2026-11-28T09:20:01.002Z"), role: .command, text: "/cost", turn: 2)),
            ConversationEntry(entry: Entry(index: 6, at: at("2026-11-28T09:20:01.310Z"), role: .commandOutput, text: "Total cost: $0.42", turn: 2)),
            ConversationEntry(entry: Entry(index: 7, at: at("2026-11-28T09:20:09.775Z"), role: .notice, text: "Parse is called from 3 files.",
                                           notice: Entry.Notice(status: "completed", summary: #"Agent "Find callers of Parse" completed"#,
                                                                toolUses: 33, durationMs: 555586), turn: 2)),
            ConversationEntry(entry: Entry(index: 8, at: at("2026-11-28T09:20:11.040Z"), role: .notice, text: "",
                                           notice: Entry.Notice(summary: #"Background command "make verify" failed (exit code 2)"#), turn: 2)),
        ]
        let child = [
            ConversationEntry(entry: Entry(index: 0, at: at("2026-11-28T09:14:13.004Z"), role: .user, text: "List every caller of Parse", turn: 1)),
            ConversationEntry(entry: Entry(index: 1, at: at("2026-11-28T09:14:14.310Z"), role: .assistant, text: "Searching for callers.", turn: 1)),
            ConversationEntry(entry: Entry(index: 2, at: at("2026-11-28T09:14:15.777Z"), role: .assistant, text: "Parse is called from 3 files.", turn: 1)),
        ]
        let whole = ConversationEntry(entry: Entry(index: 3, at: at("2026-11-28T09:14:09.402Z"), role: .toolResult, tool: "Bash", text: output,
                                                   call: "toolu_01LT4HPbXaezhdjMAefxw5do", turn: 1))
        func item(_ id: Int, _ item: ConversationItem) throws -> Data { try ProtocolLine.item(id: id, item) }
        return [
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, minProtocol: 2, build: Self.build, capabilities: capabilities)),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, build: Self.build, capabilities: ["conversation"])),
            try ProtocolLine.request(id: 1, HostRequest.subscribe(.conversation(ConversationSubscription(.pane("%65"))))),
            try item(1, .head(ConversationHead(agent: .claude, id: parent, count: 5, status: .working))),
            try item(1, .entry(entries[0])), try item(1, .entry(entries[1])), try item(1, .entry(entries[2])), try item(1, .entry(entries[3])),
            try item(1, .entry(entries[4])),
            try item(1, .marker(aborted)),
            try item(1, .entry(harness[0])), try item(1, .entry(harness[1])), try item(1, .entry(harness[2])), try item(1, .entry(harness[3])),
            try ProtocolLine.request(id: 2, HostRequest.subscribe(.conversation(
                ConversationSubscription(.thread(id: thread, kind: .claude, parent: parent), after: 0, have: thread)))),
            try item(2, .head(ConversationHead(agent: .claude, id: thread, count: 3, status: nil))),
            try item(2, .entry(child[1])), try item(2, .entry(child[2])),
            try item(1, .head(ConversationHead(agent: .claude, id: cleared, count: 0, status: .working))),
            try item(1, .entry(ConversationEntry(entry: Entry(index: 0, at: at("2026-11-28T09:31:40.215Z"), role: .user, text: "Now rename Parse to Decode", turn: 1)))),
            try ProtocolLine.request(id: 3, HostRequest.conversationEntries(ConversationEntriesRequest(conversation: parent, .range(from: 0, to: 1)))),
            try ProtocolLine.ok(id: 3, ConversationEntries(entries: Array(entries[0...1]))),
            try ProtocolLine.request(id: 4, HostRequest.conversationEntries(ConversationEntriesRequest(conversation: parent, .whole(index: 3)))),
            try ProtocolLine.ok(id: 4, ConversationEntries(entries: [whole])),
            try ProtocolLine.request(id: 5, HostRequest.subscribe(.conversation(ConversationSubscription(.pane("%65"), after: 4, have: parent, watch: true)))),
            try ProtocolLine.error(id: 5, ProtocolError(.unsupported, "this client did not declare the capability conversation")),
            // A running sub-agent: the call that runs, then the same thread idle with one more tool done. No capability: a client
            // that does not know the item drops it. Since ADR 0131 only a client that did not declare `subagents` gets it.
            try item(1, .threadActivity(ThreadActivity(thread: "a1b2c3", tools: 12, now: Subagent.Now(tool: "Bash", summary: "make test")))),
            try item(1, .threadActivity(ThreadActivity(thread: "a1b2c3", tools: 13))),
            // An Agent that brings its own Chat Adapter (`membr`): its head lists the optional requests of the Adapter, `say`
            // gives it text, and a head with `adapter_failure` says why it cannot serve, and that a new process starts.
            try item(1, .head(ConversationHead(agent: .named("membr"), id: "m-1", count: 4, status: .working, verbs: [.answer, .say],
                                               adapterFailure: "The Adapter exited with status 1: boom", adapterRestarts: true))),
            try ProtocolLine.request(id: 6, HostRequest.say(ConversationSay(conversation: "m-1", text: "go on"))),
            try ProtocolLine.ok(id: 6, ConversationSaid(index: 4)),
            try ProtocolLine.request(id: 7, HostRequest.say(ConversationSay(conversation: "m-1", text: "and then"))),
            try ProtocolLine.error(id: 7, ProtocolError(.unavailable, "The Adapter exited with status 1: boom")),
        ]
    }

    private func turnSpanFrames() throws -> [Data] {
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let started = try format.parse("2026-12-03T18:27:20.289Z")
        let ended = try format.parse("2026-12-03T18:27:52.572Z")
        let now = try format.parse("2026-12-03T18:27:52.634Z")
        let running = TurnSpan(turn: 1, started: started)
        let finished = TurnSpan(turn: 1, started: started, ended: ended, durationMs: 32328, end: .done)
        let entry = ConversationEntry(entry: Entry(index: 0, at: started, role: .user, text: "Run the tests", turn: 1))
        let head = ConversationHead(agent: .claude, id: "timed", count: 1, status: .working, now: now)
        let range = ConversationEntriesRequest(conversation: "timed", .range(from: 0, to: 0))
        return [
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, minProtocol: 2, build: Self.build, capabilities: Array(HostProtocol.capabilities.prefix(13)))),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, build: Self.build, capabilities: ["conversation", "turn-spans"])),
            try ProtocolLine.request(id: 1, HostRequest.subscribe(.conversation(ConversationSubscription(.pane("%1"))))),
            try ProtocolLine.item(id: 1, ConversationItem.head(head)),
            try ProtocolLine.item(id: 1, ConversationItem.turn(running)),
            try ProtocolLine.item(id: 1, ConversationItem.entry(entry)),
            try ProtocolLine.item(id: 1, ConversationItem.turn(finished)),
            try ProtocolLine.item(id: 1, ConversationItem.marker(Marker(before: 1, kind: .compacted, at: now))),
            try ProtocolLine.request(id: 2, HostRequest.conversationEntries(range)),
            try ProtocolLine.ok(id: 2, ConversationEntries(entries: [entry], turns: [finished])),
        ]
    }

    private static let topicWindowsCapabilities = goToCapabilities + ["bench-line", "conversation", "approvals", "git-parts", "turn-spans",
                                                                      "topic-windows"]

    /// The `directory` of `new_window` (ADR 0128), pinned in `13-topic-windows`: it needs `topic-windows`. A client that
    /// declared it gets the Window; one that did not is answered `unsupported`, and the Window does not open.
    private func topicWindowsFrames() throws -> [Data] {
        let request = HostRequest.environment(EnvironmentRequest(.newWindow(command: nil, directory: "/work/client"), target: .topic(.id("fix"))))
        return [
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, minProtocol: 2, build: Self.build, capabilities: Self.topicWindowsCapabilities)),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, build: Self.build, capabilities: ["topic-windows"])),
            try ProtocolLine.request(id: 1, request),
            try ProtocolLine.error(id: 1, ProtocolError(.unsupported, "this client did not declare the capability topic-windows")),
        ]
    }

    func testANewWindowsDirectoryNeedsTheTopicWindowsCapability() throws {
        let request = HostRequest.environment(EnvironmentRequest(.newWindow(command: nil, directory: "/work/client"), target: .topic(.id("fix"))))
        XCTAssertEqual(request.capabilities, [.topicWindows])
        XCTAssertEqual(HostRequest.environment(EnvironmentRequest(.newWindow(command: nil), target: .topic(.id("fix")))).capabilities, [],
                       "a new_window with no directory is protocol 1's base")
        let withID = HostRequest.environment(EnvironmentRequest(.newWindow(command: nil, directory: "/work/client"), request: Self.requestID))
        XCTAssertEqual(withID.capabilities, [.request, .topicWindows])
        XCTAssertTrue(HostProtocol.macCapabilities.contains("topic-windows"))
    }

    /// The Browser Tabs of each Window in the `snapshot` and `topic` items, pinned in `12-browser-tabs-in-push`. They are
    /// an optional key, with no capability: a Window with no Tabs has an empty list, and the queued opens are applied.
    private func browserTabsPushFrames() throws -> [Data] {
        let titles = ["https://github.com/": "GitHub"]
        let tabs = { (window: TmuxWindow) in
            window.storedBrowser.agentTabs(opening: window.openRequests).map { TabSummary(url: $0.url, title: titles[$0.url] ?? "", active: $0.active) }
        }
        let browsing = TmuxWindow.fixture(id: "@1", sessionID: "$1", sessionName: "work", sessionActivity: 1763100000,
                                          storedBrowser: StoredBrowser(tabURLs: ["https://github.com/", "about:blank"], activeTab: 1),
                                          openRequests: ["example.com"], topicID: "t1")
        let plain = TmuxWindow.fixture(id: "@2", sessionID: "$1", sessionName: "work", index: 1, name: "logs", isActive: false,
                                       sessionActivity: 1763100000, topicID: "t1")
        let tmux = TmuxSnapshot(windows: [browsing, plain], clients: [], panes: [], serverRunning: true)
        var record = TopicRecord(id: "t1", title: "Ship")
        record.order = 1
        let config = Config()
        let detail = TopicDetail(record: record, label: "Ship", snapshot: tmux, sessionPaths: [], topics: config.topics,
                                 notifications: config.notifications, branches: TopicBranches(records: [record]) { _ in nil }, tabs: tabs)
        return [
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, minProtocol: 2, build: Self.build, capabilities: Array(HostProtocol.capabilities.prefix(13)))),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, build: Self.build, capabilities: ["snapshot", "topic-detail", "board", "bench-line"])),
            try ProtocolLine.request(id: 1, HostRequest.subscribe(.snapshot)),
            try ProtocolLine.item(id: 1, EnvironmentShown(contents: TopicContents(records: [record]), tmux: tmux, config: config, tabs: tabs)),
            try ProtocolLine.request(id: 2, HostRequest.subscribe(.topic(TopicSubscription(id: "t1")))),
            try ProtocolLine.item(id: 2, EnvironmentResponse.topic(detail)),
        ]
    }

    func testAWindowsBrowserTabsAreAnOptionalKeyThatAnOlderHostLeavesOut() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let older = #"{"active":true,"id":"@1","index":0,"mark":null,"name":"shell"}"#
        var window = try JSONDecoder().decode(EnvironmentSnapshot.Window.self, from: Data(older.utf8))
        XCTAssertNil(window.browserTabs, "no key: the Host does not push Tabs")
        XCTAssertEqual(String(decoding: try encoder.encode(window), as: UTF8.self), older)
        window.browserTabs = []
        XCTAssertEqual(String(decoding: try encoder.encode(window), as: UTF8.self),
                       #"{"active":true,"browser_tabs":[],"id":"@1","index":0,"mark":null,"name":"shell"}"#)
        window.browserTabs = [TabSummary(url: "https://github.com/", title: "GitHub", active: true)]
        XCTAssertEqual(try JSONDecoder().decode(EnvironmentSnapshot.Window.self, from: encoder.encode(window)), window)
        XCTAssertEqual(String(decoding: try encoder.encode(window.browserTabs), as: UTF8.self),
                       #"[{"active":true,"title":"GitHub","url":"https://github.com/"}]"#)

        let topicWindow = TopicDetail.Window(id: "@1", index: 0, name: "shell", active: true, mark: nil, panes: [], browserTabs: [])
        let encoded = String(decoding: try encoder.encode(topicWindow), as: UTF8.self)
        XCTAssertTrue(encoded.contains(#""browser_tabs":[]"#), encoded)
        let fromOlder = try JSONDecoder().decode(TopicDetail.Window.self, from: Data(encoded.replacingOccurrences(of: #","browser_tabs":[]"#, with: "").utf8))
        XCTAssertNil(fromOlder.browserTabs)
    }

    /// The Agents of each Window in the `snapshot` item, and the `starting` key of a Conversation head, pinned in
    /// `15-agent-phase` (ADR 0129). Both are optional keys with no capability: a client that does not know them reads the
    /// frames as before.
    private func agentPhaseFrames() throws -> [Data] {
        var starting = TmuxPane(id: "%2", windowID: "@1", command: "2.1.337", agent: "", agentStatus: "", unread: false)
        starting.agentStart = AgentStart(kind: .claude, since: 1763100000)
        let running = TmuxPane(id: "%3", windowID: "@1", command: "codex", agent: "codex", agentStatus: "working", unread: false,
                               agentConversation: "019e5a3c-1b2d-7c4e-8f10-2a3b4c5d6e7f")
        let window = TmuxWindow.fixture(id: "@1", sessionID: "$1", sessionName: "work", sessionActivity: 1763100000)
        let tmux = TmuxSnapshot(windows: [window], clients: [], panes: [starting, running], serverRunning: true)
        return [
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, minProtocol: 2, build: Self.build,
                                                 capabilities: Self.topicWindowsCapabilities + ["new-session-path", "agent-phase"])),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, build: Self.build, capabilities: ["snapshot", "conversation", "agent-phase"])),
            try ProtocolLine.request(id: 1, HostRequest.subscribe(.snapshot)),
            try ProtocolLine.item(id: 1, EnvironmentShown(contents: TopicContents(records: []), tmux: tmux, config: Config(), listsAgents: true)),
            try ProtocolLine.request(id: 2, HostRequest.subscribe(.conversation(ConversationSubscription(.pane("%2"))))),
            try ProtocolLine.item(id: 2, ConversationItem.head(ConversationHead(agent: .claude, id: nil, count: 0, status: nil, starting: true))),
            try ProtocolLine.item(id: 2, ConversationItem.head(ConversationHead(agent: .claude, id: "3b6a1f52-0c1d-4e8a-9d7e-5a2f4c8b1e90", count: 0,
                                                                                  status: .working))),
        ]
    }

    /// The `subagents` item of a Pane's Conversation Feed (`subagents`, ADR 0131), pinned in `16-subagents`: the whole list
    /// on open, then the whole list again when a value in it changed. Here the nested sub-agent ended and its parent woke up
    /// again. `parent` is absent for a sub-agent of the Pane's Agent, `now` when it uses no tool or does not run.
    private func subagentsFrames() throws -> [Data] {
        let conversation = "3b6a1f52-0c1d-4e8a-9d7e-5a2f4c8b1e90"
        let explore = Subagent(thread: "a7c3e9d2b14f", title: "Find callers of Parse", name: "Explore", running: true, tools: 4,
                               now: .init(tool: "Bash", summary: "rg -n Parse"))
        let nested = Subagent(thread: "b19e04c2d77a", parent: "a7c3e9d2b14f", title: "Read the parser tests", name: "general-purpose",
                              running: true, tools: 1)
        let woken = Subagent(thread: "a7c3e9d2b14f", title: "Find callers of Parse", name: "Explore", running: true, tools: 6)
        let ended = Subagent(thread: "b19e04c2d77a", parent: "a7c3e9d2b14f", title: "Read the parser tests", name: "general-purpose",
                             running: false, tools: 3)
        return [
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, minProtocol: 2, build: Self.build,
                                                 capabilities: Self.topicWindowsCapabilities + ["new-session-path", "agent-phase", "subagents"])),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, build: Self.build, capabilities: ["conversation", "subagents"])),
            try ProtocolLine.request(id: 1, HostRequest.subscribe(.conversation(ConversationSubscription(.pane("%2"))))),
            try ProtocolLine.item(id: 1, ConversationItem.head(ConversationHead(agent: .claude, id: conversation, count: 0, status: .working))),
            try ProtocolLine.item(id: 1, ConversationItem.subagents([explore, nested])),
            try ProtocolLine.item(id: 1, ConversationItem.subagents([woken, ended])),
        ]
    }

    /// The `tasks` item of a Pane's Conversation Feed (`tasks`, ADR 0137), pinned in `17-tasks`: the whole list on open, then
    /// the whole list again when it changed. Here the Pane's own shell ended. `owner` is absent for a task of the Pane's Agent.
    private func tasksFrames() throws -> [Data] {
        let conversation = "3b6a1f52-0c1d-4e8a-9d7e-5a2f4c8b1e90"
        let shell = BackgroundTask(id: "bsh1", kind: .shell, title: "make test")
        let monitor = BackgroundTask(id: "mon1", owner: "a7c3e9d2b14f", kind: .monitor, title: "Watch the build log")
        return [
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, minProtocol: 2, build: Self.build,
                                                 capabilities: Self.topicWindowsCapabilities + ["new-session-path", "agent-phase", "subagents", "tasks"])),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, build: Self.build, capabilities: ["conversation", "tasks"])),
            try ProtocolLine.request(id: 1, HostRequest.subscribe(.conversation(ConversationSubscription(.pane("%2"))))),
            try ProtocolLine.item(id: 1, ConversationItem.head(ConversationHead(agent: .claude, id: conversation, count: 0, status: .working))),
            try ProtocolLine.item(id: 1, ConversationItem.tasks([shell, monitor])),
            try ProtocolLine.item(id: 1, ConversationItem.tasks([monitor])),
        ]
    }

    /// `make_session_path` (`new-session-path`), pinned in `14-new-session-path`: the Host makes the folder and answers
    /// it as it spells it; a second make of the same folder, now not empty, is refused `failed` with the refusal's words.
    private func newSessionPathFrames() throws -> [Data] {
        let capabilities = Self.topicWindowsCapabilities + ["new-session-path"]
        let make = HostRequest.makeSessionPath(MakeSessionPath(path: "/home/u/Dev/work/slots-proto",
                                                               roots: [SessionPathRoot(path: "~/Dev/*/*", depth: 0, displayDepth: 1),
                                                                       SessionPathRoot(path: "~/vaults/*", depth: 0, displayDepth: 2)]))
        return [
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, minProtocol: 2, build: Self.build, capabilities: capabilities)),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, build: Self.build, capabilities: ["new-session-path"])),
            try ProtocolLine.request(id: 1, make),
            try ProtocolLine.ok(id: 1, MadeSessionPath(path: "/home/u/Dev/work/slots-proto")),
            try ProtocolLine.request(id: 2, make),
            try ProtocolLine.error(id: 2, ProtocolError(.failed, "/home/u/Dev/work/slots-proto exists and is not empty.")),
        ]
    }

    /// The Approvals (`approvals`), pinned in `9-approvals`. The phone copies these frames. A Chat View subscribes with
    /// `watch`; the head lists the open Approval, and its `approval` item comes with its call. The first `answer` wins and
    /// closes it `by: chat`; a later one is refused `answered`, a refusal that is an answer, not a failure. A client that did
    /// not declare it is answered `unsupported` for `answer`. Then a question, answered with picks and no option, a
    /// plan, answered with "Change the plan…" and its text, and two questions, answered with picks and typed answers. Then a
    /// Codex Pane: its command Approval holds a blocked terminal and is allowed, and its question is read-only, answered in
    /// the terminal, and closed `by: terminal` when its result comes.
    private func approvalFrames() throws -> [Data] {
        let capabilities = Self.goToCapabilities + ["bench-line", "conversation", "approvals"]
        let conversation = "3b6a1f52-0c1d-4e8a-9d7e-5a2f4c8b1e90", id = "0a1b2c3d"
        func at(_ time: String) -> Date { try! Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(time) }
        let entries = [
            ConversationEntry(entry: Entry(index: 0, at: at("2026-11-29T09:14:03.120Z"), role: .user, text: "Make the file x", turn: 1)),
            ConversationEntry(entry: Entry(index: 1, at: at("2026-11-29T09:14:06.033Z"), role: .toolCall, tool: "Bash",
                                           text: #"{"command":"touch x","description":"Make the file x"}"#, call: "toolu_01Ah7Qm2", turn: 1)),
        ]
        let payload = JSONValue.object([
            "session_id": .string(conversation), "hook_event_name": .string("PermissionRequest"), "tool_name": .string("Bash"),
            "tool_input": .object(["command": .string("touch x"), "description": .string("Make the file x")]),
            "permission_suggestions": .array([.object(["type": .string("addRules"), "behavior": .string("allow"),
                                                        "destination": .string("localSettings"),
                                                        "rules": .array([.object(["toolName": .string("Bash"), "ruleContent": .string("touch:*")])])])]),
        ])
        let approval = try XCTUnwrap(ClaudeApprovals.approval(id: id, payload: payload, entries: entries.map(\.entry)))
        precondition(approval.call == "toolu_01Ah7Qm2", "the fixture's call is found in the tail")
        let question = try XCTUnwrap(ClaudeApprovals.approval(id: "1b2c3d4e", payload: ClaudeApprovalsTests.questionPayload(), entries: []))
        let questions = try XCTUnwrap(ClaudeApprovals.approval(id: "3d4e5f6a", payload: ClaudeApprovalsTests.questionPayload(several: true),
                                                               entries: []))
        let plan = try XCTUnwrap(ClaudeApprovals.approval(id: "2c3d4e5f", payload: ClaudeApprovalsTests.planPayload(plan: "# Plan\n\n1. Make the file x"),
                                                          entries: []))
        func item(_ id: Int, _ item: ConversationItem) throws -> Data { try ProtocolLine.item(id: id, item) }
        return [
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, minProtocol: 2, build: Self.build, capabilities: capabilities)),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, build: Self.build, capabilities: ["conversation", "approvals"])),
            try ProtocolLine.request(id: 1, HostRequest.subscribe(.conversation(ConversationSubscription(.pane("%65"), watch: true)))),
            try item(1, .head(ConversationHead(agent: .claude, id: conversation, count: 2, status: .blocked, approvals: [id]))),
            try item(1, .entry(entries[0])), try item(1, .entry(entries[1])),
            try item(1, .approval(approval)),
            try ProtocolLine.request(id: 2, HostRequest.answer(ApprovalAnswer(request: Self.requestID, approval: id, option: "allow"))),
            try ProtocolLine.ok(id: 2, ApprovalAnswerResult.won),
            try item(1, .approvalClosed(ApprovalClosed(id: id, by: .chat))),
            try item(1, .head(ConversationHead(agent: .claude, id: conversation, count: 2, status: .working))),
            try ProtocolLine.request(id: 3, HostRequest.answer(ApprovalAnswer(request: RequestID("9c1d2e3f-4a5b-4c6d-8e7f-0a1b2c3d4e5f")!,
                                                                              approval: id, option: "deny", text: "Use mktemp"))),
            try ProtocolLine.ok(id: 3, ApprovalAnswerResult(refusal: .answered)),
            try ProtocolLine.request(id: 4, HostRequest.answer(ApprovalAnswer(request: nil, approval: id, option: "allow"))),
            try ProtocolLine.error(id: 4, ProtocolError(.unsupported, "this client did not declare the capability approvals")),
            try item(1, .head(ConversationHead(agent: .claude, id: conversation, count: 2, status: .blocked, approvals: [question.id]))),
            try item(1, .approval(question)),
            try ProtocolLine.request(id: 5, HostRequest.answer(ApprovalAnswer(request: RequestID("5e6f7a8b-9c0d-4e1f-8a2b-3c4d5e6f7a8b")!,
                                                                              approval: question.id, option: nil, answers: ["0": ["1"]]))),
            try ProtocolLine.ok(id: 5, ApprovalAnswerResult.won),
            try item(1, .approvalClosed(ApprovalClosed(id: question.id, by: .chat))),
            try item(1, .head(ConversationHead(agent: .claude, id: conversation, count: 2, status: .blocked, approvals: [plan.id]))),
            try item(1, .approval(plan)),
            try ProtocolLine.request(id: 6, HostRequest.answer(ApprovalAnswer(request: RequestID("6f7a8b9c-0d1e-4f2a-8b3c-4d5e6f7a8b9c")!,
                                                                              approval: plan.id, option: "change", text: "add tests"))),
            try ProtocolLine.ok(id: 6, ApprovalAnswerResult.won),
            try item(1, .approvalClosed(ApprovalClosed(id: plan.id, by: .chat))),
            try item(1, .head(ConversationHead(agent: .claude, id: conversation, count: 2, status: .working))),
            try item(1, .head(ConversationHead(agent: .claude, id: conversation, count: 2, status: .blocked, approvals: [questions.id]))),
            try item(1, .approval(questions)),
            try ProtocolLine.request(id: 7, HostRequest.answer(ApprovalAnswer(request: RequestID("7a8b9c0d-1e2f-4a3b-8c4d-5e6f7a8b9c0d")!,
                                                                              approval: questions.id, option: nil, answers: ["1": ["0", "2"]],
                                                                              other: ["0": "Purple, dark", "1": "Kiwi, gold"]))),
            try ProtocolLine.ok(id: 7, ApprovalAnswerResult.won),
            try item(1, .approvalClosed(ApprovalClosed(id: questions.id, by: .chat))),
            try item(1, .head(ConversationHead(agent: .claude, id: conversation, count: 2, status: .working))),
        ] + (try codexApprovalFrames())
    }

    /// The Git View's reads in parts (`git-parts`), pinned in `10-git-parts`. A client that declared it reads a folder's
    /// Changes part with `changes`: the Worktree's root, HEAD, the merge in progress with its message, and the changed files
    /// with their line counts, one of them in conflict, one renamed, and one untracked, whose lines it does not count. A
    /// folder in no repository ends `failed` with the Git View's message, as `status` does, and a client that did not
    /// declare it is answered `unsupported`. The other parts: `branches`, with an upstream ahead, a gone one, another
    /// Worktree's branch and the toolbar's comparison; `history`, HEAD's commits with which are unpushed and unmerged, and
    /// their graph; and `stashes`. Then the later reads: `untracked`, the untracked file's lines, and `divergence`, each
    /// branch ahead of and behind HEAD. Last, the `repository` subscription's optional `changed_in`, which needs no
    /// capability: a change only in the working tree, one in a git directory, and one that does not say, as a Host Server's.
    private func gitPartsFrames() throws -> [Data] {
        let capabilities = Self.goToCapabilities + ["bench-line", "conversation", "approvals", "git-parts"]
        let changes = GitChangesPart(
            root: "/home/me/app", repositoryName: "app", repositoryFolder: "/home/me/app", commonDirectory: "/home/me/app/.git",
            head: "main", upstream: "origin/main", ahead: 1,
            changes: [GitChange(index: "U", worktree: "U", path: "Sources/App.swift"),
                      GitChange(index: "M", worktree: " ", path: "README.md", additions: 3, deletions: 1),
                      GitChange(index: "R", worktree: " ", path: "Sources/New.swift", originalPath: "Sources/Old.swift", additions: 0, deletions: 0),
                      GitChange(index: "?", worktree: "?", path: "notes.txt", deletions: 0)],
            operation: .merge(["9f8e7d6c5b4a39281706f5e4d3c2b1a098765432"]), mergeMessage: "Merge branch 'feature'")
        let date = Date(timeIntervalSince1970: 1_763_100_000)
        let branches = GitBranchesPart(
            branches: [GitBranch(name: "main", sha: "1a2b3c4d5e6f708192a3b4c5d6e7f8091a2b3c4d", isHead: true, upstream: "origin/main",
                                 track: "ahead 1", date: date, worktreePath: "/home/me/app"),
                       GitBranch(name: "feature", sha: "9f8e7d6c5b4a39281706f5e4d3c2b1a098765432", isHead: false, upstream: "origin/feature",
                                 track: "gone", date: date, worktreePath: "/home/me/app-feature")],
            remoteBranches: ["origin/main"], previousBranch: "feature", mainBranch: "main",
            comparison: GitComparison(base: "origin/main", ahead: 1, behind: 0))
        let commits = [GitCommit(sha: "1a2b3c4d5e6f708192a3b4c5d6e7f8091a2b3c4d", author: "Me", date: date, tags: [], refs: ["main"],
                                 parents: ["0f1e2d3c4b5a69788796a5b4c3d2e1f00f1e2d3c"], subject: "Not pushed", status: .unpushed),
                       GitCommit(sha: "0f1e2d3c4b5a69788796a5b4c3d2e1f00f1e2d3c", author: "Me", date: date, tags: ["v1"],
                                 remotes: ["origin/main"], subject: "First")]
        let history = GitLog(commits: commits, graph: GitGraphRow.layout(commits))
        let stashes = GitStashesPart(stashes: [GitStash(ref: "stash@{0}", sha: "7e6d5c4b3a291807f6e5d4c3b2a1908f7e6d5c4b", date: date,
                                                        message: "On main: wip")])
        let untracked = GitUntrackedLines(lines: ["notes.txt": 12])
        let divergence = GitDivergence(branches: ["main": GitDivergence.Counts(ahead: 0, behind: 0),
                                                  "feature": GitDivergence.Counts(ahead: 2, behind: 1)])
        return [
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, minProtocol: 2, build: Self.build, capabilities: capabilities)),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, build: Self.build, capabilities: ["git-parts"])),
            try ProtocolLine.request(id: 1, HostRequest.git(.changes(folder: "/home/me/app/Sources"))),
            try ProtocolLine.ok(id: 1, changes),
            try ProtocolLine.request(id: 2, HostRequest.git(.changes(folder: "/home/me"))),
            ProtocolLine.error(id: 2, ProtocolError(.failed, "Not a git repository: /home/me")),
            try ProtocolLine.request(id: 3, HostRequest.git(.changes(folder: "/home/me/app"))),
            ProtocolLine.error(id: 3, ProtocolError(.unsupported, "this client did not declare the capability git-parts")),
            try ProtocolLine.request(id: 4, HostRequest.git(.branches(folder: "/home/me/app/Sources"))),
            try ProtocolLine.ok(id: 4, branches),
            try ProtocolLine.request(id: 5, HostRequest.git(.history(folder: "/home/me/app/Sources"))),
            try ProtocolLine.ok(id: 5, history),
            try ProtocolLine.request(id: 6, HostRequest.git(.stashes(folder: "/home/me/app/Sources"))),
            try ProtocolLine.ok(id: 6, stashes),
            try ProtocolLine.request(id: 7, HostRequest.git(.untracked(folder: "/home/me/app/Sources"))),
            try ProtocolLine.ok(id: 7, untracked),
            try ProtocolLine.request(id: 8, HostRequest.git(.divergence(folder: "/home/me/app/Sources"))),
            try ProtocolLine.ok(id: 8, divergence),
            try ProtocolLine.request(id: 9, HostRequest.subscribe(.repository(RepositorySubscription(path: "/home/me/app")))),
            try ProtocolLine.item(id: 9, RepositoryEvent(head: "main", repository: true, changed: false)),
            try ProtocolLine.item(id: 9, RepositoryEvent(head: "main", repository: true, changed: true, changedIn: .workingTree)),
            try ProtocolLine.item(id: 9, RepositoryEvent(head: "main", repository: true, changed: true, changedIn: .gitDirectory)),
            try ProtocolLine.item(id: 9, RepositoryEvent(head: "main", repository: true, changed: true)),
        ]
    }

    /// A Codex Pane's Approvals: the command one, made from a `PermissionRequest` payload, and the read-only question, made
    /// from a `request_user_input` call in the Transcript.
    private func codexApprovalFrames() throws -> [Data] {
        let conversation = CodexApprovalsTests.conversation, id = "4e5f6a7b"
        func at(_ time: String) -> Date { try! Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(time) }
        let entries = [
            Entry(index: 0, at: at("2026-11-30T08:02:11.401Z"), role: .user, text: "Make the file x", turn: 1),
            Entry(index: 1, at: at("2026-11-30T08:02:14.877Z"), role: .toolCall, tool: "exec_command", text: #"{"cmd":"touch x"}"#,
                  call: "call_7Hq2Lm4N", turn: 1),
            Entry(index: 2, at: at("2026-11-30T08:02:21.090Z"), role: .toolResult, text: "", call: "call_7Hq2Lm4N", turn: 1),
            Entry(index: 3, at: at("2026-11-30T08:02:23.512Z"), role: .toolCall, tool: "request_user_input",
                  text: CodexApprovalsTests.questionArguments, call: "call_9Kd4Rp2S", turn: 1),
            Entry(index: 4, at: at("2026-11-30T08:02:40.006Z"), role: .toolResult, text: "Blue", call: "call_9Kd4Rp2S", turn: 1),
        ]
        let payload = CodexApprovalsTests.payload(command: "touch x", description: "Make the file x")
        let approval = try XCTUnwrap(CodexApprovals.approval(id: id, payload: payload, entries: Array(entries[0...1])))
        precondition(approval.call == "call_7Hq2Lm4N", "the fixture's call is found in the tail")
        let question = try XCTUnwrap(CodexApprovals.questions(in: Array(entries[0...3]), markers: []).first)
        func item(_ item: ConversationItem) throws -> Data { try ProtocolLine.item(id: 8, item) }
        func head(_ count: Int, _ status: AgentStatus, _ approvals: [String] = []) throws -> Data {
            try item(.head(ConversationHead(agent: .codex, id: conversation, count: count, status: status, approvals: approvals)))
        }
        func entry(_ index: Int) throws -> Data { try item(.entry(ConversationEntry(entry: entries[index]))) }
        return [
            try ProtocolLine.request(id: 8, HostRequest.subscribe(.conversation(ConversationSubscription(.pane("%66"), watch: true)))),
            try head(2, .blocked, [id]), try entry(0), try entry(1),
            try item(.approval(approval)),
            try ProtocolLine.request(id: 9, HostRequest.answer(ApprovalAnswer(request: RequestID("8b9c0d1e-2f3a-4b4c-9d5e-6f7a8b9c0d1e")!,
                                                                              approval: id, option: "allow"))),
            try ProtocolLine.ok(id: 9, ApprovalAnswerResult.won),
            try item(.approvalClosed(ApprovalClosed(id: id, by: .chat))),
            try head(2, .working),
            try entry(2), try entry(3),
            try item(.approval(question)),
            try head(4, .blocked, [question.id]),
            try ProtocolLine.request(id: 10, HostRequest.answer(ApprovalAnswer(request: RequestID("9c0d1e2f-3a4b-4c5d-8e6f-7a8b9c0d1e2f")!,
                                                                               approval: question.id, option: "terminal"))),
            try ProtocolLine.ok(id: 10, ApprovalAnswerResult.won),
            try entry(4),
            try item(.approvalClosed(ApprovalClosed(id: question.id, by: .terminal))),
            try head(5, .working),
        ]
    }

    /// Go to…, pinned in `6-go-to`. No Settled Topic: its detail holds a date that the Host formats in its own locale.
    private func goToFrames() throws -> [Data] {
        let topics = Config.Topics()
        let ship = TopicRecord(id: "t1", title: "Ship music")
        let logs = BoardSession(id: "s1", order: 1, session: .object([
            "id": .string("s1"), "name": .string("music-logs"), "base_name": .string("music-logs"), "directory": .string("/code/logs"),
            "windows": .array([]),
        ]))
        let windows = [TmuxWindow.fixture(id: "@1", sessionID: "$1", sessionName: "api/ship", topicID: "t1", sessionPath: "/code/api"),
                       .fixture(id: "@2", sessionID: "$2", sessionName: "muxify", sessionPath: "/code/muxify")]
        let marks = AgentMarks([], notifications: Config.Notifications())
        let input = GoToInput(
            board: Board(records: [ship], benchLine: nil, boardSessions: [logs], windows: windows, marks: marks, topics: topics),
            records: [ship], windows: windows, sessionPaths: ["music", "muxify"].map { SessionPath(path: "/code/" + $0, name: $0) },
            sessionMarks: marks.sessions,
            visits: [.topic(.topic("t1")): Date(timeIntervalSince1970: 1_763_090_000), .session(name: "muxify"): Date(timeIntervalSince1970: 1_763_096_400)],
            current: .session(name: "api/ship"), home: "/home/me", now: Date(timeIntervalSince1970: 1_763_100_000))
        func answer(_ request: GoToRequest) -> GoToAnswer {
            GoToAnswer(input.list([.topics, .sessions], query: request.query, rules: .standard, order: .grouped,
                                  payload: { $0 }))
        }
        let typed = GoToRequest(query: "mu", currentSession: "api/ship")
        return [
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, minProtocol: 2, build: Self.build, capabilities: Self.goToCapabilities)),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, build: Self.build, capabilities: Self.goToCapabilities)),
            try ProtocolLine.request(id: 1, HostRequest.goTo(typed)),
            try ProtocolLine.ok(id: 1, answer(typed)),
            try ProtocolLine.request(id: 4, HostRequest.visitSession(VisitSession(session: "muxify"))),
            try ProtocolLine.ok(id: 4, ProtocolEmpty()),
        ]
    }

    /// The folder of a Go to row, pinned in `18-go-to-path`: a Session row and a Session Path row have the raw `path` that
    /// Copy Path and Paste Path give on the Mac, and a Topic row has `null`. The key needs no capability (ADR 0086, rule 1).
    private func goToPathFrames() throws -> [Data] {
        let ship = TopicRecord(id: "t1", title: "Ship music")
        let windows = [TmuxWindow.fixture(id: "@1", sessionID: "$1", sessionName: "api/ship", topicID: "t1", sessionPath: "/code/api"),
                       .fixture(id: "@2", sessionID: "$2", sessionName: "muxify", sessionPath: "/home/me/code/muxify")]
        let marks = AgentMarks([], notifications: Config.Notifications())
        let input = GoToInput(
            board: Board(records: [ship], benchLine: nil, boardSessions: [], windows: windows, marks: marks,
                         topics: Config.Topics()),
            records: [ship], windows: windows, sessionPaths: [SessionPath(path: "/home/me/code/music", name: "music")],
            sessionMarks: marks.sessions, visits: [:], current: .session(name: "api/ship"), home: "/home/me",
            now: Date(timeIntervalSince1970: 1_763_100_000))
        let typed = GoToRequest(query: "mu", currentSession: "api/ship")
        return [
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, minProtocol: 2, build: Self.build,
                                                 capabilities: Self.topicWindowsCapabilities + ["new-session-path", "agent-phase", "subagents", "tasks"])),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, build: Self.build, capabilities: ["go-to"])),
            try ProtocolLine.request(id: 1, HostRequest.goTo(typed)),
            try ProtocolLine.ok(id: 1, GoToAnswer(input.list([.topics, .sessions], query: typed.query, rules: .standard, order: .grouped,
                                                             payload: { $0 }))),
        ]
    }

    /// The sort keys (`sort-keys`, ADR 0139), pinned in `19-sort-keys`. A client that declared the capability gets a `sort_key`
    /// on each card of the `snapshot` and one on `unpinned` for the Bench line, and asks "put this card at this key" with
    /// `put_card`. A client without it gets the snapshot as before, with no key anywhere, and `put_card` is refused for it.
    private func sortKeysFrames() throws -> [Data] {
        var pinned = TopicRecord(id: "t0", title: "Pinned"), above = TopicRecord(id: "t1", title: "Ship"), below = TopicRecord(id: "t2", title: "Fix")
        pinned.isPinned = true
        pinned.order = 0; pinned.sortKey = SortKey("1")
        above.order = 1; above.sortKey = SortKey("3k")
        below.order = 3; below.sortKey = SortKey("5m")
        let window = TmuxWindow.fixture(id: "@1", sessionID: "$1", sessionName: "work", sessionActivity: 1763100000)
        func shown(keys: Bool) -> EnvironmentShown {
            EnvironmentShown(contents: TopicContents(records: [pinned, above, below], benchLine: BenchLinePlace(order: 2, sortKey: SortKey("4"))),
                             tmux: TmuxSnapshot(windows: [window], clients: [], panes: [], serverRunning: true), config: Config(), withSortKeys: keys)
        }
        let refusal = ProtocolError(.unsupported, "this client did not declare the capability sort-keys")
        func put(_ id: Int, _ key: String, _ topic: String) throws -> Data {
            try ProtocolLine.request(id: id, HostRequest.environment(EnvironmentRequest(.putCard(key: SortKey(key)!), target: .topic(.id(topic)))))
        }
        return [
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, minProtocol: 2, build: Self.build,
                                                 capabilities: Self.topicWindowsCapabilities + ["new-session-path", "agent-phase", "subagents", "tasks", "sort-keys"])),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, build: Self.build, capabilities: ["snapshot", "board", "bench-line", "sort-keys"])),
            try ProtocolLine.request(id: 1, HostRequest.subscribe(.snapshot)),
            try ProtocolLine.item(id: 1, shown(keys: true)),
            try put(2, "2V", "t2"),
            try ProtocolLine.ok(id: 2, EnvironmentResponse.changed(TopicChange(topicID: "t2"))),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, build: Self.build, capabilities: ["snapshot", "board", "bench-line"])),
            try ProtocolLine.request(id: 1, HostRequest.subscribe(.snapshot)),
            try ProtocolLine.item(id: 1, shown(keys: false)),
            try put(2, "2V", "t2"),
            ProtocolLine.error(id: 2, refusal),
        ]
    }

    /// The Request id of a `say` (`say-request`), pinned in `21-say-request`. A phone that declared it sends `request` and a
    /// second send gets the first answer. A phone that did not sends no `request` and its `say` is as before.
    private func sayRequestFrames() throws -> [Data] {
        let id = try XCTUnwrap(RequestID("3f2b8c1e-7a4d-4e9b-9c0a-5d6e7f8a9b0c"))
        let keyed = HostRequest.say(ConversationSay(conversation: "m-1", text: "go on", request: id))
        return [
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, minProtocol: 2, build: Self.build,
                                                 capabilities: Self.topicWindowsCapabilities + ["new-session-path", "agent-phase", "subagents", "tasks", "sort-keys", "say-request"])),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, build: Self.build, capabilities: ["conversation", "say-request"], nonce: "0a1b2c3d")),
            try ProtocolLine.request(id: 1, keyed),
            try ProtocolLine.ok(id: 1, ConversationSaid(index: 4)),
            try ProtocolLine.request(id: 2, keyed),
            try ProtocolLine.ok(id: 2, ConversationSaid(index: 4)),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, build: Self.build, capabilities: ["conversation"], nonce: "0a1b2c3d")),
            try ProtocolLine.request(id: 1, HostRequest.say(ConversationSay(conversation: "m-1", text: "go on"))),
            try ProtocolLine.ok(id: 1, ConversationSaid(index: 4)),
        ]
    }

    /// Close Pane (`kill-pane`), pinned in `22-kill-pane`.
    private func killPaneFrames() throws -> [Data] {
        let pane = try XCTUnwrap(PaneID(rawValue: "%3"))
        let close = HostRequest.environment(EnvironmentRequest(.killPane(ifIdle: true), target: .pane(pane), expectedPaneIDs: [pane], request: Self.requestID))
        return [
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, minProtocol: 2, build: Self.build,
                                                 capabilities: Self.topicWindowsCapabilities + ["new-session-path", "agent-phase", "subagents", "tasks", "sort-keys", "say-request", "kill-pane"])),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, build: Self.build, capabilities: ["kill-pane"], nonce: "0a1b2c3d")),
            try ProtocolLine.request(id: 1, close),
        ]
    }

    /// The edits of a Window's Browser Tabs (`edit-tabs`, ADR 0148), pinned in `23-edit-tabs`: each edit, the answer with the
    /// Tabs of both Windows of a move and the Tab that an open found in place of its own, a refusal, and the ids and the
    /// revision in the `snapshot` item and in the `environment` event.
    private func editTabsFrames() throws -> [Data] {
        func id(_ number: Int) -> UUID { UUID(uuidString: "0000000\(number)-0000-4000-8000-000000000000")! }
        let window = try XCTUnwrap(WindowID(rawValue: "@1")), other = try XCTUnwrap(WindowID(rawValue: "@2"))
        let github = WindowTab(id: id(1), url: "https://github.com/", title: "GitHub"), docs = WindowTab(id: id(2), url: "https://docs.test/", title: "")
        func request(_ number: Int, _ edits: [TabEdit]) throws -> Data {
            try ProtocolLine.request(id: number, HostRequest.environment(EnvironmentRequest(.editTabs(edits), target: .window(window), request: Self.requestID)))
        }
        let tabs = WindowTabs([docs], revision: 4)
        let edited = EditedTabs(windows: ["@1": tabs, "@2": WindowTabs([github], revision: 1)], opened: [id(3): id(2)])
        let browsing = TmuxWindow.fixture(id: "@1", sessionID: "$1", sessionName: "work", sessionActivity: 1763100000,
                                          storedBrowser: StoredBrowser(tabs: tabs, view: BrowserView(activeTab: id(2))), openRequests: ["example.com"])
        let tmux = TmuxSnapshot(windows: [browsing], clients: [], panes: [], serverRunning: true)
        let pushed = { (_: TmuxWindow) in
            [TabSummary(id: id(2), url: docs.url, title: "", active: false), TabSummary(url: "https://example.com", title: "", active: true)]
        }
        let refusal = TopicFailure(kind: .tabsRefused, phase: .nothingChanged, message: TabEditError.tooLarge.description)
        return [
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, minProtocol: 2, build: Self.build,
                                                 capabilities: Self.topicWindowsCapabilities + ["new-session-path", "agent-phase", "subagents", "tasks", "sort-keys", "say-request", "kill-pane", "edit-tabs"])),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, build: Self.build, capabilities: ["snapshot", "edit-tabs"], nonce: "0a1b2c3d")),
            try request(1, [.open([github, docs], at: 0), .open([WindowTab(id: id(3), url: "https://docs.test", title: "")], at: nil)]),
            try request(2, [.navigate(id(3), url: "https://docs.test/", title: ""), .retitle(id(2), url: "https://docs.test/", title: "Docs"),
                            .place(id(2), before: id(1)), .place(id(2), before: nil)]),
            try request(3, [.move([id(1)], toWindow: other), .close([id(4)], entry: id(5))]),
            try ProtocolLine.ok(id: 3, EnvironmentResponse.editedTabs(edited)),
            try ProtocolLine.ok(id: 1, EnvironmentResponse.failed(refusal)),
            try ProtocolLine.request(id: 4, HostRequest.subscribe(.snapshot)),
            try ProtocolLine.item(id: 4, EnvironmentShown(contents: TopicContents(records: []), tmux: tmux, config: Config(), tabs: pushed)),
            try ProtocolLine.request(id: 5, HostRequest.subscribe(.environment)),
            try ProtocolLine.item(id: 5, EnvironmentItem(changes: [.session("$1", EnvironmentSession(windows: [browsing], panes: []))])),
        ]
    }

    /// What a Window shows of its Browser, without its Tabs, and an `open` that opens a second Tab of a page (`edit-tabs`),
    /// pinned in `24-browser-view`.
    private func browserViewFrames() throws -> [Data] {
        let window = try XCTUnwrap(WindowID(rawValue: "@1")), tab = UUID(uuidString: "00000001-0000-4000-8000-000000000000")!
        let open = TabEdit.open([WindowTab(id: tab, url: "https://docs.test/", title: "")], at: nil, again: true)
        return [
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, minProtocol: 2, build: Self.build,
                                                 capabilities: Self.topicWindowsCapabilities + ["new-session-path", "agent-phase", "subagents", "tasks", "sort-keys", "say-request", "kill-pane", "edit-tabs"])),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, build: Self.build, capabilities: ["edit-tabs"], nonce: "0a1b2c3d")),
            try ProtocolLine.request(id: 1, HostRequest.environment(EnvironmentRequest(.editTabs([open]), target: .window(window), request: Self.requestID))),
            try ProtocolLine.request(id: 2, HostRequest.view(.setBrowserView(
                window: "@1", view: BrowserView(activeTab: tab, layout: PanelLayout(shown: .both, maximized: .browser)), position: 0))),
            try ProtocolLine.request(id: 3, HostRequest.view(.setBrowserView(window: "@1", view: BrowserView(), position: nil))),
            try ProtocolLine.ok(id: 3, ViewOutput(output: "")),
        ]
    }

    /// The commands that put a card last above the Bench line of every shown machine (`place-after`), pinned in
    /// `26-place-after`.
    private func placeAfterFrames() throws -> [Data] {
        let after = try XCTUnwrap(SortKey("a4K"))
        func request(_ id: Int, _ command: EnvironmentCommand, target: EnvironmentTarget? = nil) throws -> Data {
            try ProtocolLine.request(id: id, HostRequest.environment(EnvironmentRequest(command, target: target, request: Self.requestID)))
        }
        return [
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, minProtocol: 2, build: Self.build,
                                                 capabilities: Self.topicWindowsCapabilities + ["new-session-path", "agent-phase", "subagents", "tasks", "sort-keys", "say-request", "kill-pane", "edit-tabs", "reopen-tabs", "place-after"])),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, build: Self.build, capabilities: ["place-after"], nonce: "0a1b2c3d")),
            try request(1, .create(title: "Fix login", after: after)),
            try request(2, .unbenchTopic(after: after), target: .topic(.id("t2"))),
            try request(3, .unpin(after: after), target: .boardSession("s1")),
        ]
    }

    func testAKeyOfPlaceAfterIsLeftOutWhenNilAndRefusedWhenTooLong() throws {
        func text(_ command: EnvironmentCommand) throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return String(decoding: try encoder.encode(command), as: UTF8.self)
        }
        XCTAssertEqual(try text(.unbenchTopic()), #"{"unbench_topic":{}}"#)
        XCTAssertEqual(try text(.unpin()), #"{"unpin":{}}"#)
        XCTAssertEqual(try text(.create(title: "T")), #"{"create":{"title":"T"}}"#)
        XCTAssertEqual(try text(.unpin(after: SortKey("5"))), #"{"unpin":{"after":"5"}}"#)

        let long = try XCTUnwrap(SortKey(String(repeating: "5", count: SortKey.longestPut + 1)))
        let request = try JSONEncoder().encode(EnvironmentRequest(.unbenchTopic(after: long)))
        XCTAssertThrowsError(try JSONDecoder().decode(EnvironmentRequest.self, from: request))
        XCTAssertEqual(EnvironmentCommand.unbenchTopic().placed(after: long), .unbenchTopic(), "a client does not send a key that a Host refuses")
        XCTAssertEqual(EnvironmentCommand.benchTopic.placed(after: SortKey("5")), .benchTopic)
    }

    /// A `reopen` and the closed Tabs in its answer and in the `environment` event (`reopen-tabs`), pinned in `25-reopen-tabs`.
    private func reopenTabsFrames() throws -> [Data] {
        func id(_ number: Int) -> UUID { UUID(uuidString: "0000000\(number)-0000-4000-8000-000000000000")! }
        let window = try XCTUnwrap(WindowID(rawValue: "@1")), docs = WindowTab(id: id(1), url: "https://docs.test/", title: "Docs")
        let tabs = WindowTabs([docs], closed: [ClosedTabs(id: id(3), tabs: [ClosedTab(tab: WindowTab(id: id(2), url: "https://a.test/", title: ""), index: 1)])],
                              revision: 6)
        let browsing = TmuxWindow.fixture(id: "@1", sessionID: "$1", sessionName: "work", sessionActivity: 1763100000,
                                          storedBrowser: StoredBrowser(tabs: tabs, view: BrowserView(activeTab: id(1))))
        return [
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, minProtocol: 2, build: Self.build,
                                                 capabilities: Self.topicWindowsCapabilities + ["new-session-path", "agent-phase", "subagents", "tasks", "sort-keys", "say-request", "kill-pane", "edit-tabs", "reopen-tabs"])),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, build: Self.build, capabilities: ["edit-tabs", "reopen-tabs"], nonce: "0a1b2c3d")),
            try ProtocolLine.request(id: 1, HostRequest.environment(EnvironmentRequest(.editTabs([.reopen(id(4))]), target: .window(window), request: Self.requestID))),
            try ProtocolLine.ok(id: 1, EnvironmentResponse.editedTabs(EditedTabs(windows: ["@1": tabs]))),
            try ProtocolLine.request(id: 2, HostRequest.subscribe(.environment)),
            try ProtocolLine.item(id: 2, EnvironmentItem(changes: [.session("$1", EnvironmentSession(windows: [browsing], panes: []))])),
        ]
    }

    /// The sort keys in the `environment` events (`sort-keys`, ADR 0140), pinned in `20-environment-sort-keys`. The Mac declares
    /// the capability and gets `sort_key` on each Topic record and Board Session and on the `bench_line` event, and a change
    /// of a key alone as an event too. A client without it gets the same events with no key anywhere.
    private func environmentSortKeysFrames() throws -> [Data] {
        var first = TopicRecord(id: "t1", title: "Ship"), second = TopicRecord(id: "t2", title: "Fix")
        first.order = 0; first.sortKey = SortKey("3k")
        second.order = 3; second.sortKey = SortKey("5m")
        let session = BoardSession(id: "s1", order: 1, sortKey: SortKey("3z"), session: .object(["name": .string("work")]))
        let changes: [EnvironmentChange] = [.topic("t1", first), .topic("t2", second), .benchLine(2, key: SortKey("4")), .boardSessions([session])]
        let nudged = EnvironmentChange.topic("t1", { var record = first; record.sortKey = SortKey("3m"); return record }())
        return [
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, minProtocol: 2, build: Self.build,
                                                 capabilities: Self.topicWindowsCapabilities + ["new-session-path", "agent-phase", "subagents", "tasks", "sort-keys"])),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, build: Self.build, capabilities: ["status-line", "board", "bench-line", "conversation", "approvals", "git-parts", "turn-spans", "topic-windows", "new-session-path", "agent-phase", "subagents", "tasks", "sort-keys"], nonce: "0a1b2c3d")),
            try ProtocolLine.request(id: 1, HostRequest.subscribe(.environment)),
            try ProtocolLine.item(id: 1, KeyedEnvironmentItem(changes: changes)),
            try ProtocolLine.item(id: 1, KeyedEnvironmentItem(changes: [nudged])),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, build: Self.build, capabilities: ["status-line", "board", "bench-line"], nonce: "0a1b2c3d")),
            try ProtocolLine.request(id: 1, HostRequest.subscribe(.environment)),
            try ProtocolLine.item(id: 1, EnvironmentItem(changes: changes)),
            try ProtocolLine.item(id: 1, EnvironmentItem(changes: [nudged])),
        ]
    }

    /// The movable Bench line (`bench-line`), pinned in `7-bench-line`. The Mac declares the capability and gets the stored
    /// order of the line as an event, with the snapshot's `bench_line` form in `unpinned`. It unbenches a card, moves the
    /// line up, down and after a card, and chooses the cards above it. A refusal names the line.
    private func benchLineFrames() throws -> [Data] {
        let capabilities = ["request", "snapshot", "topic-detail", "ranked-session-paths", "browser-tabs", "status-line", "board", "go-to",
                            "bench-line"]
        var above = TopicRecord(id: "t1", title: "Ship"), below = TopicRecord(id: "t2", title: "Fix")
        above.order = 0
        below.order = 2
        let window = TmuxWindow.fixture(id: "@1", sessionID: "$1", sessionName: "work", sessionActivity: 1763100000)
        let shown = EnvironmentShown(contents: TopicContents(records: [above, below], benchLine: BenchLinePlace(order: 1)),
                                     tmux: TmuxSnapshot(windows: [window], clients: [], panes: [], serverRunning: true), config: Config())
        func request(_ id: Int, _ command: EnvironmentCommand, target: EnvironmentTarget? = nil) throws -> Data {
            try ProtocolLine.request(id: id, HostRequest.environment(EnvironmentRequest(command, target: target)))
        }
        let refusal = TopicFailure(kind: .cardNotBelowLine, phase: .nothingChanged, message: "The card is not below the Bench line.")
        return [
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, minProtocol: 2, build: Self.build, capabilities: capabilities)),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, build: Self.build, capabilities: ["status-line", "board", "bench-line"],
                                                 nonce: "0a1b2c3d")),
            try ProtocolLine.request(id: 1, HostRequest.subscribe(.environment)),
            try ProtocolLine.item(id: 1, EnvironmentItem(changes: [.benchLine(1)])),
            try ProtocolLine.item(id: 1, EnvironmentItem(changes: [.benchLine(2.5)])),
            try request(2, .unbenchTopic(), target: .topic(.id("t2"))),
            try ProtocolLine.ok(id: 2, EnvironmentResponse.changed(TopicChange(topicID: "t2"))),
            try request(3, .moveBenchLine(.up)),
            try ProtocolLine.ok(id: 3, EnvironmentResponse.changed(TopicChange(topicID: nil))),
            try request(4, .moveBenchLine(.down)),
            try ProtocolLine.ok(id: 4, EnvironmentResponse.changed(TopicChange(topicID: nil))),
            try request(5, .moveBenchLine(.after(.topic(.id("t1"))))),
            try ProtocolLine.ok(id: 5, EnvironmentResponse.changed(TopicChange(topicID: nil))),
            try request(6, .chooseUnbenched([.topic(.id("t2")), .liveSession(SessionID(rawValue: "$1")!), .boardSession("s1")])),
            try ProtocolLine.ok(id: 6, EnvironmentResponse.changed(TopicChange(topicID: nil))),
            try ProtocolLine.request(id: 7, HostRequest.subscribe(.snapshot)),
            try ProtocolLine.item(id: 7, shown),
            try request(8, .unbenchTopic(), target: .topic(.id("t1"))),
            ProtocolLine.error(id: 8, ProtocolError(.failed, refusal.message, topicFailure: refusal)),
        ]
    }

    /// The Board Sessions that a tmux restart keeps (`board`), pinned in `5-board`. The Mac declares the capability, gets
    /// the Board Sessions, one among the Guests and one in an In Play place, Reopens a Dormant one by its id and drops a
    /// card next to it; the phone gets each Dormant one as a `dormant_session` card in its section; Start Fresh takes the
    /// same `board_session` target. Two Pinned ones, a live one and a Dormant one, have `pinned` in their rows and their
    /// cards in the `pinned` section, and Pin and Unpin take a `board_session` target.
    private func boardFrames() throws -> [Data] {
        let capabilities = ["request", "snapshot", "topic-detail", "ranked-session-paths", "browser-tabs", "status-line", "board"]
        func remembered(_ id: String, _ name: String) -> JSONValue {
            .object(["id": .string(id), "name": .string(name), "base_name": .string(name), "directory": .string("/work/" + name),
                     "windows": .array([])])
        }
        let guest = BoardSession(id: "s1", order: 3, session: remembered("s1", "notes"))
        let placed = BoardSession(id: "s2", order: 1, session: remembered("s2", "scratch"))
        let pinnedLive = BoardSession(id: "s3", order: 0, isPinned: true, session: remembered("s3", "docs"))
        let pinnedDormant = BoardSession(id: "s4", order: 1, isPinned: true, session: remembered("s4", "logs"))
        let boardSessions = [guest, placed, pinnedLive, pinnedDormant]
        let docs = TmuxWindow.fixture(id: "@6", sessionID: "$6", sessionName: "docs", savedSessionID: "s3")
        let shown = EnvironmentShown(contents: TopicContents(records: [], boardSessions: boardSessions),
                                     tmux: TmuxSnapshot(windows: [docs], clients: [], panes: [], serverRunning: true), config: Config())
        return [
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, minProtocol: 2, build: Self.build, capabilities: capabilities)),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, build: Self.build, capabilities: ["status-line", "board"],
                                                 nonce: "0a1b2c3d")),
            try ProtocolLine.request(id: 1, HostRequest.subscribe(.environment)),
            try ProtocolLine.item(id: 1, EnvironmentItem(changes: [.boardSessions(boardSessions)])),
            try ProtocolLine.request(id: 2, HostRequest.environment(EnvironmentRequest(.reopen, target: .boardSession("s1")))),
            try ProtocolLine.ok(id: 2, EnvironmentResponse.changed(TopicChange(topicID: nil, session: SessionID(rawValue: "$4"), sessionName: "notes"))),
            try ProtocolLine.request(id: 3, HostRequest.environment(EnvironmentRequest(.moveCard(.after(.boardSession("s1"))),
                                                                                       target: .boardSession("s2")))),
            try ProtocolLine.ok(id: 3, EnvironmentResponse.changed(TopicChange(topicID: nil))),
            try ProtocolLine.request(id: 4, HostRequest.subscribe(.snapshot)),
            try ProtocolLine.item(id: 4, BoardForm.inPlay.shown(shown)),
            try ProtocolLine.request(id: 5, HostRequest.environment(EnvironmentRequest(.startFresh, target: .boardSession("s1")))),
            try ProtocolLine.ok(id: 5, EnvironmentResponse.changed(TopicChange(topicID: nil, session: SessionID(rawValue: "$5"), sessionName: "notes"))),
            try ProtocolLine.request(id: 6, HostRequest.environment(EnvironmentRequest(.pin, target: .boardSession("s2")))),
            try ProtocolLine.ok(id: 6, EnvironmentResponse.changed(TopicChange(topicID: nil))),
            try ProtocolLine.request(id: 7, HostRequest.environment(EnvironmentRequest(.unpin(), target: .boardSession("s3")))),
            try ProtocolLine.ok(id: 7, EnvironmentResponse.changed(TopicChange(topicID: nil, session: SessionID(rawValue: "$6")))),
        ]
    }

    /// The status line's release, pinned in `4-status-line`: the `status-line` capability, which the Mac declares too,
    /// and its `status_line` request (ADR 0099), and the `split_pane` View Command's optional `full` key.
    private func statusLineFrames() throws -> [Data] {
        let capabilities = ["request", "snapshot", "topic-detail", "ranked-session-paths", "browser-tabs", "status-line"]
        return [
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, minProtocol: 2, build: Self.build, capabilities: capabilities)),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, build: Self.build, capabilities: ["status-line"], nonce: "0a1b2c3d")),
            try ProtocolLine.request(id: 1, HostRequest.statusLine(StatusLineRequest(hidden: true))),
            try ProtocolLine.ok(id: 1, ProtocolEmpty()),
            try ProtocolLine.request(id: 2, HostRequest.statusLine(StatusLineRequest(hidden: false))),
            try ProtocolLine.ok(id: 2, ProtocolEmpty()),
            try ProtocolLine.request(id: 3, HostRequest.view(.splitPane(target: "%3", side: .down, full: true))),
            try ProtocolLine.ok(id: 3, ViewOutput(output: "")),
        ]
    }

    /// Protocol 2's release, pinned in `3-colour-reports`: the Mac's colours and the `focus` subscription (ADR 0098).
    private func colourReportsFrames() throws -> [Data] {
        let light = ColourProbes.light
        let capabilities = ["request", "snapshot", "topic-detail", "ranked-session-paths", "browser-tabs"]
        return [
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, minProtocol: 2, build: Self.build, capabilities: capabilities)),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, build: Self.build, nonce: "0a1b2c3d")),
            try ProtocolLine.request(id: 1, HostRequest.subscribe(.focus)),
            try ProtocolLine.request(id: 2, HostRequest.colours(ColoursRequest(light))),
            try ProtocolLine.ok(id: 2, ProtocolEmpty()),
            try ProtocolLine.item(id: 1, FocusEvent.focusChanged(window: "@3")),
            try ProtocolLine.request(id: 3, HostRequest.colours(ColoursRequest(light, window: "@3"))),
            try ProtocolLine.ok(id: 3, ProtocolEmpty()),
            try ProtocolLine.item(id: 1, FocusEvent.taken(window: "@3")),
            try ProtocolLine.request(id: 4, HostRequest.colours(ColoursRequest(nil))),
            try ProtocolLine.ok(id: 4, ProtocolEmpty()),
        ]
    }

    /// The phone's release, pinned in `2-phone`: the capabilities that the phone uses.
    private func phonesFrames() throws -> [Data] {
        let id = Self.requestID
        let capabilities = ["request", "snapshot", "topic-detail", "ranked-session-paths", "browser-tabs"]
        let created = EnvironmentResponse.changed(TopicChange(topicID: id.rawValue, created: true))
        func failed(_ failure: TopicFailure) -> ProtocolError { ProtocolError(.failed, failure.message, topicFailure: failure) }
        let tabIDs = try (0...1).map { try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-00000000000\($0)")) }
        let stored = StoredBrowser(tabs: WindowTabs([WindowTab(id: tabIDs[0], url: "https://github.com/"), WindowTab(id: tabIDs[1], url: "about:blank")]),
                                   view: BrowserView(activeTab: tabIDs[1]))
        return [
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 1, minProtocol: 1, build: Self.build, capabilities: capabilities)),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 1, build: Self.build, capabilities: capabilities)),
            try ProtocolLine.request(id: 1, HostRequest.environment(EnvironmentRequest(.create(title: "T"), request: id))),
            try ProtocolLine.ok(id: 1, created),
            try ProtocolLine.ok(id: 2, created),
            ProtocolLine.error(id: 3, failed(RequestRefusal.clash(id, verb: "environment create").failure)),
            ProtocolLine.error(id: 4, failed(RequestRefusal.inDoubt(id, phrase: EnvironmentCommand.moveCard(.up).actionName).failure)),
            ProtocolLine.error(id: 5, failed(HostEnvironment.requestOnRead(.list))),
            try ProtocolLine.request(id: 6, HostRequest.subscribe(.topic(TopicSubscription(id: "t")))),
            try ProtocolLine.item(id: 6, try Self.topicItem()),
            try ProtocolLine.item(id: 6, TopicDetailItem.none),
            try ProtocolLine.request(id: 7, HostRequest.sessionPaths(SessionPathsRequest(.ranked(query: "gam")))),
            try ProtocolLine.request(id: 8, HostRequest.sessionPaths(SessionPathsRequest(.topic(id.rawValue)))),
            try ProtocolLine.request(id: 9, HostRequest.visitSessionPath(VisitSessionPath(folder: "/work/game/src"))),
            try ProtocolLine.ok(id: 7, RankedSessionPathsAnswer(SessionPathRanking.rank(Self.sessionPathRows, query: "gam", visits: Self.visits,
                                                                                         tiebreak: PaletteTiebreak.standard, home: "/home/me"))),
            try ProtocolLine.ok(id: 8, TopicSessionPathsAnswer(TopicSessionPathChoices(topic: Self.topic, records: [Self.topic], windows: [],
                                                                                       sessionPaths: Self.sessionPaths), visits: Self.visits)),
            try ProtocolLine.ok(id: 9, ProtocolEmpty()),
            try ProtocolLine.request(id: 10, HostRequest.browserTabs(BrowserTabsRequest(window: "@12"))),
            try ProtocolLine.ok(id: 10, stored.agentTabs(opening: ["example.com"])),
            ProtocolLine.error(id: 11, ProtocolError(.failed, StoredBrowser.noWindow("@99"))),
            try ProtocolLine.request(id: 12, HostRequest.subscribe(.snapshot)),
            try ProtocolLine.item(id: 12, BoardForm.withoutBoard.shown(Self.snapshotItems.first)),
            try ProtocolLine.item(id: 12, BoardForm.withoutBoard.shown(Self.snapshotItems.later)),
        ]
    }

    /// A `topic` item: a Topic with one Session, one Window and a Pane where a Claude Agent waits, Unread.
    private static func topicItem() throws -> TopicDetailItem {
        let pane = try JSONDecoder().decode(PaneSummary.self, from: Data(#"""
            {"active":true,"agent":{"conversation":null,"kind":"claude","status":"blocked","unread":true},"command":"claude","id":"%3",\#
            "index":0,"label":"claude","path":"/work/game","window_id":"@2"}
            """#.utf8))
        let window = TopicDetail.Window(id: "@2", index: 1, name: "claude", active: true, mark: nil, panes: [pane])
        let session = TopicDetail.Session(id: "$1", name: "game/ship", baseName: "game", directory: "/work/game", worktree: nil, windows: [window])
        return .topic(TopicDetail(id: "t", label: "Ship", title: "Ship", slug: "ship", createdAt: "2026-11-16T10:00:00Z", state: .live,
                                  sessions: [session]))
    }

    private static let sessionPaths = [SessionPath(path: "/work/app", name: "app", alias: "App"), SessionPath(path: "/work/game", name: "game")]
    private static var sessionPathRows: [SessionPathRow] { SessionPathRows.build(sessionPaths: sessionPaths, windows: [], records: []) }
    private static let visits: [VisitKey: Date] = [.directory("/work/game"): Date(timeIntervalSince1970: 1_700_000_000)]
    private static var topic: TopicRecord { TopicRecord(id: requestID.rawValue, title: "Ship") }

    /// The first `snapshot` item of a Host with one Session and no Topic, and the one after a Topic took that Session.
    private static var snapshotItems: (first: EnvironmentShown, later: EnvironmentShown) {
        let window = TmuxWindow.fixture(id: "@1", sessionID: "$1", sessionName: "work", sessionActivity: 1763100000)
        let tmux = TmuxSnapshot(windows: [window], clients: [], panes: [], serverRunning: true)
        var record = TopicRecord(id: "t1", title: "Ship")
        record.order = 1
        var taken = window
        taken.topicID = "t1"
        let later = TmuxSnapshot(windows: [taken], clients: [], panes: [], serverRunning: true)
        return (EnvironmentShown(contents: TopicContents(records: []), tmux: tmux, config: Config()),
                EnvironmentShown(contents: TopicContents(records: [record]), tmux: later, config: Config()))
    }

    /// The first server's messages, pinned in `1-first-server`.
    private func firstServersFrames() throws -> [Data] {
        [
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 1, minProtocol: 1, build: Self.build)),
            try ProtocolLine.hello(ProtocolHello(protocolVersion: 1, build: Self.build)),
            try ProtocolLine.request(id: 1, HostRequest.ping),
            try ProtocolLine.request(id: 2, HostRequest.shutdown),
            try ProtocolLine.item(id: 3, ProtocolChunk(data: Data("hello".utf8))),
            try ProtocolLine.ok(id: 1, ProtocolEmpty()),
            ProtocolLine.error(id: 4, ProtocolError(.unsupported, "this muxify does not know the request frob")),
            ProtocolLine.error(id: 5, ProtocolError(.invalid, "m")),
            ProtocolLine.error(id: 6, ProtocolError(.cancelled, "cancelled")),
            ProtocolLine.error(id: 7, ProtocolError(.unavailable, "the subscriber fell behind")),
            ProtocolLine.error(id: 8, ProtocolError(.failed, "m")),
            ProtocolLine.cancel(id: 6),
        ]
    }

    func testEveryEnvelopeKindAndHelloArePinned() throws {
        func text(_ line: Data) -> String { String(decoding: line, as: UTF8.self) }
        XCTAssertEqual(text(try ProtocolLine.hello(ProtocolHello(protocolVersion: 1, minProtocol: 1, build: Self.build))),
                       #"{"hello":{"build":"muxify 1a2b3c4 1763100000","capabilities":[],"min_protocol":1,"protocol":1},"id":0,"kind":"hello"}"# + "\n")
        XCTAssertEqual(text(try ProtocolLine.hello(ProtocolHello(protocolVersion: 2, build: "muxify dev 0", capabilities: ["events.git"]))),
                       #"{"hello":{"build":"muxify dev 0","capabilities":["events.git"],"protocol":2},"id":0,"kind":"hello"}"# + "\n")
        XCTAssertEqual(text(try ProtocolLine.request(id: 1, HostRequest.ping)), #"{"id":1,"kind":"request","request":{"ping":{}}}"# + "\n")
        XCTAssertEqual(text(try ProtocolLine.request(id: 9, HostRequest.shutdown)), #"{"id":9,"kind":"request","request":{"shutdown":{}}}"# + "\n")
        XCTAssertEqual(text(try ProtocolLine.item(id: 3, ProtocolChunk(data: Data("hi".utf8)))), #"{"id":3,"item":{"data":"aGk="},"kind":"item"}"# + "\n")
        XCTAssertEqual(text(try ProtocolLine.ok(id: 1, ProtocolEmpty())), #"{"end":{"ok":{}},"id":1,"kind":"end"}"# + "\n")
        for code in ProtocolErrorCode.allCases {
            XCTAssertEqual(text(ProtocolLine.error(id: 2, ProtocolError(code, "m"))),
                           #"{"end":{"error":{"code":"\#(code.rawValue)","message":"m"}},"id":2,"kind":"end"}"# + "\n")
        }
        XCTAssertEqual(text(ProtocolLine.cancel(id: 4)), #"{"id":4,"kind":"cancel"}"# + "\n")
        XCTAssertEqual(text(ProtocolLine.magic), "MUXIFY-PROTOCOL\n")
    }

    func testTheEnvironmentSurfaceIsPinned() throws {
        func text(_ line: Data) -> String { String(decoding: line, as: UTF8.self) }
        XCTAssertEqual(text(try ProtocolLine.hello(ProtocolHello(protocolVersion: 1, build: "c", nonce: "0a1b"))),
                       #"{"hello":{"build":"c","capabilities":[],"nonce":"0a1b","protocol":1},"id":0,"kind":"hello"}"# + "\n")
        XCTAssertEqual(text(try ProtocolLine.request(id: 2, HostRequest.subscribe(.environment))),
                       #"{"id":2,"kind":"request","request":{"subscribe":{"environment":{}}}}"# + "\n")
        XCTAssertEqual(text(try ProtocolLine.request(id: 3, HostRequest.markRead(MarkRead(topics: ["t1"], panes: ["%3", "%4"])))),
                       #"{"id":3,"kind":"request","request":{"mark_read":{"panes":["%3","%4"],"topics":["t1"]}}}"# + "\n")
        XCTAssertEqual(text(try ProtocolLine.request(id: 4, HostRequest.view(.splitPane(target: "%3", side: .right)))),
                       #"{"id":4,"kind":"request","request":{"view":{"split_pane":{"side":"right","target":"%3"}}}}"# + "\n")
        XCTAssertEqual(text(try ProtocolLine.ok(id: 4, ViewOutput(output: "%5\n"))), #"{"end":{"ok":{"output":"%5\n"}},"id":4,"kind":"end"}"# + "\n")
        XCTAssertEqual(text(try ProtocolLine.request(id: 5, HostRequest.environment(EnvironmentRequest(.create(title: "T"))))),
                       text(try ProtocolLine.request(id: 5, ["environment": EnvironmentRequest(.create(title: "T"))])),
                       "an environment request carries the EnvironmentRequest as it is")

        let server = EnvironmentServer(clients: [TmuxClient(tty: "/dev/pts/1", sessionID: "$1", windowID: "@2", pid: 42)],
                                       lastWindowID: "@2", isRunning: true, serverID: "100:1763100000",
                                       socketPath: "/tmp/tmux-1000/default", home: "/home/u", hostName: "box",
                                       ownClient: ViewCommandExecutor.Client(tty: "/dev/pts/1", pid: 42))
        XCTAssertEqual(text(try ProtocolLine.item(id: 2, EnvironmentItem(changes: [.server(server)]))),
                       #"{"id":2,"item":{"changes":[{"server":{"browser_socket":null,"clients":[{"control":false,"pid":42,"session_id":"$1","tty":"/dev/pts/1","window_id":"@2"}],"home":"/home/u","host_name":"box","last_window_id":"@2","own_client":{"pid":42,"tty":"/dev/pts/1"},"running":true,"server_id":"100:1763100000","socket_path":"/tmp/tmux-1000/default"}}]},"kind":"item"}"# + "\n")
        var before = server
        before.ownClient = nil
        XCTAssertTrue(text(try ProtocolLine.item(id: 2, EnvironmentItem(changes: [.server(before)]))).contains(#""own_client":null"#),
                      "own_client is null before the marker names a Client")

        // The Window's keys. `last_window` is optional (ADR 0086 change rule 1): absent when false, and absent decodes as false.
        var window = TmuxWindow.fixture(id: "@2", sessionID: "$1", sessionName: "work", index: 1, sessionActivity: 7)
        func session(_ window: TmuxWindow) throws -> String {
            text(try ProtocolLine.item(id: 2, EnvironmentItem(changes: [.session("$1", EnvironmentSession(windows: [window], panes: []))])))
        }
        func line(last: String) -> String {
            #"{"id":2,"item":{"changes":[{"session":"$1","value":{"command_lines":{},"panes":[],"windows":[{"active":true,"active_pane_id":"","#
                + #""agent":"","bell":false,"browser":{"active_tab":0,"shown":"terminal","tabs":[]},"command":"zsh","id":"@2","index":1,"# + last
                + #""layout":"","name":"shell","open_requests":[],"pane_count":1,"pane_title":"","path":"/work","saved_session_id":"","#
                + #""session_activity":7,"session_created":0,"session_id":"$1","session_name":"work","session_path":"","start_command":"","#
                + #""zoomed":false}]}}]},"kind":"item"}"# + "\n"
        }
        let absent = try session(window)
        XCTAssertEqual(absent, line(last: ""))
        window.isLastWindow = true
        let present = try session(window)
        XCTAssertEqual(present, line(last: #""last_window":true,"#))
        func decoded(_ line: String) throws -> TmuxWindow? {
            let item = try XCTUnwrap(try ProtocolFrame.decode(Data(line.utf8).dropLast())).payload(EnvironmentItem.self)
            guard case .session(_, let session?) = item.changes.first else { return nil }
            return session.windows.first
        }
        XCTAssertEqual(try decoded(present)?.isLastWindow, true)
        XCTAssertEqual(try decoded(absent)?.isLastWindow, false)
        XCTAssertEqual(try decoded(absent)?.hasAutomaticName, false)
        window.hasAutomaticName = true
        XCTAssertEqual(try decoded(try session(window))?.hasAutomaticName, true)

        XCTAssertEqual(text(try ProtocolLine.item(id: 2, EnvironmentItem(changes: [.session("$1", nil), .topic("t1", nil)]))),
                       #"{"id":2,"item":{"changes":[{"session":"$1","value":null},{"topic":"t1","value":null}]},"kind":"item"}"# + "\n")
    }

    func testTheConfigSubscriptionIsPinned() throws {
        func text(_ line: Data) -> String { String(decoding: line, as: UTF8.self) }
        XCTAssertEqual(text(try ProtocolLine.request(id: 2, HostRequest.subscribe(.config))),
                       #"{"id":2,"kind":"request","request":{"subscribe":{"config":{}}}}"# + "\n")
        let present = HostConfig(path: "/home/u/.config/muxify/config.yaml", home: "/home/u", text: "override: ~/m.yaml\n",
                                 overrides: [.init(path: "~/m.yaml", text: nil)])
        XCTAssertEqual(text(try ProtocolLine.item(id: 2, present)),
                       #"{"id":2,"item":{"home":"/home/u","overrides":[{"path":"~/m.yaml"}],"path":"/home/u/.config/muxify/config.yaml","text":"override: ~/m.yaml\n"},"kind":"item"}"# + "\n")
        let missing = HostConfig(path: "/home/u/.config/muxify/config.yaml", home: "/home/u", text: nil)
        XCTAssertEqual(text(try ProtocolLine.item(id: 2, missing)),
                       #"{"id":2,"item":{"home":"/home/u","overrides":[],"path":"/home/u/.config/muxify/config.yaml"},"kind":"item"}"# + "\n",
                       "a Host with no Config sends no text")
        let decoded = try JSONDecoder().decode(HostConfig.self, from: Data(#"{"path":"/c.yaml"}"#.utf8))
        XCTAssertEqual(decoded, HostConfig(path: "/c.yaml", home: "", text: nil), "every key but the path is optional")
        XCTAssertTrue(decoded.isMissing)
    }

    func testTopicChoicesAndATopicFailureArePinned() throws {
        func text(_ line: Data) -> String { String(decoding: line, as: UTF8.self) }
        let choices = HostRequest.topicChoices(TopicChoicesRequest(.settle, target: .session(SessionID(rawValue: "$1")!)))
        let line = text(try ProtocolLine.request(id: 6, choices))
        XCTAssertTrue(line.hasPrefix(#"{"id":6,"kind":"request","request":{"topic_choices":{"action":"settle","target":"#), line)
        let frame = try XCTUnwrap(try ProtocolFrame.decode(Data(line.dropLast().utf8)))
        XCTAssertEqual(try frame.payload(HostRequest.self), choices)

        let failure = TopicFailure(kind: .topicUnavailable, phase: .nothingChanged, message: "m")
        XCTAssertEqual(text(ProtocolLine.error(id: 7, ProtocolError(.failed, "m", topicFailure: failure))),
                       #"{"end":{"error":{"code":"failed","message":"m","topic_failure":{"kind":"topic_unavailable","message":"m","phase":"nothing_changed"}}},"id":7,"kind":"end"}"# + "\n")
        XCTAssertEqual(text(ProtocolLine.error(id: 8, ProtocolError(.failed, "m"))),
                       #"{"end":{"error":{"code":"failed","message":"m"}},"id":8,"kind":"end"}"# + "\n",
                       "an error with no TopicFailure keeps its pinned form")
    }

    func testTheWorktreeRequestsAndAnswersArePinned() throws {
        func text(_ line: Data) -> String { String(decoding: line, as: UTF8.self) }
        func roundTrip(_ request: HostRequest, _ pinned: String) throws {
            let line = text(try ProtocolLine.request(id: 9, request))
            XCTAssertEqual(line, pinned + "\n")
            XCTAssertEqual(try XCTUnwrap(try ProtocolFrame.decode(Data(line.dropLast().utf8))).payload(HostRequest.self), request)
        }
        try roundTrip(.worktreeStarts(WorktreeStartsRequest(from: "/src/app")),
                      #"{"id":9,"kind":"request","request":{"worktree_starts":{"from":"/src/app"}}}"#)
        let row = MuxifyWorktreeRecord(id: "w", repository: "/src/app", name: "fix", path: "/t/fix", branch: "fix", base: "abc",
                                       createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        try roundTrip(.adoptWorktrees(AdoptWorktrees(rows: [row])),
                      #"{"id":9,"kind":"request","request":{"adopt_worktrees":{"rows":[{"base":"abc","branch":"fix","created_at":"2023-11-14T22:13:20Z","id":"w","name":"fix","path":"/t/fix","repository":"/src/app"}]}}}"#)
        XCTAssertEqual(text(try ProtocolLine.ok(id: 9, AdoptedWorktrees(rows: [AdoptedWorktree(id: "w"), AdoptedWorktree(id: "v", skipped: "why")]))),
                       #"{"end":{"ok":{"rows":[{"id":"w","result":"taken"},{"id":"v","reason":"why","result":"skipped"}]}},"id":9,"kind":"end"}"# + "\n")
        XCTAssertEqual(text(try ProtocolLine.ok(id: 9, WorktreeStarts(starts: [WorktreeStartChoice(branch: "main", checkedOutAt: "/src/app"),
                                                                                WorktreeStartChoice(branch: "x", checkedOutAt: nil)]))),
                       #"{"end":{"ok":{"starts":[{"branch":"main","checked_out_at":"/src/app"},{"branch":"x"}]}},"id":9,"kind":"end"}"# + "\n")
    }

    func testTheHostToMacSurfaceIsPinned() throws {
        func text(_ line: Data) -> String { String(decoding: line, as: UTF8.self) }
        XCTAssertEqual(text(try ProtocolLine.request(id: 9, HostRequest.claimOpen)), #"{"id":9,"kind":"request","request":{"claim_open":{}}}"# + "\n")
        XCTAssertEqual(text(try ProtocolLine.request(id: 9, HostRequest.releaseOpen)), #"{"id":9,"kind":"request","request":{"release_open":{}}}"# + "\n")
        XCTAssertEqual(text(try ProtocolLine.request(id: 1, MacRequest.select(.session("my work")))),
                       #"{"id":1,"kind":"request","request":{"select":{"session":"my work"}}}"# + "\n")
        XCTAssertEqual(text(try ProtocolLine.request(id: 2, MacRequest.select(.window("@3")))),
                       #"{"id":2,"kind":"request","request":{"select":{"window":"@3"}}}"# + "\n")
        XCTAssertEqual(text(try ProtocolLine.request(id: 3, MacRequest.select(.topic("t1")))),
                       #"{"id":3,"kind":"request","request":{"select":{"topic":"t1"}}}"# + "\n")
        let browser = BrowserAgentRequest(window: "@3", command: .tabs)
        XCTAssertEqual(text(try ProtocolLine.request(id: 4, MacRequest.browser(browser))),
                       text(try ProtocolLine.request(id: 4, ["browser": browser])),
                       "a browser request carries the BrowserAgentRequest as the CLI sends it")
        XCTAssertEqual(text(try ProtocolLine.ok(id: 4, BrowserAgentReply.png(Data()))), #"{"end":{"ok":{"png":{"_0":""}}},"id":4,"kind":"end"}"# + "\n",
                       "a picture's bytes come as chunks before its end")
        for request in [MacRequest.browser(browser), .select(.window("@3"))] {
            let line = try ProtocolLine.request(id: 5, request)
            XCTAssertEqual(try XCTUnwrap(try ProtocolFrame.decode(line.dropLast())).payload(MacRequest.self), request)
        }
        XCTAssertEqual(HostServerSocket.request(try JSONEncoder().encode(browser)), .browser(browser),
                       "the server's socket takes the bare line that muxify browser sends every socket")
    }

    func testSessionPathsAndUploadArePinned() throws {
        func text(_ line: Data) -> String { String(decoding: line, as: UTF8.self) }
        let sessionPaths = HostRequest.sessionPaths(SessionPathsRequest(roots: [SessionPathRoot(path: "~/code/*", depth: 1, displayDepth: 2)]))
        XCTAssertEqual(text(try ProtocolLine.request(id: 2, sessionPaths)),
                       #"{"id":2,"kind":"request","request":{"session_paths":{"roots":[{"depth":1,"path":"~/code/*"}]}}}"# + "\n")
        XCTAssertEqual(text(try ProtocolLine.ok(id: 2, SessionPathsOutput(output: "H\u{1F}/home/u\n"))),
                       #"{"end":{"ok":{"output":"H\u001f/home/u\n"}},"id":2,"kind":"end"}"# + "\n")
        XCTAssertEqual(text(try ProtocolLine.ok(id: 2, SessionPathsOutput(output: nil))), #"{"end":{"ok":{"output":null}},"id":2,"kind":"end"}"# + "\n")
        let upload = HostRequest.upload(UploadChunk(name: "a.png", offset: 65536, data: Data("hi".utf8), last: true))
        XCTAssertEqual(text(try ProtocolLine.request(id: 3, upload)),
                       #"{"id":3,"kind":"request","request":{"upload":{"data":"aGk=","last":true,"name":"a.png","offset":65536}}}"# + "\n")
        XCTAssertEqual(text(try ProtocolLine.ok(id: 3, UploadPath(path: "/tmp/muxify-paste.x/a.png"))),
                       #"{"end":{"ok":{"path":"/tmp/muxify-paste.x/a.png"}},"id":3,"kind":"end"}"# + "\n")
        for request in [sessionPaths, upload] {
            let line = try ProtocolLine.request(id: 4, request)
            let frame = try XCTUnwrap(try ProtocolFrame.decode(line.dropLast()))
            XCTAssertEqual(try frame.payload(HostRequest.self), request)
        }
    }

    func testEnvironmentEventsRoundTrip() throws {
        var window = TmuxWindow(id: "@2", sessionID: "$1", sessionName: "work", index: 1, name: "fish", paneTitle: "~/w", path: "/w",
                                command: "fish", isActive: true, paneCount: 2, hasBell: false, sessionActivity: 7, agent: "claude",
                                storedBrowser: StoredBrowser(tabURLs: ["https://a"], activeTab: 0, window: "@2"), openRequests: ["https://b"])
        window.topicID = "t1"
        window.savedSessionID = "s1"
        window.legacyLockOrder = 1.5
        window.layout = "abcd,120x40,0,0"
        let pane = TmuxPane(id: "%3", windowID: "@2", index: 1, isActive: true, title: "t", path: "/w", command: "node",
                            agent: "", agentStatus: "", unread: true, tty: "/dev/pts/1")
        var record = TopicRecord(id: "t1", title: "Topic")
        record.isUnread = true
        let changes: [EnvironmentChange] = [
            .session("$1", EnvironmentSession(windows: [window], panes: [pane])), .session("$9", nil),
            .topic("t1", record), .topic("t2", nil), .openPlaces, .benchLine(2.5), .benchLine(nil),
            .boardSessions([BoardSession(id: "s1", order: 2, session: .object(["name": .string("work"), "directory": .string("/w")]))]),
            .server(EnvironmentServer(isRunning: false, home: "/home/u", hostName: "box")),
        ]
        let line = try ProtocolLine.item(id: 1, EnvironmentItem(changes: changes))
        let decoded = try XCTUnwrap(try ProtocolFrame.decode(line.dropLast())).payload(EnvironmentItem.self)
        XCTAssertEqual(decoded.changes.map(\.key), changes.map(\.key))
        guard case .session(_, let session?) = decoded.changes[0] else { return XCTFail("no session") }
        XCTAssertEqual(session.panes, [pane])
        XCTAssertEqual(session.windows.first?.id, window.id)
        XCTAssertEqual(session.windows.first?.topicID, "t1")
        XCTAssertNil(session.windows.first?.legacyLockOrder, "the Host imports an older Muxify's Lock itself, so the option stays off the wire")
        XCTAssertEqual(session.windows.first?.storedBrowser, window.storedBrowser)
        XCTAssertEqual(session.windows.first?.openRequests, ["https://b"])
        XCTAssertEqual(decoded.changes[2], .topic("t1", record))
        XCTAssertEqual(decoded.changes[5], .benchLine(2.5))
        XCTAssertEqual(decoded.changes[6], .benchLine(nil), "a null order is an event of its own: no line is stored")
        XCTAssertEqual(decoded.changes[7], changes[7], "the Board Sessions come whole, with their Remembered Sessions")
        XCTAssertEqual(decoded.changes[8], changes[8])
        func text(_ change: EnvironmentChange) throws -> String {
            String(decoding: try JSONEncoder().encode(change), as: UTF8.self)
        }
        XCTAssertEqual(try text(.benchLine(2.5)), #"{"bench_line":2.5}"#)
        XCTAssertEqual(try text(.benchLine(nil)), #"{"bench_line":null}"#)
        XCTAssertEqual(EnvironmentChange.benchLine(1).key, "bench_line")
    }

    /// ADR 0140: a key goes out only through `KeyedEnvironmentItem`. The plain form of an event that holds a key is the bytes
    /// of the event with none, and the keyed form decodes into the same events, with their keys.
    func testAnEnvironmentEventCarriesItsSortKeyOnlyInTheKeyedForm() throws {
        var record = TopicRecord(id: "t1", title: "Ship")
        record.order = 1
        var keyed = record
        keyed.sortKey = SortKey("3k")
        let session = BoardSession(id: "s1", order: 2, session: .object(["name": .string("work")]))
        let keyedSession = BoardSession(id: "s1", order: 2, sortKey: SortKey("4a"), session: session.session)
        func text(_ item: some Encodable) throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return String(decoding: try encoder.encode(item), as: UTF8.self)
        }

        let withKeys: [EnvironmentChange] = [.topic("t1", keyed), .topic("t2", nil), .benchLine(2.5, key: SortKey("4")), .benchLine(nil),
                                             .boardSessions([keyedSession])]
        let without: [EnvironmentChange] = [.topic("t1", record), .topic("t2", nil), .benchLine(2.5), .benchLine(nil), .boardSessions([session])]
        XCTAssertEqual(try text(EnvironmentItem(changes: withKeys)), try text(EnvironmentItem(changes: without)),
                       "a client that did not declare sort-keys gets the bytes it always got")
        XCTAssertFalse(try text(EnvironmentItem(changes: withKeys)).contains("sort_key"))

        let onWire = try text(KeyedEnvironmentItem(changes: withKeys))
        XCTAssertTrue(onWire.contains(#""bench_line":2.5,"sort_key":"4""#), onWire)
        XCTAssertEqual(onWire.components(separatedBy: "sort_key").count - 1, 3, "a record, the line and a Board Session; no key for a null line or a gone record")
        let decoded = try JSONDecoder().decode(EnvironmentItem.self, from: Data(onWire.utf8)).changes
        XCTAssertEqual(decoded, withKeys, "the Mac reads the keys back")
        XCTAssertEqual(try JSONDecoder().decode(EnvironmentItem.self, from: Data(try text(EnvironmentItem(changes: without)).utf8)).changes, without)
    }

    func testAKeyThatIsNotAKeyReadsAsNoKeyAndTheCardKeepsItsOrder() throws {
        let item = Data(#"{"changes":[{"topic":"t1","value":{"id":"t1","order":1,"sort_key":"not a key!"}},{"bench_line":2,"sort_key":7},{"board_sessions":[{"id":"s","order":3,"sort_key":""}]}]}"#.utf8)
        let changes = try JSONDecoder().decode(EnvironmentItem.self, from: item).changes
        guard case .topic(_, let record?) = changes[0], case .benchLine(_, let line) = changes[1], case .boardSessions(let sessions) = changes[2] else {
            return XCTFail("the item did not decode: \(changes)")
        }
        XCTAssertEqual([record.sortKey, line, sessions[0].sortKey], [nil, nil, nil], "a key that does not parse reads as none, so the sort reads the order")
        XCTAssertEqual([record.order, sessions[0].order], [1, 3])
    }

    func testAnOlderMacGetsTheLockOrderOnEachWindowOfALiveBoardSessionAndTheMacReadsTheSameSession() throws {
        let windows = [TmuxWindow.fixture(id: "@2", sessionID: "$1"), .fixture(id: "@3", sessionID: "$1", index: 1)]
        let plain = try JSONEncoder().encode(EnvironmentChange.session("$1", EnvironmentSession(windows: windows, panes: [])))
        let older = try JSONEncoder().encode(EnvironmentChange.session("$1", EnvironmentSession(windows: windows, panes: [], lockOrder: 2.5)))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: older) as? [String: Any])
        let sent = (object["value"] as? [String: Any])?["windows"] as? [[String: Any]]
        XCTAssertEqual(sent?.map { $0["lock_order"] as? Double }, [2.5, 2.5])
        XCTAssertEqual(sent?.map { $0["id"] as? String }, ["@2", "@3"], "each Window keeps its own keys beside lock_order")
        XCTAssertEqual(try JSONDecoder().decode(EnvironmentChange.self, from: older), try JSONDecoder().decode(EnvironmentChange.self, from: plain),
                       "a Mac that reads the Board Sessions decodes the same Session")
    }

    func testAWindowFromAnOlderHostWithALockOrderStillDecodes() throws {
        let line = #"{"session":"$1","value":{"windows":[{"id":"@2","session_id":"$1","lock_order":1.5}],"panes":[]}}"#
        let change = try JSONDecoder().decode(EnvironmentChange.self, from: Data(line.utf8))
        guard case .session(_, let session?) = change else { return XCTFail("no session") }
        XCTAssertEqual(session.windows.map(\.id), ["@2"])
        XCTAssertNil(session.windows.first?.legacyLockOrder)
    }

    func testAFrameIsOneLineEvenWhenItsStringsHoldNewlines() throws {
        let line = ProtocolLine.error(id: 1, ProtocolError(.failed, "one\ntwo\r\nthree"))
        XCTAssertEqual(line.filter { $0 == UInt8(ascii: "\n") }.count, 1)
        XCTAssertEqual(try XCTUnwrap(try ProtocolFrame.decode(line.dropLast())).outcome(ProtocolEmpty.self),
                       .failure(ProtocolError(.failed, "one\ntwo\r\nthree")))
    }

    func testUnknownKeysAreIgnoredAndAnUnknownCodeReadsAsFailed() throws {
        let hello = try XCTUnwrap(try ProtocolFrame.decode(Data(#"{"id":0,"kind":"hello","later":true,"hello":{"protocol":3,"min_protocol":1,"build":"b","capabilities":["x"],"later":{}}}"#.utf8)))
        XCTAssertEqual(try hello.payload(ProtocolHello.self), ProtocolHello(protocolVersion: 3, minProtocol: 1, build: "b", capabilities: ["x"]))
        let request = try XCTUnwrap(try ProtocolFrame.decode(Data(#"{"id":1,"kind":"request","request":{"ping":{"later":1},"later":{}}}"#.utf8)))
        XCTAssertEqual(try request.payload(HostRequest.self), .ping)
        let end = try XCTUnwrap(try ProtocolFrame.decode(Data(#"{"id":1,"kind":"end","end":{"error":{"code":"later","message":"m"}}}"#.utf8)))
        XCTAssertEqual(end.outcome(ProtocolEmpty.self), .failure(ProtocolError(.failed, "m")))
        XCTAssertNil(try ProtocolFrame.decode(Data(#"{"id":1,"kind":"later"}"#.utf8)), "a kind this build does not know is skipped")
        XCTAssertThrowsError(try ProtocolFrame.decode(Data(#"{"kind":"end"}"#.utf8)), "a line with no id is not a frame")
    }

    func testTheRequestCapabilityIsPinned() throws {
        func text(_ line: Data) -> String { String(decoding: line, as: UTF8.self) }
        XCTAssertEqual(HostProtocol.capabilities, ["request", "snapshot", "topic-detail", "ranked-session-paths", "browser-tabs", "status-line",
                                                   "board", "go-to", "bench-line", "conversation", "approvals", "git-parts", "turn-spans", "topic-windows", "new-session-path", "agent-phase",
                                                   "subagents", "tasks", "sort-keys", "say-request", "kill-pane", "edit-tabs", "reopen-tabs", "place-after"])
        let request = HostRequest.environment(EnvironmentRequest(.create(title: "T"), request: Self.requestID))
        let line = text(try ProtocolLine.request(id: 1, request))
        XCTAssertEqual(line, #"{"id":1,"kind":"request","request":{"environment":{"command":{"create":{"title":"T"}},"request":"3f2b8c1e-7a4d-4e9b-9c0a-5d6e7f8a9b0c","version":2}}}"# + "\n")
        XCTAssertEqual(try XCTUnwrap(try ProtocolFrame.decode(Data(line.dropLast().utf8))).payload(HostRequest.self), request)
        XCTAssertEqual(request.capability, .request)
        XCTAssertNil(HostRequest.environment(EnvironmentRequest(.create(title: "T"))).capability, "an environment request with no id is protocol 1's base")
        XCTAssertThrowsError(try JSONDecoder().decode(EnvironmentRequest.self, from: Data(#"{"version":2,"command":{"list":{}},"request":"x"}"#.utf8)),
                             "a Request id is a UUID")

        let same = PendingRequest(EnvironmentRequest(.create(title: "T"), request: Self.requestID))
        XCTAssertEqual(same, PendingRequest(EnvironmentRequest(.create(title: "T"), request: Self.requestID)))
        XCTAssertEqual(same?.verb, "environment create")
        XCTAssertNotEqual(same?.arguments, PendingRequest(EnvironmentRequest(.create(title: "U"), request: Self.requestID))?.arguments)
        XCTAssertNotEqual(same?.arguments, PendingRequest(EnvironmentRequest(.create(title: "T"), target: .topic(.id("t")), request: Self.requestID))?.arguments)
        let panes: Set<PaneID> = [PaneID(rawValue: "%1")!, PaneID(rawValue: "%2")!, PaneID(rawValue: "%3")!]
        XCTAssertEqual(PendingRequest(EnvironmentRequest(.killWindow, expectedPaneIDs: panes, request: Self.requestID))?.arguments,
                       #"{"caller":null,"command":{"kill_window":{}},"expected_pane_ids":["%1","%2","%3"],"expected_session_ids":null,"target":null}"#,
                       "a set of Panes is in one order")
    }

    func testTheRecreateWorktreesKeyIsOptionalAndCountsInTheRequestsFingerprint() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let consenting = EnvironmentRequest(.reopen, target: .topic(.id("t")), recreateWorktrees: true)
        let line = String(decoding: try encoder.encode(consenting), as: UTF8.self)
        XCTAssertEqual(line, #"{"command":{"reopen":{}},"recreate_worktrees":true,"target":{"topic":{"id":"t"}},"version":2}"#)
        XCTAssertEqual(try JSONDecoder().decode(EnvironmentRequest.self, from: Data(line.utf8)), consenting)

        let plain = EnvironmentRequest(.reopen, target: .topic(.id("t")))
        let plainLine = String(decoding: try encoder.encode(plain), as: UTF8.self)
        XCTAssertEqual(plainLine, #"{"command":{"reopen":{}},"target":{"topic":{"id":"t"}},"version":2}"#, "no key unless the person consents")
        XCTAssertFalse(try JSONDecoder().decode(EnvironmentRequest.self, from: Data(plainLine.utf8)).recreateWorktrees)
        XCTAssertFalse(try JSONDecoder().decode(EnvironmentRequest.self, from: Data(#"{"command":{"reopen":{}},"later":1,"version":2}"#.utf8)).recreateWorktrees)

        var asked = plain
        asked.request = Self.requestID
        var consented = consenting
        consented.request = Self.requestID
        let asking = try XCTUnwrap(PendingRequest(asked)), consent = try XCTUnwrap(PendingRequest(consented))
        XCTAssertNotEqual(asking.arguments, consent.arguments, "the same Request id with other consent is a clash")
        XCTAssertFalse(asking.arguments.contains("recreate_worktrees"), "a Request without consent keeps its earlier fingerprint")
    }

    func testTheTopicSubscriptionIsPinned() throws {
        func text(_ line: Data) -> String { String(decoding: line, as: UTF8.self) }
        let request = HostRequest.subscribe(.topic(TopicSubscription(id: "t")))
        let line = text(try ProtocolLine.request(id: 6, request))
        XCTAssertEqual(line, #"{"id":6,"kind":"request","request":{"subscribe":{"topic":{"id":"t"}}}}"# + "\n")
        XCTAssertEqual(try XCTUnwrap(try ProtocolFrame.decode(Data(line.dropLast().utf8))).payload(HostRequest.self), request)
        XCTAssertEqual(request.capability, .topicDetail)

        let item = try Self.topicItem()
        let itemLine = text(try ProtocolLine.item(id: 6, item))
        XCTAssertEqual(itemLine, #"{"id":6,"item":{"topic":{"created_at":"2026-11-16T10:00:00Z","id":"t","label":"Ship","note":null,"#
            + #""sessions":[{"base_name":"game","directory":"/work/game","id":"$1","name":"game/ship","windows":[{"active":true,"id":"@2","#
            + #""index":1,"mark":null,"name":"claude","panes":[{"active":true,"agent":{"conversation":null,"kind":"claude","status":"blocked","#
            + #""unread":true},"command":"claude","id":"%3","index":0,"label":"claude","path":"/work/game","window_id":"@2"}]}],"worktree":null}],"#
            + #""slug":"ship","state":"live","tags":[],"title":"Ship"}},"kind":"item"}"# + "\n")
        XCTAssertEqual(try XCTUnwrap(try ProtocolFrame.decode(Data(itemLine.dropLast().utf8))).payload(TopicDetailItem.self), item)

        let gone = text(try ProtocolLine.item(id: 6, TopicDetailItem.none))
        XCTAssertEqual(gone, #"{"id":6,"item":null,"kind":"item"}"# + "\n")
        XCTAssertEqual(try XCTUnwrap(try ProtocolFrame.decode(Data(gone.dropLast().utf8))).payload(TopicDetailItem.self), .none)
    }

    /// Whether an `item` decodes as one of the protocol's items: a chunk, a `focus` event, a `topic` subscription's
    /// detail or null, or a `snapshot` item.
    private static func decodesAsAnItem(_ frame: ProtocolFrame) -> Bool {
        // `try?` would flatten a null item into a failure.
        do { _ = try frame.payload(ProtocolChunk.self); return true } catch {}
        do { _ = try frame.payload(ConversationItem.self); return true } catch {}
        do { _ = try frame.payload(FocusEvent.self); return true } catch {}
        do { _ = try frame.payload(TopicDetailItem.self); return true } catch {}
        do { _ = try frame.payload(EnvironmentItem.self); return true } catch {}
        do { _ = try frame.payload(EnvironmentShown.self); return true } catch {}
        do { _ = try frame.payload(RepositoryEvent.self); return true } catch {}
        // The old form only encodes, so the readers of the fixtures that hold it are the test's.
        do { _ = try frame.payload(OlderShownRead.self); return true } catch { return false }
    }

    func testTheSnapshotSubscriptionIsPinned() throws {
        func text(_ line: Data) -> String { String(decoding: line, as: UTF8.self) }
        XCTAssertEqual(text(try ProtocolLine.request(id: 6, HostRequest.subscribe(.snapshot))),
                       #"{"id":6,"kind":"request","request":{"subscribe":{"snapshot":{}}}}"# + "\n")
        XCTAssertEqual(HostSubscription.snapshot.capability, .snapshot)
        XCTAssertNil(HostSubscription.environment.capability)
        let first = text(try ProtocolLine.item(id: 6, Self.snapshotItems.first))
        XCTAssertFalse(first.contains("capabilities"), "a snapshot item carries no capabilities: \(first)")
        XCTAssertTrue(first.contains(#""sidebar":{"sessions":true,"topics":true}"#), first)
        for shown in [Self.snapshotItems.first, Self.snapshotItems.later] {
            let line = try ProtocolLine.item(id: 6, shown)
            XCTAssertEqual(try XCTUnwrap(try ProtocolFrame.decode(Data(line.dropLast()))).payload(EnvironmentShown.self), shown)
        }
        var printed = Self.snapshotItems.first
        printed.capabilities = ["request"]
        XCTAssertTrue(text(try ProtocolLine.item(id: 6, printed)).contains(#""capabilities":["request"]"#), "the CLI adds its own")
    }

    func testTheColoursRequestWithAndWithoutAWindowAndTheFocusEventsRoundTrip() throws {
        func text(_ line: Data) -> String { String(decoding: line, as: UTF8.self) }
        let light = ColourProbes.light
        let requests: [(HostRequest, String)] = [
            (.colours(ColoursRequest(light)), ##"{"colours":{"background":"#fbf1c7","foreground":"#3c3836"}}"##),
            (.colours(ColoursRequest(light, window: "@3")), ##"{"colours":{"background":"#fbf1c7","foreground":"#3c3836","window":"@3"}}"##),
            (.colours(ColoursRequest(nil)), #"{"colours":{}}"#),
            (.subscribe(.focus), #"{"subscribe":{"focus":{}}}"#),
        ]
        for (request, pinned) in requests {
            let line = try ProtocolLine.request(id: 3, request)
            XCTAssertEqual(text(line), #"{"id":3,"kind":"request","request":"# + pinned + "}\n")
            XCTAssertEqual(try XCTUnwrap(try ProtocolFrame.decode(line.dropLast())).payload(HostRequest.self), request)
            XCTAssertNil(request.capability, "protocol 2's base needs no capability")
        }
        let events: [(FocusEvent, String)] = [
            (.focusChanged(window: "@3"), #"{"id":1,"item":{"focus_changed":"@3"},"kind":"item"}"#),
            (.taken(window: "@4"), #"{"id":1,"item":{"taken":"@4"},"kind":"item"}"#),
        ]
        for (event, pinned) in events {
            let line = try ProtocolLine.item(id: 1, event)
            XCTAssertEqual(text(line), pinned + "\n")
            XCTAssertEqual(try XCTUnwrap(try ProtocolFrame.decode(line.dropLast())).payload(FocusEvent.self), event)
        }
        XCTAssertEqual([FocusEvent.focusChanged(window: "@3").key, FocusEvent.taken(window: "@3").key], ["focus_changed", "taken"],
                       "a newer event replaces an unsent one of its own kind only")
        for broken in [##"{"colours":{"background":"#fbf1c7"}}"##, ##"{"colours":{"background":"fbf1c7","foreground":"#3c3836"}}"##] {
            XCTAssertThrowsError(try JSONDecoder().decode(HostRequest.self, from: Data(broken.utf8)), broken)
        }
    }

    func testTheStatusLineRequestRoundTripsAndNeedsItsCapability() throws {
        for (hidden, pinned) in [(true, #"{"status_line":{"hidden":true}}"#), (false, #"{"status_line":{"hidden":false}}"#)] {
            let request = HostRequest.statusLine(StatusLineRequest(hidden: hidden))
            let line = try ProtocolLine.request(id: 3, request)
            XCTAssertEqual(String(decoding: line, as: UTF8.self), #"{"id":3,"kind":"request","request":"# + pinned + "}\n")
            XCTAssertEqual(try XCTUnwrap(try ProtocolFrame.decode(line.dropLast())).payload(HostRequest.self), request)
            XCTAssertEqual(request.capability, .statusLine)
        }
        XCTAssertTrue(HostProtocol.capabilities.contains("status-line"), "the server declares it")
        XCTAssertEqual(HostProtocol.macCapabilities, ["status-line", "board", "bench-line", "conversation", "approvals", "git-parts", "turn-spans", "topic-windows", "new-session-path", "agent-phase",
                                                      "subagents", "tasks", "sort-keys", "kill-pane", "request", "say-request", "edit-tabs", "reopen-tabs", "place-after"],
                       "the Mac declares it, so the server serves it")
    }

    func testTheBenchLineRequestsAndFailureKindsArePinned() throws {
        for (command, pinned) in [(EnvironmentCommand.unbenchTopic(), #"{"unbench_topic":{}}"#),
                                  (.moveBenchLine(.up), #"{"move_bench_line":{"move":{"up":{}}}}"#),
                                  (.moveBenchLine(.down), #"{"move_bench_line":{"move":{"down":{}}}}"#),
                                  (.moveBenchLine(.top), #"{"move_bench_line":{"move":{"top":{}}}}"#),
                                  (.moveBenchLine(.after(.topic(.id("t1")))),
                                   #"{"move_bench_line":{"move":{"after":{"card":{"topic":{"ref":{"id":"t1"}}}}}}}"#),
                                  (.chooseUnbenched([.topic(.id("t1")), .boardSession("s1")]),
                                   #"{"choose_unbenched":{"cards":[{"topic":{"ref":{"id":"t1"}}},{"board_session":{"id":"s1"}}]}}"#)] {
            let data = try JSONEncoder().encode(command)
            XCTAssertEqual(try JSONDecoder().decode(EnvironmentCommand.self, from: data), command)
            let object = try JSONSerialization.jsonObject(with: data)
            let expected = try JSONSerialization.jsonObject(with: Data(pinned.utf8))
            XCTAssertEqual(NSDictionary(dictionary: object as? [String: Any] ?? [:]), NSDictionary(dictionary: expected as? [String: Any] ?? [:]),
                           pinned)
        }
        XCTAssertEqual(TopicFailure.Kind.cardNotAboveLine.rawValue, "card_not_above_line")
        XCTAssertEqual(TopicFailure.Kind.cardNotBelowLine.rawValue, "card_not_below_line")
        XCTAssertTrue(TopicFailure(kind: .cardNotBelowLine, phase: .nothingChanged, message: "m").isRefusal, "the ledger keeps a refusal")
        XCTAssertEqual(BoardForm(declared: { _ in true }), .sortKeys)
        XCTAssertEqual(BoardForm(declared: { $0 == .benchLine || $0 == .board }), .benchLine)
        XCTAssertEqual(BoardForm(declared: { $0 == .sortKeys }), .withoutBoard, "a put needs the line")
        XCTAssertEqual(BoardForm(declared: { $0 == .board }), .inPlay)
        XCTAssertEqual(BoardForm(declared: { _ in false }), .withoutBoard)
    }

    func testTheGoToRequestsRoundTripAndNeedTheirCapability() throws {
        for (request, pinned) in [(HostRequest.goTo(GoToRequest()), #"{"go_to":{"query":""}}"#),
                                  (.goTo(GoToRequest(query: "mu", currentSession: "api")),
                                   #"{"go_to":{"current_session":"api","query":"mu"}}"#),
                                  (.visitSession(VisitSession(session: "api")), #"{"visit_session":{"session":"api"}}"#)] {
            let line = try ProtocolLine.request(id: 3, request)
            XCTAssertEqual(String(decoding: line, as: UTF8.self), #"{"id":3,"kind":"request","request":"# + pinned + "}\n")
            XCTAssertEqual(try XCTUnwrap(try ProtocolFrame.decode(line.dropLast())).payload(HostRequest.self), request)
            XCTAssertEqual(request.capability, .goTo)
        }
        XCTAssertEqual(try JSONDecoder().decode(HostRequest.self, from: Data(#"{"go_to":{}}"#.utf8)), .goTo(GoToRequest()),
                       "with no key, the list for no query")
        XCTAssertEqual(try JSONDecoder().decode(HostRequest.self, from: Data(#"{"go_to":{"tag":"backend"}}"#.utf8)), .goTo(GoToRequest()),
                       "an older phone's tag filter is ignored (ADR 0132)")
        XCTAssertTrue(HostProtocol.capabilities.contains("go-to"), "the server declares it")
        XCTAssertFalse(HostProtocol.macCapabilities.contains("go-to"), "the Mac builds its own list")
    }

    func testTheConversationFeedsMessagesArePinnedAndNeedTheirCapability() throws {
        func text(_ line: Data) -> String { String(decoding: line, as: UTF8.self) }
        for (request, pinned) in [
            (HostRequest.subscribe(.conversation(ConversationSubscription(.pane("%65")))),
             #"{"subscribe":{"conversation":{"after":null,"have":null,"pane":"%65","watch":false}}}"#),
            (.subscribe(.conversation(ConversationSubscription(.pane("%65"), after: 41, have: "c-1", watch: true))),
             #"{"subscribe":{"conversation":{"after":41,"have":"c-1","pane":"%65","watch":true}}}"#),
            (.subscribe(.conversation(ConversationSubscription(.thread(id: "a1", kind: .codex, parent: "p1"), after: 2, have: "a1"))),
             #"{"subscribe":{"conversation":{"after":2,"have":"a1","thread":{"id":"a1","kind":"codex","parent":"p1"},"watch":false}}}"#),
            (.conversationEntries(ConversationEntriesRequest(conversation: "c-1", .range(from: 10, to: 59))),
             #"{"conversation_entries":{"conversation":"c-1","from":10,"to":59}}"#),
            (.conversationEntries(ConversationEntriesRequest(conversation: "c-1", .whole(index: 7))),
             #"{"conversation_entries":{"conversation":"c-1","index":7,"whole":true}}"#),
            (.say(ConversationSay(conversation: "c-1", text: "go on")), #"{"say":{"conversation":"c-1","text":"go on"}}"#),
        ] {
            let line = try ProtocolLine.request(id: 3, request)
            XCTAssertEqual(text(line), #"{"id":3,"kind":"request","request":"# + pinned + "}\n")
            XCTAssertEqual(try XCTUnwrap(try ProtocolFrame.decode(line.dropLast())).payload(HostRequest.self), request)
            XCTAssertEqual(request.capability, .conversation)
        }
        XCTAssertEqual(try JSONDecoder().decode(HostRequest.self, from: Data(#"{"subscribe":{"conversation":{"pane":"%1"}}}"#.utf8)),
                       .subscribe(.conversation(ConversationSubscription(.pane("%1")))), "after, have and watch have defaults")
        XCTAssertEqual(try JSONDecoder().decode(HostRequest.self, from: Data(#"{"subscribe":{"conversation":{"pane":"%1","later":1}}}"#.utf8)),
                       .subscribe(.conversation(ConversationSubscription(.pane("%1")))), "an unknown key is ignored")
        XCTAssertThrowsError(try JSONDecoder().decode(HostRequest.self, from: Data(#"{"subscribe":{"conversation":{"after":1}}}"#.utf8)),
                             "a subscription names a pane or a thread")

        let thread = ThreadRef(id: "a1", kind: .claude, title: "Find callers")
        let at = Date(timeIntervalSince1970: 1_764_321_000.25)
        for (item, pinned) in [
            (ConversationItem.head(ConversationHead(agent: .claude, id: "c-1", count: 214, status: .blocked)),
             #"{"head":{"agent":"claude","approvals":[],"count":214,"id":"c-1","status":"blocked"}}"#),
            (.head(ConversationHead(agent: .named("membr"), id: "m-1", count: 4, status: nil, verbs: [.answer, .say])),
             #"{"head":{"agent":"membr","approvals":[],"count":4,"id":"m-1","status":null,"verbs":["answer","say"]}}"#),
            (.head(ConversationHead(agent: .named("membr"), id: "m-1", count: 4, status: nil, adapterFailure: "gone", adapterRestarts: true)),
             #"{"head":{"adapter_failure":"gone","adapter_restarts":true,"agent":"membr","approvals":[],"count":4,"id":"m-1","status":null}}"#),
            (.head(ConversationHead(agent: .claude, id: "c-1", count: 214, status: .working, sendOff: "Claude Code shows its agent list")),
             #"{"head":{"agent":"claude","approvals":[],"count":214,"id":"c-1","send_off":"Claude Code shows its agent list","status":"working"}}"#),
            (.head(ConversationHead(agent: .codex, id: "c-1", count: 214, status: .working, autoReview: true)),
             #"{"head":{"agent":"codex","approvals":[],"auto_review":true,"count":214,"id":"c-1","status":"working"}}"#),
            (.head(ConversationHead(agent: nil, id: nil, count: 0, status: nil)),
             #"{"head":{"agent":null,"approvals":[],"count":0,"id":null,"status":null}}"#),
            (.entry(ConversationEntry(entry: Entry(index: 5, at: at, role: .toolCall, tool: "Agent", text: "{}", call: "t1", threads: [thread], turn: 2))),
             #"{"entry":{"at":"2025-11-28T09:10:00.250Z","call":"t1","index":5,"role":"tool_call","text":"{}","thread":{"id":"a1","kind":"claude","title":"Find callers"},"threads":[{"id":"a1","kind":"claude","title":"Find callers"}],"tool":"Agent","turn":2}}"#),
            (.entry(ConversationEntry(entry: Entry(index: 12, at: nil, role: .toolCall, tool: "spawn", text: "{}", call: "t2",
                                                   threads: [thread, ThreadRef(id: "a2", kind: .named("membr"), title: "")], turn: 2))),
             #"{"entry":{"call":"t2","index":12,"role":"tool_call","text":"{}","thread":{"id":"a1","kind":"claude","title":"Find callers"},"threads":[{"id":"a1","kind":"claude","title":"Find callers"},{"id":"a2","kind":"membr","title":""}],"tool":"spawn","turn":2}}"#),
            (.entry(ConversationEntry(entry: Entry(index: 6, at: nil, role: .user, text: "[summary]", meta: .compactSummary, turn: 1), clipped: 9000)),
             #"{"entry":{"clipped":9000,"index":6,"meta":"compact_summary","role":"user","text":"[summary]","turn":1}}"#),
            (.entry(ConversationEntry(entry: Entry(index: 7, at: nil, role: .command, text: "! git status -sb", turn: 3))),
             #"{"entry":{"index":7,"role":"command","text":"! git status -sb","turn":3}}"#),
            (.entry(ConversationEntry(entry: Entry(index: 8, at: nil, role: .commandOutput, text: "On branch master", turn: 3))),
             #"{"entry":{"index":8,"role":"command_output","text":"On branch master","turn":3}}"#),
            (.entry(ConversationEntry(entry: Entry(index: 9, at: nil, role: .notice, text: "done",
                                                   notice: Entry.Notice(status: "completed", summary: "Agent finished", toolUses: 3, durationMs: 90_000), turn: 3))),
             #"{"entry":{"index":9,"notice":{"duration_ms":90000,"status":"completed","summary":"Agent finished","tool_uses":3},"role":"notice","text":"done","turn":3}}"#),
            (.entry(ConversationEntry(entry: Entry(index: 10, at: nil, role: .notice, text: "", notice: Entry.Notice(summary: "Task ended"), turn: 3))),
             #"{"entry":{"index":10,"notice":{"summary":"Task ended"},"role":"notice","text":"","turn":3}}"#),
            (.entry(ConversationEntry(entry: Entry(index: 11, at: nil, role: .notice, text: "", notice: Entry.Notice(summary: "Agent done", taskID: "a1"), turn: 3))),
             #"{"entry":{"index":11,"notice":{"summary":"Agent done","task_id":"a1"},"role":"notice","text":"","turn":3}}"#),
            (.threadActivity(ThreadActivity(thread: "a1", tools: 2)), #"{"thread_activity":{"thread":"a1","tools":2}}"#),
            (.subagents([Subagent(thread: "a1", title: "Find callers", name: "Explore", running: true, tools: 2, now: .init(tool: "Bash", summary: "make test")),
                         Subagent(thread: "b2", parent: "a1", title: "Read the parser", name: "general-purpose", running: false, tools: 5)]),
             #"{"subagents":[{"name":"Explore","now":{"summary":"make test","tool":"Bash"},"running":true,"thread":"a1","title":"Find callers","tools":2},"#
                + #"{"name":"general-purpose","parent":"a1","running":false,"thread":"b2","title":"Read the parser","tools":5}]}"#),
            (.tasks([BackgroundTask(id: "bsh1", kind: .shell, title: "make test"),
                     BackgroundTask(id: "mon1", owner: "a1", kind: .monitor, title: "Watch the log")]),
             #"{"tasks":[{"id":"bsh1","kind":"shell","title":"make test"},{"id":"mon1","kind":"monitor","owner":"a1","title":"Watch the log"}]}"#),
            (.tasks([]), #"{"tasks":[]}"#),
            (.marker(Marker(before: 6, kind: .compacted)), #"{"marker":{"before":6,"kind":"compacted"}}"#),
            (.marker(Marker(before: 9, kind: .apiError)), #"{"marker":{"before":9,"kind":"api_error"}}"#),
        ] {
            let line = try ProtocolLine.item(id: 4, item)
            XCTAssertEqual(text(line), #"{"id":4,"item":"# + pinned + #","kind":"item"}"# + "\n")
            XCTAssertEqual(try XCTUnwrap(try ProtocolFrame.decode(line.dropLast())).payload(ConversationItem.self), item)
        }
        let old = try JSONDecoder().decode(ConversationEntry.self, from: Data(#"{"index":5,"role":"tool_call","text":"{}","thread":{"id":"a1","kind":"claude","title":"x"},"turn":2}"#.utf8))
        XCTAssertEqual(old.entry.threads, [ThreadRef(id: "a1", kind: .claude, title: "x")], "a Host from before threads sends only thread")
        XCTAssertTrue(HostProtocol.capabilities.contains("conversation"), "the server declares it")
        XCTAssertTrue(HostProtocol.macCapabilities.contains("conversation"), "the Mac declares it, as the Chat View reads conversations")
    }

    func testAnUnknownRequestCaseThrowsUnsupported() {
        XCTAssertThrowsError(try JSONDecoder().decode(HostRequest.self, from: Data(#"{"frob":{}}"#.utf8))) { error in
            XCTAssertEqual((error as? ProtocolError)?.code, .unsupported)
        }
    }

    /// `effects` and `description` came after the first Approval frames: an Option without them reads as one with none, and
    /// one with none is written without them.
    func testAnOptionWithoutEffectsOrDescriptionReadsAndWritesAsBefore() throws {
        let before = #"{"confirm":true,"id":"always","label":"Always allow…","style":"normal","takes_text":false,"to_terminal":false}"#
        let option = try JSONDecoder().decode(Approval.Option.self, from: Data(before.utf8))
        XCTAssertEqual(option.effects, [])
        XCTAssertEqual(option.description, "")
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        XCTAssertEqual(String(decoding: try encoder.encode(option), as: UTF8.self), before)
        var with = option
        with.effects = ["Allow edits without asking for this session"]
        with.description = "Paint it red"
        XCTAssertTrue(String(decoding: try encoder.encode(with), as: UTF8.self).contains(#""description":"Paint it red""#))
        XCTAssertEqual(try JSONDecoder().decode(Approval.Option.self, from: encoder.encode(with)), with)
    }

    /// `other` came after the first Approval frames: an answer without it reads as one with no typed answers, and one with none
    /// is written without it.
    func testAnAnswerWithoutOtherReadsAndWritesAsBefore() throws {
        let before = #"{"answers":{"0":["1"]},"approval":"q","option":null,"request":null,"text":null}"#
        let answer = try JSONDecoder().decode(ApprovalAnswer.self, from: Data(before.utf8))
        XCTAssertNil(answer.other)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        XCTAssertEqual(String(decoding: try encoder.encode(answer), as: UTF8.self), before)
        var with = answer
        with.other = ["1": "Kiwi, gold"]
        XCTAssertTrue(String(decoding: try encoder.encode(with), as: UTF8.self).contains(#""other":{"1":"Kiwi, gold"}"#))
        XCTAssertEqual(try JSONDecoder().decode(ApprovalAnswer.self, from: encoder.encode(with)), with)
    }

    /// The newest folder holds exactly this release's messages; every folder, this one and those of earlier
    /// releases, decodes.
    func testEveryReleasesFixturesDecode() throws {
        let root = try XCTUnwrap(Bundle.module.url(forResource: "Protocol", withExtension: nil, subdirectory: "Fixtures"))
        let folders = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        XCTAssertEqual(folders.map(\.lastPathComponent).suffix(26), ["1-first-server", "2-phone", "3-colour-reports", "4-status-line",
                                                                      "5-board", "6-go-to", "7-bench-line", "8-conversation", "9-approvals",
                                                                      "10-git-parts", "11-turn-spans", "12-browser-tabs-in-push", "13-topic-windows", "14-new-session-path",
                                                                      "15-agent-phase", "16-subagents", "17-tasks", "18-go-to-path", "19-sort-keys", "20-environment-sort-keys", "21-say-request",
                                                                      "22-kill-pane", "23-edit-tabs", "24-browser-view", "25-reopen-tabs", "26-place-after"])
        for folder in folders {
            let text = try String(contentsOf: folder.appendingPathComponent("frames.jsonl"), encoding: .utf8)
            let lines = text.split(separator: "\n").map { Data($0.utf8) }
            XCTAssertFalse(lines.isEmpty, folder.lastPathComponent)
            for line in lines {
                let frame = try XCTUnwrap(try ProtocolFrame.decode(line), String(decoding: line, as: UTF8.self))
                switch frame.kind {
                case .hello: XCTAssertNoThrow(try frame.payload(ProtocolHello.self))
                case .request: XCTAssertNoThrow(try frame.payload(HostRequest.self))
                case .item: XCTAssertTrue(Self.decodesAsAnItem(frame), String(decoding: line, as: UTF8.self))
                case .end:
                    if case .failure(let error) = frame.outcome(ProtocolEmpty.self) { XCTAssertNotEqual(error.message, "", "\(error)") }
                case .cancel: XCTAssertGreaterThan(frame.id, 0)
                }
            }
            if folder == folders.last {
                XCTAssertEqual(lines, try placeAfterFrames().map { $0.dropLast() }, "the newest fixtures are this release's messages")
                for line in lines[2...4] {
                    XCTAssertEqual(try XCTUnwrap(try ProtocolFrame.decode(line)).payload(HostRequest.self).capabilities, [.request, .placeAfter])
                }
            }
            if folder.lastPathComponent == "25-reopen-tabs" {
                XCTAssertEqual(lines, try reopenTabsFrames().map { $0.dropLast() }, "the closed Tabs still encode as pinned")
                XCTAssertEqual(try XCTUnwrap(try ProtocolFrame.decode(lines[2])).payload(HostRequest.self).capabilities, [.request, .editTabs, .reopenTabs])
            }
            if folder.lastPathComponent == "24-browser-view" {
                XCTAssertEqual(lines, try browserViewFrames().map { $0.dropLast() }, "the Browser's view still encodes as pinned")
                XCTAssertEqual(try XCTUnwrap(try ProtocolFrame.decode(lines[3])).payload(HostRequest.self).capabilities, [.editTabs])
            }
            if folder.lastPathComponent == "23-edit-tabs" {
                XCTAssertEqual(lines, try editTabsFrames().map { $0.dropLast() }, "the edits still encode as pinned")
                XCTAssertEqual(try XCTUnwrap(try ProtocolFrame.decode(lines[2])).payload(HostRequest.self).capabilities, [.request, .editTabs])
                guard case .success(.editedTabs(let edited)) = try XCTUnwrap(try ProtocolFrame.decode(lines[5])).outcome(EnvironmentResponse.self) else {
                    return XCTFail("no edited Tabs")
                }
                XCTAssertEqual(edited.windows.mapValues(\.revision), ["@1": 4, "@2": 1])
                XCTAssertEqual(edited.opened.count, 1)
            }
            if folder.lastPathComponent == "22-kill-pane" {
                XCTAssertEqual(lines, try killPaneFrames().map { $0.dropLast() }, "Close Pane's messages still encode as pinned")
                XCTAssertEqual(try XCTUnwrap(try ProtocolFrame.decode(lines[2])).payload(HostRequest.self).capabilities, [.request, .killPane])
            }
            if folder.lastPathComponent == "21-say-request" {
                XCTAssertEqual(lines, try sayRequestFrames().map { $0.dropLast() }, "the say's messages still encode as pinned")
                let say = String(decoding: lines[2], as: UTF8.self)
                XCTAssertTrue(say.contains(#""request":"3f2b8c1e-7a4d-4e9b-9c0a-5d6e7f8a9b0c""#), say)
                XCTAssertFalse(String(decoding: lines[7], as: UTF8.self).contains(#""say":{"conversation":"m-1","request""#), "an old phone's say has no id")
                XCTAssertEqual(try XCTUnwrap(try ProtocolFrame.decode(lines[3])).outcome(ConversationSaid.self),
                               try XCTUnwrap(try ProtocolFrame.decode(lines[5])).outcome(ConversationSaid.self), "the second send's answer is the first")
                XCTAssertEqual(try XCTUnwrap(try ProtocolFrame.decode(lines[2])).payload(HostRequest.self).capabilities, [.conversation, .sayRequest])
                XCTAssertEqual(try XCTUnwrap(try ProtocolFrame.decode(lines[7])).payload(HostRequest.self).capabilities, [.conversation])
            }
            if folder.lastPathComponent == "20-environment-sort-keys" {
                XCTAssertEqual(lines, try environmentSortKeysFrames().map { $0.dropLast() }, "the sort keys' events still encode as pinned")
                let keyed = String(decoding: lines[3], as: UTF8.self), plain = String(decoding: lines[7], as: UTF8.self)
                XCTAssertTrue(keyed.contains("\"sort_key\":\"3k\"") && keyed.contains("\"sort_key\":\"3z\"") && keyed.contains("\"sort_key\":\"4\""), keyed)
                XCTAssertFalse(plain.contains("sort_key"), "a client without sort-keys gets no key")
                let mac = try XCTUnwrap(try ProtocolFrame.decode(lines[3])).payload(EnvironmentItem.self).changes
                XCTAssertEqual(mac.count, 4)
                guard case .topic(_, let record?) = mac[0], case .benchLine(2, let line) = mac[2], case .boardSessions(let sessions) = mac[3] else {
                    return XCTFail("the keyed item did not decode: \(mac)")
                }
                XCTAssertEqual([record.sortKey, line, sessions.first?.sortKey], [SortKey("3k"), SortKey("4"), SortKey("3z")])
            }
            if folder.lastPathComponent == "19-sort-keys" {
                XCTAssertEqual(lines, try sortKeysFrames().map { $0.dropLast() }, "the sort keys' messages still encode as pinned")
                let keyed = String(decoding: lines[3], as: UTF8.self), plain = String(decoding: lines[8], as: UTF8.self)
                XCTAssertTrue(keyed.contains("\"sort_key\":\"3k\"") && keyed.contains("\"sort_key\":\"4\""), keyed)
                XCTAssertFalse(plain.contains("sort_key"), "a client without sort-keys gets no key")
            }
            if folder.lastPathComponent == "18-go-to-path" {
                XCTAssertEqual(lines, try goToPathFrames().map { $0.dropLast() }, "the Go to rows' messages still encode as pinned")
                let rows = try XCTUnwrap(try ProtocolFrame.decode(lines[3])).outcome(GoToAnswer.self).get().rows
                XCTAssertEqual(rows.map(\.kind), ["topic", "session-path", "session"])
                XCTAssertEqual(rows.map(\.path), [nil, "/home/me/code/music", "/home/me/code/muxify"],
                               "the raw folder, not the ~ form of the detail; none for a Topic")
            }
            if folder.lastPathComponent == "17-tasks" {
                XCTAssertEqual(lines, try tasksFrames().map { $0.dropLast() }, "the tasks' messages still encode as pinned")
            }
            if folder.lastPathComponent == "16-subagents" {
                XCTAssertEqual(lines, try subagentsFrames().map { $0.dropLast() }, "the sub-agents' messages still encode as pinned")
            }
            if folder.lastPathComponent == "15-agent-phase" {
                XCTAssertEqual(lines, try agentPhaseFrames().map { $0.dropLast() }, "the Agent phase's messages still encode as pinned")
                let snapshot = try XCTUnwrap(try ProtocolFrame.decode(lines[3])).payload(EnvironmentShown.self)
                XCTAssertEqual(snapshot.snapshot.sessions.first?.windows.first?.agents?.map(\.phase), [.starting, .running])
                let head = try XCTUnwrap(try ProtocolFrame.decode(lines[5])).payload(ConversationItem.self)
                if case .head(let first) = head { XCTAssertTrue(first.starting) } else { XCTFail("the first item is a head") }
            }
            if folder.lastPathComponent == "14-new-session-path" {
                XCTAssertEqual(lines, try newSessionPathFrames().map { $0.dropLast() }, "the new Session Path's messages still encode as pinned")
            }
            if folder.lastPathComponent == "13-topic-windows" {
                XCTAssertEqual(lines, try topicWindowsFrames().map { $0.dropLast() }, "the topic Windows' messages still encode as pinned")
            }
            if folder.lastPathComponent == "12-browser-tabs-in-push" {
                XCTAssertEqual(lines, try browserTabsPushFrames().map { $0.dropLast() }, "the Browser Tabs' messages still encode as pinned")
                let snapshot = try XCTUnwrap(try ProtocolFrame.decode(lines[3])).payload(EnvironmentShown.self)
                XCTAssertEqual(snapshot.snapshot.sessions.first?.windows.map { $0.browserTabs?.map(\.url) },
                               [["https://github.com/", "https://example.com"], []])
            }
            if folder.lastPathComponent == "11-turn-spans" {
                XCTAssertEqual(lines, try turnSpanFrames().map { $0.dropLast() }, "the turn spans' messages still encode as pinned")
                let range = try XCTUnwrap(try ProtocolFrame.decode(try XCTUnwrap(lines.last)))
                let result = try range.outcome(ConversationEntries.self).get()
                XCTAssertEqual(result.entries.map(\.entry.turn), [1])
                XCTAssertEqual(result.turns?.map(\.end), [.done])
            }
            if folder.lastPathComponent == "10-git-parts" {
                XCTAssertEqual(lines, try gitPartsFrames().map { $0.dropLast() }, "the Git View messages still encode as pinned")
            }
            if folder.lastPathComponent == "9-approvals" {
                XCTAssertEqual(lines, try approvalFrames().map { $0.dropLast() }, "the Approvals' messages still encode as pinned")
            }
            if folder.lastPathComponent == "8-conversation" {
                XCTAssertEqual(lines, try conversationFrames().map { $0.dropLast() }, "the Conversation Feed's messages still encode as pinned")
            }
            if folder.lastPathComponent == "7-bench-line" {
                XCTAssertEqual(lines, try benchLineFrames().map { $0.dropLast() }, "the Bench line's messages still encode as pinned")
            }
            if folder.lastPathComponent == "1-first-server" {
                XCTAssertEqual(lines, try firstServersFrames().map { $0.dropLast() }, "the first server's messages still encode as pinned")
            }
            if folder.lastPathComponent == "2-phone" {
                XCTAssertEqual(lines, try phonesFrames().map { $0.dropLast() }, "the phone's messages still encode as pinned")
            }
            if folder.lastPathComponent == "3-colour-reports" {
                XCTAssertEqual(lines, try colourReportsFrames().map { $0.dropLast() }, "protocol 2's messages still encode as pinned")
            }
            if folder.lastPathComponent == "6-go-to" {
                // Tags are gone (ADR 0132): a row's `tags` is always `[]`, and the Tag requests and answers (lines 5 to 8) have
                // no encoder now; they stay in the fixture and still decode. A row's `path` came later (`18-go-to-path`).
                let released = lines.enumerated().filter { ![4, 5, 6, 7].contains($0.offset) }.map {
                    Data(String(decoding: $0.element, as: UTF8.self)
                        .replacingOccurrences(of: #""tags":\[\{"marks":\[[0-9,]*\],"text":"[^"]*"\}\]"#, with: #""tags":[]"#, options: .regularExpression).utf8)
                }
                let encoded = try goToFrames().map {
                    Data(String(decoding: $0.dropLast(), as: UTF8.self)
                        .replacingOccurrences(of: #","path":(null|"[^"]*")"#, with: "", options: .regularExpression).utf8)
                }
                XCTAssertEqual(released, encoded, "the Go to messages still encode as pinned")
                XCTAssertEqual(try XCTUnwrap(try ProtocolFrame.decode(lines[3])).outcome(GoToAnswer.self).get().rows.compactMap(\.path), [],
                               "an older Host's rows have no path, and read as rows with no folder")
            }
            if folder.lastPathComponent == "5-board" {
                // The Guest mark is gone from the domain, so the Host sends `"guest":false` where the released frame had
                // `true`; the key itself stays (ADR 0086, rule 1).
                let released = lines.map { Data(String(decoding: $0, as: UTF8.self).replacingOccurrences(of: #""guest":true"#, with: #""guest":false"#).utf8) }
                XCTAssertEqual(released, try boardFrames().map { $0.dropLast() }, "the Board's messages still encode as pinned")
            }
            if folder.lastPathComponent == "4-status-line" {
                XCTAssertEqual(lines, try statusLineFrames().map { $0.dropLast() }, "the status line's messages still encode as pinned")
            }
        }
    }

    // MARK: - Lines

    func testTheReaderSkipsShellOutputBeforeTheMagicLine() throws {
        var reader = ProtocolLineReader(awaitingMagic: true)
        XCTAssertEqual(try reader.feed(Data("Welcome to fish\r\nlast login\nMUXIFY-PRO".utf8)), [])
        XCTAssertEqual(try reader.feed(Data("TOCOL\r\n{\"a\":1}\n\n{\"b\"".utf8)), [Data(#"{"a":1}"#.utf8)])
        XCTAssertEqual(try reader.feed(Data(":2}\n".utf8)), [Data(#"{"b":2}"#.utf8)])
        XCTAssertNil(reader.endFailure)
    }

    func testTheReaderFailsWithTheByteCountAndFirstLineWhenTheMagicLineIsLateOrMissing() throws {
        var missing = ProtocolLineReader(awaitingMagic: true)
        XCTAssertEqual(try missing.feed(Data("bash: muxify: command not found\nbye".utf8)), [])
        XCTAssertEqual(missing.endFailure, .noMagicLine(printed: 35, firstLine: "bash: muxify: command not found"))

        let line = String(repeating: "x", count: 1023) + "\n"
        var exactly = ProtocolLineReader(awaitingMagic: true)
        XCTAssertEqual(try exactly.feed(Data((String(repeating: line, count: 64) + "MUXIFY-PROTOCOL\n{}\n").utf8)), [Data("{}".utf8)],
                       "64 KiB of shell output is skipped")
        var late = ProtocolLineReader(awaitingMagic: true)
        XCTAssertThrowsError(try late.feed(Data(("motd\n" + String(repeating: line, count: 64) + "MUXIFY-PROTOCOL\n").utf8))) { error in
            XCTAssertEqual(error as? ProtocolLineReader.Failure, .noMagicLine(printed: 5 + 64 * 1024, firstLine: "motd"))
        }
        var endless = ProtocolLineReader(awaitingMagic: true)
        XCTAssertThrowsError(try endless.feed(Data(repeating: UInt8(ascii: "y"), count: 64 * 1024 + 100))) { error in
            XCTAssertEqual(error as? ProtocolLineReader.Failure, .noMagicLine(printed: 64 * 1024 + 100, firstLine: String(repeating: "y", count: 200)))
        }
    }

    func testALineOverTheLimitIsAProtocolError() throws {
        var reader = ProtocolLineReader(awaitingMagic: false, maxFrameBytes: 8)
        XCTAssertEqual(try reader.feed(Data("12345678\n".utf8)), [Data("12345678".utf8)])
        XCTAssertThrowsError(try reader.feed(Data("123456789\n".utf8)))
        var partial = ProtocolLineReader(awaitingMagic: false, maxFrameBytes: 8)
        XCTAssertThrowsError(try partial.feed(Data("1234567890".utf8)), "a long line fails before its newline comes")
    }

    // MARK: - The writer queue

    func testANewerEventReplacesAnUnsentOneWithTheSameKey() {
        var queue = ProtocolWriterQueue(capacity: 3)
        XCTAssertEqual(queue.pushEvent(Data("a1".utf8), request: 1, key: "session $1"), .queued)
        XCTAssertEqual(queue.pushEvent(Data("b1".utf8), request: 1, key: "topic t"), .queued)
        XCTAssertEqual(queue.pushEvent(Data("a2".utf8), request: 1, key: "session $1"), .replaced)
        XCTAssertEqual(queue.pushEvent(Data("other".utf8), request: 2, key: "session $1"), .queued, "another subscription's key is its own")
        queue.pushControl(Data("end".utf8))
        XCTAssertEqual([queue.pop(), queue.pop(), queue.pop(), queue.pop(), queue.pop()],
                       [Data("a2".utf8), Data("b1".utf8), Data("other".utf8), Data("end".utf8), nil])
    }

    func testAFullQueueRefusesANewEventAndItemsButNotControlFrames() {
        var queue = ProtocolWriterQueue(capacity: 2)
        XCTAssertEqual(queue.pushEvent(Data("a".utf8), request: 1, key: "a"), .queued)
        XCTAssertTrue(queue.pushItem(Data("chunk".utf8)))
        XCTAssertEqual(queue.pushEvent(Data("b".utf8), request: 1, key: "b"), .full)
        XCTAssertEqual(queue.pushEvent(Data("a2".utf8), request: 1, key: "a"), .replaced, "replacing needs no room")
        XCTAssertFalse(queue.pushItem(Data("chunk".utf8)))
        queue.pushControl(Data("end".utf8))
        queue.removeEvents(of: 1)
        XCTAssertEqual([queue.pop(), queue.pop(), queue.pop()], [Data("chunk".utf8), Data("end".utf8), nil])
    }

    func testTheClientPicksTheHighestProtocolBothSpeak() {
        XCTAssertEqual(ProtocolClient.pick(1...3, 1...2), 2)
        XCTAssertEqual(ProtocolClient.pick(2...2, 1...4), 2)
        XCTAssertEqual(ProtocolClient.pick(1...1, 1...1), 1)
        XCTAssertNil(ProtocolClient.pick(3...4, 1...2))
        XCTAssertEqual(ProtocolHello(protocolVersion: 3, minProtocol: 2, build: "b").offered, 2...3)
        XCTAssertEqual(ProtocolHello(protocolVersion: 3, build: "b").offered, 3...3)
        XCTAssertNil(ProtocolHello(protocolVersion: 1, minProtocol: 2, build: "b").offered)
    }
}
