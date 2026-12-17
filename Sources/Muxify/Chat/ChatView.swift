import AppKit
import MuxifyCore
import Observation

/// Which of its two views a Pane shows. A Pane that has only its Terminal View never has one of these.
enum ChatOrTerminal: Equatable {
    case chat, terminal
}

/// Where the list of a conversation stands, so coming back to the Pane, or back from a sub-agent, puts it there again.
enum ChatScrollAnchor: Equatable {
    /// The last row is in view, and a new row keeps it there.
    case end
    case offset(CGFloat)
}

/// Why the Chat View's input cannot send now. This is the one rule for it: the Approvals that a Chat Adapter opens come in
/// the `head`'s `approvals`, and a new reason is a new case here.
enum ChatSendBlock: Equatable {
    /// The feed has not said yet which Agent runs in the Pane, or has not said it since the view came back to the Pane.
    case waiting
    /// No Agent runs in the Pane, so the text would go to what runs there now, such as a shell.
    case agentEnded
    /// The Agent's program runs, and its Extension has not reported a conversation: the Agent takes no message yet
    /// (ADR 0129).
    case starting
    /// The Agent waits for an answer: an open Approval, or, while Approvals are not read, a dialog in its terminal, which
    /// its `blocked` Status tells. The text would go into that dialog.
    case approval
    /// The Agent's Chat Adapter cannot run now, with the reason that the head gives.
    case adapterFailure(String)

    static func of(_ head: ConversationHead?) -> ChatSendBlock? {
        guard let head else { return .waiting }
        guard head.agent != nil else { return .agentEnded }
        if head.starting { return .starting }
        if let failure = head.adapterFailure { return .adapterFailure(failure) }
        return !head.approvals.isEmpty || head.status == .blocked ? .approval : nil
    }

    var reason: String {
        switch self {
        case .waiting: "Waiting for the Agent"
        case .agentEnded: "Agent ended"
        case .starting: "Agent is starting"
        case .approval: "Answer the Approval first"
        case .adapterFailure(let failure): failure
        }
    }
}

/// Why a send stopped after it began. Once its paste went, the text is in the Agent's prompt, without Enter.
enum ChatSendStop: Error, Equatable {
    /// The Window's link changed. A Pane id names a Pane of one tmux server, so the rest would reach a Pane of another.
    case linkChanged
    /// During the pause before Enter, the rule turned Send off: a dialog that opened would take the Enter as its answer.
    case blocked(ChatSendBlock)
    /// During the pause before Enter, the view left the Pane, so it cannot tell whether a dialog opened there.
    case paneLeft

    var reason: String {
        switch self {
        case .linkChanged: "the connection to the Environment changed"
        case .blocked(.approval): "an Approval opened"
        case .blocked(.agentEnded): "the Agent ended"
        case .blocked(.starting): "the Agent is starting"
        case .blocked(.adapterFailure): "the Agent's Chat Adapter stopped"
        case .blocked(.waiting), .paneLeft: "the Chat View left the Pane"
        }
    }
}

/// A message that the user sent from the input, which the Agent's Transcript does not have yet. The Chat View shows it
/// at the end of the Pane's chat until the Entry of the turn that it opens comes, so the user sees the message at once,
/// also while the Agent holds it in its queue.
struct PendingMessage: Equatable {
    enum Phase: Equatable {
        /// The paste or its Enter is on its way to the Pane.
        case sending
        /// The paste and its Enter reached the Pane.
        case sent
    }

    let id: Int
    let text: String
    /// The Pane's conversation when the send began: a new one, as after `/clear`, will not have the message. Nil when the
    /// Agent had no conversation yet: the first one that comes is the message's.
    var conversation: String?
    /// The last user turn that the view held when the send began, or that an earlier message took: the first turn after it
    /// that a user Entry opens is this message's.
    var after: Int
    var phase: Phase
    /// The index of the Entry that a Say made of the message, when the Adapter told it: the Entry with that index takes the
    /// message, whatever its turn.
    var index: Int?

    /// The messages that the conversation does not have yet. Each user Entry that opens a turn after a message's `after`
    /// takes the oldest message, without a text compare: an Agent can change the text, as Claude Code does with a path to
    /// an image. A new conversation, or an Agent that ended, takes them all.
    static func remaining(_ messages: [PendingMessage], in conversation: ChatConversation) -> [PendingMessage] {
        guard let head = conversation.head, head.agent != nil else { return [] }
        let openers = conversation.entries.lazy.map(\.entry).filter { $0.role == .user && $0.meta == nil }.map(\.turn)
        var left: [PendingMessage] = []
        var taken = Int.min
        for var message in messages {
            if message.conversation == nil { message.conversation = head.id }
            guard message.conversation == head.id else { continue }
            if let index = message.index {
                if !conversation.entries.contains(where: { $0.entry.index == index }) { left.append(message) }
                continue
            }
            message.after = max(message.after, taken)
            if let turn = openers.first(where: { $0 > message.after }) { taken = turn } else { left.append(message) }
        }
        return left
    }
}

/// One conversation that the Chat View holds: the Pane's, or a sub-agent's that its thread row opened. Its Entries are a run
/// of indexes with no gap, from the first one loaded to the last one sent.
struct ChatConversation: Equatable {
    /// A sub-agent's conversation: the thread, and the id of the conversation whose row opened it.
    struct Thread: Equatable {
        let ref: ThreadRef
        let parent: String
    }

    /// Tells this conversation's items from those of the others in the stack, and from those of an earlier subscription.
    let serial: Int
    /// Nil for the Pane's conversation.
    let thread: Thread?
    var head: ConversationHead?
    /// This subscription's feed sent a head. Until it does, `head` can be one held from before, which cannot tell
    /// whether an Approval opened while the view was away.
    var headIsCurrent = false
    /// In index order.
    var entries: [ConversationEntry] = []
    /// In the order of their `before`.
    var markers: [Marker] = []
    var turns: [Int: TurnSpan] = [:]
    var clockOffset: TimeInterval = 0
    var statusReceivedAt: Date?
    /// The Host's list of the sub-agents at every depth: the latest `subagents` item. Nil while the Host sent none, also from
    /// a Host that does not send it: then no sub-agent shows as active (ADR 0131).
    var subagents: [Subagent]?
    /// The Host's list of the background shells and Monitors that run: the latest `tasks` item. Nil while the Host sent none,
    /// also from a Host that does not send it: then no task shows (ADR 0137).
    var tasks: [BackgroundTask]?
    /// A load of older Entries is on its way, so a scroll near the top asks for nothing more.
    var loadingOlder = false
    /// A load of older Entries failed: the list asks for none until the conversation starts again.
    var olderFailed = false
    /// The open Approvals that the feed sent, in the order they opened: only those that the `head` names.
    var approvals: [Approval] = []

    func target(in paneID: String) -> ConversationTarget {
        thread.map { .thread(id: $0.ref.id, kind: $0.ref.kind, parent: $0.parent) } ?? .pane(paneID)
    }

    /// The same conversation for a new subscription: it keeps what the view holds, with no load of older Entries on its way.
    func continued(serial: Int) -> ChatConversation {
        ChatConversation(serial: serial, thread: thread, head: head, entries: entries, markers: markers, turns: turns,
                         clockOffset: clockOffset, statusReceivedAt: statusReceivedAt, subagents: subagents, tasks: tasks, approvals: approvals)
    }

    /// Where a subscription starts: after the last Entry held, in the conversation held. Nil asks for the last Entries.
    var heldEnd: (after: Int, have: String)? {
        head?.id.flatMap { id in entries.last.map { (after: $0.entry.index, have: id) } }
    }

    /// Takes what the feed sent: a new conversation id starts again, an Entry with the index of one held replaces it, and an
    /// Entry past a gap after the last one starts the list at it, since the feed sends only the last Entries of a long gap.
    mutating func apply(_ items: [ConversationItem], receivedAt: Date) {
        for item in items {
            switch item {
            case .head(let new):
                let changedConversation = new.id != head?.id || new.agent != head?.agent
                if changedConversation {
                    entries = []
                    markers = []
                    turns = [:]
                    subagents = nil
                    tasks = nil
                    olderFailed = false
                }
                if changedConversation || new.status != head?.status { statusReceivedAt = receivedAt }
                clockOffset = ChatTiming.clockOffset(hostNow: new.now, receivedAt: receivedAt)
                // The head names every open Approval, of a new conversation too: an `approval` item may come just before it.
                approvals.removeAll { !new.approvals.contains($0.id) }
                // A Transcript that got shorter: the Entries from `count` on are gone.
                let shortened = entries.last.map { $0.entry.index >= new.count } == true
                entries.removeAll { $0.entry.index >= new.count }
                markers.removeAll { $0.before > new.count }
                if shortened {
                    let lastTurn = entries.last?.entry.turn ?? 0
                    turns = turns.filter { $0.key < lastTurn }
                }
                head = new
                headIsCurrent = true
            case .entry(let new):
                insert([new])
            case .marker(let marker):
                guard !markers.contains(marker) else { continue }
                markers.insert(marker, at: markers.firstIndex { $0.before > marker.before } ?? markers.endIndex)
            case .turn(let turn):
                turns[turn.turn] = turn
            case .approval(let approval):
                if let at = approvals.firstIndex(where: { $0.id == approval.id }) { approvals[at] = approval } else { approvals.append(approval) }
            case .approvalClosed(let closed):
                approvals.removeAll { $0.id == closed.id }
            case .subagents(let list):
                subagents = list
            case .tasks(let list):
                tasks = list
            case .threadActivity:
                // The Host sends it only to a client that did not declare `subagents`, and the Mac declares it (ADR 0131).
                break
            }
        }
    }

    /// Puts each Entry in its place by index, replacing one with the same index.
    mutating func insert(_ new: [ConversationEntry]) {
        for entry in new {
            let index = entry.entry.index
            if let last = entries.last?.entry.index, index > last {
                if index > last + 1 { entries = [] }
                entries.append(entry)
            } else if let at = entries.firstIndex(where: { $0.entry.index >= index }) {
                if entries[at].entry.index == index { entries[at] = entry } else { entries.insert(entry, at: at) }
            } else {
                entries.append(entry)
            }
        }
    }
}

/// One App Window's Chat View: the Entries of the conversation of the Window's active Pane, in the Terminal's place
/// (ADR 0111). Made on first use, as a `GitView` is, and kept while the Window lives. The store tells it which Pane to
/// follow; it subscribes and reads through the Window's link, so a Local and a Remote App Window differ only in the link.
///
/// It holds a stack of conversations: the Pane's, then each sub-agent's that the user opened from a thread row. The top one
/// shows. Each one in the stack keeps its subscription, so going back shows the parent as it is now, and a new conversation
/// of the Pane closes the sub-agents of the old one. For the Panes it left, it keeps the stack as it was and the scroll
/// anchors: following a Pane again shows what it held at once, and asks the feed only for the Entries after it.
///
/// At the bottom, an input sends the user's text to the Pane's Agent as a paste into its Pane, then Enter.
@MainActor
@Observable
final class ChatView {
    /// The target, `after`, `have`, and `watch`, which holds the hooks of the Pane's Approvals.
    typealias Watcher = (ConversationTarget, Int?, String?, Bool, @escaping ([ConversationItem]) -> Void) -> EnvironmentSubscription
    typealias Reader = (ConversationEntriesRequest) async throws -> ConversationEntries
    typealias Answerer = (ApprovalAnswer) async throws -> ApprovalAnswerResult
    typealias Runner = @MainActor (ViewCommand) async throws -> String
    typealias Sayer = (ConversationSay) async throws -> Int?

    let windowID: String
    /// Subscribes to a conversation through the Window's current link.
    @ObservationIgnored var watcher: Watcher?
    /// Reads older Entries, and one whole Entry, through the Window's current link.
    @ObservationIgnored var reader: Reader?
    /// Makes the runner of one send: it runs tmux commands through the Window's link of this moment, and throws
    /// `ChatSendStop.linkChanged` once that link has changed.
    @ObservationIgnored var makeRunner: (() -> Runner)?
    /// Gives text to the Agent through its Chat Adapter, through the Window's current link.
    @ObservationIgnored var sayer: Sayer?
    /// Sends an answer to an Approval through the Window's current link.
    @ObservationIgnored var answerer: Answerer?
    /// Switches the Pane to its Terminal View, for an option that gives the Approval back to the terminal.
    @ObservationIgnored var showTerminal: (() -> Void)?
    /// The list, which takes Focus.
    @ObservationIgnored weak var keyView: NSView?
    /// The input at the bottom, which takes the keys that type text.
    @ObservationIgnored weak var inputView: NSView?

    /// The Pane that the view follows, nil while the Terminal View shows.
    private(set) var paneID: String?
    /// The view shows the Pane in the Terminal's place, so its subscription holds the hooks of the Pane's Approvals. While
    /// the Pane shows its Terminal View, the view still follows it, and an Approval goes to the terminal at once.
    private(set) var watching = false
    /// The Pane's conversation first, then each open sub-agent's. Never empty.
    private(set) var stack: [ChatConversation] = [ChatConversation(serial: 0, thread: nil)]
    /// While the Pane's Agent starts: when the Host first saw its program, by the Host's clock (ADR 0129).
    private var startedAt: Date?
    /// The Agent has been starting for `slowStart`, so the view says so and offers the Terminal View.
    private(set) var startIsSlow = false
    @ObservationIgnored private var slowStartTimer: Scheduled?

    @ObservationIgnored private var anchors: [String: ChatScrollAnchor] = [:]
    /// The Tool groups the user opened in each conversation, by the key of `anchorKey`, kept while the Window lives.
    @ObservationIgnored private var groupsOpened: [String: Set<String>] = [:]
    /// The stack of each Pane the view left, kept while the Window lives. Without it, each open of a Pane waited for the feed
    /// to read the whole Transcript again before the first row.
    @ObservationIgnored private var leftStacks: [String: [ChatConversation]] = [:]
    @ObservationIgnored private var subscriptions: [Int: EnvironmentSubscription] = [:]
    /// Each new subscription gets a new serial, so that a late item of an old one is dropped.
    @ObservationIgnored private var serial = 0
    @ObservationIgnored private var wantsFocus = false

    /// The text in the input, for the Pane that the view follows.
    private(set) var draft = ""
    /// The text in the input of each Pane the view left, kept while the Window lives.
    @ObservationIgnored private var drafts: [String: String] = [:]
    /// The Panes whose text is on its way to them.
    private var sending: Set<String> = []
    /// Why the last send to a Pane failed, until the user changes the text or sends again.
    private var failures: [String: String] = [:]
    /// The messages sent to each Pane that its Agent's Transcript does not have yet, in the order they were sent. Kept while
    /// the Window lives, also for the Panes the view left.
    private var pendings: [String: [PendingMessage]] = [:]
    @ObservationIgnored private var lastPendingID = 0

    @ObservationIgnored private let scheduler: any Scheduler

    init(windowID: String, scheduler: any Scheduler = SystemScheduler.shared) {
        self.windowID = windowID
        self.scheduler = scheduler
    }

    /// The conversation that shows.
    var shown: ChatConversation { stack[stack.count - 1] }
    var head: ConversationHead? { shown.head }
    var entries: [ConversationEntry] { shown.entries }
    var markers: [Marker] { shown.markers }
    var turns: [Int: TurnSpan] { shown.turns }
    /// The Host's list of the Pane's sub-agents. A sub-agent's chat shows its rows from it too: the Pane's list has every depth.
    var subagents: [Subagent]? { stack[0].subagents }
    var tasks: [BackgroundTask]? { stack[0].tasks }
    /// The sub-agent whose conversation shows, nil for the Pane's.
    var thread: ThreadRef? { shown.thread?.ref }

    /// Names the shown conversation for its scroll anchor: the Pane, then the path of threads to it.
    var anchorKey: String? {
        paneID.map { ([$0] + stack.compactMap { $0.thread?.ref.id }).joined(separator: "/") }
    }

    // MARK: Following

    /// Follows the conversation of `paneID`, or none with nil, and holds the hooks of its Approvals while `watching`. Following
    /// the Pane it follows already changes only the hold. `startedAt` is when its Agent's start began, while it starts.
    func follow(_ paneID: String?, watching: Bool = false, startedAt: Date? = nil) {
        let watching = paneID != nil && watching
        self.startedAt = paneID == nil ? nil : startedAt
        defer { watchStart() }
        guard paneID != self.paneID else {
            guard watching != self.watching else { return }
            self.watching = watching
            return subscribeAgain(at: 0)
        }
        self.watching = watching
        if let old = self.paneID {
            leftStacks[old] = stack
            drafts[old] = draft.isEmpty ? nil : draft
        }
        cancelAll()
        self.paneID = paneID
        draft = paneID.flatMap { drafts.removeValue(forKey: $0) } ?? ""
        let held = paneID.flatMap { leftStacks.removeValue(forKey: $0) } ?? [ChatConversation(serial: 0, thread: nil)]
        stack = held.map { $0.continued(serial: nextSerial()) }
        stack.forEach(subscribe)
    }

    /// The Window's link, or what it serves, changed: subscribes each conversation again, asking only for the Entries after
    /// the last one that the view holds.
    func linkChanged() {
        guard paneID != nil else { return }
        for at in stack.indices { subscribeAgain(at: at) }
    }

    /// A new subscription for the conversation at `at`, which keeps what the view holds. The old one ends after the new one
    /// starts, so a hook that the view holds sees no moment without a watcher.
    private func subscribeAgain(at index: Int) {
        let conversation = stack[index]
        stack[index] = conversation.continued(serial: nextSerial())
        subscribe(stack[index])
        subscriptions.removeValue(forKey: conversation.serial)?.cancel()
    }

    private func nextSerial() -> Int {
        serial += 1
        return serial
    }

    /// How long an Agent starts before the view says that it takes long (ADR 0129).
    static let slowStart = Duration.seconds(15)

    /// Turns `startIsSlow` on once the Agent has started for `slowStart` by the Host's clock, and off when it does not start
    /// any more. It runs again when the Pane, its start or its head changes.
    private func watchStart() {
        slowStartTimer?.cancel()
        slowStartTimer = nil
        guard let startedAt, stack[0].head?.starting == true else { return setSlow(false) }
        let left = Self.slowStart.timeInterval - (scheduler.now.timeIntervalSince(startedAt) + stack[0].clockOffset)
        setSlow(left <= 0)
        if left > 0 { slowStartTimer = scheduler.after(.seconds(left)) { [weak self] in self?.setSlow(true) } }
    }

    private func setSlow(_ slow: Bool) {
        if startIsSlow != slow { startIsSlow = slow }
    }

    private func subscribe(_ conversation: ChatConversation) {
        guard let paneID, let watcher else { return }
        let serial = conversation.serial
        let watch = watching && conversation.thread == nil
        let held = conversation.heldEnd
        subscriptions[serial] = watcher(conversation.target(in: paneID), held?.after, held?.have, watch) { [weak self] items in
            self?.receive(items, into: serial)
        }
    }

    private func cancelAll() {
        subscriptions.values.forEach { $0.cancel() }
        subscriptions = [:]
    }

    /// Ends the subscriptions. The window is going, or the server it read from is gone.
    func close() {
        follow(nil)
    }

    /// Takes what the feed sent for the Pane's conversation.
    func receive(_ items: [ConversationItem], at receivedAt: Date = .now) {
        receive(items, into: stack[0].serial, at: receivedAt)
    }

    private func receive(_ items: [ConversationItem], into serial: Int, at receivedAt: Date = .now) {
        guard let at = stack.firstIndex(where: { $0.serial == serial }) else { return }
        var conversation = stack[at]
        conversation.apply(items, receivedAt: receivedAt)
        guard conversation != stack[at] else { return }
        stack[at] = conversation
        if at == 0 {
            watchStart()
            answering.formIntersection(conversation.approvals.map(\.id))
            if let paneID, let held = pendings[paneID] {
                let left = PendingMessage.remaining(held, in: conversation)
                if left != held { pendings[paneID] = left.isEmpty ? nil : left }
            }
        }
        // The sub-agents open belong to the conversation that their row was in: a new one of the Pane closes them.
        if at == 0, stack.count > 1, stack[1].thread?.parent != conversation.head?.id { close(after: 0) }
    }

    // MARK: Threads

    /// Opens the sub-agent's conversation over the shown one. Its parent is the Pane's conversation at every depth: the Host
    /// finds every sub-agent of a session from the session's Transcript.
    func open(_ thread: ThreadRef) {
        guard let parent = stack[0].head?.id, shown.thread?.ref != thread else { return }
        push(ChatConversation.Thread(ref: thread, parent: parent))
    }

    /// Goes back to the conversation under the shown sub-agent's.
    func back() {
        guard stack.count > 1 else { return }
        close(after: stack.count - 2)
    }

    private func push(_ thread: ChatConversation.Thread) {
        let conversation = ChatConversation(serial: nextSerial(), thread: thread)
        stack.append(conversation)
        subscribe(conversation)
    }

    /// Closes every conversation above the one at `index`.
    private func close(after index: Int) {
        for conversation in stack[(index + 1)...] { subscriptions.removeValue(forKey: conversation.serial)?.cancel() }
        stack.removeSubrange((index + 1)...)
    }

    // MARK: Reads

    /// Asks for the Entries before the first one held, at most `ConversationFeed.rangeCount`, once: a scroll near the top
    /// while they come asks for nothing more.
    func loadOlder() {
        let conversation = shown
        guard !conversation.loadingOlder, !conversation.olderFailed, let id = conversation.head?.id,
              let first = conversation.entries.first?.entry.index, first > 0, let reader else { return }
        stack[stack.count - 1].loadingOlder = true
        let request = ConversationEntriesRequest(conversation: id, .range(from: max(0, first - ConversationFeed.rangeCount), to: first - 1))
        let serial = conversation.serial
        Task { [weak self] in
            let older = try? await reader(request)
            self?.update(serial, id: id) { conversation in
                conversation.loadingOlder = false
                guard let older else { return conversation.olderFailed = true }
                // Only Entries before the first held one: the list may have started again at a gap meanwhile.
                guard let first = conversation.entries.first?.entry.index else { return }
                conversation.entries = older.entries.filter { $0.entry.index < first } + conversation.entries
                for olderTurn in older.turns ?? [] where conversation.turns[olderTurn.turn] == nil {
                    conversation.turns[olderTurn.turn] = olderTurn
                }
            }
        }
    }

    /// Asks for the whole text of a clipped Entry of the shown conversation, which replaces the clipped one.
    func loadWhole(_ index: Int) {
        let conversation = shown
        guard let id = conversation.head?.id, conversation.entries.contains(where: { $0.entry.index == index && $0.clipped != nil }),
              let reader else { return }
        let serial = conversation.serial
        Task { [weak self] in
            guard let whole = try? await reader(ConversationEntriesRequest(conversation: id, .whole(index: index))).entries.first,
                  whole.entry.index == index else { return }
            self?.update(serial, id: id) { conversation in
                guard let at = conversation.entries.firstIndex(where: { $0.entry.index == index }) else { return }
                conversation.entries[at] = whole
            }
        }
    }

    /// Changes the conversation with `serial` while it still holds the conversation `id`.
    private func update(_ serial: Int, id: String, _ change: (inout ChatConversation) -> Void) {
        guard let at = stack.firstIndex(where: { $0.serial == serial }), stack[at].head?.id == id else { return }
        change(&stack[at])
    }

    // MARK: What it says besides the Entries

    func statusLine(at now: Date, active: ChatSubagents.Active) -> String? {
        let pane = stack[0]
        guard let agent = pane.head?.agent else { return nil }
        var line = agent.displayName
        if let status = pane.head?.status {
            let since = ChatTiming.statusSince(status, entries: pane.entries, markers: pane.markers, turns: pane.turns)
            let text = ChatTiming.since(since, now: now, clockOffset: pane.clockOffset, fallback: pane.statusReceivedAt)
            line += " · \(status.rawValue) · \(text)"
        }
        return ChatSubagents.words(active).map { line + " · " + $0 } ?? line
    }

    /// The rows of the Status line's popover, as the Host's lists say: the running sub-agents at every depth, each under its
    /// parent, with their tasks under them. Also while a sub-agent's own chat shows.
    var statusRows: [ChatSubagents.Row] { ChatSubagents.rows(subagents: subagents, tasks: tasks) }

    /// How many sub-agents, shells and Monitors run.
    var active: ChatSubagents.Active { ChatSubagents.active(subagents: subagents, tasks: tasks) }

    /// The thread of a sub-agent in the Host's list, to open its chat.
    func threadRef(of subagent: Subagent) -> ThreadRef? {
        stack[0].head?.agent.map { ThreadRef(id: subagent.thread, kind: $0, title: subagent.title) }
    }

    /// What replaces an empty list: no turn yet, or an Agent that is gone. Nothing while the first `head` has not come.
    var emptyState: String? {
        guard entries.isEmpty, pending.isEmpty, let head else { return nil }
        if let failure = head.adapterFailure { return head.adapterRestarts ? failure + "\nRestarting…" : failure }
        guard let agent = head.agent else { return "Agent ended" }
        return head.starting ? "Starting \(agent.displayName)…" : "No turn yet"
    }

    /// What the view says once the Agent takes long to start: its terminal can hold a question that only the user answers.
    var slowStartHint: String? {
        guard startIsSlow, stack[0].head?.starting == true, let agent = stack[0].head?.agent else { return nil }
        return "\(agent.displayName) is taking long to start. It can be waiting for an answer in its terminal."
    }

    // MARK: Approvals

    /// The Pane's open Approvals, a sub-agent's too: they show also while a sub-agent's chat shows, since the Pane's Agent waits.
    var approvals: [Approval] { stack[0].approvals }
    /// The Approvals whose answer is on its way, or won and waits for its `approval_closed`: their cards take no second answer.
    private(set) var answering: Set<String> = []
    /// Why the last answer to an Approval did not reach it, until the user answers again.
    private(set) var answerFailures: [String: String] = [:]
    /// The text in each card's field, for an option that takes text.
    var approvalTexts: [String: String] = [:]

    /// Sends the user's pick to the Approval's hook. The card goes when its `approval_closed` comes; a refusal says that the
    /// Approval was closed already, so the card goes at once. An option that gives the Approval back to the terminal also
    /// switches the Pane to its Terminal View.
    func answer(_ approval: Approval, _ pick: ApprovalCard.Pick) {
        guard !answering.contains(approval.id), approvals.contains(where: { $0.id == approval.id }), let answerer else { return }
        answering.insert(approval.id)
        answerFailures[approval.id] = nil
        let request = RequestID(UUID().uuidString)
        let (answer, toTerminal) = switch pick {
        case .option(let option, let text):
            (ApprovalAnswer(request: request, approval: approval.id, option: option.id, text: option.takesText ? text : nil), option.toTerminal)
        case .answers(let answers):
            (ApprovalAnswer(request: request, approval: approval.id, option: nil, answers: answers.picks,
                            other: answers.other.isEmpty ? nil : answers.other), false)
        }
        let serial = stack[0].serial
        Task { [weak self] in
            let outcome: Result<ApprovalAnswerResult, Error>
            do { outcome = .success(try await answerer(answer)) } catch { outcome = .failure(error) }
            self?.answered(approval.id, in: serial, outcome: outcome, toTerminal: toTerminal)
        }
    }

    /// The Approval that a Chat View on another client, or in another App Window, holds while this one follows the Pane
    /// for its Terminal View: its hook blocks the Pane's terminal, which shows no dialog until an answer comes. Nil while
    /// this Chat View holds the hooks itself, since it shows the card.
    var heldApproval: Approval? {
        watching ? nil : approvals.first { $0.terminal == .blocked }
    }

    /// "Answer here": gives the held Approval back to the Pane's terminal, which then shows its own dialog.
    func answerHere() {
        guard let approval = heldApproval, let option = approval.options.first(where: \.toTerminal) else { return }
        answer(approval, .option(option, text: nil))
    }

    private func answered(_ id: String, in serial: Int, outcome: Result<ApprovalAnswerResult, Error>, toTerminal: Bool) {
        switch outcome {
        case .success(let result):
            approvalTexts[id] = nil
            // A won answer keeps the card off until its `approval_closed` takes it: a second tap now would answer twice.
            guard result.refusal != nil else { break }
            answering.remove(id)
            if let at = stack.firstIndex(where: { $0.serial == serial }) {
                stack[at].approvals.removeAll { $0.id == id }
            }
        case .failure(let error):
            answering.remove(id)
            answerFailures[id] = "Not answered: " + ((error as? LocalizedError)?.errorDescription ?? String(describing: error))
        }
        if toTerminal { showTerminal?() }
    }

    // MARK: Input

    /// What the input says while it is empty: the Pane's Agent, which gets the text also while a sub-agent's chat shows.
    var inputPrompt: String {
        stack[0].head?.agent.map { "Message \($0.displayName)" } ?? "Message the Agent"
    }

    var sendBlock: ChatSendBlock? { stack[0].headIsCurrent ? ChatSendBlock.of(stack[0].head) : .waiting }
    var isSending: Bool { paneID.map(sending.contains) ?? false }
    var sendFailure: String? { paneID.flatMap { failures[$0] } }

    /// Send is on while the rule lets it, no send is on its way, and the text is more than white space.
    var canSend: Bool {
        sendBlock == nil && !isSending && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The user changed the text in the input.
    func edit(_ text: String) {
        guard text != draft else { return }
        draft = text
        if let paneID { failures[paneID] = nil }
    }

    /// The messages sent to the Pane that its Transcript does not have yet. They show under the Pane's chat, not a sub-agent's.
    var pending: [PendingMessage] {
        guard stack.count == 1, let paneID else { return [] }
        return pendings[paneID] ?? []
    }

    /// The rows of the pending messages, after the rows of the Entries.
    var pendingRows: [ChatRowItem] {
        let index = (entries.last?.entry.index ?? -1) + 1
        return pending.map { ChatRowItem(id: "chat-pending-\($0.id)", index: index, row: .pending(text: $0.text, status: status(of: $0))) }
    }

    /// What a pending message's row says under its text.
    func status(of message: PendingMessage) -> String {
        switch message.phase {
        case .sending: "Sending…"
        case .sent: "Sent · waiting for \(stack[0].head?.agent?.displayName ?? "the Agent")"
        }
    }

    /// Sends the input's text to the Agent as the user's turn: a paste into its Pane, bracketed for an Agent that asked for
    /// it, then Enter. The text shows at once as a pending message at the end of the chat, until the Agent writes it to its
    /// Transcript. The input clears when the text reached the Pane; a failure takes the pending message away, keeps the text
    /// in the input and says why.
    func send() {
        guard canSend, let paneID, let runner = makeRunner?() else { return }
        let say = stack[0].head.flatMap { head in head.verbs.contains(.say) ? head.id : nil }
        let typed = draft
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        sending.insert(paneID)
        failures[paneID] = nil
        lastPendingID += 1
        let pendingID = lastPendingID
        pendings[paneID, default: []].append(PendingMessage(id: pendingID, text: text, conversation: stack[0].head?.id,
                                                            after: stack[0].entries.last?.entry.turn ?? 0, phase: .sending))
        if let say, let sayer {
            // The Agent's Adapter takes the text itself: no paste, and the Entry that it makes comes by its index.
            Task { [weak self] in
                var failure: String?
                var index: Int?
                do {
                    index = try await sayer(ConversationSay(conversation: say, text: text))
                } catch {
                    failure = "Not sent: " + ((error as? LocalizedError)?.errorDescription ?? String(describing: error))
                }
                self?.sent(typed, to: paneID, pending: pendingID, failure: failure, index: index)
            }
            return
        }
        let scheduler = scheduler
        Task { [weak self] in
            var failure: String?
            var pasted = false
            do {
                _ = try await runner(.paste(pane: paneID, text: text))
                pasted = true
                // An Agent can take an Enter that comes with the paste as part of it.
                try await scheduler.sleep(for: Self.enterDelay)
                if let stop = self?.enterStop(for: paneID) { throw stop }
                _ = try await runner(.sendKeys(target: paneID, keys: ["Enter"], literal: false, client: nil))
            } catch {
                let why = (error as? ChatSendStop)?.reason ?? (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                failure = pasted ? "Enter not sent: \(why). The text is in the Agent's prompt." : "Not sent: \(why)"
            }
            self?.sent(typed, to: paneID, pending: pendingID, failure: failure)
        }
    }

    /// Why the Enter after a paste into `pane` must not go now. The rule is asked again: a dialog can open in the pause.
    private func enterStop(for pane: String) -> ChatSendStop? {
        guard pane == paneID else { return .paneLeft }
        return sendBlock.map(ChatSendStop.blocked)
    }

    /// The pause between the paste and its Enter, the phone's too.
    static let enterDelay = Duration.milliseconds(150)

    private func sent(_ typed: String, to pane: String, pending: Int, failure: String?, index: Int? = nil) {
        sending.remove(pane)
        if let failure {
            pendings[pane]?.removeAll { $0.id == pending }
            if pendings[pane]?.isEmpty == true { pendings[pane] = nil }
            return failures[pane] = failure
        }
        if let at = pendings[pane]?.firstIndex(where: { $0.id == pending }) {
            pendings[pane]?[at].phase = .sent
            pendings[pane]?[at].index = index
            // The Entry may have come before the reply: then the message is already in the chat.
            if pane == paneID, let held = pendings[pane] {
                let left = PendingMessage.remaining(held, in: stack[0])
                if left != held { pendings[pane] = left.isEmpty ? nil : left }
            }
        }
        // Text typed while the send was on its way stays.
        if pane == paneID {
            if draft == typed { draft = "" }
        } else if drafts[pane] == typed {
            drafts[pane] = nil
        }
    }

    // MARK: Scroll

    func anchor(for key: String?) -> ChatScrollAnchor {
        key.flatMap { anchors[$0] } ?? .end
    }

    func setAnchor(_ anchor: ChatScrollAnchor, for key: String?) {
        guard let key else { return }
        anchors[key] = anchor
    }

    func openGroups(for key: String?) -> Set<String> {
        key.flatMap { groupsOpened[$0] } ?? []
    }

    func setOpenGroups(_ groups: Set<String>, for key: String?) {
        guard let key else { return }
        groupsOpened[key] = groups.isEmpty ? nil : groups
    }

    // MARK: Focus

    /// Whether keys typed in the window are for the Chat View: its list or its input has Focus.
    var hasKeyFocus: Bool {
        guard let keyView, let window = keyView.window else { return false }
        // A row's text view, where the user selected text, is inside the list.
        return window.firstResponder === keyView || (window.firstResponder as? NSView)?.isDescendant(of: keyView) == true
            || inputView.map { window.firstResponder === $0 } == true
    }

    /// A key that types text, typed on the list: the input takes Focus and the key. ↩ only moves Focus, so it never sends
    /// the text that the input holds.
    func typeIntoInput(_ event: NSEvent) {
        guard let inputView, let window = inputView.window, window.makeFirstResponder(inputView) else { return }
        if event.characters != "\r" { inputView.keyDown(with: event) }
    }

    /// ⎋ in the input: Focus goes back to the list, whose keys scroll it.
    func leaveInput() {
        guard let keyView, let window = keyView.window else { return }
        window.makeFirstResponder(keyView)
    }

    /// Focus once the list is on screen, as a Chat View that has just appeared has none yet.
    func takeFocus() {
        wantsFocus = true
        DispatchQueue.main.async { [weak self] in self?.focusKeyView() }
    }

    func keyViewDidAppear() {
        if wantsFocus { focusKeyView() }
    }

    private func focusKeyView() {
        guard let keyView, let window = keyView.window else { return }
        wantsFocus = false
        if window.firstResponder !== keyView { window.makeFirstResponder(keyView) }
    }
}
