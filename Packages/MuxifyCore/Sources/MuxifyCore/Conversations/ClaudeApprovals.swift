import Foundation

/// The Claude Code Chat Adapter's part of Approvals: a `PermissionRequest` hook payload to an Approval, and an answer to the
/// hook's output (ADR 0110). The output forms are the ones that Claude Code 2.1 took in the spike and in this issue's run.
public enum ClaudeApprovals {
    /// The option ids of the Approvals that this Adapter makes. Each id gives one hook output, in `decision`.
    public enum OptionID: String, CaseIterable {
        case allow, always, deny, change, terminal
    }

    /// The Approval of a `PermissionRequest` payload, with the id that its hook gave it. `entries` are the Pane's
    /// conversation, where the tool call may show: its id becomes `call`. Entries from `newFrom` on came after the
    /// Approval, so a call there is its own even when it has its result: the terminal answered before the tail read the
    /// call. Nil for a payload of another event.
    public static func approval(id: String, payload: JSONValue, entries: [Entry], newFrom: Int? = nil) -> Approval? {
        guard payload["hook_event_name"]?.string == "PermissionRequest", let tool = payload["tool_name"]?.string else { return nil }
        let input = payload["tool_input"] ?? .object([:])
        let thread = payload["agent_id"]?.string.flatMap { $0.isEmpty ? nil : $0 }.map { agent in
            entries.last { $0.threads.contains { $0.id == agent } }?.threads.first { $0.id == agent }
                ?? ThreadRef(id: agent, kind: .claude, title: payload["agent_type"]?.string ?? "")
        }
        let call = thread == nil ? self.call(tool: tool, input: input, in: entries, newFrom: newFrom ?? entries.count) : nil
        let who = thread.map(name) ?? "Claude Code"
        switch tool {
        case "AskUserQuestion":
            let questions = questions(input)
            // `answers` keys each answer by its question's text, so questions with equal texts would lose an answer: the
            // card then only says what is asked, and the terminal answers.
            let texts = questions.map(\.text)
            let keyed = Set(texts).count == texts.count
            return Approval(id: id, kind: .question, title: questions.count == 1 ? "\(who) asks" : "\(who) asks \(questions.count) questions",
                            body: keyed ? "" : texts.joined(separator: "\n"), call: call, thread: thread, terminal: .live,
                            options: [option(.terminal, "Answer in Terminal", toTerminal: true)], questions: keyed ? questions : [])
        case "ExitPlanMode":
            // A hook cannot approve a plan: Claude Code ignores its `allow`. So the card asks for another plan, or hands the
            // plan to the terminal's dialog.
            return Approval(id: id, kind: .plan, title: "\(who) has a plan", body: input["plan"]?.string ?? "", call: call,
                            thread: thread, terminal: .live,
                            options: [option(.change, "Change the plan…", takesText: true),
                                      option(.terminal, "Approve in Terminal", style: .primary, toTerminal: true)])
        default:
            let (summary, rest) = summary(tool: tool, input: input)
            var options = [option(.allow, "Allow once", style: .primary)]
            let suggestions = payload["permission_suggestions"]?.array ?? []
            if !suggestions.isEmpty {
                var always = option(.always, "Always allow…", confirm: true)
                always.effects = suggestions.map(effect)
                options.append(always)
            }
            options.append(option(.deny, "Deny…", style: .destructive, takesText: true))
            options.append(option(.terminal, "Answer in Terminal", toTerminal: true))
            return Approval(id: id, kind: .tool, title: "Allow \(tool): \(summary)?", body: rest, call: call, thread: thread,
                            terminal: .live, options: options)
        }
    }

    /// The hook's output for `answer` to the Approval made from `payload`: an option, or the picks and typed answers of a
    /// question. Nil for an answer that the Approval does not offer, or that would lose part of what the user gave. The hook
    /// runs for every tool, so this one check keeps each answer to what its card shows: a plan offers no `allow` and changes
    /// only with a text, and a question takes one answer for each of its questions, a pick or a typed one, and no option text.
    public static func decision(for answer: ApprovalAnswer, payload: JSONValue) -> ApprovalDecision? {
        guard let approval = approval(id: "", payload: payload, entries: []) else { return nil }
        guard let option = answer.option else {
            // A question's typed answers come in `other`: an option's text has no place in `answers`, so it would be dropped.
            guard approval.kind == .question, answer.text == nil,
                  let answers = answers(picks: answer.answers ?? [:], other: answer.other ?? [:], in: approval.questions),
                  case .object(var input) = payload["tool_input"] ?? .object([:]) else { return nil }
            input["answers"] = .object(answers.mapValues(JSONValue.string))
            return .decide(output(Decision(behavior: "allow", updatedInput: .object(input))))
        }
        guard answer.answers == nil, answer.other == nil, approval.options.contains(where: { $0.id == option }) else { return nil }
        let text = answer.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch OptionID(rawValue: option) {
        case .allow:
            return .decide(output(Decision(behavior: "allow")))
        case .always:
            return .decide(output(Decision(behavior: "allow", updatedPermissions: payload["permission_suggestions"]?.array ?? [])))
        case .deny:
            return .decide(output(Decision(behavior: "deny", message: text.isEmpty ? "The user denied this in the Chat View." : text)))
        case .change:
            // The text is what the model changes the plan by: without one there is no change to ask for.
            guard !text.isEmpty else { return nil }
            return .decide(output(Decision(behavior: "deny", message: text)))
        case .terminal:
            return .toTerminal
        case nil:
            return nil
        }
    }

    /// The `answers` of `AskUserQuestion`: each question's text to its answer, in the form that Claude Code 2.1.332 itself
    /// writes. A question that takes one answer gets its label, or the typed text as it is. A `multiSelect` question gets its
    /// labels in the order of its options, then the typed text, each in JSON quotes when it holds ", " or a quote mark, joined
    /// with ", " (issues 08 and 08c). Nil unless each question has its answer: picks from its own options, a typed text that
    /// is not blank, and only one of them when it is not `multi`.
    static func answers(picks: [String: [String]], other: [String: String], in questions: [Approval.Question]) -> [String: String]? {
        let ids = Set(questions.map(\.id))
        guard !questions.isEmpty, Set(picks.keys).isSubset(of: ids), Set(other.keys).isSubset(of: ids) else { return nil }
        var answers: [String: String] = [:]
        for question in questions {
            let chosen = picks[question.id] ?? [], picked = Set(chosen)
            let typed = other[question.id].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard picked.count == chosen.count, picked.isSubset(of: question.options.map(\.id)), typed != "",
                  typed == nil || question.other else { return nil }
            let parts = question.options.filter { picked.contains($0.id) }.map(\.label) + [typed].compactMap { $0 }
            guard !parts.isEmpty, question.multi || parts.count == 1 else { return nil }
            answers[question.text] = question.multi ? parts.map(listed).joined(separator: ", ") : parts[0]
        }
        return answers
    }

    /// A part of a `multiSelect` answer's list, a label or a typed text: in JSON quotes when it holds ", " or a quote mark, so
    /// that the list splits back into its parts. Claude Code 2.1.332 writes its own answers so (desktop 08c's runs).
    private static func listed(_ part: String) -> String {
        part.contains(", ") || part.contains("\"") ? json(part) : part
    }

    /// The id of the call that `tool` with `input` asks for: the last call of that tool and input with no result yet, or
    /// one from `newFrom` on. The payload has no `tool_use_id`, so this is the one link to the Transcript.
    static func call(tool: String, input: JSONValue, in entries: [Entry], newFrom: Int) -> String? {
        let answered = Set(entries.lazy.filter { $0.role == .toolResult }.compactMap(\.call))
        let wanted: Data? = canonical(input)
        for (at, entry) in entries.enumerated().reversed() where entry.role == .toolCall && entry.tool == tool {
            guard let call = entry.call, at >= newFrom || !answered.contains(call) else { continue }
            let text: Data? = canonical(entry.text)
            if text == wanted { return call }
        }
        return nil
    }

    /// Whether the Entries hold the result of `call`: the terminal answered it.
    public static func isAnswered(call: String, in entries: [Entry]) -> Bool {
        entries.contains { $0.role == .toolResult && $0.call == call }
    }

    // MARK: - Text

    private static func name(_ thread: ThreadRef) -> String { thread.title.isEmpty ? "A sub-agent" : thread.title }

    /// The first line of what the tool does, for the title, and the whole input when the title does not hold it.
    private static func summary(tool: String, input: JSONValue) -> (String, String) {
        let key = ["command", "file_path", "path", "url", "pattern", "query", "prompt"].first { input[$0]?.string != nil }
        let whole = key.flatMap { input[$0]?.string } ?? json(input)
        let firstLine = whole.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let limit = 80
        let title = firstLine.count > limit ? String(firstLine.prefix(limit)) + "…" : firstLine
        var body: [String] = []
        if let description = input["description"]?.string, !description.isEmpty { body.append(description) }
        if title != whole { body.append(whole) }
        return (title, body.joined(separator: "\n\n"))
    }

    private static func option(_ id: OptionID, _ label: String, style: Approval.Option.Style = .normal, takesText: Bool = false,
                               confirm: Bool = false, toTerminal: Bool = false) -> Approval.Option {
        Approval.Option(id: id.rawValue, label: label, style: style, takesText: takesText, confirm: confirm, toTerminal: toTerminal)
    }

    /// The questions of an `AskUserQuestion` input. A question's id is its place in the list, and an option's id its place in
    /// the question, so an answer names no label: two options with one label stay two. Each question takes a typed answer,
    /// as Claude Code's own "Type something" does.
    private static func questions(_ input: JSONValue) -> [Approval.Question] {
        (input["questions"]?.array ?? []).enumerated().map { at, question in
            let options = (question["options"]?.array ?? []).enumerated().map { place, option in
                Approval.Option(id: String(place), label: option["label"]?.string ?? "", description: option["description"]?.string ?? "")
            }
            return Approval.Question(id: String(at), text: question["question"]?.string ?? "", options: options,
                                     multi: question["multiSelect"] == .bool(true), other: true)
        }
    }

    // MARK: - Permission updates

    /// What one of Claude Code's `permission_suggestions` changes, in plain words with rules, modes and folders as markdown
    /// code spans: "Always allow…" sends them back as they came. The kinds, modes and places are those of the hooks documentation's permission update entries; one that
    /// it does not name shows as it came.
    static func effect(_ update: JSONValue) -> String {
        let place = update["destination"]?.string.map(Self.place)
        let what: String
        switch update["type"]?.string {
        case "addRules":
            let rules = rules(update)
            what = switch update["behavior"]?.string {
            case "allow": "Always allow \(rules)"
            case "deny": "Always deny \(rules)"
            case "ask": "Always ask before \(rules)"
            case let behavior: "Add the \(behavior.map { "`\($0)` " } ?? "")rules \(rules)"
            }
        case "replaceRules":
            let behavior = update["behavior"]?.string ?? "permission"
            what = (update["rules"]?.array ?? []).isEmpty ? "Remove all \(behavior) rules" : "Make \(rules(update)) the only \(behavior) rules"
        case "removeRules":
            what = "Remove the \(update["behavior"]?.string ?? "permission") rule \(rules(update))"
        case "setMode":
            what = switch update["mode"]?.string {
            case "acceptEdits": "Allow edits without asking"
            case "default", "manual": "Ask before each tool again"
            case "plan": "Switch to plan mode, with no edits,"
            case "auto": "Let a classifier approve each action"
            case "dontAsk": "Deny each tool that would ask"
            case "bypassPermissions": "Skip every permission prompt"
            case let mode: "Switch to permission mode `\(mode ?? json(update["mode"] ?? .null))`"
            }
        case "addDirectories":
            what = "Allow Claude Code to use \(folders(update))"
        case "removeDirectories":
            what = "Stop Claude Code from using \(folders(update))"
        case let kind:
            what = "`\(kind ?? json(update))`"
        }
        return [what, place].compactMap { $0 }.joined(separator: " ")
    }

    private static func place(_ destination: String) -> String {
        switch destination {
        case "session": "for this session"
        case "localSettings": "in this project, for you"
        case "projectSettings": "in this project, for everyone"
        case "userSettings": "in all your projects"
        default: "in `\(destination)`"
        }
    }

    /// Rules as the permission rule syntax writes them: `Bash(npm test)`, or `Bash` for the whole tool.
    private static func rules(_ update: JSONValue) -> String {
        (update["rules"]?.array ?? []).map { rule in
            let tool = rule["toolName"]?.string ?? "?"
            return "`" + (rule["ruleContent"]?.string.map { "\(tool)(\($0))" } ?? tool) + "`"
        }.joined(separator: ", ")
    }

    private static func folders(_ update: JSONValue) -> String {
        (update["directories"]?.array ?? []).compactMap(\.string).map { "`\($0)`" }.joined(separator: ", ")
    }

    // MARK: - JSON

    /// The fields in the order of Claude Code's documentation. JSONEncoder does not keep an order, so the text is built here.
    private struct Decision {
        var behavior: String
        var updatedInput: JSONValue?
        var message: String?
        var updatedPermissions: [JSONValue]?
    }

    private static func output(_ decision: Decision) -> String {
        var fields = [#""behavior":"# + json(decision.behavior)]
        if let input = decision.updatedInput { fields.append(#""updatedInput":"# + json(input)) }
        if let message = decision.message { fields.append(#""message":"# + json(message)) }
        if let permissions = decision.updatedPermissions { fields.append(#""updatedPermissions":"# + json(permissions)) }
        return #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"# + fields.joined(separator: ",") + "}}}"
    }

    private static func json(_ value: some Encodable) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }


    /// One form for two JSON texts of the same value, so a tool input from the payload compares with the Entry's.
    private static func canonical(_ value: JSONValue) -> Data? {
        (try? JSONEncoder().encode(value)).flatMap { try? JSONSerialization.jsonObject(with: $0, options: .fragmentsAllowed) }
            .flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys, .fragmentsAllowed]) }
    }

    private static func canonical(_ text: String) -> Data? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed))
            .flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys, .fragmentsAllowed]) }
    }
}
