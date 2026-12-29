import AppKit
import MuxifyCore
import Observation

/// A shown Environment's Host state (ADR 0141): what its link last said. Its cards and the header's status button show
/// it while more than one Environment is shown.
enum HostState: Equatable {
    /// The first read, or a read after Try now. `isSlow` after 0.5 s of it: only then the header shows a spinner, so a
    /// quick connect shows nothing.
    case connecting(isSlow: Bool)
    case live
    /// Its last read failed.
    case unreachable
    case reconnecting
    case refused(DisconnectCause)

    /// No Host Server can run there: it has no cards.
    case sessionsOnly(HostServerUnavailable)

    enum Repair: String {
        case signIn = "Sign in with SSH"
        case config = "Open Config"
    }

    var repair: Repair? {
        guard case .refused(let cause) = self else { return nil }
        return cause.kind == .authentication || cause.kind == .hostKey ? .signIn : .config
    }

    var isLive: Bool { self == .live }
    /// Whether the state shows ⚠: a Host that answers no read, or runs no Host Server.
    var isWarning: Bool {
        switch self {
        case .unreachable, .sessionsOnly, .refused: true
        case .connecting, .reconnecting, .live: false
        }
    }

    /// The state's words in the header button's menu.
    func words(of name: String) -> String {
        switch self {
        case .connecting: "Connecting…"
        case .live: "Live"
        case .reconnecting: "Reconnecting to \(name)"
        case .refused(let cause): "Cannot connect to \(name). \(cause.detail)"
        case .unreachable: "Could not reach \(name)"
        case .sessionsOnly(let reason): "Topics are unavailable: \(reason.reason)"
        }
    }

    /// What VoiceOver reads after a card's Environment while it is not live.
    var spoken: String {
        switch self {
        case .connecting: ", connecting"
        case .live: ""
        case .reconnecting: ", reconnecting"
        case .refused(let cause): ", \(cause.detail)"
        case .unreachable: ", unreachable"
        case .sessionsOnly: ", Topics unavailable"
        }
    }
}

/// A shown Environment other than the one of the App Window's Location, whose cards the one Board lists (ADR 0141). It
/// holds that Environment's link, keeps what the link's `environment` events last said, and its Host state. After the
/// App Window visited it, it also keeps the Terminal that attached through the link, for the next visit (ADR 0142).
@MainActor @Observable
final class ShownEnvironment {
    /// Nil for Local.
    let environment: RemoteEnvironment?
    @ObservationIgnored let link: EnvironmentLink
    /// The App Window's attachment to this Environment, live or with its Client ended: nil until the App Window visits
    /// it. The link carries its Client marker.
    @ObservationIgnored let terminal: (any Terminal)?
    private(set) var contents = TopicContents(records: []) {
        didSet {
            onContentsChange?()
            endTopicWaits()
        }
    }
    /// What the Environment serves, as `link.features` last was.
    private(set) var features: EnvironmentFeatures
    /// Where the machine's home folder is, once a read said it.
    private(set) var homeDirectory = NSHomeDirectory()
    /// Called after the contents change, for the store's wait on a Choose Unbenched (ADR 0141).
    @ObservationIgnored var onContentsChange: (() -> Void)?
    /// The Windows of the last read, each with no Session activity: that is in `sessionActivity`.
    private(set) var windows: [TmuxWindow] = []
    /// Apart from `windows`, so that typing in one of its Sessions builds no Board.
    private(set) var sessionActivity = SessionActivity()
    /// `windows` with the activity of their Sessions, for what puts them in order by activity.
    var windowsWithActivity: [TmuxWindow] { windows.withActivity(sessionActivity) }
    private(set) var agents: [Agent] = []
    /// When the user last looked at its Topics, Sessions and Session Paths, as of the last palette that opened.
    private(set) var visits = VisitLog()
    private(set) var state = HostState.connecting(isSlow: false)
    /// The Host's own Config, nil for Local and for a Host with none.
    private var hostConfig: LoadedConfig?
    /// Where the Host's Config is, or would be, once the Host said it.
    private(set) var configPath: String?
    /// Whether the Host has a Config of its own.
    var hasConfig: Bool { hostConfig != nil }
    /// Local's Config is known at once; a Host's when its link sends it.
    private var knowsConfig: Bool
    /// The local Config with the folders of this machine's Config (ADR 0142).
    var config: Config { hostConfig.map { configStore.config.withFolders(of: $0.config) } ?? configStore.config }
    /// The SessionPaths of the last look, a saved one until this machine's own look ends.
    private(set) var sessionPaths: [SessionPath] = []
    private(set) var sessionPathParents: [SessionPathParent] = []
    var isReadingFolders: Bool { !knowsConfig || look != nil }
    private var look: Look?
    @ObservationIgnored private var looksAgain = false
    /// What `sessionPaths` were found for.
    @ObservationIgnored private var foundFor: Look?
    @ObservationIgnored private var topicWaits: [UUID: (topic: String, go: CheckedContinuation<Void, Never>)] = [:]
    @ObservationIgnored private let configStore: ConfigStore
    @ObservationIgnored private let scheduler: any Scheduler
    @ObservationIgnored private var subscription: EnvironmentSubscription?
    @ObservationIgnored private var isReading = false
    @ObservationIgnored private var readsAgain = false
    /// When the last read it showed started: a read of the link's that started before it shows less, and it drops that.
    @ObservationIgnored private var lastReadStart: ContinuousClock.Instant?
    @ObservationIgnored private var slow: Scheduled?
    @ObservationIgnored private var watch = LinkWatch()
    @ObservationIgnored private var retry: Scheduled?
    @ObservationIgnored private var wakeCheck: Scheduled?
    @ObservationIgnored private var probe: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var stopped = false
    /// Why no Host Server runs, until Try now starts it again.
    @ObservationIgnored private(set) var unavailable: HostServerUnavailable?
    /// When the Host Server stopped in the last 60 s: the 3rd stop leaves the Environment Sessions-only (ADR 0088).
    @ObservationIgnored private var serverStops: [Date] = []

    /// `terminal` and `unavailable` come from the App Window's own Environment as the Location leaves it: its
    /// attachment, and why its Host Server could not run.
    init(environment: RemoteEnvironment?, link: EnvironmentLink, scheduler: any Scheduler, configStore: ConfigStore, terminal: (any Terminal)? = nil,
         unavailable: HostServerUnavailable? = nil) {
        self.environment = environment
        self.link = link
        self.scheduler = scheduler
        self.configStore = configStore
        features = link.features
        knowsConfig = environment == nil
        self.terminal = terminal
        self.unavailable = unavailable
    }

    func takeVisits(_ times: [VisitKey: Date]) {
        let log = VisitLog(times: times)
        if log != visits { visits = log }
    }

    var name: String { environment?.name ?? CardEnvironment.localName }

    /// It has not listed its Sessions since it was shown or visited.
    var awaitsSessions: Bool {
        guard case .connecting = state else { return false }
        return windows.isEmpty
    }

    /// The attachment, while its Client still runs.
    var liveTerminal: (any Terminal)? { terminal.flatMap { $0.processExited ? nil : $0 } }

    /// Starts reading the link. A link that the App Window used already is connected, and does not connect again.
    func start(connecting connects: Bool = true) {
        stopped = false
        connecting()
        if environment != nil {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake),
                                                             name: NSWorkspace.didWakeNotification, object: nil)
        }
        if connects {
            do {
                try link.connect()
                link.openForListing()
            } catch { unreached(error) }
        }
        subscription = link.subscribe { [weak self] event in self?.receive(event) }
        if environment == nil {
            // A request to a shown Local carries the SessionPaths of the local Config, which a look finds.
            if connects { refreshSessionPaths() } else { showSavedSessionPaths() }
        }
        read()
    }

    func stop() {
        stopped = true
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        cancelCheck()
        retry?.cancel()
        subscription?.cancel()
        subscription = nil
        slow?.cancel()
    }

    // MARK: Session Paths

    /// What a look for SessionPaths depends on.
    private struct Look: Equatable {
        let roots: [SessionPathRoot]
        let aliases: [String: String]

        init(_ config: Config) {
            roots = config.sessionRoots
            aliases = config.sessionAliases
        }

        var arguments: [String] { SessionPathDiscovery.arguments(for: roots) }
        func paths(in output: String) -> [SessionPath] { SessionPathDiscovery.sessionPaths(in: output, roots: roots, aliases: aliases) }
        func parents(in output: String) -> [SessionPathParent] { SessionPathDiscovery.parents(in: output, roots: roots) }
    }

    private var savedLook: SessionPathCache { SessionPathCache(file: MuxifyPaths().sessionPathCache(remote: environment?.name)) }

    /// Shows the last saved look of the Config's `sessions.paths`, when the list is of another Config.
    private func showSavedSessionPaths() {
        let wanted = Look(config)
        guard foundFor != wanted else { return }
        let output = wanted.roots.isEmpty ? nil : savedLook.output(for: wanted.arguments)
        show(output.map(wanted.paths) ?? [], output.map(wanted.parents) ?? [], of: output == nil && !wanted.roots.isEmpty ? nil : wanted)
    }

    private func show(_ paths: [SessionPath], _ parents: [SessionPathParent], of look: Look?) {
        foundFor = look
        if sessionPaths != paths { sessionPaths = paths }
        if sessionPathParents != parents { sessionPathParents = parents }
        if environment == nil, look != nil { configStore.updateSessionPaths(paths, foundFor: configStore.config) }
    }

    /// Looks for the SessionPaths on the machine through the link, with no visit, and saves what it finds. The asks that
    /// come during a look share one look after it.
    func refreshSessionPaths() {
        guard knowsConfig, !stopped else { return }
        showSavedSessionPaths()
        let wanted = Look(config)
        guard !wanted.roots.isEmpty else { return }
        guard look == nil else { looksAgain = true; return }
        look = wanted
        let link = self.link, cache = savedLook
        Task { [weak self] in
            let output = try? await link.sessionPathOutput(roots: wanted.roots, arguments: wanted.arguments)
            let found = await Task.detached(priority: .userInitiated) { () -> ([SessionPath], [SessionPathParent])? in
                guard let output else { return nil }
                cache.save(output, for: wanted.arguments)
                return (wanted.paths(in: output), wanted.parents(in: output))
            }.value
            guard let self else { return }
            self.look = nil
            if let found, Look(self.config) == wanted { self.show(found.0, found.1, of: wanted) }
            if self.looksAgain {
                self.looksAgain = false
                self.refreshSessionPaths()
            }
        }
    }

    /// The Host's Config names its SessionPaths. A look runs at once only when no saved one shows: a palette step that
    /// lists them asks for one.
    private func apply(_ file: HostConfig) {
        configPath = file.path
        if let environment, let result = file.load(host: environment.host) {
            var loaded = hostConfig ?? LoadedConfig()
            loaded.update(with: result)
            if hostConfig != loaded { hostConfig = loaded }
        } else if hostConfig != nil {
            hostConfig = nil
        }
        knowsConfig = true
        showSavedSessionPaths()
        if foundFor == nil { refreshSessionPaths() }
    }

    // MARK: A new Topic

    /// Returns once the records hold the Topic, which the Host sends apart from its answer to the request that made it,
    /// or after 2 s.
    func lists(topic id: String) async {
        await link.topicsReloaded()
        guard !contents.records.contains(where: { $0.id == id }) else { return }
        let wait = UUID()
        let limit = scheduler.after(.seconds(2)) { [weak self] in self?.topicWaits.removeValue(forKey: wait)?.go.resume() }
        await withCheckedContinuation { topicWaits[wait] = (id, $0) }
        limit.cancel()
    }

    private func endTopicWaits() {
        for (wait, waiting) in topicWaits where contents.records.contains(where: { $0.id == waiting.topic }) {
            topicWaits.removeValue(forKey: wait)?.go.resume()
        }
    }

    // MARK: The link

    /// Reads the Environment again, and starts its Host Server again when none ran.
    func tryAgain() {
        guard !state.isLive, subscription != nil else { return }
        if watch.state != .up {
            recover(.tryNow)
            return
        }
        if unavailable != nil {
            unavailable = nil
            serverStops = []
            link.restartServer()
        }
        if terminal == nil { link.openForListing() }
        connecting()
        read()
    }

    private func connecting() {
        state = .connecting(isSlow: false)
        slow?.cancel()
        slow = scheduler.after(.milliseconds(500)) { [weak self] in
            guard let self, case .connecting = self.state else { return }
            self.state = .connecting(isSlow: true)
        }
    }

    /// A read or the Host Server answered.
    private func reached() {
        if watch.state != .up { recover(.opened) }
        slow?.cancel()
        let reached = unavailable.map(HostState.sessionsOnly) ?? .live
        if state != reached { state = reached }
    }

    private func receive(_ event: EnvironmentEvent) {
        guard !stopped else { return }
        if features != link.features { features = link.features }
        switch event {
        case .topics(let contents):
            guard link.features.contains(.topics) else { return }
            if unavailable == nil, self.contents != contents { self.contents = contents }
            reached()
        case .snapshot(let snapshot):
            apply(snapshot)
        case .changed(let read?) where !isReading:
            // The link's read that found the change: no read of its own.
            guard read.startedAfter(lastReadStart) else { return }
            lastReadStart = read.started
            apply(read.snapshot)
        case .changed, .featuresChanged:
            read()
        case .unreachable(let error):
            generation += 1
            cancelCheck()
            unreached(error)
        case .serverStopped(let lastLine):
            let time = scheduler.now
            serverStops = serverStops.filter { time.timeIntervalSince($0) < 60 } + [time]
            if serverStops.count >= 3 { fallBack(.stoppedRepeatedly(lastLine)) } else { link.restartServer() }
        case .serverUnavailable(let reason):
            fallBack(reason)
        case .config(.host(let file)):
            apply(file)
        case .config(.local), .focusChanged, .windowTaken:
            break
        }
    }

    private func unreached(_ error: Error) {
        guard error as? TmuxError != .notReady else { return }
        if case .refused = watch.state { return }
        guard environment != nil, case TmuxError.failed(_, let message) = error else {
            slow?.cancel()
            state = .unreachable
            return
        }
        let cause = message == "the SSH connection ended" ? DisconnectCause(.transportLost) : TmuxPaneSource.cause(message)
        if cause.kind == .sessionEnded || cause.kind == .userClosed {
            recover(.opened)
            slow?.cancel()
            state = .unreachable
            return
        }
        recover(.closed(cause))
    }

    func userActed() {
        if case .suspect = watch.state { recover(.userActed) }
    }

    private func recover(_ event: LinkWatch.Event, due: Duration? = nil) {
        let now = Duration.seconds(scheduler.now.timeIntervalSinceReferenceDate)
        let time = max(now, due ?? now)
        retry?.cancel()
        let actions = watch.handle(event, at: time, luck: Double.random(in: 0...1))
        var connect = false
        for action in actions {
            switch action {
            case .shows(.suspect):
                slow?.cancel()
                if !state.isLive { state = .connecting(isSlow: false) }
            case .shows(.down): state = .reconnecting
            case .shows(.refused(let cause)):
                slow?.cancel()
                state = .refused(cause)
            case .shows(.up): break
            case .wake(let at):
                retry = scheduler.after(at - time) { [weak self] in self?.recover(.wake, due: at) }
            case .connect: connect = true
            }
        }
        if connect {
            link.openForListing()
            if !link.publishesChanges { read() }
        }
    }

    @objc func didWake() {
        guard environment != nil, subscription != nil, unavailable == nil else { return }
        guard case .up = watch.state else {
            if case .refused = watch.state { return }
            return recover(.tryNow)
        }
        guard wakeCheck == nil else { return }
        wakeCheck = scheduler.after(LinkWatch.askAfter) { [weak self] in
            guard let self else { return }
            cancelCheck()
            generation += 1
            link.discardListing()
            recover(.closed(DisconnectCause(.transportLost)))
        }
        probe = Task { [weak self, link] in
            do { try await link.checkListing() }
            catch {
                guard !Task.isCancelled, let self else { return }
                self.cancelCheck()
                self.unreached(error)
                return
            }
            if !Task.isCancelled { self?.cancelCheck() }
        }
    }

    private func cancelCheck() {
        wakeCheck?.cancel()
        wakeCheck = nil
        probe?.cancel()
        probe = nil
    }

    /// Sessions only: the Environment's cards go until Try now.
    private func fallBack(_ reason: HostServerUnavailable) {
        Diagnostics.report("Host Server: \(name): Sessions only: \(reason.reason)")
        unavailable = reason
        contents = TopicContents(records: [])
        reached()
    }

    /// Reads the Environment's Sessions again, one read at a time.
    private func read() {
        guard !isReading else { readsAgain = true; return }
        isReading = true
        let link = self.link, generation = generation
        Task { [weak self] in
            let result: Result<TmuxSnapshot, Error>
            let started = ContinuousClock.now
            do { result = .success(try await link.snapshot(updating: nil)) } catch { result = .failure(error) }
            guard let self, self.subscription != nil else { return }
            self.isReading = false
            defer {
                if self.readsAgain {
                    self.readsAgain = false
                    self.read()
                }
            }
            guard generation == self.generation else { return }
            switch result {
            case .success(let snapshot):
                self.lastReadStart = started
                self.apply(snapshot)
            case .failure(let error): self.unreached(error)
            }
        }
    }

    private func apply(_ snapshot: TmuxSnapshot) {
        reached()
        let read = snapshot.windows.splitActivity
        if windows != read.windows { windows = read.windows }
        if sessionActivity != read.activity { sessionActivity = read.activity }
        let agents = Agent.list(panes: snapshot.panes, windows: snapshot.windows, ordered: false)
        if self.agents != agents { self.agents = agents }
        if let home = snapshot.homeDirectory, homeDirectory != home { homeDirectory = home }
    }
}
