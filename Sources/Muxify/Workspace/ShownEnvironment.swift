import Foundation
import MuxifyCore
import Observation

/// A shown Environment's Host state (ADR 0141): what its link last said. Its cards and the header's status button show
/// it while more than one Environment is shown.
enum HostState: Equatable {
    /// The first read, or a read after Try Again. `isSlow` after 0.5 s of it: only then the header shows a spinner, so a
    /// quick connect shows nothing.
    case connecting(isSlow: Bool)
    case live
    /// Its last read failed.
    case unreachable
    /// No Host Server can run there: it has no cards.
    case sessionsOnly(HostServerUnavailable)

    var isLive: Bool { self == .live }
    /// Whether the state shows ⚠: a Host that answers no read, or runs no Host Server.
    var isWarning: Bool {
        switch self {
        case .unreachable, .sessionsOnly: true
        case .connecting, .live: false
        }
    }

    /// The state's words in the header button's menu.
    func words(of name: String) -> String {
        switch self {
        case .connecting: "Connecting…"
        case .live: "Live"
        case .unreachable: "Could not reach \(name)"
        case .sessionsOnly(let reason): "Topics are unavailable: \(reason.reason)"
        }
    }

    /// What VoiceOver reads after a card's Environment while it is not live.
    var spoken: String {
        switch self {
        case .connecting: ", connecting"
        case .live: ""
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
        didSet { onContentsChange?() }
    }
    /// Called after the contents change, for the store's wait on a Choose Unbenched (ADR 0141).
    @ObservationIgnored var onContentsChange: (() -> Void)?
    /// The Windows of the last read, each with no Session activity: that is in `sessionActivity`.
    private(set) var windows: [TmuxWindow] = []
    /// Apart from `windows`, so that typing in one of its Sessions builds no Board.
    private(set) var sessionActivity = SessionActivity()
    /// `windows` with the activity of their Sessions, for what puts them in order by activity.
    var windowsWithActivity: [TmuxWindow] { windows.withActivity(sessionActivity) }
    private(set) var agents: [Agent] = []
    private(set) var state = HostState.connecting(isSlow: false)
    @ObservationIgnored private let scheduler: any Scheduler
    @ObservationIgnored private var subscription: EnvironmentSubscription?
    @ObservationIgnored private var isReading = false
    @ObservationIgnored private var readsAgain = false
    /// When the last read it showed started: a read of the link's that started before it shows less, and it drops that.
    @ObservationIgnored private var lastReadStart: ContinuousClock.Instant?
    @ObservationIgnored private var slow: Scheduled?
    /// Why no Host Server runs, until Try Again starts it again.
    @ObservationIgnored private(set) var unavailable: HostServerUnavailable?
    /// When the Host Server stopped in the last 60 s: the 3rd stop leaves the Environment Sessions-only (ADR 0088).
    @ObservationIgnored private var serverStops: [Date] = []

    /// `terminal` and `unavailable` come from the App Window's own Environment as the Location leaves it: its
    /// attachment, and why its Host Server could not run.
    init(environment: RemoteEnvironment?, link: EnvironmentLink, scheduler: any Scheduler, terminal: (any Terminal)? = nil,
         unavailable: HostServerUnavailable? = nil) {
        self.environment = environment
        self.link = link
        self.scheduler = scheduler
        self.terminal = terminal
        self.unavailable = unavailable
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
        connecting()
        if connects {
            do {
                try link.connect()
                link.openForListing()
            } catch { unreached(error) }
        }
        subscription = link.subscribe { [weak self] event in self?.receive(event) }
        read()
    }

    func stop() {
        subscription?.cancel()
        subscription = nil
        slow?.cancel()
    }

    /// Reads the Environment again, and starts its Host Server again when none ran.
    func tryAgain() {
        guard !state.isLive, subscription != nil else { return }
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
        slow?.cancel()
        let reached = unavailable.map(HostState.sessionsOnly) ?? .live
        if state != reached { state = reached }
    }

    private func receive(_ event: EnvironmentEvent) {
        switch event {
        case .topics(let contents):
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
            unreached(error)
        case .serverStopped(let lastLine):
            let time = scheduler.now
            serverStops = serverStops.filter { time.timeIntervalSince($0) < 60 } + [time]
            if serverStops.count >= 3 { fallBack(.stoppedRepeatedly(lastLine)) } else { link.restartServer() }
        case .serverUnavailable(let reason):
            fallBack(reason)
        case .config, .focusChanged, .windowTaken:
            break
        }
    }

    /// A read failed. One that found the link not ready yet leaves the state as it is, as the App Window's own does.
    private func unreached(_ error: Error) {
        guard error as? TmuxError != .notReady else { return }
        slow?.cancel()
        if state != .unreachable { state = .unreachable }
    }

    /// Sessions only: the Environment's cards go until Try Again.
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
        let link = self.link
        Task { [weak self] in
            let result: Result<TmuxSnapshot, Error>
            let started = ContinuousClock.now
            do { result = .success(try await link.snapshot(updating: nil)) } catch { result = .failure(error) }
            guard let self, self.subscription != nil else { return }
            self.isReading = false
            switch result {
            case .success(let snapshot):
                self.lastReadStart = started
                self.apply(snapshot)
            case .failure(let error): self.unreached(error)
            }
            if self.readsAgain {
                self.readsAgain = false
                self.read()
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
    }
}
