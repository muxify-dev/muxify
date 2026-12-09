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

    private var pane = TranscriptFacts()
    /// How many of the Pane's Entries were folded.
    private var folded = 0
    private var follows: [String: Follow] = [:]
    /// Every sub-agent at every depth whose call its parent's Transcript has, in the order the calls were made.
    private(set) var list: [Subagent] = []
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

    /// Reads what each sub-agent's file gained and makes the list again at `now`. Whether the list changed.
    mutating func refresh(threads: [FoundThread], now: Date) -> Bool {
        for thread in threads { read(thread) }
        var made: [(order: (Date, Int), subagent: Subagent)] = []
        var deadline: Date?
        for (position, thread) in threads.enumerated() {
            let parent = thread.parent.map { follows[$0]?.facts } ?? pane
            // A sub-agent shows once its parent's Transcript has its call: a meta file of a call not written yet, or of
            // a parent not read yet, waits.
            guard let parent, let call = parent.calls[thread.call] else { continue }
            let own = follows[thread.ref.id]?.facts ?? TranscriptFacts()
            let running = SubagentRun.isRunning(call: call, lastNotice: parent.notified[thread.ref.id], lastOwn: own.lastWrote,
                                                waits: own.waits(at: now))
            let activity = own.activity(of: thread.ref.id)
            made.append(((call.at ?? .distantPast, position),
                         Subagent(thread: thread.ref.id, parent: thread.parent, title: thread.ref.title, name: thread.name, running: running,
                                  tools: activity.tools, now: running ? activity.now : nil)))
            if let next = own.nextDeadline(after: now), next < deadline ?? .distantFuture { deadline = next }
        }
        nextDeadline = deadline
        let sorted = made.sorted { $0.order < $1.order }.map(\.subagent)
        threadActivity = sorted.compactMap { subagent in
            guard subagent.running, subagent.parent == nil, follows[subagent.thread] != nil else { return nil }
            return ThreadActivity(thread: subagent.thread, tools: subagent.tools, now: subagent.now)
        }
        guard sorted != list else { return false }
        list = sorted
        return true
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
