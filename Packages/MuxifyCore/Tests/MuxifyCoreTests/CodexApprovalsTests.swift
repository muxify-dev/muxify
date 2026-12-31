import MuxifyTestSupport
import XCTest
@testable import MuxifyCore

final class CodexApprovalsTests: XCTestCase {
    static let conversation = "019acd2f-4b1e-7c3a-9d2e-5f6a7b8c9d0e"

    /// The `PermissionRequest` payload that Codex 0.170.0 gave the hook for an escalated `touch c3` in the probe of desktop
    /// issue 09, with the ids and paths changed. `tool_input.description` is the justification that the model gave.
    static func payload(command: String = "touch c3", description: String? = "May I create the requested c3 file in the current folder?") -> JSONValue {
        var input: [String: JSONValue] = ["command": .string(command)]
        if let description { input["description"] = .string(description) }
        return .object(["session_id": .string(conversation), "turn_id": .string("019acd30-0000-7000-8000-000000000001"),
                        "transcript_path": .string("/codex/sessions/rollout-\(conversation).jsonl"), "cwd": .string("/work"),
                        "hook_event_name": .string("PermissionRequest"), "model": .string("gpt-6-luna"),
                        "permission_mode": .string("default"), "tool_name": .string("Bash"),
                        "tool_input": .object(input)])
    }

    /// The `request_user_input` call that Codex wrote in the run of issue 10 (`runs/codex10-124520`), as the decoder makes it.
    /// The probe of desktop issue 09 got the same tool and the same arguments.
    static let questionArguments = #"{"questions":[{"header":"Colour","id":"colour","options":[{"description":"Choose red.","label":"Red"},{"description":"Choose blue.","label":"Blue"}],"question":"Which colour?"}]}"#

    private func entry(_ index: Int, _ role: Entry.Role, tool: String? = nil, _ text: String = "", call: String? = nil) -> Entry {
        Entry(index: index, at: nil, role: role, tool: tool, text: text, call: call, turn: 1)
    }

    private func decide(option: String?, answers: [String: [String]]? = nil, text: String? = nil) -> ApprovalDecision? {
        CodexApprovals.decision(for: ApprovalAnswer(request: nil, approval: "a", option: option, answers: answers, text: text),
                                payload: Self.payload())
    }

    func testACommandPayloadBecomesABlockedToolApproval() throws {
        let approval = try XCTUnwrap(CodexApprovals.approval(id: "0a1b2c3d", payload: Self.payload(), entries: []))
        XCTAssertEqual(approval.kind, .tool)
        XCTAssertEqual(approval.title, "Run `touch c3`?")
        XCTAssertEqual(approval.body, "May I create the requested c3 file in the current folder?")
        XCTAssertEqual(approval.terminal, .blocked, "the Codex terminal shows no dialog while the hook waits")
        XCTAssertEqual(approval.options.map(\.id), ["allow", "deny", "terminal"])
        XCTAssertEqual(approval.options.map(\.label), ["Allow", "Deny…", "Answer in Terminal"])
        XCTAssertEqual(approval.options.first { $0.id == "deny" }?.takesText, true)
        XCTAssertEqual(approval.options.first { $0.id == "terminal" }?.toTerminal, true)
        XCTAssertTrue(approval.questions.isEmpty)
        XCTAssertNil(CodexApprovals.approval(id: "a", payload: .object(["hook_event_name": .string("PreToolUse")]), entries: []))
    }

    func testALongCommandShowsWholeInTheBody() throws {
        let command = "printf '%s\\n' one two\nls -la"
        let approval = try XCTUnwrap(CodexApprovals.approval(id: "a", payload: Self.payload(command: command, description: nil), entries: []))
        XCTAssertEqual(approval.title, "Run `printf '%s\\n' one two`?")
        XCTAssertEqual(approval.body, command)
    }

    func testAnswersBecomeTheHookOutputs() {
        XCTAssertEqual(decide(option: "allow"), .decide(#"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#))
        XCTAssertEqual(decide(option: "deny", text: " Use mktemp "),
                       .decide(#"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"Use mktemp"}}}"#))
        XCTAssertEqual(decide(option: "deny"),
                       .decide(#"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"The user denied this in the Chat View."}}}"#))
        XCTAssertEqual(decide(option: "terminal"), .toTerminal)
        XCTAssertNil(decide(option: "always"), "Codex takes no updatedPermissions")
        XCTAssertNil(decide(option: nil, answers: ["0": ["0"]]))
        XCTAssertNil(decide(option: "allow", text: "x"), "allow takes no text")
    }

    func testTheCallIsAnOpenCallThatRunsTheCommand() {
        let entries = [
            entry(0, .user, "Make c3"),
            entry(1, .toolCall, tool: "exec_command", #"{"cmd":"touch c3"}"#, call: "call_1"),
            entry(2, .toolResult, tool: "exec_command", "", call: "call_1"),
            entry(3, .toolCall, tool: "exec_command", #"{"cmd":"touch c3","sandbox_permissions":"require_escalated"}"#, call: "call_2"),
        ]
        XCTAssertEqual(CodexApprovals.approval(id: "a", payload: Self.payload(), entries: entries)?.call, "call_2")
        XCTAssertNil(CodexApprovals.approval(id: "a", payload: Self.payload(command: "rm c3"), entries: entries)?.call,
                     "no open call runs the command")
        XCTAssertNil(CodexApprovals.approval(id: "a", payload: Self.payload(), entries: Array(entries.prefix(3)))?.call,
                     "the only call that runs it has its output")
        // Codex's code mode runs the command from the text of an `exec` call.
        let code = entry(4, .toolCall, tool: "exec", #"const r = await tools.exec_command({cmd: "touch \"c 3\""});"#, call: "call_3")
        XCTAssertEqual(CodexApprovals.approval(id: "a", payload: Self.payload(command: #"touch "c 3""#), entries: entries + [code])?.call, "call_3")
    }

    func testTheCallRunsExactlyTheCommandAndIsTheNewestOpenCallThatDoes() {
        func call(_ command: String, _ entries: [Entry]) -> String? {
            CodexApprovals.approval(id: "a", payload: Self.payload(command: command), entries: entries)?.call
        }
        let make = entry(1, .toolCall, tool: "exec_command", #"{"cmd":"make"}"#, call: "call_a")
        let makeTest = entry(2, .toolCall, tool: "exec_command", #"{"cmd":"make test"}"#, call: "call_b")
        XCTAssertEqual(call("make", [make, makeTest]), "call_a",
                       "the asking call is not the last open call, and the last one runs a longer command")
        XCTAssertEqual(call("make test", [make, makeTest]), "call_b")
        let other = entry(3, .toolCall, tool: "exec_command", #"{"cmd":"cat /Users/x/tools","tty":false}"#, call: "call_c")
        XCTAssertNil(call("ls", [other]), "ls is only a part of other text in the call's input")
        XCTAssertNil(call("make", [entry(1, .toolCall, tool: "exec_command", #"{"cmd":"echo make"}"#, call: "call_d")]))
        let again = entry(4, .toolCall, tool: "exec_command", #"{"cmd":"make"}"#, call: "call_e")
        XCTAssertEqual(call("make", [make, makeTest, again]), "call_e", "the newest open call that runs the command")
        // The shell tool gives the command as an argv array.
        let argv = entry(5, .toolCall, tool: "shell", #"{"command":["touch","c3"],"workdir":"/work"}"#, call: "call_f")
        XCTAssertEqual(call("touch c3", [argv]), "call_f")
    }

    func testAQuestionInTheTailIsAReadOnlyApprovalUntilTheNextUserInput() throws {
        let call = entry(1, .toolCall, tool: "request_user_input", Self.questionArguments, call: "call_q")
        let asked = [entry(0, .user, "Ask me"), call]
        let question = try XCTUnwrap(CodexApprovals.questions(in: asked, markers: []).first)
        XCTAssertEqual(question.kind, .question)
        XCTAssertEqual(question.title, "Codex asks")
        XCTAssertEqual(question.body, "Which colour?\n• Red: Choose red.\n• Blue: Choose blue.")
        XCTAssertEqual(question.call, "call_q")
        XCTAssertEqual(question.terminal, .live, "Codex shows the question in its terminal")
        XCTAssertEqual(question.options.map(\.id), ["terminal"], "a Codex question is answered in its terminal only")
        XCTAssertEqual(question.options.first?.toTerminal, true)
        XCTAssertTrue(question.questions.isEmpty, "no picks: a hook cannot answer a Codex question")
        XCTAssertTrue(CodexApprovals.isQuestion(question.id))
        XCTAssertFalse(CodexApprovals.isQuestion("0a1b2c3d"))

        let async = entry(1, .toolCall, tool: "request_user_input_async", Self.questionArguments, call: "call_q")
        XCTAssertEqual(CodexApprovals.questions(in: [asked[0], async], markers: []).map(\.id), [question.id])
        XCTAssertEqual(CodexApprovals.questions(in: asked + [entry(2, .toolResult, tool: "request_user_input", "Red", call: "call_q")], markers: []), [])
        XCTAssertEqual(CodexApprovals.questions(in: asked + [entry(2, .user, "Red")], markers: []), [], "the next user input closes it")
        XCTAssertEqual(CodexApprovals.questions(in: [entry(0, .toolCall, tool: "exec_command", "{}", call: "c")], markers: []), [])
    }

    func testAnAbortedTurnAfterTheQuestionClosesIt() {
        let asked = [entry(0, .user, "Ask me"), entry(1, .toolCall, tool: "request_user_input", Self.questionArguments, call: "call_q")]
        XCTAssertEqual(CodexApprovals.questions(in: asked, markers: [Marker(before: 2, kind: .aborted)]), [],
                       "Esc in the terminal ended the turn, and Codex asks no more")
        XCTAssertEqual(CodexApprovals.questions(in: asked, markers: [Marker(before: 1, kind: .aborted)]).map(\.call), ["call_q"],
                       "a turn that ended before the question does not close it")
        XCTAssertEqual(CodexApprovals.questions(in: asked, markers: [Marker(before: 2, kind: .compacted)]).map(\.call), ["call_q"])
    }

    func testSeveralQuestionsAreCountedInTheTitle() throws {
        let two = #"{"questions":[{"question":"Which colour?","options":[{"label":"Red"}]},{"question":"Which size?","options":[]}]}"#
        let question = try XCTUnwrap(CodexApprovals.questions(in: [entry(0, .toolCall, tool: "request_user_input", two, call: "c")], markers: []).first)
        XCTAssertEqual(question.title, "Codex asks 2 questions")
        XCTAssertEqual(question.body, "Which colour?\n• Red\n\nWhich size?")
    }
}

/// The feed as the watcher of a Codex Pane: the Pane of an Approval comes from its conversation, through the join of the
/// Codex reports and the Pane titles, never from the Pane that the hook ran in.
final class CodexFeedApprovalTests: XCTestCase {
    private static let conversation = CodexApprovalsTests.conversation
    /// The conversation of the other Codex Pane, whose `TMUX_PANE` the Codex daemon gives its hooks.
    private static let other = "019acd2f-4b1e-7c3a-9d2e-000000000002"
    private var roots: TranscriptRoots!
    private var folders: ApprovalFolders!
    private var paths: MuxifyPaths!
    private var transcript: URL!

    override func setUpWithError() throws {
        // A short name keeps the socket path under its limit of 104 bytes.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mxc-" + UUID().uuidString.prefix(8), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        roots = TranscriptRoots(environment: [:], home: root)
        paths = MuxifyPaths(environment: ["XDG_STATE_HOME": root.appendingPathComponent("s").path], home: root.path)
        folders = ApprovalFolders(root: root.appendingPathComponent("r"))
        transcript = roots.codex.appendingPathComponent("2026/11/30/rollout-2026-11-30T09-00-00-\(Self.conversation).jsonl")
        try FileManager.default.createDirectory(at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
        try append(#"{"timestamp":"2026-11-30T09:00:00.000Z","type":"event_msg","payload":{"type":"task_started","turn_id":"t1"}}"#,
                   #"{"timestamp":"2026-11-30T09:00:00.100Z","type":"event_msg","payload":{"type":"user_message","message":"run touch c3"}}"#,
                   #"{"timestamp":"2026-11-30T09:00:01.000Z","type":"response_item","payload":{"type":"function_call","name":"exec_command","arguments":"{\"cmd\":\"touch c3\",\"sandbox_permissions\":\"require_escalated\"}","call_id":"call_c3"}}"#)
    }

    private func append(_ lines: String...) throws {
        if !FileManager.default.fileExists(atPath: transcript.path) { FileManager.default.createFile(atPath: transcript.path, contents: nil) }
        let handle = try FileHandle(forWritingTo: transcript)
        defer { try? handle.close() }
        handle.seekToEndOfFile()
        handle.write(Data(lines.map { $0 + "\n" }.joined().utf8))
    }

    /// Two Codex Panes as the snapshot reads them: each TUI's title holds its conversation, and the reports give the rest.
    /// `status` is the Status of the conversation's report; nil as after a resume, where `SessionStart` gives none.
    private func feed(status: String? = "blocked") -> ConversationFeed {
        func pane(_ id: String, title: String) -> String {
            ["P", id, "@1", "codex", "", "", "0", "", "0", "1", "/work", title, "/dev/ttys001"].joined(separator: Tmux.separator)
        }
        func report(_ conversation: String, transcript: String) -> String {
            let json: [String: Any] = ["version": 1, "conversation": conversation, "status": status ?? NSNull(), "transcript": transcript]
            return "D" + Tmux.separator + String(decoding: try! JSONSerialization.data(withJSONObject: json), as: UTF8.self)
        }
        let snapshot = Tmux.parseSnapshot([
            pane("%1", title: String(Self.other.prefix(29)) + "... | codex"),
            pane("%2", title: String(Self.conversation.prefix(29)) + "... | codex"),
            report(Self.other, transcript: ""), report(Self.conversation, transcript: transcript.path),
        ].joined(separator: "\n"))
        precondition(snapshot.panes.map(\.agentConversation) == [Self.other, Self.conversation], "the join names each Pane's conversation")
        let feed = ConversationFeed(roots: roots, approvals: folders, ledger: paths)
        feed.update(snapshot)
        addTeardownBlock { feed.stop() }
        return feed
    }

    private final class Received: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [ConversationItem] = []
        func add(_ items: [ConversationItem]) { lock.lock(); stored += items; lock.unlock() }
        var items: [ConversationItem] { lock.lock(); defer { lock.unlock() }; return stored }
        var approvals: [Approval] { items.compactMap { if case .approval(let approval) = $0 { approval } else { nil } } }
        var closed: [ApprovalClosed] { items.compactMap { if case .approvalClosed(let closed) = $0 { closed } else { nil } } }
        var lastHead: ConversationHead? { items.compactMap { if case .head(let head) = $0 { head } else { nil } }.last }
    }

    private func subscribe(_ feed: ConversationFeed, pane: String = "%2", watch: Bool) -> Received {
        let received = Received()
        let subscription = feed.subscribe(.pane(pane), after: nil, have: nil, approvals: true, watch: watch) { received.add($0) }
        addTeardownBlock { subscription.cancel() }
        return received
    }

    private func hook() -> (ApprovalHook, ApprovalRendezvousTests.ResultBox) {
        let payload = try! JSONEncoder().encode(CodexApprovalsTests.payload())
        let hook = ApprovalHook(agent: .codex, payload: payload, timeout: 600, folders: folders, ledger: paths, joinLimit: longerThanEveryWait)!
        return (hook, ApprovalRendezvousTests.start(hook))
    }

    func testAnApprovalMapsToThePaneOfItsConversationAndNotToThePaneTheHookRanIn() throws {
        let feed = feed()
        let mine = subscribe(feed, watch: true), daemons = subscribe(feed, pane: "%1", watch: true)
        eventually("watched") { folders.holdsPresence(Self.conversation) && folders.holdsPresence(Self.other) }
        let (hook, result) = hook()
        eventually("the Approval on its conversation's Pane") { mine.lastHead?.approvals == [hook.id] }
        let approval = try XCTUnwrap(mine.approvals.last)
        XCTAssertEqual(approval.title, "Run `touch c3`?")
        XCTAssertEqual(approval.terminal, .blocked)
        XCTAssertEqual(approval.call, "call_c3", "the last open call runs the command")
        XCTAssertTrue(daemons.approvals.isEmpty, "the Pane of another conversation got the Approval")
        XCTAssertEqual(daemons.lastHead?.approvals, [])
        // The watchers leave at the end of the test, and the hook gives the Approval back.
        _ = result
    }

    func testAllowAnswersTheHookAndAnswerHereFromAListingTerminalViewReleasesIt() async throws {
        let feed = feed()
        let watching = subscribe(feed, watch: true), listing = subscribe(feed, watch: false)
        await eventually("watched") { folders.holdsPresence(Self.conversation) }
        var (hook, result) = hook()
        await eventually("the Approval") { watching.lastHead?.approvals == [hook.id] && listing.lastHead?.approvals == [hook.id] }
        let won = try await feed.answer(ApprovalAnswer(request: nil, approval: hook.id, option: "allow"))
        XCTAssertEqual(won, .won)
        await fulfillment(of: [result], timeout: 5)
        XCTAssertEqual(result.decision, #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#)
        let allowed = hook.id
        await eventually("Allow did not close the card by chat") { watching.closed == [ApprovalClosed(id: allowed, by: .chat)] }

        (hook, result) = self.hook()
        await eventually("the second Approval") { listing.lastHead?.approvals == [hook.id] }
        do {
            _ = try await feed.answer(ApprovalAnswer(request: nil, approval: hook.id, option: "always"))
            XCTFail("a Codex Approval took Always allow")
        } catch ConversationFeedError.invalidAnswer {}
        // "Answer here" on a Terminal View: the option that gives the Approval back to the terminal.
        let here = try await feed.answer(ApprovalAnswer(request: nil, approval: hook.id, option: "terminal"))
        XCTAssertEqual(here, .won)
        await fulfillment(of: [result], timeout: 5)
        XCTAssertNil(result.decision, "the dialog goes back to the terminal")
        await eventually("closed by terminal") { listing.closed.last == ApprovalClosed(id: hook.id, by: .terminal) }
    }

    func testOnlyTheOutputOfTheAskingCallReleasesTheHook() async throws {
        let feed = feed()
        let watching = subscribe(feed, watch: true)
        await eventually("watched") { folders.holdsPresence(Self.conversation) }
        let (hook, result) = hook()
        await eventually("the Approval") { watching.approvals.last?.call == "call_c3" }
        func call(_ id: String, _ command: String) -> String {
            #"{"type":"response_item","payload":{"type":"function_call","name":"exec_command","arguments":"{\"cmd\":\"\#(command)\"}","call_id":"\#(id)"}}"#
        }
        func output(_ id: String) -> String { #"{"type":"response_item","payload":{"type":"function_call_output","call_id":"\#(id)","output":"done"}}"# }
        func sent(_ id: String, _ role: Entry.Role) async {
            await eventually("the Entry of \(id)") {
                watching.items.contains { if case .entry(let sent) = $0 { sent.entry.call == id && sent.entry.role == role } else { false } }
            }
        }
        // Codex runs the same command again in a later call while the first one asks.
        try append(call("call_again", "touch c3"))
        await sent("call_again", .toolCall)
        XCTAssertEqual(watching.approvals.last?.call, "call_c3", "a later call took the Approval")
        // A longer command that starts with the asked one, and an open call after it, run and end.
        try append(call("call_longer", "touch c3 c4"), call("call_pwd", "pwd"))
        await sent("call_pwd", .toolCall)
        try append(output("call_again"), output("call_longer"))
        await sent("call_longer", .toolResult)
        XCTAssertEqual(watching.approvals.last?.call, "call_c3", "another call took the Approval")
        XCTAssertEqual(watching.lastHead?.approvals, [hook.id], "the output of another call closed the Approval")
        XCTAssertEqual(result.seconds, .infinity, "the output of another call released the hook")

        try append(output("call_c3"))
        await fulfillment(of: [result], timeout: 5)
        XCTAssertNil(result.decision, "the terminal answered the asking call")
        await eventually("closed by terminal") { watching.closed == [ApprovalClosed(id: hook.id, by: .terminal)] }
    }

    func testAQuestionCallInTheTailIsAReadOnlyApprovalThatNoHookHolds() async throws {
        let feed = feed()
        let watching = subscribe(feed, watch: true), listing = subscribe(feed, watch: false)
        await eventually("watched") { folders.holdsPresence(Self.conversation) }
        try append(#"{"timestamp":"2026-11-30T09:00:02.000Z","type":"response_item","payload":{"type":"function_call_output","call_id":"call_c3","output":"done"}}"#,
                   #"{"timestamp":"2026-11-30T09:00:03.000Z","type":"response_item","payload":{"type":"function_call","name":"request_user_input_async","arguments":"{\"questions\":[{\"header\":\"Colour\",\"id\":\"colour\",\"question\":\"Which colour?\",\"options\":[{\"label\":\"Red\",\"description\":\"Choose red.\"},{\"label\":\"Blue\",\"description\":\"Choose blue.\"}]}]}","call_id":"call_q"}}"#)
        await eventually("the question") { watching.approvals.count == 1 && listing.approvals.count == 1 }
        let question = try XCTUnwrap(watching.approvals.first)
        XCTAssertEqual(question.kind, .question)
        XCTAssertEqual(question.options.map(\.id), ["terminal"])
        XCTAssertEqual(watching.lastHead?.approvals, [question.id])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folders.approvals.path), [], "no hook waits for it")
        do {
            _ = try await feed.answer(ApprovalAnswer(request: nil, approval: question.id, option: nil, answers: ["0": ["0"]]))
            XCTFail("a hook cannot answer a Codex question")
        } catch ConversationFeedError.invalidAnswer {}
        let toTerminal = try await feed.answer(ApprovalAnswer(request: nil, approval: question.id, option: "terminal"))
        XCTAssertEqual(toTerminal, .won, "Answer in Terminal only shows the terminal")

        let unknown = try await feed.answer(ApprovalAnswer(request: nil, approval: "question-call_c3", option: "terminal"))
        XCTAssertEqual(unknown, ApprovalAnswerResult(refusal: .unknown), "a call that is no question took the answer")

        try append(#"{"timestamp":"2026-11-30T09:00:09.000Z","type":"event_msg","payload":{"type":"user_message","message":"Red"}}"#)
        await eventually("closed at the next user input") { watching.closed == [ApprovalClosed(id: question.id, by: .terminal)] }
        XCTAssertEqual(watching.lastHead?.approvals, [])
        XCTAssertEqual(listing.closed, [ApprovalClosed(id: question.id, by: .terminal)])
        let late = try await feed.answer(ApprovalAnswer(request: nil, approval: question.id, option: "terminal"))
        XCTAssertEqual(late, ApprovalAnswerResult(refusal: .stale), "a closed question took the answer")
    }

    private static let questionCall = #"{"timestamp":"2026-11-30T09:00:03.000Z","type":"response_item","payload":{"type":"function_call","name":"request_user_input_async","arguments":"{\"questions\":[{\"question\":\"Which colour?\",\"options\":[{\"label\":\"Red\"}]}]}","call_id":"call_q"}}"#
    private static let c3Output = #"{"timestamp":"2026-11-30T09:00:02.000Z","type":"response_item","payload":{"type":"function_call_output","call_id":"call_c3","output":"done"}}"#
    private static let aborted = #"{"timestamp":"2026-11-30T09:00:05.000Z","type":"event_msg","payload":{"type":"turn_aborted","reason":"interrupted"}}"#

    /// The question's card shows its text, and the output of the question's call, which Codex writes when the terminal
    /// answered, closes the card.
    func testTheOutputOfTheQuestionsCallClosesItsCard() async throws {
        let feed = feed()
        let watching = subscribe(feed, watch: true)
        await eventually("watched") { folders.holdsPresence(Self.conversation) }
        try append(Self.c3Output, Self.questionCall)
        await eventually("the question") { watching.approvals.count == 1 }
        let question = try XCTUnwrap(watching.approvals.first)
        XCTAssertTrue(question.body.contains("Which colour?"), "the card does not show the question: \(question.body)")
        try append(#"{"timestamp":"2026-11-30T09:00:04.000Z","type":"response_item","payload":{"type":"function_call_output","call_id":"call_q","output":"Red"}}"#)
        await eventually("the call's output did not close the question") { watching.closed == [ApprovalClosed(id: question.id, by: .terminal)] }
        XCTAssertEqual(watching.lastHead?.approvals, [])
    }

    func testEscInTheTerminalClosesTheQuestion() async throws {
        let feed = feed()
        let watching = subscribe(feed, watch: true)
        await eventually("watched") { folders.holdsPresence(Self.conversation) }
        try append(Self.c3Output, Self.questionCall)
        await eventually("the question") { watching.approvals.count == 1 }
        let question = try XCTUnwrap(watching.approvals.first)
        // Esc ends the turn: Codex writes that the turn was aborted, and no output for the call.
        try append(Self.aborted)
        await eventually("closed at the aborted turn") { watching.closed == [ApprovalClosed(id: question.id, by: .terminal)] }
        XCTAssertEqual(watching.lastHead?.approvals, [])
    }

    func testAResumedConversationThatEndedOnAnAbortedQuestionShowsNoCardAndCanSend() async throws {
        try append(Self.c3Output, Self.questionCall, Self.aborted)
        let feed = feed(status: nil)
        let watching = subscribe(feed, watch: true)
        await eventually("the conversation") { (watching.lastHead?.count ?? 0) > 0 }
        XCTAssertEqual(watching.approvals, [], "a question that Codex no longer asks shows a card")
        let head = try XCTUnwrap(watching.lastHead)
        // The Chat View sends when the head has no Approval and no blocked Status (ChatSendBlock).
        XCTAssertEqual(head.approvals, [], "the question still holds Send")
        XCTAssertNotEqual(head.status, .blocked)
    }
}
