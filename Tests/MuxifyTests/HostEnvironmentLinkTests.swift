import AppKit
import Darwin
import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// `HostEnvironmentLink` through pipes to a Host Server in this process, on a throwaway tmux server and a temporary
/// state database (ADR 0089: the Mac's half of the protocol, tested without SSH).
@MainActor
final class HostEnvironmentLinkTests: XCTestCase {
    private var directory: URL!
    private var tmux: TmuxServer!
    private var paths: MuxifyPaths!
    private var servers: [ProtocolServer] = []
    /// Each server's own output, which a test closes to drop that channel.
    private var serverOutputs: [FileHandle] = []
    private var saved: [String: String?] = [:]
    private var socket: String { directory.appendingPathComponent("s").path }

    override class func setUp() {
        super.setUp()
        signal(SIGPIPE, SIG_IGN)
    }

    override func setUpWithError() throws {
        _ = try requireTmux()
        _ = NSApplication.shared
        // A short path: a socket path must fit in 104 bytes.
        directory = URL(fileURLWithPath: "/tmp/mxl-" + UUID().uuidString.prefix(8), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        tmux = TmuxServer(socketPath: socket, configPath: "/dev/null")
        paths = MuxifyPaths(environment: ["XDG_STATE_HOME": directory.appendingPathComponent("state").path], home: "/nonexistent")
        for name in ["TMUX", "TMUX_PANE", "TMUX_TMPDIR"] { saved[name] = ProcessInfo.processInfo.environment[name] }
        unsetenv("TMUX")
        unsetenv("TMUX_PANE")
        setenv("TMUX_TMPDIR", directory.path, 1)
        try tmux.run(["new-session", "-d", "-s", "work", "-x", "120", "-y", "40", "-c", directory.path])
    }

    override func tearDown() async throws {
        serverOutputs.forEach { try? $0.close() }
        for server in servers { server.stop(.shutdown) }
        if let actual = try? tmux?.run(["display-message", "-p", "#{socket_path}"]),
           actual.trimmingCharacters(in: .whitespacesAndNewlines) == socket {
            _ = try? tmux.run(["kill-server"])
        }
        for (name, value) in saved {
            if let value { setenv(name, value, 1) } else { unsetenv(name) }
        }
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    /// A link whose every channel is a pair of pipes to a new Host Server here, made with the context `context`
    /// gives for its number, from 0.
    /// `serve`, when given, answers the requests in place of a Host Server. `macPaths` holds the Mac's state.
    private func link(build: String = "muxify 0000000 0", inner: EnvironmentLink? = nil, macPaths: MuxifyPaths? = nil,
                      capabilities: [String] = HostProtocol.capabilities,
                      serve: ((ProtocolIncomingRequest, ProtocolServer) -> Void)? = nil,
                      openMaster: @escaping @Sendable (@escaping @Sendable () -> Void) throws -> Void = { _ in },
                      context: @escaping (Int) -> HostServerContext) -> HostEnvironmentLink {
        HostEnvironmentLink(
            environmentName: "box", inner: inner ?? FakeEnvironmentLink(isOnThisMac: false, features: []), build: build,
            nonce: { nil }, helloTimeout: 5,
            openChannel: { [unowned self] _ in
                let up = Pipe(), down = Pipe()
                let server = serve.map {
                    ProtocolServer(input: up.fileHandleForReading, output: down.fileHandleForWriting, build: "muxify 1111111 1", capabilities: capabilities, handler: $0)
                } ?? HostServer.make(input: up.fileHandleForReading, output: down.fileHandleForWriting,
                                     build: "muxify 1111111 1", context: context(servers.count))
                server.start()
                servers.append(server)
                serverOutputs.append(down.fileHandleForWriting)
                let writer = up.fileHandleForWriting
                return HostServerChannel(input: down.fileHandleForReading, output: writer, stop: { try? writer.close() })
            },
            install: { $0(HostCLIReady(line: "current")) }, masterAlive: { true }, hostCLIVersion: { _ in nil },
            openMaster: openMaster,
            macWorktrees: MuxifyWorktreeStore(paths: macPaths ?? MuxifyPaths(environment: [
                "XDG_STATE_HOME": directory.appendingPathComponent("mac-state").path,
            ], home: "/nonexistent")))
    }

    /// The Mac's state, with an older Muxify's record files for `rows`, keyed by Environment, imported as rows that wait
    /// to move, and one record of the Mac's own.
    private func macState(waiting rows: [(String, MuxifyWorktreeRecord)]) throws -> MuxifyPaths {
        let mac = MuxifyPaths(environment: ["XDG_STATE_HOME": directory.appendingPathComponent("mac-state").path], home: "/nonexistent")
        try FileManager.default.createDirectory(at: mac.worktrees, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        for (environment, row) in rows {
            var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: encoder.encode(row)) as? [String: Any])
            object["environment"] = environment
            try JSONSerialization.data(withJSONObject: object).write(to: mac.worktrees.appendingPathComponent(row.id + ".json"))
        }
        try MuxifyWorktreeStore(paths: mac).write(own)
        return mac
    }

    private let own = MuxifyWorktreeRecord(id: "mac", repository: "/Users/me/app", name: "mine", path: "/Users/me/trees/mine", branch: "mine",
                                           base: "m", createdAt: Date(timeIntervalSince1970: 1_700_000_000))

    private func row(_ id: String, path: String) -> MuxifyWorktreeRecord {
        MuxifyWorktreeRecord(id: id, repository: "/home/me/app", name: id, path: path, branch: id, base: "b",
                             createdAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    private func configStore() -> ConfigStore {
        ConfigStore(path: directory.appendingPathComponent("config.yaml").path)
    }

    // MARK: - Checks

    func testFeaturesComeFromTheServersHelloAndItsFirstState() async throws {
        let paths = paths!, tmux = tmux!
        let link = link { _ in HostServerContext(paths: paths, tmux: tmux, config: { Config() }) }
        try link.connect()
        XCTAssertEqual(link.features, [], "before the server answers, the link is its Sessions-only link")
        XCTAssertFalse(link.publishesChanges)
        var heard: [String] = []
        let subscription = link.subscribe { event in
            switch event {
            case .featuresChanged: heard.append("features")
            case .topics: heard.append("topics")
            default: break
            }
        }
        defer { subscription.cancel() }

        link.startServer()
        await eventually("the server's hello and first state did not give the link its features") { link.features.contains(.topics) }
        XCTAssertEqual(link.features, [.topics, .git, .worktrees, .benchLine, .conversation, .approvals, .gitParts, .topicWindows, .newFolder, .closePane, .placeAfter],
                       "the Host's server keeps its Muxify Worktrees, declares bench-line, reads conversations, holds Approvals, "
                       + "reads the Git View in parts, opens a Window in a folder of a Topic, makes folders and takes place-after")
        XCTAssertTrue(link.publishesChanges, "the server's events replace the poll")
        XCTAssertEqual(Array(heard.prefix(2)), ["features", "topics"])
    }

    /// ADR 0142: a Host that the Board lists before any App Window attaches there opens a master of its own, then its
    /// server, and lists the Host's Sessions with no Client of the Mac's. Once an App Window attaches through the link,
    /// a read waits for that Client again.
    func testAHostThatOnlyListsOpensItsOwnMasterAndListsWithNoClient() async throws {
        let paths = paths!, tmux = tmux!
        let ends = MasterEnds()
        let link = link(openMaster: { ends.opened($0) }) { _ in HostServerContext(paths: paths, tmux: tmux, config: { Config() }) }
        try link.connect()
        var unreachable = 0
        let subscription = link.subscribe { if case .unreachable = $0 { unreachable += 1 } }
        defer { subscription.cancel() }

        link.openForListing()
        await eventually("the link did not start its server once its master answered") { link.features.contains(.topics) }
        XCTAssertEqual(ends.count, 1)
        await eventually("the server did not list the Host's Sessions") { (try? link.snapshotNow())?.windows.isEmpty == false }
        let listed = try await link.snapshot(updating: nil)
        XCTAssertEqual(Set(listed.windows.map(\.sessionName)), ["work"], "a link that only lists needs no Client of its own")

        link.openForListing()
        await eventually("Try Again did not open the master again") { ends.count == 2 }
        XCTAssertEqual(servers.count, 1, "a server that runs keeps running")

        _ = try? link.terminalCommand([], target: nil, picksLatestSession: true, newSession: nil, hidesStatusLine: false)
        XCTAssertThrowsError(try link.snapshotNow(), "an attach waits for its own Client") { XCTAssertEqual($0 as? TmuxError, .notReady) }

        ends.end()
        await eventually("a master that ended did not make the Host unreachable") { unreachable == 1 }
    }

    func testTheBoardRestartsAListingWithANewServerWhenTheMasterEnds() async throws {
        let paths = paths!, tmux = tmux!
        let ends = MasterEnds()
        let host = link(openMaster: { ends.opened($0) }) { _ in HostServerContext(paths: paths, tmux: tmux, config: { Config() }) }
        let shown = ShownEnvironment(environment: RemoteEnvironment(name: "box", host: "box", username: "user"),
                                     link: host, scheduler: SystemScheduler.shared,
                                     configStore: ConfigStore(path: "/nonexistent/config.yaml"))
        shown.start()
        defer { shown.stop() }
        await eventually("no initial listing") { !shown.windows.isEmpty && shown.state.isLive }
        try await host.checkListing()
        ends.end()
        await eventually("no new listing") { ends.count == 2 && self.servers.count == 2 && host.runsRequests }
        XCTAssertEqual(Set(shown.windows.map(\.sessionName)), ["work"])
        XCTAssertTrue(shown.state.isLive)
    }

    func testAMasterThatCannotOpenMakesTheHostUnreachableAndStartsNoServer() async throws {
        let paths = paths!, tmux = tmux!
        let link = link(openMaster: { _ in throw TmuxError.failed(status: 255, stderr: "Permission denied (publickey).") }) { _ in
            HostServerContext(paths: paths, tmux: tmux, config: { Config() })
        }
        try link.connect()
        var reasons: [String] = []
        let subscription = link.subscribe { if case .unreachable(let error) = $0 { reasons.append("\(error)") } }
        defer { subscription.cancel() }
        link.openForListing()
        await eventually("a master that did not open did not make the Host unreachable") { !reasons.isEmpty }
        XCTAssertTrue(reasons[0].contains("Permission denied"), reasons[0])
        XCTAssertTrue(servers.isEmpty, "no server starts without a master")
    }

    /// The Topic ids of the Board as a Mac shows it, by the places that `contents` holds: the Pinned cards, those above the
    /// Bench line, then those below it.
    private func boardOrder(_ contents: TopicContents) -> [String] {
        let cut = BenchLineCut(BoardCard.all(records: contents.records, boardSessions: contents.boardSessions), line: contents.benchLine?.place)
        return (cut.pinned + cut.above + cut.below).compactMap { if case .topic(let id) = $0.id { id } else { nil } }
    }

    /// ADR 0140: a Host that sends sort keys to the Mac puts its cards where its keys say, even where `order` would not.
    func testTheBoardSortsAHostsCardsByTheKeysItSendsAndByOrderWhenItSendsNone() async throws {
        let paths = paths!, tmux = tmux!
        for sendsKeys in [true, false] {
            var first = TopicRecord(id: "a", title: "A"), second = TopicRecord(id: "b", title: "B"), third = TopicRecord(id: "c", title: "C")
            first.order = 1; first.sortKey = SortKey("5")
            second.order = 2; second.sortKey = SortKey("3")
            third.order = 3; third.sortKey = SortKey("4")
            let changes: [EnvironmentChange] = [.topic("a", first), .topic("b", second), .topic("c", third), .benchLine(2.5, key: SortKey("45")),
                                                .boardSessions([])]
            let link = link(serve: { request, _ in
                guard let body = try? request.body(HostRequest.self), case .subscribe(.environment) = body else { return }
                _ = sendsKeys ? request.sendEvent(KeyedEnvironmentItem(changes: changes), key: "all")
                    : request.sendEvent(EnvironmentItem(changes: changes), key: "all")
            }, context: { _ in HostServerContext(paths: paths, tmux: tmux, config: { Config() }) })
            try link.connect()
            var shown: [TopicContents] = []
            let subscription = link.subscribe { if case .topics(let contents) = $0 { shown.append(contents) } }
            link.startServer()
            await eventually("the Host's first state did not reach the link") { shown.contains { !$0.records.isEmpty } }
            let contents = try XCTUnwrap(shown.last)
            XCTAssertEqual(boardOrder(contents), sendsKeys ? ["b", "c", "a"] : ["a", "b", "c"],
                           sendsKeys ? "the Board does not follow the Host's keys" : "with no keys, the Board follows `order`")
            XCTAssertEqual(contents.records.map(\.sortKey), sendsKeys ? [first.sortKey, second.sortKey, third.sortKey] : [nil, nil, nil])
            XCTAssertEqual(contents.benchLine?.sortKey, sendsKeys ? SortKey("45") : nil)
            subscription.cancel()
            link.retire(flushing: [], edits: [])
        }
    }

    /// The Mac declares `sort-keys`, so a real Host Server sends it each card's key, and a key that changes with `order`
    /// the same reaches it as well (ADR 0140).
    func testTheLinkShowsTheKeysOfARealHostAndAKeyThatChangesAloneReachesIt() async throws {
        try TopicStore(paths: paths).write {
            for id in ["a", "b", "c"] { try $0.create(TopicRecord(id: id, title: id.uppercased())) }
            try $0.moveBenchLine(after: .topic("b"))
        }
        let stored = try TopicStore(paths: paths).read()
        let keys = Dictionary(uniqueKeysWithValues: stored.records.map { ($0.id, $0.sortKey!) })
        let link = try await servingLink()
        var shown: [TopicContents] = []
        let subscription = link.subscribe { if case .topics(let contents) = $0 { shown.append(contents) } }
        defer { subscription.cancel() }
        XCTAssertEqual(try XCTUnwrap(shown.last).records.map { [$0.id: $0.sortKey] }, stored.records.map { [$0.id: $0.sortKey] },
                       "the link starts with the keys that the Host has")
        XCTAssertEqual(shown.last?.benchLine?.sortKey, stored.benchLine?.sortKey)
        XCTAssertNotEqual(keys["a"], SortKey(legacyOrder: stored.records.first { $0.id == "a" }?.order ?? 0),
                          "the key is the Host's own, not the key of its order")

        let nudged = SortKey.between(keys["a"], keys["b"])
        let order = stored.records.first { $0.id == "a" }?.order
        guard case .changed = try await run(link, EnvironmentRequest(.putCard(key: nudged), target: .topic(.id("a")))) else {
            return XCTFail("the Host did not put the card at the key")
        }
        await eventually("a key that changed no place did not reach the link") {
            shown.last?.records.first { $0.id == "a" }?.sortKey == nudged
        }
        XCTAssertEqual(shown.last?.records.first { $0.id == "a" }?.order, order, "the put changed the key and not `order`")
        XCTAssertEqual(boardOrder(try XCTUnwrap(shown.last)), ["a", "b", "c"])
    }

    /// The store reports its colours as it subscribes, when its App Window becomes key and when Ghostty's colours
    /// change, and asks for a Window after its decision: the link sends each to the Host Server in `colours`, the first
    /// once the server answered `hello`. The server's `focus` events reach the store as for this Mac (ADR 0098).
    func testTheLinkSendsItsColoursOnConnectAndEachReportAndForwardsTheDecisionAndTheFocusEvents() async throws {
        let paths = paths!, tmux = tmux!
        let sent = ColoursLog()
        let link = link(serve: { request, _ in
            guard let body = try? request.body(HostRequest.self) else { return request.fail(ProtocolError(.invalid, "no request")) }
            switch body {
            case .colours(let colours):
                sent.add(colours, id: request.id)
                request.finish()
            case .subscribe(.focus):
                _ = request.sendEvent(FocusEvent.focusChanged(window: "@3"), key: "focus_changed")
                _ = request.sendEvent(FocusEvent.taken(window: "@4"), key: "taken")
            default:
                // The other subscriptions stay open with nothing in them.
                break
            }
        }, context: { _ in HostServerContext(paths: paths, tmux: tmux, config: { Config() }) })
        let light = TerminalColours(background: TerminalColour(red: 0xfb, green: 0xf1, blue: 0xc7),
                                    foreground: TerminalColour(red: 0x3c, green: 0x38, blue: 0x36))
        let dark = TerminalColours(background: TerminalColour(red: 0x10, green: 0x10, blue: 0x10),
                                   foreground: TerminalColour(red: 0xee, green: 0xee, blue: 0xee))
        try link.connect()
        var heard: [String] = []
        let subscription = link.subscribe { event in
            switch event {
            case .focusChanged(let window): heard.append("focus " + window)
            case .windowTaken(let window): heard.append("taken " + window)
            default: break
            }
        }
        defer { subscription.cancel() }

        link.reportColours(light)
        link.reportColours(toWindow: "@1")
        XCTAssertEqual(sent.requests, [], "the link sent colours before a server answered")
        link.startServer()
        await eventually("the server did not get the colours after its hello") { sent.requests == [ColoursRequest(light)] }
        await eventually("the server's focus events did not reach the store") { heard == ["focus @3", "taken @4"] }

        link.reportColours(dark)
        link.reportColours(toWindow: "@3")
        link.reportColours(nil)
        link.reportColours(toWindow: "@5")
        await eventually("the reports did not reach the server in order") {
            sent.requests == [ColoursRequest(light), ColoursRequest(dark), ColoursRequest(dark, window: "@3"), ColoursRequest(nil)]
        }
        // absence: a report to a Window with no colours yet writes nothing.
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(sent.requests.count, 4, "a Window was written with no colours")
    }

    /// Native Panes' control client attaches again by itself, and until its marker names the new one, the Host has no own
    /// Client for the App Window (ADR 0086).
    func testTheHostsFeaturesStayWhileTheControlClientOfNativePanesAttachesAgain() async throws {
        let paths = paths!, tmux = tmux!
        for draws in [true, false] {
            let events = EventLog()
            let inner = FakeEnvironmentLink(isOnThisMac: false, features: [])
            inner.panes = draws ? FakePaneSource() : nil
            let link = link(inner: inner, serve: { request, _ in
                if case .subscribe(.environment)? = try? request.body(HostRequest.self) { events.start(request) }
            }, context: { _ in HostServerContext(paths: paths, tmux: tmux, config: { Config() }) })
            try link.connect()
            _ = link.paneSource(scheduler: SystemScheduler.shared)
            link.startServer()
            events.send(client: 100)
            await eventually("the link does not serve") { link.features.contains(.topics) }
            var changes = 0
            let subscription = link.subscribe { if case .changed = $0 { changes += 1 } }
            defer { subscription.cancel() }

            events.send(client: nil)
            guard draws else {
                await eventually("the end of the attachment did not end the channel") { !link.features.contains(.topics) }
                continue
            }
            await eventually("the link did not hear that the Client went") { changes == 1 }
            XCTAssertTrue(link.features.contains(.topics), "the gap between two control clients stopped the Host's features")
            events.send(client: 101)
            await eventually("the link did not hear of the new Client") { changes == 2 }
            XCTAssertTrue(link.features.contains(.topics))

            // The Terminal's own end still ends the channel, in either order.
            events.send(client: nil)
            await eventually("the link did not hear that the Client went") { changes == 3 }
            link.stopListening()
            XCTAssertFalse(link.features.contains(.topics), "the channel outlived the Terminal")
        }
    }

    /// The Git View reads its parts only from a server that declared `git-parts` (ADR 0122): an older server's link has no
    /// `gitParts`, so its Git View sends `status` alone.
    func testTheLinkReadsTheGitViewInPartsOnlyFromAServerThatDeclaredTheCapability() async throws {
        let paths = paths!, tmux = tmux!
        for declared in [false, true] {
            let capabilities = HostProtocol.capabilities.filter { declared || $0 != HostCapability.gitParts.rawValue }
            let link = link(capabilities: capabilities, serve: { request, _ in
                if case .subscribe(.environment)? = try? request.body(HostRequest.self) {
                    _ = request.sendEvent(EnvironmentItem(changes: []), key: "environment")
                }
            }, context: { _ in HostServerContext(paths: paths, tmux: tmux, config: { Config() }) })
            try link.connect()
            link.startServer()
            await eventually("the server's first state did not make the link serve") { link.features.contains(.topics) }
            XCTAssertEqual(link.features.contains(.gitParts), declared, "the link's features do not follow the server's hello")
            link.retire(flushing: [], edits: [])
        }
    }

    /// New Window in… needs `topic-windows` (ADR 0128): a link to an older server has no `topicWindows`.
    func testTheLinkOffersAFolderForANewWindowOnlyOnAServerThatDeclaredTopicWindows() async throws {
        let paths = paths!, tmux = tmux!
        for declared in [false, true] {
            let capabilities = HostProtocol.capabilities.filter { declared || $0 != HostCapability.topicWindows.rawValue }
            let link = link(capabilities: capabilities, serve: { request, _ in
                if case .subscribe(.environment)? = try? request.body(HostRequest.self) {
                    _ = request.sendEvent(EnvironmentItem(changes: []), key: "environment")
                }
            }, context: { _ in HostServerContext(paths: paths, tmux: tmux, config: { Config() }) })
            try link.connect()
            link.startServer()
            await eventually("the server's first state did not make the link serve") { link.features.contains(.topics) }
            XCTAssertEqual(link.features.contains(.topicWindows), declared, "the link's features do not follow the server's hello")
            link.retire(flushing: [], edits: [])
        }
    }

    /// A server that did not declare `conversation` is never sent its subscription (ADR 0086): the link serves no Chat View, and a
    /// subscription made anyway stays on the Mac. A server that declared it gets the subscription, with `after` and `have`, and
    /// with `watch` only when it declared `approvals` too: a server that holds no Approvals never sees the key set.
    func testTheLinkSendsNoConversationSubscriptionToAServerThatDidNotDeclareTheCapability() async throws {
        let paths = paths!, tmux = tmux!
        let cases: [(declared: [HostCapability], watch: Bool?)] = [([], nil), ([.conversation], false), ([.conversation, .approvals], true)]
        for (declaredNow, watch) in cases {
            let declared = !declaredNow.isEmpty
            let seen = ConversationSubscriptions()
            let left = Set([HostCapability.conversation, .approvals].filter { !declaredNow.contains($0) }.map(\.rawValue))
            let capabilities = HostProtocol.capabilities.filter { !left.contains($0) }
            let link = link(capabilities: capabilities, serve: { request, _ in
                guard let body = try? request.body(HostRequest.self) else { return request.fail(ProtocolError(.invalid, "no request")) }
                switch body {
                case .subscribe(.environment): _ = request.sendEvent(EnvironmentItem(changes: []), key: "environment")
                case .subscribe(.conversation(let subscription)): seen.add(subscription)
                default: break
                }
            }, context: { _ in HostServerContext(paths: paths, tmux: tmux, config: { Config() }) })
            try link.connect()
            link.startServer()
            await eventually("the server's first state did not make the link serve") { link.features.contains(.topics) }
            XCTAssertEqual(link.features.contains(.conversation), declared,
                           "the link's features do not follow the server's hello (declared \(declaredNow))")
            XCTAssertEqual(link.features.contains(.approvals), watch == true,
                           "the link's features do not follow the server's hello (declared \(declaredNow))")

            let subscription = link.watchConversation(.pane("%7"), after: 4, have: "abc", watch: true) { _ in }
            if declared {
                await eventually("the subscription did not reach the server") { !seen.all.isEmpty }
            } else {
                // absence: a server that did not declare the capability is sent nothing, however long the link waits.
                try await Task.sleep(nanoseconds: 300_000_000)
            }
            subscription.cancel()
            XCTAssertEqual(seen.all, watch.map { [ConversationSubscription(.pane("%7"), after: 4, have: "abc", watch: $0)] } ?? [],
                           declared ? "the subscription did not reach the server" : "a conversation subscription went to a server that did not declare the capability")
            link.retire(flushing: [], edits: [])
        }
    }

    func testTheHostsConfigComesFromTheServerAndAnEditOnTheHostPushesItWithoutAReload() async throws {
        let tmux = tmux!
        let home = directory.appendingPathComponent("home", isDirectory: true)
        let folder = home.appendingPathComponent(".config/muxify", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("config.yaml")
        try "ui:\n  header_height: 30\n".write(to: file, atomically: true, encoding: .utf8)
        let hostPaths = MuxifyPaths(environment: ["XDG_STATE_HOME": directory.appendingPathComponent("state").path], home: home.path)
        let inner = FakeEnvironmentLink(isOnThisMac: false, features: [])
        let link = link(inner: inner) { _ in HostServerContext(paths: hostPaths, tmux: tmux, config: { Config() }) }
        try link.connect()
        var configs: [HostConfig] = []
        let subscription = link.subscribe { event in
            if case .config(.host(let config)) = event { configs.append(config) }
        }
        defer { subscription.cancel() }
        link.reloadConfig()
        XCTAssertEqual(inner.configReloads, 0, "the Sessions-only link never reads the Config of a Host link")
        XCTAssertTrue(configs.isEmpty, "before the server's first item, the App Window keeps its Config")

        link.startServer()
        await eventually("the server sent no Config") { !configs.isEmpty }
        XCTAssertEqual(configs.last?.text, "ui:\n  header_height: 30\n")
        XCTAssertEqual(configs.last?.shownPath, "~/.config/muxify/config.yaml")
        inner.send(.config(.host(HostConfig(path: file.path, home: home.path, text: "stale"))))
        XCTAssertNotEqual(configs.last?.text, "stale", "a Sessions-only Config never reaches the store")

        try "ui:\n  header_height: 40\n".write(to: file, atomically: true, encoding: .utf8)
        await eventually("an edit on the Host pushed no Config") { configs.last?.text == "ui:\n  header_height: 40\n" }
        let count = configs.count
        link.reloadConfig()
        XCTAssertEqual(inner.configReloads, 0, "a served Config needs no read")
        XCTAssertEqual(configs.count, count + 1, "Reload Config sends the served Config again")
    }

    func testSessionPathDiscoveryRunsOnlyOnTheHostsServer() async throws {
        let projects = directory.appendingPathComponent("host-projects")
        try FileManager.default.createDirectory(at: projects.appendingPathComponent("on-host"), withIntermediateDirectories: true)
        let paths = paths!, tmux = tmux!
        let link = link { _ in HostServerContext(paths: paths, tmux: tmux, config: { Config() }) }
        try link.connect()
        let roots = [SessionPathRoot(path: projects.path, depth: 1)]
        do {
            _ = try await link.sessionPathOutput(roots: roots, arguments: SessionPathDiscovery.arguments(for: roots))
            XCTFail("before the server answers, nothing runs discovery")
        } catch {
            XCTAssertEqual(error as? TmuxError, .notReady)
        }

        link.startServer()
        await eventually("the server did not serve") { link.features.contains(.topics) }
        let output = try await link.sessionPathOutput(roots: roots, arguments: SessionPathDiscovery.arguments(for: roots))
        let found = SessionPathDiscovery.sessionPaths(in: try XCTUnwrap(output), roots: roots, aliases: [:]).map(\.folder.path)
        XCTAssertEqual(found, [projects.appendingPathComponent("on-host").path])
    }

    func testAnAppsInfoPlistCarriesTheBuildLineAndTheMacsHelloSendsIt() async throws {
        let app = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("Muxify.app")
        let bundle = try XCTUnwrap(Bundle(url: app), "no Muxify.app beside the tests at \(app.path)")
        let line = AppBuild.line(in: bundle)
        XCTAssertNotNil(line.range(of: #"^muxify [0-9a-f]{7,} [0-9]+$"#, options: .regularExpression),
                        "the build phase stamps `muxify <short-sha> <commit-unix-time>`, not \(line)")

        let paths = paths!, tmux = tmux!
        let link = link(build: line) { _ in HostServerContext(paths: paths, tmux: tmux, config: { Config() }) }
        try link.connect()
        link.startServer()
        await eventually("the server did not answer") { link.features.contains(.topics) }
        XCTAssertEqual(servers.first?.client?.build, line)
    }

    func testTheServersRequestsReachTheHandlerAndTheConsumersServerNamesItsSocket() async throws {
        let paths = paths!, tmux = tmux!
        let id = String(Int.random(in: 10_000...99_999))
        let link = link { _ in HostServerContext(paths: paths, tmux: tmux, config: { Config() }, socketID: id) }
        let path = socket + ".muxify-browser." + id
        func option() -> String {
            ((try? tmux.run(["show-options", "-sqv", BrowserAgentChannel.option])) ?? "").trimmingCharacters(in: .newlines)
        }
        func send(_ request: some Encodable & Sendable) async throws -> BrowserAgentReply {
            try await Task.detached { try BrowserAgentChannel.send(request, replyTimeout: 20, to: path) }.value
        }
        try link.connect()
        link.setOpenConsumer(true)
        link.startServer()
        await eventually("the server did not answer") { link.features.contains(.topics) }
        await eventually("the consumer's server did not name its socket") { option() == path }

        let tabs = try await send(BrowserAgentRequest(window: "@1", command: .tabs))
        guard case .failure(let message, _) = tabs else { return XCTFail("a request with no handler answered \(tabs)") }
        XCTAssertTrue(message.hasPrefix("cannot reach Muxify"), message)

        let picture = Data([0x89, 0x50, 0x4E, 0x47]) + Data((0..<(100 * 1024)).map { UInt8($0 % 241) })
        var selected: [SelectRequest] = []
        link.serveHostRequests { request in
            switch request {
            case .browser(let browser): return browser.command == .screenshot ? .png(picture) : .tabs([])
            case .select(let select):
                selected.append(select)
                return .done
            case .ask: return nil
            }
        }
        let reply = try await send(BrowserAgentRequest(window: "@1", command: .tabs))
        XCTAssertEqual(reply, .tabs([]))
        let screenshot = try await send(BrowserAgentRequest(window: "@1", command: .screenshot))
        XCTAssertEqual(screenshot, .png(picture), "a picture over one chunk comes back whole")
        let select = try await send(MacRequest.select(.window("@3")))
        XCTAssertEqual(select, .done)
        XCTAssertEqual(selected, [.window("@3")])

        link.setOpenConsumer(false)
        await eventually("a window that stopped consuming @muxify_open left its socket") { option().isEmpty }
    }

    func testNativePanesStartTheHostServerWhenTheMasterOpensWithoutWaitingForAClientRead() async throws {
        let paths = paths!, tmux = tmux!
        let inner = FakeEnvironmentLink(isOnThisMac: false, features: [])
        let panes = TmuxPaneSource(invocation: tmux.invocation, open: {})
        defer { panes.close() }
        inner.panes = panes
        let host = link(inner: inner) { _ in HostServerContext(paths: paths, tmux: tmux, config: { Config() }) }
        try host.connect()
        defer { _ = host.sessionsOnlyLink() }
        let source = try XCTUnwrap(host.paneSource(scheduler: SystemScheduler.shared))
        XCTAssertTrue(host.awaitingHostServer)
        source.show(nil, columns: 120, rows: 40)
        await eventually("the master opened but the Board never arrived") { host.features.contains(.topics) }
        XCTAssertFalse(host.awaitingHostServer)
        XCTAssertThrowsError(try host.snapshotNow(), "the Board can arrive before the Client marker") {
            XCTAssertEqual($0 as? TmuxError, .notReady)
        }
        XCTAssertEqual(servers.count, 1)
    }

    func testARemoteSplitGoesOverTheNativeClientEvenWithoutAHostServer() async throws {
        let inner = FakeEnvironmentLink(isOnThisMac: false, features: [])
        let panes = TmuxPaneSource(invocation: tmux.invocation)
        defer { panes.close() }
        inner.panes = panes
        let host = link(inner: inner) { _ in fatalError("no Host Server") }
        let source = try XCTUnwrap(host.paneSource(scheduler: SystemScheduler.shared))
        var attached = false
        source.onEvent = { if case .layout = $0 { attached = true } }
        let window = try tmux.run(["display", "-p", "#{window_id}"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let pane = try tmux.run(["display", "-p", "#{pane_id}"]).trimmingCharacters(in: .whitespacesAndNewlines)
        source.show(WindowID(rawValue: window), columns: 120, rows: 40)
        await eventually("the native Client did not attach") { attached }
        _ = try await host.view(.splitPane(target: pane, side: .left, full: true))
        XCTAssertEqual(try tmux.run(["list-panes"]).split(separator: "\n").count, 2)
        XCTAssertTrue(inner.commands.isEmpty)
    }

    func testANativeReconnectReopensTheHostChannelForWaitingChanges() async throws {
        let inner = FakeEnvironmentLink(isOnThisMac: false, features: [])
        let panes = FakePaneSource()
        inner.panes = panes
        let paths = paths!, tmux = tmux!
        let host = link(inner: inner) { _ in HostServerContext(paths: paths, tmux: tmux, config: { Config() }) }
        _ = host.paneSource(scheduler: SystemScheduler.shared)
        host.startServer()
        await eventually("no initial Host Server") { host.runsRequests }
        try serverOutputs[0].close()
        await eventually("the Host Server stayed open") { !host.runsRequests }
        panes.onReconnect()
        await eventually("no new Host Server") { host.runsRequests }
        XCTAssertEqual(servers.count, 2)
    }

    func testARenameAndASayKeepTheirIDsAcrossABreakAndTheNextSayWaits() async throws {
        let writes = ReceivedWrites()
        let host = link(serve: { request, _ in
            switch try? request.body(HostRequest.self) {
            case .subscribe(.environment)?:
                _ = request.sendEvent(EnvironmentItem(changes: []), key: "environment")
            case .environment(let write)?:
                if writes.record(write.request, for: "rename") > 1 { request.finish(EnvironmentResponse.topics([])) }
            case .say(let say)?:
                if writes.record(say.request, for: say.text) > 1 || say.text == "second" {
                    request.finish(ConversationSaid(index: say.text == "second" ? 2 : 1))
                }
            default: break
            }
        }, context: { _ in fatalError("test handler") })
        try host.connect()
        host.startServer()
        await eventually("no Host Server") { host.features.contains(.conversation) }
        let rename = Task {
            await host.run(EnvironmentRequest(.rename(title: "After"), target: .topic(.id("topic"))), client: nil, local: nil)
        }
        let first = Task { try await host.say(ConversationSay(conversation: "chat", text: "first")) }
        await eventually("the first requests did not arrive") { writes.ids("first").count == 1 && writes.ids("rename").count == 1 }
        let second = Task { try await host.say(ConversationSay(conversation: "chat", text: "second")) }
        try serverOutputs[0].close()
        await eventually("the channel stayed open") { !host.runsRequests }
        host.restartServer()
        let result = await rename.value
        let one = try await first.value
        let two = try await second.value
        XCTAssertEqual(result, .topics([]))
        XCTAssertEqual([one, two], [1, 2])
        for name in ["rename", "first"] {
            let ids = writes.ids(name)
            XCTAssertEqual(ids.count, 2)
            XCTAssertEqual(Set(ids.compactMap { $0 }).count, 1)
            XCTAssertFalse(ids.contains(nil))
        }
        XCTAssertEqual(writes.turns, ["first", "first", "second"])
    }

    private func close(_ tab: UUID, in window: String = "@1") throws -> TabReplica.Batch {
        var replica = TabReplica()
        replica.add(.close([tab], entry: UUID()), to: try XCTUnwrap(WindowID(rawValue: window)))
        return try XCTUnwrap(replica.next())
    }

    func testAnEditOfTabsGoesAgainThroughTheNextChannelWithTheSameID() async throws {
        let writes = ReceivedWrites(), edited = EditedTabs(windows: ["@1": WindowTabs(revision: 7)])
        let host = link(serve: { request, _ in
            switch try? request.body(HostRequest.self) {
            case .subscribe(.environment)?: _ = request.sendEvent(EnvironmentItem(changes: []), key: "environment")
            case .environment(let write)?:
                if writes.record(write.request, for: "edit") > 1 { request.finish(EnvironmentResponse.editedTabs(edited)) }
            default: break
            }
        }, context: { _ in fatalError("test handler") })
        try host.connect()
        XCTAssertNil(host.tabWrites)
        let batch = try close(UUID())
        let answer = Task { await host.editTabs(batch) }
        host.startServer()
        await eventually("the edit that waited for a server did not go") { writes.ids("edit").count == 1 }
        XCTAssertEqual(host.tabWrites, .edits)
        try serverOutputs[0].close()
        await eventually("the channel stayed open") { !host.runsRequests }
        host.restartServer()
        guard case .edited(edited) = await answer.value else { return XCTFail("the edit had no answer") }
        XCTAssertEqual(writes.ids("edit"), [batch.id, batch.id])
    }

    func testAHostWhoseServerTakesNoEditsAsksForTheWholeList() async throws {
        let host = link(capabilities: HostProtocol.capabilities.filter { $0 != HostCapability.reopenTabs.rawValue }, serve: { request, _ in
            if case .subscribe(.environment)? = try? request.body(HostRequest.self) {
                _ = request.sendEvent(EnvironmentItem(changes: []), key: "environment")
            }
        }, context: { _ in fatalError("test handler") })
        try host.connect()
        host.startServer()
        await eventually("no Host Server") { host.features.contains(.topics) }
        XCTAssertEqual(host.tabWrites, .wholeList)
        guard case .wholeList = await host.editTabs(try close(UUID())) else { return XCTFail("the older server got an edit") }
    }

    func testAHostKeepsTheTabsThatTheMacEdits() async throws {
        let host = try await servingLink(), window = try tmux.run(["new-session", "-d", "-P", "-F", "#{window_id}"]).trimmingCharacters(in: .newlines)
        let tabs = [WindowTab(id: UUID(), url: "https://a.test/"), WindowTab(id: UUID(), url: "https://b.test/")]
        try WindowTabEditor(server: tmux).apply([.open(tabs, at: nil)], to: XCTUnwrap(WindowID(rawValue: window)))
        guard case .edited(let edited) = await host.editTabs(try close(tabs[0].id, in: window)) else { return XCTFail("no answer") }
        XCTAssertEqual(edited.windows[window]?.tabs, [tabs[1]])
        XCTAssertEqual(edited.windows[window]?.newestClosed?.tabs, [ClosedTab(tab: tabs[0], index: 0)])
        XCTAssertEqual(try tmux.snapshot().windows.first { $0.id == window }?.storedBrowser.tabs, edited.windows[window])
    }

    func testAClosedChannelResendsANewTopicOnceAfterReconnect() async throws {
        let paths = paths!, tmux = tmux!
        // The first server never gets its Config for a request once the test says so, so the request waits on it.
        let gate = Gate()
        let link = link { number in
            HostServerContext(paths: paths, tmux: tmux, config: {
                // absence: the stalled Config keeps the request waiting, so the store reports nothing before the drop.
                if number == 0, gate.isClosed { try await Task.sleep(nanoseconds: 30_000_000_000) }
                return Config()
            })
        }
        let store = WorkspaceStore(configStore: configStore(), environment: RemoteEnvironment(name: "box", host: "box", username: "user"),
                                   defaults: isolatedDefaults(), visitStore: isolatedVisits(), links: AppWindowLinks { _ in link })
        var alerts: [String] = []
        store.showAlert = { _, text in alerts.append(text) }
        store.startLinkForTesting()
        link.startServer()
        await eventually("the server did not answer") { store.link.features.contains(.topics) }

        gate.close()
        XCTAssertTrue(store.perform(EnvironmentRequest(.create(title: "Lost"))))
        // absence: the request waits on the server, so the store reports nothing yet.
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(alerts, [], "the request waits on the server")
        try serverOutputs[0].close()

        await eventually("the server did not start again", timeout: 15) { servers.count == 2 && store.link.features.contains(.topics) }
        try await eventually("the new server never got the Topic") {
            try TopicStore(paths: paths).read().records.contains { $0.title == "Lost" }
        }
        XCTAssertEqual(try TopicStore(paths: paths).read().records.filter { $0.title == "Lost" }.count, 1)
        XCTAssertEqual(alerts, [])
    }

    func testAGitWriteWhoseChannelEndsBeforeItsAnswerMayOrMayNotHaveHappened() async throws {
        let paths = paths!, tmux = tmux!
        let stalled = StalledScripts()
        defer { stalled.release() }
        let link = link { _ in HostServerContext(paths: paths, tmux: tmux, config: { Config() }, gitWriter: GitWriter(scripts: stalled)) }
        try link.connect()
        link.startServer()
        await eventually("the server did not answer") { link.features.contains(.git) }

        let write = Task { try await link.writeGit(.commit(root: directory.path, message: "Lost")) }
        await eventually("the server did not start the commit") { stalled.started }
        try serverOutputs[0].close()
        do {
            _ = try await write.value
            XCTFail("a commit whose channel ended answered")
        } catch {
            XCTAssertEqual(GitView.message(for: error), "box disconnected before Commit finished. It may or may not have happened.")
        }
        XCTAssertEqual(stalled.runs, 1, "the commit was sent again")
    }

    /// A Git View read that a new selection stops sends the protocol's `cancel` for its request: a diff, whose answer
    /// streams, and a branch's history, which answers once. Neither answers.
    func testACancelledGitReadSendsCancelForItsRequest() async throws {
        let paths = paths!, tmux = tmux!
        let reads = GitReadLog()
        let link = link(serve: { request, _ in
            switch try? request.body(HostRequest.self) {
            case .subscribe(.environment)?:
                _ = request.sendEvent(EnvironmentItem(changes: []), key: "environment")
            case .git(let read)?:
                reads.start(read.name)
                request.onCancel { reads.cancel(read.name) }
            default:
                break
            }
        }, context: { _ in HostServerContext(paths: paths, tmux: tmux, config: { Config() }) })
        try link.connect()
        link.startServer()
        await eventually("the server's first state did not make the link serve") { link.features.contains(.git) }

        for read in [GitRead.commit(root: "/repo", sha: "abc1"), .log(root: "/repo", branch: "main")] {
            let task = Task { try await link.git(read) }
            await eventually("the \(read.name) read did not reach the server") { reads.started.contains(read.name) }
            task.cancel()
            await eventually("cancelling the \(read.name) read sent no cancel") { reads.cancelled.contains(read.name) }
            do {
                let answer = try await task.value
                XCTFail("the cancelled \(read.name) read answered \(answer)")
            } catch {}
        }
        link.retire(flushing: [], edits: [])
    }
}

/// Scripts that wait until the test releases them, so a write is still running when its channel ends.
private final class StalledScripts: ScriptRunning, @unchecked Sendable {
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private var count = 0

    var started: Bool { runs > 0 }

    var runs: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func runScript(_ script: String, arguments: [String], timeout: TimeInterval) throws -> String {
        lock.lock()
        count += 1
        lock.unlock()
        _ = gate.wait(timeout: .now() + 10)
        throw TmuxError.timedOut
    }

    func release() { gate.signal() }
}

extension HostEnvironmentLinkTests {
    // MARK: - The Mac's waiting Worktree rows move to the Host (ADR 0090)

    func testAfterHelloTheMacDeletesOnlyTheRowsTheHostTook() async throws {
        let paths = paths!, tmux = tmux!
        let host = MuxifyWorktreeStore(paths: paths)
        try host.write(row("clash", path: "/home/me/trees/clash"))
        let mac = try macState(waiting: [("box", row("new", path: "/home/me/trees/new")),
                                         ("box", row("clash", path: "/home/me/trees/other")),
                                         ("box", row("twin", path: "/home/me/trees/clash")),
                                         ("gone", row("stays", path: "/home/me/trees/stays"))])
        let store = MuxifyWorktreeStore(paths: mac)
        XCTAssertEqual(try store.waiting(for: "box").count, 3)
        let link = link(macPaths: mac) { _ in HostServerContext(paths: paths, tmux: tmux, config: { Config() }) }
        try link.connect()
        link.startServer()

        await eventually("the Mac did not delete the row the Host took") { (try? store.waiting(for: "box").map(\.id).sorted()) == ["clash", "twin"] }
        XCTAssertEqual(host.record("new")?.path, "/home/me/trees/new", "the taken row is the Host's record")
        XCTAssertEqual(host.record("clash")?.path, "/home/me/trees/clash", "a skipped row changes nothing on the Host")
        XCTAssertEqual(try store.waiting(for: "gone").map(\.id), ["stays"], "a row of an Environment not connected stays")
        XCTAssertEqual(try store.all(), [own], "the Mac's own records stay")
    }

    func testAChannelThatEndsBeforeTheAnswerLeavesEveryWaitingRow() async throws {
        let paths = paths!, tmux = tmux!
        let mac = try macState(waiting: [("box", row("one", path: "/home/me/trees/one")), ("box", row("two", path: "/home/me/trees/two"))])
        let sent = Gate()
        // The server ends the channel when the rows arrive, before it answers.
        let link = link(macPaths: mac, serve: { request, server in
            if case .adoptWorktrees(let adopt)? = try? request.body(HostRequest.self) {
                XCTAssertEqual(adopt.rows.map(\.id), ["one", "two"])
                sent.close()
                server.stop(.shutdown)
            }
        }, context: { _ in HostServerContext(paths: paths, tmux: tmux, config: { Config() }) })
        try link.connect()
        link.startServer()

        await eventually("the Mac did not send its waiting rows after hello") { sent.isClosed }
        // absence: a channel that ends before the answer deletes no waiting row.
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(try MuxifyWorktreeStore(paths: mac).waiting(for: "box").map(\.id), ["one", "two"], "no row was deleted")
    }
}

/// What a test's Host Server contexts share across threads.
private final class ReceivedWrites: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [(String, RequestID?)] = []
    func ids(_ name: String) -> [RequestID?] { lock.withLock { values.filter { $0.0 == name }.map { $0.1 } } }
    var turns: [String] { lock.withLock { values.map { $0.0 }.filter { $0 != "rename" } } }
    func record(_ id: RequestID?, for name: String) -> Int {
        lock.withLock {
            values.append((name, id))
            return values.filter { $0.0 == name }.count
        }
    }
}

private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var closed = false

    var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    func close() {
        lock.lock()
        closed = true
        lock.unlock()
    }
}

extension HostEnvironmentLinkTests {
    // MARK: - git's questions come back as `ask` (ADR 0089, Credentials)

    /// A bare `origin.git` and a clone `repo` that reaches it over a fake ssh, which asks for a passphrase through
    /// `SSH_ASKPASS` and serves the repository only for the answer `right`.
    private func sshRemote() throws -> String {
        let folder = directory.appendingPathComponent("net")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ssh = folder.appendingPathComponent("ssh")
        try """
        #!/bin/sh
        [ "$SSH_ASKPASS_REQUIRE" = force ] || { echo "ssh would ask on a terminal" >&2; exit 255; }
        answer=$("$SSH_ASKPASS" "Enter passphrase for key '/fake/id': ") || exit 255
        [ "$answer" = right ] || { echo "Permission denied (publickey)." >&2; exit 255; }
        for last; do :; done
        exec /bin/sh -c "$last"
        """.write(to: ssh, atomically: true, encoding: .utf8)
        chmod(ssh.path, 0o755)
        _ = try CommandRunner().run(CommandInvocation(executable: "/bin/sh", arguments: ["-c", """
        cd "$1" && export GIT_CONFIG_NOSYSTEM=1 HOME="$1" GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
        git init -q --bare -b master origin.git
        git init -q -b master repo && cd repo && git commit -q --allow-empty -m first && git push -q ../origin.git master
        git remote add origin "ssh://fake.invalid$1/origin.git" && git config core.sshCommand "$1/ssh"
        """, "muxify", folder.path]), timeout: 30)
        return folder.appendingPathComponent("repo").path
    }

    func testANetworkCommandsQuestionOnTheHostReachesItsAskAndItsAnswerReachesGit() async throws {
        let cli = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("muxify-app-cli").path
        guard FileManager.default.isExecutableFile(atPath: cli) else { throw XCTSkip("no muxify-app-cli beside the tests") }
        let paths = paths!, tmux = tmux!
        let repo = try sshRemote()
        let environment = ["HOME": directory.appendingPathComponent("net").path, "GIT_CONFIG_NOSYSTEM": "1",
                           "PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"]
        let link = link { number in
            HostServerContext(paths: paths, tmux: tmux, config: { Config() }, socketID: "9\(number)",
                              gitNetwork: GitNetworkRunner(helper: cli, scratch: paths.state, environment: environment))
        }
        try link.connect()
        link.startServer()
        await eventually("the server did not answer") { link.features.contains(.git) }

        let asked = AskLog()
        _ = try await link.runGitNetwork(.fetch(root: repo)) { request in
            asked.add(request)
            return "right"
        }
        XCTAssertEqual(asked.all.map(\.prompt), ["Enter passphrase for key '/fake/id': "])
        XCTAssertEqual(asked.all.map(\.secret), [true])

        do {
            _ = try await link.runGitNetwork(.fetch(root: repo)) { _ in nil }
            XCTFail("a cancelled question fetched")
        } catch {
            XCTAssertEqual(GitView.message(for: error, cancelled: "Fetch cancelled."), "Fetch cancelled.")
        }
    }

    func testAnAskThatNoNetworkCommandWaitsForEndsUnavailable() async throws {
        let paths = paths!, tmux = tmux!
        let code = AskLog()
        let link = link(serve: { request, server in
            guard code.claimSend() else { return }
            Task {
                do {
                    _ = try await server.call(MacRequest.ask(AskRequest(prompt: "Password: ", secret: true, operation: "nobody")), as: AskAnswer.self)
                    code.addCode(nil)
                } catch let error as ProtocolError {
                    code.addCode(error.code)
                }
            }
            _ = request
        }, context: { _ in HostServerContext(paths: paths, tmux: tmux, config: { Config() }) })
        try link.connect()
        link.startServer()
        await eventually("the Mac did not answer the ask") { !code.codes.isEmpty }
        XCTAssertEqual(code.codes, [.unavailable])
    }
}

/// What a test's askpass questions and answers were, across threads.
private final class AskLog: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [AskRequest] = []
    private var errorCodes: [ProtocolErrorCode?] = []
    private var didSend = false

    func add(_ request: AskRequest) { lock.lock(); requests.append(request); lock.unlock() }
    var all: [AskRequest] { lock.lock(); defer { lock.unlock() }; return requests }
    func addCode(_ code: ProtocolErrorCode?) { lock.lock(); errorCodes.append(code); lock.unlock() }
    var codes: [ProtocolErrorCode?] { lock.lock(); defer { lock.unlock() }; return errorCodes }
    /// True for the first caller only: the server's handlers run at once, so each must test and set in one step.
    func claimSend() -> Bool { lock.lock(); defer { lock.unlock() }; defer { didSend = true }; return !didSend }
}

/// The `colours` requests that a server got, in the order the link sent them: by id, as the server's handlers run
/// at once.
/// The `git` requests that a server got and the ones the link cancelled, by their case's name.
private final class GitReadLog: @unchecked Sendable {
    private let lock = NSLock()
    private var startedNames: [String] = []
    private var cancelledNames: [String] = []

    func start(_ name: String) { lock.lock(); startedNames.append(name); lock.unlock() }
    func cancel(_ name: String) { lock.lock(); cancelledNames.append(name); lock.unlock() }
    var started: [String] { lock.lock(); defer { lock.unlock() }; return startedNames }
    var cancelled: [String] { lock.lock(); defer { lock.unlock() }; return cancelledNames }
}

private final class ColoursLog: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [(id: Int, request: ColoursRequest)] = []
    var requests: [ColoursRequest] { lock.lock(); defer { lock.unlock() }; return log.sorted { $0.id < $1.id }.map(\.request) }
    func add(_ request: ColoursRequest, id: Int) { lock.lock(); log.append((id, request)); lock.unlock() }
}

private final class ConversationSubscriptions: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [ConversationSubscription] = []
    var all: [ConversationSubscription] { lock.lock(); defer { lock.unlock() }; return log }
    func add(_ subscription: ConversationSubscription) { lock.lock(); log.append(subscription); lock.unlock() }
}

extension HostEnvironmentLinkTests {
    // MARK: - What a Remote App Window changes on the Host, through the link

    /// A link to a Host Server on this test's tmux server and state, once it serves.
    private func servingLink(approvals: ApprovalFolders = ApprovalFolders()) async throws -> HostEnvironmentLink {
        let paths = paths!, tmux = tmux!
        let link = link { _ in HostServerContext(paths: paths, tmux: tmux, config: { Config() }, approvals: approvals) }
        try link.connect()
        link.startServer()
        await eventually("the server did not answer") { link.features.contains(.topics) }
        return link
    }

    private func run(_ link: HostEnvironmentLink, _ request: EnvironmentRequest) async throws -> EnvironmentResponse {
        let response = await link.run(request, client: nil, local: nil)
        return try XCTUnwrap(response, "the serving link ran no request")
    }

    func testPinFromTheMacPinsTheTopicInTheHostsDatabase() async throws {
        let link = try await servingLink()
        guard case .changed(let created) = try await run(link, EnvironmentRequest(.create(title: "Pin From Mac"))),
              let id = created.topicID else { return XCTFail("New Topic did not make a Topic on the Host") }
        let response = try await run(link, EnvironmentRequest(.pin, target: .topic(.id(id))))
        guard case .changed = response else { return XCTFail("Pin answered \(response)") }
        let record = try XCTUnwrap(try TopicStore(paths: paths).read().records.first { $0.id == id })
        XCTAssertTrue(record.isPinned, "Pin did not Pin the Topic in the Host's database")
    }

    func testNewWorktreeFromTheMacMakesTheWorktreeAndItsRecordOnlyOnTheHost() async throws {
        let repository = directory.appendingPathComponent("tree-repo").path
        _ = try CommandRunner().run(CommandInvocation(executable: "/bin/sh", arguments: ["-c", """
        export GIT_CONFIG_NOSYSTEM=1 HOME="$1" GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
        git init -q -b main "$1" && git -C "$1" commit -q --allow-empty -m first
        """, "muxify", repository]), timeout: 30)
        let link = try await servingLink()
        let answered = await link.worktreeStarts(from: repository, local: nil)
        let starts = try XCTUnwrap(answered).get()
        XCTAssertEqual(starts.map(\.branch), ["main"])

        let response = try await run(link, EnvironmentRequest(.createWorktree(name: "from-mac", from: repository, start: .head, open: false)))
        guard case .changed(let change) = response, let id = change.worktreeID else { return XCTFail("New Worktree answered \(response)") }
        let record = try XCTUnwrap(MuxifyWorktreeStore(paths: paths).record(id), "the Host's database has no record of the Worktree")
        XCTAssertEqual(record.path, Folder.local(paths.worktrees.path).real + "/tree-repo/from-mac",
                       "the Worktree is not under the Host's $XDG_STATE_HOME/muxify/worktrees")
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.path + "/.git"))
        let mac = MuxifyWorktreeStore(paths: MuxifyPaths(environment: ["XDG_STATE_HOME": directory.appendingPathComponent("mac-state").path],
                                                         home: "/nonexistent"))
        XCTAssertEqual(try mac.all().map(\.name), [], "the Mac keeps a record of the Host's Worktree")
        guard case .worktrees(let listed) = try await run(link, EnvironmentRequest(.listWorktrees(all: true, from: nil))) else {
            return XCTFail("the Host does not list its Worktrees")
        }
        XCTAssertEqual(listed.map(\.id), [id])
    }

    func testStageAndCommitFromTheMacChangeTheHostsRepository() async throws {
        let repository = directory.appendingPathComponent("commit-repo").path
        let hooks = directory.appendingPathComponent("no-hooks").path
        func git(_ arguments: String) throws -> String {
            try CommandRunner().run(CommandInvocation(executable: "/bin/sh", arguments: ["-c", "GIT_CONFIG_NOSYSTEM=1 git -C \"$1\" " + arguments,
                                                                                         "muxify", repository]), timeout: 30)
        }
        try FileManager.default.createDirectory(atPath: hooks, withIntermediateDirectories: true)
        _ = try CommandRunner().run(CommandInvocation(executable: "/bin/sh", arguments: ["-c", """
        export GIT_CONFIG_NOSYSTEM=1
        git init -q -b main "$1" && cd "$1" && git config user.name t && git config user.email t@t && git config commit.gpgsign false
        git config core.hooksPath "$2" && echo first > host.txt && git add host.txt && git commit -q -m first && echo second > host.txt
        """, "muxify", repository, hooks]), timeout: 30)
        let link = try await servingLink()
        await eventually("the server does not serve git") { link.features.contains(.git) }

        _ = try await link.writeGit(.stage(root: repository, paths: ["host.txt"]))
        XCTAssertEqual(try git("status --porcelain"), "M  host.txt\n", "the stage did not stage host.txt in the Host's repository")
        _ = try await link.writeGit(.commit(root: repository, message: "Committed from the Mac"))
        XCTAssertEqual(try git("log -1 --format=%s"), "Committed from the Mac\n")
        XCTAssertEqual(try git("status --porcelain"), "", "the commit left a change in the Host's repository")
    }

    func testANewSessionInAFolderThatTheHostFoundStartsOnTheHost() async throws {
        let projects = directory.appendingPathComponent("host-folders")
        let folder = projects.appendingPathComponent("host-folder-alpha")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let link = try await servingLink()
        let roots = [SessionPathRoot(path: projects.path + "/*")]
        let output = try await link.sessionPathOutput(roots: roots, arguments: SessionPathDiscovery.arguments(for: roots))
        let found = try XCTUnwrap(SessionPathDiscovery.sessionPaths(in: try XCTUnwrap(output), roots: roots, aliases: [:]).first)
        XCTAssertEqual(URL(fileURLWithPath: found.folder.path).resolvingSymlinksInPath().path, folder.resolvingSymlinksInPath().path)

        let response = try await run(link, EnvironmentRequest(.newSession(sessionPath: found.folder.path, name: found.name)))
        guard case .changed = response else { return XCTFail("New Session answered \(response)") }
        let sessions = try tmux.run(["list-sessions", "-F", "#{session_name}|#{session_path}"]).split(separator: "\n").map(String.init)
        let started = sessions.first { $0.hasPrefix("host-folder-alpha|") }.map { String($0.dropFirst("host-folder-alpha|".count)) }
        XCTAssertEqual(started.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }, folder.resolvingSymlinksInPath().path,
                       "the Host's folder started no Session on the Host: \(sessions)")
    }

    func testTheChatViewsPasteAndEnterReachTheHostsPaneAsOneBracketedPasteAndOneEnter() async throws {
        let link = try await servingLink()
        let out = directory.appendingPathComponent("chat.input")
        // An Agent's Pane: it asks for bracketed paste, as Claude Code does, and keeps each byte it gets.
        let pane = try tmux.run(["new-window", "-d", "-P", "-F", "#{pane_id}", "-t", "=work:",
                                 "printf '\\033[?2004h'; stty raw -echo; exec cat > \(Tmux.shellQuote(out.path))"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        await eventually("cat did not start") { (try? self.tmux.run(["display-message", "-p", "-t", pane, "#{pane_current_command}"]))?
            .trimmingCharacters(in: .whitespacesAndNewlines) == "cat" }
        let text = "from the Remote App Window\nsecond line"
        _ = try await link.view(.paste(pane: pane, text: text))
        _ = try await link.view(.sendKeys(target: pane, keys: ["Enter"], literal: false, client: nil))
        let expected = Data("\u{1B}[200~\(text)\u{1B}[201~\r".utf8)
        await eventually("the Host Pane did not get one paste and one Enter") { (try? Data(contentsOf: out)) == expected }
        XCTAssertEqual(String(decoding: (try? Data(contentsOf: out)) ?? Data(), as: UTF8.self).debugDescription,
                       String(decoding: expected, as: UTF8.self).debugDescription)
    }

    func testAnApprovalOnTheHostReachesTheLinkAndAllowFromTheMacIsTheHooksDecision() async throws {
        let folders = ApprovalFolders(root: directory.appendingPathComponent("r", isDirectory: true))
        let link = try await servingLink(approvals: folders)
        await eventually("the server does not serve approvals") { link.features.contains(.approvals) }
        let conversation = "7b0c1d2e-0a1b-4c3d-8e4f-5a6b7c8d9e0f"
        let transcript = directory.appendingPathComponent("c.jsonl")
        try Data((#"{"type":"user","message":{"role":"user","content":"make x"}}"# + "\n").utf8).write(to: transcript)
        let pane = try tmux.run(["new-window", "-d", "-P", "-F", "#{pane_id}", "-t", "=work:", "exec sleep 600"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try tmux.run(["set-option", "-pq", "-t", pane, Tmux.agentConversationOption, conversation, ";",
                      "set-option", "-pq", "-t", pane, Tmux.agentTranscriptOption, transcript.path, ";",
                      "set-option", "-pq", "-t", pane, Tmux.agentOption, "claude", ";",
                      "set-option", "-pq", "-t", pane, Tmux.agentStatusOption, "working"])
        var items: [ConversationItem] = []
        let watch = link.watchConversation(.pane(pane), after: nil, have: nil, watch: true) { items += $0 }
        defer { watch.cancel() }
        await eventually("the Host Server does not watch the conversation for the Chat View") { folders.isWatched(conversation) }

        // A Claude Code PermissionRequest for Bash with no suggestions, as the Extension's hook gets it on the Host.
        let payload: JSONValue = .object([
            "session_id": .string(conversation), "hook_event_name": .string("PermissionRequest"), "tool_name": .string("Bash"),
            "tool_input": .object(["command": .string("touch x"), "description": .string("Make a file")]),
            "permission_mode": .string("default"), "permission_suggestions": .array([]),
        ])
        let hook = try XCTUnwrap(ApprovalHook(agent: .claude, payload: try JSONEncoder().encode(payload), timeout: 600, folders: folders,
                                              ledger: paths, joinLimit: longerThanEveryWait))
        let decided = expectation(description: "the hook decided")
        let decision = Locked<String?>(nil)
        Thread { decision.value = hook.run(); decided.fulfill() }.start()

        await eventually("the Host's Approval did not reach the link") {
            items.contains { if case .approval(let approval) = $0 { approval.id == hook.id } else { false } }
        }
        let approval = try XCTUnwrap(items.lazy.compactMap { if case .approval(let approval) = $0 { approval } else { nil } }.first)
        XCTAssertFalse(approval.options.map(\.id).contains("always"), "a payload with no suggestions offered \"Always allow…\"")
        let answer = ApprovalAnswer(request: RequestID(UUID().uuidString.lowercased())!, approval: hook.id, option: "allow")
        let result = try await link.answer(answer)
        XCTAssertEqual(result, .won)
        await fulfillment(of: [decided], timeout: 10)
        XCTAssertEqual(decision.value, #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#)
        await eventually("the card's Approval did not close") {
            items.contains(.approvalClosed(ApprovalClosed(id: hook.id, by: .chat)))
        }
    }
}

/// One value that a thread writes and the test reads.
private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

/// The masters that a link opened, and a way to end the last one, as SSH does when the network goes.
private final class MasterEnds: @unchecked Sendable {
    private let lock = NSLock()
    private var ends: [@Sendable () -> Void] = []
    var count: Int { lock.lock(); defer { lock.unlock() }; return ends.count }
    func opened(_ onEnd: @escaping @Sendable () -> Void) { lock.lock(); ends.append(onEnd); lock.unlock() }
    func end() { lock.lock(); let last = ends.last; lock.unlock(); last?() }
}

/// The `environment` subscription of a test's server, which the test sends the server's Client on.
private final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var request: ProtocolIncomingRequest?
    private var waiting: [EnvironmentServer] = []

    func start(_ request: ProtocolIncomingRequest) {
        lock.withLock {
            self.request = request
            waiting.forEach { send($0) }
            waiting = []
        }
    }

    func send(client pid: Int?) {
        let server = EnvironmentServer(isRunning: true, home: "/home/me",
                                       ownClient: pid.map { ViewCommandExecutor.Client(tty: "client-\($0)", pid: $0) })
        lock.withLock { if request == nil { waiting.append(server) } else { send(server) } }
    }

    private func send(_ server: EnvironmentServer) {
        _ = request?.sendEvent(EnvironmentItem(changes: [.server(server)]), key: "environment")
    }
}
