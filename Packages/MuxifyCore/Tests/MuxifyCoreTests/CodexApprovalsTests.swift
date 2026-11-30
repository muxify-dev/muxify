import XCTest
@testable import MuxifyCore

final class CodexApprovalsTests: XCTestCase {
    static let conversation = "019acd2f-4b1e-7c3a-9d2e-5f6a7b8c9d0e"

    /// The shape of a Codex `PermissionRequest` payload for a shell command, from the Codex hooks documentation: the common
    /// fields, `turn_id`, `tool_name` and `tool_input.command`, and `tool_input.description` when Codex has a reason.
    static func payload(command: String = "touch c3", description: String? = "Make the file c3") -> JSONValue {
        var input: [String: JSONValue] = ["command": .string(command)]
        if let description { input["description"] = .string(description) }
        return .object(["session_id": .string(conversation), "turn_id": .string("019acd30-0000-7000-8000-000000000001"),
                        "transcript_path": .string("/codex/sessions/rollout-\(conversation).jsonl"), "cwd": .string("/work"),
                        "hook_event_name": .string("PermissionRequest"), "model": .string("gpt-5"), "tool_name": .string("Bash"),
                        "tool_input": .object(input)])
    }

    /// The `request_user_input` call that Codex wrote in the run of issue 10 (`runs/codex10-124520`), as the decoder makes it.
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
        XCTAssertEqual(approval.body, "Make the file c3")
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

    func testTheCallIsTheLastCallWithNoOutputWhenItRunsTheCommand() {
        let entries = [
            entry(0, .user, "Make c3"),
            entry(1, .toolCall, tool: "exec_command", #"{"cmd":"touch c3"}"#, call: "call_1"),
            entry(2, .toolResult, tool: "exec_command", "", call: "call_1"),
            entry(3, .toolCall, tool: "exec_command", #"{"cmd":"touch c3","sandbox_permissions":"require_escalated"}"#, call: "call_2"),
        ]
        XCTAssertEqual(CodexApprovals.approval(id: "a", payload: Self.payload(), entries: entries)?.call, "call_2")
        XCTAssertNil(CodexApprovals.approval(id: "a", payload: Self.payload(command: "rm c3"), entries: entries)?.call,
                     "the last open call runs another command")
        XCTAssertNil(CodexApprovals.approval(id: "a", payload: Self.payload(), entries: Array(entries.prefix(3)))?.call,
                     "the only call that runs it has its output")
        // Codex's code mode runs the command from the text of an `exec` call.
        let code = entry(4, .toolCall, tool: "exec", #"const r = await tools.exec_command({cmd: "touch \"c 3\""});"#, call: "call_3")
        XCTAssertEqual(CodexApprovals.approval(id: "a", payload: Self.payload(command: #"touch "c 3""#), entries: entries + [code])?.call, "call_3")
    }

    func testAQuestionInTheTailIsAReadOnlyApprovalUntilTheNextUserInput() throws {
        let call = entry(1, .toolCall, tool: "request_user_input", Self.questionArguments, call: "call_q")
        let asked = [entry(0, .user, "Ask me"), call]
        let question = try XCTUnwrap(CodexApprovals.questions(in: asked).first)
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
        XCTAssertEqual(CodexApprovals.questions(in: [asked[0], async]).map(\.id), [question.id])
        XCTAssertEqual(CodexApprovals.questions(in: asked + [entry(2, .toolResult, tool: "request_user_input", "Red", call: "call_q")]), [])
        XCTAssertEqual(CodexApprovals.questions(in: asked + [entry(2, .user, "Red")]), [], "the next user input closes it")
        XCTAssertEqual(CodexApprovals.questions(in: [entry(0, .toolCall, tool: "exec_command", "{}", call: "c")]), [])
    }

    func testSeveralQuestionsAreCountedInTheTitle() throws {
        let two = #"{"questions":[{"question":"Which colour?","options":[{"label":"Red"}]},{"question":"Which size?","options":[]}]}"#
        let question = try XCTUnwrap(CodexApprovals.questions(in: [entry(0, .toolCall, tool: "request_user_input", two, call: "c")]).first)
        XCTAssertEqual(question.title, "Codex asks 2 questions")
        XCTAssertEqual(question.body, "Which colour?\n• Red\n\nWhich size?")
    }
}
