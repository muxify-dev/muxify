import Foundation

/// Why a request to a Chat Adapter failed. The codes are those of the Host's own wire (ADR 0085).
public enum ChatAdapterError: Error, Equatable, LocalizedError {
    /// The Adapter's process cannot run now, or ended with the request open.
    case unavailable(String)
    /// The Adapter does not take this request.
    case unsupported(String)
    case invalid(String)
    case failed(String)
    /// The process was let go after its last use, so a new one must serve the request.
    case retired

    public var errorDescription: String? {
        switch self {
        case .unavailable(let reason), .unsupported(let reason), .invalid(let reason), .failed(let reason): reason
        case .retired: "the Adapter's process was stopped"
        }
    }
}

/// One Chat Adapter process for one conversation, and the life that keeps it running for the conversations that follow it
/// (ADR 0120). Muxify gives the process the follows and requests of its subscribers, and the process gives each follower the
/// items of its follow, in order.
///
/// A process that ends while something follows it starts again after a wait that grows, and sends each follow again from the
/// last Entry that its follower got. It stops by itself a while after the last follow and request ended.
public final class ChatAdapterProcess: @unchecked Sendable {
    /// The waits of the life cycle. A test shortens them.
    public struct Timing: Sendable {
        /// How long a process may take to write its `hello`.
        public var hello: TimeInterval = 10
        /// The waits before each restart. The last one stays.
        public var backoff: [TimeInterval] = [1, 2, 4, 8, 16, 30]
        /// A run that lived this long past its `hello` sets the wait back to the first.
        public var stable: TimeInterval = 60
        /// How long the process stays after the last follow and request ended.
        public var linger: TimeInterval = 10
        /// How long a process that was told to stop gets, with its input closed, before SIGTERM, and then before SIGKILL.
        public var closeGrace: TimeInterval = 5
        public var termGrace: TimeInterval = 5
        /// How long a request may wait for its reply.
        public var request: TimeInterval = 30

        public init() {}
    }

    /// Where the life cycle stands, for a test and for a diagnosis.
    public enum State: Equatable, Sendable {
        /// Nothing runs, and the first follow or request starts it.
        case idle
        /// The process runs and has not written its `hello` yet.
        case starting
        case running
        /// The process ended or broke the protocol, and nothing follows it, so nothing starts it again.
        case failed(reason: String)
        /// The process ended or broke the protocol while something follows it, and a new one starts at `restartAt`.
        case waiting(reason: String, restartAt: Date)
        /// The last user left: the process is closing, and goes when it has ended.
        case stopping
        /// Ended for good. A follow or request needs a new process object.
        case retired
    }

    /// What a follower hears besides the items.
    public enum Event: Sendable {
        /// An item of the conversation. A head has the Agent's name and the verbs that the `hello` offered.
        case item(ConversationItem)
        /// The process cannot run now. When it can again, its head follows. With `restarting`, a new process starts by itself.
        case unavailable(reason: String, restarting: Bool)
        /// The Adapter refused this follow, with this message. The follow is over.
        case refused(String)
    }

    /// A follower's hold on its follow. Cancel it to end the follow.
    public final class Following: @unchecked Sendable {
        private let cancelFollow: @Sendable () -> Void
        fileprivate init(cancel: @escaping @Sendable () -> Void) { cancelFollow = cancel }
        public func cancel() { cancelFollow() }
    }

    public let kind: AgentKind
    public let conversation: String
    private let argv: [String]
    private let timing: Timing
    private let environment: [String: String]
    private let directory: URL
    private let queue = DispatchQueue(label: "dev.muxify.chat-adapter")
    private let onRetired: @Sendable (ChatAdapterProcess) -> Void

    // `queue` owns everything below.
    private var phase = Phase.idle
    private var followers: [Follower] = []
    private var pending: [Int: Pending] = [:]
    private var queued: [(request: AdapterWire.Request, pending: Pending)] = []
    private var nextRequest = 1
    private var failures = 0
    private var helloVerbs: Set<AdapterVerb> = []
    private var stderrTail: [String] = []
    private var lingering: DispatchWorkItem?

    private enum Phase {
        case idle
        case starting(Run)
        case running(Run, helloAt: Date)
        case failed(reason: String)
        case waiting(reason: String, restartAt: Date, timer: DispatchWorkItem)
        case stopping(Run)
        case retired
    }

    private enum Pending {
        /// The reply to a follow request means that the follow failed, or that it ended after its `unfollow`.
        case follow(Follower)
        case unfollow
        case request(CheckedContinuation<AdapterWire.Reply, Error>)
    }

    private final class Follower {
        let thread: String?
        let count: Int
        /// The `after` that the subscriber gave, for the first follow only.
        let opened: Int?
        /// The last Entry that the subscriber got: a new process follows from there.
        var lastIndex: Int?
        var requestID: Int?
        let deliver: @Sendable (Event) -> Void

        init(thread: String?, after: Int?, count: Int, deliver: @escaping @Sendable (Event) -> Void) {
            self.thread = thread
            opened = after
            self.count = count
            self.deliver = deliver
        }
    }

    /// One start of the process. Its callbacks end with it: a late one of an old run finds `current` somewhere else.
    private final class Run {
        let handle: AdapterHandle
        var helloTimer: DispatchWorkItem?
        var escalation: DispatchWorkItem?
        /// Why Muxify ended the run, when it did: a protocol error or a missing `hello`.
        var cause: String?
        var sawHello = false

        init(handle: AdapterHandle) { self.handle = handle }
    }

    /// `argv` is the command and its arguments with no shell. Muxify adds `conversation` as the last argument.
    public init(kind: AgentKind, conversation: String, argv: [String], timing: Timing = Timing(),
                environment: [String: String] = ProcessInfo.processInfo.environment,
                directory: URL = FileManager.default.homeDirectoryForCurrentUser,
                onRetired: @escaping @Sendable (ChatAdapterProcess) -> Void = { _ in }) {
        self.kind = kind
        self.conversation = conversation
        self.argv = argv
        self.timing = timing
        var clean = environment
        clean["TMUX"] = nil
        clean["TMUX_PANE"] = nil
        self.environment = clean
        self.directory = directory
        self.onRetired = onRetired
    }

    // MARK: - Reading the state

    public var state: State {
        queue.sync {
            switch phase {
            case .idle: .idle
            case .starting: .starting
            case .running: .running
            case .failed(let reason): .failed(reason: reason)
            case .waiting(let reason, let restartAt, _): .waiting(reason: reason, restartAt: restartAt)
            case .stopping: .stopping
            case .retired: .retired
            }
        }
    }

    /// The optional requests that the last `hello` offered.
    public var verbs: Set<AdapterVerb> { queue.sync { helloVerbs } }

    /// The last lines that the process wrote to its standard error, oldest first.
    public var stderrLines: [String] { queue.sync { stderrTail } }

    // MARK: - Following

    /// Follows the conversation, or a sub-agent Thread of it. The process starts when none runs. Nil when this process was
    /// let go: the caller makes a new one. `deliver` is called on the process's queue, so it hands the event on and returns.
    public func follow(thread: String? = nil, after: Int?, count: Int, deliver: @escaping @Sendable (Event) -> Void) -> Following? {
        queue.sync {
            if case .retired = phase { return nil }
            let follower = Follower(thread: thread, after: after, count: count, deliver: deliver)
            followers.append(follower)
            cancelLinger()
            switch phase {
            case .idle, .failed: start()
            case .waiting(let reason, _, _): deliver(.unavailable(reason: reason, restarting: true))
            case .running(let run, _): sendFollow(follower, on: run)
            case .starting, .stopping, .retired: break
            }
            return Following { [weak self, weak follower] in
                guard let self, let follower else { return }
                queue.async { self.unfollow(follower) }
            }
        }
    }

    private func unfollow(_ follower: Follower) {
        guard let at = followers.firstIndex(where: { $0 === follower }) else { return }
        followers.remove(at: at)
        if case .running(let run, _) = phase, let id = follower.requestID {
            transmit(.unfollow(follow: id), pending: .unfollow, on: run)
        }
        follower.requestID = nil
        lingerIfUnused()
    }

    private func sendFollow(_ follower: Follower, on run: Run) {
        let after = follower.lastIndex ?? follower.opened
        follower.requestID = transmit(.follow(thread: follower.thread, after: after, count: follower.count), pending: .follow(follower), on: run)
    }

    // MARK: - Requests

    /// Sends a request and waits for its reply. A request starts the process when none runs, and waits for its `hello`.
    func send(_ request: AdapterWire.Request) async throws -> AdapterWire.Reply {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { self.submit(request, continuation) }
        }
    }

    private func submit(_ request: AdapterWire.Request, _ continuation: CheckedContinuation<AdapterWire.Reply, Error>) {
        cancelLinger()
        switch phase {
        case .retired:
            continuation.resume(throwing: ChatAdapterError.retired)
        case .waiting(let reason, _, _):
            continuation.resume(throwing: ChatAdapterError.unavailable(reason))
            lingerIfUnused()
        case .idle, .failed:
            queued.append((request, .request(continuation)))
            start()
        case .starting, .stopping:
            queued.append((request, .request(continuation)))
        case .running(let run, _):
            transmit(request, pending: .request(continuation), on: run)
        }
    }

    @discardableResult
    private func transmit(_ request: AdapterWire.Request, pending kind: Pending, on run: Run) -> Int? {
        let id = nextRequest
        nextRequest += 1
        guard let line = try? request.line(id: id) else {
            fail(kind, with: .invalid("the request cannot be written"))
            return nil
        }
        pending[id] = kind
        run.handle.write(line)
        if case .request = kind {
            queue.asyncAfter(deadline: .now() + timing.request) { [weak self] in
                guard let self, case .request(let continuation)? = pending.removeValue(forKey: id) else { return }
                continuation.resume(throwing: ChatAdapterError.failed("the Adapter did not answer"))
                lingerIfUnused()
            }
        }
        return id
    }

    private func fail(_ pending: Pending, with error: ChatAdapterError) {
        if case .request(let continuation) = pending { continuation.resume(throwing: error) }
    }

    // MARK: - Starting and ending a run

    private func start() {
        let run = Run(handle: AdapterHandle(argv: argv + [conversation], environment: environment, directory: directory, queue: queue))
        run.handle.listener = AdapterHandle.Listener(
            line: { [weak self, weak run] line in if let self, let run { heard(line, from: run) } },
            oversize: { [weak self, weak run] in if let self, let run { breakProtocol(run, "wrote a line over 16 MiB") } },
            stderr: { [weak self] line in self?.logged(line) },
            ended: { [weak self, weak run] status in if let self, let run { ended(run, status) } })
        phase = .starting(run)
        let timer = DispatchWorkItem { [weak self, weak run] in
            guard let self, let run, case .starting(let current) = phase, current === run else { return }
            breakProtocol(run, "wrote no hello in \(Int(timing.hello)) s")
        }
        run.helloTimer = timer
        queue.asyncAfter(deadline: .now() + timing.hello, execute: timer)
        run.handle.begin()
    }

    private func logged(_ line: String) {
        stderrTail.append(line)
        if stderrTail.count > 20 { stderrTail.removeFirst(stderrTail.count - 20) }
    }

    /// Ends the run for a reason of Muxify's: its process is told to go, and `ended` then restarts it.
    private func breakProtocol(_ run: Run, _ cause: String) {
        guard run.cause == nil else { return }
        run.cause = cause
        run.handle.terminate()
        escalate(run, after: timing.termGrace) { run.handle.kill() }
    }

    private func escalate(_ run: Run, after delay: TimeInterval, _ action: @escaping () -> Void) {
        run.escalation?.cancel()
        let item = DispatchWorkItem { [weak run] in
            guard let run, !run.handle.hasExited else { return }
            action()
        }
        run.escalation = item
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// Closes the input of the process, then asks it to end, then makes it end.
    private func stop(_ run: Run) {
        phase = .stopping(run)
        run.handle.closeInput()
        escalate(run, after: timing.closeGrace) { [weak self, weak run] in
            guard let self, let run else { return }
            run.handle.terminate()
            escalate(run, after: timing.termGrace) { run.handle.kill() }
        }
    }

    private func ended(_ run: Run, _ status: AdapterHandle.Status) {
        guard let current = currentRun, current === run else { return }
        run.helloTimer?.cancel()
        run.escalation?.cancel()
        let stopped: Bool
        if case .stopping = phase { stopped = true } else { stopped = false }
        let reason = Self.reason(run.cause, status, last: stderrTail.last)
        let lived = runningSince.map { Date().timeIntervalSince($0) } ?? 0
        let helloed = run.sawHello
        let needed = !isUnused
        if stopped, !needed {
            retire()
            return
        }
        // A request that was open fails; a follow waits for the next process.
        for (_, open) in pending { fail(open, with: .unavailable(reason)) }
        pending = [:]
        for follower in followers { follower.requestID = nil }
        if stopped {
            // Something came back while the process closed: a new one starts at once, with no wait.
            start()
            return
        }
        if helloed, lived >= timing.stable { failures = 0 }
        failures += 1
        let wait = timing.backoff[min(failures - 1, timing.backoff.count - 1)]
        for entry in queued { fail(entry.pending, with: .unavailable(reason)) }
        queued = []
        if followers.isEmpty {
            phase = .failed(reason: reason)
            lingerIfUnused()
            return
        }
        let timer = DispatchWorkItem { [weak self] in
            guard let self, case .waiting = phase else { return }
            start()
        }
        phase = .waiting(reason: reason, restartAt: Date().addingTimeInterval(wait), timer: timer)
        queue.asyncAfter(deadline: .now() + wait, execute: timer)
        for follower in followers { follower.deliver(.unavailable(reason: reason, restarting: true)) }
    }

    private var currentRun: Run? {
        switch phase {
        case .starting(let run), .running(let run, _), .stopping(let run): run
        case .idle, .failed, .waiting, .retired: nil
        }
    }

    private var runningSince: Date? {
        if case .running(_, let at) = phase { return at }
        return nil
    }

    private static func reason(_ cause: String?, _ status: AdapterHandle.Status, last: String?) -> String {
        var text: String
        if let cause {
            text = "The Adapter \(cause)"
        } else {
            switch status {
            case .exited(let code): text = "The Adapter exited with status \(code)"
            case .signaled(let signal): text = "The Adapter was killed by signal \(signal)"
            case .couldNotStart(let why): text = "The Adapter could not start: \(why)"
            }
        }
        if let last, !last.isEmpty { text += ": " + last }
        return text
    }

    // MARK: - Lines

    private func heard(_ data: Data, from run: Run) {
        guard let current = currentRun, current === run, run.cause == nil else { return }
        guard let line = AdapterWire.Line.parse(data) else { return breakProtocol(run, "wrote a line that is not JSON") }
        if case .starting = phase {
            guard case .hello(let hello) = line else { return breakProtocol(run, "wrote no hello first") }
            return greeted(hello, run: run)
        }
        switch line {
        case .hello, .ignored:
            break
        case .item(let of, let item):
            guard let follower = followers.first(where: { $0.requestID == of }) else { return }
            deliver(item, to: follower)
        case .reply(let reply):
            replied(reply)
        }
    }

    private func greeted(_ hello: AdapterWire.Hello, run: Run) {
        guard hello.protocolVersion == AdapterWire.protocolVersion else {
            return breakProtocol(run, "speaks protocol \(hello.protocolVersion), and Muxify takes protocol \(AdapterWire.protocolVersion)")
        }
        guard hello.agent == kind.rawValue else {
            return breakProtocol(run, "is the Adapter of \(hello.agent), not of \(kind.rawValue)")
        }
        run.helloTimer?.cancel()
        run.sawHello = true
        helloVerbs = hello.verbs
        phase = .running(run, helloAt: Date())
        for follower in followers { sendFollow(follower, on: run) }
        let waiting = queued
        queued = []
        for entry in waiting { transmit(entry.request, pending: entry.pending, on: run) }
    }

    private func deliver(_ item: ConversationItem, to follower: Follower) {
        switch item {
        case .head(var head):
            head.agent = kind
            head.verbs = helloVerbs.sorted { $0.rawValue < $1.rawValue }
            follower.deliver(.item(.head(head)))
        case .entry(let entry):
            follower.lastIndex = max(follower.lastIndex ?? entry.entry.index, entry.entry.index)
            follower.deliver(.item(item))
        case .marker, .approval, .approvalClosed, .threadActivity:
            follower.deliver(.item(item))
        case .turn, .subagents, .tasks:
            break
        }
    }

    private func replied(_ reply: AdapterWire.Reply) {
        guard let open = pending.removeValue(forKey: reply.id) else { return }
        switch open {
        case .follow(let follower):
            // A follow gets a reply only when it fails or after its `unfollow`.
            guard let failure = reply.failure, let at = followers.firstIndex(where: { $0 === follower }) else { break }
            followers.remove(at: at)
            follower.requestID = nil
            follower.deliver(.refused(failure.message.isEmpty ? failure.code : failure.message))
        case .unfollow:
            break
        case .request(let continuation):
            if let failure = reply.failure {
                continuation.resume(throwing: Self.error(of: failure))
            } else {
                continuation.resume(returning: reply)
            }
        }
        lingerIfUnused()
    }

    private static func error(of failure: AdapterWire.Reply.Failure) -> ChatAdapterError {
        switch failure.code {
        case "unsupported": .unsupported(failure.message)
        case "invalid": .invalid(failure.message)
        case "unavailable": .unavailable(failure.message)
        default: .failed(failure.message)
        }
    }

    // MARK: - Letting go

    private func cancelLinger() {
        lingering?.cancel()
        lingering = nil
    }

    /// Nothing follows the conversation and no request waits for a reply. An `unfollow` that the Adapter has not answered does not count.
    private var isUnused: Bool {
        followers.isEmpty && queued.isEmpty && !pending.values.contains { if case .request = $0 { true } else { false } }
    }

    private func lingerIfUnused() {
        guard isUnused, lingering == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            lingering = nil
            guard isUnused else { return }
            switch phase {
            case .starting(let run), .running(let run, _):
                stop(run)
            case .idle, .failed:
                retire()
            case .waiting(_, _, let timer):
                timer.cancel()
                retire()
            case .stopping, .retired:
                break
            }
        }
        lingering = item
        queue.asyncAfter(deadline: .now() + timing.linger, execute: item)
    }

    private func retire() {
        phase = .retired
        onRetired(self)
    }
}
