import MuxifyTestSupport
import XCTest
@testable import MuxifyCore

final class ClaudeApprovalsTests: XCTestCase {
    static let conversation = "7b0c1d2e-0a1b-4c3d-8e4f-5a6b7c8d9e0f"

    /// The shape of a Claude Code 2.1 `PermissionRequest` payload for Bash.
    static func payload(command: String = "touch x", suggestions: Bool = true, agent: String? = nil) -> JSONValue {
        var fields: [String: JSONValue] = [
            "session_id": .string(conversation), "hook_event_name": .string("PermissionRequest"), "tool_name": .string("Bash"),
            "tool_input": .object(["command": .string(command), "description": .string("Make the file x")]),
            "permission_mode": .string("default"),
        ]
        if suggestions {
            fields["permission_suggestions"] = .array([.object([
                "type": .string("addRules"), "behavior": .string("allow"), "destination": .string("localSettings"),
                "rules": .array([.object(["toolName": .string("Bash"), "ruleContent": .string("touch:*")])]),
            ])])
        }
        if let agent { fields["agent_id"] = .string(agent) }
        return .object(fields)
    }

    func testToolPayloadBecomesAToolApprovalWithTheOptionsOfTheContract() throws {
        let approval = try XCTUnwrap(ClaudeApprovals.approval(id: "0a1b2c3d", payload: Self.payload(), entries: []))
        XCTAssertEqual(approval.kind, .tool)
        XCTAssertEqual(approval.title, "Allow Bash: touch x?")
        XCTAssertEqual(approval.body, "Make the file x")
        XCTAssertEqual(approval.terminal, .live)
        XCTAssertNil(approval.call)
        XCTAssertEqual(approval.options.map(\.id), ["allow", "always", "deny", "terminal"])
        XCTAssertEqual(approval.options.first { $0.id == "always" }?.confirm, true)
        XCTAssertEqual(approval.options.first { $0.id == "deny" }?.takesText, true)
        XCTAssertEqual(approval.options.first { $0.id == "terminal" }?.toTerminal, true)
        XCTAssertFalse(try XCTUnwrap(ClaudeApprovals.approval(id: "a", payload: Self.payload(suggestions: false), entries: []))
            .options.contains { $0.id == "always" }, "no suggestions, no Always allow")
    }

    func testCallIsTheLastUnansweredCallOfTheSameToolAndInput() {
        let entries = [
            Entry(index: 0, at: nil, role: .toolCall, tool: "Bash", text: #"{"command":"touch x","description":"Make the file x"}"#, call: "toolu_old"),
            Entry(index: 1, at: nil, role: .toolResult, tool: "Bash", text: "", call: "toolu_old"),
            Entry(index: 2, at: nil, role: .toolCall, tool: "Bash", text: #"{"command":"ls"}"#, call: "toolu_ls"),
            Entry(index: 3, at: nil, role: .toolCall, tool: "Bash", text: #"{"description":"Make the file x","command":"touch x"}"#, call: "toolu_new"),
        ]
        XCTAssertEqual(ClaudeApprovals.approval(id: "a", payload: Self.payload(), entries: entries)?.call, "toolu_new")
        XCTAssertNil(ClaudeApprovals.approval(id: "a", payload: Self.payload(), entries: Array(entries.prefix(3)))?.call)
        XCTAssertTrue(ClaudeApprovals.isAnswered(call: "toolu_old", in: entries))
        XCTAssertFalse(ClaudeApprovals.isAnswered(call: "toolu_new", in: entries))
    }

    func testASubAgentsApprovalNamesItsThread() {
        let entries = [Entry(index: 0, at: nil, role: .toolCall, tool: "Task", text: "{}", call: "toolu_t",
                             thread: ThreadRef(id: "a12", kind: .claude, title: "Explore the parser"))]
        let approval = ClaudeApprovals.approval(id: "a", payload: Self.payload(agent: "a12"), entries: entries)
        XCTAssertEqual(approval?.thread, ThreadRef(id: "a12", kind: .claude, title: "Explore the parser"))
    }

    /// The outputs that Claude Code took in the run of this issue.
    func testAnswersBecomeTheHookOutputs() {
        let payload = Self.payload()
        XCTAssertEqual(ClaudeApprovals.decision(option: "allow", text: nil, payload: payload),
                       .decide(#"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#))
        XCTAssertEqual(ClaudeApprovals.decision(option: "deny", text: " Use mktemp instead ", payload: payload),
                       .decide(#"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"Use mktemp instead"}}}"#))
        guard case .decide(let always) = ClaudeApprovals.decision(option: "always", text: nil, payload: payload) else {
            return XCTFail("always decides")
        }
        let decoded = try? JSONDecoder().decode(JSONValue.self, from: Data(always.utf8))
        XCTAssertEqual(decoded?["hookSpecificOutput"]?["decision"]?["behavior"], .string("allow"))
        XCTAssertEqual(decoded?["hookSpecificOutput"]?["decision"]?["updatedPermissions"], payload["permission_suggestions"])
        XCTAssertEqual(ClaudeApprovals.decision(option: "terminal", text: nil, payload: payload), .toTerminal)
        XCTAssertNil(ClaudeApprovals.decision(option: "always", text: nil, payload: Self.payload(suggestions: false)))
        XCTAssertNil(ClaudeApprovals.decision(option: "nope", text: nil, payload: payload))
    }
}

final class ApprovalRendezvousTests: XCTestCase {
    private var folders: ApprovalFolders!
    private var root: URL!

    override func setUpWithError() throws {
        // A short name keeps the socket path under its limit of 104 bytes.
        root = FileManager.default.temporaryDirectory.appendingPathComponent("mxa-" + UUID().uuidString.prefix(8), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { [root] in try? FileManager.default.removeItem(at: root!) }
        folders = ApprovalFolders(state: root)
    }

    func testTagIsTheStartOfTheSHA256() {
        XCTAssertEqual(SHA256.hex(Data("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(ApprovalFolders.tag(of: "abc"), "ba7816bf")
    }

    private final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [ApprovalWatcher.Event] = []
        func add(_ event: ApprovalWatcher.Event) { lock.lock(); all.append(event); lock.unlock() }
        var opened: [ApprovalOffer] { lock.lock(); defer { lock.unlock() }; return all.compactMap { if case .opened(let o) = $0 { o } else { nil } } }
        var closed: [ApprovalClosed] { lock.lock(); defer { lock.unlock() }; return all.compactMap { if case .closed(let c, _) = $0 { c } else { nil } } }
    }

    private func hook(timeout: TimeInterval? = 600, ledger: RequestLedger? = nil) -> ApprovalHook {
        let payload = try! JSONEncoder().encode(ClaudeApprovalsTests.payload())
        return ApprovalHook(agent: .claude, payload: payload, timeout: timeout, folders: folders, ledger: ledger)!
    }

    /// Runs the hook on a thread, and gives its decision and how long it took.
    private func start(_ hook: ApprovalHook) -> ResultBox {
        let done = ResultBox(description: "hook returned")
        Thread {
            let start = Date()
            let decision = hook.run()
            done.set(decision, Date().timeIntervalSince(start))
        }.start()
        return done
    }

    final class ResultBox: XCTestExpectation, @unchecked Sendable {
        private let lock = NSLock()
        private var value: (String?, TimeInterval)?
        func set(_ decision: String?, _ seconds: TimeInterval) { lock.lock(); value = (decision, seconds); lock.unlock(); fulfill() }
        var decision: String? { lock.lock(); defer { lock.unlock() }; return value?.0 }
        var seconds: TimeInterval { lock.lock(); defer { lock.unlock() }; return value?.1 ?? .infinity }
    }

    func testNotWatchedReturnsAtOnceWithNoDecisionAndNoSocket() {
        let result = start(hook())
        wait(for: [result], timeout: 2)
        XCTAssertNil(result.decision)
        XCTAssertLessThan(result.seconds, 0.5)
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: folders.approvals.path)) ?? [], [])
    }

    func testAPresenceFileWithNoLockIsRemovedAndDoesNotCount() throws {
        try FileManager.default.createDirectory(at: folders.watching, withIntermediateDirectories: true)
        let stale = folders.watching.appendingPathComponent("\(ClaudeApprovalsTests.conversation).99999")
        FileManager.default.createFile(atPath: stale.path, contents: nil)
        XCTAssertFalse(folders.isWatched(ClaudeApprovalsTests.conversation))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
    }

    func testTheFirstAnswerWinsAndALateOneIsRefused() {
        let events = Events()
        let first = ApprovalWatcher(folders: folders) { events.add($0) }
        let second = ApprovalWatcher(folders: folders) { events.add($0) }
        defer { first.stop(); second.stop() }
        first.show(ClaudeApprovalsTests.conversation, .watch)
        second.show(ClaudeApprovalsTests.conversation, .list)
        eventually("presence") { folders.isWatched(ClaudeApprovalsTests.conversation) }
        let hook = hook()
        let result = start(hook)
        eventually("both watchers got the offer") { events.opened.count == 2 }
        XCTAssertEqual(events.opened.first?.payload, ClaudeApprovalsTests.payload())
        let won = expectation(description: "won"), refused = expectation(description: "refused")
        first.answer(hook.id, request: nil, decision: "{\"a\":1}") { XCTAssertEqual($0, .won); won.fulfill() }
        wait(for: [won, result], timeout: 5)
        XCTAssertEqual(result.decision, "{\"a\":1}")
        eventually("both watchers heard it closed by chat") { events.closed.filter { $0.by == .chat }.count == 2 }
        second.answer(hook.id, request: nil, decision: "{}") { XCTAssertEqual($0, .init(refusal: .answered)); refused.fulfill() }
        let unknown = expectation(description: "unknown")
        second.answer("ffffffff", request: nil, decision: "{}") { XCTAssertEqual($0, .init(refusal: .unknown)); unknown.fulfill() }
        wait(for: [refused, unknown], timeout: 2)
    }

    func testTheWinningAnswerIsInTheRequestLedgerForAResend() throws {
        let paths = MuxifyPaths(environment: ["XDG_STATE_HOME": root.path], home: root.path)
        let watcher = ApprovalWatcher(folders: folders) { _ in }
        defer { watcher.stop() }
        watcher.show(ClaudeApprovalsTests.conversation, .watch)
        eventually("presence") { folders.isWatched(ClaudeApprovalsTests.conversation) }
        let hook = hook(ledger: RequestLedger(paths: paths))
        let result = start(hook)
        eventually("offer") { watcher.offer(hook.id) != nil }
        let request = RequestID("3f2b8c1e-7a4d-4e9b-9c0a-5d6e7f8a9b0c")!
        watcher.answer(hook.id, request: request, decision: "{}") { _ in }
        wait(for: [result], timeout: 5)
        XCTAssertEqual(try RequestLedger(paths: paths).lookup(PendingRequest(answer: request, approval: hook.id)), .replay(RequestReply(stdout: "")))
    }

    func testTheHookReturnsWhenTheLastWatcherLeaves() {
        let events = Events()
        let watcher = ApprovalWatcher(folders: folders) { events.add($0) }
        watcher.show(ClaudeApprovalsTests.conversation, .watch)
        eventually("presence") { folders.isWatched(ClaudeApprovalsTests.conversation) }
        let result = start(hook())
        eventually("offer") { events.opened.count == 1 }
        let left = Date()
        watcher.show(ClaudeApprovalsTests.conversation, nil)
        wait(for: [result], timeout: 2)
        XCTAssertNil(result.decision)
        XCTAssertLessThan(Date().timeIntervalSince(left), 1)
        XCTAssertFalse(folders.isWatched(ClaudeApprovalsTests.conversation))
        watcher.stop()
    }

    func testAChangeToListReleasesTheHookAndClosesByTerminal() {
        let events = Events()
        let watcher = ApprovalWatcher(folders: folders) { events.add($0) }
        defer { watcher.stop() }
        watcher.show(ClaudeApprovalsTests.conversation, .watch)
        eventually("presence") { folders.isWatched(ClaudeApprovalsTests.conversation) }
        let result = start(hook())
        eventually("offer") { events.opened.count == 1 }
        watcher.show(ClaudeApprovalsTests.conversation, .list)
        wait(for: [result], timeout: 2)
        XCTAssertNil(result.decision)
        eventually("closed by terminal") { events.closed.map(\.by) == [.terminal] }
    }

    func testATerminalAnswerClosesTheApprovalAndTheHookReturnsNoDecision() {
        let events = Events()
        let watcher = ApprovalWatcher(folders: folders) { events.add($0) }
        defer { watcher.stop() }
        watcher.show(ClaudeApprovalsTests.conversation, .watch)
        eventually("presence") { folders.isWatched(ClaudeApprovalsTests.conversation) }
        let hook = hook()
        let result = start(hook)
        eventually("offer") { events.opened.count == 1 }
        watcher.closeByTerminal(hook.id)
        wait(for: [result], timeout: 2)
        XCTAssertNil(result.decision)
        eventually("closed by terminal") { events.closed.map(\.by) == [.terminal] }
        let stale = expectation(description: "stale")
        watcher.answer(hook.id, request: nil, decision: "{}") { XCTAssertEqual($0, .init(refusal: .stale)); stale.fulfill() }
        wait(for: [stale], timeout: 2)
    }

    func testNoWatcherJoinsWithinTheLimitSoTheHookReturns() throws {
        // A presence that nobody serves: a lock held by this test, with no watcher behind it.
        try FileManager.default.createDirectory(at: folders.watching, withIntermediateDirectories: true)
        let path = folders.watching.appendingPathComponent("\(ClaudeApprovalsTests.conversation).1").path
        let descriptor = open(path, O_RDWR | O_CREAT, 0o600)
        XCTAssertEqual(flock(descriptor, LOCK_EX), 0)
        defer { close(descriptor) }
        let result = start(hook())
        wait(for: [result], timeout: 3)
        XCTAssertNil(result.decision)
        XCTAssertEqual(result.seconds, ApprovalHook.joinLimit, accuracy: 0.5)
    }

    func testTheHookEndsBeforeItsDeadlineWithTimeout() {
        let events = Events()
        let watcher = ApprovalWatcher(folders: folders) { events.add($0) }
        defer { watcher.stop() }
        watcher.show(ClaudeApprovalsTests.conversation, .watch)
        eventually("presence") { folders.isWatched(ClaudeApprovalsTests.conversation) }
        let result = start(hook(timeout: 2))
        wait(for: [result], timeout: 4)
        XCTAssertNil(result.decision)
        XCTAssertEqual(result.seconds, 1, accuracy: 0.5)
        eventually("closed by timeout") { events.closed.map(\.by) == [.timeout] }
    }
}
