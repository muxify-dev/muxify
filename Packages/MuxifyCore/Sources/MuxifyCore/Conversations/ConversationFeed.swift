import Foundation

/// What a Conversation Feed says about the conversation that it follows. A new `id` means that the client drops what it
/// holds and starts again. `count` is the number of Entries at the time of the head, and Entries from `count` on come after
/// it; a head with a smaller count than the client holds means that the Transcript got shorter.
public struct ConversationHead: Equatable, Sendable {
    /// Nil when no Agent runs or starts in the Pane now.
    public var agent: AgentKind?
    /// Nil when the Agent has no conversation yet.
    public var id: String?
    public var count: Int
    public var status: AgentStatus?
    public var now: Date?
    /// The ids of the open Approvals, for a subscriber that takes them. A client drops an Approval that is not in it.
    public var approvals: [String]
    /// The optional requests the Agent's Chat Adapter takes. Empty for a built-in Agent.
    public var verbs: [AdapterVerb]
    /// Why the Chat Adapter cannot serve the conversation now. While it is set, the other fields are what the client held.
    public var adapterFailure: String?
    /// With `adapterFailure`: a new Adapter process starts by itself.
    public var adapterRestarts: Bool
    /// The Agent's program runs in the Pane, and its Extension has not reported a conversation: the Agent is starting and
    /// takes no message yet (ADR 0129). A conversation that a `--resume` named can already have Entries.
    public var starting: Bool
    /// Why the Pane takes no message for the conversation, which itself goes on. Unlike with `adapterFailure`, new Entries come.
    public var sendOff: String?
    /// With the Status `working`: the Agent's own reviewer decides on a request now (Auto-review), and no person must answer.
    public var autoReview: Bool

    public init(agent: AgentKind?, id: String?, count: Int, status: AgentStatus?, approvals: [String] = [], verbs: [AdapterVerb] = [],
                adapterFailure: String? = nil, adapterRestarts: Bool = false, now: Date? = nil, starting: Bool = false,
                sendOff: String? = nil, autoReview: Bool = false) {
        self.autoReview = autoReview
        self.starting = starting
        self.sendOff = sendOff
        self.verbs = verbs
        self.adapterFailure = adapterFailure
        self.adapterRestarts = adapterRestarts
        self.agent = agent
        self.id = id
        self.count = count
        self.status = status
        self.approvals = approvals
        self.now = now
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
    case turn(TurnSpan)
    case approval(Approval)
    case approvalClosed(ApprovalClosed)
    /// What a running sub-agent of the Pane's Agent does now (ADR 0119). The latest one for a thread replaces the ones
    /// before. Only a client that did not declare `subagents` gets it: the `subagents` list holds the same facts (ADR 0131).
    case threadActivity(ThreadActivity)
    /// Every sub-agent of the Pane's conversation at every depth, and which of them run (ADR 0131). The Host sends the whole
    /// list on open and each time any value in it changes; the latest one replaces the ones before.
    case subagents([Subagent])
    /// The background shells and Monitors that run now, of the Pane's Agent and of its sub-agents (ADR 0137). The Host sends
    /// the whole list on open and each time it changes; the latest one replaces the ones before.
    case tasks([BackgroundTask])
}

/// What a subscriber follows: the Agent in a Pane, or a sub-agent at any depth (`parent` is the conversation id of the Pane
/// whose Agent's session it belongs to: Claude Code keeps every sub-agent of a session beside the session's Transcript).
public enum ConversationTarget: Equatable, Sendable {
    case pane(String)
    case thread(id: String, kind: AgentKind, parent: String)
}

public enum ConversationFeedError: Error, Equatable, LocalizedError {
    /// No conversation with this id is open or can be found.
    case unknownConversation(String)
    case invalidRange(String)
    case noEntry(Int)
    /// An `answer` that the Approval cannot take, or a Request id that another Request has.
    case invalidAnswer(String)
    /// The conversation's Chat Adapter failed the request, or does not take it.
    case adapter(ChatAdapterError)

    public var errorDescription: String? {
        switch self {
        case .adapter(let error): error.localizedDescription
        case .unknownConversation(let id): "no conversation '\(id)'"
        case .invalidRange(let reason): reason
        case .noEntry(let index): "no Entry \(index)"
        case .invalidAnswer(let reason): reason
        }
    }
}

/// An Agent's conversation as a feed of Entries and Markers, for the Host Server's `conversation` capability and for the
/// Mac's own Chat View (ADR 0109). A subscriber names a Pane or a sub-agent and gets a head and the last Entries, then the
/// Entries and Markers that the Agent writes. One `ConversationTail` per Transcript file serves every subscriber of it.
///
/// It knows nothing of the protocol: items go to the `deliver` closure of each subscriber, on that subscriber's own
/// queue, so a closure may wait for room to send. The Pane-to-conversation map comes from the snapshots given to `update`.
///
/// With approval folders it is also the watcher of ADR 0112 for its machine: a subscriber that takes Approvals makes it
/// show the Pane's conversation, held (`watch`) or listed, and gets the open Approvals of that conversation.
public final class ConversationFeed: @unchecked Sendable {
    /// Why a chat stops when the Pane shows a conversation that Muxify cannot tell.
    public static let lostConversation = "Conversation moved. Open the terminal."
    /// Why Send is off while Claude Code's list of sessions shows: a message there starts another session.
    public static let agentListShows = "Claude Code shows its agent list"
    /// How long the Host has to join a Pane to the background session that its conversation moved to.
    static let moveGrace: TimeInterval = 2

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
    private var stopped = false
    private var interests: [ObjectIdentifier: Interest] = [:]
    /// What the watcher shows now, from `interests`: `watch` when any subscriber of the conversation watches.
    private var shown: [String: ApprovalWatcher.Mode] = [:]
    /// Set once in `init`.
    private var watcher: ApprovalWatcher?
    private let ledger: MuxifyPaths?
    private let adapterTiming: ChatAdapterProcess.Timing
    private let adapterEnvironment: [String: String]
    // `lock` guards these too.
    /// One process for each Agent and conversation that a subscriber or a request uses (ADR 0120).
    private var adapterPool: [String: ChatAdapterProcess] = [:]
    /// What each adapter-backed subscription follows, so a request for its conversation reaches the same process.
    private var adapterRoutes: [ObjectIdentifier: AdapterRoute] = [:]
    /// The process that opened each Approval that a subscriber was sent and that is still open.
    private var adapterApprovals: [String: ChatAdapterProcess] = [:]

    fileprivate struct AdapterRoute {
        let conversation: String
        let process: ChatAdapterProcess
        /// The Thread of the conversation, when the route follows a sub-agent.
        let thread: String?
    }

    fileprivate struct Interest: Equatable {
        let conversation: String
        let mode: ApprovalWatcher.Mode
    }

    private struct Held {
        let tail: ConversationTail
        let conversation: String?
        var holders: Int
    }

    /// The tail that the feed holds for a Pane whose Agent runs a conversation.
    private struct Warm {
        let conversation: AgentConversation
        let tail: ConversationTail
    }

    /// Finds and holds the warm tails, off the thread of the caller of `update`: it can walk a Transcript folder.
    private let warmQueue = DispatchQueue(label: "dev.muxify.conversation-warm", qos: .utility)
    // Only `warmQueue` touches these.
    private var warm: [String: Warm] = [:]
    /// The earliest time to walk the Transcript folder again for a Pane whose file was not found.
    private var nextWalk: [String: Date] = [:]

    /// `fileOpened` is called each time a tail opens a Transcript to read it. A test counts these. Without `approvals`
    /// no subscriber gets an Approval; `ledger` names the state whose Request ledger holds the rows that the hooks write for
    /// `answer`. Each use opens the ledger and closes it again. `log` gets each problem that turns Approvals off, once in
    /// the process.
    public init(roots: TranscriptRoots, approvals: ApprovalFolders? = nil, ledger: MuxifyPaths? = nil,
                adapterTiming: ChatAdapterProcess.Timing = .init(),
                adapterEnvironment: [String: String] = ProcessInfo.processInfo.environment,
                log: @escaping @Sendable (String) -> Void = { _ in }, fileOpened: @escaping @Sendable () -> Void = {}) {
        self.roots = roots
        self.adapterTiming = adapterTiming
        self.adapterEnvironment = adapterEnvironment
        self.ledger = ledger
        opened = fileOpened
        watcher = approvals.map { ApprovalWatcher(folders: $0, log: log) { [weak self] event in self?.heard(event) } }
    }

    // MARK: - Subscribing

    /// Follows `target`. The first items are its head and its last Entries, or, with `after` and the `have` of the id that
    /// the subscriber holds, the Entries after `after`; `after` is ignored when `have` is not the current id. With
    /// `approvals`, a Pane's subscriber also gets the Approvals of its conversation, and `watch` holds their hooks: a
    /// Chat View shows the Pane. With `starts`, a Pane whose Agent is starting gets its kind and `starting` in the head;
    /// without it, such a Pane has no Agent, as it had for a client before the `agent-phase` capability.
    public func subscribe(_ target: ConversationTarget, after: Int?, have: String?, approvals: Bool = false, watch: Bool = false,
                          turnSpans: Bool = false, starts: Bool = false, subagents: Bool = false, tasks: Bool = false,
                          deliver: @escaping @Sendable ([ConversationItem]) -> Void) -> Subscription {
        subscribe(target, after: after, have: have, approvals: approvals, watch: watch, turnSpans: turnSpans, starts: starts,
                  subagents: subagents, tasks: tasks) { items, turns in
            deliver(items + turns.map(ConversationItem.turn))
        }
    }

    /// With `subagents`, a Pane's subscriber gets the `subagents` item; a sub-agent's subscriber never does: the Pane's list
    /// covers every depth. The same holds for `tasks` and the `tasks` item.
    func subscribe(_ target: ConversationTarget, after: Int?, have: String?, approvals: Bool, watch: Bool, turnSpans: Bool,
                   starts: Bool, subagents: Bool, tasks: Bool, deliver: @escaping @Sendable ([ConversationItem], [TurnSpan]) -> Void) -> Subscription {
        let subscription = Subscription(feed: self, target: target, resume: have.flatMap { have in after.map { (after: $0, have: have) } },
                                        approvals: approvals && watcher != nil, watch: watch, turnSpans: turnSpans, starts: starts,
                                        subagents: subagents, tasks: tasks, deliver: deliver)
        lock.lock()
        subscriptions[ObjectIdentifier(subscription)] = subscription
        lock.unlock()
        subscription.queue.async { subscription.refresh() }
        return subscription
    }

    /// The Panes of the Host as they are now. Each subscriber follows its Pane's Agent from them: a new conversation id
    /// gives it a new head. The Agents that run a conversation also keep a tail of their Transcript warm, so that a
    /// subscriber that opens later gets its head and Entries with no read of the file.
    public func update(_ snapshot: TmuxSnapshot) {
        lock.lock()
        guard !stopped else { lock.unlock(); return }
        self.snapshot = snapshot
        let all = Array(subscriptions.values)
        lock.unlock()
        for subscription in all { subscription.queue.async { subscription.refresh() } }
        warmQueue.async { self.keepWarm() }
    }

    /// Holds one tail for each Pane whose Agent runs a conversation of a Transcript file, and lets go of the tail of a Pane
    /// that is gone, stopped running or moved to another conversation. A Pane that records its file costs no walk.
    private func keepWarm() {
        lock.lock()
        let snapshot = stopped ? nil : self.snapshot
        lock.unlock()
        guard let snapshot else { return }
        var wanted: [String: (conversation: AgentConversation, recorded: String)] = [:]
        for pane in snapshot.panes {
            if case .running(let kind, let id?) = pane.agentPhase, roots.folder(for: kind) != nil {
                wanted[pane.id] = (AgentConversation(kind: kind, id: id), pane.agentTranscript)
            }
        }
        for (pane, held) in warm where wanted[pane]?.conversation != held.conversation {
            release(held.tail)
            warm[pane] = nil
        }
        nextWalk = nextWalk.filter { wanted[$0.key] != nil }
        for (pane, want) in wanted where warm[pane] == nil {
            guard let file = recordedFile(of: want.conversation, recorded: want.recorded) ?? walkedFile(of: want.conversation, pane: pane) else {
                continue
            }
            warm[pane] = Warm(conversation: want.conversation, tail: acquire(file: file, kind: want.conversation.kind, conversation: want.conversation.id))
        }
    }

    private func walkedFile(of conversation: AgentConversation, pane: String) -> URL? {
        guard Date() >= nextWalk[pane] ?? .distantPast else { return nil }
        let found = roots.transcript(of: conversation, recorded: nil)
        if found == nil { nextWalk[pane] = Date().addingTimeInterval(5) }
        return found
    }

    /// The file that a Pane recorded for `conversation`, when its folder exists.
    fileprivate func recordedFile(of conversation: AgentConversation, recorded: String) -> URL? {
        guard let file = roots.recordedTranscript(of: conversation, recorded: recorded),
              FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path) else { return nil }
        return file
    }

    public var hasSubscribers: Bool { subscriberCount > 0 }

    var subscriberCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return subscriptions.count
    }

    /// The Chat Adapter processes that are not let go yet.
    var adapterProcessCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return adapterPool.count
    }

    /// The Transcript files that a tail follows now.
    var tailCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return tails.count
    }

    /// Ends every subscription, and lets go of every hook and every warm tail. A later `update` does nothing.
    public func stop() {
        lock.lock()
        stopped = true
        let all = Array(subscriptions.values)
        lock.unlock()
        all.forEach { $0.cancel() }
        watcher?.stop()
        warmQueue.async { [self] in
            for held in warm.values { release(held.tail) }
            warm = [:]
        }
    }

    // MARK: - Approvals

    /// Answers an open Approval. The first answer wins; a resend of a winning `request` gets its first result from the
    /// ledger. Throws for an option that the Approval does not have, or picks that do not fit its questions.
    public func answer(_ answer: ApprovalAnswer) async throws -> ApprovalAnswerResult {
        if let adapter = adapterProcess(approving: answer.approval) {
            let reply = try await Self.adapting { try await adapter.send(.answer(answer)) }
            return ApprovalAnswerResult(refusal: reply.refusal)
        }
        guard let watcher else { return ApprovalAnswerResult(refusal: .unknown) }
        if CodexApprovals.isQuestion(answer.approval) {
            // No hook holds a Codex question: only its terminal answers it, and the client shows the terminal.
            if let refusal = codexQuestionRefusal(answer.approval) { return ApprovalAnswerResult(refusal: refusal) }
            guard answer.option == CodexApprovals.OptionID.terminal.rawValue, answer.answers == nil, answer.other == nil,
                  answer.text == nil else { throw ConversationFeedError.invalidAnswer("a Codex question is answered in its terminal") }
            return .won
        }
        if let request = answer.request, let ledger {
            switch try RequestLedger(paths: ledger).lookup(PendingRequest(answer: request, approval: answer.approval)) {
            case .replay: return .won
            case .mismatch(let verb): throw ConversationFeedError.invalidAnswer("the Request id \(request) belongs to another \(verb)")
            case .new, .resume: break
            }
        }
        var decision: String?
        if let offer = watcher.offer(answer.approval) {
            let made: ApprovalDecision? = switch offer.agent {
            case .claude: ClaudeApprovals.decision(for: answer, payload: offer.payload)
            case .codex: CodexApprovals.decision(for: answer, payload: offer.payload)
            case .pi, .opencode, .named: nil
            }
            switch made {
            case .decide(let output): decision = output
            case .toTerminal: decision = nil
            case nil:
                throw ConversationFeedError.invalidAnswer(answer.option.map { "the Approval does not take option '\($0)' with this text" }
                    ?? "the answers do not fit the Approval's questions")
            }
        }
        // With no open offer, the watcher answers why: the refusal.
        return await withCheckedContinuation { done in
            watcher.answer(answer.approval, request: answer.request, decision: decision) { done.resume(returning: $0) }
        }
    }

    /// Nil while a Codex conversation that a subscriber follows asks the question `id`; `stale` when it asked it and
    /// stopped; `unknown` when none asked it.
    private func codexQuestionRefusal(_ id: String) -> ApprovalAnswerResult.Refusal? {
        lock.lock()
        let codex = tails.values.map(\.tail).filter { $0.kind == .codex }
        lock.unlock()
        let refusals = codex.map { tail in tail.sync { CodexApprovals.refusal(question: id, entries: $0.entries, markers: $0.markers) } }
        return refusals.contains(nil) ? nil : refusals.contains(.stale) ? .stale : .unknown
    }

    /// Records what `subscription` wants the watcher to show; nil when it no longer wants anything.
    fileprivate func want(_ interest: Interest?, for subscription: Subscription) {
        guard let watcher else { return }
        lock.lock()
        defer { lock.unlock() }
        interests[ObjectIdentifier(subscription)] = interest
        var wanted: [String: ApprovalWatcher.Mode] = [:]
        for interest in interests.values where wanted[interest.conversation] != .watch {
            wanted[interest.conversation] = interest.mode
        }
        for conversation in Set(shown.keys).union(wanted.keys) where shown[conversation] != wanted[conversation] {
            watcher.show(conversation, wanted[conversation])
        }
        shown = wanted
    }

    fileprivate func offers(of conversation: String) -> [ApprovalOffer] { watcher?.offers(of: conversation) ?? [] }

    /// The terminal answered: its tool result is in the tail.
    fileprivate func closeByTerminal(_ id: String) { watcher?.closeByTerminal(id) }

    private func heard(_ event: ApprovalWatcher.Event) {
        lock.lock()
        let all = Array(subscriptions.values)
        lock.unlock()
        for subscription in all { subscription.queue.async { subscription.heard(event) } }
    }

    // MARK: - Reading

    /// Entries `from` to `to`, both included, in index order, cut as the pushed ones are. A `to` past the end stops at the
    /// last Entry. At most `rangeCount` Entries. A conversation of a Chat Adapter is read from it.
    public func entries(of conversation: String, from: Int, to: Int) async throws -> [ConversationEntry] {
        try await range(of: conversation, from: from, to: to, turnSpans: false).entries
    }

    public func range(of conversation: String, from: Int, to: Int, turnSpans: Bool) async throws -> ConversationEntries {
        guard from >= 0, from <= to else { throw ConversationFeedError.invalidRange("from \(from) to \(to) is not a range of Entries") }
        guard to - from < Self.rangeCount else {
            throw ConversationFeedError.invalidRange("a range holds at most \(Self.rangeCount) Entries, not \(to - from + 1)")
        }
        if let route = adapterRoute(of: conversation) {
            let reply = try await Self.adapting { try await route.process.send(.entries(thread: route.thread, from: from, to: to)) }
            let entries = (reply.entries ?? []).prefix(Self.rangeCount).map { Self.clipped($0, to: Self.clipBytes) }
            return ConversationEntries(entries: entries)
        }
        return try await offloaded {
            try self.withTail(of: conversation) { tail in
                let entries = tail.entries
                let slice = entries.dropFirst(from).prefix(to - from + 1)
                return ConversationEntries(entries: slice.map { Self.clip($0, to: Self.clipBytes) },
                                           turns: turnSpans ? tail.turns(touching: slice) : nil)
            }
        }
    }

    /// One Entry with its text cut at `wholeBytes`.
    public func entry(of conversation: String, at index: Int) async throws -> ConversationEntry {
        if let route = adapterRoute(of: conversation) {
            let reply = try await Self.adapting { try await route.process.send(.entries(thread: route.thread, from: index, to: index)) }
            guard let found = reply.entries?.first(where: { $0.entry.index == index }) else { throw ConversationFeedError.noEntry(index) }
            return Self.clipped(found, to: Self.wholeBytes)
        }
        return try await offloaded {
            try self.withTail(of: conversation) { tail in
                let entries = tail.entries
                guard entries.indices.contains(index) else { throw ConversationFeedError.noEntry(index) }
                return Self.clip(entries[index], to: Self.wholeBytes)
            }
        }
    }

    /// Gives `text` to the conversation's Agent as the user's turn, through its Chat Adapter. The index of the Entry that
    /// the Agent made of it, when the Adapter says. With a Request id, the first success goes into the Request ledger, so a
    /// second send gets that answer and the Agent hears the text once. A failure is not kept: the text may not have
    /// arrived, and the second send tries again.
    public func say(conversation: String, text: String, request: RequestID? = nil) async throws -> Int? {
        guard let request, let ledger else { return try await say(conversation: conversation, text: text) }
        let pending = PendingRequest(say: request, conversation: conversation, text: text)
        let encoder = JSONEncoder()
        do {
            let reply = try await RequestLedger(paths: ledger).apply(pending, policy: .rerun, phrase: "the message") {
                let index = try await self.say(conversation: conversation, text: text)
                return (RequestReply(stdout: String(decoding: try encoder.encode(ConversationSaid(index: index)), as: UTF8.self)), true)
            }
            return try JSONDecoder().decode(ConversationSaid.self, from: Data(reply.stdout.utf8)).index
        } catch let refusal as RequestRefusal {
            throw ConversationFeedError.invalidAnswer(refusal.failure.message)
        }
    }

    private func say(conversation: String, text: String) async throws -> Int? {
        guard let route = adapterRoute(of: conversation) else { throw ConversationFeedError.unknownConversation(conversation) }
        guard route.thread == nil else { throw ConversationFeedError.adapter(.unsupported("a sub-agent takes no message")) }
        return try await Self.adapting { try await route.process.send(.say(text)) }.index
    }

    /// Runs a request of a Chat Adapter's process and gives its failure as the feed's.
    private static func adapting(_ request: () async throws -> AdapterWire.Reply) async throws -> AdapterWire.Reply {
        do {
            return try await request()
        } catch let error as ChatAdapterError {
            throw ConversationFeedError.adapter(error)
        }
    }

    private static func clipped(_ entry: ConversationEntry, to limit: Int) -> ConversationEntry {
        entry.clipped == nil ? clip(entry.entry, to: limit) : entry
    }

    /// Runs `work` on a queue of its own, so that a read of a file does not hold a thread of the caller's pool.
    private func offloaded<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result { try work() }) }
        }
    }

    // MARK: - Chat Adapters

    /// The conversation has a Chat Adapter: a process of it runs, or a Pane that runs it names one.
    fileprivate func hasAdapter(_ kind: AgentKind, conversation: String) -> Bool {
        guard case .named(let name) = kind else { return false }
        lock.lock()
        defer { lock.unlock() }
        return adapterPool[name + "\u{0}" + conversation] != nil || adapterCommand(of: name, conversation: conversation) != nil
    }

    /// The command that a live Pane of the Agent's conversation names in `@muxify_agent_adapter`. The first such Pane wins
    /// when two name different ones. The caller holds `lock`.
    private func adapterCommand(of name: String, conversation: String) -> [String]? {
        snapshot?.panes.lazy.filter { $0.agent == name && $0.agentConversation == conversation && Agent.runs(in: $0) }
            .compactMap(\.adapterCommand).first
    }

    /// The process of the Agent's conversation: the one that runs, else a new one. Nil when no Pane names a command.
    fileprivate func adapterProcess(kind: AgentKind, conversation: String) -> ChatAdapterProcess? {
        guard case .named(let name) = kind else { return nil }
        lock.lock()
        defer { lock.unlock() }
        let key = name + "\u{0}" + conversation
        if let process = adapterPool[key] { return process }
        guard let argv = adapterCommand(of: name, conversation: conversation) else { return nil }
        let process = ChatAdapterProcess(kind: kind, conversation: conversation, argv: argv, timing: adapterTiming,
                                         environment: adapterEnvironment) { [weak self] retired in self?.dropAdapter(retired, key: key) }
        adapterPool[key] = process
        return process
    }

    private func adapterProcess(approving id: String) -> ChatAdapterProcess? {
        lock.lock()
        defer { lock.unlock() }
        return adapterApprovals[id]
    }

    private func dropAdapter(_ process: ChatAdapterProcess, key: String) {
        lock.lock()
        defer { lock.unlock() }
        if adapterPool[key] === process { adapterPool[key] = nil }
        adapterApprovals = adapterApprovals.filter { $0.value !== process }
    }

    /// Where a request for `conversation` goes: the process of a subscriber that follows it, else the one of the Pane that
    /// runs it now, when its Agent names a Chat Adapter.
    private func adapterRoute(of conversation: String) -> AdapterRoute? {
        lock.lock()
        let followed = adapterRoutes.values.first { $0.conversation == conversation }
        let pane = snapshot?.panes.first { $0.agentConversation == conversation }
        lock.unlock()
        if let followed { return followed }
        guard let pane, let kind = AgentKind(rawValue: pane.agent), let process = adapterProcess(kind: kind, conversation: conversation) else { return nil }
        return AdapterRoute(conversation: conversation, process: process, thread: nil)
    }

    fileprivate func route(_ route: AdapterRoute?, for subscription: Subscription) {
        lock.lock()
        adapterRoutes[ObjectIdentifier(subscription)] = route
        lock.unlock()
    }

    fileprivate func opened(approval id: String, by process: ChatAdapterProcess?) {
        lock.lock()
        adapterApprovals[id] = process
        lock.unlock()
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
        let tail = ConversationTail(file: file, kind: kind, claudeTasks: roots.claudeTasks, opened: opened)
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
                                              call: entry.call, threads: entry.threads, meta: entry.meta, notice: entry.notice,
                                              turn: entry.turn), clipped: size)
    }

    // MARK: - One subscriber

    /// One client's follow of one Pane or sub-agent. Its state belongs to its own queue.
    public final class Subscription: @unchecked Sendable {
        fileprivate let queue = DispatchQueue(label: "dev.muxify.conversation-subscription")
        private let feed: ConversationFeed
        private let target: ConversationTarget
        private let send: @Sendable ([ConversationItem], [TurnSpan]) -> Void
        private let takesApprovals: Bool
        private let takesTurnSpans: Bool
        private let takesStarts: Bool
        private let takesSubagents: Bool
        private let takesTasks: Bool
        /// The subscriber did not declare `subagents`, so it gets the `thread_activity` items of ADR 0119 in place of the list.
        private let takesThreadActivity: Bool
        /// The sub-agents of a conversation that a Chat Adapter serves.
        private var adapterSubagents = AdapterSubagents()
        /// The list last sent: a list is sent only when it differs.
        private var sentSubagents: [Subagent]?
        /// The same for the `tasks` item.
        private var sentTasks: [BackgroundTask]?
        private let watch: Bool
        /// The open Approvals of the conversation that this subscriber was sent, with the offers they came from, and the
        /// count of Entries when each came: a call after that is new.
        private var approvals: [(offer: ApprovalOffer, approval: Approval, since: Int)] = []
        /// The read-only questions that the Agent asks in its terminal now, which the subscriber was sent: no hook holds
        /// them, so they come from the Entries.
        private var questions: [Approval] = []
        private var interest: Interest?
        /// The `after` and `have` of the subscribe, used for the first head only.
        private var resume: (after: Int, have: String)?
        private var cancelled = false
        /// What the subscriber follows now, and from what: the Pane's Agent, conversation and Status, and its recorded path.
        private var following: Following?
        private var tail: ConversationTail?
        /// `isConversationLost`, as the last head told it.
        private var conversationLost = false
        /// Set instead of `tail` while a Chat Adapter's process serves the conversation.
        private var adapter: AdapterFollow?
        private var observer = 0
        /// Bumped on each move to another tail, so that a late change of an old one is ignored.
        private var generation = 0
        /// The first Entry that this subscriber got, how many Entries and Markers it was sent.
        private var floor = 0
        private var sentEntries = 0
        private var sentMarkers = 0
        /// An update queued before the opening read is already in its snapshot.
        private var openedAtRevision = 0
        /// The earliest time to walk the Transcript folder again for a file that was not found.
        private var nextWalk = Date.distantPast

        private struct AdapterFollow {
            let process: ChatAdapterProcess
            let following: ChatAdapterProcess.Following
            /// The last head, and how many Entries the subscriber has: a head that tells of a failure keeps both.
            var head: ConversationHead?
            var count = 0
        }

        fileprivate struct Following: Equatable {
            var agent: AgentKind?
            var id: String?
            var status: AgentStatus?
            var recorded: String
            /// The Pane's phase is `starting`.
            var starting = false
            var sendOff: AgentSendOff?
            /// `TmuxPane.agentReviews`.
            var reviews = false
            /// `TmuxPane.agentStarted`.
            var started: Date?
        }

        fileprivate init(feed: ConversationFeed, target: ConversationTarget, resume: (after: Int, have: String)?, approvals: Bool,
                         watch: Bool, turnSpans: Bool, starts: Bool, subagents: Bool, tasks: Bool,
                         deliver: @escaping @Sendable ([ConversationItem], [TurnSpan]) -> Void) {
            self.feed = feed
            self.target = target
            self.resume = resume
            if case .pane = target {
                takesApprovals = approvals
                takesSubagents = subagents
                takesTasks = tasks
            } else {
                takesApprovals = false
                takesSubagents = false
                takesTasks = false
            }
            takesThreadActivity = !subagents
            self.watch = watch
            self.takesTurnSpans = turnSpans
            self.takesStarts = starts
            self.send = deliver
        }

        private func deliver(_ items: [ConversationItem], turns: [TurnSpan] = []) {
            send(items, turns)
        }

        /// Ends the follow: no item comes after this returns to its queue.
        public func cancel() {
            queue.async { [self] in
                guard !cancelled else { return }
                cancelled = true
                detach()
                feed.want(nil, for: self)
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
                guard let pane = snapshot.panes.first(where: { $0.id == id }) else { return Following(agent: nil, id: nil, status: nil, recorded: "") }
                switch pane.agentPhase {
                case .none:
                    return Following(agent: nil, id: nil, status: nil, recorded: "")
                case .starting where !takesStarts:
                    return Following(agent: nil, id: nil, status: nil, recorded: "")
                case .starting(let start):
                    return Following(agent: start.kind, id: start.conversation, status: nil, recorded: "", starting: true)
                case .running(let kind, let conversation):
                    return Following(agent: kind, id: conversation, status: AgentStatus(rawValue: pane.agentStatus), recorded: pane.agentTranscript,
                                     sendOff: pane.agentSendOff, reviews: pane.agentReviews, started: pane.agentStarted)
                }
            }
        }

        /// The Transcript file of what is followed, which may not exist yet.
        private func file(of following: Following) -> URL? {
            guard let kind = following.agent, let id = following.id else { return nil }
            let roots = feed.roots
            let conversation = AgentConversation(kind: kind, id: id)
            switch target {
            case .pane:
                return feed.recordedFile(of: conversation, recorded: following.recorded) ?? walked { roots.transcript(of: conversation, recorded: nil) }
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
                case .pi, .opencode, .named:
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
            let interest = takesApprovals ? wanted.id.map { Interest(conversation: $0, mode: watch ? .watch : .list) } : nil
            if interest != self.interest {
                self.interest = interest
                feed.want(interest, for: self)
            }
            guard let previous, previous.agent == wanted.agent, previous.id == wanted.id else { return open(first: previous == nil) }
            if adapter != nil {
                // The Adapter's own Status wins; the Pane's stands in only while the Adapter gives none.
                if previous.status != wanted.status, var head = adapter?.head, head.status == nil {
                    head.status = wanted.status
                    deliver([.head(head)])
                }
                return
            }
            if let kind = wanted.agent, let id = wanted.id, feed.hasAdapter(kind, conversation: adapterConversation(of: id)) {
                return open(first: false)
            }
            if tail == nil {
                // The file of a new conversation may come later, or a walk of the folder may find it.
                if wanted.id != nil, let file = file(of: wanted) { return open(first: false, knownFile: file) }
            } else if previous.recorded != wanted.recorded, !wanted.recorded.isEmpty, let file = file(of: wanted),
                      Folder.local(file.path) != tail.map { Folder.local($0.file.path) } {
                return open(first: false, knownFile: file)
            }
            let wasLost = conversationLost
            conversationLost = isConversationLost()
            if previous.status != wanted.status || previous.starting != wanted.starting || previous.sendOff != wanted.sendOff
                || previous.reviews != wanted.reviews
                || wasLost != conversationLost {
                deliver([.head(head(count: count()))])
            }
        }

        /// Whether the Pane shows another conversation than the one that is followed, and Muxify cannot tell which. The Host
        /// says so, or the Transcript does: the conversation went on under another id after the Pane's program started. A
        /// record from before the start is of an earlier run, which the user resumed.
        ///
        /// Claude Code writes the record at the move, a moment before the Host can join the Pane to the background session,
        /// so a new record counts only after `ConversationFeed.moveGrace`.
        private func isConversationLost() -> Bool {
            if following?.sendOff == .unknownConversation { return true }
            // The start mark has whole seconds.
            guard let started = following?.started, let moved = tail?.sync({ $0.continuedAt }), moved >= started.addingTimeInterval(1) else { return false }
            let wait = moved.addingTimeInterval(ConversationFeed.moveGrace).timeIntervalSinceNow
            guard wait > 0 else { return true }
            queue.asyncAfter(deadline: .now() + min(wait, ConversationFeed.moveGrace)) { [weak self] in self?.refresh() }
            return false
        }

        private func count() -> Int { adapter?.count ?? tail?.sync { $0.entries.count } ?? 0 }

        private func head(count: Int) -> ConversationHead {
            ConversationHead(agent: following?.agent, id: following?.id, count: count, status: following?.status,
                             approvals: approvals.map(\.approval.id) + questions.map(\.id),
                             adapterFailure: conversationLost ? ConversationFeed.lostConversation : nil, starting: following?.starting ?? false,
                             sendOff: following?.sendOff == .agentList ? ConversationFeed.agentListShows : nil,
                             autoReview: following?.reviews ?? false)
        }

        private func detach() {
            if let adapter {
                adapter.following.cancel()
                self.adapter = nil
                feed.route(nil, for: self)
                generation += 1
            }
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
            let offers = takesApprovals ? current?.id.map(feed.offers(of:)) ?? [] : []
            if let current, let kind = current.agent, let id = current.id, openAdapter(kind: kind, id: id, resumed: resumed) { return }
            guard let current, let kind = current.agent, let file = knownFile ?? file(of: current) else {
                approvals = []
                questions = []
                conversationLost = isConversationLost()
                let opened = approved(offers, entries: [])
                deliver([.head(head(count: 0))] + opened.map(ConversationItem.approval))
                return
            }
            let tail = feed.acquire(file: file, kind: kind, conversation: current.id)
            self.tail = tail
            conversationLost = isConversationLost()
            let generation = generation
            observer = tail.observe { [weak self] change in
                guard let self else { return }
                queue.async { self.changed(change, generation: generation) }
            }
            let opening = tail.sync { tail in
                let entries = tail.entries
                let recent = max(0, entries.count - ConversationFeed.openCount)
                var start = recent
                if let resumed, resumed.have == current.id, resumed.after < entries.count {
                    start = max(start, resumed.after + 1)
                }
                floor = start
                sentEntries = start
                sentMarkers = tail.markers.firstIndex { $0.before >= start } ?? tail.markers.count
                approvals = []
                questions = []
                let opened = approved(offers, entries: entries)
                let asked = asking(entries: entries, markers: tail.markers).opened
                let openingItems = [.head(head(count: entries.count))] + items(of: tail) + (opened + asked).map(ConversationItem.approval)
                    + subagentsItem(tail.subagents, opening: true) + tasksItem(tail.tasks, opening: true) + threadActivityItems(tail.threadActivity)
                openedAtRevision = tail.revision
                var turns: [TurnSpan] = []
                if takesTurnSpans {
                    // A client that resumes can have all the Entries and still be missing the end of its last turn.
                    turns = tail.turns(touching: entries[recent...])
                    if let running = tail.runningTurn, running.turn != turns.last?.turn { turns.append(running) }
                }
                return (openingItems, turns)
            }
            deliver(opening.0, turns: opening.1)
        }

        // MARK: A Chat Adapter

        /// The conversation whose Adapter process serves `id`: the Pane's own, or the parent of a sub-agent Thread.
        private func adapterConversation(of id: String) -> String {
            switch target {
            case .pane: id
            case .thread(_, _, let parent): parent
            }
        }

        /// Follows the conversation through its Adapter's process, when the Agent names one. The process sends the head and
        /// the Entries, and the Approvals and activity as they come.
        private func openAdapter(kind: AgentKind, id: String, resumed: (after: Int, have: String)?) -> Bool {
            let process = adapterConversation(of: id)
            guard feed.hasAdapter(kind, conversation: process) else { return false }
            let thread: String?
            if case .thread = target { thread = id } else { thread = nil }
            let after = resumed.flatMap { $0.have == id ? $0.after : nil }
            let generation = generation
            // A process that was let go between the lookup and the follow is replaced once.
            for _ in 0..<2 {
                guard let chosen = feed.adapterProcess(kind: kind, conversation: process) else { return false }
                let following = chosen.follow(thread: thread, after: after, count: ConversationFeed.openCount) { [weak self] event in
                    guard let self else { return }
                    queue.async { self.adapterEvent(event, generation: generation) }
                }
                guard let following else { continue }
                adapter = AdapterFollow(process: chosen, following: following)
                feed.route(AdapterRoute(conversation: id, process: chosen, thread: thread), for: self)
                return true
            }
            return false
        }

        private func adapterEvent(_ event: ChatAdapterProcess.Event, generation: Int) {
            guard !cancelled, generation == self.generation, var follow = adapter else { return }
            defer { adapter = follow }
            switch event {
            case .item(.head(var head)):
                head.id = head.id ?? following?.id
                if head.id != follow.head?.id {
                    adapterSubagents = AdapterSubagents()
                    sentSubagents = nil
                }
                follow.head = head
                follow.count = head.count
                head.status = head.status ?? following?.status
                deliver([.head(head)] + adapterSubagentsItem())
            case .item(let item):
                switch item {
                case .entry(let entry):
                    follow.count = max(follow.count, entry.entry.index + 1)
                    adapterSubagents.add(entry.entry)
                case .approval(let approval): feed.opened(approval: approval.id, by: follow.process)
                case .approvalClosed(let closed): feed.opened(approval: closed.id, by: nil)
                case .threadActivity(let activity): adapterSubagents.add(activity)
                case .head, .marker, .subagents, .tasks, .turn: break
                }
                switch item {
                // An Adapter's own list is not taken: the Host makes it from the Adapter's Entries and activity. An Adapter
                // runs no Claude Code tasks, so it sends no tasks.
                case .subagents, .tasks: return
                case .threadActivity(let activity): deliver(threadActivityItems([activity]) + adapterSubagentsItem())
                default: deliver([item] + adapterSubagentsItem())
                }
            case .unavailable(let reason, let restarting):
                deliver([.head(failed(reason, restarting: restarting, after: follow))])
            case .refused(let message):
                deliver([.head(failed(message, restarting: false, after: follow))])
            }
        }

        /// The `subagents` item of an Adapter's conversation, when the list changed since the last one sent.
        private func adapterSubagentsItem() -> [ConversationItem] { subagentsItem(adapterSubagents.list) }

        /// The `subagents` item when the subscriber takes it and the list differs from the last one sent. An open sends it
        /// always: a new conversation starts the client's list again.
        private func subagentsItem(_ list: [Subagent], opening: Bool = false) -> [ConversationItem] {
            guard takesSubagents, opening || list != sentSubagents else { return [] }
            sentSubagents = list
            return [.subagents(list)]
        }

        /// The `tasks` item when the subscriber takes it and the list differs from the last one sent. An open sends it always.
        private func tasksItem(_ list: [BackgroundTask], opening: Bool = false) -> [ConversationItem] {
            guard takesTasks, opening || list != sentTasks else { return [] }
            sentTasks = list
            return [.tasks(list)]
        }

        /// The `thread_activity` items for a subscriber that did not declare `subagents`.
        private func threadActivityItems(_ activity: [ThreadActivity]) -> [ConversationItem] {
            takesThreadActivity ? activity.map(ConversationItem.threadActivity) : []
        }

        /// A head with what the client holds and why the Adapter cannot serve it.
        private func failed(_ reason: String, restarting: Bool, after follow: AdapterFollow) -> ConversationHead {
            ConversationHead(agent: following?.agent, id: following?.id, count: follow.count, status: following?.status,
                             approvals: follow.head?.approvals ?? [], verbs: follow.head?.verbs ?? [], adapterFailure: reason,
                             adapterRestarts: restarting)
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
                let asked = asking(entries: entries, markers: tail.markers)
                let changed: [ConversationItem] = asked.opened.map(ConversationItem.approval) + asked.closed.map(ConversationItem.approvalClosed)
                // The open's snapshot already holds the activity of a change that came before it.
                let activity = change.revision > openedAtRevision ? change.activity : []
                let subagents = (change.subagents.map { subagentsItem($0) } ?? []) + (change.tasks.map { tasksItem($0) } ?? [])
                    + threadActivityItems(activity)
                return again + items(of: tail) + subagents + approved(approvals.map(\.offer), entries: entries).map(ConversationItem.approval)
                    + changed + (changed.isEmpty ? [] : [.head(head(count: entries.count))])
            }
            let turns = takesTurnSpans && change.revision > openedAtRevision ? change.turns : []
            if !sent.isEmpty || !turns.isEmpty { deliver(sent, turns: turns) }
            if change.continued { refresh() }
        }

        // MARK: Approvals

        /// Makes the Approvals of `offers` from the Entries, keeps them, and gives the ones that are new or changed: a
        /// `call` can show in the Transcript after the offer came. An Approval whose call has its result now was answered
        /// in the terminal, so the hook gives it back.
        private func approved(_ offers: [ApprovalOffer], entries: [Entry]) -> [Approval] {
            var changed: [Approval] = []
            for offer in offers {
                let known = approvals.firstIndex { $0.offer.id == offer.id }
                let since = known.map { approvals[$0].since } ?? entries.count
                var made: Approval? = switch offer.agent {
                case .claude: ClaudeApprovals.approval(id: offer.id, payload: offer.payload, entries: entries, newFrom: since)
                case .codex: CodexApprovals.approval(id: offer.id, payload: offer.payload, entries: entries)
                case .pi, .opencode, .named: nil
                }
                // The call found first stays: a later call that runs the same command, or the result of this one, must
                // not move the Approval to another call, whose result would then release the hook.
                if let known, let found = approvals[known].approval.call { made?.call = found }
                guard let approval = made else { continue }
                if let call = approval.call, ClaudeApprovals.isAnswered(call: call, in: entries) { feed.closeByTerminal(approval.id) }
                if let at = known {
                    guard approvals[at].approval != approval else { continue }
                    approvals[at].approval = approval
                } else {
                    approvals.append((offer, approval, since))
                }
                changed.append(approval)
            }
            return changed
        }

        /// Brings `questions` to the read-only questions of the Entries, for a subscriber of a Codex Pane that takes
        /// Approvals: the ones that are new, and the ones that closed, when the terminal answered them or the turn ended.
        private func asking(entries: [Entry], markers: [Marker]) -> (opened: [Approval], closed: [ApprovalClosed]) {
            let now = takesApprovals && following?.agent == .codex ? CodexApprovals.questions(in: entries, markers: markers) : []
            let opened = now.filter { !questions.contains($0) }
            let closed = questions.filter { old in !now.contains { $0.id == old.id } }.map { ApprovalClosed(id: $0.id, by: .terminal) }
            questions = now
            return (opened, closed)
        }

        /// The watcher heard a hook open or close an Approval.
        fileprivate func heard(_ event: ApprovalWatcher.Event) {
            guard !cancelled, takesApprovals else { return }
            switch event {
            case .opened(let offer):
                guard offer.conversation == following?.id, !approvals.contains(where: { $0.offer.id == offer.id }) else { return }
                let entries = tail?.sync { $0.entries } ?? []
                let opened = approved([offer], entries: entries)
                guard !opened.isEmpty else { return }
                deliver(opened.map(ConversationItem.approval) + [.head(head(count: entries.count))])
            case .closed(let closed, _):
                guard let at = approvals.firstIndex(where: { $0.offer.id == closed.id }) else { return }
                approvals.remove(at: at)
                deliver([.approvalClosed(closed), .head(head(count: count()))])
            }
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
