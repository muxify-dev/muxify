#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// The Host Server's Environment through a pair of pipes in this process: a protocol client and `HostServer` against
/// a throwaway tmux server and a temporary state database.
final class HostServerTests: DescriptorCheckedTestCase {
    private var directory: URL!
    private var tmux: TmuxServer!
    private var paths: MuxifyPaths!
    private var servers: [ProtocolServer] = []
    private var clients: [ProtocolClient] = []
    private var consumers: [Task<Void, Never>] = []
    private var clientProcess: Process?
    /// What the publisher of a Mac with colours sent its Listener, and its connections.
    private let sent = SentLines()
    private var saved: [String: String?] = [:]
    private var socket: String { directory.appendingPathComponent("s").path }
    /// The Host's `TMPDIR`, where uploads go.
    private var uploads: URL { directory.appendingPathComponent("tmp", isDirectory: true) }
    /// The folders of the Approval rendezvous, in place of the user's own.
    private var runtime: URL { directory.appendingPathComponent("r", isDirectory: true) }

    override class func setUp() {
        super.setUp()
        signal(SIGPIPE, SIG_IGN)
    }

    override func setUpWithError() throws {
        _ = try requireTmux()
        // A short path: a socket path must fit in 104 bytes.
        directory = URL(fileURLWithPath: "/tmp/mxh-" + UUID().uuidString.prefix(8), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        tmux = TmuxServer(socketPath: socket, configPath: "/dev/null")
        paths = MuxifyPaths(environment: ["XDG_STATE_HOME": directory.appendingPathComponent("state").path], home: "/nonexistent")
        for name in ["TMUX", "TMUX_PANE", "TMUX_TMPDIR", "MUXIFY_RUNTIME_DIR", "SHELL"] { saved[name] = ProcessInfo.processInfo.environment[name] }
        unsetenv("TMUX")
        unsetenv("TMUX_PANE")
        setenv("TMUX_TMPDIR", directory.path, 1)
        // As in the e2e Sandbox, keep the user's shell startup files out of the throwaway server.
        setenv("SHELL", "/bin/sh", 1)
        // Each Host Server's context takes its Approval folders from here.
        setenv("MUXIFY_RUNTIME_DIR", runtime.path, 1)
        try tmux.run(["new-session", "-d", "-s", "work", "-x", "120", "-y", "40", "-c", directory.path])
        try FileManager.default.createDirectory(at: uploads, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        consumers.forEach { $0.cancel() }
        clients.forEach { $0.close() }
        for server in servers { _ = await server.wait() }
        if let clientProcess, clientProcess.isRunning {
            clientProcess.terminate()
            // `waitUntilExit` can miss the exit in an async tearDown and wait for ever: wait for the pid, a while at most,
            // then kill it.
            let pid = clientProcess.processIdentifier
            if !(await eventually("", timeout: 5, fail: ignoreTheTimeout, until: { kill(pid, 0) != 0 })) {
                kill(pid, SIGKILL)
                await eventually("the Client's process outlived SIGKILL") { kill(pid, 0) != 0 }
            }
        }
        // XCTest keeps every test case to the end of the run, and with it what the test case holds: let go of the
        // servers, clients and the Client's input, whose descriptors would stay open (DescriptorCheck).
        try? (clientProcess?.standardInput as? Pipe)?.fileHandleForWriting.close()
        clientProcess = nil
        consumers = []
        clients = []
        servers = []
        if let actual = try? tmux?.run(["display-message", "-p", "#{socket_path}"]),
           actual.trimmingCharacters(in: .whitespacesAndNewlines) == socket {
            _ = try? tmux.run(["kill-server"])
        }
        for (name, value) in saved {
            if let value { setenv(name, value, 1) } else { unsetenv(name) }
        }
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: - The environment subscription

    func testTheFirstItemHoldsEveryKeyAndATmuxChangeAndAnotherProcesssTopicPushTheirKeys() async throws {
        try tmux.run(["new-session", "-d", "-s", "other"])
        let external = TopicStore(paths: paths)
        try external.write { try $0.create(TopicRecord(id: "first", title: "First")) }
        let client = try await connect()
        let recorder = subscribe(client)

        await eventually("no first item") { !recorder.items.isEmpty }
        let first = try XCTUnwrap(recorder.items.first)
        let work = "session " + (try sessionID("work"))
        XCTAssertEqual(Set(first.map(\.key)), [work, "session \(try sessionID("other"))", "topic first", "server"])
        guard case .server(let server)? = first.first(where: { $0.key == "server" }) else { return XCTFail("no server event") }
        XCTAssertTrue(server.isRunning)
        XCTAssertEqual(server.socketPath, socket)
        XCTAssertNotNil(server.serverID, "the Mac stamps sourceID from it")
        XCTAssertEqual(server.hostName, Tmux.hostName)
        XCTAssertNil(server.ownClient)
        try await settle(recorder)

        try tmux.run(["split-window", "-d", "-t", "work:"])
        await eventually("a split did not push its Session") { recorder.keys.contains(work) }
        XCTAssertFalse(recorder.keys.contains("topic first"), "a tmux change pushed a Topic")
        try await settle(recorder)

        try external.write { try $0.update("first") { $0.title = "Second" } }
        await eventually("a Topic written by another process did not push its key") { recorder.keys.contains("topic first") }
        guard case .topic(_, let record)? = recorder.items.joined().last(where: { $0.key == "topic first" }) else { return XCTFail("no topic") }
        XCTAssertEqual(record?.title, "Second")
    }

    func testAnEnvironmentRequestAnswersItsResponseAfterTheSubscriptionPushedItsTopic() async throws {
        let tap = FrameTap()
        let client = try await connect(tap: tap)
        let recorder = subscribe(client)
        await eventually("no first item") { !recorder.items.isEmpty }
        try await settle(recorder)

        let response = try await client.call(HostRequest.environment(EnvironmentRequest(.create(title: "Made"))), as: EnvironmentResponse.self)
        guard case .changed(let change) = response, let id = change.topicID else { return XCTFail("unexpected \(response)") }
        // The server reads before it answers, so the event came before the `end` on the wire, not at a later tick of
        // `data_version`.
        XCTAssertTrue(tap.items.contains { (try? $0.payload(EnvironmentItem.self))?.changes.contains { $0.key == "topic \(id)" } == true },
                      "the created Topic's event did not come before the answer")
        XCTAssertEqual(try TopicStore(paths: paths).read().records.map(\.title), ["Made"])

        do {
            _ = try await client.call(HostRequest.environment(EnvironmentRequest(.rename(title: "x"), target: .topic(.id("missing")))),
                                      as: EnvironmentResponse.self)
            XCTFail("a failed request must not end ok")
        } catch let error as ProtocolError {
            XCTAssertEqual(error.code, .failed)
            XCTAssertFalse(error.message.isEmpty)
        }
    }

    func testMarkReadClearsTheUnreadMarksAndWritesTheRememberedSessions() async throws {
        var record = TopicRecord(id: "t", title: "Topic")
        record.isUnread = true
        try TopicStore(paths: paths).write { try $0.create(record) }
        try tmux.run(["set-option", "-t", "=work:", "@muxify_topic", "t"])
        let pane = try tmuxOutput(["display-message", "-p", "-t", "=work:", "#{pane_id}"])
        try tmux.run(["set-option", "-p", "-t", pane, Tmux.agentUnreadOption, "1"])
        let client = try await connect()

        try await client.call(HostRequest.markRead(MarkRead(topics: ["t"], panes: [pane])))

        let after = try XCTUnwrap(try TopicStore(paths: paths).read().records.first { $0.id == "t" })
        XCTAssertFalse(after.isUnread)
        XCTAssertEqual(after.sessions.compactMap { $0["name"]?.string }, ["work"])
        XCTAssertEqual(try tmuxOutput(["show-options", "-pqv", "-t", pane, Tmux.agentUnreadOption]), "")
    }

    func testWithManualReadAVisitKeepsTheUnreadMarksAndMarkReadStillClearsThem() async throws {
        var record = TopicRecord(id: "t", title: "Topic")
        record.isUnread = true
        try TopicStore(paths: paths).write { try $0.create(record) }
        try tmux.run(["set-option", "-t", "=work:", "@muxify_topic", "t"])
        let pane = try tmuxOutput(["display-message", "-p", "-t", "=work:", "#{pane_id}"])
        // Mark Read reads Agents only, and a shell is no Agent.
        try tmux.run(["respawn-pane", "-k", "-t", pane, "exec sleep 600"])
        await eventually("the Pane still runs its shell") {
            (try? self.tmuxOutput(["display-message", "-p", "-t", pane, "#{pane_current_command}"])) == "sleep"
        }
        for (option, value) in [(Tmux.agentOption, "claude"), (Tmux.agentStatusOption, "done"), (Tmux.agentUnreadOption, "1")] {
            try tmux.run(["set-option", "-p", "-t", pane, option, value])
        }
        func unread() throws -> [Bool?] {
            [try TopicStore(paths: paths).read().records.first { $0.id == "t" }?.isUnread,
             try tmuxOutput(["show-options", "-pqv", "-t", pane, Tmux.agentUnreadOption]) == "1"]
        }
        let config = directory.appendingPathComponent("config.yml")
        try "notifications:\n  manual_read: true\n".write(to: config, atomically: true, encoding: .utf8)
        let hostPaths = MuxifyPaths(environment: ["XDG_STATE_HOME": directory.appendingPathComponent("state").path, "MUXIFY_CONFIG": config.path],
                                    home: "/nonexistent")
        let client = try await connect(context: HostServerContext(paths: hostPaths, tmux: tmux, temporaryDirectory: uploads.path))
        let visit = HostRequest.markRead(MarkRead(topics: ["t"], panes: [pane]))

        try await client.call(visit)
        XCTAssertEqual(try unread(), [true, true], "a visit read with manual_read on")

        _ = try await client.call(HostRequest.environment(EnvironmentRequest(.markRead(.read, scope: .topic), target: .topic(.id("t")))),
                                  as: EnvironmentResponse.self)
        XCTAssertEqual(try unread(), [false, false], "Mark Read must read with manual_read on")

        // The server reads the Config for each visit, so an edit on the Host takes effect with no restart.
        _ = try await client.call(HostRequest.environment(EnvironmentRequest(.markRead(.unread, scope: .topicMark), target: .topic(.id("t")))),
                                  as: EnvironmentResponse.self)
        try tmux.run(["set-option", "-p", "-t", pane, Tmux.agentUnreadOption, "1"])
        try "notifications:\n  manual_read: false\n".write(to: config, atomically: true, encoding: .utf8)
        try await client.call(visit)
        XCTAssertEqual(try unread(), [false, false], "a visit did not read after manual_read went off")
    }

    func testOwnClientIsNullUntilTheMarkerNamesAnAttachedClient() async throws {
        let nonce = "n" + UUID().uuidString.prefix(8).lowercased()
        let client = try await connect(nonce: nonce)
        let recorder = subscribe(client)
        await eventually("no first item") { recorder.server != nil }
        XCTAssertNil(recorder.server?.ownClient)

        let attached = try attachClient(to: "work")
        await eventually("the attached Client was not pushed") { recorder.server?.clients.contains { $0.tty == attached.tty } == true }
        XCTAssertNil(recorder.server?.ownClient, "a Client with no marker is not the own Client")

        let value = [String(attached.pid), attached.tty, "/home/u", "box", "remote"].joined(separator: Tmux.separator)
        try tmux.run(["set-option", "-sq", ClientMarker.option(nonce: nonce), value])
        await eventually("the marker's Client was not pushed") { recorder.server?.ownClient == attached }
    }

    // MARK: - Capabilities and Request ids

    func testTheServerDeclaresItsCapabilitiesAndAClientThatDeclaredNoneGetsNoneOfThem() async throws {
        let client = try await connect()
        let session = try await client.connect()
        XCTAssertEqual(session.peerCapabilities, ["request", "snapshot", "topic-detail", "ranked-session-paths", "browser-tabs",
                                                  "status-line", "board", "go-to", "bench-line", "conversation", "approvals",
                                                  "git-parts", "turn-spans", "topic-windows", "new-session-path", "agent-phase", "subagents", "tasks", "sort-keys", "say-request", "kill-pane", "edit-tabs", "reopen-tabs", "place-after"])
        let recorder = subscribe(client)
        await eventually("no first item") { !recorder.items.isEmpty }
        let before = try windows(of: "work")

        let request = EnvironmentRequest(.newWindow(command: nil), target: .sessionName("work"), request: RequestID(UUID().uuidString))
        do {
            _ = try await client.call(HostRequest.environment(request), as: EnvironmentResponse.self)
            XCTFail("a Request id from a client that did not declare request must not run")
        } catch let error as ProtocolError {
            XCTAssertEqual(error.code, .unsupported)
            XCTAssertTrue(error.message.contains("request"), error.message)
        }
        XCTAssertEqual(try windows(of: "work"), before, "the refused request changed the Host")

        _ = try await client.call(HostRequest.environment(EnvironmentRequest(.create(title: "Plain"))), as: EnvironmentResponse.self)
        await eventually("the created Topic's event did not come") { recorder.keys.contains { $0.hasPrefix("topic ") } }
        let base = ["session ", "topic ", "server"]
        for key in recorder.keys {
            XCTAssertTrue(base.contains { key.hasPrefix($0) }, "a client that declared no capability got the key \(key)")
        }
    }

    func testANewWindowWithADirectoryNeedsTopicWindowsAndWithoutOneItDoesNot() async throws {
        try TopicStore(paths: paths).write { try $0.create(TopicRecord(id: "t", title: "Topic")) }
        try tmux.run(["set-option", "-t", "=work:", "@muxify_topic", "t"])
        let folder = directory.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sessions = { try self.tmuxOutput(["list-sessions", "-F", "#{session_name}"]).split(separator: "\n").count }
        let before = (try windows(of: "work"), try sessions())
        let inFolder = HostRequest.environment(EnvironmentRequest(.newWindow(command: nil, directory: folder.path), target: .topic(.id("t"))))

        let undeclared = try await connect()
        do {
            _ = try await undeclared.call(inFolder, as: EnvironmentResponse.self)
            XCTFail("a directory from a client that did not declare topic-windows must not run")
        } catch let error as ProtocolError {
            XCTAssertEqual(error.code, .unsupported)
            XCTAssertTrue(error.message.contains("topic-windows"), error.message)
        }
        XCTAssertEqual(try windows(of: "work"), before.0, "the refused request opened a Window in the current Session")
        XCTAssertEqual(try sessions(), before.1)

        let plain = try await undeclared.call(HostRequest.environment(EnvironmentRequest(.newWindow(command: nil), target: .sessionName("work"))),
                                              as: EnvironmentResponse.self)
        guard case .changed = plain else { return XCTFail("a new_window with no directory needs no capability: \(plain)") }

        let declared = try await connect(capabilities: ["topic-windows"])
        let opened = try await declared.call(inFolder, as: EnvironmentResponse.self)
        guard case .changed = opened else { return XCTFail("unexpected \(opened)") }
        XCTAssertEqual(try sessions(), before.1 + 1, "the Topic had no Session in the folder, so one was added")
    }

    func testAWriteWithARequestIDSentTwiceChangesTheHostOnceAndGivesTheFirstAnswerBothTimes() async throws {
        let client = try await connect(capabilities: ["request"])
        let before = try windows(of: "work")
        let request = HostRequest.environment(EnvironmentRequest(.newWindow(command: nil), target: .sessionName("work"),
                                                                 request: RequestID(UUID().uuidString)))

        let first = try await client.call(request, as: EnvironmentResponse.self)
        let second = try await client.call(request, as: EnvironmentResponse.self)

        guard case .changed(let change) = first, let window = change.window else { return XCTFail("unexpected \(first)") }
        XCTAssertEqual(second, first)
        XCTAssertEqual(try windows(of: "work"), before + [window.rawValue])
    }

    func testASayWithARequestIDNeedsTheSayRequestCapabilityAndASayWithoutOneDoesNot() async throws {
        let id = RequestID(UUID().uuidString)
        let keyed = HostRequest.say(ConversationSay(conversation: "c-1", text: "go on", request: id))
        let plain = HostRequest.say(ConversationSay(conversation: "c-1", text: "go on"))
        let old = try await connect(capabilities: ["conversation"])
        for (request, name) in [(keyed, "keyed"), (plain, "plain")] {
            do {
                _ = try await old.call(request, as: ConversationSaid.self)
                XCTFail("no conversation \(name)")
            } catch let error as ProtocolError {
                XCTAssertEqual(error.code == .unsupported, name == "keyed", "\(name): \(error)")
            }
        }
        let new = try await connect(capabilities: ["conversation", "say-request"])
        do {
            _ = try await new.call(keyed, as: ConversationSaid.self)
            XCTFail("no conversation")
        } catch let error as ProtocolError {
            XCTAssertNotEqual(error.code, .unsupported, "a client that declared it is served: \(error)")
        }
    }

    func testAClashAReadAndARequestInDoubtEachFailWithAKindOfTheirOwn() async throws {
        let client = try await connect(capabilities: ["request"])
        let id = RequestID(UUID().uuidString)
        _ = try await client.call(HostRequest.environment(EnvironmentRequest(.newWindow(command: nil), target: .sessionName("work"), request: id)),
                                  as: EnvironmentResponse.self)
        let before = try windows(of: "work")

        let clash = try await failure(of: EnvironmentRequest(.create(title: "Other"), request: id), from: client)
        XCTAssertEqual(clash?.kind, .requestClash)
        XCTAssertEqual(clash?.phase, .nothingChanged)
        XCTAssertEqual(try TopicStore(paths: paths).read().records.count, 0, "the clash made a Topic")

        let read = try await failure(of: EnvironmentRequest(.list, request: RequestID(UUID().uuidString)), from: client)
        XCTAssertEqual(read?.kind, .requestOnRead)

        // A first send that wrote its records and never finished: the store writes the `started` row with them.
        let started = EnvironmentRequest(.newWindow(command: nil), target: .sessionName("work"), request: RequestID(UUID().uuidString))
        try TopicStore(paths: paths, request: PendingRequest(started)).write { try $0.create(TopicRecord(id: "t", title: "T")) }
        let inDoubt = try await failure(of: started, from: client)
        XCTAssertEqual(inDoubt?.kind, .requestInDoubt)
        XCTAssertEqual(inDoubt?.phase, .recordSaved)
        XCTAssertEqual(try windows(of: "work"), before, "a refused Request changed tmux")
    }

    func testTwoHostServersOnOneDatabaseApplyOneRequestIDOneTime() async throws {
        let one = try await connect(context: HostServerContext(paths: paths, tmux: tmux, socketID: "one", temporaryDirectory: uploads.path),
                                    capabilities: ["request"])
        let two = try await connect(context: HostServerContext(paths: paths, tmux: tmux, socketID: "two", temporaryDirectory: uploads.path),
                                    capabilities: ["request"])
        let before = try windows(of: "work")
        let request = HostRequest.environment(EnvironmentRequest(.newWindow(command: nil), target: .sessionName("work"),
                                                                 request: RequestID(UUID().uuidString)))

        async let first = one.call(request, as: EnvironmentResponse.self)
        async let second = two.call(request, as: EnvironmentResponse.self)
        let answers = try await [first, second]

        XCTAssertEqual(answers[0], answers[1])
        XCTAssertEqual(try windows(of: "work").count, before.count + 1)
    }

    // A login shell can change the Window name and the Pane command between a push and a read.
    private func startQuietPane() async throws {
        // tmux can still rename the Window after the Pane already reports sleep.
        try tmux.run(["rename-window", "-t", "=work:", "work"])
        try tmux.run(["respawn-pane", "-k", "-t", "=work:", "exec sleep 600"])
        try await eventually("the Pane does not run its program") {
            try self.tmuxOutput(["display-message", "-p", "-t", "=work:", "#{pane_current_command}"]) == "sleep"
        }
    }

    // MARK: - The topic subscription

    func testATopicSubscriptionPushesTheDetailFirstThenAfterASplitAndARenameAsShowAnswersIt() async throws {
        try await startQuietPane()
        try TopicStore(paths: paths).write { try $0.create(TopicRecord(id: "t", title: "Topic")) }
        try tmux.run(["set-option", "-t", "=work:", "@muxify_topic", "t"])
        let tap = FrameTap()
        let client = try await connect(capabilities: ["topic-detail"], tap: tap)
        let recorder = subscribe(client, topic: "t")

        await eventually("no first item") { !recorder.items.isEmpty }
        let first = try XCTUnwrap(recorder.detail)
        XCTAssertEqual(first.label, "Topic")
        XCTAssertEqual(first.sessions.map(\.name), ["work"])
        XCTAssertEqual(first.sessions.first?.windows.first?.panes.count, 1)
        try await settle(recorder)
        let show = HostRequest.environment(EnvironmentRequest(.show, target: .topic(.id("t"))))
        let shown = try await client.call(show, as: EnvironmentResponse.self)
        XCTAssertEqual(recorder.latest, .some(shown), "the item is not what show answers")

        try tmux.run(["split-window", "-d", "-t", "=work:", "exec sleep 600"])
        await eventually("a split of the Topic's Session did not push both Pane commands") {
            recorder.detail?.sessions.first?.windows.first?.panes.map(\.command) == ["sleep", "sleep"]
        }
        try await settle(recorder)

        _ = try await client.call(HostRequest.environment(EnvironmentRequest(.rename(title: "Renamed"), target: .topic(.id("t")))),
                                  as: EnvironmentResponse.self)
        // The server reads again before it answers, so the new detail came before the `end` on the wire.
        XCTAssertTrue(tap.items.contains { frame in
            guard case .topic(let detail)? = try? frame.payload(TopicDetailItem.self) else { return false }
            return detail.label == "Renamed"
        }, "the rename's detail did not come before the answer")
        await eventually("the rename's detail did not reach the subscriber") { recorder.detail?.label == "Renamed" }
        XCTAssertEqual(recorder.items.count, 1, "one change pushed more than one item")
        let renamed = try await client.call(show, as: EnvironmentResponse.self)
        XCTAssertEqual(recorder.latest, .some(renamed), "the item is not what show answers")
    }

    func testASlowTopicReadIsLoggedWithWhereItsTimeWentAndTheNextSlowReadWaitsForTheInterval() async throws {
        try TopicStore(paths: paths).write { try $0.create(TopicRecord(id: "t", title: "Topic")) }
        try tmux.run(["set-option", "-t", "=work:", "@muxify_topic", "t"])
        let log = Messages()
        // With no threshold, every read is slow.
        let client = try await connect(capabilities: ["topic-detail"], slow: 0, log: { log.add($0) })
        let recorder = subscribe(client, topic: "t")
        await eventually("no first item") { !recorder.items.isEmpty }
        try await settle(recorder)

        try tmux.run(["split-window", "-d", "-t", "=work:"])
        await eventually("a split did not push the Topic's detail") { recorder.detail?.sessions.first?.windows.first?.panes.count == 2 }

        let reads = log.all.filter { $0.contains("topic read") }
        XCTAssertEqual(reads.count, 1, "a second slow read within the interval got a line: \(log.all)")
        let read = try XCTUnwrap(reads.first)
        XCTAssertNotNil(read.wholeMatch(of: #/muxify server: topic read \d+\.\d s for 1 Topic: tmux \d+\.\d in \d+ calls?, Browser Tabs \d+\.\d, config \d+\.\d, records and the rest \d+\.\d/#), read)
        XCTAssertFalse(read.contains("Topic\""), "the Topic's title went to the log")
        XCTAssertTrue(log.all.contains { $0.contains(" subscribe topic: first item in ") }, "\(log.all)")
    }

    func testSlowReadLinesTellHowManySlowReadsTheyHeldBackAndTheSlowest() {
        let log = Messages()
        var now: TimeInterval = 100
        let lines = SlowReadLines(slow: 0.5, interval: 60, now: { now }) { log.add($0) }
        lines.offer(TopicReadClock.Reading(seconds: 0.6, topics: 1))
        lines.offer(TopicReadClock.Reading(seconds: 2.4, topics: 1))
        lines.offer(TopicReadClock.Reading(seconds: 0.4, topics: 1))
        lines.offer(TopicReadClock.Reading(seconds: 0.7, topics: 2))
        now += 59
        lines.offer(TopicReadClock.Reading(seconds: 0.5, topics: 1))
        XCTAssertEqual(log.all.count, 1)
        now += 1
        lines.offer(TopicReadClock.Reading(seconds: 1.0, topics: 2, tmux: 0.8, tmuxCalls: 2))
        XCTAssertEqual(log.all, [
            "topic read 0.6 s for 1 Topic: tmux 0.0 in 0 calls, Browser Tabs 0.0, config 0.0, records and the rest 0.6",
            "topic read 1.0 s for 2 Topics: tmux 0.8 in 2 calls, Browser Tabs 0.0, config 0.0, records and the rest 0.2; "
                + "3 slow reads not logged since the line before, the slowest 2.4 s",
        ])
    }

    func testForgettingTheTopicPushesANullItem() async throws {
        let client = try await connect(capabilities: ["topic-detail"])
        let created = try await client.call(HostRequest.environment(EnvironmentRequest(.create(title: "Gone"))), as: EnvironmentResponse.self)
        guard case .changed(let change) = created, let id = change.topicID else { return XCTFail("unexpected \(created)") }
        let recorder = subscribe(client, topic: id)
        await eventually("no first item") { recorder.detail?.label == "Gone" }

        _ = try await client.call(HostRequest.environment(EnvironmentRequest(.forget(choices: [], worktrees: []), target: .topic(.id(id)))),
                                  as: EnvironmentResponse.self)

        await eventually("forgetting the Topic did not push null") { recorder.items.count == 2 }
        XCTAssertEqual(recorder.items.last, .some(nil))
    }

    func testTwoTopicSubscriptionsOnOneChannelPushApartAndCancellingOneLeavesTheOther() async throws {
        try TopicStore(paths: paths).write { transaction in
            try transaction.create(TopicRecord(id: "a", title: "A"))
            try transaction.create(TopicRecord(id: "b", title: "B"))
        }
        let client = try await connect(capabilities: ["topic-detail"])
        let a = subscribe(client, topic: "a")
        let b = subscribe(client, topic: "b")
        await eventually("no first items") { a.detail?.label == "A" && b.detail?.label == "B" }
        try await settle(a)
        try await settle(b)

        try await rename("a", to: "A2", on: client)
        await eventually("the rename of a did not push a") { a.detail?.label == "A2" }
        XCTAssertTrue(b.items.isEmpty, "the rename of a pushed b")

        a.cancel()
        await eventually("the cancel did not end the subscription") { a.ended }
        try await rename("b", to: "B2", on: client)
        await eventually("cancelling a ended b") { b.detail?.label == "B2" }
    }

    func testAClientThatDidNotDeclareTopicDetailGetsUnsupportedForATopicSubscription() async throws {
        let client = try await connect()
        let events = client.subscribe(HostRequest.subscribe(.topic(TopicSubscription(id: "t"))), as: TopicDetailItem.self)
        do {
            for try await item in events { XCTFail("an item came: \(String(describing: item))") }
            XCTFail("the subscription ended ok")
        } catch let error as ProtocolError {
            XCTAssertEqual(error.code, .unsupported)
            XCTAssertTrue(error.message.contains("topic-detail"), error.message)
        }
    }

    private func rename(_ topic: String, to title: String, on client: ProtocolClient) async throws {
        _ = try await client.call(HostRequest.environment(EnvironmentRequest(.rename(title: title), target: .topic(.id(topic)))),
                                  as: EnvironmentResponse.self)
    }

    /// The `TopicFailure` that a request ends with; nil, with a failure of the test, when it ends otherwise.
    private func failure(of request: EnvironmentRequest, from client: ProtocolClient) async throws -> TopicFailure? {
        do {
            let response = try await client.call(HostRequest.environment(request), as: EnvironmentResponse.self)
            XCTFail("the request ended ok: \(response)")
        } catch let error as ProtocolError {
            XCTAssertEqual(error.code, .failed)
            XCTAssertEqual(error.message, error.topicFailure?.message)
            return error.topicFailure
        }
        return nil
    }

    private func windows(of session: String) throws -> [String] {
        try tmuxOutput(["list-windows", "-t", "=" + session + ":", "-F", "#{window_id}"]).split(separator: "\n").map(String.init)
    }

    // MARK: - The snapshot subscription

    func testASnapshotSubscriberGetsTheViewWithItsSidebarFirstAndANewItemOnlyWhenAnotherProcessMakesATopic() async throws {
        try await startQuietPane()
        let client = try await connect(capabilities: ["snapshot", "board", "bench-line"])
        let recorder = subscribeSnapshot(client)

        await eventually("no first snapshot item") { !recorder.items.isEmpty }
        let first = try XCTUnwrap(recorder.items.first)
        XCTAssertEqual(first.sidebar, EnvironmentShown.Sidebar(), "the Config's default sidebar")
        XCTAssertNil(first.capabilities, "a snapshot item carries no capabilities")
        XCTAssertEqual(first.snapshot.sessions.map(\.name), ["work"])
        XCTAssertEqual(first.snapshot.cards, [])
        let quiet = await settled("the snapshot subscription did not settle") { recorder.items }.count

        // absence: several `data_version` ticks and the control Client's reads change nothing that the view shows.
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertEqual(recorder.items.count, quiet, "an item came while nothing changed: \(recorder.items.dropFirst(quiet))")

        // As `topic new` makes it: another connection to the same muxify.db.
        try TopicStore(paths: paths).write { try $0.create(TopicRecord(id: "made", title: "Made")) }
        await eventually("a Topic made by another process pushed no snapshot item") { recorder.items.count > quiet }
        let ids = recorder.items.last?.snapshot.cards.compactMap { card -> String? in
            if case .topic(let topic, _, _) = card { return topic.id }
            return nil
        }
        XCTAssertEqual(ids, ["made"])
    }

    func testAConfigChangeOfTheSidebarPushesANewSnapshotItem() async throws {
        let (context, home) = configContext()
        let folder = home.appendingPathComponent(".config/muxify", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("config.yaml")
        try "sidebar:\n  sessions: true\n".write(to: file, atomically: true, encoding: .utf8)
        let client = try await connect(context: context, capabilities: ["snapshot", "board", "bench-line"])
        let recorder = subscribeSnapshot(client)
        await eventually("no first snapshot item") { !recorder.items.isEmpty }
        XCTAssertEqual(recorder.items.first?.sidebar.sessions, true)

        try "sidebar:\n  sessions: false\n".write(to: file, atomically: true, encoding: .utf8)
        await eventually("a change of the Config's sidebar pushed no snapshot item") {
            recorder.items.last?.sidebar.sessions == false
        }
        XCTAssertEqual(recorder.items.last?.sidebar.topics, true)
        XCTAssertEqual(recorder.items.last?.snapshot.cards, recorder.items.first?.snapshot.cards, "only the sidebar changed")
    }

    func testOnlyAClientThatDeclaredBoardGetsTheBoardSessionsAndTheDormantCards() async throws {
        let dormant = BoardSession(id: "gone", order: 0, session: .object(["name": .string("notes"), "directory": .string("/tmp")]))
        try TopicStore(paths: paths).write { $0.addToBoard(dormant) }

        let newer = try await connect(capabilities: ["snapshot", "board", "bench-line"])
        let boardSessions = subscribe(newer)
        let shown = subscribeSnapshot(newer)
        let older = try await connect(capabilities: ["snapshot"])
        let plain = subscribe(older)
        let olderShown = subscribeOlderSnapshot(older)
        await eventually("no first items") { !boardSessions.items.isEmpty && !plain.items.isEmpty && !shown.items.isEmpty && !olderShown.items.isEmpty }

        XCTAssertTrue(boardSessions.keys.contains("board_sessions"))
        XCTAssertFalse(plain.keys.contains("board_sessions"), "an older Mac shows a Board Session as a No Topic Session")
        XCTAssertEqual(shown.items.last?.snapshot.cards, [.dormantSession(id: "gone", name: "notes")])
        XCTAssertEqual(olderShown.items.last?.cards, [.openPlace("gone")], "an older phone gets an open place where a card that it does not know holds a place")

        let answer = try await older.call(HostRequest.environment(EnvironmentRequest(.environmentShow)), as: OlderAnswer.self)
        XCTAssertEqual(answer.snapshot.cards, [.openPlace("gone")])
    }

    // MARK: - The Bench line (ADR 0106)

    /// The Topics above and below the Bench line in the state database.
    private func benchSides() throws -> (above: [String], below: [String]) {
        let contents = try TopicStore(paths: paths).read()
        let cut = TopicCards.order(records: contents.records, boardSessions: contents.boardSessions, benchLine: contents.benchLine?.place)
        func ids(_ cards: [BoardCard]) -> [String] { cards.compactMap { if case .topic(let id) = $0.id { id } else { nil } } }
        return (ids(cut.above), ids(cut.below))
    }

    /// Topics a, b and c in this order, with the Bench line after b.
    private func makeBoardOfThree() throws {
        try TopicStore(paths: paths).write {
            for id in ["a", "b", "c"] { try $0.create(TopicRecord(id: id, title: id.uppercased())) }
            try $0.moveBenchLine(after: .topic("b"))
        }
        XCTAssertEqual(try benchSides().above, ["a", "b"])
        XCTAssertEqual(try benchSides().below, ["c"])
    }

    private func ids(_ cards: [EnvironmentSnapshot.Card]) -> [String] {
        cards.compactMap { if case .topic(let topic, _, _) = $0 { topic.id } else { nil } }
    }

    func testAClientThatDeclaredBenchLineGetsItsFormAndItsEventAndEveryOtherClientTheInPlayMapping() async throws {
        try makeBoardOfThree()
        let newest = try await connect(capabilities: ["snapshot", "board", "bench-line"])
        let board = try await connect(capabilities: ["snapshot", "board"])
        let plain = try await connect(capabilities: ["snapshot"])
        let newestEvents = subscribe(newest), boardEvents = subscribe(board), plainEvents = subscribe(plain)
        let newestShown = subscribeSnapshot(newest), boardShown = subscribeOlderSnapshot(board), plainShown = subscribeOlderSnapshot(plain)
        await eventually("no first items") {
            ![newestEvents.items, boardEvents.items, plainEvents.items].contains { $0.isEmpty }
                && !newestShown.items.isEmpty && !boardShown.items.isEmpty && !plainShown.items.isEmpty
        }

        guard case .benchLine(let above, let below)? = newestShown.items.last?.snapshot.unpinned else { return XCTFail("no bench_line form") }
        XCTAssertEqual(ids(above), ["a", "b"])
        XCTAssertEqual(ids(below), ["c"])
        XCTAssertTrue(newestEvents.keys.contains("bench_line"), "the Mac gets the stored line, so its Board has the same split")
        XCTAssertFalse(boardEvents.keys.contains("bench_line"), "a client that did not declare bench-line does not know the event")
        XCTAssertFalse(plainEvents.keys.contains("bench_line"))
        for shown in [boardShown, plainShown] {
            let older = try XCTUnwrap(shown.items.last, "no in_play form")
            XCTAssertEqual(older.limit, 2)
            XCTAssertEqual(older.places, [.topic("a"), .topic("b")])
            XCTAssertEqual(older.guests, [])
            XCTAssertEqual(older.bench, [.topic("c")])
        }

        // As `muxify board bench-line up` moves it: another process. Every form follows.
        try TopicStore(paths: paths).write { $0.raiseBenchLine() }
        await eventually("the snapshots did not follow a move of the line") {
            if case .benchLine(let above, _)? = newestShown.items.last?.snapshot.unpinned, ids(above) == ["a"],
               boardShown.items.last?.limit == 1, plainShown.items.last?.limit == 1 { return true }
            return false
        }
        await eventually("a move of the line sent the Mac no bench_line event") { newestEvents.items.joined().filter { $0.key == "bench_line" }.count > 1 }
        XCTAssertFalse(boardEvents.keys.contains("bench_line"))
    }

    func testABenchLineClientsRequestsMoveTheLineAndRefusalsNameIt() async throws {
        try makeBoardOfThree()
        let client = try await connect(capabilities: ["board", "bench-line"])
        func run(_ command: EnvironmentCommand, target: EnvironmentTarget? = nil) async throws {
            _ = try await client.call(HostRequest.environment(EnvironmentRequest(command, target: target)), as: EnvironmentResponse.self)
        }

        try await run(.unbenchTopic(), target: .topic(.id("c")))
        XCTAssertEqual(try benchSides().above, ["a", "b", "c"])
        XCTAssertEqual(try benchSides().below, [])
        try await run(.benchTopic, target: .topic(.id("a")))
        XCTAssertEqual(try benchSides().above, ["b", "c"])
        try await run(.moveBenchLine(.up))
        XCTAssertEqual(try benchSides().above, ["b"])
        XCTAssertEqual(try benchSides().below, ["c", "a"])
        try await run(.moveBenchLine(.down))
        XCTAssertEqual(try benchSides().above, ["b", "c"])
        try await run(.moveBenchLine(.after(.topic(.id("a")))))
        XCTAssertEqual(try benchSides().above, ["b", "c", "a"])
        try await run(.chooseUnbenched([.topic(.id("c")), .topic(.id("a"))]))
        XCTAssertEqual(try benchSides().above, ["c", "a"])
        XCTAssertEqual(try benchSides().below, ["b"])

        do {
            try await run(.replaceFromBench(with: .topic(.id("a"))), target: .topic(.id("b")))
            XCTFail("a card below the line cannot be replaced")
        } catch let error as ProtocolError {
            XCTAssertEqual(error.topicFailure?.kind, .cardNotAboveLine)
        }
        do {
            try await run(.replaceFromBench(with: .topic(.id("c"))), target: .topic(.id("a")))
            XCTFail("a card above the line cannot come from the Bench")
        } catch let error as ProtocolError {
            XCTAssertEqual(error.topicFailure?.kind, .cardNotBelowLine)
        }
    }

    // MARK: - The sort keys (ADR 0139)

    /// The `sort_key` of each card of a raw `snapshot` item, above the line, then below it, and the line's.
    private func keys(in shown: JSONValue?) -> (pinned: [String?], above: [String?], below: [String?], line: JSONValue?) {
        func sortKeys(_ cards: JSONValue?) -> [String?] { (cards?.array ?? []).map { $0["sort_key"]?.string } }
        return (sortKeys(shown?["pinned"]), sortKeys(shown?["unpinned"]?["above"]), sortKeys(shown?["unpinned"]?["below"]), shown?["unpinned"]?["sort_key"])
    }

    func testOnlyAClientThatDeclaredSortKeysGetsTheKeysInTheSnapshot() async throws {
        try makeBoardOfThree()
        let contents = try TopicStore(paths: paths).read()
        let stored = Dictionary(uniqueKeysWithValues: contents.records.map { ($0.id, $0.sortKey!.rawValue) })
        let keyed = try await connect(capabilities: ["snapshot", "board", "bench-line", "sort-keys"])
        let plain = try await connect(capabilities: ["snapshot", "board", "bench-line"])
        let keyedShown = subscribeSnapshot(keyed, as: JSONValue.self), plainShown = subscribeSnapshot(plain, as: JSONValue.self)
        await eventually("no first items") { !keyedShown.items.isEmpty && !plainShown.items.isEmpty }

        let with = keys(in: keyedShown.items.last)
        XCTAssertEqual(with.above, [stored["a"], stored["b"]])
        XCTAssertEqual(with.below, [stored["c"]])
        XCTAssertEqual(with.line?.string, contents.benchLine?.sortKey?.rawValue)
        XCTAssertEqual(with.pinned, [])
        let without = try XCTUnwrap(plainShown.items.last)
        let text = String(decoding: try JSONEncoder().encode(without), as: UTF8.self)
        XCTAssertFalse(text.contains("sort_key"), "a client without sort-keys got a key: \(text)")

        // A key that changes with the card in its place (the mirror keeps `order`) reaches the client too.
        let nudged = SortKey.between(contents.records.first { $0.id == "a" }!.sortKey, contents.records.first { $0.id == "b" }!.sortKey)
        _ = try await keyed.call(HostRequest.environment(EnvironmentRequest(.putCard(key: nudged), target: .topic(.id("a")))),
                                 as: EnvironmentResponse.self)
        await eventually("a key that changed no place did not reach the client") { keys(in: keyedShown.items.last).above == [nudged.rawValue, stored["b"]] }

        // A key that moves a card follows to the client at once.
        let moved = SortKey.between(nudged, contents.records.first { $0.id == "b" }!.sortKey)
        _ = try await keyed.call(HostRequest.environment(EnvironmentRequest(.putCard(key: moved), target: .topic(.id("c")))),
                                 as: EnvironmentResponse.self)
        await eventually("the keyed snapshot did not follow the put") { keys(in: keyedShown.items.last).above == [nudged.rawValue, moved.rawValue, stored["b"]] }
        XCTAssertEqual(keys(in: keyedShown.items.last).below, [])
        XCTAssertEqual(try benchSides().above, ["a", "c", "b"], "c is above the line now: its key is before the line's")
    }

    func testAChangeOfAKeyOnlySendsNoEventToAPeerWithoutSortKeysAndTheNewSnapshotToOneWithIt() async throws {
        try makeBoardOfThree()
        let records = try TopicStore(paths: paths).read().records
        let (a, b) = (records.first { $0.id == "a" }!.sortKey, records.first { $0.id == "b" }!.sortKey)
        let keyed = try await connect(capabilities: ["snapshot", "board", "bench-line", "sort-keys"])
        let benchLine = try await connect(capabilities: ["board", "bench-line"])
        let inPlay = try await connect(capabilities: ["board"])
        let keyedShown = subscribeSnapshot(keyed, as: JSONValue.self)
        let peers = [subscribe(benchLine), subscribe(inPlay)]
        await eventually("no first items") { !keyedShown.items.isEmpty && peers.allSatisfy { !$0.items.isEmpty } }
        for peer in peers { try await settle(peer) }

        // A key that moves no card, and the same put again, which writes nothing.
        let nudged = SortKey.between(a, b)
        for _ in 0..<2 {
            _ = try await keyed.call(HostRequest.environment(EnvironmentRequest(.putCard(key: nudged), target: .topic(.id("a")))),
                                     as: EnvironmentResponse.self)
        }
        await eventually("the keyed snapshot did not follow the key") { keys(in: keyedShown.items.last).above.first == nudged.rawValue }
        for peer in peers { try await settle(peer) }
        for peer in peers {
            XCTAssertTrue(peer.keys.isDisjoint(with: ["topic a", "bench_line", "board_sessions"]), "a key-only change reached a peer: \(peer.keys)")
        }

        // A key that moves a card is an event that these peers get.
        _ = try await keyed.call(HostRequest.environment(EnvironmentRequest(.putCard(key: SortKey("zz")!), target: .topic(.id("a")))),
                                 as: EnvironmentResponse.self)
        await eventually("a move did not reach a peer") { peers.allSatisfy { $0.keys.contains("topic a") } }
    }

    /// The raw text of each `environment` item that a client got, for the bytes that a client without a capability must not see.
    private final class RawEvents: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [String] = []
        func add(_ text: String) { lock.lock(); log.append(text); lock.unlock() }
        var texts: [String] { lock.lock(); defer { lock.unlock() }; return log }
    }

    private func subscribeRaw(_ client: ProtocolClient) -> RawEvents {
        let raw = RawEvents()
        let events = client.subscribe(HostRequest.subscribe(.environment), as: JSONValue.self)
        consumers.append(Task {
            do {
                for try await item in events { raw.add(String(decoding: try JSONEncoder().encode(item), as: UTF8.self)) }
            } catch {}
        })
        return raw
    }

    func testAnEnvironmentSubscriberThatDeclaredSortKeysGetsTheKeysAndAChangeOfAKeyAlone() async throws {
        try makeBoardOfThree()
        try TopicStore(paths: paths).write { $0.addToBoard(BoardSession(id: "g", order: 9, session: .object(["name": .string("g")]))) }
        let stored = try TopicStore(paths: paths).read()
        let keys = Dictionary(uniqueKeysWithValues: stored.records.map { ($0.id, $0.sortKey!) })
        let sessionKey = try XCTUnwrap(stored.boardSessions.first { $0.id == "g" }?.sortKey)
        let mac = try await connect(capabilities: HostProtocol.macCapabilities)
        let older = try await connect(capabilities: ["board", "bench-line"])
        let macEvents = subscribe(mac), olderEvents = subscribe(older), olderRaw = subscribeRaw(older)
        await eventually("no first items") { !macEvents.items.isEmpty && !olderEvents.items.isEmpty && !olderRaw.texts.isEmpty }

        let first = macEvents.keyedContents
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: first.records.map { ($0.id, $0.sortKey!) }), keys, "each Topic record has the Host's key")
        XCTAssertEqual(first.benchLine?.sortKey, stored.benchLine?.sortKey, "the Bench line has its key")
        XCTAssertEqual(first.boardSessions.first?.sortKey, sessionKey, "a Board Session has its key")
        XCTAssertEqual(olderEvents.keyedContents.records.compactMap(\.sortKey), [], "a client without sort-keys has no key")
        for peer in [macEvents, olderEvents] { try await settle(peer) }
        XCTAssertFalse(olderRaw.texts.contains { $0.contains("sort_key") }, "a client without sort-keys got a key: \(olderRaw.texts)")

        // A key that moves no card: the Mac gets the record with the new key, the other client gets nothing.
        let nudged = SortKey.between(keys["a"], keys["b"])
        _ = try await mac.call(HostRequest.environment(EnvironmentRequest(.putCard(key: nudged), target: .topic(.id("a")))), as: EnvironmentResponse.self)
        await eventually("a key that changed no place did not reach the Mac") {
            macEvents.keyedContents.records.first { $0.id == "a" }?.sortKey == nudged
        }
        try await settle(olderEvents)
        XCTAssertTrue(olderEvents.keys.isDisjoint(with: ["topic a", "bench_line", "board_sessions"]), "a key-only change reached a client without sort-keys")
        XCTAssertFalse(olderRaw.texts.contains { $0.contains("sort_key") })

        // The Bench line and a Board Session move by key alone as well.
        let placed = SortKey.between(nudged, keys["b"])
        try TopicStore(paths: paths).write { try $0.place(.session("g"), at: placed) }
        await eventually("a key of a Board Session did not reach the Mac") { macEvents.keyedContents.boardSessions.first?.sortKey == placed }
    }

    func testAPutCardNeedsSortKeysAndANewKeyOrABadOneIsRefusedAtTheBoundary() async throws {
        try makeBoardOfThree()
        let request = EnvironmentRequest(.putCard(key: SortKey("zz")!), target: .topic(.id("a")))
        let before = try TopicStore(paths: paths).read()
        for capabilities in [[], ["board", "bench-line"], ["sort-keys"]] {
            let client = try await connect(capabilities: capabilities)
            do {
                _ = try await client.call(HostRequest.environment(request), as: EnvironmentResponse.self)
                XCTFail("a put_card from a client with \(capabilities) must not run")
            } catch let error as ProtocolError {
                XCTAssertEqual(error.code, .unsupported, "\(capabilities)")
                XCTAssertTrue(error.message.contains("sort-keys") || error.message.contains("bench-line"), error.message)
            }
        }
        XCTAssertEqual(try TopicStore(paths: paths).read(), before, "a refused put_card changed the Board")

        let client = try await connect(capabilities: ["board", "bench-line", "sort-keys"])
        func raw(_ key: String) -> JSONValue {
            .object(["environment": .object(["version": .integer(2), "command": .object(["put_card": .object(["key": .string(key)])]),
                                             "target": .object(["topic": .object(["id": .string("a")])])])])
        }
        for bad in ["", "ab0", "a-b", "é", String(repeating: "1", count: 65)] {
            do {
                _ = try await client.call(raw(bad), as: EnvironmentResponse.self)
                XCTFail("the key \(bad) is not a sort key")
            } catch let error as ProtocolError {
                XCTAssertEqual(error.code, .invalid, "\(bad): \(error)")
            }
        }
        XCTAssertEqual(try TopicStore(paths: paths).read(), before, "a bad key changed the Board")
        _ = try await client.call(raw(String(repeating: "1", count: 64)), as: EnvironmentResponse.self)
        _ = try await client.call(raw("zz"), as: EnvironmentResponse.self)
        XCTAssertEqual(try benchSides().below, ["c", "a"], "a key past the line is the Bench")
    }

    func testAPutCardOfAGoneOrSettledCardFailsAsAMoveDoes() async throws {
        try makeBoardOfThree()
        try TopicStore(paths: paths).write { transaction in
            let before = transaction.records.first { $0.id == "c" }!
            var settled = before
            settled.settledAt = "2026-10-30T00:00:00Z"
            try transaction.apply(TopicRecordChange(before: before, after: settled))
        }
        let client = try await connect(capabilities: ["board", "bench-line", "sort-keys"])
        for id in ["c", "nope"] {
            let put = try await failure(of: EnvironmentRequest(.putCard(key: SortKey("1")!), target: .topic(.id(id))), from: client)
            let move = try await failure(of: EnvironmentRequest(.moveCard(.up), target: .topic(.id(id))), from: client)
            XCTAssertNotNil(put)
            XCTAssertEqual(put?.kind, move?.kind, id)
            XCTAssertEqual(put?.message, move?.message, id)
        }
    }

    func testAnOlderClientsRequestsRunAsTheBenchLineOnesAndItsRefusalsKeepTheirKinds() async throws {
        try makeBoardOfThree()
        let client = try await connect(capabilities: ["board"])
        func run(_ command: EnvironmentCommand, target: EnvironmentTarget? = nil) async throws {
            _ = try await client.call(HostRequest.environment(EnvironmentRequest(command, target: target)), as: EnvironmentResponse.self)
        }

        try await run(.makeGuest, target: .topic(.id("c")))
        XCTAssertEqual(try benchSides().above, ["a", "b", "c"], "Make a Guest is Unbench")
        try await run(.chooseInPlay([.topic(.id("c")), .topic(.id("a"))]))
        XCTAssertEqual(try benchSides().above, ["c", "a"], "Choose In Play is Choose Unbenched with the cards in the order that the client sends")
        XCTAssertEqual(try benchSides().below, ["b"])
        do {
            try await run(.chooseInPlay([]))
            XCTFail("the cards above the line cannot be none")
        } catch let error as ProtocolError {
            XCTAssertEqual(error.topicFailure?.kind, .unsupported)
        }
        XCTAssertEqual(try benchSides().above, ["c", "a"], "a refused empty choice changed nothing")

        do {
            try await run(.fillOpenPlace(place: 1), target: .topic(.id("b")))
            XCTFail("the Board has no Open Place")
        } catch let error as ProtocolError {
            XCTAssertEqual(error.topicFailure?.kind, .placeNotOpen)
        }
        XCTAssertEqual(try benchSides().below, ["b"], "a refused fill changed nothing")
        do {
            try await run(.replaceFromBench(with: .topic(.id("a"))), target: .topic(.id("b")))
            XCTFail("a card below the line cannot be replaced")
        } catch let error as ProtocolError {
            XCTAssertEqual(error.topicFailure?.kind, .cardNotInPlay, "an older client keeps its kind")
        }
        do {
            try await run(.replaceFromBench(with: .topic(.id("c"))), target: .topic(.id("a")))
            XCTFail("a card above the line cannot come from the Bench")
        } catch let error as ProtocolError {
            XCTAssertEqual(error.topicFailure?.kind, .cardNotBenched)
        }
        let answer = try await client.call(HostRequest.environment(EnvironmentRequest(.environmentShow)), as: OlderAnswer.self)
        XCTAssertEqual(answer.snapshot.limit, 2)
    }

    func testAnOlderMacGetsTheLockOrderOnTheWindowsOfALiveBoardSessionAndAgainWhenItsCardMoves() async throws {
        try tmux.run(["set-option", "-t", "=work:", "@muxify_session_id", "g1"])
        try TopicStore(paths: paths).write { $0.addToBoard(BoardSession(id: "g1", order: 0)) }
        let order = try XCTUnwrap(TopicStore(paths: paths).read().boardSessions.first).order
        let work = try sessionID("work")
        let older = subscribeLockOrders(try await connect())
        let newer = subscribeLockOrders(try await connect(capabilities: ["board"]))
        await eventually("the older Mac got no lock_order for the Board Session") { older.lastOrder(of: work) == order }
        await eventually("the newer Mac got no first item") { newer.events(of: work) > 0 }

        // Another card above the line, then the Board Session after it: the Host keeps `order` as the card's place, which is
        // what an older Mac reads as `lock_order`.
        try TopicStore(paths: paths).write { try $0.create(TopicRecord(id: "other", title: "Other")) }
        try TopicStore(paths: paths).write { try $0.move(.session("g1"), to: .after(.topic("other"))) }
        let movedOrder = try XCTUnwrap(TopicStore(paths: paths).read().boardSessions.first).order
        XCTAssertNotEqual(movedOrder, order, "the move changed the order that the older Mac reads")
        await eventually("a move of the Board Session sent the older Mac no new lock_order") { older.lastOrder(of: work) == movedOrder }
        let moved = older.events(of: work)
        try TopicStore(paths: paths).write { $0.takeOffBoard("g1") }
        await eventually("a Board Session that left the Board left the older Mac its lock_order") {
            older.events(of: work) > moved && older.lastOrder(of: work) == nil
        }
        XCTAssertEqual(newer.orders(of: work), [], "a Mac that declared board reads the Board Sessions, never lock_order")
    }

    func testAnOlderPhoneGetsNoSnapshotItemForAChangeOfOnlyTheDormantBoardSessions() async throws {
        let older = subscribeOlderSnapshot(try await connect(capabilities: ["snapshot"]))
        let newer = subscribeSnapshot(try await connect(capabilities: ["snapshot", "board", "bench-line"]))
        await eventually("no first items") { !older.items.isEmpty && !newer.items.isEmpty }

        let dormant = BoardSession(id: "gone", order: 0, session: .object(["name": .string("notes")]))
        try TopicStore(paths: paths).write { $0.addToBoard(dormant) }
        await eventually("the newer phone got no Dormant card") {
            newer.items.last?.snapshot.cards.contains(.dormantSession(id: "gone", name: "notes")) == true
        }
        // A change that both views show, so the older phone's last item comes after any that the Dormant card sent it.
        try TopicStore(paths: paths).write { try $0.create(TopicRecord(id: "made", title: "Made")) }
        await eventually("the older phone got no item for a new Topic") {
            older.items.last?.cards.contains(.topic("made")) == true
        }
        let items = older.items
        XCTAssertFalse(zip(items, items.dropFirst()).contains { $0 == $1 }, "the older phone got an item that it already had")
    }

    func testAClientThatDidNotDeclareSnapshotGetsUnsupportedForTheSubscription() async throws {
        let client = try await connect()
        do {
            for try await shown in client.subscribe(HostRequest.subscribe(.snapshot), as: EnvironmentShown.self) {
                XCTFail("a client without snapshot got an item: \(shown)")
            }
            XCTFail("the subscription ended without an error")
        } catch let error as ProtocolError {
            XCTAssertEqual(error.code, .unsupported)
            XCTAssertTrue(error.message.contains("snapshot"), error.message)
        }
    }

    private func subscribeSnapshot(_ client: ProtocolClient) -> SnapshotRecorder<EnvironmentShown> { subscribeSnapshot(client, as: EnvironmentShown.self) }

    /// The `snapshot` items of a client without `bench-line`, which only the old form reads.
    private func subscribeOlderSnapshot(_ client: ProtocolClient) -> SnapshotRecorder<OlderShownRead> { subscribeSnapshot(client, as: OlderShownRead.self) }

    private func subscribeSnapshot<Item: Decodable & Sendable>(_ client: ProtocolClient, as item: Item.Type) -> SnapshotRecorder<Item> {
        let recorder = SnapshotRecorder<Item>()
        let items = client.subscribe(HostRequest.subscribe(.snapshot), as: item)
        consumers.append(Task {
            do {
                for try await shown in items { recorder.add(shown) }
            } catch {}
        })
        return recorder
    }

    private final class SnapshotRecorder<Item: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [Item] = []

        func add(_ shown: Item) { lock.lock(); log.append(shown); lock.unlock() }
        var items: [Item] { lock.lock(); defer { lock.unlock() }; return log }
    }

    // MARK: - View commands

    func testAViewCommandRunsOnTheServersTmux() async throws {
        let client = try await connect()
        let pane = try tmuxOutput(["display-message", "-p", "-t", "=work:", "#{pane_id}"])
        _ = try await client.call(HostRequest.view(.splitPane(target: pane, side: .right)), as: ViewOutput.self)
        XCTAssertEqual(try tmuxOutput(["list-panes", "-t", "=work:", "-F", "#{pane_id}"]).split(separator: "\n").count, 2)

        let active = try await client.call(HostRequest.view(.activePane(window: "=work:")), as: ViewOutput.self)
        XCTAssertNotEqual(active.output.split(separator: " ").first.map(String.init), pane, "the new Pane is active")

        do {
            _ = try await client.call(HostRequest.view(.switchClient(client: "/dev/none", target: "=work:")), as: ViewOutput.self)
            XCTFail("a command as the own Client must not run before the marker names one")
        } catch let error as ProtocolError {
            XCTAssertEqual(error.code, .failed)
        }
    }

    // MARK: - The Mac's colours (ADR 0098)

    private var colourProbes: ColourProbes { ColourProbes(directory: directory, server: tmux) }

    /// Returns once the Host Server's publisher has read, after all it heard before: an empty `mark_read` reads again
    /// before it answers.
    private func publisherCaughtUp(_ client: ProtocolClient) async throws {
        try await client.call(HostRequest.markRead(MarkRead(topics: [], panes: [])))
    }

    /// Waits until the publisher has handled what came before, and tmux has run every command it sent its Listener so
    /// far: tmux runs one connection's commands in order, so it answers one sent after them last.
    private func tmuxRanTheListenersCommands(_ client: ProtocolClient) async throws {
        try await publisherCaughtUp(client)
        let connection = try XCTUnwrap(sent.latest, "no Listener started")
        let ping = connection.ping()
        await eventually("tmux did not run the Listener's commands") { connection.heard.contains(ping) }
    }

    /// Waits until the Listener heard `screen`, a Client's name, detach, and tmux ran what the publisher sent for it.
    private func listenerHeardTheDetach(of screen: String, _ client: ProtocolClient) async throws {
        let connection = try XCTUnwrap(sent.latest, "no Listener started")
        await eventually("the Listener did not hear the screen detach") { connection.heard.contains("%client-detached " + screen) }
        try await tmuxRanTheListenersCommands(client)
    }

    /// A Mac whose Terminal's Client shows `session` on the Host, which the Mac's marker names, and that sent its
    /// colours: the Host Server's Listener follows that Client.
    private func macWithColours(showing session: String) async throws -> (ProtocolClient, ViewCommandExecutor.Client) {
        let nonce = "n" + UUID().uuidString.prefix(8).lowercased()
        let client = try await connect(nonce: nonce, context: HostServerContext(paths: paths, tmux: tmux, startControlClient: sent.recording(),
                                                                             temporaryDirectory: uploads.path))
        _ = subscribe(client)
        let terminal = try attachClient(to: session)
        let value = [String(terminal.pid), terminal.tty, "/home/u", "box", "remote"].joined(separator: Tmux.separator)
        try tmux.run(["set-option", "-sq", ClientMarker.option(nonce: nonce), value])
        try await client.call(HostRequest.colours(ColoursRequest(ColourProbes.light)), as: ProtocolEmpty.self)
        await eventually("the Listener did not move to the Terminal's Session") { self.colourProbes.controlClients() == [session] }
        return (client, terminal)
    }

    func testAfterTheColoursRequestAProbeAnswersTheMacsColoursAfterASwitchAndAfterAScreensDetach() async throws {
        let other = try colourProbes.probe(session: "other")
        let detachedProbe = directory.appendingPathComponent("other-detach").path
        try tmux.run(["split-window", "-d", "-t", "other:", colourProbes.probeCommand(detachedProbe, go: "detach")])
        let (client, terminal) = try await macWithColours(showing: "work")

        try tmux.run(["switch-client", "-c", terminal.tty, "-t", "=other"])
        await eventually("the Listener did not follow the Terminal") { self.colourProbes.controlClients() == ["other"] }
        try await tmuxRanTheListenersCommands(client)
        try colourProbes.go()
        await eventually("no answer from the probe") { FileManager.default.fileExists(atPath: other.0) }
        XCTAssertEqual(try String(contentsOfFile: other.0, encoding: .utf8), "rgb:fbfb/f1f1/c7c7",
                       "the Session that the Terminal switched to did not get the Mac's colours")

        // Another screen, as Muxify Mobile is, writes its own colours and detaches.
        try await colourProbes.screenWritesAndDetaches(in: "other", flags: nil, afterAttach: { try await self.publisherCaughtUp(client) },
                                                       afterDetach: { screen in try await self.listenerHeardTheDetach(of: screen, client) })
        try colourProbes.go("detach")
        await eventually("no answer from the probe") { FileManager.default.fileExists(atPath: detachedProbe) }
        XCTAssertEqual(try String(contentsOfFile: detachedProbe, encoding: .utf8), "rgb:fbfb/f1f1/c7c7",
                       "the screen's colours stayed after it detached")
    }

    /// tmux tells a program with mode 2031 of a new colour scheme at the switch. A switch that the Mac starts runs on
    /// the Host Server's Listener after the Colour Report, so the program gets the Mac's colours at the notice, not the
    /// other screen's.
    func testASwitchTheMacStartsRunsOnTheListenerAfterTheColourReport() async throws {
        let notices = try colourProbes.themeProbe(session: "other")
        try await colourProbes.themeProbeIsReady(notices, in: "other")
        // The Terminal's Session is the newest, so the Listener never sits in the probe's Session, where tmux would
        // take its colours as black and tell the probe dark before the other screen does.
        try tmux.run(["new-session", "-d", "-s", "main"])
        let (client, terminal) = try await macWithColours(showing: "main")
        try ColourProbes.terminalSays(2, through: clientProcess)
        try await colourProbes.screenWritesAndDetaches(in: "other", flags: "ignore-size,no-output", afterAttach: {},
                                                       afterDetach: { _ in })
        await eventually("the probe was not told dark") { self.colourProbes.lines(notices).last == "dark" }

        _ = try await client.call(HostRequest.view(.switchClient(client: terminal.tty, target: "=other:")), as: ViewOutput.self)

        await eventually("the probe was not told light") { self.colourProbes.lines(notices).last?.hasPrefix("light") == true }
        XCTAssertEqual(colourProbes.lines(notices).last, "light rgb:fbfb/f1f1/c7c7", "the program at the notice got other colours")
        await eventually("the Listener did not follow the Terminal") { self.colourProbes.controlClients() == ["other"] }
    }

    func testTheFocusSubscriptionTellsTheMacOfAFocusChangeInTheTerminalsWindow() async throws {
        let first = try tmuxOutput(["display-message", "-p", "-t", "work:", "#{pane_id}"])
        let second = try tmuxOutput(["split-window", "-d", "-P", "-F", "#{pane_id}", "-t", "work:"])
        let (client, _) = try await macWithColours(showing: "work")
        let shown = try tmuxOutput(["display-message", "-p", "-t", "work:", "#{window_id}"])
        let heard = FocusLog()
        let events = client.subscribe(HostRequest.subscribe(.focus), as: FocusEvent.self)
        consumers.append(Task {
            do {
                for try await event in events { heard.add(event) }
            } catch {}
        })

        // Nothing tells the Mac when the server has taken the subscription, and a focus change before that reaches
        // no one: the focus moves between the Panes until the Mac hears one.
        var next = second
        try await eventually("the focus change did not reach the Mac") {
            if heard.events.contains(.focusChanged(window: shown)) { return true }
            try self.tmux.run(["select-pane", "-t", next])
            next = next == second ? first : second
            return false
        }
    }

    private final class FocusLog: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [FocusEvent] = []
        var events: [FocusEvent] { lock.lock(); defer { lock.unlock() }; return log }
        func add(_ event: FocusEvent) { lock.lock(); log.append(event); lock.unlock() }
    }

    // MARK: - The config subscription

    /// A context whose Host home is `home` in the run's directory, where its Config lives.
    private func configContext() -> (HostServerContext, home: URL) {
        let home = directory.appendingPathComponent("home", isDirectory: true)
        let hostPaths = MuxifyPaths(environment: ["XDG_STATE_HOME": directory.appendingPathComponent("state").path], home: home.path)
        return (HostServerContext(paths: hostPaths, tmux: tmux), home)
    }

    private func subscribeConfig(_ client: ProtocolClient) -> ConfigRecorder {
        let recorder = ConfigRecorder()
        let configs = client.subscribe(HostRequest.subscribe(.config), as: HostConfig.self)
        consumers.append(Task {
            do {
                for try await config in configs { recorder.add(config) }
            } catch {}
        })
        return recorder
    }

    func testTheFirstConfigItemCarriesTheHostsTextAndAnEditPushesTheNewText() async throws {
        let (context, home) = configContext()
        let folder = home.appendingPathComponent(".config/muxify", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("config.yaml")
        try "ui:\n  header_height: 30\noverride: ~/machine.yaml\n".write(to: file, atomically: true, encoding: .utf8)
        try "ui:\n  header_height: 40\n".write(to: home.appendingPathComponent("machine.yaml"), atomically: true, encoding: .utf8)
        let client = try await connect(context: context)
        let recorder = subscribeConfig(client)

        await eventually("no first config item") { !recorder.items.isEmpty }
        let first = try XCTUnwrap(recorder.items.first)
        XCTAssertEqual(first.path, file.path)
        XCTAssertEqual(first.shownPath, "~/.config/muxify/config.yaml")
        XCTAssertEqual(first.text, "ui:\n  header_height: 30\noverride: ~/machine.yaml\n")
        XCTAssertEqual(first.overrides, [HostConfig.Override(path: "~/machine.yaml", text: "ui:\n  header_height: 40\n")])

        // An edit in place, as `echo >>` makes it, and an editor's save, which renames a new file over it.
        let handle = try FileHandle(forWritingTo: file)
        handle.seekToEndOfFile()
        handle.write(Data("sidebar:\n  agents: false\n".utf8))
        try handle.close()
        await eventually("an edit of the Config pushed nothing") {
            recorder.items.last?.text?.hasSuffix("sidebar:\n  agents: false\n") == true
        }
        try "ui:\n  header_height: 50\n".write(to: home.appendingPathComponent("machine.yaml"), atomically: true, encoding: .utf8)
        await eventually("an edit of a Config Override pushed nothing") {
            recorder.items.last?.overrides.first?.text == "ui:\n  header_height: 50\n"
        }
    }

    func testAHostWithNoConfigPushesMissingAndThenTheConfigItGets() async throws {
        let (context, home) = configContext()
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let client = try await connect(context: context)
        let recorder = subscribeConfig(client)

        await eventually("no first config item") { !recorder.items.isEmpty }
        let first = try XCTUnwrap(recorder.items.first)
        XCTAssertTrue(first.isMissing, "a Host with no Config pushes missing: \(first)")
        XCTAssertEqual(first.path, home.appendingPathComponent(".config/muxify/config.yaml").path)

        // Not even the Config's folder was there: the watch of the folder above it hears it made.
        let folder = home.appendingPathComponent(".config/muxify", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "ui:\n  header_height: 30\n".write(to: folder.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        await eventually("a new Config pushed nothing") { recorder.items.last?.text == "ui:\n  header_height: 30\n" }

        try FileManager.default.removeItem(at: folder.appendingPathComponent("config.yaml"))
        await eventually("removing the Config did not push missing") { recorder.items.last?.isMissing == true }
    }

    // MARK: - Worktrees on the Host (ADR 0090)

    func testAdoptWorktreesTakesNewRowsAndSkipsAnIDOrAPathThatTheHostHas() async throws {
        let host = MuxifyWorktreeStore(paths: paths)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try host.write(MuxifyWorktreeRecord(id: "here", repository: "/src/app", name: "here", path: "/trees/app/here", branch: "here", base: "a",
                                            createdAt: date))
        let new = MuxifyWorktreeRecord(id: "new", repository: "/src/app", name: "new", path: "/trees/app/new", branch: "new", base: "b",
                                       createdAt: date)
        let sameID = MuxifyWorktreeRecord(id: "here", repository: "/src/app", name: "other", path: "/trees/app/other", branch: "o", base: "c",
                                          createdAt: date)
        let samePath = MuxifyWorktreeRecord(id: "twin", repository: "/src/app", name: "here", path: "/trees/app/here", branch: "t", base: "d",
                                            createdAt: date)
        let client = try await connect()

        let answer = try await client.call(HostRequest.adoptWorktrees(AdoptWorktrees(rows: [new, sameID, samePath])), as: AdoptedWorktrees.self)

        XCTAssertEqual(answer.rows.map(\.id), ["new", "here", "twin"])
        XCTAssertEqual(answer.rows.map(\.result), [.taken, .skipped, .skipped])
        XCTAssertNil(answer.rows[0].reason)
        XCTAssertEqual(answer.rows[1].reason, "a Muxify Worktree record with the id here is on the Host already")
        XCTAssertEqual(answer.rows[2].reason, "a Muxify Worktree record at /trees/app/here is on the Host already")
        XCTAssertEqual(try host.all().map(\.id).sorted(), ["here", "new"])
        XCTAssertEqual(host.record("new"), new, "the taken row is the Host's record, with no Environment")
        XCTAssertEqual(host.record("here")?.name, "here", "a skipped row changes nothing")
    }

    func testCreateWorktreeOnTheServerWritesTheHostsRecordUnderTheHostsRootAndTheStartsListItsBranches() async throws {
        let repository = directory.appendingPathComponent("app").path
        try git(["init", "-q", "-b", "main", repository], in: directory.path)
        try git(["commit", "-q", "--allow-empty", "-m", "init"], in: repository)
        try git(["branch", "feature"], in: repository)
        let client = try await connect()

        let starts = try await client.call(HostRequest.worktreeStarts(WorktreeStartsRequest(from: repository)), as: WorktreeStarts.self)
        XCTAssertEqual(Set(starts.starts.map(\.branch)), ["main", "feature"])
        XCTAssertNotNil(starts.starts.first { $0.branch == "main" }?.checkedOutAt)

        let response = try await client.call(HostRequest.environment(EnvironmentRequest(.createWorktree(name: "fix", from: repository, start: .head,
                                                                                                        open: false))),
                                             as: EnvironmentResponse.self)
        guard case .changed(let change) = response, let id = change.worktreeID else { return XCTFail("unexpected \(response)") }
        let record = try XCTUnwrap(MuxifyWorktreeStore(paths: paths).record(id), "the Host's database has no record")
        let root = Folder.local(paths.worktrees.path).real
        XCTAssertEqual(record.path, root + "/app/fix", "the Worktree goes under the Host's $XDG_STATE_HOME/muxify/worktrees")
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.path + "/.git"))
        XCTAssertEqual(record.branch, "fix")

        let listed = try await client.call(HostRequest.environment(EnvironmentRequest(.listWorktrees(all: true, from: nil))),
                                           as: EnvironmentResponse.self)
        guard case .worktrees(let worktrees) = listed else { return XCTFail("unexpected \(listed)") }
        XCTAssertEqual(worktrees.map(\.id), [id])
    }

    // MARK: - Session paths

    func testSessionPathsReturnsTheServersFoldersForTheRootsAndTheirDepth() async throws {
        let projects = directory.appendingPathComponent("projects")
        for folder in ["alpha", "beta/inner", ".hidden"] {
            try FileManager.default.createDirectory(at: projects.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        let client = try await connect()
        func folders(depth: Int) async throws -> [String] {
            let roots = [SessionPathRoot(path: projects.path, depth: depth)]
            let answer = try await client.call(HostRequest.sessionPaths(SessionPathsRequest(roots: roots)), as: SessionPathsOutput.self)
            let output = try XCTUnwrap(answer.output, "discovery ran on the server and printed nothing")
            return SessionPathDiscovery.sessionPaths(in: output, roots: roots, aliases: [:]).map { $0.folder.path }
        }
        let shallow = try await folders(depth: 1)
        XCTAssertEqual(shallow, ["alpha", "beta"].map { projects.appendingPathComponent($0).path }, "a hidden folder is skipped")
        let deep = try await folders(depth: 2)
        XCTAssertEqual(deep, ["alpha", "beta", "beta/inner"].map { projects.appendingPathComponent($0).path })
    }

    func testMakeSessionPathMakesTheFolderOnTheServersDiskAndNeedsItsCapability() async throws {
        let projects = directory.appendingPathComponent("make-projects")
        try FileManager.default.createDirectory(at: projects.appendingPathComponent("alpha"), withIntermediateDirectories: true)
        let roots = [SessionPathRoot(path: projects.path + "/*", displayDepth: 1)]
        let request = HostRequest.makeSessionPath(MakeSessionPath(path: projects.appendingPathComponent("beta").path, roots: roots))
        let undeclared = try await connect()
        do {
            _ = try await undeclared.call(request, as: MadeSessionPath.self)
            XCTFail("make_session_path ran for a client that did not declare new-session-path")
        } catch let error as ProtocolError {
            XCTAssertEqual(error.code, .unsupported)
            XCTAssertTrue(error.message.contains("new-session-path"), error.message)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: projects.appendingPathComponent("beta").path))

        let client = try await connect(capabilities: ["new-session-path"])
        let made = try await client.call(request, as: MadeSessionPath.self)
        XCTAssertEqual(made.path, projects.appendingPathComponent("beta").path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: made.path))
        let again = try await client.call(request, as: MadeSessionPath.self)
        XCTAssertEqual(again, made, "an empty folder that is there already counts as made")

        let outside = HostRequest.makeSessionPath(MakeSessionPath(path: directory.appendingPathComponent("elsewhere").path, roots: roots))
        do {
            _ = try await client.call(outside, as: MadeSessionPath.self)
            XCTFail("a folder that no root makes a Session Path of was made")
        } catch let error as ProtocolError {
            XCTAssertEqual(error.code, .failed)
            XCTAssertTrue(error.message.contains("No sessions.paths root"), error.message)
        }
    }

    // MARK: - tmux's status line (ADR 0099)

    func testTheStatusLineRequestNeedsItsCapabilityAndHidesTheStatusLineWhereTheMacsTerminalIs() async throws {
        let refused = try await connect()
        do {
            _ = try await refused.call(HostRequest.statusLine(StatusLineRequest(hidden: true)), as: ProtocolEmpty.self)
            XCTFail("status_line ran for a client that did not declare status-line")
        } catch let error as ProtocolError {
            XCTAssertEqual(error.code, .unsupported)
            XCTAssertTrue(error.message.contains("status-line"), error.message)
        }

        let nonce = "n" + UUID().uuidString.prefix(8).lowercased()
        let client = try await connect(nonce: nonce, capabilities: HostProtocol.macCapabilities)
        _ = subscribe(client)
        let terminal = try attachClient(to: "work")
        let value = [String(terminal.pid), terminal.tty, "/home/u", "box", "remote"].joined(separator: Tmux.separator)
        try tmux.run(["set-option", "-sq", ClientMarker.option(nonce: nonce), value])
        try await client.call(HostRequest.statusLine(StatusLineRequest(hidden: true)), as: ProtocolEmpty.self)
        try await eventually("the Terminal's Session on the Host kept its status line") {
            try self.tmuxOutput(["show-options", "-qv", "-t", "=work:", "status"]) == "off"
        }
        try await client.call(HostRequest.statusLine(StatusLineRequest(hidden: false)), as: ProtocolEmpty.self)
        try await eventually("the Terminal's Session on the Host did not get its status line back") {
            try self.tmuxOutput(["show-options", "-qv", "-t", "=work:", "status"]) == ""
        }
    }

    func testRankedSessionPathsATopicsRowsAndAVisitNeedTheCapabilityAndRootsAnswerWithoutIt() async throws {
        let projects = directory.appendingPathComponent("projects")
        try FileManager.default.createDirectory(at: projects.appendingPathComponent("alpha"), withIntermediateDirectories: true)
        let client = try await connect()
        let refused: [HostRequest] = [
            .sessionPaths(SessionPathsRequest(.ranked(query: "alp"))),
            .sessionPaths(SessionPathsRequest(.ranked(query: ""))),
            .sessionPaths(try JSONDecoder().decode(SessionPathsRequest.self, from: Data("{}".utf8))),
            .sessionPaths(SessionPathsRequest(.topic("t"))),
            .visitSessionPath(VisitSessionPath(folder: projects.path)),
        ]
        for request in refused {
            do {
                _ = try await client.call(request, as: ProtocolEmpty.self)
                XCTFail("\(request) ran for a client that did not declare ranked-session-paths")
            } catch let error as ProtocolError {
                XCTAssertEqual(error.code, .unsupported, "\(request)")
                XCTAssertTrue(error.message.contains("ranked-session-paths"), error.message)
            }
        }
        XCTAssertEqual(try VisitStore(paths: paths).times(), [:], "the refused visit was recorded")
        let roots = [SessionPathRoot(path: projects.path, depth: 1)]
        let answer = try await client.call(HostRequest.sessionPaths(SessionPathsRequest(roots: roots)), as: SessionPathsOutput.self)
        XCTAssertEqual(SessionPathDiscovery.sessionPaths(in: try XCTUnwrap(answer.output), roots: roots, aliases: [:]).map(\.folder.path),
                       [projects.appendingPathComponent("alpha").path])
    }

    func testSessionPathsRankByTheLastVisitAndTheQueryAndATopicGetsItsAddASessionRows() async throws {
        let projects = directory.appendingPathComponent("projects")
        for folder in ["alpha", "beta/src"] {
            try FileManager.default.createDirectory(at: projects.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        let config = directory.appendingPathComponent("config.yml")
        try "sessions:\n  paths:\n    - path: \(projects.path)/*\n".write(to: config, atomically: true, encoding: .utf8)
        let hostPaths = MuxifyPaths(environment: ["XDG_STATE_HOME": directory.appendingPathComponent("state").path, "MUXIFY_CONFIG": config.path],
                                    home: "/nonexistent")
        let client = try await connect(context: HostServerContext(paths: hostPaths, tmux: tmux, temporaryDirectory: uploads.path),
                                       capabilities: ["ranked-session-paths"])
        func names(_ ask: SessionPathsRequest.Ask) async throws -> [String] {
            try await client.call(HostRequest.sessionPaths(SessionPathsRequest(ask)), as: RankedSessionPathsAnswer.self).rows.map(\.name)
        }

        let unvisited = try await names(.ranked(query: ""))
        XCTAssertEqual(unvisited, ["alpha", "beta"], "with no visit, the order of the Config")
        XCTAssertTrue(FileManager.default.fileExists(atPath: hostPaths.sessionPathCache(remote: nil).path), "the first answer saves the discovery")

        _ = try await client.call(HostRequest.visitSessionPath(VisitSessionPath(folder: projects.appendingPathComponent("beta/src").path)),
                                  as: ProtocolEmpty.self)
        let beta = Folder.local(projects.appendingPathComponent("beta").path)
        XCTAssertNotNil(try VisitStore(paths: hostPaths).times()[.directory(beta.real)], "the visit is to the Session Path that holds the folder")
        let visited = try await names(.ranked(query: ""))
        XCTAssertEqual(visited, ["beta", "alpha"], "the last visited first")
        let matched = try await names(.ranked(query: "alp"))
        XCTAssertEqual(matched, ["alpha"])

        let created = try await client.call(HostRequest.environment(EnvironmentRequest(.create(title: "Ship"))), as: EnvironmentResponse.self)
        guard case .changed(let change) = created, let id = change.topicID else { return XCTFail("unexpected \(created)") }
        let topic = try await client.call(HostRequest.sessionPaths(SessionPathsRequest(.topic(id))), as: TopicSessionPathsAnswer.self)
        XCTAssertEqual(topic.topic.id, id)
        XCTAssertEqual(topic.rows.map(\.name), ["alpha", "beta"])
        XCTAssertEqual(topic.rows.map(\.inThisTopic), [false, false])
        XCTAssertEqual(topic.rows.map { $0.lastVisit != nil }, [false, true])
    }

    // MARK: - The Conversation Feed

    /// A Pane that runs `sleep` with the options that a Claude Code Extension sets on it, in a Session of its own. `exec`, since
    /// dash keeps a `sh` that tmux reports as the Pane's command, and a shell is no Agent.
    private func agentPane(conversation: String, transcript: URL) throws -> String {
        try tmux.run(["new-session", "-d", "-s", "agent", "-x", "120", "-y", "40", "-c", directory.path, "exec sleep 600"])
        let pane = try tmuxOutput(["display-message", "-p", "-t", "=agent:", "#{pane_id}"])
        try setAgent(pane, conversation: conversation, transcript: transcript)
        try tmux.run(["set-option", "-pq", "-t", pane, Tmux.agentOption, "claude"])
        try tmux.run(["set-option", "-pq", "-t", pane, Tmux.agentStatusOption, "working"])
        return pane
    }

    /// One tmux command, as the Claude Code Extension sets both options: a snapshot never sees the new id with the old path.
    private func setAgent(_ pane: String, conversation: String, transcript: URL) throws {
        try tmux.run(["set-option", "-pq", "-t", pane, Tmux.agentConversationOption, conversation, ";",
                      "set-option", "-pq", "-t", pane, Tmux.agentTranscriptOption, transcript.path])
    }

    private func appendLines(_ lines: [String], to file: URL) throws {
        if !FileManager.default.fileExists(atPath: file.path) { _ = FileManager.default.createFile(atPath: file.path, contents: nil) }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        handle.seekToEndOfFile()
        handle.write(Data(lines.map { $0 + "\n" }.joined().utf8))
    }

    private func claudeLine(_ role: String, _ text: String) -> String {
        #"{"type":"\#(role)","message":{"role":"\#(role)","content":"\#(text)"}}"#
    }

    func testAClientThatDeclaredConversationGetsAPanesEntriesLiveAndANewHeadWhenTheConversationChanges() async throws {
        let first = directory.appendingPathComponent("c-1.jsonl"), second = directory.appendingPathComponent("c-2.jsonl")
        try appendLines((0..<4).map { claudeLine($0 % 2 == 0 ? "user" : "assistant", "entry \($0)") }, to: first)
        try appendLines([claudeLine("user", "after clear")], to: second)
        let pane = try agentPane(conversation: "c-1", transcript: first)
        let client = try await connect(capabilities: ["conversation"])
        let received = ConversationRecorder()
        let events = client.subscribe(HostRequest.subscribe(.conversation(ConversationSubscription(.pane(pane)))), as: ConversationItem.self)
        consumers.append(Task { do { for try await item in events { received.add(item) } } catch {} })

        await eventually("the head and 4 Entries") { received.items.count == 5 }
        XCTAssertEqual(received.items.first, .head(ConversationHead(agent: .claude, id: "c-1", count: 4, status: .working,
                                                                  now: try XCTUnwrap(received.heads.first?.now))))
        XCTAssertEqual(received.entries.map(\.entry.index), [0, 1, 2, 3])

        try appendLines([claudeLine("assistant", "entry 4")], to: first)
        await eventually("the appended Entry") { received.entries.count == 5 }
        XCTAssertEqual(received.entries.last?.entry.index, 4)

        try setAgent(pane, conversation: "c-2", transcript: second)
        await eventually("a head with the new id and its Entry") {
            received.heads.last?.id == "c-2" && received.entries.last?.entry.text == "after clear"
        }
        XCTAssertEqual(received.heads.last, ConversationHead(agent: .claude, id: "c-2", count: 1, status: .working,
                                                           now: try XCTUnwrap(received.heads.last?.now)))
        XCTAssertEqual(received.entries.last?.entry.index, 0)
        XCTAssertEqual(received.entries.last?.entry.text, "after clear")

        let range = try await client.call(HostRequest.conversationEntries(ConversationEntriesRequest(conversation: "c-2", .range(from: 0, to: 9))),
                                          as: ConversationEntries.self)
        XCTAssertEqual(range.entries.map(\.entry.text), ["after clear"])
        let whole = try await client.call(HostRequest.conversationEntries(ConversationEntriesRequest(conversation: "c-2", .whole(index: 0))),
                                          as: ConversationEntries.self)
        XCTAssertEqual(whole.entries.map(\.entry.text), ["after clear"])
        do {
            _ = try await client.call(HostRequest.conversationEntries(ConversationEntriesRequest(conversation: "c-2", .range(from: 0, to: 200))),
                                      as: ConversationEntries.self)
            XCTFail("a range of 201 Entries was served")
        } catch let error as ProtocolError {
            XCTAssertEqual(error.code, .invalid)
        }
        do {
            _ = try await client.call(HostRequest.conversationEntries(ConversationEntriesRequest(conversation: "nope", .whole(index: 0))),
                                      as: ConversationEntries.self)
            XCTFail("an unknown conversation was served")
        } catch let error as ProtocolError {
            XCTAssertEqual(error.code, .failed)
        }
    }

    func testTheConversationFeedNeedsTheCapability() async throws {
        let client = try await connect()
        do {
            for try await _ in client.subscribe(HostRequest.subscribe(.conversation(ConversationSubscription(.pane("%1")))), as: ConversationItem.self) {
                XCTFail("a client that did not declare conversation got an item")
            }
            XCTFail("the subscription did not end")
        } catch let error as ProtocolError {
            XCTAssertEqual(error.code, .unsupported)
            XCTAssertTrue(error.message.contains("conversation"), error.message)
        }
        do {
            _ = try await client.call(HostRequest.conversationEntries(ConversationEntriesRequest(conversation: "c", .whole(index: 0))),
                                      as: ConversationEntries.self)
            XCTFail("conversation_entries ran for a client that did not declare conversation")
        } catch let error as ProtocolError {
            XCTAssertEqual(error.code, .unsupported)
        }
    }

    /// The Host Server is the watcher of its Host: a hook that runs there reaches a client that declared `approvals` and
    /// watches, and its `answer` is the hook's decision. A client that did not declare it gets no `approval` item.
    func testAnApprovalReachesOnlyAClientThatDeclaredApprovalsAndItsAnswerIsTheHooksDecision() async throws {
        let conversation = ClaudeApprovalsTests.conversation
        let file = directory.appendingPathComponent("c.jsonl")
        try appendLines([claudeLine("user", "make x")], to: file)
        let pane = try agentPane(conversation: conversation, transcript: file)
        let approving = try await connect(capabilities: ["conversation", "approvals"])
        let plain = try await connect(capabilities: ["conversation"])
        let received = ConversationRecorder(), plainReceived = ConversationRecorder()
        let watched = ConversationSubscription(.pane(pane), watch: true)
        let events = approving.subscribe(HostRequest.subscribe(.conversation(watched)), as: ConversationItem.self)
        let plainEvents = plain.subscribe(HostRequest.subscribe(.conversation(watched)), as: ConversationItem.self)
        consumers.append(Task { do { for try await item in events { received.add(item) } } catch {} })
        consumers.append(Task { do { for try await item in plainEvents { plainReceived.add(item) } } catch {} })
        let folders = ApprovalFolders(root: runtime)
        await eventually("the watcher holds the conversation") { folders.isWatched(conversation) }

        let payload = try JSONEncoder().encode(ClaudeApprovalsTests.payload())
        let hook = try XCTUnwrap(ApprovalHook(agent: .claude, payload: payload, timeout: 600, folders: folders, ledger: paths,
                                              joinLimit: longerThanEveryWait))
        let result = ApprovalRendezvousTests.start(hook)
        await eventually("the approval item") { received.heads.last?.approvals == [hook.id] }
        let answer = ApprovalAnswer(request: RequestID(UUID().uuidString.lowercased())!, approval: hook.id, option: "allow")
        let won = try await approving.call(HostRequest.answer(answer), as: ApprovalAnswerResult.self)
        XCTAssertEqual(won, .won)
        await fulfillment(of: [result], timeout: 5)
        XCTAssertEqual(result.decision, #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#)
        let resent = try await approving.call(HostRequest.answer(answer), as: ApprovalAnswerResult.self)
        XCTAssertEqual(resent, .won, "a resend gets the first result")
        await eventually("closed by chat") { received.items.contains(.approvalClosed(ApprovalClosed(id: hook.id, by: .chat))) }

        XCTAssertFalse(plainReceived.items.contains { if case .approval = $0 { true } else if case .approvalClosed = $0 { true } else { false } })
        XCTAssertTrue(plainReceived.heads.allSatisfy(\.approvals.isEmpty))
        do {
            _ = try await plain.call(HostRequest.answer(answer), as: ApprovalAnswerResult.self)
            XCTFail("answer ran for a client that did not declare approvals")
        } catch let error as ProtocolError {
            XCTAssertEqual(error.code, .unsupported)
        }
    }

    func testTurnSpansNeedTheCapabilityOnOpenLiveAndRangeReads() async throws {
        let conversation = "timed"
        let file = directory.appendingPathComponent(conversation + ".jsonl")
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let first = "2026-12-03T18:27:20.289Z", recent = "2026-12-03T18:29:00.248Z"
        let started = "2026-12-03T18:30:01.100Z", ended = "2026-12-03T18:30:05.264Z"
        func user(_ at: String) -> String {
            #"{"type":"user","timestamp":"\#(at)","message":{"role":"user","content":"Run the tests"}}"#
        }
        let count = ConversationFeed.openCount
        try appendLines([user(first), user(recent)] + Array(repeating: claudeLine("assistant", "Checking"), count: count - 1), to: file)
        let pane = try agentPane(conversation: conversation, transcript: file)
        let tap = FrameTap(), plainTap = FrameTap()
        let timed = try await connect(capabilities: ["conversation", "turn-spans"], tap: tap)
        let plain = try await connect(capabilities: ["conversation"], tap: plainTap)
        let subscribe = HostRequest.subscribe(.conversation(ConversationSubscription(.pane(pane))))
        func follow(_ client: ProtocolClient, request: HostRequest) {
            let events = client.subscribe(request, as: JSONValue.self)
            consumers.append(Task { do { for try await _ in events {} } catch {} })
        }
        func spans(_ tap: FrameTap) -> [TurnSpan] {
            tap.items.compactMap { (try? $0.payload(ConversationTurn.self))?.turn }
        }
        func entries(_ tap: FrameTap) -> [ConversationEntry] {
            tap.items.compactMap {
                if case .entry(let entry)? = try? $0.payload(ConversationItem.self) { return entry }
                return nil
            }
        }

        follow(timed, request: subscribe)
        follow(plain, request: subscribe)
        await eventually("both clients have the recent Entries") { entries(tap).count == count && entries(plainTap).count == count }
        let headItem = try XCTUnwrap(tap.items.first).payload(ConversationItem.self)
        guard case .head(let head) = headItem else { return XCTFail("the first item is not the head") }
        XCTAssertLessThan(abs(try XCTUnwrap(head.now).timeIntervalSinceNow), 10)
        XCTAssertEqual(try tap.items.dropFirst().first?.payload(ConversationTurn.self).turn.turn, 2)
        XCTAssertEqual(spans(tap), [TurnSpan(turn: 2, started: try format.parse(recent))])
        XCTAssertEqual(entries(tap), entries(plainTap))

        let range = HostRequest.conversationEntries(ConversationEntriesRequest(conversation: conversation, .range(from: 0, to: 0)))
        let withTurns = try await timed.call(range, as: ConversationEntries.self)
        let withoutTurns = try await plain.call(range, as: ConversationEntries.self)
        XCTAssertEqual(withTurns.entries, withoutTurns.entries)
        XCTAssertEqual(withTurns.turns, [TurnSpan(turn: 1, started: try format.parse(first))])
        XCTAssertNil(withoutTurns.turns)

        try appendLines([user(started)], to: file)
        await eventually("the live turn starts") { spans(tap).last?.turn == 3 }
        let start = TurnSpan(turn: 3, started: try format.parse(started))
        XCTAssertEqual(spans(tap).last, start)

        try appendLines([#"{"type":"system","subtype":"turn_duration","timestamp":"\#(ended)","durationMs":4164}"#], to: file)
        await eventually("the live turn ends without another Entry") { spans(tap).last?.end == .done }
        let finish = TurnSpan(turn: 3, started: start.started, ended: try format.parse(ended), durationMs: 4164, end: .done)
        XCTAssertEqual(Array(spans(tap).suffix(2)), [start, finish])

        await eventually("the plain client gets the new Entry") { entries(plainTap).count == count + 1 }
        try tmux.run(["set-option", "-pq", "-t", pane, Tmux.agentStatusOption, "done"])
        await eventually("the plain client gets the new Status") {
            plainTap.items.contains { frame in
                guard case .head(let head)? = try? frame.payload(ConversationItem.self) else { return false }
                return head.status == .done && head.now != nil
            }
        }
        XCTAssertEqual(spans(plainTap), [])
        XCTAssertEqual(entries(plainTap).count, count + 1)

        let resumedTap = FrameTap()
        let resumed = try await connect(capabilities: ["conversation", "turn-spans"], tap: resumedTap)
        let resume = ConversationSubscription(.pane(pane), after: count + 1, have: conversation)
        follow(resumed, request: .subscribe(.conversation(resume)))
        await eventually("the resumed client gets the end of the turn it held") { spans(resumedTap).last == finish }
        XCTAssertTrue(entries(resumedTap).isEmpty)
    }

    func testAPaneWithoutAnAgentGetsAHeadWithNone() async throws {
        let client = try await connect(capabilities: ["conversation"])
        let received = ConversationRecorder()
        let events = client.subscribe(HostRequest.subscribe(.conversation(ConversationSubscription(.pane("%999")))), as: ConversationItem.self)
        consumers.append(Task { do { for try await item in events { received.add(item) } } catch {} })
        await eventually("a head") { !received.items.isEmpty }
        let now = try XCTUnwrap(received.heads.first?.now)
        XCTAssertLessThan(abs(now.timeIntervalSinceNow), 10)
        XCTAssertEqual(received.items, [.head(ConversationHead(agent: nil, id: nil, count: 0, status: nil, now: now))])
    }

    private final class ConversationRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [ConversationItem] = []
        func add(_ item: ConversationItem) { lock.lock(); log.append(item); lock.unlock() }
        var items: [ConversationItem] { lock.lock(); defer { lock.unlock() }; return log }
        var entries: [ConversationEntry] { items.compactMap { if case .entry(let entry) = $0 { entry } else { nil } } }
        var heads: [ConversationHead] { items.compactMap { if case .head(let head) = $0 { head } else { nil } } }
    }

    func testGoToAndAVisitToASessionNeedTheCapability() async throws {
        let client = try await connect()
        for request in [HostRequest.goTo(GoToRequest()), .visitSession(VisitSession(session: "work"))] {
            do {
                _ = try await client.call(request, as: ProtocolEmpty.self)
                XCTFail("\(request) ran for a client that did not declare go-to")
            } catch let error as ProtocolError {
                XCTAssertEqual(error.code, .unsupported, "\(request)")
                XCTAssertTrue(error.message.contains("go-to"), error.message)
            }
        }
        XCTAssertEqual(try VisitStore(paths: paths).times(), [:], "the refused visit was recorded")
    }

    func testGoToListsTheHostsTopicsSessionsAndFoldersAndAVisitToASessionRanksItAsALookInTheAppDoes() async throws {
        let projects = directory.appendingPathComponent("projects")
        for folder in ["alpha", "beta"] {
            try FileManager.default.createDirectory(at: projects.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        let config = directory.appendingPathComponent("config.yml")
        try "sessions:\n  paths:\n    - path: \(projects.path)/*\n".write(to: config, atomically: true, encoding: .utf8)
        let hostPaths = MuxifyPaths(environment: ["XDG_STATE_HOME": directory.appendingPathComponent("state").path, "MUXIFY_CONFIG": config.path],
                                    home: "/nonexistent")
        try tmux.run(["new-session", "-d", "-s", "alpha", "-x", "120", "-y", "40", "-c", projects.appendingPathComponent("alpha").path])
        let client = try await connect(context: HostServerContext(paths: hostPaths, tmux: tmux, temporaryDirectory: uploads.path),
                                       capabilities: ["go-to"])
        func rows(_ request: GoToRequest) async throws -> [GoToAnswer.Row] {
            try await client.call(HostRequest.goTo(request), as: GoToAnswer.self).rows
        }

        let listed = try await rows(GoToRequest(currentSession: "alpha"))
        XCTAssertEqual(listed.map(\.title.text), ["work", "alpha", "beta"],
                       "the current Session last among the running, then the folder with no Session; the folder of alpha is not a row")
        XCTAssertEqual(listed.map(\.kind), ["session", "session", "session-path"])
        XCTAssertEqual(listed.map(\.trailing), ["", "Current", "↩ open"])
        XCTAssertEqual(listed[2].target, .sessionPath(directory: projects.appendingPathComponent("beta").path, name: "beta"))
        guard case .session(_, "alpha") = listed[1].target else { return XCTFail("unexpected \(listed[1].target)") }
        XCTAssertEqual(listed[1].path, projects.appendingPathComponent("alpha").path, "a Session row has its start folder, as Copy Path gives it")
        XCTAssertEqual(listed[2].path, projects.appendingPathComponent("beta").path, "a Session Path row has its folder")

        _ = try await client.call(HostRequest.visitSession(VisitSession(session: "alpha")), as: ProtocolEmpty.self)
        let alpha = Folder.local(projects.appendingPathComponent("alpha").path)
        XCTAssertEqual(Set(try VisitStore(paths: hostPaths).times().keys), [.session(name: "alpha"), .topic(.noTopic), .directory(alpha.real)],
                       "the Session, its group and the Session Path of its start folder")
        let visited = try await rows(GoToRequest(currentSession: "work"))
        XCTAssertEqual(visited.map(\.title.text), ["alpha", "work", "beta"])
        XCTAssertEqual(visited[0].trailing, "now", "the visit shows as the row's age")
        let matched = try await rows(GoToRequest(query: "bet"))
        XCTAssertEqual(matched.first?.title, GoToAnswer.Text(Highlighted(text: "beta", marks: [0, 1, 2])),
                       "the best match first; the random test folder in a row's detail can match too")

        do {
            _ = try await client.call(HostRequest.visitSession(VisitSession(session: "nowhere")), as: ProtocolEmpty.self)
            XCTFail("a visit to no Session was recorded")
        } catch let error as ProtocolError {
            XCTAssertEqual(error.code, .failed)
            XCTAssertTrue(error.message.contains("nowhere"), error.message)
        }

        let created = try await client.call(HostRequest.environment(EnvironmentRequest(.create(title: "Ship"))), as: EnvironmentResponse.self)
        guard case .changed(let change) = created, let id = change.topicID else { return XCTFail("unexpected \(created)") }
        let withTopic = try await rows(GoToRequest(query: "ship"))
        XCTAssertEqual(withTopic.map(\.target), [.topic(id: id, state: .empty)])
        XCTAssertEqual(withTopic.map(\.trailing), ["Empty"])
        XCTAssertEqual(withTopic.map(\.path), [nil], "a Topic row has no folder")
    }

    // MARK: - Browser Tabs

    /// `browser_tabs` answers the Window's stored Tabs, then its queued opens, as the app will show them; an unknown
    /// Window fails with the CLI's words, and a client that did not declare `browser-tabs` gets `unsupported`.
    func testBrowserTabsAnswersTheWindowsStoredTabsOnlyToAClientThatDeclaredIt() async throws {
        let window = try tmuxOutput(["display-message", "-p", "-t", "=work:", "#{window_id}"])
        try tmux.run(["set-option", "-w", "-t", window, Tmux.tabsOption, "https://github.com/ about:blank"])
        try tmux.run(["set-option", "-w", "-t", window, Tmux.tabTitlesOption, #"["Stored GitHub",""]"#])
        try tmux.run(["set-option", "-w", "-t", window, Tmux.activeTabOption, "1"])
        try tmux.run(["set-option", "-w", "-t", window, Tmux.openOption, "example.com"])
        let entry = HistoryEntry(key: "https://github.com", url: "https://GitHub.com/#readme", title: "GitHub", topics: [])
        try BrowserHistoryStore(paths: paths).save([entry], removing: [])
        let request = HostRequest.browserTabs(BrowserTabsRequest(window: window))

        let plain = try await connect()
        do {
            _ = try await plain.call(request, as: [BrowserAgentTab].self)
            XCTFail("browser_tabs from a client that did not declare browser-tabs must not be answered")
        } catch let error as ProtocolError {
            XCTAssertEqual(error.code, .unsupported)
            XCTAssertTrue(error.message.contains("browser-tabs"), error.message)
        }

        let client = try await connect(capabilities: [HostCapability.browserTabs.rawValue])
        let tabs = try await client.call(request, as: [BrowserAgentTab].self)
        XCTAssertEqual(tabs.map(\.url), ["https://github.com/", "https://example.com"], "the blank active Tab loads the queued page")
        XCTAssertEqual(tabs.map(\.title), ["Stored GitHub", ""], "the stored title comes before the History title")
        XCTAssertEqual(tabs.map(\.active), [false, true])
        XCTAssertEqual(try tmuxOutput(["show-options", "-wqv", "-t", window, Tmux.openOption]), "example.com", "a read leaves the queue for the app")

        do {
            _ = try await client.call(HostRequest.browserTabs(BrowserTabsRequest(window: "@999")), as: [BrowserAgentTab].self)
            XCTFail("an unknown Window must not end ok")
        } catch let error as ProtocolError {
            XCTAssertEqual(error.code, .failed)
            XCTAssertEqual(error.message, "no tmux Window or Pane '@999'")
        }
    }

    func testAChangeOfOnlyTheTabsPushesThemInTheSnapshotAndTopicItemsAndAnotherChangeReadsNoTitleAgain() async throws {
        try TopicStore(paths: paths).write { try $0.create(TopicRecord(id: "t", title: "Topic")) }
        try tmux.run(["set-option", "-t", "=work:", "@muxify_topic", "t"])
        let window = try tmuxOutput(["display-message", "-p", "-t", "=work:", "#{window_id}"])
        let history = BrowserHistoryStore(paths: paths)
        try history.save([HistoryEntry(key: "https://github.com", url: "https://github.com/", title: "GitHub", topics: [])], removing: [])
        let client = try await connect(capabilities: ["snapshot", "board", "bench-line", "topic-detail"])
        let snapshots = subscribeSnapshot(client)
        let topic = subscribe(client, topic: "t")
        func snapshotTabs() -> [TabSummary]? { snapshots.items.last?.snapshot.sessions.first?.windows.first?.browserTabs }
        func topicTabs() -> [TabSummary]? { topic.detail?.sessions.first?.windows.first?.browserTabs }

        await eventually("no first items") { !snapshots.items.isEmpty && topic.detail != nil }
        XCTAssertEqual(snapshotTabs(), [], "a Window with no Tabs has the key, empty")
        XCTAssertEqual(topicTabs(), [])

        try tmux.run(["set-option", "-w", "-t", window, Tmux.tabsOption, "https://github.com/"])
        try tmux.run(["set-option", "-w", "-t", window, Tmux.openOption, "example.com"])
        let ids = WindowTabs(urls: ["https://github.com/", "https://example.com"], titles: [], window: window).tabs.map(\.id)
        let opened = [TabSummary(id: ids[0], url: "https://github.com/", title: "GitHub", active: false),
                      TabSummary(url: "https://example.com", title: "", active: true)]
        await eventually("a change of only the Tabs pushed no snapshot item with them") { snapshotTabs() == opened }
        await eventually("a change of only the Tabs pushed no topic item with them") { topicTabs() == opened }

        // Browser History learns other titles. A push for a change that leaves the Tabs as they were reads none of them.
        try history.save([HistoryEntry(key: "https://github.com", url: "https://github.com/", title: "GitHub renamed", topics: []),
                          HistoryEntry(key: "https://example.com", url: "https://example.com", title: "Example", topics: [])], removing: [])
        try tmux.run(["rename-window", "-t", window, "renamed"])
        await eventually("a rename pushed no snapshot item") { snapshots.items.last?.snapshot.sessions.first?.windows.first?.name == "renamed" }
        await eventually("a rename pushed no topic item") { topic.detail?.sessions.first?.windows.first?.name == "renamed" }
        XCTAssertEqual(snapshotTabs(), opened, "a change of something else read the titles again")
        XCTAssertEqual(topicTabs(), opened)

        // A change of the Tabs reads only the URL with no title: GitHub keeps the title that was read first.
        try tmux.run(["set-option", "-w", "-t", window, Tmux.activeTabOption, "0"])
        try tmux.run(["set-option", "-wu", "-t", window, Tmux.openOption])
        try tmux.run(["set-option", "-w", "-t", window, Tmux.tabsOption, "https://github.com/ https://example.com"])
        let changed = [TabSummary(id: ids[0], url: "https://github.com/", title: "GitHub", active: true),
                       TabSummary(id: ids[1], url: "https://example.com", title: "Example", active: false)]
        await eventually("a change of the Tabs did not push its titles") { snapshotTabs() == changed && topicTabs() == changed }

        let shown = try await client.call(HostRequest.environment(EnvironmentRequest(.show, target: .topic(.id("t")))), as: EnvironmentResponse.self)
        guard case .topic(let detail) = shown else { return XCTFail("unexpected \(shown)") }
        XCTAssertEqual(detail.sessions.first?.windows.first?.browserTabs, changed, "show answers the Tabs that the item has")
    }

    func testEditTabsNeedsItsCapabilityAndPushesTheTabsAndTheirRevision() async throws {
        try TopicStore(paths: paths).write { try $0.create(TopicRecord(id: "t", title: "Topic")) }
        try tmux.run(["set-option", "-t", "=work:", "@muxify_topic", "t"])
        let window = try tmuxOutput(["display-message", "-p", "-t", "=work:", "#{window_id}"])
        let tabs = [WindowTab(id: UUID(), url: "https://a.test/", title: "A"), WindowTab(id: UUID(), url: "https://b.test/", title: "B")]
        func edit(_ edits: TabEdit...) -> HostRequest {
            .environment(EnvironmentRequest(.editTabs(edits), target: .window(WindowID(rawValue: window)!), request: RequestID(UUID().uuidString)))
        }
        let older = try await connect(capabilities: ["request"])
        do {
            _ = try await older.call(edit(.open(tabs, at: nil)), as: EnvironmentResponse.self)
            XCTFail("edit_tabs ran for a client that did not declare edit-tabs")
        } catch let error as ProtocolError {
            XCTAssertEqual(error.code, .unsupported)
            XCTAssertTrue(error.message.contains("edit-tabs"), error.message)
        }

        let client = try await connect(capabilities: ["request", "snapshot", "board", "bench-line", "edit-tabs"])
        let snapshots = subscribeSnapshot(client)
        func shown() -> EnvironmentSnapshot.Window? { snapshots.items.last?.snapshot.sessions.first?.windows.first }
        await eventually("no first item") { shown() != nil }
        XCTAssertNil(shown()?.tabsRevision, "no edit has changed the Tabs")
        guard case .editedTabs(let opened) = try await client.call(edit(.open(tabs, at: nil)), as: EnvironmentResponse.self) else { return XCTFail("not opened") }
        let first = try XCTUnwrap(opened.windows[window])
        XCTAssertEqual(first.tabs, tabs)
        await eventually("the opened Tabs were not pushed") { shown()?.browserTabs?.map(\.id) == tabs.map(\.id) && shown()?.tabsRevision == first.revision }

        guard case .editedTabs(let closed) = try await client.call(edit(.close([tabs[0].id], entry: UUID())), as: EnvironmentResponse.self) else { return XCTFail("not closed") }
        let left = try XCTUnwrap(closed.windows[window])
        XCTAssertEqual(left.tabs, [tabs[1]])
        await eventually("the close was not pushed") { shown()?.browserTabs?.map(\.id) == [tabs[1].id] && shown()?.tabsRevision == left.revision }

        let reopen = edit(.reopen(try XCTUnwrap(left.newestClosed).id))
        do {
            _ = try await client.call(reopen, as: EnvironmentResponse.self)
            XCTFail("a reopen ran for a client that did not declare reopen-tabs")
        } catch let error as ProtocolError {
            XCTAssertEqual(error.code, .unsupported)
        }
        let newer = try await connect(capabilities: ["request", "edit-tabs", "reopen-tabs"])
        _ = try await newer.call(reopen, as: EnvironmentResponse.self)
        await eventually("the reopened Tab was not pushed") { shown()?.browserTabs?.map(\.id) == tabs.map(\.id) }

        do {
            _ = try await client.call(edit(.open([WindowTab(id: UUID(), url: "https://a.test/a b", title: "")], at: nil)), as: EnvironmentResponse.self)
            XCTFail("the Window took an address with a space")
        } catch let error as ProtocolError {
            XCTAssertEqual(error.topicFailure?.kind, .tabsRefused)
            XCTAssertEqual(error.topicFailure?.phase, .nothingChanged)
        }
    }

    // MARK: - Upload

    func testA200KiBUploadArrivesIntactInChunksOfAtMost64KiB() async throws {
        let bytes = Data((0..<200 * 1024).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 / 251) })
        let file = directory.appendingPathComponent("local.bin")
        try bytes.write(to: file)
        let client = try await connect()

        let path = try await client.upload(file, name: "big file.bin", window: 2)
        let uploaded = URL(fileURLWithPath: path)
        XCTAssertEqual(uploaded.deletingLastPathComponent().deletingLastPathComponent().resolvingSymlinksInPath().path,
                       uploads.resolvingSymlinksInPath().path, "the file goes to the Host's TMPDIR: \(path)")
        XCTAssertEqual(uploaded.lastPathComponent, "big file.bin")
        XCTAssertEqual(try Data(contentsOf: uploaded), bytes, "the upload did not arrive intact")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: uploaded.deletingLastPathComponent().path), ["big file.bin"],
                       "only the published file is left in its folder")
        let mode = try FileManager.default.attributesOfItem(atPath: uploaded.deletingLastPathComponent().path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o700, "the folder is private")

        do {
            let tooLarge = Data(count: HostProtocol.maxChunkBytes + 1)
            _ = try await client.call(HostRequest.upload(UploadChunk(name: "large", offset: 0, data: tooLarge, last: true)), as: UploadPath.self)
            XCTFail("a chunk over 64 KiB must be refused")
        } catch let error as ProtocolError {
            XCTAssertEqual(error.code, .failed)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: uploads.path).count, 1, "the refused upload left a folder")
    }

    func testAChunkThatArrivesBeforeTheBytesItOverlapsFailsTheUpload() async throws {
        let client = try await connect()
        let chunk = Data(repeating: 7, count: HostProtocol.maxChunkBytes)
        let overlapping = client.begin(HostRequest.upload(UploadChunk(name: "early.bin", offset: 10, data: chunk, last: false)), as: UploadPath.self)
        let later = client.begin(HostRequest.upload(UploadChunk(name: "early.bin", offset: 2 * chunk.count, data: chunk, last: true)), as: UploadPath.self)
        // The answer to a ping comes after the server has read both chunks, so they wait for the first one.
        try await client.call(HostRequest.ping, as: ProtocolEmpty.self)
        let path = try await client.begin(HostRequest.upload(UploadChunk(name: "early.bin", offset: 0, data: chunk, last: false)),
                                          as: UploadPath.self).value.path
        for call in [overlapping, later] {
            do {
                _ = try await call.value
                XCTFail("a chunk of a failed upload must fail")
            } catch let error as ProtocolError {
                XCTAssertEqual(error.code, .failed, error.message)
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: URL(fileURLWithPath: path).deletingLastPathComponent().path),
                       "the failed upload left its partial file")
    }

    func testAFailedChunkFailsTheUploadAndLeavesNoPartialFile() async throws {
        let client = try await connect()
        let chunk = Data(repeating: 7, count: HostProtocol.maxChunkBytes)
        let first = client.begin(HostRequest.upload(UploadChunk(name: "partial.bin", offset: 0, data: chunk, last: false)), as: UploadPath.self)
        // A chunk that overlaps what was written fails the run.
        let overlapping = client.begin(HostRequest.upload(UploadChunk(name: "partial.bin", offset: 10, data: chunk, last: false)), as: UploadPath.self)
        let later = client.begin(HostRequest.upload(UploadChunk(name: "partial.bin", offset: 2 * chunk.count, data: chunk, last: true)), as: UploadPath.self)
        let path = try await first.value.path
        for call in [overlapping, later] {
            do {
                _ = try await call.value
                XCTFail("a chunk of a failed upload must fail")
            } catch let error as ProtocolError {
                XCTAssertEqual(error.code, .failed)
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: URL(fileURLWithPath: path).deletingLastPathComponent().path),
                       "the failed upload left its partial file")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: uploads.path), [])

        // A channel that ends mid-upload deletes the partial file too.
        let started = client.begin(HostRequest.upload(UploadChunk(name: "cut.bin", offset: 0, data: chunk, last: false)), as: UploadPath.self)
        _ = try await started.value
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: uploads.path).count, 1)
        client.close()
        await eventually("an upload cut off by the channel's end left its partial file") {
            (try? FileManager.default.contentsOfDirectory(atPath: uploads.path))?.isEmpty == true
        }
    }

    // MARK: - Helpers

    @discardableResult
    private func git(_ arguments: [String], in folder: String) throws -> String {
        try Shell.run("/usr/bin/git", ["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgSign=false"] + arguments,
                      directory: folder)
    }

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [[EnvironmentChange]] = []
        private var state = EnvironmentState()

        func add(_ changes: [EnvironmentChange]) {
            lock.lock()
            log.append(changes)
            state.apply(changes)
            lock.unlock()
        }

        var items: [[EnvironmentChange]] { lock.lock(); defer { lock.unlock() }; return log }
        var keys: Set<String> { Set(items.joined().map(\.key)) }
        var server: EnvironmentServer? { lock.lock(); defer { lock.unlock() }; return state.server }
        /// What a Mac that read these events shows: the records with the keys that the events carried.
        var keyedContents: TopicContents { lock.lock(); defer { lock.unlock() }; return state.keyedContents }
        func clear() { lock.lock(); log = []; lock.unlock() }
    }

    /// An `environment` item as an older Mac decodes it, for the `lock_order` of each Session's Windows.
    private struct OlderItem: Decodable {
        struct Change: Decodable {
            let session: String?
            let value: Value?
        }
        struct Value: Decodable { let windows: [Window]? }
        struct Window: Decodable {
            let lockOrder: Double?
            private enum CodingKeys: String, CodingKey { case lockOrder = "lock_order" }
        }
        let changes: [Change]
    }

    /// The `lock_order` of the first Window in each `session` event, by Session, in the order the events came.
    private final class LockOrderRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [String: [Double?]] = [:]

        func add(_ item: OlderItem) {
            lock.lock()
            for change in item.changes {
                if let session = change.session, let windows = change.value?.windows { log[session, default: []].append(windows.first?.lockOrder) }
            }
            lock.unlock()
        }

        func orders(of session: String) -> [Double] { lock.lock(); defer { lock.unlock() }; return (log[session] ?? []).compactMap { $0 } }
        func events(of session: String) -> Int { lock.lock(); defer { lock.unlock() }; return log[session]?.count ?? 0 }
        func lastOrder(of session: String) -> Double? { lock.lock(); defer { lock.unlock() }; return log[session]?.last ?? nil }
    }

    private func subscribeLockOrders(_ client: ProtocolClient) -> LockOrderRecorder {
        let recorder = LockOrderRecorder()
        let events = client.subscribe(HostRequest.subscribe(.environment), as: OlderItem.self)
        consumers.append(Task {
            do {
                for try await item in events { recorder.add(item) }
            } catch {}
        })
        return recorder
    }

    private final class TopicRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [TopicDetailItem] = []
        private var last: TopicDetailItem??
        private var done = false
        var task: Task<Void, Never>?

        func add(_ item: TopicDetailItem) { lock.lock(); log.append(item); last = item; lock.unlock() }
        func end() { lock.lock(); done = true; lock.unlock() }
        var items: [TopicDetailItem] { lock.lock(); defer { lock.unlock() }; return log }
        var ended: Bool { lock.lock(); defer { lock.unlock() }; return done }
        /// The latest item, also after `clear`.
        var latest: TopicDetailItem? { lock.lock(); defer { lock.unlock() }; return last ?? nil }
        /// The detail of the latest item, nil before the first and when it is null.
        var detail: TopicDetail? {
            guard case .topic(let detail)?? = latest else { return nil }
            return detail
        }
        func clear() { lock.lock(); log = []; lock.unlock() }
        func cancel() { task?.cancel() }
    }

    private final class ConfigRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [HostConfig] = []

        func add(_ config: HostConfig) { lock.lock(); log.append(config); lock.unlock() }
        var items: [HostConfig] { lock.lock(); defer { lock.unlock() }; return log }
    }

    /// A Host Server on pipes and its client; `tap`, when given, gets every frame that the server writes.
    private func connect(nonce: String? = nil, context: HostServerContext? = nil, capabilities: [String] = [],
                         tap: FrameTap? = nil, slow: TimeInterval = HostProtocol.slowLog,
                         log: @escaping (String) -> Void = { _ in }) async throws -> ProtocolClient {
        let up = Pipe(), down = Pipe()
        let output = tap?.tapping(down.fileHandleForWriting) ?? down.fileHandleForWriting
        let server = HostServer.make(input: up.fileHandleForReading, output: output, build: "server",
                                     context: context ?? HostServerContext(paths: paths, tmux: tmux, temporaryDirectory: uploads.path),
                                     slow: slow, log: log)
        server.start()
        servers.append(server)
        let client = ProtocolClient(input: down.fileHandleForReading, output: up.fileHandleForWriting, build: "client",
                                    capabilities: capabilities, helloTimeout: 5, nonce: nonce)
        clients.append(client)
        try await client.connect()
        return client
    }

    private func subscribe(_ client: ProtocolClient) -> Recorder {
        let recorder = Recorder()
        let events = client.subscribe(HostRequest.subscribe(.environment), as: EnvironmentItem.self)
        consumers.append(Task {
            do {
                for try await item in events { recorder.add(item.changes) }
            } catch {}
        })
        return recorder
    }

    private func subscribe(_ client: ProtocolClient, topic: String) -> TopicRecorder {
        let recorder = TopicRecorder()
        let events = client.subscribe(HostRequest.subscribe(.topic(TopicSubscription(id: topic))), as: TopicDetailItem.self)
        let task = Task {
            do {
                for try await item in events { recorder.add(item) }
            } catch {}
            recorder.end()
        }
        recorder.task = task
        consumers.append(task)
        return recorder
    }

    /// Waits until no item has come for a moment, and forgets what came before.
    private func settle(_ recorder: TopicRecorder) async throws {
        await settled("the subscription did not settle") { recorder.items }
        recorder.clear()
    }

    /// Waits until no item has come for a moment, and forgets what came before.
    private func settle(_ recorder: Recorder) async throws {
        await settled("the subscription did not settle") { recorder.items }
        recorder.clear()
    }

    private func sessionID(_ name: String) throws -> String {
        try tmuxOutput(["display-message", "-p", "-t", "=" + name + ":", "#{session_id}"])
    }

    private func tmuxOutput(_ arguments: [String]) throws -> String {
        try tmux.run(arguments).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A Client attached to `session` in a pseudo-terminal: its tty and pid.
    private func attachClient(to session: String) throws -> ViewCommandExecutor.Client {
        let binary = try XCTUnwrap(tmux.binary)
        let attach = [binary, "-u", "-S", socket, "-f", "/dev/null", "attach-session", "-t", session]
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        #if os(Linux)
        process.arguments = ["-qfc", attach.map(Tmux.shellQuote).joined(separator: " "), "/dev/null"]
        #else
        process.arguments = ["-q", "/dev/null"] + attach
        #endif
        var environment = ProcessInfo.processInfo.environment
        environment["TMUX"] = nil
        environment["TMUX_PANE"] = nil
        environment["TERM"] = "xterm-256color"
        process.environment = environment
        process.standardInput = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        clientProcess = process
        var client: ViewCommandExecutor.Client?
        eventually("the Client did not attach") {
            let fields = (try? tmuxOutput(["list-clients", "-f", "#{==:#{client_control_mode},0}", "-F", "#{client_tty} #{client_pid}"]))?
                .components(separatedBy: " ") ?? []
            if fields.count == 2, !fields[0].isEmpty, let pid = Int(fields[1]) { client = ViewCommandExecutor.Client(tty: fields[0], pid: pid) }
            return client != nil
        }
        guard let client else { throw TmuxError.timedOut }
        return client
    }
}
