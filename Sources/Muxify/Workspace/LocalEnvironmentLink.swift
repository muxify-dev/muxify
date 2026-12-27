import Foundation
import os
import MuxifyCore

/// The link to this Mac: the local tmux server through `TmuxConnection`, the local `EnvironmentService`, and the Git
/// View's reads, run in-process by MuxifyCore's `GitReader`. It serves every feature. The `EnvironmentPublisher` hears the server and the
/// Topic records, in-process, as the Host Server does on a Host: when a read of the publisher finds that a Session or
/// the server changed, the store takes that read's snapshot as its own read, so one change costs one read of the
/// server. The store takes the records from the Topic events. Nothing polls.
@MainActor
final class LocalEnvironmentLink: TmuxConnectionLink, EnvironmentLink {
    let isOnThisMac = true
    let features = EnvironmentFeatures.all
    let publishesChanges = true
    private let publisher: EnvironmentPublisher
    private let server: TmuxServer
    /// What the publisher's events left.
    private var state = EnvironmentState()
    private let lastCommandLines = OSAllocatedUnfairLock(initialState: PaneCommandLines())
    /// The Chat View's Entries, read from this Mac's Transcripts in process, as a Host Server reads them (ADR 0111).
    /// It is this Mac's watcher of Approvals (ADR 0112).
    private let conversations = ConversationFeed(
        roots: TranscriptRoots(environment: ProcessInfo.processInfo.environment, home: FileManager.default.homeDirectoryForCurrentUser),
        approvals: ApprovalFolders(), ledger: MuxifyPaths(), log: { Diagnostics.report($0) })

    /// The first read of the records is now, so a subscriber starts with them and not with an empty list. `server` is
    /// the app's tmux server; a test gives a throwaway one, and may give `wholeReadTicks` as `EnvironmentPublisher` takes it.
    init(topics: TopicStore = TopicStore(paths: MuxifyPaths()), server: TmuxServer = .app,
         wholeReadTicks: Int = EnvironmentPublisher.ticksPerWholeRead) {
        self.server = server
        // The App Window's Client marker: the publisher's Listener follows the Client that it names.
        let marker = ClientMarker.option(nonce: UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())
        let publisher = EnvironmentPublisher(server: server, topics: topics, delivery: .main,
                                             startControlClient: ControlClient.start, clientMarker: marker,
                                             wholeReadTicks: wholeReadTicks, report: Diagnostics.report)
        self.publisher = publisher
        // A switch runs on the Listener after its Colour Report, so a program that tmux tells of the new colour scheme
        // at the switch gets these colours.
        super.init { TmuxConnection(server: server, clientMarker: marker, switchOnListener: publisher.switchClient) }
        do {
            state.apply(state.changes(to: try topics.read(), all: true))
        } catch {
            Diagnostics.report("topics: \(error)")
        }
    }

    let tabWrites: TabWrites? = .edits

    func editTabs(_ batch: TabReplica.Batch) async -> TabEditAnswer { await putEdits(batch) }

    override func connect() throws {
        try super.connect()
        startListening()
    }

    /// The Config is the app-wide `ConfigStore`'s, which the store reads as it changes.
    override func initialEvents() -> [EnvironmentEvent] {
        [.topics(state.keyedContents), .config(.local)]
    }

    var isListening: Bool { publisher.isRunning }

    func startListening() {
        // A read that failed shows as the store's own would.
        publisher.start(news: { [weak self] news in
            MainActor.assumeIsolated {
                switch news {
                // The publisher's read that follows tells what changed.
                case .heard: break
                case .answersAgain: self?.events.send(.changed(read: nil))
                case .readFailed(let error): self?.events.send(.unreachable(error))
                case .focusChanged(let window): self?.events.send(.focusChanged(window: window))
                case .taken(let window): self?.events.send(.windowTaken(window: window))
                }
            }
        }, { [weak self] changes, read in
            MainActor.assumeIsolated { self?.receive(changes, read: read) }
        })
    }

    func stopListening() {
        publisher.stop()
    }

    /// Topic events replace the records the store shows; a Session or server event comes with the publisher's read,
    /// stamped as a read of the store's own would be.
    private func receive(_ changes: [EnvironmentChange], read: EnvironmentPublisher.SessionsRead?) {
        let contents = state.keyedContents
        state.apply(changes)
        if state.keyedContents != contents { events.send(.topics(state.keyedContents)) }
        if changes.contains(where: { if case .session = $0 { true } else if case .server = $0 { true } else { false } }) {
            guard let connection, var read else { return events.send(.changed(read: nil)) }
            let snapshot = connection.stamped(read.snapshot)
            read.snapshot = snapshot
            lastCommandLines.withLock { $0 = snapshot.commandLines }
            conversations.update(snapshot)
            events.send(.changed(read: read))
        }
    }

    func sessionPathOutput(roots: [SessionPathRoot], arguments: [String]) async throws -> String? {
        await Task.detached(priority: .userInitiated) { SessionPathDiscovery.output(for: roots) }.value
    }

    func makeSessionPath(_ path: String, roots: [SessionPathRoot]) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            try NewSessionPath.make(path: path, roots: roots, aliases: [:], cache: nil).folder.path
        }.value
    }

    override func reloadTopics() {
        publisher.readTopics()
    }

    override func topicsReloaded() async {
        await publisher.topicsRead()
    }

    override func topicsCaughtUp() async {
        await publisher.caughtUp()
    }

    override func writeTopics<T>(_ body: @escaping (inout TopicTransaction) throws -> T) async throws -> T {
        try await publisher.write(body)
    }

    /// The service on the Local server, with the SessionPaths as git reported them last.
    func environmentService(sessionPaths: [SessionPath], topics: Config.Topics, notifications: Config.Notifications,
                            worktreesRoot: String?) -> EnvironmentService? {
        EnvironmentService(paths: publisher.topics.paths, server: ColourReportingTmux(server: server, publisher: publisher),
                           sessionPaths: sessionPaths, topics: topics,
                           notifications: notifications, worktreesRoot: worktreesRoot)
    }

    func reportColours(_ colours: TerminalColours?) {
        publisher.reportColours(colours)
    }

    func reportColours(toWindow window: String) {
        publisher.reportColours(toWindow: window)
    }

    var hidesStatusLineWhenAsked: Bool { true }

    func hideStatusLine(_ hides: Bool) {
        publisher.hideStatusLine(hides)
    }

    func git(_ read: GitRead) async throws -> GitAnswer {
        #if DEBUG
        // clock: a verify run's git_delay holds the read back in real time, as the TestDriver does (Debug only).
        if let delay = TestDriver.gitDelays[read.name] { try await Task.sleep(for: .seconds(delay)) }
        #endif
        return try await EnvironmentLinks.readGit(read)
    }

    func writeGit(_ write: GitWrite) async throws -> String {
        try await EnvironmentLinks.writeGit(write)
    }

    /// Opens a one-off socket for the command, whose path the bundled CLI's askpass helper gets.
    func runGitNetwork(_ network: GitNetwork, ask: @escaping GitAsk) async throws -> String {
        try await EnvironmentLinks.runGitNetwork(network, ask: ask)
    }

    /// ADR 0072's FSEvents watcher, with the HEAD read of each change.
    func watchRepository(_ path: String, _ onEvent: @escaping (RepositoryEvent) -> Void) -> EnvironmentSubscription {
        let watch = LocalRepositoryWatch(path: path, onEvent: onEvent)
        watch.start()
        return EnvironmentSubscription { watch.stop() }
    }

    func probeRepository(_ path: String) async -> RepositoryProbe? {
        await Task.detached(priority: .utility) { GitReader().probe(path) }.value
    }

    /// Each read of the server also tells the feed which Pane runs which conversation, and the publisher what the store
    /// read, so that the publisher tells the store of each change since this read.
    /// A read with no `ps`, such as a palette's, gets the Agent Starts of the last read that had one.
    override func snapshot(updating commandLines: PaneCommandLines?) async throws -> TmuxSnapshot {
        var snapshot = try await super.snapshot(updating: commandLines)
        if commandLines != nil {
            lastCommandLines.withLock { $0 = snapshot.commandLines }
        } else {
            lastCommandLines.withLock { $0 }.apply(to: &snapshot)
        }
        conversations.update(snapshot)
        publisher.subscriberRead(snapshot)
        return snapshot
    }

    /// A read with no `ps` gets the Agent Starts of the last read that had one, so the feed does not see a starting
    /// Agent vanish for one read.
    override func snapshotNow() throws -> TmuxSnapshot {
        var snapshot = try super.snapshotNow()
        lastCommandLines.withLock { $0 }.apply(to: &snapshot)
        conversations.update(snapshot)
        publisher.subscriberRead(snapshot)
        return snapshot
    }

    func watchConversation(_ target: ConversationTarget, after: Int?, have: String?, watch: Bool,
                           _ onItems: @escaping ([ConversationItem]) -> Void) -> EnvironmentSubscription {
        nonisolated(unsafe) let onItems = onItems
        let subscription = conversations.subscribe(target, after: after, have: have, approvals: true, watch: watch, turnSpans: true, starts: true,
                                                         subagents: true, tasks: true) { items in
            DispatchQueue.main.async { onItems(items) }
        }
        return EnvironmentSubscription { subscription.cancel() }
    }

    /// Reads the Transcript off the main thread (the feed does), from the tail that a subscription holds when one does.
    func conversationEntries(_ request: ConversationEntriesRequest) async throws -> ConversationEntries {
        switch request.selection {
        case .range(let from, let to): return try await conversations.range(of: request.conversation, from: from, to: to, turnSpans: true)
        case .whole(let index): return ConversationEntries(entries: [try await conversations.entry(of: request.conversation, at: index)])
        }
    }

    func say(_ say: ConversationSay) async throws -> Int? {
        try await conversations.say(conversation: say.conversation, text: say.text)
    }

    /// The answer goes to the hook's socket off the main thread.
    func answer(_ answer: ApprovalAnswer) async throws -> ApprovalAnswerResult {
        try await conversations.answer(answer)
    }

    override func didRetire() {
        super.didRetire()
        publisher.stop()
        conversations.stop()
    }
}
