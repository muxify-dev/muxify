import Foundation

/// A user record that Claude Code writes for its own sake and not for the person: a slash command, what a command
/// printed, a `!` shell command and its output, or a finished background task. Only the leading tag decides, so text
/// that mentions a tag in the middle stays a prompt. An app gets the kind as the Entry's role and draws no XML.
enum ClaudeHarnessRecord {
    case command(String)
    case output(String)
    case notice(result: String, Entry.Notice)

    /// Nil when `text` is not a harness record. A task notification carries `origin.kind == "task-notification"`, or no
    /// origin at all in an older Claude Code; the other records carry no flag.
    init?(_ text: String, origin: String?) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("<command-name>") || text.hasPrefix("<command-message>") {
            let name = Self.body("command-name", in: text) ?? Self.body("command-message", in: text).map { "/" + $0 } ?? ""
            let args = Self.body("command-args", in: text)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self = .command(args.isEmpty ? name : name + " " + args)
        } else if text.hasPrefix("<bash-input>") {
            self = .command("! " + (Self.body("bash-input", in: text) ?? ""))
        } else if text.hasPrefix("<local-command-stdout>") {
            self = .output(Self.printed(Self.body("local-command-stdout", in: text)))
        } else if text.hasPrefix("<bash-stdout>") {
            self = .output(Self.printed(Self.body("bash-stdout", in: text), Self.body("bash-stderr", in: text)))
        } else if text.hasPrefix("<task-notification>"), origin == nil || origin == "task-notification" {
            self = .notice(result: Self.body("result", in: text, last: true)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                           Self.notice(text))
        } else {
            return nil
        }
    }

    /// The items for the record. A command opens a turn, so that a `/compact` sent from a Chat View still takes its
    /// Pending Message; its output and a notice open none.
    func items(at: Date?) -> [TranscriptItem] {
        switch self {
        case .command(let text): [.turnStart(at: at), .entry(EntryPart(at: at, role: .command, text: text))]
        case .output(let text): [.entry(EntryPart(at: at, role: .commandOutput, text: text))]
        case .notice(let result, let notice): [.entry(EntryPart(at: at, role: .notice, text: result, notice: notice))]
        }
    }

    /// A sub-agent's notice only points to the report that it handed back before it, so the notice takes that report as
    /// its result. A report goes to one notice: a later notice for the same task keeps its own result.
    func withHandback(from memory: inout TranscriptMemory) -> ClaudeHarnessRecord {
        guard case .notice(_, let notice) = self, let task = notice.taskID,
              let report = memory.handbacks.removeValue(forKey: task) else { return self }
        return .notice(result: report.trimmingCharacters(in: .whitespacesAndNewlines), notice)
    }

    /// What each `<task-notification>` of `text` says of its task. One record can hold several, and a Monitor's event has
    /// no status: it ends the Monitor only when it says that the Monitor expired.
    static func notified(in text: String, at: Date?) -> [TranscriptItem] {
        text.components(separatedBy: "<task-notification>").dropFirst().compactMap { block in
            guard let task = body("task-id", in: block)?.trimmingCharacters(in: .whitespacesAndNewlines), !task.isEmpty else { return nil }
            let expired = body("event", in: block)?.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("[Monitor expired") == true
            return .task(.notified(task, ended: body("status", in: block) != nil || expired, at: at))
        }
    }

    private static func notice(_ text: String) -> Entry.Notice {
        let usage = text.range(of: "</result>", options: .backwards).map { String(text[$0.upperBound...]) } ?? text
        func count(_ tag: String) -> Int? { body(tag, in: usage).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } }
        return Entry.Notice(status: body("status", in: text)?.trimmingCharacters(in: .whitespacesAndNewlines),
                            summary: body("summary", in: text).map { decodeEntities($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? "",
                            toolUses: count("tool_uses"), durationMs: count("duration_ms"),
                            taskID: body("task-id", in: text).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 })
    }

    /// Stdout, then stderr on a new line when it has text, with the terminal's escape codes removed.
    private static func printed(_ stdout: String?, _ stderr: String? = nil) -> String {
        let parts = [stdout, stderr].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return parts.joined(separator: "\n").replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What lies between `<tag>` and `</tag>`. `last` takes the closing tag that comes last, for a body that may hold
    /// the tag's own name, such as a result.
    private static func body(_ tag: String, in text: String, last: Bool = false) -> String? {
        guard let open = text.range(of: "<\(tag)>"),
              let close = text.range(of: "</\(tag)>", options: last ? .backwards : [], range: open.upperBound..<text.endIndex) else { return nil }
        return String(text[open.upperBound..<close.lowerBound])
    }

    /// `&amp;` goes last, so that `&amp;lt;` becomes `&lt;` and no more.
    private static func decodeEntities(_ text: String) -> String {
        [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")].reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
}
