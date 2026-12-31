import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// The producer of the `environment` subscription (ADR 0087): it reads a whole `TmuxSnapshot`
/// and the Topic records on this machine whenever something may have changed, compares them per key with what it sent
/// last, and sends only the keys that changed. Its first item holds every key. The Host Server runs it on a Host, and
/// the Local Environment's link runs it in the app.
///
/// What makes it read:
/// - the notifications of its Listener, its control Client, which hears every Session from the Session it sits in;
/// - one format subscription of the Listener that loops over every Session, Window and Pane (tmux 3.2), which tmux
///   checks each second and which sees the changes that have no notification: options, Agent Status, splits, a Pane's
///   program and folder;
/// - one read, a subscription check after the Sessions that the reads compare with last changed, by its own read or by
///   its in-process subscriber's read: the subscription does not tell of a change back to the state of tmux's last
///   check, such as an option unset and set again within one second;
/// - `PRAGMA data_version` every 0.25 s, for another connection's writes, and each write made through `write`;
/// - a whole read every 5 s.
///
/// The Host Server's publisher also reads its Mac's Client marker, so its `server` event names that Mac's own Client,
/// and writes the Sessions that each read gives the Topics onto their records, so the Mac writes no record itself.
/// Every publisher writes the live Board Sessions onto their rows, ends a Board Session whose Session ended on its
/// server, and imports the card that an older Muxify kept in tmux (`BoardSession.importLegacy`).
///
/// It also writes the Colour Reports of ADR 0098 through its Listener, while its App Window gives it colours, in the
/// app or, on a Host, through the Host Server's `colours` request: to every Pane of the target's Session right before
/// a switch that Muxify starts, which it runs on the Listener's own connection after the report; to every Pane of the
/// Terminal's Session when the Listener moves there, which covers a switch made inside tmux, once for each move; again
/// when it gets colours, as its App Window becomes key or Ghostty's colours change; again when another screen's control
/// Client, one without `ignore-size`, detaches; and before Muxify types into a Session that it made. It sends them and
/// returns at once: nothing waits for tmux's answer, so a switch never waits for one.
///
/// While its App Window's header shows the Session and its Windows, it hides tmux's status line in each Session that the
/// Terminal moves to, before a switch that Muxify starts there, and gives every Session it hid it in the status line
/// back when that ends (`TmuxStatusLine`, ADR 0099).
///
/// It does not decide whose screen changed the focus, which tmux does not say: it tells an in-process subscriber that
/// the focus changed in the Window that the Terminal shows, or that another screen took that Window, and writes a
/// Window's Panes when the subscriber asks (`reportColours(toWindow:)`). The subscriber decides: the App Window's store,
/// which on a Host hears these through the Host Server's `focus` subscription.
///
/// The Listener follows the Terminal: it sits in the Session that the Client of `clientMarker` shows and moves there
/// each time that Client does, as Muxify Mobile's control Client does. Before that Client attaches, it sits in the
/// Session that tmux picks. It never makes a Session, so the server exits with the last one, and the Listener with it;
/// it attaches again once a Session appears. The only tmux hooks it installs are `TmuxStatusLine`'s.
///
/// Every read runs on one serial queue, so writes and reads keep the order they were asked in. Events go out on the
/// delivery queue, in that order.
public final class EnvironmentPublisher: @unchecked Sendable {
    public let server: TmuxServer
    public let topics: TopicStore
    private let startControlClient: TmuxControlClientStart
    /// The `@muxify_client_<nonce>` option of the subscriber's own Client, or nil.
    private let clientMarker: String?
    /// The Config's Session order, when each read writes the Topics' remembered Sessions.
    private let rememberingOrder: SessionOrder?
    private let delivery: DispatchQueue
    private let report: (String) -> Void
    private let processes: @Sendable ([String], CommandRunner) -> String?
    private let queue = DispatchQueue(label: "dev.muxify.environment-publisher", qos: .userInitiated)
    private let commandLineQueue = DispatchQueue(label: "dev.muxify.environment-publisher.ps", qos: .userInitiated)
    private var home: String { topics.paths.home }

    // Only `queue` touches these.
    /// Gets each item, and the read of the Sessions that made it.
    private var handler: (([EnvironmentChange], SessionsRead?) -> Void)?
    private var sent = EnvironmentState()
    private var sentSessions = false
    private var sentTopics = false
    /// When the read after the last change of the Sessions is due, while one is.
    private var followUpDue: DispatchTime?
    private var timer: DispatchSourceTimer?
    private var ticks = 0
    private var client: TmuxControlClient?
    /// Tells the current control Client's exit from that of one it replaced.
    private var clientNumber = 0
    private var nextAttach = Date.distantPast
    /// The Session that the Listener sits in, as its `%session-changed` told; nil until it attached.
    private var listenerSession: String?
    /// The Session that the Listener was last asked to move to.
    private var requestedSession: String?
    /// The Session that the Client of `clientMarker` shows, while it is attached.
    private var terminalSession: String?
    /// The Session of the Terminal's last move, whose Panes got the colours for it.
    private var movedSession: String?
    /// The marked Client that the Listener attached after, in its Session.
    private var followedClient: ViewCommandExecutor.Client?
    /// Whether a read found the server running since `start`, so an earlier Muxify's `muxify-watch` is gone.
    private var leftoverGone = false
    /// `TopicStore.changeToken` at the last good read of the records.
    private var token: Int?
    private var commandLines = PaneCommandLines()
    /// The number of the `ps` that still runs after its read went on, which `commandLineAnswer` takes.
    private var slowCommandLineRead: Int?
    private var commandLineReads = 0
    /// The answer of a slow `ps`, with the snapshot that asked for it, for the next read.
    private var lateCommandLines: (snapshot: TmuxSnapshot, output: String?)?
    private var serverRunning = false
    private var readFailed = false
    private var codexPrefixes: [String] = []
    private var codexReports: [String]?
    /// `TmuxSnapshot.agentFiles` of the last read, and their fingerprints then.
    private var agentFiles: [String] = []
    private var agentFileStates: [String] = []
    /// The Transcripts of the last read whose end can change a Status (`CodexTurns`), with their fingerprints and ends.
    private var codexTurns: [String: (file: String, ends: CodexTurns.Ends)] = [:]
    private var ownClient: ViewCommandExecutor.Client?
    private var rememberedServerID: String?
    private var rememberedWindows: [TmuxWindow] = []
    /// The names of the control Clients without `ignore-size` at the last two reads: other screens, such as Muxify
    /// Mobile, whose detach leaves their Colour Reports on the Panes. Two, so a read between a detach and its
    /// notification does not forget the screen.
    private var screens: Set<String> = []
    private var earlierScreens: Set<String> = []
    /// The names of the control Clients with `ignore-size` at the last read: Listeners, such as another App Window's,
    /// whose move into the Terminal's Session takes no Window.
    private var listeners: Set<String> = []
    private let listener = ListenerCommands()

    private let lock = NSLock()
    // `lock` guards these.
    private var running = false
    private var readQueued = false
    private var news: ((News) -> Void)?
    /// Runs this start's `ps` and its reads of the server; `stop` cancels them.
    private var readRunner = CommandRunner()
    private var colours: TerminalColours?
    /// Whether the Terminal's Sessions have no tmux status line, because the App Window's header shows the Session.
    private var hidesStatusLine = false
    /// The Sessions whose Panes got the colours before the switches that Muxify started there, in order, until the
    /// Terminal moves: its move to one of them writes them no more.
    private var switchedSessions: [String] = []

    /// The tick of the `data_version` check, and how many ticks make the whole read and, without a control Client,
    /// the look for a server to attach to.
    static let tick: TimeInterval = 0.25
    public static let ticksPerWholeRead = 20
    static let ticksPerAttachCheck = 4
    private let wholeReadTicks: Int
    private let followUpDelay: TimeInterval
    static let notificationDelay: TimeInterval = 0.05
    /// How often tmux checks the format subscription, with a margin.
    public static let subscriptionCheck: TimeInterval = 1.1
    static let readTimeout: TimeInterval = 5
    /// How long a read waits for the command lines, which are fast, but `ps` can stall for seconds on a loaded machine.
    static let commandLineWait: TimeInterval = 0.5

    /// `startControlClient` starts the control Client; the app passes one on a pty. Events go to the handler on
    /// `delivery`. `clientMarker` names the server option of the subscriber's Client marker, whose Client the
    /// `server` event then carries. With `rememberingOrder`, each read writes the Sessions it gives each Topic onto the
    /// Topic's record (ADR 0080), as an App Window does for the Local Environment. `processes` gives the
    /// `PaneProcesses.rows` of terminals, on the runner that `stop` cancels. A test that counts the reads a change makes gives
    /// `wholeReadTicks` so many ticks that no whole read comes while it counts. A test of `stop` gives a `followUpDelay`
    /// that does not pass while it runs.
    public init(server: TmuxServer, topics: TopicStore, delivery: DispatchQueue,
                startControlClient: @escaping TmuxControlClientStart = PipeControlClient.start,
                clientMarker: String? = nil, rememberingOrder: SessionOrder? = nil,
                processes: @escaping @Sendable ([String], CommandRunner) -> String? = PaneProcesses.rows,
                wholeReadTicks: Int = EnvironmentPublisher.ticksPerWholeRead,
                followUpDelay: TimeInterval = EnvironmentPublisher.subscriptionCheck,
                report: @escaping (String) -> Void = { _ in }) {
        self.server = server
        self.wholeReadTicks = wholeReadTicks
        self.followUpDelay = followUpDelay
        self.topics = topics
        self.delivery = delivery
        self.startControlClient = startControlClient
        self.clientMarker = clientMarker
        self.rememberingOrder = rememberingOrder
        self.processes = processes
        self.report = report
    }

    /// Returns once no `ps` of this publisher runs, which `stop` ends. An owner that counts its processes or open files,
    /// such as a Host Server that exits, waits for it after `stop`.
    public func waitForCommandLines() {
        commandLineQueue.sync {}
    }

    deinit {
        timer?.cancel()
        client?.stop()
    }

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    /// Starts reading and sends every change to `handler`; the first item holds every key.
    public func start(_ handler: @escaping ([EnvironmentChange]) -> Void) {
        start(handler: { changes, _ in handler(changes) }, news: nil)
    }

    /// A read of the Sessions, which an in-process subscriber takes in place of a read of its own: its snapshot, and when
    /// it started, so the subscriber can refuse a read that started before its own last write to the server.
    public struct SessionsRead {
        public var snapshot: TmuxSnapshot
        public let started: ContinuousClock.Instant
    }

    /// What an in-process subscriber hears apart from the items.
    public enum News {
        /// The control Client told of a change: the read that the publisher makes for it follows.
        case heard
        /// The server answers again after a failed read: read it now.
        case answersAgain
        /// A read of the server failed, such as one that timed out on a stopped server.
        case readFailed(Error)
        /// The focus changed in `window`, the Window that the Terminal shows: its active Pane, or the Window that its
        /// Session shows. tmux does not say whose screen changed it, so the subscriber decides whether to write it.
        case focusChanged(window: String)
        /// Another screen took `window`, the Window that the Terminal shows: another Client moved into the Terminal's
        /// Session, or the Window took a size that is not the Terminal's.
        case taken(window: String)
    }

    /// `start` for an in-process subscriber: `news` runs on the delivery queue as soon as the control Client tells of a
    /// change, before the read that the publisher makes for it, and when a read fails. With the items of a read of the
    /// Sessions, the handler gets that read, so a subscriber that shows the Sessions takes it in place of a read of its
    /// own: one change costs one read of the server.
    public func start(news: @escaping (News) -> Void,
                      _ handler: @escaping (_ changes: [EnvironmentChange], _ read: SessionsRead?) -> Void) {
        start(handler: handler, news: news)
    }

    private func start(handler: @escaping ([EnvironmentChange], SessionsRead?) -> Void, news: ((News) -> Void)?) {
        lock.lock()
        guard !running else { lock.unlock(); return }
        running = true
        self.news = news
        readRunner = CommandRunner()
        lock.unlock()
        queue.async { [self] in
            self.handler = handler
            sent = EnvironmentState()
            sentSessions = false
            sentTopics = false
            leftoverGone = false
            readWhole()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + Self.tick, repeating: Self.tick)
            timer.setEventHandler { [weak self] in self?.tickRead() }
            timer.resume()
            self.timer = timer
        }
    }

    /// Stops reading and sending, and ends the read that runs and the control Client.
    public func stop() {
        lock.lock()
        running = false
        news = nil
        let readRunner = self.readRunner
        lock.unlock()
        readRunner.cancel()
        queue.async { [self] in
            timer?.cancel()
            timer = nil
            handler = nil
            detach()
        }
    }

    /// Reads the records again; an event follows when they changed. The caller does not wait.
    public func readTopics() {
        queue.async { self.readTopics(then: nil) }
    }

    /// Reads the records again and returns once their events were delivered, after every write asked for before.
    public func topicsRead() async {
        await withCheckedContinuation { continuation in
            queue.async { self.readTopics { continuation.resume() } }
        }
    }

    /// An in-process subscriber that reads the server itself read `snapshot`. The next reads compare the Sessions with
    /// it, not with the publisher's own last read. Thus a change that only the subscriber read, such as an Agent's Read
    /// mark that Muxify wrote, is still an event when the server goes back to what the publisher read last.
    public func subscriberRead(_ snapshot: TmuxSnapshot) {
        queue.async { [self] in
            guard sentSessions, sent.takeSessions(of: snapshot) else { return }
            followUp()
        }
    }

    /// The Sessions that the next reads compare with changed. tmux may not have checked the format subscription since,
    /// so a change back would make no notification: one read comes a check after the last such change.
    private func followUp() {
        let due = DispatchTime.now() + followUpDelay
        let scheduled = followUpDue != nil
        followUpDue = due
        if !scheduled { readFollowingUp(at: due) }
    }

    private func readFollowingUp(at time: DispatchTime) {
        // Weak, as in the timer: a stopped publisher must not hold its records open until the read is due.
        queue.asyncAfter(deadline: time) { [weak self] in
            guard let self, let due = followUpDue else { return }
            if due > .now() { return readFollowingUp(at: due) }
            followUpDue = nil
            if handler != nil { readSessions() }
        }
    }

    /// Reads everything again and returns once its events were delivered.
    public func read() async {
        await withCheckedContinuation { continuation in
            queue.async { self.readWhole { continuation.resume() } }
        }
    }

    /// Returns once every read and write asked for before has delivered its events. It reads nothing itself.
    public func caughtUp() async {
        await withCheckedContinuation { continuation in
            queue.async { self.deliver([]) { continuation.resume() } }
        }
    }

    /// Writes the records, then reads them, and returns once the events of what it left were delivered. This
    /// process's own write does not move `data_version` on this connection, so the read after it sends its events.
    @discardableResult
    public func write<T>(_ body: @escaping (inout TopicTransaction) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                let result = Result { try self.topics.write(body) }
                self.readTopics { continuation.resume(with: result) }
            }
        }
    }

    // MARK: - Colour Reports (ADR 0098)

    /// Sets the colours of Muxify's Terminal, and reports them to every Pane of the Terminal's Session. Nil reports
    /// nothing from now on, as on a Host or in an App Window that is not key. The key App Window calls it when it
    /// becomes key and when Ghostty's colours change, so the screen in use writes the report last.
    public func reportColours(_ colours: TerminalColours?) {
        lock.lock()
        self.colours = colours
        lock.unlock()
        queue.async { [self] in reportColoursToTheTerminalsSession() }
    }

    /// Runs before Muxify types a command into `target`, a Pane of a Session that it just made: reports the colours
    /// to the Pane, without waiting for tmux. No Client shows such a Session yet, so tmux has no other answer for a
    /// program that starts there.
    public func reportColours(beforeTypingInto target: String) {
        reportColours(toPanesIn: ["display-message", "-p", "-t", target, "#{pane_id}"])
    }

    /// Writes the colours to every Pane of `window`, as the subscriber decided after `focusChanged` or `taken`. The
    /// caller does not wait for tmux.
    public func reportColours(toWindow window: String) {
        queue.async { [self] in reportColours(toPanesIn: ["list-panes", "-t", window, "-F", "#{pane_id}"]) }
    }

    /// Sets the colours, as `reportColours(_:)` does, but writes only every Pane of `window`: a Host Server's Mac
    /// sends its colours with the Window that it decided to write.
    public func reportColours(_ colours: TerminalColours?, toWindow window: String) {
        lock.lock()
        self.colours = colours
        lock.unlock()
        reportColours(toWindow: window)
    }

    /// `listing` prints one Pane id on each line. `reportColours(beforeTypingInto:)` calls it off `queue`, so a read in
    /// progress does not hold that report up. Without a control Client the report waits for the next one, and the
    /// caller does not.
    private func reportColours(toPanesIn listing: [String]) {
        lock.lock()
        let colours = self.colours
        lock.unlock()
        guard let colours, let panes = try? run(listing) else { return }
        let lines = ColourReport.commands(panes: panes.split(separator: "\n").map(String.init), colours: colours)
        guard !listener.send(lines, hold: true) else { return }
        // A Session that Muxify just made can be the first Session, before the Listener attaches: the Listener takes
        // the report first.
        queue.async { [self] in
            if client == nil, handler != nil { attach() }
        }
    }

    /// Reports the colours to every Pane of the Session that the Terminal shows, on `queue`. Before the Terminal
    /// attaches there is none: the Listener's move there reports then.
    private func reportColoursToTheTerminalsSession() {
        guard handler != nil, let session = terminalSession, Self.isSessionID(session) else { return }
        reportColours(toPanesIn: ["list-panes", "-s", "-t", session, "-F", "#{pane_id}"])
    }

    /// Runs a switch that Muxify starts, `switch-client -c client -t target`, on the Listener's own connection: first
    /// the Colour Report for every Pane of the target's Session, then the switch. tmux runs one connection's commands
    /// in order, so a program that tmux tells of a new colour scheme at the switch asks and gets these colours. Nothing
    /// waits for tmux to answer. False, having sent nothing, when no Listener is attached: the caller runs the switch,
    /// and the Listener reports when the Terminal moves. Throws when the target is gone, as the switch would.
    public func switchClient(_ client: String, to target: String) throws -> Bool {
        guard listener.isAttached else { return false }
        let panes = try run(["list-panes", "-s", "-t", target, "-F", "#{session_id} #{pane_id}"])
            .split(separator: "\n").map { $0.split(separator: " ").map(String.init) }
        lock.lock()
        let colours = self.colours
        let session = colours == nil ? nil : panes.first?.first
        let marked = session != nil && switchedSessions.last != session
        if marked, let session { switchedSessions.append(session) }
        let statusLine = hidesStatusLine ? panes.first?.first.map { TmuxStatusLine.hiding($0) } ?? [] : []
        lock.unlock()
        let colourReport = colours.map { ColourReport.commands(panes: panes.compactMap(\.last), colours: $0) } ?? []
        let arguments = ViewCommandExecutor.arguments(for: .switchClient(client: client, target: target))
        guard listener.send(colourReport + statusLine.map(TmuxStatusLine.line) + [TmuxStatusLine.line(arguments)]) else {
            lock.lock()
            if marked, let index = switchedSessions.lastIndex(where: { $0 == session }) { switchedSessions.remove(at: index) }
            lock.unlock()
            return false
        }
        return true
    }

    // MARK: - tmux's status line (ADR 0099)

    /// While `hides`, the Terminal's Session and each Session it moves to have no tmux status line, because the App
    /// Window's header shows the Session and its Windows. False gives the status line back to every Session that
    /// Muxify hid it in, also one that an earlier Muxify hid it in.
    public func hideStatusLine(_ hides: Bool) {
        lock.lock()
        hidesStatusLine = hides
        lock.unlock()
        queue.async { [self] in
            if hides {
                guard handler != nil, let session = terminalSession, Self.isSessionID(session) else { return }
                hideStatusLine(in: session)
            } else {
                let listed = (try? run(TmuxStatusLine.listing)) ?? ""
                let showing = TmuxStatusLine.showing(listed: listed,
                                                     terminalSession: terminalSession.flatMap { Self.isSessionID($0) ? $0 : nil })
                // Behind any hide still on its way to tmux on the Listener's connection, which a command of its own
                // could overtake.
                if !listener.send(showing.map(TmuxStatusLine.line)) {
                    for arguments in showing { _ = try? run(arguments) }
                }
            }
        }
    }

    /// Hides the status line in `session`, the Terminal's, while the header shows the Session. On `queue`.
    private func hideStatusLine(in session: String) {
        lock.lock()
        let hides = hidesStatusLine
        lock.unlock()
        if hides { listener.send(TmuxStatusLine.hiding(session, terminal: ownClient?.pid).map(TmuxStatusLine.line)) }
    }

    /// Removes from Muxify's list of Terminals the pids of Clients whose process ended, so the list stays short and
    /// another terminal that gets such a pid later keeps its status line. On `queue`.
    private func forgetEndedTerminals() {
        lock.lock()
        let hides = hidesStatusLine
        lock.unlock()
        guard hides, serverRunning, let listed = try? run(["show-option", "-gqv", TmuxStatusLine.terminals]) else { return }
        let ended = TmuxStatusLine.listedTerminals(listed).filter { kill(pid_t($0), 0) != 0 && errno == ESRCH }
        guard !ended.isEmpty else { return }
        let commands = Set(ended).sorted().map(TmuxStatusLine.unregistering)
        if !listener.send(commands.map(TmuxStatusLine.line)) {
            for arguments in commands { _ = try? run(arguments) }
        }
    }

    /// Another screen's control Client detached, so its Colour Reports stay on the Panes: the Terminal's Session gets
    /// Muxify's again. A Listener, this one or another App Window's, attaches with `ignore-size`; its detach does not
    /// count, so a Listener that starts again makes no screen write.
    private func clientDetached(_ name: String, from number: Int) {
        let known = [screens.remove(name), earlierScreens.remove(name)].contains { $0 != nil }
        guard number == clientNumber, known else { return }
        reportColoursToTheTerminalsSession()
    }

    // MARK: - Reads, on `queue`

    private func readWhole(then done: (() -> Void)? = nil) {
        let (changes, read) = snapshotChanges()
        deliver(changes + topicChanges(), read: read, then: done)
    }

    private func readSessions() {
        let (changes, read) = snapshotChanges()
        deliver(changes, read: read)
    }

    private func readTopics(then done: (() -> Void)?) {
        deliver(topicChanges(), then: done)
    }

    private func snapshotChanges() -> ([EnvironmentChange], SessionsRead?) {
        if !leftoverGone { _ = try? run(["kill-session", "-t", "=" + Self.leftoverWatchSession]) }
        let started = ContinuousClock.now
        var snapshot: TmuxSnapshot
        lock.lock()
        let runner = readRunner
        lock.unlock()
        do { snapshot = try server.snapshot(using: { try run($0, on: runner) }) } catch TmuxError.cancelled {
            return ([], nil)
        } catch {
            report("environment: \(error)")
            readFailed = true
            tell(.readFailed(error))
            return ([], nil)
        }
        if readFailed {
            readFailed = false
            tell(.answersAgain)
        }
        updateCommandLines(for: snapshot)
        snapshot.commandLines = commandLines
        commandLines.apply(to: &snapshot)
        serverRunning = snapshot.serverRunning
        codexPrefixes = CodexReports.prefixes(in: snapshot)
        codexReports = codexReportFiles()
        agentFiles = snapshot.agentFiles
        agentFileStates = agentFiles.map(Self.fingerprint)
        codexTurns = Dictionary(uniqueKeysWithValues: CodexTurns.watched(in: snapshot).map { path in
            // The fingerprint comes first, so a write between the two is a change for the next tick.
            (path, (Self.fingerprint(path), CodexTurns.ends(of: path)))
        })
        ownClient = clientMarker.flatMap { marker in
            snapshot.serverRunning ? (try? run(["show-option", "-sqv", marker])).flatMap { ClientMarker.client($0, in: snapshot.clients) } : nil
        }
        let changes = sent.changes(to: snapshot, home: home, ownClient: ownClient, all: !sentSessions)
        sentSessions = true
        sent.apply(changes)
        if changes.contains(where: { if case .session = $0 { true } else { false } }) { followUp() }
        if snapshot.serverRunning { leftoverGone = true }
        earlierScreens = screens
        screens = Set(snapshot.clients.filter { $0.isControl && !$0.ignoresSize }.map(\.name))
        listeners = Set(snapshot.clients.filter { $0.isControl && $0.ignoresSize }.map(\.name))
        keepListening(snapshot)
        let imported = importLegacyLocks(snapshot)
        return (changes + (remember(snapshot) || imported ? topicChanges() : []), SessionsRead(snapshot: snapshot, started: started))
    }

    /// The Panes' command lines need `ps`, which runs on `commandLineQueue`. A read waits for it for `commandLineWait`
    /// at most, so a `ps` that stalls holds back only the command lines, and not the other changes. A slower answer
    /// applies to the Panes of the snapshot that asked for it, so a program that started after it still runs `ps`
    /// again, and it starts a read. While it runs, the Panes keep the lines of the last read.
    private func updateCommandLines(for snapshot: TmuxSnapshot) {
        if let late = lateCommandLines {
            lateCommandLines = nil
            commandLines = commandLines.reading(for: late.snapshot, output: late.output)
        }
        if let kept = commandLines.kept(for: snapshot) { return commandLines = kept }
        guard slowCommandLineRead == nil else { return }
        commandLineReads += 1
        let number = commandLineReads
        let answer = CommandLineAnswer()
        lock.lock()
        let runner = readRunner
        lock.unlock()
        commandLineQueue.async { [weak self, processes] in
            answer.output = processes(PaneCommandLines.terminals(of: snapshot), runner)
            answer.done.signal()
            self?.queue.async { self?.commandLineAnswer(number, for: snapshot, output: answer.output) }
        }
        if answer.done.wait(timeout: .now() + Self.commandLineWait) == .success {
            commandLines = commandLines.reading(for: snapshot, output: answer.output)
        } else {
            slowCommandLineRead = number
        }
    }

    private func commandLineAnswer(_ number: Int, for snapshot: TmuxSnapshot, output: String?) {
        guard slowCommandLineRead == number else { return }
        slowCommandLineRead = nil
        lateCommandLines = (snapshot, output)
        if handler != nil { readSessions() }
    }

    private func importLegacyLocks(_ snapshot: TmuxSnapshot) -> Bool {
        var snapshot = snapshot
        do {
            return try BoardSession.importLegacy(from: &snapshot, into: topics) { _ = try run($0) }
        } catch {
            report("importing Board Sessions: \(error)")
            return false
        }
    }

    /// Writes the Sessions that `snapshot` gives each Topic onto its record, as `WorkspaceStore` does for the Local
    /// Environment, and each live Board Session onto its row: the last write wins (ADR 0080). A Board Session that was
    /// live in the last read of the same server and is gone now leaves the Board. True when it wrote.
    private func remember(_ snapshot: TmuxSnapshot) -> Bool {
        // A Window seen before counts only on the same server: on another, its id may name another Window.
        let continuous = snapshot.serverRunning && snapshot.serverID != nil && snapshot.serverID == rememberedServerID
        let previously = continuous ? rememberedWindows : []
        rememberedServerID = snapshot.serverRunning ? snapshot.serverID : nil
        rememberedWindows = snapshot.windows
        do {
            let contents = try topics.read()
            let updates = rememberingOrder.map { order in
                contents.records.compactMap { $0.remembering(snapshot, order: order, previously: previously) }
            } ?? []
            let open = contents.records.openTopicIDs
            let memories = contents.boardSessions.compactMap { boardSession in
                boardSession.remembering(snapshot, open: open, previously: previously).map { (boardSession.id, $0) }
            }
            guard !updates.isEmpty || !memories.isEmpty else { return false }
            try topics.write { transaction in
                for record in updates { _ = try transaction.remember(record.sessions, of: record.id) }
                for (id, memory) in memories {
                    switch memory {
                    case .remembered(let session): _ = transaction.remember(session, ofBoardSession: id)
                    case .ended: transaction.takeOffBoard(id)
                    }
                }
            }
            return true
        } catch {
            report("remembering Topics: \(error)")
            return false
        }
    }

    private func topicChanges() -> [EnvironmentChange] {
        let token = topics.changeToken()
        let contents: TopicContents
        do { contents = try topics.read() } catch {
            report("topics: \(error)")
            return []
        }
        self.token = token
        let changes = sent.changes(to: contents, all: !sentTopics)
        sentTopics = true
        sent.apply(changes)
        return changes
    }

    private func deliver(_ changes: [EnvironmentChange], read: SessionsRead? = nil, then done: (() -> Void)? = nil) {
        let handler = self.handler
        guard !changes.isEmpty || done != nil else { return }
        delivery.async {
            if !changes.isEmpty { handler?(changes, read) }
            done?()
        }
    }

    private func tell(_ item: News) {
        lock.lock()
        let news = self.news
        lock.unlock()
        if let news { delivery.async { news(item) } }
    }

    /// Runs a tmux command on the server, as `TmuxServer.run` does, but gives up after `readTimeout`: a stopped server
    /// must not hold the queue, and every write behind it, for long.
    private func run(_ arguments: [String], on runner: CommandRunner = CommandRunner()) throws -> String {
        var environment = ProcessInfo.processInfo.environment
        environment["TMUX"] = nil
        environment["TMUX_PANE"] = nil
        return try runner.run(server.invocation(arguments), timeout: Self.readTimeout, environment: environment)
    }

    private func tickRead() {
        guard handler != nil else { return }
        ticks += 1
        if ticks % wholeReadTicks == 0 { return readWhole() }
        if ticks % wholeReadTicks == 1 { forgetEndedTerminals() }
        if topics.changeToken() != token { readTopics(then: nil) }
        let reportsChanged = !codexPrefixes.isEmpty && codexReportFiles() != codexReports
            || agentFiles.map(Self.fingerprint) != agentFileStates || codexTurnsChanged()
        let mayAttach = client == nil && ticks % Self.ticksPerAttachCheck == 0
            && (serverRunning || FileManager.default.fileExists(atPath: server.socketPath))
        // Writing the Client marker makes no notification, so it is looked for until it names a Client.
        let awaitsOwnClient = clientMarker != nil && ownClient == nil && serverRunning && ticks % Self.ticksPerAttachCheck == 0
        if reportsChanged || mayAttach || awaitsOwnClient { readSessions() }
    }

    /// The Codex reports of the snapshot's Codex Panes, by name, time and size: a report that changes has no
    /// notification, so the tick looks for one.
    private func codexReportFiles() -> [String]? {
        guard !codexPrefixes.isEmpty else { return nil }
        let folder = home + "/.local/state/muxify/codex"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        return names.filter { name in codexPrefixes.contains { name.hasPrefix($0) } }.sorted().map { name in
            name + " " + Self.fingerprint(folder + "/" + name)
        }
    }

    /// Whether a turn or a review ended or started in a Transcript since the last read. A Transcript grows with each step
    /// of a turn, which alone is no reason for a read of tmux.
    private func codexTurnsChanged() -> Bool {
        for (path, last) in codexTurns {
            let file = Self.fingerprint(path)
            guard file != last.file else { continue }
            let ends = CodexTurns.ends(of: path)
            guard ends == last.ends else { return true }
            codexTurns[path] = (file, ends)
        }
        return false
    }

    private static func fingerprint(_ path: String) -> String {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        let time = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(time) \((attributes?[.size] as? NSNumber)?.intValue ?? 0)"
    }

    // MARK: - The Listener, on `queue`

    /// The Session that an earlier Muxify made for its Listener. It is killed on connect.
    public static let leftoverWatchSession = "muxify-watch"

    /// Follows the marked Client to its Session, and starts the Listener when a Session runs and none listens.
    private func keepListening(_ snapshot: TmuxSnapshot) {
        terminalSession = ownClient.flatMap { own in
            snapshot.clients.first { $0.pid == own.pid && $0.name == own.tty }?.sessionID
        }
        guard snapshot.serverRunning, !snapshot.windows.isEmpty else { return }
        // tmux answers a Pane's background question (OSC 11) without a Colour Report from the first Client of its
        // Session that it knows a background for, and it takes a control Client's as black. A Listener that attached
        // before the marked Client starts again in that Client's Session, so the Terminal comes first.
        if client != nil, terminalSession != nil, let own = ownClient, own != followedClient { detach() }
        if client == nil, Date() >= nextAttach { attach() } else { follow() }
        // A read can find the Terminal's move before the Listener's notification of it arrives.
        if let session = terminalSession, client != nil, listenerSession != nil { terminalMoved(to: session) }
        if terminalSession == nil {
            movedSession = nil
            lock.lock()
            switchedSessions = []
            lock.unlock()
        }
    }

    /// The Terminal shows `session`: its Panes get the colours once for each move there, unless the switch that
    /// Muxify started there wrote them before it.
    private func terminalMoved(to session: String) {
        guard session != movedSession else { return }
        movedSession = session
        lock.lock()
        let index = switchedSessions.firstIndex(of: session)
        // A switch sent after this move stays marked; one before it, or one that never moved the Terminal, does not.
        switchedSessions = index.map { Array(switchedSessions[($0 + 1)...]) } ?? []
        lock.unlock()
        let written = index != nil
        if !written { reportColoursToTheTerminalsSession() }
        hideStatusLine(in: session)
    }

    /// Attaches the Listener to the Terminal's Session or, before the Terminal attaches, to the Session that tmux
    /// picks. It makes no Session, gets no Pane output and sizes no Window.
    private func attach() {
        clientNumber += 1
        let number = clientNumber
        var environment = ProcessInfo.processInfo.environment
        // tmux uses the socket in $TMUX before the one in $TMUX_TMPDIR.
        environment["TMUX"] = nil
        environment["TMUX_PANE"] = nil
        listenerSession = nil
        requestedSession = terminalSession
        followedClient = terminalSession == nil ? nil : ownClient
        do {
            let target = terminalSession.map { ["-t", $0] } ?? []
            // `-E`: tmux copies `update-environment` from an attaching or switching Client into its Session, and the
            // Listener's environment is the app's, not the Terminal's.
            let invocation = try server.invocation(["-C", "attach-session", "-E", "-f", "no-output,ignore-size"] + target)
            let client = try startControlClient(invocation, environment, { [weak self] lines in
                guard let self else { return }
                let moves = lines.compactMap(Self.sessionChange(in:))
                if !moves.isEmpty { queue.async { self.heard(moves, from: number) } }
                for name in lines.compactMap(Self.detachedClient(in:)) {
                    queue.async { self.clientDetached(name, from: number) }
                }
                let focus = lines.compactMap(Self.focusChange(in:))
                if !focus.isEmpty { queue.async { self.heardFocus(focus, from: number) } }
                if lines.contains(where: Self.isChange) { heardChange() }
            }, { [weak self] in
                self?.queue.async { self?.clientExited(number) }
            })
            self.client = client
            listener.attach(client)
            listener.send(["refresh-client -B '\(Self.subscriptionName)::\(Self.subscriptionFormat)'"])
        } catch {
            report("tmux control client failed to start: \(error)")
            nextAttach = Date().addingTimeInterval(1)
        }
    }

    private func detach() {
        clientNumber += 1
        listener.detach()
        client?.stop()
        client = nil
    }

    private func clientExited(_ number: Int) {
        guard number == clientNumber else { return }
        listener.detach()
        client = nil
        // A Listener that attached starts again at once, when the server still runs; one that never attached waits a
        // moment before the next start.
        nextAttach = listenerSession == nil ? Date().addingTimeInterval(1) : .distantPast
        listenerSession = nil
        if handler != nil { readSessions() }
    }

    /// A Session change that the Listener heard: its own, or another Client's.
    public enum SessionChange: Equatable {
        case listener(session: String)
        case client(name: String, session: String)
    }

    public static func sessionChange(in line: String) -> SessionChange? {
        let words = line.split(separator: " ", omittingEmptySubsequences: false)
        if words.first == "%session-changed", words.count >= 2 { return .listener(session: String(words[1])) }
        if words.first == "%client-session-changed", words.count >= 3 {
            return .client(name: String(words[1]), session: String(words[2]))
        }
        return nil
    }

    /// The name of the Client that `%client-detached` tells of.
    static func detachedClient(in line: String) -> String? {
        let words = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
        guard words.first == "%client-detached", words.count == 2, !words[1].isEmpty else { return nil }
        return String(words[1])
    }

    private func heard(_ changes: [SessionChange], from number: Int) {
        guard number == clientNumber, client != nil else { return }
        for change in changes {
            switch change {
            case .listener(let session):
                // A Listener that just attached in the Terminal's Session: no Terminal's move told of it.
                let attached = listenerSession == nil
                listenerSession = session
                requestedSession = nil
                if attached, session == terminalSession {
                    movedSession = session
                    reportColoursToTheTerminalsSession()
                    hideStatusLine(in: session)
                }
            case .client(let name, let session) where name == ownClient?.tty:
                // The Terminal moved, by a switch that Muxify started or one made inside tmux; the Listener follows.
                terminalSession = session
                terminalMoved(to: session)
            case .client(let name, let session) where session == terminalSession && !listeners.contains(name):
                // Another screen moved into the Terminal's Session, as Muxify Mobile does when its user opens it.
                if let shown = shownWindow() { tell(.taken(window: shown.window)) }
            case .client: break
            }
        }
        follow()
    }

    /// What the Listener heard of the focus or the size of a Window.
    public enum FocusChange: Equatable {
        /// `%window-pane-changed`: the active Pane of `window` changed.
        case pane(window: String)
        /// `%session-window-changed`: `session` shows `window` now.
        case window(session: String, window: String)
        /// `%layout-change`: `window` is `width` by `height` now.
        case layout(window: String, width: Int, height: Int)
    }

    public static func focusChange(in line: String) -> FocusChange? {
        let words = line.split(separator: " ", omittingEmptySubsequences: false)
        guard words.count >= 3 else { return nil }
        switch words[0] {
        case "%window-pane-changed": return .pane(window: String(words[1]))
        case "%session-window-changed": return .window(session: String(words[1]), window: String(words[2]))
        case "%layout-change":
            // A layout starts `<checksum>,<width>x<height>,`.
            let fields = words[2].split(separator: ",")
            guard fields.count >= 2 else { return nil }
            let size = fields[1].split(separator: "x")
            guard size.count == 2, let width = Int(size[0]), let height = Int(size[1]) else { return nil }
            return .layout(window: String(words[1]), width: width, height: height)
        default: return nil
        }
    }

    /// Tells the subscriber of a focus change, or of a size not the Terminal's, in the Window that the Terminal shows.
    /// It does not decide whose screen made it.
    private func heardFocus(_ changes: [FocusChange], from number: Int) {
        guard number == clientNumber, client != nil, let session = terminalSession else { return }
        for change in changes {
            switch change {
            case .window(let changed, let window):
                if changed == session { tell(.focusChanged(window: window)) }
            case .pane(let window):
                if shownWindow()?.window == window { tell(.focusChanged(window: window)) }
            case .layout(let window, let width, let height):
                guard let shown = shownWindow(), shown.window == window else { continue }
                if width != shown.width || (shown.height.map { $0 != height } ?? false) { tell(.taken(window: window)) }
            }
        }
    }

    /// The Window that the Terminal shows, and the size that the Terminal gives it: its own, less tmux's status lines.
    /// A control Client, as with native Panes, has no height and draws no status line.
    private func shownWindow() -> (window: String, width: Int, height: Int?)? {
        guard let tty = ownClient?.tty,
              let fields = try? run(["display-message", "-p", "-c", tty, "#{window_id} #{client_width} #{client_height} #{status}"])
                .trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ", omittingEmptySubsequences: false),
              fields.count == 4, let width = Int(fields[1]) else { return nil }
        let statusLines = fields[3] == "off" ? 0 : Int(fields[3]) ?? 1
        return (String(fields[0]), width, Int(fields[2]).map { $0 - statusLines })
    }

    /// Moves the Listener to the Terminal's Session, on its own control connection.
    private func follow() {
        guard client != nil, let target = terminalSession, target != listenerSession, target != requestedSession,
              Self.isSessionID(target) else { return }
        requestedSession = target
        listener.send(["switch-client -E -t '\(target)'"])
    }

    public static func isSessionID(_ value: String) -> Bool {
        value.count > 1 && value.first == "$" && value.dropFirst().allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// One read for any number of notifications that arrive before it starts. It waits a moment, so a burst of
    /// notifications makes one read.
    private func heardChange() {
        lock.lock()
        if let news { delivery.async { news(.heard) } }
        guard !readQueued else { lock.unlock(); return }
        readQueued = true
        lock.unlock()
        queue.asyncAfter(deadline: .now() + Self.notificationDelay) { [self] in
            lock.lock()
            readQueued = false
            lock.unlock()
            if handler != nil { readSessions() }
        }
    }

    /// Whether a control Client's line may tell of a change: any notification but a command's reply and Pane output.
    static func isChange(_ line: String) -> Bool {
        guard line.hasPrefix("%") else { return false }
        let kind = line.prefix { $0 != " " }
        return !["%begin", "%end", "%error", "%output", "%extended-output", "%exit"].contains(kind)
    }

    static let subscriptionName = "muxify"

    /// Every field of the snapshot that changes without a notification, over every Session, Window and Pane. No
    /// comma outside a nested `#{…}`: in `#{W:…}` and `#{P:…}` a second format after a comma is the active item's.
    static let subscriptionFormat: String = {
        let fields = { (names: [String]) in names.map { $0.hasPrefix("#{") ? $0 : "#{\($0)}" }.joined(separator: Tmux.separator) }
        let session = fields(["session_id", "session_name", "session_activity", "session_path", "@muxify_topic",
                              "@muxify_lock", "@muxify_session_id", "status", "status-position"])
        let window = fields(["window_id", "window_index", "window_name", "window_active", "window_panes",
                             "window_bell_flag", "window_layout", "window_zoomed_flag", "window_last_flag", Tmux.tabsOption, Tmux.tabsRevisionOption,
                             Tmux.activeTabOption, Tmux.activeTabIDOption, Tmux.shownOption, Tmux.maximizeOption, Tmux.openOption,
                             Tmux.lastWindowOption, Tmux.agentOption, Tmux.automaticNameFlag])
        let pane = fields(["pane_id", "pane_index", "pane_active", "pane_title", Tmux.paneFolder,
                           "pane_current_command", "pane_tty", Tmux.agentOption, Tmux.agentStatusOption,
                           Tmux.agentUnreadOption, Tmux.agentConversationOption, Tmux.agentLauncherOption,
                           Tmux.resumeCommandOption, Tmux.resumePIDOption, Tmux.agentAdapterOption,
                           Tmux.agentStartingOption, Tmux.pendingStartOption])
        return "#{S:\(session)#{W:\(window)#{P:\(pane)/}|}^}"
    }()
}

/// The output of one `ps`, which `done` hands from `commandLineQueue` to the read that waits for it.
private final class CommandLineAnswer: @unchecked Sendable {
    var output: String?
    let done = DispatchSemaphore(value: 0)
}
