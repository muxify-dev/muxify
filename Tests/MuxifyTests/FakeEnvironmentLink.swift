import AppKit
import XCTest
@testable import MuxifyCore

/// An `EnvironmentLink` for store tests. It makes no terminal, so a store that uses it never attaches one.
///
/// With `tmux`, a `FakeTmux`, it is a link to that server as `LocalEnvironmentLink` is one to a real server: a read
/// answers what the server lists, a view command changes it, and each change comes as the event that the real link
/// sends. With `topics`, a Topic store in a test's folder, a write of the records comes as their `topics` event. With
/// both, it runs the store's Environment requests in a real `EnvironmentService` on them, as `LocalEnvironmentLink` does.
/// `LinkContractTests` checks all three against the real links. Without them, the test sends the events itself, sets the
/// features and reads the commands that the store sent: its reads fail `notReady` and its writes of records fail
/// `unsupported`.
@MainActor
final class FakeEnvironmentLink: EnvironmentLink {
    let isOnThisMac: Bool
    var features: EnvironmentFeatures
    var awaitingHostServer = false
    let tmux: FakeTmux?
    let topics: TopicStore?
    /// The state a new subscriber gets first, in place of what the real link sends; nil sends what it sends.
    var initial: [EnvironmentEvent]?
    private(set) var isConnected = false
    /// Every tmux command the store sent, in order.
    private(set) var commands: [ViewCommand] = []
    /// Every subscriber, kept after it cancels, so `send` can deliver late as a retired link's transport might.
    private var subscribers: [(EnvironmentEvent) -> Void] = []
    private var listening = false
    private let lock = NSLock()
    nonisolated(unsafe) private var retired = false

    init(isOnThisMac: Bool = true, features: EnvironmentFeatures = .all, tmux: FakeTmux? = nil, topics: TopicStore? = nil) {
        self.isOnThisMac = isOnThisMac
        self.features = features
        self.tmux = tmux
        self.topics = topics
        contents = (try? topics?.read()) ?? TopicContents(records: [])
        tmux?.onNews = { [weak self] news in self?.heard(news) }
    }

    /// The link to this Mac's server, made as `LocalEnvironmentLink` is: it serves every feature, publishes its own
    /// changes and starts listening when it connects.
    static func local(tmux: FakeTmux? = nil, topics: TopicStore? = nil) -> FakeEnvironmentLink {
        let link = FakeEnvironmentLink(tmux: tmux ?? FakeTmux(), topics: topics)
        link.publishesChanges = true
        link.listensOnConnect = true
        return link
    }

    /// A Host's link before its Host Server answers, made as `HostEnvironmentLink` is: it serves nothing beyond the
    /// Sessions until `serve`.
    static func host(tmux: FakeTmux? = nil, topics: TopicStore? = nil) -> FakeEnvironmentLink {
        FakeEnvironmentLink(isOnThisMac: false, features: [], tmux: tmux ?? FakeTmux(), topics: topics)
    }

    /// The records as the link last sent them.
    private var contents: TopicContents
    private var listensOnConnect = false

    /// What the real link sends a new subscriber first: this Mac's records and Config; a Host's served records and
    /// Config; nothing without a model.
    private var firstEvents: [EnvironmentEvent] {
        guard tmux != nil || topics != nil else { return [] }
        if isOnThisMac { return [.topics(contents), .config(.local)] }
        guard let served else { return [] }
        return [.topics(contents)] + (served.config.map { [.config(.host($0))] } ?? [])
    }

    /// What the Listener heard comes as the event that `LocalEnvironmentLink` sends for it, after the command that
    /// made it has returned, as a notification of tmux comes after its command. A change comes as `changed` with a read
    /// made then, as the real link sends it with its publisher's read that found the change.
    private func heard(_ news: EnvironmentPublisher.News) {
        guard listening else { return }
        let event: EnvironmentEvent? = switch news {
        case .heard: nil
        case .answersAgain: .changed(read: nil)
        case .readFailed(let error): .unreachable(error)
        case .focusChanged(let window): .focusChanged(window: window)
        case .taken(let window): .windowTaken(window: window)
        }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.listening else { return }
                self.send(event ?? .changed(read: (try? self.snapshotNow()).map { .init(snapshot: $0, started: .now) }))
            }
        }
    }

    nonisolated var isRetired: Bool {
        lock.lock()
        defer { lock.unlock() }
        return retired
    }

    /// Sends `event` to every subscriber the link ever had.
    func send(_ event: EnvironmentEvent) {
        subscribers.forEach { $0(event) }
    }

    func connect() throws {
        isConnected = true
        if listensOnConnect { startListening() }
    }

    func subscribe(_ onEvent: @escaping (EnvironmentEvent) -> Void) -> EnvironmentSubscription {
        subscribers.append(onEvent)
        (initial ?? firstEvents).forEach(onEvent)
        return EnvironmentSubscription {}
    }

    /// Changes `tmux`, when the link has one, and answers what tmux prints. Before `connect` it fails `notReady`, as a
    /// link with no connection does.
    /// Runs before tmux gets a view command. It can wait, or throw in tmux's place.
    var interceptsView: ((ViewCommand) async throws -> Void)?

    func view(_ command: ViewCommand) async throws -> String {
        guard isConnected else { throw TmuxError.notReady }
        commands.append(command)
        try await interceptsView?(command)
        return try tmux?.run(command) ?? ""
    }

    /// This Mac's link takes edits; a Host's says what its server takes once one serves.
    lazy var tabWrites: TabWrites? = isOnThisMac ? .edits : nil
    /// Every batch of edits that the store sent, a second send too.
    private(set) var editBatches: [TabReplica.Batch] = []
    /// Answers in place of `tmux`.
    var editAnswer: ((TabReplica.Batch) async -> TabEditAnswer)?

    func editTabs(_ batch: TabReplica.Batch) async -> TabEditAnswer {
        guard isConnected, let tabWrites else { return .undelivered }
        guard tabWrites == .edits else { return .wholeList }
        editBatches.append(batch)
        if let editAnswer { return await editAnswer(batch) }
        guard let tmux else { return .undelivered }
        do { return .edited(try tmux.edit(batch.window.rawValue, batch.edits)) } catch { return .refused("\(error)") }
    }

    /// What `tmux` lists, its Windows stamped with the server's id as `TmuxConnection` stamps them. Without it, the read
    /// throws `notReady`, as a link that cannot read tmux yet.
    func snapshot(updating commandLines: PaneCommandLines?) async throws -> TmuxSnapshot {
        let snapshot = try snapshotNow()
        await afterRead?()
        return snapshot
    }
    /// Runs after a read has listed tmux and before the store gets the list, as the time a slow read takes.
    var afterRead: (() async -> Void)?

    func snapshotNow() throws -> TmuxSnapshot {
        guard let tmux, isConnected else { throw TmuxError.notReady }
        var snapshot = try tmux.snapshot()
        for index in snapshot.windows.indices where snapshot.windows[index].sourceID.isEmpty {
            snapshot.windows[index].sourceID = "fake:\(snapshot.serverID ?? "")"
        }
        return snapshot
    }
    /// What a look for SessionPaths answers, which may wait, as a slow look does; nil answers nil, as a link that cannot look.
    var sessionPathAnswer: (([SessionPathRoot]) async -> String?)?
    /// How many looks for SessionPaths the store asked for.
    private(set) var sessionPathLooks = 0

    func sessionPathOutput(roots: [SessionPathRoot], arguments: [String]) async throws -> String? {
        sessionPathLooks += 1
        return await sessionPathAnswer?(roots)
    }
    /// Makes the folder on this Mac's disk, as the local link does.
    func makeSessionPath(_ path: String, roots: [SessionPathRoot]) async throws -> String {
        try NewSessionPath.make(path: path, roots: roots, aliases: [:], cache: nil).folder.path
    }
    func pasteAttachments(_ attachments: TerminalAttachments, client: String) async throws -> String { throw TmuxError.notReady }

    /// With a tmux model, the command that `FakeTerminal` runs: tmux and the arguments of the attach, as the local link
    /// makes it, with `-L server` when the link names its server. Without one, no Terminal can start.
    func terminalCommand(_ arguments: [String], target: String?, picksLatestSession: Bool,
                         newSession: RemoteSSH.NewSession?, hidesStatusLine: Bool) throws -> String {
        guard tmux != nil else { throw TmuxError.notReady }
        return (["tmux"] + (server.map { ["-L", $0] } ?? []) + arguments).joined(separator: " ")
    }
    /// The name of the tmux server of a link to another Environment than the App Window's first (`AppHarness.environment`).
    var server: String?

    /// What a Terminal with native Panes draws from; nil for a link that has none.
    var panes: (any PaneSource)?
    func paneSource(scheduler: any Scheduler) -> (any PaneSource)? { panes }

    /// The App Window's Client marker, which the Listener follows to tell of the focus.
    func updateLocalClient(_ client: TmuxClient?) {
        tmux?.ownClientTTY = client.flatMap { $0.isControl ? nil : $0.tty }
    }

    var publishesChanges = false
    var isListening: Bool { listening }

    /// The Listener's first read of a server: the store reads it too.
    func startListening() {
        guard !listening else { return }
        listening = true
        tmux?.listening = true
        if tmux != nil { heard(.heard) }
    }

    func stopListening() {
        listening = false
        tmux?.listening = false
    }
    /// Set by a test of a link to a Host, whose Terminal's Client ends with its SSH connection.
    var attachmentEnd: AttachmentEnd?
    /// The server as the link reads it after a clean end.
    var closedSnapshot: TmuxSnapshot?
    func readClosedSnapshot(_ completion: @escaping @MainActor (TmuxSnapshot?) -> Void) { completion(closedSnapshot) }
    /// The exit status of the Terminal's Client, as the real link reads it after the Client exits: 0 after its Session
    /// ended, 1 after kill-server.
    var localClientExitStatus: Int?
    func installHostCLI(environmentName: String) {}
    /// How many times a shown Environment opened the link to list it.
    private(set) var listingOpens = 0
    func openForListing() { listingOpens += 1 }
    /// Every colours report the store sent, in order: nil when it writes none.
    private(set) var reportedColours: [TerminalColours?] = []
    func reportColours(_ colours: TerminalColours?) { reportedColours.append(colours) }
    /// Every Window whose Panes the store asked to write, in order.
    private(set) var reportedWindows: [String] = []
    func reportColours(toWindow window: String) { reportedWindows.append(window) }

    /// How many times the store asked for the Config again.
    private(set) var configReloads = 0

    /// A served Host Config comes again; this Mac's Config comes from the `ConfigStore`, so nothing comes.
    func reloadConfig() {
        configReloads += 1
        if let config = served?.config { send(.config(.host(config))) }
    }

    /// Reads `topics` again and sends what changed, as the publisher does.
    func reloadTopics() {
        guard let topics, let read = try? topics.read() else { return }
        sendTopics(read)
    }

    func topicsReloaded() async { reloadTopics() }
    func topicsCaughtUp() async {}

    private func sendTopics(_ read: TopicContents) {
        guard read != contents else { return }
        contents = read
        send(.topics(read))
    }

    /// True lets the store send its Environment requests here without a service, as a Host's link does. False, the
    /// default, makes the store send none, as a link with no service.
    var runsRequests = false
    /// Every Environment request the store sent, in order.
    private(set) var requests: [EnvironmentRequest] = []
    /// The service that each request with one ran in, in order: what the request carried of its Environment's folders.
    private(set) var services: [EnvironmentService] = []
    /// What each request answers when the link has no service.
    var requestAnswer: (EnvironmentRequest) -> EnvironmentResponse = { _ in .changed(TopicChange(topicID: nil)) }

    /// What every request fails with, in place of its run.
    var failsRequests: TopicFailure?

    /// Answers a request in place of its run, when it returns a response. A test waits in it to hold a request.
    var interceptsRequest: ((EnvironmentRequest) async -> EnvironmentResponse?)?

    /// Runs the request in the store's service when the link has one, on the main thread; else answers `requestAnswer`.
    func run(_ request: EnvironmentRequest, client: String?, local: EnvironmentService?) async -> EnvironmentResponse? {
        requests.append(request)
        if let response = await interceptsRequest?(request) { return response }
        if let failsRequests { return .failed(failsRequests) }
        if let local {
            services.append(local)
            return local.handle(request, client: client)
        }
        return requestAnswer(request)
    }

    /// The service on `tmux` and `topics`, as `LocalEnvironmentLink` makes one on its server; nil without both.
    func environmentService(sessionPaths: [SessionPath], topics config: Config.Topics, notifications: Config.Notifications,
                            worktreesRoot: String?) -> EnvironmentService? {
        guard let tmux, let topics else { return nil }
        return EnvironmentService(paths: topics.paths, server: FakeTmuxRunner(tmux: tmux), sessionPaths: sessionPaths, topics: config,
                                  notifications: notifications, worktreesRoot: worktreesRoot, processes: { [processes] _ in processes })
    }

    /// Command lines that tmux does not tell, by Pane: a script that runs under its shell's name.
    var commandLines: [String: String] = [:]

    /// What `ps` prints on the fake Host, in the columns of `PaneCommandLines.script`.
    private var processes: String {
        (tmux?.panes ?? []).enumerated().map { at, pane in
            "\(at + 100) \(at + 100) \(at + 100) \(pane.tty.dropFirst(5)) \(commandLines[pane.id] ?? pane.command)\n"
        }.joined()
    }

    /// What Settle offers for a Topic; nil asks the store's service, as the real link does.
    var settleAnswer: [TopicSettleSession]?

    func settleChoices(for target: EnvironmentTarget, local: EnvironmentService?) async -> Result<[TopicSettleSession], TopicFailure>? {
        settleAnswer.map { .success($0) } ?? local?.settleChoices(for: target)
    }

    /// What Forget offers for a Topic; nil asks the store's service, as the real link does.
    var forgetAnswer: (sessions: [TopicSettleSession], worktrees: [TopicForgetChoices.Worktree])?

    func forgetChoices(for target: EnvironmentTarget, local: EnvironmentService?)
        async -> Result<(sessions: [TopicSettleSession], worktrees: [TopicForgetChoices.Worktree]), TopicFailure>? {
        if let forgetAnswer { return .success(forgetAnswer) }
        return local?.forgetChoices(for: target).map { (sessions: $0.sessions, worktrees: $0.worktrees) }
    }

    /// Writes `topics` and sends the event of what the write left before it returns, as the publisher does.
    func writeTopics<T>(_ body: @escaping (inout TopicTransaction) throws -> T) async throws -> T {
        guard let topics else { throw EnvironmentLinkError.unsupported("Topics") }
        let result = Result { try topics.write(body) }
        reloadTopics()
        return try result.get()
    }

    /// Every set of Topics a visit marked read, in order. The default would write through `writeTopics`, which
    /// this link does not do.
    private(set) var topicsMarkedRead: [Set<String>] = []

    func markTopicsRead(_ ids: Set<String>) async throws {
        topicsMarkedRead.append(ids)
    }


    /// What `runGitNetwork` answers; nil throws `notReady`.
    var gitNetworkAnswer: ((GitNetwork, @escaping GitAsk) async throws -> String)?

    func runGitNetwork(_ network: GitNetwork, ask: @escaping GitAsk) async throws -> String {
        guard let gitNetworkAnswer else { throw TmuxError.notReady }
        return try await gitNetworkAnswer(network, ask)
    }

    /// What `git` answers, which may wait, as a slow read does; nil throws `unsupported`, as a link without `.git` does.
    var gitAnswer: ((GitRead) async throws -> GitAnswer)?
    /// Every read the store sent, in order.
    private(set) var gitReads: [GitRead] = []

    func git(_ read: GitRead) async throws -> GitAnswer {
        gitReads.append(read)
        guard let gitAnswer else { throw EnvironmentLinkError.unsupported("The Git View") }
        return try await gitAnswer(read)
    }

    /// What `writeGit` answers; nil throws `unsupported`, as a link without `.git` does.
    var gitWriteAnswer: ((GitWrite) throws -> String)?
    /// Every write the store sent.
    private(set) var gitWrites: [GitWrite] = []

    func writeGit(_ write: GitWrite) async throws -> String {
        gitWrites.append(write)
        guard let gitWriteAnswer else { throw EnvironmentLinkError.unsupported("The Git View") }
        return try gitWriteAnswer(write)
    }

    /// The folders of every `repository` subscription the store made.
    private(set) var watchedRepositories: [String] = []

    func watchRepository(_ path: String, _ onEvent: @escaping (RepositoryEvent) -> Void) -> EnvironmentSubscription {
        watchedRepositories.append(path)
        return EnvironmentSubscription {}
    }

    /// What `probeRepository` answers; nil answers nil, as a Host's link, which does not probe.
    var probeAnswer: ((String) -> RepositoryProbe?)?
    /// The folders of every probe the store asked for.
    private(set) var probedRepositories: [String] = []

    func probeRepository(_ path: String) async -> RepositoryProbe? {
        probedRepositories.append(path)
        return probeAnswer?(path)
    }

    /// The targets of every `conversation` subscription the store made, with the `after` and `have` it sent.
    private(set) var watchedConversations: [(target: ConversationTarget, after: Int?, have: String?, watch: Bool)] = []
    private var conversationHandlers: [([ConversationItem]) -> Void] = []
    /// How many `conversation` subscriptions were cancelled.
    private(set) var cancelledConversations = 0

    func watchConversation(_ target: ConversationTarget, after: Int?, have: String?, watch: Bool,
                           _ onItems: @escaping ([ConversationItem]) -> Void) -> EnvironmentSubscription {
        watchedConversations.append((target, after, have, watch))
        conversationHandlers.append(onItems)
        return EnvironmentSubscription { [weak self] in MainActor.assumeIsolated { self?.cancelledConversations += 1 } }
    }

    /// Sends `items` to the `conversation` subscription made `subscription`th, or to the latest, also after it was cancelled, as a
    /// late item of a transport would.
    func sendConversation(_ items: [ConversationItem], subscription: Int? = nil) {
        (subscription.map { conversationHandlers[$0] } ?? conversationHandlers.last)?(items)
    }

    /// Every `conversation_entries` the store asked for.
    private(set) var conversationRequests: [ConversationEntriesRequest] = []
    private var conversationAnswers: [CheckedContinuation<ConversationEntries, Error>] = []

    /// Waits for `answerConversationRequest`, as a request on a channel waits for the server's answer.
    func conversationEntries(_ request: ConversationEntriesRequest) async throws -> ConversationEntries {
        conversationRequests.append(request)
        return try await withCheckedThrowingContinuation { conversationAnswers.append($0) }
    }

    /// Answers the oldest `conversation_entries` that waits.
    func answerConversationRequest(_ result: Result<ConversationEntries, Error>) {
        guard !conversationAnswers.isEmpty else { return }
        conversationAnswers.removeFirst().resume(with: result)
    }

    /// Every `answer` the store sent.
    private(set) var approvalAnswers: [ApprovalAnswer] = []
    /// What each `answer` gets: the hook's result, or a failure of the channel.
    var approvalAnswerResult: Result<ApprovalAnswerResult, Error> = .success(.won)

    func answer(_ answer: ApprovalAnswer) async throws -> ApprovalAnswerResult {
        approvalAnswers.append(answer)
        return try approvalAnswerResult.get()
    }

    /// Every `say` the store sent, and what each gets.
    private(set) var says: [ConversationSay] = []
    var sayResult: Result<Int?, Error> = .success(nil)

    func say(_ say: ConversationSay) async throws -> Int? {
        says.append(say)
        return try sayResult.get()
    }

    /// The link a Host link hands over when its Host Server cannot run.
    var fallback: FakeEnvironmentLink?
    /// How many times the store started the Host Server again.
    private(set) var restarts = 0

    /// What the Host Server that serves now declared, and the Host's Config it pushed; nil while none serves.
    private var served: (features: EnvironmentFeatures, config: HostConfig?)?

    /// The Host Server answered and sent its first state, as `HostEnvironmentLink` tells the store: the features, the
    /// records and a change to read, then the Host's Config as its own subscription pushes it.
    func serve(features: EnvironmentFeatures = [.topics, .git, .worktrees, .benchLine, .conversation, .approvals, .gitParts, .topicWindows, .newFolder, .closePane, .placeAfter],
               config: HostConfig? = nil) {
        served = (features, config)
        self.features = features
        setServing(true)
        contents = (try? topics?.read()) ?? TopicContents(records: [])
        send(.featuresChanged)
        send(.topics(contents))
        send(.changed(read: nil))
        if let config { send(.config(.host(config))) }
    }

    /// The Host Server that served stopped while the master lives: the store goes back to the Sessions, then hears the
    /// server's last stderr line.
    func stopServer(lastLine: String) {
        if served != nil {
            served = nil
            features = []
            setServing(false)
            contents = TopicContents(records: [])
            send(.featuresChanged)
            send(.topics(contents))
            send(.changed(read: nil))
        }
        send(.serverStopped(lastLine: lastLine))
    }

    /// A serving Host Server publishes its changes, runs the requests and remembers the Topics' Sessions itself.
    private func setServing(_ serving: Bool) {
        publishesChanges = serving
        runsRequests = serving
        remembersTopics = serving
        tabWrites = serving ? .edits : nil
    }

    /// Whether the Environment's server writes the Topics' remembered Sessions itself, as a serving Host Server does.
    var remembersTopics = false

    /// No Host Server can run on this attachment.
    func serverCannotRun(_ reason: HostServerUnavailable) {
        send(.serverUnavailable(reason))
    }

    func restartServer() { restarts += 1 }
    func sessionsOnlyLink() -> EnvironmentLink? { fallback }

    /// The edits that the store had no answer for when it retired the link.
    nonisolated(unsafe) private(set) var flushedEdits: [TabReplica.Batch] = []

    nonisolated func retire(flushing commands: [ViewCommand], edits: [TabReplica.Batch]) {
        lock.lock()
        retired = true
        flushedEdits = edits
        lock.unlock()
    }

    nonisolated func cleanup() {}
}

/// `FakeTmux` as a request's service runs tmux: each command goes to the fake on the main thread. A service that a
/// detached task runs, such as a confirm step's read, waits there for the main thread.
private final class FakeTmuxRunner: TmuxRunning, @unchecked Sendable {
    private weak var tmux: FakeTmux?

    @MainActor init(tmux: FakeTmux) { self.tmux = tmux }

    func run(_ arguments: [String]) throws -> String {
        try onMain { tmux in try tmux.run(arguments) }
    }

    func snapshot() throws -> TmuxSnapshot {
        try onMain { tmux in try tmux.snapshot() }
    }

    private func onMain<T>(_ body: @MainActor (FakeTmux) throws -> T) throws -> T {
        if Thread.isMainThread { return try MainActor.assumeIsolated { try work(body) } }
        return try withoutActuallyEscaping(body) { body in
            try DispatchQueue.main.sync { try MainActor.assumeIsolated { try work(body) } }
        }
    }

    @MainActor private func work<T>(_ body: @MainActor (FakeTmux) throws -> T) throws -> T {
        guard let tmux else { throw TmuxError.notReady }
        return try body(tmux)
    }
}

extension XCTestCase {
    /// A store on `link` that runs its requests there and has subscribed, so it shows what `link.initial` holds.
    /// Its Config, defaults and visits are this test's own; a test that makes a store again gives it the same `visits`.
    @MainActor
    /// The Config is written to `configPath`, a new file in the temporary folder unless the test names one.
    func store(on link: FakeEnvironmentLink, config: String = "", visits: VisitStore? = nil,
               scheduler: any Scheduler = SystemScheduler.shared, configPath: String? = nil) -> WorkspaceStore {
        let path = configPath
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("muxify-fake-link-\(UUID().uuidString).yaml").path
        try? config.write(toFile: path, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }
        // A read the store applies asks whether the app is active.
        _ = NSApplication.shared
        link.runsRequests = true
        let store = WorkspaceStore(configStore: ConfigStore(path: path), defaults: isolatedDefaults(), visitStore: visits ?? isolatedVisits(),
                                   scheduler: scheduler, links: AppWindowLinks { _ in link })
        store.startLinkForTesting()
        return store
    }
}
