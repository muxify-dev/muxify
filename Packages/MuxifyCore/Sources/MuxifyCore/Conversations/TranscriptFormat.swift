import Foundation

/// An Entry as a vendor decoder gives it, before the reader numbers it.
struct EntryPart {
    let at: Date?
    let role: Entry.Role
    var tool: String? = nil
    let text: String
    var call: String? = nil
    var meta: Entry.Meta? = nil
    var notice: Entry.Notice? = nil
}

/// What a decoder reads from one record, in the order of the conversation. The reader turns the items into Entries and
/// Markers and Turn Spans in one pass, so no vendor decoder counts indexes or turns.
enum TranscriptItem {
    case entry(EntryPart)
    /// Sits before the Entry that it explains: the Marker's `before` is that Entry's index.
    case marker(Marker.Kind, at: Date?)
    /// A user turn begins here. It comes before the user Entry that opens the turn.
    case turnStart(at: Date?)
    /// A duration record with no outcome keeps the last outcome of the turn, or gives it `done`.
    case turnEnd(TurnSpan.End?, at: Date?, duration: TurnDuration = .elapsed)
    /// What a record says of the Agent's background tasks, or that the Agent wrote it. It makes no Entry.
    case task(TaskEvent)
    /// The conversation went on in another process, under another id. Claude Code writes it when a session moves to the background.
    case continued(at: Date?)

    enum TurnDuration {
        case recorded(Int?)
        case elapsed
    }
}

/// What a record of a Transcript says that the Host's rule of which sub-agents run reads (`SubagentRun`). Only Claude
/// Code writes these facts.
enum TaskEvent: Equatable {
    /// The Agent wrote a user or an assistant record at this time: it works then.
    case wrote(Date?)
    /// A background shell or a Monitor started. A Monitor that is not persistent ends at `deadline` at the latest.
    case launched(String, kind: BackgroundTask.Kind, title: String, deadline: Date?)
    /// A task notification named the task. `ended`: it says that the task ended, with a status or as a Monitor that expired.
    case notified(String, ended: Bool, at: Date?)
    /// A `TaskStop` stopped the task at this time.
    case stopped(String, at: Date?)
    /// Claude Code's output file of the task ends with its end line (`[killed]` or `[exited with code N]`). No Transcript
    /// records this end.
    case exited(String)
}

/// What a line decoder keeps from one record for a record that comes later.
struct TranscriptMemory {
    /// The tool of each tool call, by the call's id, for the result.
    var toolNames: [String: String] = [:]
    /// The title of each Bash and Monitor call that has no result yet, by the call's id, for the task that its result names.
    var taskTitles: [String: String] = [:]
    /// The report that each Claude sub-agent handed back, by its task id, for the task notification after it.
    var handbacks: [String: String] = [:]
    /// The Codex turn that the Entry counter last opened.
    var codexTurnID: String?
    /// The Codex turn that runs has a user Entry, so the next message that a person sends in it opens a turn of its own.
    var codexTurnHasPrompt = false
}

/// How each Agent CLI writes a conversation. These formats are not a public contract, so a record that a decoder does
/// not know gives no Entries and no Markers. Thinking is never an Entry, and each part of a vendor message is an Entry of
/// its own.
enum TranscriptFormat {
    /// One JSON record on each line.
    case jsonLines((_ record: [String: Any], _ memory: inout TranscriptMemory) -> [TranscriptItem])
    /// One JSON document, as `opencode export` prints it.
    case document((_ root: Any) -> [TranscriptItem])

    static func of(_ kind: AgentKind) -> TranscriptFormat {
        switch kind {
        case .claude: return .jsonLines(claude)
        case .codex: return .jsonLines(codex)
        case .pi: return .jsonLines(pi)
        case .opencode: return .document(opencode)
        // A named Agent writes no Transcript; its Chat Adapter sends the Entries.
        case .named: return .document { _ in [] }
        }
    }

    /// A user Entry that opens a turn.
    private static func prompt(at: Date?, text: String) -> [TranscriptItem] {
        [.turnStart(at: at), .entry(EntryPart(at: at, role: .user, text: text))]
    }

    private static let claudeInterruptPrefix = "[Request interrupted by user"

    /// Claude Code writes the text that a person pasted, or that a Chat View sent as a paste, inside
    /// `<pasted_content id="…">` and `</pasted_content id="…">` on lines of their own. The apps show what was pasted.
    private static let claudePaste = try! NSRegularExpression(pattern: #"<pasted_content id="([^"]*)">\n?([\s\S]*?)\n?</pasted_content id="\1">"#)

    /// A Claude prompt that a person sent, with each paste as its text.
    private static func claudePrompt(at: Date?, text: String) -> [TranscriptItem] {
        let range = NSRange(text.startIndex..., in: text)
        guard claudePaste.firstMatch(in: text, range: range) != nil else { return prompt(at: at, text: text) }
        let unwrapped = claudePaste.stringByReplacingMatches(in: text, range: range, withTemplate: "$2")
        return prompt(at: at, text: unwrapped.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func claude(_ record: [String: Any], _ memory: inout TranscriptMemory) -> [TranscriptItem] {
        let type = record["type"] as? String
        if type == "system" {
            let at = date(record["timestamp"])
            switch record["subtype"] as? String {
            case "compact_boundary": return [.marker(.compacted, at: at)]
            case "api_error": return [.marker(.apiError, at: at)]
            case "turn_duration": return [.turnEnd(nil, at: at, duration: .recorded(record["durationMs"] as? Int))]
            default: return []
            }
        }
        if type == "attachment" { return claudeQueuedPrompt(record, &memory) }
        if type == "continued-in" { return [.continued(at: date(record["timestamp"]))] }
        guard let type, type == "user" || type == "assistant" else {
            _ = keepHandback(record["origin"], in: &memory)
            return []
        }
        let at = date(record["timestamp"])
        let facts = claudeTaskFacts(record, type: type, &memory, at: at)
        if keepHandback(record["origin"], in: &memory) { return facts }
        guard record["isMeta"] as? Bool != true, let message = record["message"] as? [String: Any], message["role"] as? String == type else { return facts }
        let role: Entry.Role = type == "user" ? .user : .assistant
        let isSummary = record["isCompactSummary"] as? Bool == true
        // Claude Code writes a finished background task or an automatic continuation as user text. It belongs to
        // the turn that is running, so only text that someone sent opens a turn.
        let origin = (record["origin"] as? [String: Any])?["kind"] as? String
        let isMachineMade = origin == "task-notification" || origin == "auto-continuation"
        func words(_ text: String) -> [TranscriptItem] {
            guard role == .user else { return [.entry(EntryPart(at: at, role: role, text: text))] }
            if isSummary { return [.entry(EntryPart(at: at, role: role, text: text, meta: .compactSummary))] }
            if text.hasPrefix(claudeInterruptPrefix) {
                return [.marker(.aborted, at: at), .entry(EntryPart(at: at, role: role, text: text, meta: .interrupt)),
                        .turnEnd(.aborted, at: at)]
            }
            if let harness = ClaudeHarnessRecord(text, origin: origin) { return harness.withHandback(from: &memory).items(at: at) }
            return isMachineMade ? [.entry(EntryPart(at: at, role: role, text: text))] : claudePrompt(at: at, text: text)
        }
        let isAPIError = record["isApiErrorMessage"] as? Bool == true
        let errorMarker: [TranscriptItem] = isAPIError ? [.marker(.apiError, at: at)] : []
        let end: [TranscriptItem] = switch message["stop_reason"] as? String {
        case _ where role == .assistant && isAPIError: [.turnEnd(.failed, at: at)]
        // A later turn_duration record supplies the measured end and duration when Claude Code writes it.
        case "end_turn" where role == .assistant: [.turnEnd(.done, at: at)]
        default: []
        }
        if let text = message["content"] as? String { return facts + errorMarker + words(text) + end }
        return facts + errorMarker + (message["content"] as? [[String: Any]] ?? []).flatMap { part -> [TranscriptItem] in
            switch part["type"] as? String {
            case "text":
                return (part["text"] as? String).map(words) ?? []
            case "tool_use":
                let name = part["name"] as? String ?? ""
                let id = part["id"] as? String
                if let id {
                    memory.toolNames[id] = name
                    if name == "Bash" || name == "Monitor" { memory.taskTitles[id] = taskTitle(of: part["input"]) }
                }
                return [.entry(EntryPart(at: at, role: .toolCall, tool: name, text: compactJSON(part["input"]), call: id))]
            case "tool_result":
                let id = part["tool_use_id"] as? String
                return [.entry(EntryPart(at: at, role: .toolResult, tool: id.flatMap { memory.toolNames[$0] }, text: text(of: part["content"]),
                                         call: id))]
            default:
                return []
            }
        } + end
    }

    /// The task facts of a user or an assistant record: that the Agent wrote it, and what its tool result says of a
    /// background task. Claude Code puts the result's fields in `toolUseResult`: a background shell's `backgroundTaskId`, a
    /// Monitor's `taskId`, `timeoutMs` and `persistent`, and the `task_id` that a `TaskStop` stopped.
    private static func claudeTaskFacts(_ record: [String: Any], type: String, _ memory: inout TranscriptMemory, at: Date?) -> [TranscriptItem] {
        var facts: [TranscriptItem] = [.task(.wrote(at))]
        // A task's notification, also a Monitor's event that is no Notice, and also the meta record that Claude Code writes
        // when it wakes an idle sub-agent for its own task.
        if type == "user", (record["origin"] as? [String: Any])?["kind"] as? String == "task-notification" {
            facts += ClaudeHarnessRecord.notified(in: text(of: (record["message"] as? [String: Any])?["content"]), at: at)
        }
        let calls = ((record["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? [])
            .compactMap { $0["type"] as? String == "tool_result" ? $0["tool_use_id"] as? String : nil }
        let tool = calls.first.flatMap { memory.toolNames[$0] }
        // A call's title is dropped with its result, whether or not the result started a task.
        let titles = calls.compactMap { memory.taskTitles.removeValue(forKey: $0) }
        guard let result = record["toolUseResult"] as? [String: Any] else { return facts }
        let title = titles.first ?? tool ?? "Bash"
        if let task = result["backgroundTaskId"] as? String {
            facts.append(.task(.launched(task, kind: .shell, title: title, deadline: nil)))
        } else if tool == "Monitor", let task = result["taskId"] as? String {
            let persistent = result["persistent"] as? Bool ?? false
            let timeout = (result["timeoutMs"] as? NSNumber)?.doubleValue
            let deadline = persistent ? nil : timeout.flatMap { ms in at.map { $0.addingTimeInterval(ms / 1000) } }
            facts.append(.task(.launched(task, kind: .monitor, title: title, deadline: deadline)))
        } else if tool == "TaskStop", let task = result["task_id"] as? String {
            facts.append(.task(.stopped(task, at: at)))
        }
        return facts
    }

    /// What a background task is called: the call's `description` when it has one, else its command in a few words.
    private static func taskTitle(of input: Any?) -> String {
        if let description = (input as? [String: Any])?["description"] as? String {
            let line = ToolSummary.firstLine(description.trimmingCharacters(in: .whitespacesAndNewlines))
            if !line.isEmpty { return line }
        }
        return ToolSummary.of(compactJSON(input))
    }

    /// Claude Code queues what arrives while it works. When it gives a queued text to the model during the turn, it writes
    /// the text only as a `queued_command` attachment, never as a user record, so the attachment is the one place it is.
    /// A prompt that a person sent opens a turn; an older Claude Code wrote no origin for it. A finished background task
    /// is a Notice, as its user record is when the Agent was idle, and only that Notice ends the task's thread. Other
    /// queued text that no person sent, such as a sub-agent's hand-back, gives no Entry.
    private static func claudeQueuedPrompt(_ record: [String: Any], _ memory: inout TranscriptMemory) -> [TranscriptItem] {
        guard let attachment = record["attachment"] as? [String: Any], attachment["type"] as? String == "queued_command" else { return [] }
        if keepHandback(attachment["origin"], in: &memory) { return [] }
        let origin = (attachment["origin"] as? [String: Any])?["kind"] as? String
        let text = attachment["prompt"] as? String ?? self.text(of: attachment["prompt"])
        let at = date(record["timestamp"])
        switch attachment["commandMode"] as? String {
        case "task-notification":
            let notified = ClaudeHarnessRecord.notified(in: text, at: at)
            guard let notice = ClaudeHarnessRecord(text, origin: origin), case .notice = notice else { return notified }
            return notified + notice.withHandback(from: &memory).items(at: at)
        case "prompt":
            guard origin == nil || origin == "human", !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
            return claudePrompt(at: at, text: text)
        default:
            return []
        }
    }

    /// A sub-agent's hand-back is its final report, which Claude Code gives to the Agent as a message from the sub-agent:
    /// a meta user record when the Agent is idle, a queued attachment in a turn. Its task notification comes after it and
    /// only points to it, so the report is kept for that notice to show. Whether `origin` was a hand-back.
    private static func keepHandback(_ origin: Any?, in memory: inout TranscriptMemory) -> Bool {
        guard let origin = origin as? [String: Any], origin["kind"] as? String == "peer", origin["handback"] as? Bool == true else { return false }
        if let task = origin["senderTaskId"] as? String, let report = origin["handbackReportText"] as? String,
           !report.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            memory.handbacks[task] = report
        }
        return true
    }

    /// Codex writes each message twice: as an event and as a model response item. Messages come from the events, which
    /// leave out the instructions that Codex adds to the conversation, and tool calls come from the response items.
    private static func codex(_ record: [String: Any], _ memory: inout TranscriptMemory) -> [TranscriptItem] {
        guard let payload = record["payload"] as? [String: Any] else { return [] }
        let at = date(record["timestamp"])
        func entry(_ role: Entry.Role, _ text: String) -> [TranscriptItem] { [.entry(EntryPart(at: at, role: role, text: text))] }
        switch (record["type"] as? String, payload["type"] as? String) {
        case ("compacted", _):
            return [.marker(.compacted, at: at)]
        case ("event_msg", "task_started"):
            memory.codexTurnID = payload["turn_id"] as? String
            memory.codexTurnHasPrompt = false
            return [.turnStart(at: unixDate(payload["started_at"]))]
        case ("event_msg", "task_complete"), ("event_msg", "turn_aborted"):
            let aborted = payload["type"] as? String == "turn_aborted"
            let markers: [TranscriptItem] = aborted ? [.marker(.aborted, at: at)] : []
            // A Transcript can contain an abort without the start of that turn.
            if let active = memory.codexTurnID, let ended = payload["turn_id"] as? String, active != ended { return markers }
            let atEnd = unixDate(payload["completed_at"]) ?? (aborted ? at : nil)
            return markers + [.turnEnd(aborted ? .aborted : .done, at: atEnd, duration: .recorded(payload["duration_ms"] as? Int))]
        case ("event_msg", "error"):
            return [.marker(.apiError, at: at)]
        case ("event_msg", "user_message"):
            return codexPrompt(at: at, texts: (payload["message"] as? String).map { [$0] } ?? [], &memory)
        case ("event_msg", "agent_message"):
            return (payload["message"] as? String).map { entry(.assistant, $0) } ?? []
        case ("event_msg", "item_completed"):
            guard let item = payload["item"] as? [String: Any] else { return [] }
            let texts = (item["content"] as? [[String: Any]] ?? []).compactMap { part in
                (part["type"] as? String)?.lowercased() == "text" ? part["text"] as? String : nil
            }
            switch item["type"] as? String {
            case "UserMessage": return codexPrompt(at: at, texts: texts, &memory)
            case "AgentMessage": return texts.flatMap { entry(.assistant, $0) }
            default: return []
            }
        case ("response_item", "function_call"), ("response_item", "custom_tool_call"):
            let name = payload["name"] as? String ?? ""
            let id = payload["call_id"] as? String
            if let id { memory.toolNames[id] = name }
            let input = payload["arguments"] as? String ?? payload["input"] as? String ?? ""
            let parsed = (try? JSONSerialization.jsonObject(with: Data(input.utf8), options: .fragmentsAllowed))
            return [.entry(EntryPart(at: at, role: .toolCall, tool: name, text: parsed.map(compactJSON) ?? input, call: id))]
        case ("response_item", "function_call_output"), ("response_item", "custom_tool_call_output"):
            let id = payload["call_id"] as? String
            return [.entry(EntryPart(at: at, role: .toolResult, tool: id.flatMap { memory.toolNames[$0] }, text: text(of: payload["output"]),
                                     call: id))]
        default:
            return []
        }
    }

    /// Codex gives a message that a person sends while it works to the turn that runs, with no `task_started` before it.
    /// Such a message opens a turn, as a Claude prompt queued in a turn does, so that it takes a Pending Message. Text that
    /// Codex writes under a leading tag, such as the answer to its question tool, stays in the turn that runs.
    private static func codexPrompt(at: Date?, texts: [String], _ memory: inout TranscriptMemory) -> [TranscriptItem] {
        guard let first = texts.first else { return [] }
        let entries = texts.map { TranscriptItem.entry(EntryPart(at: at, role: .user, text: $0)) }
        let sentInTurn = memory.codexTurnHasPrompt && first.range(of: #"^<[a-z][a-z_]*>"#, options: .regularExpression) == nil
        memory.codexTurnHasPrompt = true
        return sentInTurn ? [.turnStart(at: at)] + entries : entries
    }

    private static func pi(_ record: [String: Any], _ memory: inout TranscriptMemory) -> [TranscriptItem] {
        guard record["type"] as? String == "message", let message = record["message"] as? [String: Any] else { return [] }
        let at = date(record["timestamp"])
        let role: Entry.Role
        switch message["role"] as? String {
        case "user": role = .user
        case "assistant": role = .assistant
        case "toolResult":
            return [.entry(EntryPart(at: at, role: .toolResult, tool: message["toolName"] as? String, text: text(of: message["content"]),
                                     call: message["toolCallId"] as? String))]
        default: return []
        }
        func words(_ text: String) -> [TranscriptItem] {
            role == .user ? prompt(at: at, text: text) : [.entry(EntryPart(at: at, role: role, text: text))]
        }
        let end: [TranscriptItem] = switch message["stopReason"] as? String {
        case "stop" where role == .assistant: [.turnEnd(.done, at: at)]
        case "error" where role == .assistant: [.turnEnd(.failed, at: at)]
        default: []
        }
        if let text = message["content"] as? String { return words(text) + end }
        return (message["content"] as? [[String: Any]] ?? []).flatMap { part -> [TranscriptItem] in
            switch part["type"] as? String {
            case "text": return (part["text"] as? String).map(words) ?? []
            case "toolCall":
                return [.entry(EntryPart(at: at, role: .toolCall, tool: part["name"] as? String, text: compactJSON(part["arguments"]),
                                         call: part["id"] as? String))]
            default: return []
            }
        } + end
    }

    /// OpenCode keeps a tool call and its result in one part, so that part gives two Entries.
    private static func opencode(_ root: Any) -> [TranscriptItem] {
        guard let messages = (root as? [String: Any])?["messages"] as? [[String: Any]] else { return [] }
        return messages.flatMap { message -> [TranscriptItem] in
            let info = message["info"] as? [String: Any]
            let role: Entry.Role
            switch info?["role"] as? String {
            case "user": role = .user
            case "assistant": role = .assistant
            default: return []
            }
            let time = info?["time"] as? [String: Any]
            let at = unixDate(time?["created"], unitsPerSecond: 1000)
            let entries = (message["parts"] as? [[String: Any]] ?? []).flatMap { part -> [TranscriptItem] in
                switch part["type"] as? String {
                case "text":
                    guard let text = part["text"] as? String else { return [] }
                    return role == .user ? prompt(at: at, text: text) : [.entry(EntryPart(at: at, role: role, text: text))]
                case "tool":
                    let name = part["tool"] as? String
                    let id = part["callID"] as? String
                    let state = part["state"] as? [String: Any]
                    let call = TranscriptItem.entry(EntryPart(at: at, role: .toolCall, tool: name, text: compactJSON(state?["input"]), call: id))
                    guard let output = state?["output"] as? String ?? state?["error"] as? String else { return [call] }
                    return [call, .entry(EntryPart(at: at, role: .toolResult, tool: name, text: output, call: id))]
                default:
                    return []
                }
            }
            guard role == .assistant, info?["finish"] as? String == "stop" else { return entries }
            return entries + [.turnEnd(.done, at: unixDate(time?["completed"], unitsPerSecond: 1000))]
        }
    }

    private static func unixDate(_ value: Any?, unitsPerSecond: Double = 1) -> Date? {
        guard let timestamp = value as? Double else { return nil }
        return Date(timeIntervalSince1970: timestamp / unitsPerSecond)
    }

    private static func date(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)) ?? (try? Date.ISO8601FormatStyle().parse(text))
    }

    /// A tool result is a string, or a list of parts of which only the text parts count.
    private static func text(of content: Any?) -> String {
        if let text = content as? String { return text }
        return (content as? [[String: Any]] ?? []).compactMap { part in
            ["text", "input_text", "output_text"].contains(part["type"] as? String ?? "") ? part["text"] as? String : nil
        }.joined(separator: "\n")
    }

    private static func compactJSON(_ value: Any?) -> String {
        guard let value, let data = try? JSONSerialization.data(withJSONObject: value,
                                                                options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
        else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}
