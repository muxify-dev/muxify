import Foundation

/// The Claude Code Chat Adapter's part of Approvals: a `PermissionRequest` hook payload to an Approval, and an answer to the
/// hook's output (ADR 0107). The output forms are the ones that Claude Code 2.1 took in the spike and in this issue's run.
public enum ClaudeApprovals {
    /// The option ids of a tool Approval.
    public enum ToolOption: String, CaseIterable {
        case allow, always, deny, terminal
    }

    /// The Approval of a `PermissionRequest` payload, with the id that its hook gave it. `entries` are the Pane's
    /// conversation, where the tool call may show: its id becomes `call`. Entries from `newFrom` on came after the
    /// Approval, so a call there is its own even when it has its result: the terminal answered before the tail read the
    /// call. Nil for a payload of another event.
    public static func approval(id: String, payload: JSONValue, entries: [Entry], newFrom: Int? = nil) -> Approval? {
        guard payload["hook_event_name"]?.string == "PermissionRequest", let tool = payload["tool_name"]?.string else { return nil }
        let input = payload["tool_input"] ?? .object([:])
        let thread = payload["agent_id"]?.string.flatMap { $0.isEmpty ? nil : $0 }.map { agent in
            entries.last { $0.thread?.id == agent }?.thread
                ?? ThreadRef(id: agent, kind: .claude, title: payload["agent_type"]?.string ?? "")
        }
        let call = thread == nil ? self.call(tool: tool, input: input, in: entries, newFrom: newFrom ?? entries.count) : nil
        let terminal = Approval.Option(id: ToolOption.terminal.rawValue, label: "Answer in Terminal", toTerminal: true)
        switch tool {
        case "AskUserQuestion":
            return Approval(id: id, kind: .question, title: "\(thread.map(name) ?? "Claude Code") asks a question",
                            body: questionText(input), call: call, thread: thread, terminal: .live, options: [terminal])
        case "ExitPlanMode":
            return Approval(id: id, kind: .plan, title: "Approve the plan?", body: input["plan"]?.string ?? "", call: call, thread: thread,
                            terminal: .live, options: [terminal])
        default:
            let (summary, rest) = summary(tool: tool, input: input)
            var options = [Approval.Option(id: ToolOption.allow.rawValue, label: "Allow once", style: .primary)]
            if !(payload["permission_suggestions"]?.array ?? []).isEmpty {
                options.append(Approval.Option(id: ToolOption.always.rawValue, label: "Always allow…", confirm: true))
            }
            options.append(Approval.Option(id: ToolOption.deny.rawValue, label: "Deny…", style: .destructive, takesText: true))
            options.append(terminal)
            return Approval(id: id, kind: .tool, title: "Allow \(tool): \(summary)?", body: rest, call: call, thread: thread,
                            terminal: .live, options: options)
        }
    }

    /// The hook's output for `option` of the Approval made from `payload`. Nil for an option that the Approval does not
    /// have: the hook runs for every tool, also for a plan or a question, whose card offers only the terminal.
    public static func decision(option: String, text: String?, payload: JSONValue) -> ApprovalDecision? {
        guard approval(id: "", payload: payload, entries: [])?.options.contains(where: { $0.id == option }) == true else { return nil }
        switch ToolOption(rawValue: option) {
        case .allow:
            return .decide(output(Decision(behavior: "allow")))
        case .always:
            return .decide(output(Decision(behavior: "allow", updatedPermissions: payload["permission_suggestions"]?.array ?? [])))
        case .deny:
            let message = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return .decide(output(Decision(behavior: "deny", message: message.isEmpty ? "The user denied this in the Chat View." : message)))
        case .terminal:
            return .toTerminal
        case nil:
            return nil
        }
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

    private static func questionText(_ input: JSONValue) -> String {
        (input["questions"]?.array ?? []).compactMap { $0["question"]?.string }.joined(separator: "\n")
    }

    // MARK: - JSON

    /// The fields in the order of Claude Code's documentation. JSONEncoder does not keep an order, so the text is built here.
    private struct Decision {
        var behavior: String
        var message: String?
        var updatedPermissions: [JSONValue]?
    }

    private static func output(_ decision: Decision) -> String {
        var fields = [#""behavior":"# + json(decision.behavior)]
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
