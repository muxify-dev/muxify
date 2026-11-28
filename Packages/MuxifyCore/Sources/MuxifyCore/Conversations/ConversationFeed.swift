import Foundation

/// What a Conversation Feed says about the conversation that it follows. A new `id` means that the client drops what it
/// holds and starts again. `count` is the number of Entries at the time of the head, and Entries from `count` on come after
/// it; a head with a smaller count than the client holds means that the Transcript got shorter.
public struct ConversationHead: Equatable, Sendable {
    /// Nil when no Agent runs in the Pane now.
    public var agent: AgentKind?
    /// Nil when the Agent has no conversation yet.
    public var id: String?
    public var count: Int
    public var status: AgentStatus?
    /// The ids of the open Approvals. Always empty until a client can declare `approvals`.
    public var approvals: [String]

    public init(agent: AgentKind?, id: String?, count: Int, status: AgentStatus?, approvals: [String] = []) {
        self.agent = agent
        self.id = id
        self.count = count
        self.status = status
        self.approvals = approvals
    }
}

/// An Entry as the feed sends it: `entry.text` is cut at `ConversationFeed.clipBytes`, and `clipped` says how many UTF-8
/// bytes the whole text has when it was cut.
public struct ConversationEntry: Equatable, Sendable {
    public var entry: Entry
    public var clipped: Int?

    public init(entry: Entry, clipped: Int? = nil) {
        self.entry = entry
        self.clipped = clipped
    }
}

/// One thing the feed sends, in the order of the conversation: a Marker comes before the Entry that it names.
public enum ConversationItem: Equatable, Sendable {
    case head(ConversationHead)
    case entry(ConversationEntry)
    case marker(Marker)
}

/// What a subscriber follows: the Agent in a Pane, or the sub-agent that an Entry started (`parent` is its parent's
/// conversation id).
public enum ConversationTarget: Equatable, Sendable {
    case pane(String)
    case thread(id: String, kind: AgentKind, parent: String)
}

public enum ConversationFeedError: Error, Equatable, LocalizedError {
    /// No conversation with this id is open or can be found.
    case unknownConversation(String)
    case invalidRange(String)
    case noEntry(Int)

    public var errorDescription: String? {
        switch self {
        case .unknownConversation(let id): "no conversation '\(id)'"
        case .invalidRange(let reason): reason
        case .noEntry(let index): "no Entry \(index)"
        }
    }
}

/// An Agent's conversation as a feed of Entries and Markers, for the Host Server's `conversation` capability and for the
/// Mac's own Chat View (ADR 0106). A subscriber names a Pane or a sub-agent and gets a head and the last Entries, then the
/// Entries and Markers that the Agent writes. One `ConversationTail` per Transcript file serves every subscriber of it.
///
/// It knows nothing of the protocol: items go to the `deliver` closure of each subscriber, on that subscriber's own
/// queue, so a closure may wait for room to send. The Pane-to-conversation map comes from the snapshots given to `update`.
public final class ConversationFeed: @unchecked Sendable {
    /// The most Entries a subscriber gets when it opens, or when its `after` is further behind.
    public static let openCount = 200
    /// The text of a pushed Entry is cut at this many UTF-8 bytes.
    public static let clipBytes = 4096
    /// The text of a whole Entry is cut at this many UTF-8 bytes, so that a frame stays under the protocol's limit.
    public static let wholeBytes = 8 * 1024 * 1024
    /// The most Entries of one range request.
    public static let rangeCount = 200

    private let roots: TranscriptRoots
    private let opened: @Sendable () -> Void
    private let lock = NSLock()
    // `lock` guards these.
    private var snapshot: TmuxSnapshot?
    private var subscriptions: [ObjectIdentifier: Subscription] = [:]
    private var tails: [Folder: Held] = [:]

    private struct Held {
        let tail: ConversationTail
        let conversation: String?
        var holders: Int
    }

    /// `fileOpened` is called each time a tail opens a Transcript to read it. A test counts these.
    public init(roots: TranscriptRoots, fileOpened: @escaping @Sendable () -> Void = {}) {
        self.roots = roots
        opened = fileOpened
    }

    // MARK: - Subscribing

    /// Follows `target`. The first items are its head and its last Entries, or, with `after` and the `have` of the id that
    /// the subscriber holds, the Entries after `after`; `after` is ignored when `have` is not the current id.
    public func subscribe(_ target: ConversationTarget, after: Int?, have: String?,
                          deliver: @escaping @Sendable ([ConversationItem]) -> Void) -> Subscription {
        let subscription = Subscription(feed: self, target: target, resume: have.flatMap { have in after.map { (after: $0, have: have) } },
                                        deliver: deliver)
        lock.lock()
        subscriptions[ObjectIdentifier(subscription)] = subscription
        lock.unlock()
        subscription.queue.async { subscription.refresh() }
        return subscription
    }

    /// The Panes of the Host as they are now. Each subscriber follows its Pane's Agent from them: a new conversation id
    /// gives it a new head.
    public func update(_ snapshot: TmuxSnapshot) {
        lock.lock()
        self.snapshot = snapshot
        let all = Array(subscriptions.values)
        lock.unlock()
        for subscription in all { subscription.queue.async { subscription.refresh() } }
    }

    public var hasSubscribers: Bool { subscriberCount > 0 }

    var subscriberCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return subscriptions.count
    }

    /// The Transcript files that a tail follows now.
    var tailCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return tails.count
    }

    /// Ends every subscription.
    public func stop() {
        lock.lock()
        let all = Array(subscriptions.values)
        lock.unlock()
        all.forEach { $0.cancel() }
    }

    // MARK: - Reading

    /// Entries `from` to `to`, both included, in index order, cut as the pushed ones are. A `to` past the end stops at the
    /// last Entry. At most `rangeCount` Entries.
    public func entries(of conversation: String, from: Int, to: Int) throws -> [ConversationEntry] {
        guard from >= 0, from <= to else { throw ConversationFeedError.invalidRange("from \(from) to \(to) is not a range of Entries") }
        guard to - from < Self.rangeCount else {
            throw ConversationFeedError.invalidRange("a range holds at most \(Self.rangeCount) Entries, not \(to - from + 1)")
        }
        return try withTail(of: conversation) { tail in
            let entries = tail.entries
            guard from < entries.count else { return [] }
            return entries[from...min(to, entries.count - 1)].map { Self.clip($0, to: Self.clipBytes) }
        }
    }

    /// One Entry with its text cut at `wholeBytes`.
    public func entry(of conversation: String, at index: Int) throws -> ConversationEntry {
        try withTail(of: conversation) { tail in
            let entries = tail.entries
            guard entries.indices.contains(index) else { throw ConversationFeedError.noEntry(index) }
            return Self.clip(entries[index], to: Self.wholeBytes)
        }
    }

    /// Runs `body` on the tail of `conversation`: the one that a subscriber holds, else one made for this read, from the
    /// Transcript of the Pane that runs the conversation now.
    private func withTail<T>(of conversation: String, _ body: (ConversationTail) throws -> T) throws -> T {
        lock.lock()
        let held = tails.first { $0.value.conversation == conversation }
        let known = snapshot?.panes.first { $0.agentConversation == conversation }
        lock.unlock()
        let tail: ConversationTail
        if let held {
            tail = acquire(file: held.value.tail.file, kind: held.value.tail.kind, conversation: conversation)
        } else if let known, let kind = AgentKind(rawValue: known.agent),
                  let file = roots.transcript(of: AgentConversation(kind: kind, id: conversation), recorded: known.agentTranscript) {
            tail = acquire(file: file, kind: kind, conversation: conversation)
        } else {
            throw ConversationFeedError.unknownConversation(conversation)
        }
        defer { release(tail) }
        return try tail.sync { try body($0) }
    }

    // MARK: - Tails

    fileprivate func acquire(file: URL, kind: AgentKind, conversation: String?) -> ConversationTail {
        let key = Folder.local(file.path)
        lock.lock()
        defer { lock.unlock() }
        if var held = tails[key] {
            held.holders += 1
            tails[key] = held
            return held.tail
        }
        let tail = ConversationTail(file: file, kind: kind, opened: opened)
        tails[key] = Held(tail: tail, conversation: conversation, holders: 1)
        tail.start()
        return tail
    }

    fileprivate func release(_ tail: ConversationTail) {
        let key = Folder.local(tail.file.path)
        lock.lock()
        defer { lock.unlock() }
        guard var held = tails[key] else { return }
        held.holders -= 1
        if held.holders > 0 {
            tails[key] = held
        } else {
            tails[key] = nil
            tail.stop()
        }
    }

    fileprivate func remove(_ subscription: Subscription) {
        lock.lock()
        subscriptions[ObjectIdentifier(subscription)] = nil
        lock.unlock()
    }

    fileprivate func currentSnapshot() -> TmuxSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        return snapshot
    }

    /// The Entry with its text cut at `limit` UTF-8 bytes, on a character boundary.
    static func clip(_ entry: Entry, to limit: Int) -> ConversationEntry {
        let size = entry.text.utf8.count
        guard size > limit else { return ConversationEntry(entry: entry) }
        let text = entry.text
        var end = text.utf8.index(text.utf8.startIndex, offsetBy: limit)
        while end > text.startIndex, String.Index(end, within: text) == nil { end = text.utf8.index(before: end) }
        return ConversationEntry(entry: Entry(index: entry.index, at: entry.at, role: entry.role, tool: entry.tool, text: String(text[..<end]),
                                              call: entry.call, thread: entry.thread, meta: entry.meta, turn: entry.turn), clipped: size)
    }

    // MARK: - One subscriber

    /// One client's follow of one Pane or sub-agent. Its state belongs to its own queue.
    public final class Subscription: @unchecked Sendable {
        fileprivate let queue = DispatchQueue(label: "dev.muxify.conversation-subscription")
        private let feed: ConversationFeed
        private let target: ConversationTarget
        private let deliver: @Sendable ([ConversationItem]) -> Void
        /// The `after` and `have` of the subscribe, used for the first head only.
        private var resume: (after: Int, have: String)?
        private var cancelled = false
        /// What the subscriber follows now, and from what: the Pane's Agent, conversation and Status, and its recorded path.
        private var following: Following?
        private var tail: ConversationTail?
        private var observer = 0
        /// Bumped on each move to another tail, so that a late change of an old one is ignored.
        private var generation = 0
        /// The first Entry that this subscriber got, how many Entries and Markers it was sent.
        private var floor = 0
        private var sentEntries = 0
        private var sentMarkers = 0
        /// The earliest time to walk the Transcript folder again for a file that was not found.
        private var nextWalk = Date.distantPast

        fileprivate struct Following: Equatable {
            var agent: AgentKind?
            var id: String?
            var status: AgentStatus?
            var recorded: String
        }

        fileprivate init(feed: ConversationFeed, target: ConversationTarget, resume: (after: Int, have: String)?,
                         deliver: @escaping @Sendable ([ConversationItem]) -> Void) {
            self.feed = feed
            self.target = target
            self.resume = resume
            self.deliver = deliver
        }

        /// Ends the follow: no item comes after this returns to its queue.
        public func cancel() {
            queue.async { [self] in
                guard !cancelled else { return }
                cancelled = true
                detach()
                feed.remove(self)
            }
        }

        // MARK: Which conversation

        private func wanted() -> Following? {
            switch target {
            case .thread(let id, let kind, _):
                return Following(agent: kind, id: id, status: nil, recorded: "")
            case .pane(let id):
                guard let snapshot = feed.currentSnapshot() else { return nil }
                guard let pane = snapshot.panes.first(where: { $0.id == id }), Agent.runs(in: pane), let kind = AgentKind(rawValue: pane.agent) else {
                    return Following(agent: nil, id: nil, status: nil, recorded: "")
                }
                return Following(agent: kind, id: pane.agentConversation.isEmpty ? nil : pane.agentConversation,
                                 status: AgentStatus(rawValue: pane.agentStatus), recorded: pane.agentTranscript)
            }
        }

        /// The Transcript file of what is followed, which may not exist yet.
        private func file(of following: Following) -> URL? {
            guard let kind = following.agent, let id = following.id else { return nil }
            let roots = feed.roots
            let conversation = AgentConversation(kind: kind, id: id)
            switch target {
            case .pane:
                if let recorded = roots.recordedTranscript(of: conversation, recorded: following.recorded),
                   FileManager.default.fileExists(atPath: recorded.deletingLastPathComponent().path) {
                    return recorded
                }
                return walked { roots.transcript(of: conversation, recorded: nil) }
            case .thread(_, _, let parent):
                guard conversation.hasSafeID else { return nil }
                switch kind {
                case .codex:
                    return walked { roots.transcript(of: conversation, recorded: nil) }
                case .claude:
                    // The parent's Transcript, from the path that its Pane's Extension recorded when a Pane runs it; the
                    // sub-agents' files are in a folder beside it.
                    let parentConversation = AgentConversation(kind: .claude, id: parent)
                    let recorded = feed.currentSnapshot()?.panes.first { $0.agentConversation == parent }?.agentTranscript
                    return walked { roots.transcript(of: parentConversation, recorded: recorded) }
                        .map { $0.deletingPathExtension().appendingPathComponent("subagents/agent-\(id).jsonl") }
                case .pi, .opencode:
                    return nil
                }
            }
        }

        /// A walk of a Transcript folder, at most once a second for each subscriber, since a folder can hold thousands of files.
        private func walked(_ walk: () -> URL?) -> URL? {
            guard Date() >= nextWalk else { return nil }
            let found = walk()
            if found == nil { nextWalk = Date().addingTimeInterval(1) }
            return found
        }

        // MARK: Following

        /// Moves to what the Pane holds now, and sends what that changes.
        fileprivate func refresh() {
            guard !cancelled, let wanted = wanted() else { return }
            let previous = following
            following = wanted
            guard let previous, previous.agent == wanted.agent, previous.id == wanted.id else { return open(first: previous == nil) }
            if tail == nil {
                // The file of a new conversation may come later, or a walk of the folder may find it.
                if wanted.id != nil, let file = file(of: wanted) { return open(first: false, knownFile: file) }
            } else if previous.recorded != wanted.recorded, !wanted.recorded.isEmpty, let file = file(of: wanted),
                      Folder.local(file.path) != tail.map { Folder.local($0.file.path) } {
                return open(first: false, knownFile: file)
            }
            if previous.status != wanted.status { deliver([.head(head(count: count()))]) }
        }

        private func count() -> Int { tail?.sync { $0.entries.count } ?? 0 }

        private func head(count: Int) -> ConversationHead {
            ConversationHead(agent: following?.agent, id: following?.id, count: count, status: following?.status)
        }

        private func detach() {
            guard let tail else { return }
            tail.stopObserving(observer)
            feed.release(tail)
            self.tail = nil
            generation += 1
        }

        /// Sends the head and the Entries that open a conversation, and follows its file.
        private func open(first: Bool, knownFile: URL? = nil) {
            detach()
            floor = 0
            sentEntries = 0
            sentMarkers = 0
            let current = following
            let resumed = first ? resume : nil
            resume = nil
            guard let current, let kind = current.agent, let file = knownFile ?? file(of: current) else {
                deliver([.head(head(count: 0))])
                return
            }
            let tail = feed.acquire(file: file, kind: kind, conversation: current.id)
            self.tail = tail
            let generation = generation
            observer = tail.observe { [weak self] change in
                guard let self else { return }
                queue.async { self.changed(change, generation: generation) }
            }
            deliver(tail.sync { tail in
                let entries = tail.entries
                var start = max(0, entries.count - ConversationFeed.openCount)
                if let resumed, resumed.have == current.id, resumed.after < entries.count {
                    start = max(start, resumed.after + 1)
                }
                floor = start
                sentEntries = start
                sentMarkers = tail.markers.firstIndex { $0.before >= start } ?? tail.markers.count
                return [.head(head(count: entries.count))] + items(of: tail)
            })
        }

        /// The tail got Entries, Markers or threads.
        private func changed(_ change: ConversationTail.Change, generation: Int) {
            guard !cancelled, generation == self.generation, let tail else { return }
            if change.restarted {
                open(first: false, knownFile: tail.file)
                return
            }
            let sent = tail.sync { tail in
                let entries = tail.entries
                let again = change.rewritten.filter { $0 >= floor && $0 < sentEntries }.map { ConversationItem.entry(ConversationFeed.clip(entries[$0], to: ConversationFeed.clipBytes)) }
                return again + items(of: tail)
            }
            if !sent.isEmpty { deliver(sent) }
        }

        /// The Entries and Markers that the tail has beyond what was sent, each Marker before the Entry it names. On the tail's queue.
        private func items(of tail: ConversationTail) -> [ConversationItem] {
            let entries = tail.entries, markers = tail.markers
            var items: [ConversationItem] = []
            var next = sentMarkers
            for index in sentEntries..<max(sentEntries, entries.count) {
                while next < markers.count, markers[next].before <= index {
                    items.append(.marker(markers[next]))
                    next += 1
                }
                items.append(.entry(ConversationFeed.clip(entries[index], to: ConversationFeed.clipBytes)))
            }
            while next < markers.count {
                items.append(.marker(markers[next]))
                next += 1
            }
            sentEntries = max(sentEntries, entries.count)
            sentMarkers = markers.count
            return items
        }
    }
}
