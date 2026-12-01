import Foundation

/// What a running sub-agent does now, read from its own Transcript: how many tool calls finished, and the call that runs.
/// The feed sends one for each running thread each time the thread's Transcript grows; the latest one for a thread wins.
public struct ThreadActivity: Equatable, Sendable {
    public struct Now: Equatable, Sendable {
        public let tool: String
        /// The call's input in a few words (`ToolSummary`).
        public let summary: String

        public init(tool: String, summary: String) {
            self.tool = tool
            self.summary = summary
        }
    }

    /// The id of the sub-agent's conversation: `ThreadRef.id`.
    public let thread: String
    /// The tool calls that have their result.
    public let tools: Int
    /// The last tool call that has no result yet. Nil while the sub-agent thinks.
    public let now: Now?

    public init(thread: String, tools: Int, now: Now? = nil) {
        self.thread = thread
        self.tools = tools
        self.now = now
    }

    /// The activity of `thread` as its Transcript's `entries` show it.
    init(thread: String, entries: [Entry]) {
        let answered = Set(entries.lazy.filter { $0.role == .toolResult }.compactMap(\.call))
        let calls = entries.filter { $0.role == .toolCall }
        let open = calls.filter { $0.call.map { !answered.contains($0) } ?? false }
        self.init(thread: thread, tools: calls.count - open.count,
                  now: open.last.map { Now(tool: $0.tool ?? "tool", summary: ToolSummary.of($0.text)) })
    }
}

/// When a sub-agent that a tool call started still runs. A call with no result runs. A background launch gets its result
/// at once, so the real end is the task notification that names the thread.
public enum SubagentRun {
    /// Claude Code's result for a call that started a background sub-agent.
    public static func isBackgroundLaunch(_ result: Entry) -> Bool {
        result.text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("Async agent launched")
    }

    /// `result` is the result of the call that started the thread, if it came. `ended` is whether a notice named the thread.
    public static func isRunning(result: Entry?, ended: Bool) -> Bool {
        guard !ended else { return false }
        return result.map(isBackgroundLaunch) ?? true
    }

    /// The ids of the tasks that notices in `entries` say ended.
    public static func endedTasks(in entries: [Entry]) -> Set<String> {
        Set(entries.compactMap { $0.role == .notice ? $0.notice?.taskID : nil })
    }

    /// The threads that `entries` started and that still run, in the order they started.
    static func running(in entries: [Entry]) -> [ThreadRef] {
        let calls = entries.compactMap { entry in entry.role == .toolCall && entry.thread != nil ? entry : nil }
        guard !calls.isEmpty else { return [] }
        let started = Set(calls.compactMap(\.call))
        var results: [String: Entry] = [:]
        for entry in entries where entry.role == .toolResult {
            if let call = entry.call, started.contains(call) { results[call] = entry }
        }
        let ended = endedTasks(in: entries)
        return calls.compactMap { call in
            guard let thread = call.thread, isRunning(result: call.call.flatMap { results[$0] }, ended: ended.contains(thread.id)) else { return nil }
            return thread
        }
    }
}
