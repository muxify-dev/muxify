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

    /// The shape of a Claude Code 2.1.332 `PermissionRequest` payload for a plan: Claude Code puts the plan file's text in.
    static func planPayload(plan: String = "1. Make the file x") -> JSONValue {
        .object(["session_id": .string(conversation), "hook_event_name": .string("PermissionRequest"), "tool_name": .string("ExitPlanMode"),
                 "tool_input": .object(["plan": .string(plan), "planFilePath": .string("/tmp/plans/x.md")]), "permission_mode": .string("plan")])
    }

    /// The shape of a Claude Code 2.1.332 `PermissionRequest` payload for `AskUserQuestion`: one question, or with
    /// `several` a second question that takes more than one label.
    static func questionPayload(several: Bool = false) -> JSONValue {
        func option(_ label: String) -> JSONValue { .object(["label": .string(label), "description": .string(label + " paint")]) }
        var questions: [JSONValue] = [.object(["question": .string("Which colour?"), "header": .string("Colour"),
                                               "options": .array(["Red", "Green", "Blue"].map(option)), "multiSelect": .bool(false)])]
        if several {
            questions.append(.object(["question": .string("Which sizes?"), "header": .string("Sizes"),
                                      "options": .array(["Small", "Medium", "Large"].map(option)), "multiSelect": .bool(true)]))
        }
        return .object(["session_id": .string(conversation), "hook_event_name": .string("PermissionRequest"),
                        "tool_name": .string("AskUserQuestion"), "tool_input": .object(["questions": .array(questions)]),
                        "permission_mode": .string("default")])
    }

    private func decide(_ payload: JSONValue, option: String? = nil, answers: [String: [String]]? = nil, other: [String: String]? = nil,
                        text: String? = nil) -> ApprovalDecision? {
        ClaudeApprovals.decision(for: ApprovalAnswer(request: nil, approval: "a", option: option, answers: answers, other: other, text: text),
                                 payload: payload)
    }

    /// The `answers` of the hook's output for `answer`, nil when it does not answer.
    private func answers(_ payload: JSONValue, _ picks: [String: [String]]? = nil, other: [String: String]? = nil) throws -> JSONValue? {
        guard case .decide(let output) = decide(payload, answers: picks, other: other) else { return nil }
        return try JSONDecoder().decode(JSONValue.self, from: Data(output.utf8))["hookSpecificOutput"]?["decision"]?["updatedInput"]?["answers"]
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
                             threads: [ThreadRef(id: "a12", kind: .claude, title: "Explore the parser")])]
        let approval = ClaudeApprovals.approval(id: "a", payload: Self.payload(agent: "a12"), entries: entries)
        XCTAssertEqual(approval?.thread, ThreadRef(id: "a12", kind: .claude, title: "Explore the parser"))
    }

    /// The outputs that Claude Code took in the run of this issue.
    func testAnswersBecomeTheHookOutputs() {
        let payload = Self.payload()
        XCTAssertEqual(ClaudeApprovals.decision(for: ApprovalAnswer(request: nil, approval: "a", option: "allow", text: nil), payload: payload),
                       .decide(#"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#))
        XCTAssertEqual(ClaudeApprovals.decision(for: ApprovalAnswer(request: nil, approval: "a", option: "deny", text: " Use mktemp instead "), payload: payload),
                       .decide(#"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"Use mktemp instead"}}}"#))
        guard case .decide(let always) = ClaudeApprovals.decision(for: ApprovalAnswer(request: nil, approval: "a", option: "always", text: nil), payload: payload) else {
            return XCTFail("always decides")
        }
        let decoded = try? JSONDecoder().decode(JSONValue.self, from: Data(always.utf8))
        XCTAssertEqual(decoded?["hookSpecificOutput"]?["decision"]?["behavior"], .string("allow"))
        XCTAssertEqual(decoded?["hookSpecificOutput"]?["decision"]?["updatedPermissions"], payload["permission_suggestions"])
        XCTAssertEqual(ClaudeApprovals.decision(for: ApprovalAnswer(request: nil, approval: "a", option: "terminal", text: nil), payload: payload), .toTerminal)
        XCTAssertNil(ClaudeApprovals.decision(for: ApprovalAnswer(request: nil, approval: "a", option: "always", text: nil), payload: Self.payload(suggestions: false)))
        XCTAssertNil(ClaudeApprovals.decision(for: ApprovalAnswer(request: nil, approval: "a", option: "nope", text: nil), payload: payload))
    }

    private func effects(_ suggestions: [JSONValue]) throws -> [String] {
        var payload = Self.payload(suggestions: false)
        if case .object(var fields) = payload {
            fields["permission_suggestions"] = .array(suggestions)
            payload = .object(fields)
        }
        let approval = try XCTUnwrap(ClaudeApprovals.approval(id: "a", payload: payload, entries: []))
        let always = try XCTUnwrap(approval.options.first { $0.id == "always" }, "\"Always allow…\" did not show")
        XCTAssertTrue(approval.options.filter { $0.id != "always" }.allSatisfy { $0.effects.isEmpty }, "an option that changes no setting says it does")
        return always.effects
    }

    /// "Always allow…" sends Claude Code's suggestions back as they came, so the card says what each one changes. The
    /// suggestions of Claude Code 2.1.332 for a Bash call in the project folder, from issue 07's run.
    func testAlwaysAllowSaysWhatEachSuggestionChanges() throws {
        XCTAssertEqual(try effects([
            .object(["type": .string("addDirectories"), "directories": .array([.string("/work/app")]), "destination": .string("session")]),
            .object(["type": .string("setMode"), "mode": .string("acceptEdits"), "destination": .string("session")]),
        ]), ["Allow Claude Code to use `/work/app` for this session", "Allow edits without asking for this session"])
    }

    /// Every kind and place of a permission update in the Claude Code hooks documentation has its words.
    func testEachKindOfSuggestionHasItsWords() throws {
        func rules(_ type: String, _ behavior: String, _ rules: [(String, String?)], _ destination: String) -> JSONValue {
            .object(["type": .string(type), "behavior": .string(behavior), "destination": .string(destination),
                     "rules": .array(rules.map { tool, content in
                         .object(["toolName": .string(tool)].merging(content.map { ["ruleContent": .string($0)] } ?? [:]) { $1 })
                     })])
        }
        func mode(_ mode: String) -> JSONValue { .object(["type": .string("setMode"), "mode": .string(mode), "destination": .string("session")]) }
        XCTAssertEqual(try effects([
            rules("addRules", "allow", [("Bash", "git status:*")], "localSettings"),
            rules("addRules", "allow", [("Bash", "npm test"), ("mcp__github__get_issue", nil)], "projectSettings"),
            rules("addRules", "deny", [("WebFetch", nil)], "userSettings"),
            rules("addRules", "ask", [("Bash", "git push:*")], "session"),
            rules("replaceRules", "allow", [("Read", nil)], "localSettings"),
            rules("replaceRules", "deny", [], "localSettings"),
            rules("removeRules", "allow", [("Bash", "rm:*")], "localSettings"),
            .object(["type": .string("removeDirectories"), "directories": .array([.string("/a"), .string("/b")]), "destination": .string("session")]),
        ]), [
            "Always allow `Bash(git status:*)` in this project, for you",
            "Always allow `Bash(npm test)`, `mcp__github__get_issue` in this project, for everyone",
            "Always deny `WebFetch` in all your projects",
            "Always ask before `Bash(git push:*)` for this session",
            "Make `Read` the only allow rules in this project, for you",
            "Remove all deny rules in this project, for you",
            "Remove the allow rule `Bash(rm:*)` in this project, for you",
            "Stop Claude Code from using `/a`, `/b` for this session",
        ])
        XCTAssertEqual(try effects(["acceptEdits", "default", "manual", "plan", "auto", "dontAsk", "bypassPermissions", "turbo"].map(mode)), [
            "Allow edits without asking for this session",
            "Ask before each tool again for this session",
            "Ask before each tool again for this session",
            "Switch to plan mode, with no edits, for this session",
            "Let a classifier approve each action for this session",
            "Deny each tool that would ask for this session",
            "Skip every permission prompt for this session",
            "Switch to permission mode `turbo` for this session",
        ])
    }

    /// A kind or a place that the documentation does not name shows as it came, never hidden.
    func testAnUnknownSuggestionShowsItsRawKind() throws {
        XCTAssertEqual(try effects([
            .object(["type": .string("grantNetwork"), "hosts": .array([.string("x.dev")]), "destination": .string("session")]),
            .object(["type": .string("setMode"), "mode": .string("acceptEdits"), "destination": .string("cloudSettings")]),
            .object(["mode": .string("acceptEdits")]),
        ]), ["`grantNetwork` for this session", "Allow edits without asking in `cloudSettings`", #"`{"mode":"acceptEdits"}`"#])
    }

    func testNoSuggestionsMeansNoAlwaysAllow() throws {
        let approval = try XCTUnwrap(ClaudeApprovals.approval(id: "a", payload: Self.payload(suggestions: false), entries: []))
        XCTAssertEqual(approval.options.map(\.id), ["allow", "deny", "terminal"])
    }

    func testQuestionPayloadBecomesAQuestionApprovalWithItsQuestions() throws {
        let approval = try XCTUnwrap(ClaudeApprovals.approval(id: "q", payload: Self.questionPayload(several: true), entries: []))
        XCTAssertEqual(approval.kind, .question)
        XCTAssertEqual(approval.title, "Claude Code asks 2 questions")
        XCTAssertEqual(approval.options.map(\.id), ["terminal"])
        XCTAssertEqual(approval.options.first?.label, "Answer in Terminal")
        XCTAssertEqual(approval.questions.map(\.id), ["0", "1"])
        XCTAssertEqual(approval.questions.map(\.text), ["Which colour?", "Which sizes?"])
        XCTAssertEqual(approval.questions.map(\.multi), [false, true])
        XCTAssertEqual(approval.questions.map(\.other), [true, true], "a question does not offer \"Other…\"")
        XCTAssertEqual(approval.questions[0].options.map(\.label), ["Red", "Green", "Blue"])
        XCTAssertEqual(approval.questions[0].options.map(\.id), ["0", "1", "2"])
        XCTAssertEqual(approval.questions[1].options.map(\.description), ["Small paint", "Medium paint", "Large paint"],
                       "an option lost the description that AskUserQuestion gave it")
        XCTAssertEqual(try XCTUnwrap(ClaudeApprovals.approval(id: "q", payload: Self.questionPayload(), entries: [])).title, "Claude Code asks")
    }

    /// Claude Code 2.1.332 took this output in issue 08's run: the input as it came, with `answers` that map each question's
    /// text to its label.
    func testAPickedLabelAnswersTheQuestionWithTheInputAndItsAnswers() {
        XCTAssertEqual(decide(Self.questionPayload(), answers: ["0": ["1"]]), .decide(
            #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow","updatedInput":{"answers":{"Which colour?":"Green"},"questions":[{"header":"Colour","multiSelect":false,"options":[{"description":"Red paint","label":"Red"},{"description":"Green paint","label":"Green"},{"description":"Blue paint","label":"Blue"}],"question":"Which colour?"}]}}}}"#))
    }

    /// Each question needs its picks; only a `multiSelect` question takes more than one, and its labels are joined with ", ".
    func testSeveralQuestionsNeedAPickEachAndOnlyAMultiQuestionTakesMore() throws {
        let payload = Self.questionPayload(several: true)
        guard case .decide(let output) = decide(payload, answers: ["0": ["2"], "1": ["2", "0"]]) else { return XCTFail("the picks did not answer") }
        let decoded = try JSONDecoder().decode(JSONValue.self, from: Data(output.utf8))
        XCTAssertEqual(decoded["hookSpecificOutput"]?["decision"]?["updatedInput"]?["answers"],
                       .object(["Which colour?": .string("Blue"), "Which sizes?": .string("Small, Large")]))
        XCTAssertEqual(decoded["hookSpecificOutput"]?["decision"]?["updatedInput"]?["questions"], payload["tool_input"]?["questions"])
        XCTAssertNil(decide(payload, answers: ["0": ["2"]]), "a question with no pick")
        XCTAssertNil(decide(payload, answers: ["0": ["0", "1"], "1": ["0"]]), "two picks for a question that takes one")
        XCTAssertNil(decide(payload, answers: ["0": ["7"], "1": ["0"]]), "an option the question does not have")
        XCTAssertNil(decide(payload, answers: ["0": ["0"], "1": []]), "an empty pick")
        XCTAssertNil(decide(payload, answers: ["0": ["0"], "1": ["0", "0"]]), "one option twice")
        XCTAssertNil(decide(payload, answers: ["0": ["0"], "1": ["0"], "2": ["0"]]), "a question the Approval does not have")
        XCTAssertNil(decide(payload, option: "allow"), "a question has no allow")
        XCTAssertNil(decide(payload, option: "terminal", answers: ["0": ["0"], "1": ["0"]]), "an option and picks at once")
        XCTAssertEqual(decide(payload, option: "terminal"), .toTerminal)
        XCTAssertNil(decide(Self.payload(), answers: ["0": ["0"]]), "picks for a tool")
    }

    /// `answers` maps each question's text to its label, so two questions whose texts are equal, also only under Unicode
    /// canonical equivalence, would share one key and one answer would be lost. Such a set goes to the terminal only.
    func testQuestionsWithEqualTextsAreAnsweredInTheTerminalOnly() throws {
        for texts in [["Which colour?", "Which colour?"], ["Caf\u{E9}?", "Cafe\u{301}?"]] {
            let questions: [JSONValue] = texts.map { text in
                .object(["question": .string(text), "header": .string("H"), "multiSelect": .bool(false),
                         "options": .array([.object(["label": .string("A")]), .object(["label": .string("B")])])])
            }
            let payload = JSONValue.object(["hook_event_name": .string("PermissionRequest"), "tool_name": .string("AskUserQuestion"),
                                            "tool_input": .object(["questions": .array(questions)])])
            let approval = try XCTUnwrap(ClaudeApprovals.approval(id: "q", payload: payload, entries: []))
            XCTAssertEqual(approval.kind, .question)
            XCTAssertEqual(approval.title, "Claude Code asks 2 questions")
            XCTAssertEqual(approval.questions, [], "\(texts): the card offered picks that would lose an answer")
            XCTAssertEqual(approval.options.map(\.id), ["terminal"])
            XCTAssertEqual(approval.body, texts.joined(separator: "\n"), "the card did not say what is asked")
            XCTAssertNil(decide(payload, answers: ["0": ["0"], "1": ["1"]]), "\(texts): picks went out with one answer lost")
            XCTAssertEqual(decide(payload, option: "terminal"), .toTerminal)
        }
    }

    /// A typed answer takes the form that Claude Code 2.1.332 itself wrote for "Type something" in desktop 08c's run, and took
    /// from the hook in the same form: for a question that takes one answer, the text as it is; for a `multiSelect`
    /// question, after its picked labels, and in JSON quotes when it holds ", " or a quote mark.
    func testATypedAnswerTakesTheFormOfClaudeCodesOwnOther() throws {
        let payload = Self.questionPayload(several: true)
        XCTAssertEqual(try answers(payload, ["1": ["2", "0"]], other: ["0": " Purple, dark\n", "1": "Kiwi, gold"]),
                       .object(["Which colour?": .string("Purple, dark"), "Which sizes?": .string(#"Small, Large, "Kiwi, gold""#)]))
        XCTAssertEqual(try answers(Self.questionPayload(), other: ["0": "Purple"]), .object(["Which colour?": .string("Purple")]))
        for (typed, form) in [("Kiwi,gold", "Kiwi,gold"), (#"Fig "big""#, #""Fig \"big\"""#), (#"Lime, "sour""#, #""Lime, \"sour\"""#),
                              ("Mint, sweet", #""Mint, sweet""#)] {
            XCTAssertEqual(try answers(payload, ["0": ["0"], "1": []], other: ["1": typed]),
                           .object(["Which colour?": .string("Red"), "Which sizes?": .string(form)]), typed)
        }
    }

    /// A label that holds ", " or a quote mark takes the same quotes in a `multiSelect` answer as a typed text, the form that
    /// Claude Code 2.1.332 wrote in its own dialog and took from the hook (desktop 08c's runs), so each label stays one. A
    /// question that takes one answer gets its label as it is.
    func testALabelThatHoldsACommaOrAQuoteIsQuotedInAMultiAnswer() throws {
        func payload(multi: Bool) -> JSONValue {
            let options: [JSONValue] = ["Kiwi, gold", #"Fig "big""#, "Plum"].map { .object(["label": .string($0), "description": .string("")]) }
            return .object(["hook_event_name": .string("PermissionRequest"), "tool_name": .string("AskUserQuestion"),
                            "tool_input": .object(["questions": .array([.object(["question": .string("Which fruits?"), "header": .string("Fruits"),
                                                                                 "options": .array(options), "multiSelect": .bool(multi)])])])])
        }
        XCTAssertEqual(try answers(payload(multi: true), ["0": ["0", "1", "2"]]),
                       .object(["Which fruits?": .string(#""Kiwi, gold", "Fig \"big\"", Plum"#)]))
        XCTAssertEqual(try answers(payload(multi: false), ["0": ["0"]]), .object(["Which fruits?": .string("Kiwi, gold")]))
    }

    /// An answer that would lose part of what the user gave is refused: a typed text for a question that takes one answer and
    /// has a pick too, a blank text, a text for a question the Approval does not have, or a text with an option.
    func testATypedAnswerThatWouldLoseAPartIsRefused() throws {
        let payload = Self.questionPayload(several: true)
        XCTAssertNil(decide(payload, answers: ["0": ["1"], "1": ["0"]], other: ["0": "Dark green"]), "a pick and a text for one answer")
        XCTAssertNil(decide(payload, answers: ["1": ["0"]], other: ["0": " \n "]), "a blank text")
        XCTAssertNil(decide(payload, answers: ["1": ["0"]]), "a question with neither a pick nor a text")
        XCTAssertNil(decide(payload, answers: ["0": ["0"], "1": ["0"]], other: ["2": "x"]), "a text for a question the Approval does not have")
        XCTAssertNil(decide(payload, option: "terminal", other: ["0": "x"]), "an option and a text")
        XCTAssertNil(decide(payload, answers: ["0": ["0"], "1": ["0"]], other: ["1": "x"], text: "y"), "a text of an option with the picks")
        XCTAssertNil(decide(Self.payload(), other: ["0": "x"]), "a typed answer for a tool")
        XCTAssertNil(decide(Self.planPayload(), option: "change", other: ["0": "x"], text: "add tests"), "a typed answer for a plan")
        XCTAssertNotNil(decide(payload, answers: ["0": ["0"], "1": ["0"]], other: ["1": "x"]))
    }

    /// The text of an option goes with an option only: picks that come with one are refused, not sent with the text dropped.
    func testPicksWithATextAreRefused() {
        XCTAssertNil(decide(Self.questionPayload(), answers: ["0": ["1"]], text: "Dark green"))
        XCTAssertNil(decide(Self.questionPayload(), answers: ["0": ["1"]], text: ""))
        XCTAssertNotNil(decide(Self.questionPayload(), answers: ["0": ["1"]]))
    }

    /// "Change the plan…" sends the user's text to the model: with no text there is nothing to change, so it is refused, also
    /// from a remote client.
    func testAPlanChangeWithNoTextIsRefused() {
        let payload = Self.planPayload()
        XCTAssertNil(decide(payload, option: "change"))
        XCTAssertNil(decide(payload, option: "change", text: ""))
        XCTAssertNil(decide(payload, option: "change", text: " \n\t "))
        XCTAssertNotNil(decide(payload, option: "change", text: "add tests"))
    }

    func testPlanPayloadBecomesAPlanApprovalWithThePlanText() throws {
        let plan = "# Plan\n\n1. Make the file x\n2. **Test** it"
        let approval = try XCTUnwrap(ClaudeApprovals.approval(id: "p", payload: Self.planPayload(plan: plan), entries: []))
        XCTAssertEqual(approval.kind, .plan)
        XCTAssertEqual(approval.title, "Claude Code has a plan")
        XCTAssertEqual(approval.body, plan)
        XCTAssertEqual(approval.options.map(\.id), ["change", "terminal"])
        XCTAssertEqual(approval.options.map(\.label), ["Change the plan…", "Approve in Terminal"])
        XCTAssertEqual(approval.options.map(\.takesText), [true, false])
        XCTAssertEqual(approval.options.map(\.toTerminal), [false, true])
        XCTAssertTrue(approval.questions.isEmpty)
    }

    /// "Change the plan…" is a `deny` with the user's text, which Claude Code shows to the model (spike 4f). A hook cannot
    /// approve a plan, so no answer gives `allow`.
    func testAPlanTakesAChangeOrTheTerminalAndNeverAllow() {
        let payload = Self.planPayload()
        XCTAssertEqual(decide(payload, option: "change", text: " add tests "),
                       .decide(#"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"add tests"}}}"#))
        XCTAssertEqual(decide(payload, option: "terminal"), .toTerminal)
        for option in ClaudeApprovals.OptionID.allCases.map(\.rawValue) + ["nope"] {
            if case .decide(let output) = decide(payload, option: option, text: "x") {
                XCTAssertFalse(output.contains(#""allow""#), "'\(option)' allowed the plan")
            }
        }
        XCTAssertNil(decide(payload, option: "allow"))
        XCTAssertNil(decide(payload, option: "always"))
        XCTAssertNil(decide(payload, option: "deny"))
        XCTAssertNil(decide(payload, answers: ["0": ["0"]]))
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
        // The rendezvous makes its own folder, open only to its user.
        folders = ApprovalFolders(root: root.appendingPathComponent("r", isDirectory: true))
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

    /// The watcher joins after a folder event, which can come later than the real join limit on a busy Mac.
    private func hook(timeout: TimeInterval? = 600, ledger: MuxifyPaths? = nil, joinLimit: TimeInterval = longerThanEveryWait) -> ApprovalHook {
        let payload = try! JSONEncoder().encode(ClaudeApprovalsTests.payload())
        return ApprovalHook(agent: .claude, payload: payload, timeout: timeout, folders: folders, ledger: ledger, joinLimit: joinLimit)!
    }

    private func start(_ hook: ApprovalHook) -> ResultBox { Self.start(hook) }

    /// Runs the hook on a thread, and gives its decision and how long it took.
    static func start(_ hook: ApprovalHook) -> ResultBox {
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

    /// The folders follow neither the home nor the state folder, whose paths can be too long for a socket, nor
    /// `XDG_RUNTIME_DIR`, which one process of the user can have and another not.
    func testTheFoldersAreAShortFolderOfTheUserUnlessTheOverrideNamesOne() {
        let long = "/home/" + String(repeating: "l", count: 100)
        let user = ApprovalFolders(environment: ["HOME": long, "XDG_STATE_HOME": long + "/state", "XDG_RUNTIME_DIR": "/run/user/501"])
        XCTAssertEqual(user.root.path, "/tmp/muxify-\(getuid())")
        XCTAssertNil(user.socketProblem)
        XCTAssertEqual(ApprovalFolders(environment: ["MUXIFY_RUNTIME_DIR": "/tmp/r"]).root.path, "/tmp/r")
        XCTAssertEqual(ApprovalFolders(environment: ["MUXIFY_RUNTIME_DIR": ""]).root.path, "/tmp/muxify-\(getuid())", "an empty value is unset")
    }

    /// In `/tmp` another user can make the folder first, or put a link in its place. Then no watcher holds a presence
    /// there, each says why, and nothing is written through the link.
    func testAWatcherRefusesAFolderThatIsNotOnlyItsUsers() throws {
        let elsewhere = root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: elsewhere)
        let open = root.appendingPathComponent("open", isDirectory: true)
        try FileManager.default.createDirectory(at: open, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let file = root.appendingPathComponent("file")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let cases: [(ApprovalFolders, String)] = [
            (ApprovalFolders(root: link), "is a symbolic link"),
            (ApprovalFolders(root: open), "is open to other users"),
            (ApprovalFolders(root: file), "is not a folder"),
            (ApprovalFolders(root: root.appendingPathComponent("theirs", isDirectory: true), user: getuid() + 1), "belongs to another user"),
        ]
        for (folders, why) in cases {
            let messages = Messages()
            let watcher = ApprovalWatcher(folders: folders, log: { messages.add($0) }) { _ in }
            watcher.show(ClaudeApprovalsTests.conversation, .watch)
            // The watcher has run the show once its queue answers.
            _ = watcher.offers(of: ClaudeApprovalsTests.conversation)
            watcher.stop()
            XCTAssertFalse(folders.holdsPresence(ClaudeApprovalsTests.conversation), why)
            XCTAssertTrue(messages.all.contains { $0.hasPrefix("approvals off: \(folders.root.path) ") && $0.contains(why) }, "\(why): \(messages.all)")
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path), [], "a watcher wrote through the link")
    }

    /// A hook offers nothing in a folder that others can write, even when a watcher's presence is there.
    func testTheHookRefusesAFolderThatOthersCanWrite() throws {
        let watcher = ApprovalWatcher(folders: folders) { _ in }
        defer { watcher.stop() }
        watcher.show(ClaudeApprovalsTests.conversation, .watch)
        eventually("presence") { folders.holdsPresence(ClaudeApprovalsTests.conversation) }
        XCTAssertEqual(chmod(folders.root.path, 0o777), 0)
        let result = start(hook())
        wait(for: [result], timeout: 0.5)
        XCTAssertNil(result.decision)
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: folders.approvals.path)) ?? [], [])
    }

    /// A `/tmp` cleaner, or a hand, can take the folder while a watcher runs. The watcher makes it again and holds its
    /// presence again, so the next hook still reaches it.
    func testAWatcherMakesTheFolderAgainWhenItIsGone() throws {
        let events = Events()
        let watcher = ApprovalWatcher(folders: folders, refresh: 0.1) { events.add($0) }
        defer { watcher.stop() }
        watcher.show(ClaudeApprovalsTests.conversation, .watch)
        eventually("presence") { folders.holdsPresence(ClaudeApprovalsTests.conversation) }
        try FileManager.default.removeItem(at: folders.root)
        eventually("presence again") { folders.holdsPresence(ClaudeApprovalsTests.conversation) }
        let result = start(hook())
        eventually("offer") { events.opened.count == 1 }
        watcher.answer(try XCTUnwrap(events.opened.first).id, request: nil, decision: "{}") { _ in }
        wait(for: [result], timeout: 5)
        XCTAssertEqual(result.decision, "{}")
    }

    func testAPresenceFileWithNoLockIsRemovedAndDoesNotCount() throws {
        XCTAssertNil(folders.prepare())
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
        eventually("presence") { folders.holdsPresence(ClaudeApprovalsTests.conversation) }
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
        eventually("presence") { folders.holdsPresence(ClaudeApprovalsTests.conversation) }
        let hook = hook(ledger: paths)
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
        eventually("presence") { folders.holdsPresence(ClaudeApprovalsTests.conversation) }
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
        eventually("presence") { folders.holdsPresence(ClaudeApprovalsTests.conversation) }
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
        eventually("presence") { folders.holdsPresence(ClaudeApprovalsTests.conversation) }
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
        XCTAssertNil(folders.prepare())
        let path = folders.watching.appendingPathComponent("\(ClaudeApprovalsTests.conversation).1").path
        let descriptor = open(path, O_RDWR | O_CREAT, 0o600)
        XCTAssertEqual(flock(descriptor, LOCK_EX), 0)
        defer { close(descriptor) }
        let result = start(hook(joinLimit: ApprovalHook.joinLimit))
        wait(for: [result], timeout: 3)
        XCTAssertNil(result.decision)
        XCTAssertEqual(result.seconds, ApprovalHook.joinLimit, accuracy: 0.5)
    }

    func testTheHookEndsBeforeItsDeadlineWithTimeout() {
        let events = Events()
        let watcher = ApprovalWatcher(folders: folders) { events.add($0) }
        defer { watcher.stop() }
        watcher.show(ClaudeApprovalsTests.conversation, .watch)
        eventually("presence") { folders.holdsPresence(ClaudeApprovalsTests.conversation) }
        // The hook ends 1 s before its timeout, and the watcher must join before that.
        let result = start(hook(timeout: 5))
        wait(for: [result], timeout: 7)
        XCTAssertNil(result.decision)
        XCTAssertEqual(result.seconds, 4, accuracy: 0.5)
        eventually("closed by timeout") { events.closed.map(\.by) == [.timeout] }
    }

    /// The Mac app's watcher lives as long as the app, so each Approval that closes must give its descriptor back.
    func testAClosedApprovalGivesBackItsDescriptorAndStillRefusesALateAnswer() {
        let watcher = ApprovalWatcher(folders: folders) { _ in }
        defer { watcher.stop() }
        watcher.show(ClaudeApprovalsTests.conversation, .watch)
        eventually("presence") { folders.holdsPresence(ClaudeApprovalsTests.conversation) }
        let before = Self.openDescriptors()
        var ids: [String] = []
        for _ in 0..<40 {
            let hook = hook()
            let result = start(hook)
            eventually("offer") { watcher.offer(hook.id) != nil }
            watcher.closeByTerminal(hook.id)
            wait(for: [result], timeout: 5)
            ids.append(hook.id)
        }
        eventually("the descriptors of the closed Approvals are closed") { Self.openDescriptors() < before + 10 }
        let stale = expectation(description: "stale")
        watcher.answer(ids[0], request: nil, decision: "{}") { XCTAssertEqual($0, .init(refusal: .stale)); stale.fulfill() }
        wait(for: [stale], timeout: 2)
    }

    private static func openDescriptors() -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? 0
    }

    /// Each App Window has a watcher of its own in the one app process.
    func testTwoWatchersOfOneProcessEachKeepTheConversationWatched() {
        let events = Events()
        let first = ApprovalWatcher(folders: folders) { _ in }
        let second = ApprovalWatcher(folders: folders) { events.add($0) }
        defer { first.stop(); second.stop() }
        first.show(ClaudeApprovalsTests.conversation, .watch)
        second.show(ClaudeApprovalsTests.conversation, .watch)
        eventually("presence") { folders.holdsPresence(ClaudeApprovalsTests.conversation) }
        _ = second.offers(of: ClaudeApprovalsTests.conversation)
        first.show(ClaudeApprovalsTests.conversation, nil)
        _ = first.offers(of: ClaudeApprovalsTests.conversation)
        XCTAssertTrue(folders.holdsPresence(ClaudeApprovalsTests.conversation), "the second watcher still shows the conversation")
        let hook = hook()
        let result = start(hook)
        eventually("the second watcher got the offer") { events.opened.count == 1 }
        let won = expectation(description: "won")
        second.answer(hook.id, request: nil, decision: "{}") { XCTAssertEqual($0, .won); won.fulfill() }
        wait(for: [won, result], timeout: 5)
        XCTAssertEqual(result.decision, "{}")
    }

    /// The hook's check locks and removes presence files at any time, also while a watcher makes its own.
    func testAHooksCheckWhileAWatcherStartsNeverLosesThePresence() {
        let watcher = ApprovalWatcher(folders: folders) { _ in }
        defer { watcher.stop() }
        let checking = Flag(true)
        let folders = folders!
        for _ in 0..<4 {
            Thread {
                while checking.value { _ = folders.isWatched(ClaudeApprovalsTests.conversation) }
            }.start()
        }
        var lost = 0
        for _ in 0..<2000 {
            watcher.show(ClaudeApprovalsTests.conversation, .watch)
            _ = watcher.offers(of: ClaudeApprovalsTests.conversation)
            if !folders.holdsPresence(ClaudeApprovalsTests.conversation) { lost += 1 }
            watcher.show(ClaudeApprovalsTests.conversation, nil)
            _ = watcher.offers(of: ClaudeApprovalsTests.conversation)
        }
        checking.value = false
        XCTAssertEqual(lost, 0, "starts whose presence a hook's check took away")
    }

    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Bool
        init(_ value: Bool) { stored = value }
        var value: Bool {
            get { lock.lock(); defer { lock.unlock() }; return stored }
            set { lock.lock(); stored = newValue; lock.unlock() }
        }
    }

    /// Two answers that reach the hook at once: one wins, and only it is in the Request ledger, so a resend of the
    /// other is never told that it won.
    func testTwoAnswersAtOnceLeaveOneWinnerInTheLedger() throws {
        let paths = MuxifyPaths(environment: ["XDG_STATE_HOME": root.path], home: root.path)
        let first = ApprovalWatcher(folders: folders) { _ in }
        let second = ApprovalWatcher(folders: folders) { _ in }
        defer { first.stop(); second.stop() }
        first.show(ClaudeApprovalsTests.conversation, .watch)
        second.show(ClaudeApprovalsTests.conversation, .list)
        eventually("presence") { folders.holdsPresence(ClaudeApprovalsTests.conversation) }
        for _ in 0..<20 {
            let hook = hook(ledger: paths)
            let result = start(hook)
            eventually("both offers") { first.offer(hook.id) != nil && second.offer(hook.id) != nil }
            let requests = [RequestID(UUID().uuidString.lowercased())!, RequestID(UUID().uuidString.lowercased())!]
            let wins = Flag(false), answered = expectation(description: "both answered")
            answered.expectedFulfillmentCount = 2
            for (watcher, request) in zip([first, second], requests) {
                watcher.answer(hook.id, request: request, decision: "{}") { result in
                    if result == .won { wins.value = true }
                    answered.fulfill()
                }
            }
            wait(for: [result, answered], timeout: 5)
            let rows = try requests.filter {
                if case .replay = try RequestLedger(paths: paths).lookup(PendingRequest(answer: $0, approval: hook.id)) { true } else { false }
            }
            XCTAssertEqual(rows.count, 1, "the ledger rows of one Approval")
            XCTAssertTrue(wins.value)
        }
    }

    /// A hook that decides while a watcher joins: the watcher must not show an Approval that it already heard closed.
    func testAWatcherIgnoresAnOfferThatComesAfterTheClose() throws {
        let events = Events()
        let watcher = ApprovalWatcher(folders: folders) { events.add($0) }
        defer { watcher.stop() }
        let id = "0badf00d"
        XCTAssertNil(folders.prepare())
        let listener = try XCTUnwrap(listeningSocket(at: folders.socket(conversation: ClaudeApprovalsTests.conversation, id: id)))
        defer { close(listener) }
        watcher.show(ClaudeApprovalsTests.conversation, .watch)
        let peer = RendezvousSocket(accept(listener, nil, nil))
        let offer = ApprovalOffer(id: id, agent: .claude, conversation: ClaudeApprovalsTests.conversation,
                                  payload: ClaudeApprovalsTests.payload(), deadline: nil)
        peer.send(RendezvousLine.encode(RendezvousLine.FromHook(closed: .terminal)) + RendezvousLine.encode(RendezvousLine.FromHook(offer: offer)))
        while peer.readLine() != nil {}
        // absence: the watcher has read both lines; an `opened` event would come in this time.
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertTrue(events.opened.isEmpty, "an offer after the close opens nothing")
        XCTAssertNil(watcher.offer(id))
    }
}

/// A listening socket as the hook makes one.
private func listeningSocket(at path: String) -> Int32? {
    guard var address = BrowserAgentChannel.address(path) else { return nil }
    #if canImport(Glibc)
    let descriptor = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
    #else
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    #endif
    let bound = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard descriptor >= 0, bound == 0, listen(descriptor, 4) == 0 else { return nil }
    return descriptor
}

final class Messages: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    func add(_ message: String) { lock.lock(); stored.append(message); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return stored }
}

extension ApprovalFolders {
    /// Whether a watcher holds a presence of the conversation, as the hook's check finds it, but with no clean-up: the
    /// hook's own check removes each file that it can lock, so a test that polls it races the watcher that it waits for.
    func holdsPresence(_ conversation: String) -> Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: watching.path)) ?? []
        return names.contains { name in
            guard name.hasPrefix(conversation + ".") else { return false }
            let descriptor = open(watching.appendingPathComponent(name).path, O_RDONLY)
            guard descriptor >= 0 else { return false }
            defer { close(descriptor) }
            return flock(descriptor, LOCK_SH | LOCK_NB) != 0
        }
    }
}

/// The feed as the watcher of its machine: what a subscriber that takes Approvals gets, and `answer`.
final class ConversationFeedApprovalTests: XCTestCase {
    private static let conversation = ClaudeApprovalsTests.conversation
    private var roots: TranscriptRoots!
    private var folders: ApprovalFolders!
    private var paths: MuxifyPaths!
    private var transcript: URL!

    override func setUpWithError() throws {
        // A short name keeps the socket path under its limit of 104 bytes.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mxf-" + UUID().uuidString.prefix(8), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        roots = TranscriptRoots(environment: [:], home: root)
        paths = MuxifyPaths(environment: ["XDG_STATE_HOME": root.appendingPathComponent("s").path], home: root.path)
        folders = ApprovalFolders(root: root.appendingPathComponent("r"))
        transcript = roots.claude.appendingPathComponent("-work/\(Self.conversation).jsonl")
        try FileManager.default.createDirectory(at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
        try append(#"{"type":"user","message":{"role":"user","content":"Make the file x"}}"#,
                   #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_1","name":"Bash","input":{"command":"touch x","description":"Make the file x"}}]}}"#)
    }

    private func append(_ lines: String...) throws {
        if !FileManager.default.fileExists(atPath: transcript.path) { FileManager.default.createFile(atPath: transcript.path, contents: nil) }
        let handle = try FileHandle(forWritingTo: transcript)
        defer { try? handle.close() }
        handle.seekToEndOfFile()
        handle.write(Data(lines.map { $0 + "\n" }.joined().utf8))
    }

    private func feed() -> ConversationFeed {
        let feed = ConversationFeed(roots: roots, approvals: folders, ledger: paths)
        feed.update(TmuxSnapshot(windows: [], clients: [], panes: [
            TmuxPane(id: "%1", windowID: "@1", command: "claude", agent: "claude", agentStatus: "blocked", unread: false,
                     agentConversation: Self.conversation, agentTranscript: transcript.path),
        ], serverRunning: true))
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

    private func subscribe(_ feed: ConversationFeed, approvals: Bool = true, watch: Bool) -> Received {
        let received = Received()
        let subscription = feed.subscribe(.pane("%1"), after: nil, have: nil, approvals: approvals, watch: watch) { received.add($0) }
        addTeardownBlock { subscription.cancel() }
        return received
    }

    private func hook(_ payload: JSONValue = ClaudeApprovalsTests.payload()) -> (ApprovalHook, ApprovalRendezvousTests.ResultBox) {
        let payload = try! JSONEncoder().encode(payload)
        let hook = ApprovalHook(agent: .claude, payload: payload, timeout: 600, folders: folders, ledger: paths, joinLimit: longerThanEveryWait)!
        return (hook, ApprovalRendezvousTests.start(hook))
    }

    func testAWatcherGetsTheApprovalWithItsCallAndTheTerminalsResultClosesIt() throws {
        let feed = feed()
        let watching = subscribe(feed, watch: true), listing = subscribe(feed, watch: false), without = subscribe(feed, approvals: false, watch: true)
        eventually("watched") { folders.holdsPresence(Self.conversation) }
        let (hook, result) = hook()
        eventually("the Approval and its head") { watching.lastHead?.approvals == [hook.id] && listing.lastHead?.approvals == [hook.id] }
        XCTAssertEqual(watching.approvals.last?.call, "toolu_1", "the call from the tail")
        XCTAssertEqual(watching.approvals.last?.title, "Allow Bash: touch x?")
        XCTAssertEqual(listing.approvals.last, watching.approvals.last, "a Terminal View learns of it too")

        try append(#"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_1","content":"done"}]}}"#)
        wait(for: [result], timeout: 5)
        XCTAssertNil(result.decision, "the terminal answered, so the hook decides nothing")
        eventually("closed by terminal") { watching.closed == [ApprovalClosed(id: hook.id, by: .terminal)] && listing.closed.count == 1 }
        XCTAssertEqual(watching.lastHead?.approvals, [])
        XCTAssertEqual(Set(watching.approvals.map(\.call)), ["toolu_1"], "the call stays when its result comes")
        XCTAssertTrue(without.approvals.isEmpty && without.closed.isEmpty, "a subscriber that does not take Approvals gets none")
        XCTAssertEqual(without.lastHead?.approvals, [])
    }

    func testTheFirstAnswerWinsAResendGetsItsResultAndOtherAnswersAreRefused() async throws {
        let feed = feed()
        let watching = subscribe(feed, watch: true)
        await eventually("watched") { folders.holdsPresence(Self.conversation) }
        let (hook, result) = hook()
        await eventually("the Approval") { watching.lastHead?.approvals == [hook.id] }
        do {
            _ = try await feed.answer(ApprovalAnswer(request: nil, approval: hook.id, option: "maybe"))
            XCTFail("an option that the Approval does not have was taken")
        } catch ConversationFeedError.invalidAnswer {}

        let request = RequestID(UUID().uuidString.lowercased())!
        let first = try await feed.answer(ApprovalAnswer(request: request, approval: hook.id, option: "deny", text: "Use mktemp"))
        XCTAssertEqual(first, .won)
        await fulfillment(of: [result], timeout: 5)
        XCTAssertEqual(result.decision, #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"Use mktemp"}}}"#)
        await eventually("closed by chat") { watching.closed == [ApprovalClosed(id: hook.id, by: .chat)] }

        let resent = try await feed.answer(ApprovalAnswer(request: request, approval: hook.id, option: "deny", text: "Use mktemp"))
        XCTAssertEqual(resent, .won, "a resend gets the first result")
        let other = try await feed.answer(ApprovalAnswer(request: RequestID(UUID().uuidString.lowercased())!, approval: hook.id, option: "allow"))
        XCTAssertEqual(other, ApprovalAnswerResult(refusal: .answered))
        let unknown = try await feed.answer(ApprovalAnswer(request: nil, approval: "0badc0de", option: "allow"))
        XCTAssertEqual(unknown, ApprovalAnswerResult(refusal: .unknown))
    }

    func testAnAnswerToTheTerminalGivesTheApprovalBackAndALaterAnswerIsStale() async throws {
        let feed = feed()
        let watching = subscribe(feed, watch: true)
        await eventually("watched") { folders.holdsPresence(Self.conversation) }
        let (hook, result) = hook()
        await eventually("the Approval") { watching.lastHead?.approvals == [hook.id] }
        let handed = try await feed.answer(ApprovalAnswer(request: nil, approval: hook.id, option: "terminal"))
        XCTAssertEqual(handed, .won)
        await fulfillment(of: [result], timeout: 5)
        XCTAssertNil(result.decision)
        await eventually("closed by terminal") { watching.closed == [ApprovalClosed(id: hook.id, by: .terminal)] }
        let late = try await feed.answer(ApprovalAnswer(request: nil, approval: hook.id, option: "allow"))
        XCTAssertEqual(late, ApprovalAnswerResult(refusal: .stale))
    }
    /// The hook fires before the tail reads the call, and the terminal's answer comes with the call in one read.
    func testATerminalAnswerThatComesInOneReadWithItsCallClosesTheApproval() throws {
        let feed = feed()
        let watching = subscribe(feed, watch: true)
        eventually("watched") { folders.holdsPresence(Self.conversation) }
        let (hook, result) = hook(ClaudeApprovalsTests.payload(command: "touch y"))
        eventually("the Approval") { watching.lastHead?.approvals == [hook.id] }
        XCTAssertNil(watching.approvals.last?.call, "the tail has not read the call yet")
        try append(#"{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_2","name":"Bash","input":{"command":"touch y","description":"Make the file x"}}]}}"#,
                   #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_2","content":"done"}]}}"#)
        wait(for: [result], timeout: 5)
        XCTAssertNil(result.decision, "the terminal answered, so the hook decides nothing")
        eventually("closed by terminal") { watching.closed == [ApprovalClosed(id: hook.id, by: .terminal)] }
    }

    /// A plan's card offers "Change the plan…" and the terminal: an answer must not approve the plan.
    func testAPlanApprovalTakesAChangeAndNoAllow() async throws {
        let feed = feed()
        let watching = subscribe(feed, watch: true)
        await eventually("watched") { folders.holdsPresence(Self.conversation) }
        let (hook, result) = hook(ClaudeApprovalsTests.planPayload())
        await eventually("the Approval") { watching.lastHead?.approvals == [hook.id] }
        XCTAssertEqual(watching.approvals.last?.options.map(\.id), ["change", "terminal"])
        for option in ["allow", "always", "deny"] {
            do {
                let answered = try await feed.answer(ApprovalAnswer(request: nil, approval: hook.id, option: option, text: "x"))
                XCTFail("the plan took '\(option)': \(answered)")
            } catch ConversationFeedError.invalidAnswer {}
        }
        let changed = try await feed.answer(ApprovalAnswer(request: nil, approval: hook.id, option: "change", text: "add tests"))
        XCTAssertEqual(changed, .won)
        await fulfillment(of: [result], timeout: 5)
        XCTAssertEqual(result.decision, #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"add tests"}}}"#)
    }

    /// A question's answer comes as picks, with no option; picks that do not fit its questions are refused.
    func testAQuestionApprovalTakesPicks() async throws {
        let feed = feed()
        let watching = subscribe(feed, watch: true)
        await eventually("watched") { folders.holdsPresence(Self.conversation) }
        let (hook, result) = hook(ClaudeApprovalsTests.questionPayload())
        await eventually("the Approval") { watching.lastHead?.approvals == [hook.id] }
        XCTAssertEqual(watching.approvals.last?.questions.first?.options.map(\.label), ["Red", "Green", "Blue"])
        do {
            _ = try await feed.answer(ApprovalAnswer(request: nil, approval: hook.id, option: nil, answers: ["0": ["9"]]))
            XCTFail("a pick of no option was taken")
        } catch ConversationFeedError.invalidAnswer {}
        let won = try await feed.answer(ApprovalAnswer(request: nil, approval: hook.id, option: nil, answers: ["0": ["1"]]))
        XCTAssertEqual(won, .won)
        await fulfillment(of: [result], timeout: 5)
        XCTAssertEqual(result.decision.flatMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }?["hookSpecificOutput"]?["decision"]?["updatedInput"]?["answers"],
                       .object(["Which colour?": .string("Green")]))
        await eventually("the answer did not close the card by chat") { watching.closed == [ApprovalClosed(id: hook.id, by: .chat)] }
        XCTAssertEqual(watching.lastHead?.approvals, [])
    }

    /// "Always allow…" answers with Claude Code's suggestions as they came, here the two of issue 07's run. With no
    /// suggestions the Approval has no "Always allow…", and "Allow once" answers allow.
    func testAlwaysAllowAnswersWithTheSuggestionsAndWithoutThemAllowOnceAllows() async throws {
        let feed = feed()
        let watching = subscribe(feed, watch: true)
        await eventually("watched") { folders.holdsPresence(Self.conversation) }
        let suggestions: JSONValue = .array([
            .object(["type": .string("addDirectories"), "directories": .array([.string("/work/app")]), "destination": .string("session")]),
            .object(["type": .string("setMode"), "mode": .string("acceptEdits"), "destination": .string("session")]),
        ])
        guard case .object(var fields) = ClaudeApprovalsTests.payload(suggestions: false) else { return XCTFail("the payload is not an object") }
        fields["permission_suggestions"] = suggestions
        var (hook, result) = hook(.object(fields))
        await eventually("the Approval") { watching.lastHead?.approvals == [hook.id] }
        let always = try await feed.answer(ApprovalAnswer(request: nil, approval: hook.id, option: "always"))
        XCTAssertEqual(always, .won)
        await fulfillment(of: [result], timeout: 5)
        let decision = result.decision.flatMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }?["hookSpecificOutput"]?["decision"]
        XCTAssertEqual(decision?["behavior"], .string("allow"))
        XCTAssertEqual(decision?["updatedPermissions"], suggestions, "\"Always allow…\" did not send the suggestions as they came")
        await eventually("closed by chat") { watching.closed == [ApprovalClosed(id: hook.id, by: .chat)] }

        (hook, result) = self.hook(ClaudeApprovalsTests.payload(command: "touch y", suggestions: false))
        await eventually("the second Approval") { watching.lastHead?.approvals == [hook.id] }
        XCTAssertEqual(watching.approvals.last?.options.map(\.id), ["allow", "deny", "terminal"])
        do {
            _ = try await feed.answer(ApprovalAnswer(request: nil, approval: hook.id, option: "always"))
            XCTFail("an Approval with no suggestions took \"Always allow…\"")
        } catch ConversationFeedError.invalidAnswer {}
        let allowed = try await feed.answer(ApprovalAnswer(request: nil, approval: hook.id, option: "allow"))
        XCTAssertEqual(allowed, .won)
        await fulfillment(of: [result], timeout: 5)
        XCTAssertEqual(result.decision, #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#)
    }

    /// A state folder whose socket path is longer than a Unix socket path can be turns Approvals off. Each App Window
    /// makes a feed, so the message comes once in the process.
    func testTheIdOfACodexQuestionIsUnknownOnAClaudeConversation() async throws {
        // A Claude call with the name of a Codex question tool: only a Codex conversation asks read-only questions.
        try append(#"{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_q","name":"request_user_input","input":{"questions":[]}}]}}"#)
        let feed = feed()
        let watching = subscribe(feed, watch: true)
        await eventually("the head") { watching.lastHead != nil }
        let result = try await feed.answer(ApprovalAnswer(request: nil, approval: "question-toolu_q", option: "terminal"))
        XCTAssertEqual(result, ApprovalAnswerResult(refusal: .unknown))
        XCTAssertEqual(watching.lastHead?.approvals, [])
    }

    func testAStateFolderTooLongForTheSocketIsReportedOnceInTheProcess() {
        let messages = Messages()
        let long = ApprovalFolders(root: folders.root.appendingPathComponent(String(repeating: "l", count: 100)))
        for approvals in [folders!, long, long] {
            ConversationFeed(roots: roots, approvals: approvals, ledger: paths, log: { messages.add($0) }).stop()
        }
        XCTAssertEqual(messages.all.count, 1, "\(messages.all)")
        XCTAssertTrue(messages.all.first?.hasPrefix("approvals off: a hook's socket path in \(long.approvals.path) has ") == true, "\(messages.all)")
    }
}
