import Foundation

/// The Host's one owner of the sub-agents of a Pane's conversation (ADR 0131). It folds the Pane's Transcript and follows
/// the own Transcript of every sub-agent at every depth, reading only the bytes that came since the last look, and keeps
/// for each Transcript only the facts of `SubagentRun`'s rule and its activity (`TranscriptFacts`), not its Entries: a
/// session can hold tens of megabytes of finished sub-agents. It gives the whole list, which the feed sends as the
/// `subagents` item.
struct SubagentLedger {
    /// One sub-agent's own Transcript, as far as it was read.
    private struct Follow {
        var decoder: TranscriptDecoder
        var offset: UInt64 = 0
        var facts = TranscriptFacts()
    }

    /// How soon the list is made again while a task is open: Claude Code's output file of a task can end with no record.
    private static let openTaskPoll: TimeInterval = 5

    /// The session's `tasks` folder, with Claude Code's output file of each task. Nil when it is not known.
    private let tasksFolder: URL?

    init(tasksFolder: URL? = nil) { self.tasksFolder = tasksFolder }

    private var pane = TranscriptFacts()
    /// How many of the Pane's Entries were folded.
    private var folded = 0
    private var follows: [String: Follow] = [:]
    /// Every sub-agent at every depth whose call its parent's Transcript has, in the order the calls were made.
    private(set) var list: [Subagent] = []
    /// The background shells and Monitors that run now, in the order they started: the Pane's own, and each followed
    /// sub-agent's whose call its parent's Transcript has.
    private(set) var tasks: [BackgroundTask] = []
    /// When a Monitor of a sub-agent ends with no record: the list must be made again then.
    private(set) var nextDeadline: Date?
    /// The same facts in the form of ADR 0119, for a client that did not declare `subagents`: the activity of each running
    /// sub-agent of the Pane's Agent whose own Transcript was read, in the order of `list`.
    private(set) var threadActivity: [ThreadActivity] = []

    /// Folds what the Pane's Transcript gained: the Entries from the last fold on, and its task facts.
    mutating func foldPane(entries: [Entry], tasks: [TaskEvent]) {
        for entry in entries.dropFirst(folded) { pane.add(entry) }
        folded = max(folded, entries.count)
        for event in tasks { pane.add(event) }
    }

    /// Reads what each sub-agent's file gained and makes the lists again at `now`. Whether the list of sub-agents or the list
    /// of tasks changed.
    mutating func refresh(threads: [FoundThread], now: Date) -> Bool {
        for thread in threads { read(thread) }
        endTasksWithEndLine()
        var made: [(order: (Date, Int), subagent: Subagent)] = []
        // The Pane's own tasks come before a sub-agent's that started at the same time.
        var live: [(order: (Date, Int), task: BackgroundTask)] = pane.running(at: now).map {
            (($0.start ?? .distantPast, -1), BackgroundTask(id: $0.id, kind: $0.kind, title: $0.title))
        }
        var deadline = pane.nextDeadline(after: now)
        let byID = Dictionary(threads.map { ($0.ref.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (position, thread) in threads.enumerated() {
            let parent = thread.parent.map { follows[$0]?.facts } ?? pane
            // A sub-agent shows once its parent's Transcript has its call: a meta file of a call not written yet, or of
            // a parent not read yet, waits.
            guard let parent, let call = parent.calls[thread.call] else { continue }
            let own = follows[thread.ref.id]?.facts ?? TranscriptFacts()
            let stoppedAt = stopped(thread, byID)
            let running = SubagentRun.isRunning(call: call, lastNotice: parent.notified[thread.ref.id], stopped: stoppedAt,
                                                lastOwn: own.lastWrote, waits: own.waits(at: now))
            let activity = own.activity(of: thread.ref.id)
            // Claude Code ends the tasks of a stopped sub-agent with it: only a task that started after the stop runs.
            live += own.running(at: now).filter { task in
                guard let stoppedAt else { return true }
                return stoppedAt > .distantPast && task.start.map { $0 > stoppedAt } ?? false
            }.map { (($0.start ?? .distantPast, position), BackgroundTask(id: $0.id, owner: thread.ref.id, kind: $0.kind, title: $0.title)) }
            made.append(((call.at ?? .distantPast, position),
                         Subagent(thread: thread.ref.id, parent: thread.parent, title: thread.ref.title, name: thread.name, running: running,
                                  tools: activity.tools, now: running ? activity.now : nil)))
            if let next = own.nextDeadline(after: now), next < deadline ?? .distantFuture { deadline = next }
        }
        if pane.hasOpenTask || follows.values.contains(where: { $0.facts.hasOpenTask }) {
            let poll = now.addingTimeInterval(Self.openTaskPoll)
            deadline = min(deadline ?? poll, poll)
        }
        nextDeadline = deadline
        let sorted = made.sorted { $0.order < $1.order }.map(\.subagent)
        threadActivity = sorted.compactMap { subagent in
            guard subagent.running, subagent.parent == nil, follows[subagent.thread] != nil else { return nil }
            return ThreadActivity(thread: subagent.thread, tools: subagent.tools, now: subagent.now)
        }
        let tasks = live.sorted { $0.order < $1.order }.map(\.task)
        let changed = sorted != list || tasks != self.tasks
        list = sorted
        self.tasks = tasks
        return changed
    }

    /// Ends each open task of the Pane and of every followed sub-agent whose output file ends with its end line. Claude Code
    /// writes no notification for some tasks that were killed or exited. A file that is not there changes nothing.
    private mutating func endTasksWithEndLine() {
        guard let tasksFolder else { return }
        func ended(_ facts: TranscriptFacts) -> [String] {
            facts.openTasks.filter { Self.endLine(of: tasksFolder.appendingPathComponent($0 + ".output")) }
        }
        for task in ended(pane) { pane.add(.exited(task)) }
        for (id, follow) in follows {
            for task in ended(follow.facts) { follows[id]?.facts.add(.exited(task)) }
        }
    }

    /// Whether the last non-empty line of the file is `[killed]` or `[exited with code N]`. Only its last bytes are read.
    private static func endLine(of file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), (try? handle.seek(toOffset: size - min(size, 256))) != nil,
              let tail = try? handle.readToEnd() else { return false }
        let last = String(decoding: tail, as: UTF8.self).split(whereSeparator: \.isNewline)
            .last { !$0.allSatisfy(\.isWhitespace) }
        guard let line = last?.trimmingCharacters(in: .whitespaces) else { return false }
        return line == "[killed]" || line.range(of: #"^\[exited with code -?\d+\]$"#, options: .regularExpression) != nil
    }

    /// The latest stop or kill of the thread or of a thread above it, each recorded in the Transcript of its own parent.
    /// Claude Code ends a stopped sub-agent's own sub-agents with it and writes no Notice for them. A meta file can name a
    /// parent that is not in `byID` yet; a loop of parents ends at the first thread seen again.
    private func stopped(_ thread: FoundThread, _ byID: [String: FoundThread]) -> Date? {
        var latest: Date?
        var seen: Set<String> = []
        var next: FoundThread? = thread
        while let current = next, seen.insert(current.ref.id).inserted {
            let parent = current.parent.map { follows[$0]?.facts } ?? pane
            if let at = parent?.stopped[current.ref.id] { latest = max(latest ?? at, at) }
            next = current.parent.flatMap { byID[$0] }
        }
        return latest
    }

    /// Decodes the bytes of the thread's file after what was read. A file that got shorter is read again from the start.
    private mutating func read(_ thread: FoundThread) {
        let id = thread.ref.id
        guard let size = (try? FileManager.default.attributesOfItem(atPath: thread.file.path)[.size]) as? UInt64 else { return }
        var follow = follows[id] ?? Follow(decoder: TranscriptDecoder(kind: thread.ref.kind, collectTasks: true))
        if size < follow.offset { follow = Follow(decoder: TranscriptDecoder(kind: thread.ref.kind, collectTasks: true)) }
        guard size > follow.offset else {
            follows[id] = follow
            return
        }
        if let handle = try? FileHandle(forReadingFrom: thread.file) {
            defer { try? handle.close() }
            do {
                try handle.seek(toOffset: follow.offset)
                while let chunk = try handle.read(upToCount: 1 << 16), !chunk.isEmpty {
                    follow.decoder.append(chunk)
                    follow.offset += UInt64(chunk.count)
                    fold(&follow)
                }
            } catch {}
            follow.decoder.append(Data(), endOfInput: true)
            fold(&follow)
        }
        follows[id] = follow
    }

    private func fold(_ follow: inout Follow) {
        for entry in follow.decoder.takeEntries() { follow.facts.add(entry) }
        for event in follow.decoder.takeTasks() { follow.facts.add(event) }
    }
}
