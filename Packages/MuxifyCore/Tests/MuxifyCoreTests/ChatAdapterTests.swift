import XCTest
import MuxifyTestSupport
@testable import MuxifyCore

private final class AdapterHeard: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [ConversationItem] = []
    func add(_ items: [ConversationItem]) { lock.lock(); stored += items; lock.unlock() }
    var items: [ConversationItem] { lock.lock(); defer { lock.unlock() }; return stored }
    var entries: [ConversationEntry] { items.compactMap { if case .entry(let entry) = $0 { entry } else { nil } } }
    var heads: [ConversationHead] { items.compactMap { if case .head(let head) = $0 { head } else { nil } } }
    var approvals: [Approval] { items.compactMap { if case .approval(let approval) = $0 { approval } else { nil } } }
    var indexes: [Int] { entries.map(\.entry.index) }
}

/// Drives the real `ChatAdapterProcess` and `ConversationFeed` against `Fixtures/ChatAdapter/fake_adapter.py`.
final class ChatAdapterTests: XCTestCase {
    private var state: URL!

    override func setUpWithError() throws {
        state = FileManager.default.temporaryDirectory.appendingPathComponent("mxt-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        addTeardownBlock { [state] in try? FileManager.default.removeItem(at: state!) }
    }

    private func command(_ options: [String] = []) throws -> [String] {
        let script = try XCTUnwrap(Bundle.module.url(forResource: "fake_adapter.py", withExtension: nil, subdirectory: "Fixtures/ChatAdapter"))
        return ["python3", "-I", script.path, "--state", state.path] + options
    }

    private var timing: ChatAdapterProcess.Timing {
        var timing = ChatAdapterProcess.Timing()
        timing.backoff = [0.05, 0.05, 0.1]
        timing.linger = 0.4
        timing.hello = 5
        timing.closeGrace = 2
        timing.termGrace = 2
        timing.request = 5
        return timing
    }

    private func process(_ options: [String] = [], timing: ChatAdapterProcess.Timing? = nil, conversation: String = "c-1") throws -> ChatAdapterProcess {
        ChatAdapterProcess(kind: .named("fakeagent"), conversation: conversation, argv: try command(options), timing: timing ?? self.timing)
    }

    private func follow(_ process: ChatAdapterProcess, thread: String? = nil, after: Int? = nil) throws -> (ChatAdapterProcess.Following, AdapterHeard, AdapterEvents) {
        let heard = AdapterHeard()
        let events = AdapterEvents()
        let following = try XCTUnwrap(process.follow(thread: thread, after: after, count: 200) { event in
            events.add(event)
            if case .item(let item) = event { heard.add([item]) }
        })
        return (following, heard, events)
    }

    // MARK: The process

    func testAWriteAfterTheInputClosedIsDroppedAndCrashesNothing() async throws {
        let ended = expectation(description: "the process did not end")
        let handle = AdapterHandle(argv: ["cat"], environment: ProcessInfo.processInfo.environment, directory: state,
                                   queue: DispatchQueue(label: "test.adapter-handle"))
        handle.listener = AdapterHandle.Listener(line: { _ in }, oversize: {}, stderr: { _ in }, ended: { _ in ended.fulfill() })
        handle.begin()
        handle.closeInput()
        // cat ends at the end of its input, so the input is closed once it has ended.
        await fulfillment(of: [ended], timeout: 5 * TestTime.scale)
        handle.write(Data("late\n".utf8))
        // absence: the write runs on the handle's own queue; a crash there ends the test process within this time.
        try await Task.sleep(nanoseconds: UInt64(0.5 * TestTime.scale * 1_000_000_000))
    }


    func testFirstFollowGivesTheHeadWithTheAgentAndVerbsAndTheEntries() throws {
        let process = try process()
        let (following, heard, _) = try follow(process)
        defer { following.cancel() }
        eventually("the head and 3 Entries") { heard.items.count == 4 }
        let head = try XCTUnwrap(heard.heads.first)
        XCTAssertEqual(head.agent, .named("fakeagent"))
        XCTAssertEqual(head.id, "c-1")
        XCTAssertEqual(head.count, 3)
        XCTAssertEqual(head.verbs, [.answer, .say, .threads])
        XCTAssertEqual(heard.indexes, [0, 1, 2])
        XCTAssertEqual(process.state, .running)
    }

    func testAFollowAfterAnIndexGivesOnlyTheLaterEntries() throws {
        let process = try process()
        let (following, heard, _) = try follow(process, after: 1)
        defer { following.cancel() }
        eventually("Entry 2") { heard.indexes == [2] }
    }

    func testRangeReadAndSay() async throws {
        let process = try process()
        let (following, heard, _) = try follow(process)
        defer { following.cancel() }
        let range = try await process.send(.entries(thread: nil, from: 1, to: 2))
        XCTAssertEqual(range.entries?.map(\.entry.index), [1, 2])
        let said = try await process.send(.say("hello"))
        XCTAssertEqual(said.index, 3)
        await eventually("the new Entry follows") { heard.indexes == [0, 1, 2, 3] }
        XCTAssertEqual(heard.entries.last?.entry.text, "hello")
    }

    func testAnAdapterWithoutSayRefusesIt() async throws {
        let process = try process(["--verbs", "answer"])
        let (following, heard, _) = try follow(process)
        defer { following.cancel() }
        await eventually("the head") { !heard.heads.isEmpty }
        XCTAssertEqual(heard.heads.first?.verbs, [.answer])
        do {
            _ = try await process.send(.say("hello"))
            XCTFail("a refusal was expected")
        } catch {
            XCTAssertEqual(error as? ChatAdapterError, .unsupported("no say"))
        }
    }

    func testARestartFollowsAgainFromTheLastEntryWithNoDuplicates() async throws {
        let process = try process(["--die-on-say-once"])
        let (following, heard, events) = try follow(process)
        defer { following.cancel() }
        await eventually("3 Entries") { heard.indexes == [0, 1, 2] }
        do {
            _ = try await process.send(.say("last words"))
            XCTFail("the process ended with the request open")
        } catch {
            XCTAssertEqual((error as? ChatAdapterError).map { if case .unavailable = $0 { true } else { false } }, true)
        }
        await eventually("the unavailable event") { events.unavailable.contains { $0.restarting } }
        await eventually("a new head after the restart") { heard.heads.count >= 2 }
        XCTAssertEqual(heard.indexes, [0, 1, 2, 3], "the Entry that came before the crash is not sent twice")
        XCTAssertEqual(heard.heads.last?.count, 4)
        XCTAssertEqual(process.state, .running)
    }

    func testAProcessThatKeepsDyingIsWaitingWithItsLastStderrLine() throws {
        let process = try process(["--die-after-hello", "7"])
        let (following, _, events) = try follow(process)
        defer { following.cancel() }
        eventually("a failure that names the exit and the last line") {
            events.unavailable.contains { $0.reason.contains("status 7") && $0.reason.hasSuffix(": boom") && $0.restarting }
        }
        eventually("more than one restart") { events.unavailable.count >= 2 }
    }

    func testAProcessThatWritesJunkIsBrokenAndRestarted() throws {
        let process = try process(["--junk"])
        let (following, _, events) = try follow(process)
        defer { following.cancel() }
        eventually("a protocol failure") { events.unavailable.contains { $0.reason.contains("not JSON") } }
    }

    func testAProcessThatWritesNoHelloInTimeIsBroken() throws {
        var short = timing
        short.hello = 0.2
        let process = try process(["--hello-delay", "30"], timing: short)
        let (following, _, events) = try follow(process)
        defer { following.cancel() }
        eventually("a failure for the missing hello") { events.unavailable.contains { $0.reason.contains("no hello") } }
    }

    func testTheProcessStopsAfterTheLingerWhenTheLastFollowEnds() throws {
        let process = try process()
        let (following, heard, _) = try follow(process)
        eventually("the head") { !heard.heads.isEmpty }
        following.cancel()
        eventually("the process stopped by itself") { process.state == .retired }
    }

    func testARequestKeepsTheProcessPastTheLingerAndThenItStops() async throws {
        let process = try process()
        let reply = try await process.send(.entries(thread: nil, from: 0, to: 0))
        XCTAssertEqual(reply.entries?.count, 1)
        await eventually("the process stopped by itself") { process.state == .retired }
    }

    // MARK: The feed

    private func feed(_ options: [String] = [], ledger: MuxifyPaths? = nil) throws -> ConversationFeed {
        let feed = ConversationFeed(roots: TranscriptRoots(environment: [:], home: state), ledger: ledger, adapterTiming: timing)
        let adapter = String(decoding: try JSONEncoder().encode(try command(options)), as: UTF8.self)
        feed.update(TmuxSnapshot(windows: [], clients: [], panes: [
            TmuxPane(id: "%1", windowID: "@1", command: "fakeagent", agent: "fakeagent", agentStatus: "working", unread: false,
                     agentConversation: "c-1", agentTranscript: "", agentAdapter: adapter),
        ], serverRunning: true))
        addTeardownBlock { feed.stop() }
        return feed
    }

    func testAPaneNamesItsAdapterAsAJSONArrayOfWords() {
        var pane = TmuxPane(id: "%1", windowID: "@1", command: "membr", agent: "membr", agentStatus: "", unread: false)
        for (option, command) in [("[\"/opt/bin/membr\",\"adapter\"]", ["/opt/bin/membr", "adapter"]), ("", nil), ("membr adapter", nil),
                                  ("[]", nil), ("[\"membr\",3]", nil), ("[\"membr\",\"\"]", nil)] as [(String, [String]?)] {
            pane.agentAdapter = option
            XCTAssertEqual(pane.adapterCommand, command, option)
        }
    }

    func testAPaneOfANamedAgentFollowsThroughItsAdapter() throws {
        let feed = try feed()
        let heard = AdapterHeard()
        let subscription = feed.subscribe(.pane("%1"), after: nil, have: nil) { heard.add($0) }
        defer { subscription.cancel() }
        eventually("the head and 3 Entries") { heard.items.count == 4 }
        XCTAssertEqual(heard.heads.first?.verbs, [.answer, .say, .threads])
        XCTAssertEqual(heard.heads.first?.status, .working)
        XCTAssertNil(heard.heads.first?.adapterFailure)
        XCTAssertEqual(heard.entries[1].entry.threads.map(\.id), ["t1"])
    }

    func testTheHostMakesTheListOfAnAdaptersSubagentsFromItsEntriesAndItsThreadActivity() throws {
        let feed = try feed(["--activity"])
        let heard = AdapterHeard()
        let subscription = feed.subscribe(.pane("%1"), after: nil, have: nil, subagents: true) { heard.add($0) }
        defer { subscription.cancel() }
        let lists = { heard.items.compactMap { if case .subagents(let list) = $0 { list } else { nil } } }
        eventually("the list with t1's activity") { lists().last?.first?.tools == 2 }
        XCTAssertEqual(lists().last, [Subagent(thread: "t1", title: "Look around", name: "explorer", running: true, tools: 2,
                                               now: .init(tool: "Bash", summary: "make test"))])
        let without = AdapterHeard()
        let other = feed.subscribe(.pane("%1"), after: nil, have: nil) { without.add($0) }
        defer { other.cancel() }
        let activity = ThreadActivity(thread: "t1", tools: 2, now: .init(tool: "Bash", summary: "make test"))
        eventually("the Adapter's `thread_activity`, as it sent it") { without.items.contains(.threadActivity(activity)) }
        XCTAssertFalse(without.items.contains { if case .subagents = $0 { true } else { false } }, "a client that did not ask got the list")
        XCTAssertFalse(heard.items.contains { if case .threadActivity = $0 { true } else { false } },
                       "a client that declared `subagents` got `thread_activity`")
    }

    func testTheAdaptersStatusWinsOverThePanes() throws {
        let feed = try feed(["--status", "done"])
        let heard = AdapterHeard()
        let subscription = feed.subscribe(.pane("%1"), after: nil, have: nil) { heard.add($0) }
        defer { subscription.cancel() }
        eventually("the head") { !heard.heads.isEmpty }
        XCTAssertEqual(heard.heads.first?.status, .done)
    }

    func testAResumeSendsOnlyTheEntriesAfterTheOneTheClientHolds() throws {
        let feed = try feed()
        let heard = AdapterHeard()
        let subscription = feed.subscribe(.pane("%1"), after: 1, have: "c-1") { heard.add($0) }
        defer { subscription.cancel() }
        eventually("Entry 2 only") { heard.indexes == [2] }
        let other = AdapterHeard()
        let again = feed.subscribe(.pane("%1"), after: 1, have: "another") { other.add($0) }
        defer { again.cancel() }
        eventually("every Entry for another conversation") { other.indexes == [0, 1, 2] }
    }

    func testRangeAndWholeReadsAndSayGoToTheAdapter() async throws {
        let feed = try feed()
        let range = try await feed.entries(of: "c-1", from: 0, to: 1)
        XCTAssertEqual(range.map(\.entry.index), [0, 1])
        let whole = try await feed.entry(of: "c-1", at: 2)
        XCTAssertEqual(whole.entry.text, "entry 2")
        do {
            _ = try await feed.entry(of: "c-1", at: 9)
            XCTFail("no such Entry")
        } catch {
            XCTAssertEqual(error as? ConversationFeedError, .noEntry(9))
        }
        let index = try await feed.say(conversation: "c-1", text: "go on")
        XCTAssertEqual(index, 3)
    }

    /// ADR 0021's Request id on a `say`: one send gives the Agent the text, and a second send of the Request gets the first
    /// answer with the Entry count unchanged. A `say` with no id sends every time, as before.
    func testASayWithARequestIDSentTwiceGivesTheAgentTheTextOnceAndTheFirstAnswerBothTimes() async throws {
        let paths = MuxifyPaths(environment: ["XDG_STATE_HOME": state.appendingPathComponent("ledger").path], home: "/nonexistent")
        let feed = try feed(ledger: paths)
        let id = try XCTUnwrap(RequestID(UUID().uuidString))
        let first = try await feed.say(conversation: "c-1", text: "go on", request: id)
        let again = try await feed.say(conversation: "c-1", text: "go on", request: id)
        XCTAssertEqual([first, again], [3, 3])
        let count = try await feed.entries(of: "c-1", from: 0, to: 9).count
        XCTAssertEqual(count, 4, "three Entries and one said")

        let plain = try await feed.say(conversation: "c-1", text: "go on")
        let plainAgain = try await feed.say(conversation: "c-1", text: "go on")
        XCTAssertEqual([plain, plainAgain], [4, 5], "no id: every send reaches the Agent")

        do {
            _ = try await feed.say(conversation: "c-1", text: "other text", request: id)
            XCTFail("the id belongs to another message")
        } catch {
            guard case .invalidAnswer? = error as? ConversationFeedError else { return XCTFail("\(error)") }
        }
    }

    func testAFailedSayWithARequestIDIsNotKeptSoTheSecondSendTriesAgain() async throws {
        let paths = MuxifyPaths(environment: ["XDG_STATE_HOME": state.appendingPathComponent("ledger").path], home: "/nonexistent")
        let feed = try feed(ledger: paths)
        let id = try XCTUnwrap(RequestID(UUID().uuidString))
        do {
            _ = try await feed.say(conversation: "nobody", text: "hi", request: id)
            XCTFail("no conversation")
        } catch {
            XCTAssertEqual(error as? ConversationFeedError, .unknownConversation("nobody"))
        }
        XCTAssertEqual(try RequestLedger(paths: paths).lookup(PendingRequest(say: id, conversation: "nobody", text: "hi")), .new)
    }

    func testSayToAnUnknownConversationFails() async throws {
        let feed = try feed()
        do {
            _ = try await feed.say(conversation: "nobody", text: "hi")
            XCTFail("no conversation")
        } catch {
            XCTAssertEqual(error as? ConversationFeedError, .unknownConversation("nobody"))
        }
    }

    func testAnAnswerWinsOnceAndThenIsStale() async throws {
        let feed = try feed(["--approval"])
        let heard = AdapterHeard()
        let subscription = feed.subscribe(.pane("%1"), after: nil, have: nil, approvals: true) { heard.add($0) }
        defer { subscription.cancel() }
        await eventually("the Approval") { !heard.approvals.isEmpty }
        XCTAssertEqual(heard.heads.first?.approvals, ["ap-1"])
        let answer = ApprovalAnswer(request: nil, approval: "ap-1", option: "allow", answers: nil, text: nil)
        let first = try await feed.answer(answer)
        XCTAssertNil(first.refusal)
        let second = try await feed.answer(answer)
        XCTAssertEqual(second.refusal, .stale)
    }

    func testAThreadFollowsThroughTheParentsProcess() throws {
        let feed = try feed()
        let heard = AdapterHeard()
        let subscription = feed.subscribe(.thread(id: "t1", kind: .named("fakeagent"), parent: "c-1"), after: nil, have: nil) { heard.add($0) }
        defer { subscription.cancel() }
        eventually("the head and the Thread's 2 Entries") { heard.items.count == 3 }
        XCTAssertEqual(heard.heads.first?.id, "t1")
        XCTAssertEqual(heard.entries.map(\.entry.text), ["t1 entry 0", "t1 entry 1"])
    }

    func testACrashGivesAFailureHeadThenTheResumedFollowWithNoDuplicates() async throws {
        let feed = try feed(["--die-on-say-once"])
        let heard = AdapterHeard()
        let subscription = feed.subscribe(.pane("%1"), after: nil, have: nil) { heard.add($0) }
        defer { subscription.cancel() }
        await eventually("3 Entries") { heard.indexes == [0, 1, 2] }
        do {
            _ = try await feed.say(conversation: "c-1", text: "last words")
            XCTFail("the process ended with the request open")
        } catch {
            guard case .adapter(.unavailable)? = error as? ConversationFeedError else { return XCTFail("\(error)") }
        }
        await eventually("a failure head that keeps what the client holds") {
            heard.heads.contains { $0.adapterFailure != nil && $0.adapterRestarts && $0.count == 4 && $0.verbs.contains(.say) }
        }
        await eventually("a head without a failure after the restart") { heard.heads.last?.adapterFailure == nil && heard.heads.count >= 3 }
        XCTAssertEqual(heard.indexes, [0, 1, 2, 3])
    }

    func testAnAdapterThatCannotRunGivesAFailureHeadWithItsLastStderrLine() async throws {
        let feed = try feed(["--die-after-hello", "7"])
        let heard = AdapterHeard()
        let subscription = feed.subscribe(.pane("%1"), after: nil, have: nil) { heard.add($0) }
        defer { subscription.cancel() }
        await eventually("a failure head with the line") {
            heard.heads.contains { $0.adapterFailure?.hasSuffix(": boom") == true }
        }
        do {
            _ = try await feed.say(conversation: "c-1", text: "hi")
            XCTFail("the Adapter is down")
        } catch {
            guard case .adapter(.unavailable)? = error as? ConversationFeedError else { return XCTFail("\(error)") }
        }
    }

    func testTheFeedStopsTheProcessAfterTheLastSubscriberLeaves() async throws {
        let feed = try feed()
        let heard = AdapterHeard()
        let subscription = feed.subscribe(.pane("%1"), after: nil, have: nil) { heard.add($0) }
        await eventually("the head") { !heard.heads.isEmpty }
        subscription.cancel()
        await eventually("no process is left") { feed.adapterProcessCount == 0 }
    }

    func testANamedAgentWithoutACommandHasNoAdapter() throws {
        let feed = ConversationFeed(roots: TranscriptRoots(environment: [:], home: state))
        feed.update(TmuxSnapshot(windows: [], clients: [], panes: [
            TmuxPane(id: "%1", windowID: "@1", command: "fakeagent", agent: "fakeagent", agentStatus: "working", unread: false,
                     agentConversation: "c-1", agentTranscript: ""),
        ], serverRunning: true))
        let heard = AdapterHeard()
        let subscription = feed.subscribe(.pane("%1"), after: nil, have: nil) { heard.add($0) }
        defer { subscription.cancel() }
        eventually("a head with no Entries") { heard.heads.count == 1 }
        XCTAssertEqual(heard.heads.first?.count, 0)
        XCTAssertEqual(heard.heads.first?.verbs, [])
    }
}

private final class AdapterEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [ChatAdapterProcess.Event] = []
    func add(_ event: ChatAdapterProcess.Event) { lock.lock(); stored.append(event); lock.unlock() }
    var unavailable: [(reason: String, restarting: Bool)] {
        lock.lock()
        defer { lock.unlock() }
        return stored.compactMap { if case .unavailable(let reason, let restarting) = $0 { (reason, restarting) } else { nil } }
    }
}
