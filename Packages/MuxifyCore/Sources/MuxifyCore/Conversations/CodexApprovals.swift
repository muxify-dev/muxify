import Foundation

/// The Codex Chat Adapter's part of Approvals (ADR 0110). A `PermissionRequest` hook payload becomes a tool Approval that
/// the hook holds; while it does, the Codex terminal shows "Running hooks" and no dialog, so the Approval's terminal is
/// `blocked`. A question cannot be answered by a hook, so a `request_user_input` call in the Transcript becomes a read-only
/// Approval that waits on no hook and sends the user to the terminal. The output forms are those of the Codex hooks
/// documentation, which Codex 0.170.0 took in the spike.
public enum CodexApprovals {
    /// The option ids of the Approvals that this Adapter makes.
    public enum OptionID: String, CaseIterable {
        case allow, deny, terminal
    }

    /// The tools whose call asks the user a question in the Codex terminal.
    static let questionTools: Set<String> = ["request_user_input", "request_user_input_async"]
    private static let questionPrefix = "question-"

    /// The Approval of a `PermissionRequest` payload, with the id that its hook gave it. Its `call` is the newest call in
    /// `entries` that has no output yet and runs the payload's command: Codex asks before it runs the call, and the payload
    /// has no call id. Nil for a payload of another event.
    public static func approval(id: String, payload: JSONValue, entries: [Entry]) -> Approval? {
        guard payload["hook_event_name"]?.string == "PermissionRequest", let tool = payload["tool_name"]?.string else { return nil }
        let input = payload["tool_input"] ?? .object([:])
        let command = command(in: input)
        var body: [String] = []
        if let description = input["description"]?.string, !description.isEmpty { body.append(description) }
        let title: String
        switch (tool, command) {
        case ("apply_patch", let patch?):
            title = "Apply a patch?"
            body.append(patch)
        case (_, let command?):
            let firstLine = command.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? ""
            let shown = firstLine.count > 80 ? String(firstLine.prefix(80)) + "…" : firstLine
            title = "Run `\(shown)`?"
            if shown != command { body.append(command) }
        default:
            title = "Allow \(tool)?"
            body.append(json(input))
        }
        return Approval(id: id, kind: .tool, title: title, body: body.joined(separator: "\n\n"),
                        call: command.flatMap { call(running: $0, in: entries) }, terminal: .blocked,
                        options: [option(.allow, "Allow", style: .primary), option(.deny, "Deny…", style: .destructive, takesText: true),
                                  option(.terminal, "Answer in Terminal", toTerminal: true)])
    }

    /// The hook's output for `answer` to the Approval made from `payload`. Nil for an answer that the Approval does not
    /// offer: Codex takes no updated input or permissions, so a question's picks and "Always allow" have no output.
    public static func decision(for answer: ApprovalAnswer, payload: JSONValue) -> ApprovalDecision? {
        guard approval(id: "", payload: payload, entries: []) != nil, answer.answers == nil, answer.other == nil,
              let option = answer.option.flatMap(OptionID.init(rawValue:)) else { return nil }
        let text = answer.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch option {
        case .allow:
            guard text.isEmpty else { return nil }
            return .decide(output(#""behavior":"allow""#))
        case .deny:
            let message = text.isEmpty ? "The user denied this in the Chat View." : text
            return .decide(output(#""behavior":"deny","message":"# + json(message)))
        case .terminal:
            return .toTerminal
        }
    }

    /// The questions that Codex asks in its terminal now: each `request_user_input` call with no output, no user input
    /// after it, and no aborted turn after it, as when Esc in the terminal ends the turn and Codex writes no output.
    /// Each is read-only: its one option sends the user to the terminal, and its id names its call.
    public static func questions(in entries: [Entry], markers: [Marker]) -> [Approval] {
        let answered = Set(entries.lazy.filter { $0.role == .toolResult }.compactMap(\.call))
        let lastUser = entries.lastIndex { $0.role == .user } ?? -1
        let lastAborted = markers.last { $0.kind == .aborted }?.before ?? 0
        return entries.enumerated().compactMap { at, entry in
            guard at > lastUser, entry.index >= lastAborted, entry.role == .toolCall, let tool = entry.tool,
                  questionTools.contains(tool), let call = entry.call, !answered.contains(call) else { return nil }
            let asked = questions(entry.text)
            return Approval(id: questionPrefix + call, kind: .question,
                            title: asked.count == 1 ? "Codex asks" : "Codex asks \(asked.count) questions",
                            body: asked.joined(separator: "\n\n"), call: call, terminal: .live,
                            options: [option(.terminal, "Answer in Terminal", style: .primary, toTerminal: true)])
        }
    }

    /// Why the question `id` of this conversation cannot take an answer: nil while Codex asks it, `stale` after it
    /// stopped asking it, `unknown` when it never asked it.
    static func refusal(question id: String, entries: [Entry], markers: [Marker]) -> ApprovalAnswerResult.Refusal? {
        if questions(in: entries, markers: markers).contains(where: { $0.id == id }) { return nil }
        let asked = entries.contains { entry in
            entry.role == .toolCall && entry.tool.map(questionTools.contains) == true && entry.call.map { questionPrefix + $0 } == id
        }
        return asked ? .stale : .unknown
    }

    /// Whether `id` names a read-only question, which no hook holds.
    public static func isQuestion(_ id: String) -> Bool { id.hasPrefix(questionPrefix) }

    // MARK: - Text

    /// Each question of a `request_user_input` input, with its options and their descriptions, one per line.
    private static func questions(_ arguments: String) -> [String] {
        let input = (try? JSONDecoder().decode(JSONValue.self, from: Data(arguments.utf8))) ?? .null
        return (input["questions"]?.array ?? []).map { question in
            let options = (question["options"]?.array ?? []).map { option in
                let label = option["label"]?.string ?? ""
                let description = option["description"]?.string ?? ""
                return "• " + label + (description.isEmpty ? "" : ": " + description)
            }
            return ([question["question"]?.string ?? ""] + options).joined(separator: "\n")
        }
    }

    /// The newest call with no output that runs exactly `command`. Codex runs a command from the arguments of an
    /// `exec_command` or `shell` call, or from the code of an `exec` call, where the command is a whole string literal.
    static func call(running command: String, in entries: [Entry]) -> String? {
        guard !command.isEmpty else { return nil }
        let answered = Set(entries.lazy.filter { $0.role == .toolResult }.compactMap(\.call))
        let literal = json(command)
        return entries.last { entry in
            guard entry.role == .toolCall, let call = entry.call, !answered.contains(call) else { return false }
            guard let input = try? JSONDecoder().decode(JSONValue.self, from: Data(entry.text.utf8)), case .object = input else {
                return entry.text.contains(literal)
            }
            return self.command(in: input) == command
        }?.call
    }

    /// The command of a tool input: `cmd` or `command`, as a string or as an argv array that spaces join.
    private static func command(in input: JSONValue) -> String? {
        let value = input["cmd"] ?? input["command"]
        return value?.string ?? value?.array?.compactMap(\.string).joined(separator: " ")
    }

    private static func option(_ id: OptionID, _ label: String, style: Approval.Option.Style = .normal, takesText: Bool = false,
                               toTerminal: Bool = false) -> Approval.Option {
        Approval.Option(id: id.rawValue, label: label, style: style, takesText: takesText, toTerminal: toTerminal)
    }

    private static func output(_ decision: String) -> String {
        #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"# + decision + "}}}"
    }

    private static func json(_ value: some Encodable) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }
}
