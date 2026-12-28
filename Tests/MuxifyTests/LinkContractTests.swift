import AppKit
import Darwin
import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// The link contracts (docs/testing.md, "The fake link keeps the real link's contracts"). Each test is one script on the
/// `EnvironmentLink` interface. It runs on `FakeEnvironmentLink` and on the real link: `LocalEnvironmentLink` on a
/// throwaway tmux server, or `HostEnvironmentLink` through pipes to a Host Server in this process. Each run returns what
/// a store would see, and the two must be equal. A difference is a bug of the fake, unless the real link is wrong.
///
/// Each test names the `EnvironmentEvent` cases it proves in `covers:`. `scripts/check-link-contracts.sh` fails when a
/// case is in no `covers:` list, so a new event comes with its contract.
@MainActor
final class LinkContractTests: XCTestCase {
    private var directory: URL!
    private var server: TmuxServer!
    private var saved: [String: String?] = [:]
    private var processes: [Process] = []
    private var retire: [() -> Void] = []
    private var socket: String { directory.appendingPathComponent("s").path }

    override class func setUp() {
        super.setUp()
        signal(SIGPIPE, SIG_IGN)
    }

    override func setUpWithError() throws {
        _ = try requireTmux()
        _ = NSApplication.shared
        // A short path: a socket path must fit in 104 bytes.
        directory = URL(fileURLWithPath: "/tmp/mxk-" + UUID().uuidString.prefix(8), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        server = TmuxServer(socketPath: socket, configPath: "/dev/null")
        // The links name their server; these send anything that does not to the run directory, never to the user's.
        for name in ["TMUX", "TMUX_PANE", "TMUX_TMPDIR"] { saved[name] = ProcessInfo.processInfo.environment[name] }
        unsetenv("TMUX")
        unsetenv("TMUX_PANE")
        setenv("TMUX_TMPDIR", directory.path, 1)
    }

    override func tearDown() async throws {
        retire.forEach { $0() }
        retire = []
        for process in processes where process.isRunning {
            process.terminate()
            let pid = process.processIdentifier
            if !(await eventually("", timeout: 5, fail: ignoreTheTimeout, until: { kill(pid, 0) != 0 })) { kill(pid, SIGKILL) }
        }
        for process in processes {
            try? (process.standardInput as? Pipe)?.fileHandleForWriting.close()
        }
        processes = []
        if let server, FileManager.default.fileExists(atPath: socket) {
            chmod(socket, 0o700)
            if let actual = try? server.run(["display-message", "-p", "#{socket_path}"]),
               actual.trimmingCharacters(in: .whitespacesAndNewlines) == socket {
                _ = try? server.run(["kill-server"])
            }
        }
        for (name, value) in saved {
            if let value { setenv(name, value, 1) } else { unsetenv(name) }
        }
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: - This Mac's link

    func testANewSubscriberGetsTheRecordsAndTheConfigFirst() async throws {
        try await contract(covers: [.topics, .config], records: [TopicRecord(id: "first", title: "First")]) { side in
            var seen = side.log.lines
            seen.append("on this Mac \(side.link.isOnThisMac), features \(side.link.features.rawValue), "
                        + "publishes \(side.link.publishesChanges)")
            side.link.reloadConfig()
            await side.quiet()
            seen.append("after Reload Config: " + side.log.lines.dropFirst(2).joined(separator: ", "))
            return seen
        }
    }

    func testAViewCommandThatChangesTmuxComesAsAChangeAndTheNextReadHasIt() async throws {
        try await contract(covers: [.changed]) { side in
            try side.newSession("work")
            try await side.connected()
            var seen: [String] = []
            @MainActor func step(_ name: String, _ action: () async throws -> String) async throws {
                side.log.clear()
                let output = try await action()
                await side.changed()
                seen.append("\(name) answered \(output.debugDescription), then \(side.log.distinct)")
                seen += try await shape(side.link.snapshot(updating: nil))
                await side.quiet()
            }
            try await step("new window") {
                try await side.link.view(.newWindow(target: "work", after: false, directory: "/tmp", command: "exec sleep 600"))
            }
            try await step("split") { try await side.link.view(.splitPane(target: "%0", side: .right)) }
            try await step("select pane") { try await side.link.view(.selectPane(target: "%0")) }
            try await step("Unread") { try await side.link.view(.setAgentUnread([PaneUnread(pane: "%2", unread: true)])) }
            try await step("a Session from outside") {
                try side.newSession("other")
                return ""
            }
            try await step("kill a Session") { try await side.link.view(.killSession(session: "other")) }
            return seen
        }
    }

    func testEditsOfTabsAnswerWhatTheWindowsHoldAndComeAsAChange() async throws {
        try await contract(covers: []) { side in
            try side.newSession("work")
            try await side.connected()
            let first = WindowTab(id: UUID(), url: "https://a.test/", title: "A"), second = WindowTab(id: UUID(), url: "https://b.test/")
            var seen = ["takes edits \(side.link.tabWrites == .edits)"], last = 0
            @MainActor func edit(_ window: String, _ edits: TabEdit...) async {
                side.log.clear()
                switch await side.link.editTabs(TabReplicaTestBatch.make(edits, window: window)) {
                case .edited(let edited):
                    // How many writes an edit takes is the server's own matter.
                    seen.append(contentsOf: edited.windows.map { "\($0) holds \($1.urls), newer \($1.revision > last)" }.sorted())
                    last = edited.windows.values.map(\.revision).max() ?? last
                    await side.changed()
                    await side.quiet()
                case .refused: seen.append("refused")
                case .wholeList: seen.append("whole list")
                case .undelivered: seen.append("undelivered")
                }
            }
            await edit("@0", .open([first, second], at: nil))
            let entry = UUID()
            await edit("@0", .close([first.id], entry: entry))
            await edit("@0", .reopen(entry))
            await edit("@0", .close([first.id], entry: entry))
            let read = try await side.link.snapshot(updating: nil).windows[0].storedBrowser.tabs
            seen.append("read \(read.urls), answered \(read.revision == last), same Tab \(read.tabs.first?.id == second.id), \(read.closed.count) closed")
            await edit("@99", .close([first.id], entry: UUID()))
            return seen
        }
    }

    func testAReadListsTheServerAsTmuxDoesAndNoLinkSendsItAsAnEvent() async throws {
        try await contract(covers: [.snapshot]) { side in
            try await side.connected()
            var seen = try await ["no server:"] + shape(side.link.snapshot(updating: nil))
            try side.newSession("work")
            // The Listener attaches to the newest Session; once there, it stays.
            try await side.listening()
            try side.newSession("other")
            try side.splitWindow("work")
            seen += try await ["two Sessions:"] + shape(side.link.snapshot(updating: nil))
            try side.killSession("other")
            try side.killSession("work")
            // The server exits after its last Session.
            await eventually("\(side.name): the server did not exit") { (try? await side.link.snapshot(updating: nil))?.serverRunning == false }
            seen += try await ["none left:"] + shape(side.link.snapshot(updating: nil))
            await side.quiet()
            seen.append(side.log.kinds.contains(.snapshot) ? "a snapshot event came" : "no snapshot event")
            return seen
        }
    }

    /// What the App Harness's verbs change from outside the app: tmux's mark on the Window left, and the Pane options
    /// that an Agent's Extension sets.
    func testAWindowChangeMarksTheWindowLeftAndPaneOptionsReadOnTheirPane() async throws {
        try await contract(covers: []) { side in
            try side.newSession("work")
            try await side.connected()
            _ = try await side.link.view(.newWindow(target: "work", after: false, directory: "/tmp", command: "exec sleep 600"))
            func marks() async throws -> [String] {
                let snapshot = try await side.link.snapshot(updating: nil)
                return snapshot.windows.map { "window \($0.id): active \($0.isActive), last \($0.isLastWindow)" }
                    + snapshot.panes.map { "pane \($0.id): agent \($0.agent), status \($0.agentStatus), unread \($0.unread)" }
            }
            var seen = try await ["a new Window:"] + marks()
            try side.selectWindow("@1")
            seen += try await ["the new Window selected:"] + marks()
            try side.selectWindow("@0")
            seen += try await ["back to the first:"] + marks()
            try side.setPaneOption("%0", "@muxify_agent", "claude")
            try side.setPaneOption("%0", "@muxify_agent_status", "working")
            try side.setPaneOption("%0", Tmux.agentUnreadOption, "1")
            seen += try await ["Agent options set:"] + marks()
            try side.setPaneOption("%0", "@muxify_agent_status", nil)
            seen += try await ["Status unset:"] + marks()
            await side.quiet()
            return seen
        }
    }

    func testACommandOnATargetThatIsGoneFailsAsTmuxFails() async throws {
        try await contract(covers: []) { side in
            try side.newSession("work")
            try await side.connected()
            var seen: [String] = []
            let commands: [ViewCommand] = [
                .killSession(session: "nope"), .killSession(session: "=nope"), .splitPane(target: "%9", side: .right),
                .splitPane(target: "nope:", side: .down), .newWindow(target: "nope", after: false, directory: "/tmp", command: "true"),
                .selectPane(target: "@9"), .setAgentUnread([PaneUnread(pane: "%9", unread: true)]),
            ]
            for command in commands {
                do { seen.append("answered \(try await side.link.view(command).debugDescription)") } catch { seen.append("\(error)") }
            }
            return seen
        }
    }

    func testARequestThatTheStoresServiceRunsChangesTheServerAndTheRecordsAsOnTheRealServer() async throws {
        try await contract(covers: []) { side in
            try side.newSession("work")
            try side.newSession("other")
            try await side.connected()
            let config = Config()
            let service = try XCTUnwrap(side.link.environmentService(sessionPaths: [], topics: config.topics,
                                                                     notifications: config.notifications, worktreesRoot: nil))
            var seen: [String] = []
            @MainActor func records() async throws -> [String] {
                try await side.link.writeTopics { contents in
                    contents.records.map { "record \($0.title ?? "untitled"), \($0.sessions.count) sessions" }
                        + ["\(contents.boardSessions.count) board sessions"]
                }
            }
            @MainActor func step(_ name: String, _ command: EnvironmentCommand, _ target: EnvironmentTarget?,
                                 expectedPaneIDs: Set<PaneID>? = nil) async throws {
                let response = await side.link.run(EnvironmentRequest(command, target: target, expectedPaneIDs: expectedPaneIDs),
                                                   client: nil, local: service)
                let answer = switch response {
                case .changed?: "changed"
                case .failed(let failure)?: "failed \(failure.kind.rawValue)"
                case nil: "no answer"
                default: "another answer"
                }
                await side.quiet()
                let snapshot = try await side.link.snapshot(updating: nil)
                seen.append("\(name): \(answer)")
                seen += shape(snapshot) + snapshot.windows.map { window in
                    "window \(window.id) named \(window.name == "renamed" ? "renamed" : "as made"), topic \(window.topicID == nil ? "none" : "set"), "
                        + "session id \(window.savedSessionID.hasPrefix("tmux:") ? "of the server" : "of a Board Session")"
                }
                seen += try await records()
            }
            try await step("create", .create(title: "Ship it"), nil)
            let topic = try await side.link.writeTopics { $0.records.first?.id ?? "" }
            try await step("new window", .newWindow(command: nil), .window(WindowID(rawValue: "@0")!))
            try await step("move to the Topic", .move(to: .topic(.id(topic))), .session(SessionID(rawValue: "$1")!))
            try await step("remove from the Topic", .removeFromTopic, .session(SessionID(rawValue: "$1")!))
            try await step("unbench", .unbenchTopic(), .session(SessionID(rawValue: "$1")!))
            try await step("rename", .renameWindow(name: "renamed"), .window(WindowID(rawValue: "@0")!))
            try side.splitWindow("@0")
            try await step("kill after a new Pane", .killWindow, .window(WindowID(rawValue: "@0")!),
                           expectedPaneIDs: [PaneID(rawValue: "%0")!])
            try await step("kill", .killWindow, .window(WindowID(rawValue: "@0")!),
                           expectedPaneIDs: [PaneID(rawValue: "%0")!, PaneID(rawValue: "%3")!])
            try await step("kill a Session", .killSession, .session(SessionID(rawValue: "$1")!))
            return seen
        }
    }

    func testAFailedReadComesAsUnreachableAndTheNextGoodReadAsAChange() async throws {
        try await contract(covers: [.unreachable]) { side in
            try side.newSession("work")
            try await side.connected()
            side.log.clear()
            try side.failReads()
            // The publisher reads the whole server every 5 s.
            await eventually("\(side.name): a failed read did not come", timeout: 15) { side.log.kinds.contains(.unreachable) }
            var seen = side.log.events.compactMap { event -> String? in
                guard case .unreachable(let error) = event else { return nil }
                return "unreachable: " + Self.kind(of: error)
            }.prefix(1).map { $0 }
            do { _ = try await side.link.snapshot(updating: nil); seen.append("the read answered") } catch {
                seen.append("the read failed: " + Self.kind(of: error))
            }
            side.log.clear()
            try side.answerReads()
            await eventually("\(side.name): a good read did not come", timeout: 15) { side.log.kinds.contains(.changed) }
            seen.append("then \(side.log.distinct)")
            return seen
        }
    }

    func testAFocusChangeInTheTerminalsSessionAndAnotherScreenThereComeAsEvents() async throws {
        try await contract(covers: [.focusChanged, .windowTaken]) { side in
            try side.newSession("work")
            try await side.connected()
            _ = try await side.link.view(.newWindow(target: "work", after: false, directory: "/tmp", command: "exec sleep 600"))
            let terminal = try await side.attachTerminal(to: "work")
            side.link.updateLocalClient(terminal)
            // The Listener follows the Terminal once a read finds its marker: until then a focus change tells nothing.
            var shown = "@0"
            await eventually("\(side.name): the Listener never told of the Terminal's focus", timeout: 20) {
                shown = shown == "@0" ? "@1" : "@0"
                try? side.selectWindow(shown)
                return side.log.kinds.contains(.focusChanged)
            }
            await side.quiet()
            let terminalShows = try await side.link.snapshot(updating: nil).clients.first { $0.tty == terminal.tty }?.windowID
            let other = terminalShows == "@0" ? "@1" : "@0"
            // Each run arms the Listener after another number of moves: the lines name the Windows by role.
            func named(_ lines: [String]) -> String {
                Array(Set(lines.filter { !$0.hasPrefix("changed") })).sorted().joined(separator: ", ")
                    .replacingOccurrences(of: other, with: "<the other Window>")
            }
            side.log.clear()
            try side.selectWindow(other)
            await eventually("\(side.name): the focus change did not come") { side.log.kinds.contains(.focusChanged) }
            await side.quiet()
            var seen = ["select the other Window: " + named(side.log.lines)]
            side.log.clear()
            try side.attachScreen(to: "work")
            await eventually("\(side.name): the other screen did not take the Window") { side.log.kinds.contains(.windowTaken) }
            await side.quiet()
            seen.append("another screen: " + named(side.log.lines))
            return seen
        }
    }

    func testAWriteOfTheRecordsComesAsTheirEventBeforeItReturns() async throws {
        try await contract(covers: [.topics]) { side in
            try side.newSession("work")
            try await side.connected()
            side.log.clear()
            try await side.link.writeTopics { transaction in
                try transaction.create(TopicRecord(id: "new", title: "New"))
                transaction.lowerBenchLine()
            }
            var seen = ["a write: " + side.log.topics.joined(separator: ", ")]
            side.log.clear()
            try await side.link.writeTopics { _ in }
            seen.append("a write that changes nothing: " + side.log.topics.joined(separator: ", "))
            return seen
        }
    }

    // MARK: - A Host's link

    func testTheHostServersFirstStateComesAsItsFeaturesItsRecordsAChangeAndItsConfig() async throws {
        try await hostContract(covers: [.featuresChanged, .config]) { side in
            var seen = ["before: features \(side.link.features.rawValue), publishes \(side.link.publishesChanges)"]
            try side.serve()
            await eventually("\(side.name): the Host Server did not serve") {
                side.log.kinds.contains(.featuresChanged) && side.log.kinds.contains(.config)
            }
            await side.quiet()
            let kinds = side.log.kinds
            seen.append("served: " + kinds.filter { $0 != .config }.prefix(3).map(\.rawValue).joined(separator: ", "))
            seen.append(side.log.lines.filter { $0.hasPrefix("config") }.joined(separator: ", "))
            seen.append("features \(side.link.features.rawValue), publishes \(side.link.publishesChanges), "
                        + "runs requests \(side.link.runsRequests), remembers Topics \(side.link.remembersTopics)")
            side.log.clear()
            side.link.reloadConfig()
            await side.quiet()
            seen.append("after Reload Config: " + side.log.lines.joined(separator: ", "))
            return seen
        }
    }

    func testAHostServerThatStopsComesAsTheSessionsAgainAndItsLastLine() async throws {
        try await hostContract(covers: [.serverStopped]) { side in
            try side.serve()
            await eventually("\(side.name): the Host Server did not serve") { side.link.features.contains(.topics) }
            await side.quiet()
            side.log.clear()
            side.stopServer()
            await eventually("\(side.name): the stop did not come") { side.log.kinds.contains(.serverStopped) }
            await side.quiet()
            return side.log.lines + ["features \(side.link.features.rawValue), publishes \(side.link.publishesChanges), "
                                     + "runs requests \(side.link.runsRequests), remembers Topics \(side.link.remembersTopics)"]
        }
    }

    func testAHostServerThatCannotRunComesAsServerUnavailableAlone() async throws {
        try await hostContract(covers: [.serverUnavailable], runs: false) { side in
            try side.serve()
            await eventually("\(side.name): no reason came") { side.log.kinds.contains(.serverUnavailable) }
            await side.quiet()
            return side.log.lines
        }
    }

    // MARK: - Running a contract

    /// Runs `script` on the fake link and on `LocalEnvironmentLink` over this test's tmux server, each subscribed
    /// from its start with Topic records `records`, and checks that both saw the same. `covers` is for the lint.
    private func contract(covers: [EventKind], records: [TopicRecord] = [],
                          _ script: @MainActor (LocalSide) async throws -> [String]) async throws {
        var seen: [String: [String]] = [:]
        for name in ["fake", "real"] {
            let paths = MuxifyPaths(environment: ["XDG_STATE_HOME": directory.appendingPathComponent("\(name)-state").path],
                                    home: "/nonexistent")
            let topics = TopicStore(paths: paths)
            if !records.isEmpty { try topics.write { transaction in for record in records { try transaction.create(record) } } }
            let side = name == "fake" ? LocalSide(fake: topics, socket: socket) : LocalSide(real: topics, server: server, test: self)
            seen[name] = try await script(side)
            side.retire()
        }
        XCTAssertEqual(seen["fake"], seen["real"], "the fake link differs from LocalEnvironmentLink")
        if seen["fake"] != seen["real"] {
            print("fake:\n  " + (seen["fake"] ?? []).joined(separator: "\n  "))
            print("real:\n  " + (seen["real"] ?? []).joined(separator: "\n  "))
        }
    }

    /// Runs `script` on the fake link of a Host and on `HostEnvironmentLink`, whose Host Server runs here on this test's
    /// tmux server, or, without `runs`, exits at once with 127 as when no Host CLI is found.
    private func hostContract(covers: [EventKind], runs: Bool = true, _ script: @MainActor (HostSide) async throws -> [String]) async throws {
        var seen: [String: [String]] = [:]
        for name in ["fake", "real"] {
            let paths = MuxifyPaths(environment: ["XDG_STATE_HOME": directory.appendingPathComponent("\(name)-state").path],
                                    home: directory.path)
            let side = name == "fake" ? HostSide(fake: TopicStore(paths: paths), runs: runs)
                : HostSide(real: paths, server: server, runs: runs)
            try side.link.connect()
            seen[name] = try await script(side)
            side.retire()
        }
        XCTAssertEqual(seen["fake"], seen["real"], "the fake link differs from HostEnvironmentLink")
        if seen["fake"] != seen["real"] {
            print("fake:\n  " + (seen["fake"] ?? []).joined(separator: "\n  "))
            print("real:\n  " + (seen["real"] ?? []).joined(separator: "\n  "))
        }
    }

    /// What a store reads of the server: the ids and what tmux changes, without what differs from run to run.
    private func shape(_ snapshot: TmuxSnapshot) -> [String] {
        let serverID = snapshot.serverID.map { $0.range(of: #"^\d+:\d+$"#, options: .regularExpression) != nil ? "<pid>:<start>" : $0 }
        var lines = ["running \(snapshot.serverRunning), id \(serverID ?? "none"), last window \(snapshot.lastWindowID ?? "none"), "
                     + "own client \(snapshot.ownClientTTY == nil ? "none" : "named")"]
        lines += snapshot.windows.map { window in
            "window \(window.id) of \(window.sessionID) \(window.sessionName) at \(window.index): active \(window.isActive), "
                + "\(window.paneCount) panes, active pane \(window.activePaneID), zoomed \(window.isZoomed), "
                + "stamped \(!window.sourceID.isEmpty)"
        }
        lines += snapshot.panes.map { pane in
            "pane \(pane.id) of \(pane.windowID) at \(pane.index): active \(pane.isActive), unread \(pane.unread)"
        }
        lines += snapshot.clients.map { client in
            "client in \(client.sessionID) \(client.windowID): control \(client.isControl), ignores size \(client.ignoresSize), "
                + "tty \(!client.tty.isEmpty)"
        }.sorted()
        return lines
    }

    fileprivate static func kind(of error: Error) -> String {
        switch error as? TmuxError {
        case .serverFailed(_, let status, let stderr)?:
            "serverFailed \(status) " + (stderr.hasPrefix("error connecting to ") ? "error connecting" : stderr)
        case let other?: "\(other)"
        case nil: "\(error)"
        }
    }

    // MARK: - The sides

    /// The kinds of `EnvironmentEvent`, which `covers:` names. The switch in `kind` makes a new case of the event a
    /// build error here until it has a kind; the lint then wants its contract.
    enum EventKind: String {
        case topics, snapshot, changed, unreachable, featuresChanged, serverStopped, serverUnavailable, config, focusChanged,
             windowTaken
    }

    /// Every event a link sent since its subscription or the last `clear`, and each as a line that holds what a store
    /// reads of it.
    @MainActor
    final class EventLog {
        private(set) var events: [EnvironmentEvent] = []

        func add(_ event: EnvironmentEvent) { events.append(event) }
        func clear() { events = [] }

        var kinds: [EventKind] { events.map(Self.kind) }
        var lines: [String] { events.map(Self.line) }
        /// The lines of the `topics` events only: on a busy Mac a new Session can still make a late `changed`.
        var topics: [String] { events.filter { Self.kind($0) == .topics }.map(Self.line) }
        /// The kinds in order, each once: the real link may send a `changed` for each of several notifications.
        var distinct: String {
            var seen: [String] = []
            for kind in kinds.map(\.rawValue) where !seen.contains(kind) { seen.append(kind) }
            return seen.joined(separator: ", ")
        }

        static func kind(_ event: EnvironmentEvent) -> EventKind {
            switch event {
            case .topics: .topics
            case .snapshot: .snapshot
            case .changed: .changed
            case .unreachable: .unreachable
            case .featuresChanged: .featuresChanged
            case .serverStopped: .serverStopped
            case .serverUnavailable: .serverUnavailable
            case .config: .config
            case .focusChanged: .focusChanged
            case .windowTaken: .windowTaken
            }
        }

        static func line(_ event: EnvironmentEvent) -> String {
            switch event {
            case .topics(let contents):
                "topics [\(contents.records.map(\.id).joined(separator: " "))] bench line \(contents.benchLine.map { String($0.order) } ?? "none"), "
                    + "\(contents.boardSessions.count) board sessions"
            case .snapshot(let snapshot): "snapshot of \(snapshot.windows.count) windows"
            case .changed: "changed"
            case .unreachable(let error): "unreachable: " + LinkContractTests.kind(of: error)
            case .featuresChanged: "features changed"
            case .serverStopped(let lastLine): "server stopped: \(lastLine)"
            case .serverUnavailable(let reason): "server unavailable: \(reason.reason)"
            case .config(.local): "config local"
            case .config(.host(let config)): "config host, text \(config.text ?? "none"), \(config.overrides.count) overrides"
            case .focusChanged(let window): "focus changed \(window)"
            case .windowTaken(let window): "window taken \(window)"
            }
        }
    }

    /// One link to this Mac's server under test, with what changes that server from outside the app.
    @MainActor
    final class LocalSide {
        let name: String
        let link: EnvironmentLink
        let log = EventLog()
        private let fake: FakeTmux?
        private let server: TmuxServer?
        private let socket: String
        private weak var test: LinkContractTests?
        private var subscription: EnvironmentSubscription?
        private var socketMode: mode_t = 0o700

        init(fake topics: TopicStore, socket: String) {
            name = "fake"
            let tmux = FakeTmux()
            fake = tmux
            server = nil
            self.socket = socket
            link = FakeEnvironmentLink.local(tmux: tmux, topics: topics)
            subscribe()
        }

        init(real topics: TopicStore, server: TmuxServer, test: LinkContractTests) {
            name = "real"
            fake = nil
            self.server = server
            socket = server.socketPath
            self.test = test
            link = LocalEnvironmentLink(topics: topics, server: server)
            subscribe()
        }

        private func subscribe() {
            let log = log
            subscription = link.subscribe { log.add($0) }
        }

        func retire() {
            subscription?.cancel()
            link.retire(flushing: [], edits: [])
            link.cleanup()
        }

        /// Connects, and returns once the first read came and the link heard nothing more for a while.
        func connected() async throws {
            try link.connect()
            await changed()
            await quiet()
        }

        /// Waits for a `changed` event.
        func changed() async {
            await eventually("\(name): no change came, only \(log.lines)") { log.kinds.contains(.changed) }
        }

        /// Returns once the link sent nothing for a while: the real link's Listener tells of a change in several
        /// notifications.
        func quiet() async {
            guard server != nil else {
                // The fake sends on the next turn of the main queue.
                await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
                return
            }
            let log = log
            await settled("\(name): the link kept sending") { log.events.map { _ in 0 } }
        }

        /// Returns once the link's Listener is attached, so a read lists it.
        func listening() async throws {
            guard let server else { return }
            await eventually("\(name): the Listener did not attach") {
                ((try? server.run(["list-clients", "-F", "#{client_control_mode}"])) ?? "").contains("1")
            }
        }

        func newSession(_ session: String) throws {
            if let fake {
                fake.newSession(session, path: "/tmp")
                return
            }
            try server?.run(["new-session", "-d", "-s", session, "-x", "80", "-y", "24", "-c", "/tmp", "exec sleep 600"])
            // A Pane that a view command splits off runs this too, not the user's shell.
            try server?.run(["set-option", "-g", "default-command", "exec sleep 600"])
        }

        func splitWindow(_ target: String) throws {
            if let fake {
                _ = try fake.splitWindow(target)
                return
            }
            try server?.run(["split-window", "-t", target, "-c", "/tmp"])
        }

        func selectWindow(_ target: String) throws {
            if let fake { return try fake.selectWindow(target) }
            try server?.run(["select-window", "-t", target])
        }

        /// `set-option -p` on the Pane `target`, or with nil `set-option -pu`.
        func setPaneOption(_ target: String, _ option: String, _ value: String?) throws {
            if let fake { return try fake.setPaneOption(target, option, value) }
            try server?.run(["set-option", value == nil ? "-pu" : "-p", "-t", target, option] + (value.map { [$0] } ?? []))
        }

        func killSession(_ target: String) throws {
            if let fake { return try fake.killSession(target) }
            try server?.run(["kill-session", "-t", target])
        }

        /// The socket refuses this user, so every read fails as a read of a server that cannot be reached.
        func failReads() throws {
            if let fake {
                return fake.failReads(with: .serverFailed(binary: "tmux", status: 1, stderr: "error connecting to \(socket) (Permission denied)"))
            }
            var status = stat()
            guard stat(socket, &status) == 0 else { throw TmuxError.notReady }
            socketMode = status.st_mode & 0o777
            chmod(socket, 0)
        }

        func answerReads() throws {
            if let fake { return fake.answerReads() }
            chmod(socket, socketMode)
        }

        /// A Terminal's tmux Client attaches to `session` on a pty, as Ghostty's does.
        func attachTerminal(to session: String) async throws -> TmuxClient {
            if let fake { return try fake.attachTerminal(to: session) }
            guard let server, let binary = server.binary, let test else { throw TmuxError.notInstalled }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/script")
            process.arguments = ["-q", "/dev/null", binary, "-u", "-S", socket, "attach-session", "-t", session]
            var environment = ProcessInfo.processInfo.environment
            environment["TMUX"] = nil
            environment["TMUX_PANE"] = nil
            environment["TERM"] = "xterm-256color"
            process.environment = environment
            process.standardInput = Pipe()
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            test.processes.append(process)
            var client: TmuxClient?
            await eventually("\(name): the Terminal did not attach", timeout: 8) {
                let lines = (try? server.run(["list-clients", "-F", "#{client_control_mode} #{client_pid} #{client_tty} #{session_id} #{window_id}"])) ?? ""
                client = lines.split(separator: "\n").compactMap { line -> TmuxClient? in
                    let fields = line.split(separator: " ").map(String.init)
                    guard fields.count == 5, fields[0] == "0", let pid = Int(fields[1]) else { return nil }
                    return TmuxClient(tty: fields[2], sessionID: fields[3], windowID: fields[4], pid: pid)
                }.first
                return client != nil
            }
            guard let client else { throw TmuxError.timedOut }
            return client
        }

        /// Another screen's control Client, which sizes its Windows, attaches to `session`, as Muxify Mobile's does.
        func attachScreen(to session: String) throws {
            if let fake { return try fake.attachScreen(to: session) }
            guard let server, let binary = server.binary, let test else { throw TmuxError.notInstalled }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: binary)
            process.arguments = ["-u", "-S", socket, "-C", "attach-session", "-t", session]
            var environment = ProcessInfo.processInfo.environment
            environment["TMUX"] = nil
            environment["TMUX_PANE"] = nil
            process.environment = environment
            process.standardInput = Pipe()
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            test.processes.append(process)
        }
    }

    /// One link to a Host under test, with what its Host Server does.
    @MainActor
    final class HostSide {
        let name: String
        let link: EnvironmentLink
        let log = EventLog()
        private let fake: FakeEnvironmentLink?
        private let real: HostEnvironmentLink?
        private let runs: Bool
        private var subscription: EnvironmentSubscription?
        /// What the Host Server's `config` subscription pushes: the Host's Config path and home, with no Config there.
        private let hostConfig: HostConfig

        init(fake topics: TopicStore, runs: Bool) {
            name = "fake"
            let link = FakeEnvironmentLink.host(topics: topics)
            fake = link
            real = nil
            self.link = link
            self.runs = runs
            hostConfig = HostConfig(path: topics.paths.home + "/.config/muxify/config.yaml", home: topics.paths.home, text: nil, overrides: [])
            subscribe()
        }

        init(real paths: MuxifyPaths, server: TmuxServer, runs: Bool) {
            name = "real"
            fake = nil
            self.runs = runs
            hostConfig = HostConfig(path: paths.home + "/.config/muxify/config.yaml", home: paths.home, text: nil, overrides: [])
            var outputs: [FileHandle] = []
            var servers: [ProtocolServer] = []
            let link = HostEnvironmentLink(
                environmentName: "box", inner: FakeEnvironmentLink(isOnThisMac: false, features: []), build: "muxify 0000000 0",
                nonce: { nil }, helloTimeout: 5,
                openChannel: { _ in
                    let up = Pipe(), down = Pipe()
                    let writer = up.fileHandleForWriting
                    guard runs else {
                        // A shell that finds no `muxify` exits 127 before the server says anything.
                        try? down.fileHandleForWriting.close()
                        return HostServerChannel(input: down.fileHandleForReading, output: writer, status: { 127 }, stop: { try? writer.close() })
                    }
                    let host = HostServer.make(input: up.fileHandleForReading, output: down.fileHandleForWriting, build: "muxify 1111111 1",
                                               context: HostServerContext(paths: paths, tmux: server, config: { Config() }))
                    host.start()
                    servers.append(host)
                    outputs.append(down.fileHandleForWriting)
                    return HostServerChannel(input: down.fileHandleForReading, output: writer, status: { 0 }, stop: { try? writer.close() })
                },
                install: { $0(HostCLIReady(line: "current")) }, masterAlive: { true }, hostCLIVersion: { _ in nil },
                macWorktrees: MuxifyWorktreeStore(paths: paths))
            real = link
            self.link = link
            subscribe()
            // The channel's server and output exist once `serve` opened it.
            serversAndOutputs = { (servers, outputs) }
        }

        private var serversAndOutputs: () -> ([ProtocolServer], [FileHandle]) = { ([], []) }

        private func subscribe() {
            let log = log
            subscription = link.subscribe { log.add($0) }
        }

        func retire() {
            subscription?.cancel()
            let (servers, outputs) = serversAndOutputs()
            outputs.forEach { try? $0.close() }
            servers.forEach { $0.stop(.shutdown) }
            link.retire(flushing: [], edits: [])
            link.cleanup()
        }

        func quiet() async {
            guard real != nil else {
                await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
                return
            }
            let log = log
            await settled("\(name): the link kept sending") { log.events.map { _ in 0 } }
        }

        /// Starts the Host Server; one that cannot run says why.
        func serve() throws {
            if let fake {
                return runs ? fake.serve(config: hostConfig) : fake.serverCannotRun(.notInstalled("no muxify was found"))
            }
            real?.startServer()
        }

        /// The Host Server's channel ends, as when the server exits.
        func stopServer() {
            if let fake { return fake.stopServer(lastLine: ProtocolChannel.CloseReason.inputEnded.message) }
            serversAndOutputs().1.forEach { try? $0.close() }
        }
    }
}

private enum TabReplicaTestBatch {
    /// The batch that a client sends for `edits`.
    static func make(_ edits: [TabEdit], window: String) -> TabReplica.Batch {
        var replica = TabReplica()
        edits.forEach { replica.add($0, to: WindowID(rawValue: window)!) }
        return replica.next()!
    }
}
