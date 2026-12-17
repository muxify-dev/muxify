import Foundation

/// One sub-agent of a Pane's conversation, at any depth, as the Host says it stands. The Conversation Feed's `subagents`
/// item holds all of them, and an app draws them as they are: it holds no rule of its own (ADR 0131).
public struct Subagent: Equatable, Sendable {
    /// The call that the sub-agent runs now.
    public struct Now: Codable, Equatable, Sendable {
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
    /// The sub-agent that started this one. Nil for a sub-agent of the Pane's Agent.
    public let parent: String?
    public let title: String
    /// The kind of sub-agent that its call asked for, else the Agent's name.
    public let name: String
    public let running: Bool
    /// The tool calls of its own Transcript that have their result.
    public let tools: Int
    /// The last call that has no result yet. Nil while it thinks, and when it does not run.
    public let now: Now?

    public init(thread: String, parent: String? = nil, title: String, name: String, running: Bool, tools: Int = 0, now: Now? = nil) {
        self.thread = thread
        self.parent = parent
        self.title = title
        self.name = name
        self.running = running
        self.tools = tools
        self.now = now
    }
}

/// What a running sub-agent does now, read from its own Transcript or sent by its Chat Adapter: how many tool calls
/// finished, and the call that runs. It is also the `thread_activity` item (ADR 0119) that the Host sends, from the same
/// facts as the `subagents` list, to a client that did not declare `subagents` (ADR 0131).
public struct ThreadActivity: Equatable, Sendable {
    /// The id of the sub-agent's conversation: `ThreadRef.id`.
    public let thread: String
    /// The tool calls that have their result.
    public let tools: Int
    /// The last tool call that has no result yet. Nil while the sub-agent thinks.
    public let now: Subagent.Now?

    public init(thread: String, tools: Int = 0, now: Subagent.Now? = nil) {
        self.thread = thread
        self.tools = tools
        self.now = now
    }
}

/// The Host's rule of which sub-agents run (ADR 0131). A Notice comes each time a sub-agent stops, and a sub-agent that
/// waits on its own background task wakes when the task's notification comes to it, so the first Notice is not the end.
/// A stop or a kill by its parent is the end: it ends the sub-agent's own tasks too, and Claude Code writes no
/// notification for them.
enum SubagentRun {
    /// Claude Code's result for a call that started a background sub-agent.
    static func isBackgroundLaunch(_ result: Entry) -> Bool {
        result.text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("Async agent launched")
    }

    /// `call` is the call that started the thread, in its parent's Transcript. `lastNotice` is the latest Notice there that
    /// names the thread, `distantPast` for one with no time. `lastOwn` is the latest record of the thread's own Transcript.
    /// `waits`: the thread's own background task has not ended. A record after a Notice with no time cannot be told, so
    /// only `waits` keeps that thread running. `stopped` is the latest time that the thread or a thread above it was
    /// stopped or killed: only a record of its own after that time makes it run again.
    static func isRunning(call: TranscriptFacts.Call, lastNotice: Date?, stopped: Date?, lastOwn: Date?, waits: Bool) -> Bool {
        if let stopped, !(stopped > .distantPast && lastOwn.map { $0 > stopped } ?? false) { return false }
        guard case .answered(_, let launch) = call else { return true }
        guard launch else { return false }
        guard let lastNotice else { return true }
        return waits || (lastNotice > .distantPast && lastOwn.map { $0 > lastNotice } ?? false)
    }
}

/// What one Transcript says that `SubagentRun` reads, folded Entry by Entry and fact by fact, so that a reader of it keeps
/// no Entry: its calls and their results, the latest Notice of each task, its latest record, its open background tasks
/// and its activity.
struct TranscriptFacts {
    enum Call: Equatable {
        case open(at: Date?)
        /// `launch`: the result says that a background sub-agent started.
        case answered(at: Date?, launch: Bool)

        /// When the call was made.
        var at: Date? {
            switch self {
            case .open(let at), .answered(let at, _): at
            }
        }
    }

    /// Every call that has an id, by its id.
    private(set) var calls: [String: Call] = [:]
    /// The latest time that a Notice named each task, `distantPast` for one with no time.
    private(set) var notified: [String: Date] = [:]
    /// The latest time that this Transcript stopped each task with `TaskStop`, or that a Notice said the task was killed,
    /// `distantPast` for one with no time.
    private(set) var stopped: [String: Date] = [:]
    /// The latest user or assistant record.
    private(set) var lastWrote: Date?
    /// A background task that started and did not end.
    struct OpenTask: Equatable {
        let id: String
        let kind: BackgroundTask.Kind
        let title: String
        /// The time of the record that started it, nil when it has none.
        let start: Date?
        /// When a Monitor that is not persistent ends, `distantFuture` for none.
        let deadline: Date
        /// Its place among the tasks of this Transcript, for two that start at one time.
        fileprivate let order: Int
    }

    /// The background tasks that started and did not end, by id.
    private var launched: [String: OpenTask] = [:]
    private var launches = 0
    /// The tasks whose end came before their start.
    private var endedEarly: Set<String> = []
    private var callCount = 0
    /// The calls that have no result yet, in the order they were made. Their summary is made only for the last one, when
    /// asked: most of a Pane's calls never need one.
    private var open: [(call: String, tool: String, input: String)] = []

    mutating func add(_ entry: Entry) {
        switch entry.role {
        case .toolCall:
            callCount += 1
            guard let id = entry.call else { return }
            if calls[id] == nil { calls[id] = .open(at: entry.at) }
            open.append((id, entry.tool ?? "tool", entry.text))
        case .toolResult:
            guard let id = entry.call else { return }
            calls[id] = .answered(at: calls[id]?.at ?? entry.at, launch: SubagentRun.isBackgroundLaunch(entry))
            open.removeAll { $0.call == id }
        case .notice:
            guard let notice = entry.notice, let task = notice.taskID else { return }
            note(task, at: entry.at)
            if notice.status == "killed" { stop(task, at: entry.at) }
        case .user, .assistant, .command, .commandOutput:
            break
        }
    }

    mutating func add(_ event: TaskEvent) {
        switch event {
        case .wrote(let at):
            if let at, at > lastWrote ?? .distantPast { lastWrote = at }
        case .launched(let task, let kind, let title, let deadline):
            guard endedEarly.remove(task) == nil else { return }
            launches += 1
            launched[task] = OpenTask(id: task, kind: kind, title: title, start: lastWrote, deadline: deadline ?? .distantFuture, order: launches)
        case .notified(let task, let ended, let at):
            note(task, at: at)
            if ended { end(task) }
        case .stopped(let task, let at):
            end(task)
            stop(task, at: at)
        case .exited(let task):
            end(task)
        }
    }

    /// The ids of the background tasks that started and did not end.
    var openTasks: [String] { Array(launched.keys) }
    var hasOpenTask: Bool { !launched.isEmpty }

    /// A background task of this Transcript has not ended at `now`.
    func waits(at now: Date) -> Bool { launched.values.contains { now < $0.deadline } }

    /// The tasks that run at `now`, in the order they started: the open ones whose deadline did not pass.
    func running(at now: Date) -> [OpenTask] {
        launched.values.filter { now < $0.deadline }.sorted { $0.order < $1.order }
    }

    /// The first deadline after `now` of an open background task: the rule can change then with no new record.
    func nextDeadline(after now: Date) -> Date? { launched.values.map(\.deadline).filter { $0 > now && $0 != .distantFuture }.min() }

    func activity(of thread: String) -> ThreadActivity {
        ThreadActivity(thread: thread, tools: callCount - open.count,
                       now: open.last.map { Subagent.Now(tool: $0.tool, summary: ToolSummary.of($0.input)) })
    }

    private mutating func note(_ task: String, at: Date?) {
        let at = at ?? .distantPast
        if at > notified[task] ?? .distantPast || notified[task] == nil { notified[task] = at }
    }

    private mutating func stop(_ task: String, at: Date?) {
        stopped[task] = max(stopped[task] ?? .distantPast, at ?? .distantPast)
    }

    private mutating func end(_ task: String) {
        if launched.removeValue(forKey: task) == nil { endedEarly.insert(task) }
    }
}

/// The sub-agents of a conversation that a Chat Adapter serves, from the Entries and the `thread_activity` lines that it
/// sends (ADR 0120). An Adapter gives no Transcript of a Thread, so a background launch runs until a Notice names its
/// Thread. It knows only the Threads of the Entries it was sent.
struct AdapterSubagents {
    private var facts = TranscriptFacts()
    private var threads: [(ref: ThreadRef, call: String, name: String)] = []
    private var activity: [String: ThreadActivity] = [:]

    mutating func add(_ entry: Entry) {
        facts.add(entry)
        guard entry.role == .toolCall, let call = entry.call else { return }
        for ref in entry.threads where !threads.contains(where: { $0.ref.id == ref.id }) {
            let input = try? JSONSerialization.jsonObject(with: Data(entry.text.utf8)) as? [String: Any]
            threads.append((ref, call, input?["subagent_type"] as? String ?? ref.kind.displayName))
        }
    }

    mutating func add(_ activity: ThreadActivity) {
        self.activity[activity.thread] = activity
    }

    var list: [Subagent] {
        threads.compactMap { thread in
            guard let call = facts.calls[thread.call] else { return nil }
            let running = SubagentRun.isRunning(call: call, lastNotice: facts.notified[thread.ref.id], stopped: facts.stopped[thread.ref.id],
                                                lastOwn: nil, waits: false)
            let activity = activity[thread.ref.id] ?? ThreadActivity(thread: thread.ref.id)
            return Subagent(thread: thread.ref.id, title: thread.ref.title, name: thread.name, running: running, tools: activity.tools,
                            now: running ? activity.now : nil)
        }
    }
}
