#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation

// How a waiting Approval hook and its watchers find each other (ADR 0112). The hook (`muxify agent approval`) listens on a
// socket of its own in `approvals/`; each watcher (the Mac app for its Local Environment, each Host Server) holds a locked
// presence file in `watching/` for each conversation that a Chat View shows, finds the socket through a folder event and
// connects. The protocol is newline JSON, local to one machine.

/// The two folders of the rendezvous, in a short folder of the user, as tmux keeps its sockets in `/tmp/tmux-<uid>`. A
/// socket path under the home or the state folder can pass the 103 bytes that a Unix socket path holds. The folder
/// depends on nothing but the user, so the hook and every watcher agree on it: a hook can run in the Codex daemon, whose
/// `XDG_STATE_HOME` and `XDG_RUNTIME_DIR` can differ from the watcher's.
public struct ApprovalFolders: Sendable {
    /// `MUXIFY_RUNTIME_DIR` when it is set and not empty, so a test or a sandbox keeps its own; else `/tmp/muxify-<uid>`.
    public let root: URL
    public let approvals: URL
    public let watching: URL
    /// The only user that may own `root`.
    private let user: uid_t

    public init(root: URL, user: uid_t = getuid()) {
        self.root = root
        self.user = user
        approvals = root.appendingPathComponent("approvals", isDirectory: true)
        watching = root.appendingPathComponent("watching", isDirectory: true)
    }

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        let named = environment["MUXIFY_RUNTIME_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        self.init(root: URL(fileURLWithPath: named ?? "/tmp/muxify-\(getuid())", isDirectory: true))
    }

    /// Makes the folders when they are missing, as after a restart or a `/tmp` cleaner, and gives why no Approval may
    /// use them, nil when they are safe. In `/tmp`, another user can make `root` first or put a link in its place: then
    /// a hook would offer an Approval to that user, and a watcher would answer theirs.
    func prepare() -> String? {
        if mkdir(root.path, 0o700) != 0, errno != EEXIST {
            return "approvals off: cannot make \(root.path): \(String(cString: strerror(errno)))"
        }
        var info = stat()
        guard lstat(root.path, &info) == 0 else { return "approvals off: cannot read \(root.path): \(String(cString: strerror(errno)))" }
        let kind = info.st_mode & S_IFMT
        let problem: String? = if kind == S_IFLNK {
            "is a symbolic link"
        } else if kind != S_IFDIR {
            "is not a folder"
        } else if info.st_uid != user {
            "belongs to another user (uid \(info.st_uid))"
        } else if info.st_mode & 0o077 != 0 {
            "is open to other users (mode \(String(info.st_mode & 0o777, radix: 8)))"
        } else {
            nil
        }
        if let problem { return "approvals off: \(root.path) \(problem), so the terminal keeps every Approval" }
        for folder in [approvals, watching] where mkdir(folder.path, 0o700) != 0 && errno != EEXIST {
            return "approvals off: cannot make \(folder.path): \(String(cString: strerror(errno)))"
        }
        return nil
    }

    /// The first 8 hex digits of the SHA-256 of the conversation id: a socket name stays short, because macOS refuses a
    /// socket path of 104 bytes or more. Two conversations can share a tag, so the offer names its conversation.
    public static func tag(of conversation: String) -> String {
        String(SHA256.hex(Data(conversation.utf8)).prefix(8))
    }

    /// The socket of one Approval: `approvals/<tag>.<approval id>`.
    func socket(conversation: String, id: String) -> String {
        approvals.appendingPathComponent("\(Self.tag(of: conversation)).\(id)").path
    }

    /// Where a hook's socket is bound before it listens. A watcher skips this name, so it never connects to a socket
    /// that does not listen yet, gets refused, and removes it as a dead hook's socket.
    static func unready(_ socket: String) -> String { socket + ".new" }

    /// Whether a watcher holds a presence file of the conversation now. Each file that no process locks is removed, as its
    /// watcher is gone.
    public func isWatched(_ conversation: String) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: watching.path) else { return false }
        var watched = false
        for name in names where name.hasPrefix(conversation + ".") {
            let path = watching.appendingPathComponent(name).path
            let descriptor = open(path, O_RDONLY)
            guard descriptor >= 0 else { continue }
            if flock(descriptor, LOCK_SH | LOCK_NB) == 0 {
                // Only the file that was checked goes, not one that took its name since.
                if file(at: path, is: descriptor) { unlink(path) }
            } else {
                watched = true
            }
            close(descriptor)
        }
        return watched
    }

    /// Why no hook can listen in `approvals`, nil when one can. Then every hook gives its Approval to the terminal.
    public var socketProblem: String? {
        let path = Self.unready(socket(conversation: "", id: "00000000"))
        guard BrowserAgentChannel.address(path) == nil else { return nil }
        let most = MemoryLayout.size(ofValue: sockaddr_un().sun_path) - 1
        return "approvals off: a hook's socket path in \(approvals.path) has \(path.utf8.count) bytes, but a Unix socket path holds at most "
            + "\(most), so the terminal keeps every Approval"
    }
}

/// Whether the file at `path` is the open file `descriptor`: a file can take the name of another between two system calls.
private func file(at path: String, is descriptor: Int32) -> Bool {
    var held = stat(), named = stat()
    return fstat(descriptor, &held) == 0 && stat(path, &named) == 0 && held.st_dev == named.st_dev && held.st_ino == named.st_ino
}

/// What the hook sends a watcher first: the Approval as the Agent sent it.
public struct ApprovalOffer: Codable, Equatable, Sendable {
    public static let version = 1

    public var v: Int
    public var id: String
    public var agent: AgentKind
    public var conversation: String
    /// The hook's payload, as the Agent sent it. The watcher's Chat Adapter reads it.
    public var payload: JSONValue
    /// Seconds since 1970 when the Agent ends the hook, nil when the hook has no timeout.
    public var deadline: Double?

    public init(id: String, agent: AgentKind, conversation: String, payload: JSONValue, deadline: Double?) {
        v = Self.version
        self.id = id
        self.agent = agent
        self.conversation = conversation
        self.payload = payload
        self.deadline = deadline
    }
}

/// The lines of the socket protocol.
enum RendezvousLine {
    /// hook → watcher
    struct FromHook: Codable {
        struct Answered: Codable { var request: String? }

        var offer: ApprovalOffer?
        var answered: Answered?
        var closed: ApprovalClosed.By?
    }

    /// watcher → hook. `op` is `watch`, `list`, `answer` or `close`.
    struct Op: Codable {
        var op: String
        var request: String?
        /// The Agent's decision JSON as text, printed as it is. None gives the Approval back to the terminal.
        var decision: String?
        var by: ApprovalClosed.By?
    }

    static func encode(_ value: some Encodable) -> Data {
        var line = (try? JSONEncoder().encode(value)) ?? Data("{}".utf8)
        line.append(UInt8(ascii: "\n"))
        return line
    }
}

/// One end of a connection of the rendezvous: whole lines in and out. Writes come from any thread.
final class RendezvousSocket: @unchecked Sendable {
    let descriptor: Int32
    private var buffer = Data()
    private let writeLock = NSLock()

    init(_ descriptor: Int32) {
        self.descriptor = descriptor
        #if canImport(Darwin)
        var noSignal: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        #endif
    }

    /// Connects to the socket at `path`. Nil when nobody listens; `refused` says that the file is a dead socket.
    static func connect(to path: String) -> (socket: RendezvousSocket?, refused: Bool) {
        guard var address = BrowserAgentChannel.address(path) else { return (nil, false) }
        let descriptor = socket(AF_UNIX, rendezvousStream, 0)
        guard descriptor >= 0 else { return (nil, false) }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Glue.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else {
            let refused = errno == ECONNREFUSED
            close(descriptor)
            return (nil, refused)
        }
        return (RendezvousSocket(descriptor), false)
    }

    @discardableResult
    func send(_ line: Data) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        return BrowserAgentChannel.write(all: line, to: descriptor)
    }

    /// Sends `line` when `admit`, run while no other line can be sent, says so. A line that another thread sends once
    /// `admit` has run comes after `line`. Gives what `admit` gave.
    func send(_ line: Data, if admit: () -> Bool) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard admit() else { return false }
        BrowserAgentChannel.write(all: line, to: descriptor)
        return true
    }

    /// The next line, nil at the end of the connection. One reader only.
    func readLine() -> Data? {
        while true {
            if let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                let line = buffer[buffer.startIndex..<newline]
                buffer = Data(buffer[(newline + 1)...])
                return Data(line)
            }
            var chunk = [UInt8](repeating: 0, count: 16 * 1024)
            let count = read(descriptor, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return nil }
            buffer.append(contentsOf: chunk[..<count])
        }
    }

    /// Ends the connection in both directions; the reader then gets nil. `close` stays with the reader.
    func shutDown() {
        shutdown(descriptor, Int32(SHUT_RDWR))
    }

    deinit { close(descriptor) }
}

/// `SOCK_STREAM`, which Glibc imports as an enum case.
private let rendezvousStream: Int32 = {
    #if canImport(Glibc)
    Int32(SOCK_STREAM.rawValue)
    #else
    SOCK_STREAM
    #endif
}()

/// The system calls whose names the types here hide.
private enum Glue {
    static func connect(_ fd: Int32, _ address: UnsafePointer<sockaddr>, _ length: socklen_t) -> Int32 {
        #if canImport(Darwin)
        Darwin.connect(fd, address, length)
        #elseif canImport(Glibc)
        Glibc.connect(fd, address, length)
        #else
        Musl.connect(fd, address, length)
        #endif
    }

    static func bind(_ fd: Int32, _ address: UnsafePointer<sockaddr>, _ length: socklen_t) -> Int32 {
        #if canImport(Darwin)
        Darwin.bind(fd, address, length)
        #elseif canImport(Glibc)
        Glibc.bind(fd, address, length)
        #else
        Musl.bind(fd, address, length)
        #endif
    }

    static func listen(_ fd: Int32, _ backlog: Int32) -> Int32 {
        #if canImport(Darwin)
        Darwin.listen(fd, backlog)
        #elseif canImport(Glibc)
        Glibc.listen(fd, backlog)
        #else
        Musl.listen(fd, backlog)
        #endif
    }
}

// MARK: - The hook

/// `muxify agent approval`: holds one Approval while a Chat View shows its conversation, and gives the first answer back as
/// the decision to print. It returns nil, no decision, when nobody watches the conversation, when no watcher joins within
/// `joinLimit`, when the last watcher leaves, when the terminal answered, at its deadline, and when the Agent that waits
/// for it ends: the terminal keeps the Approval then.
public final class ApprovalHook: @unchecked Sendable {
    public static let joinLimit: TimeInterval = 1
    /// How often the hook looks whether the processes above it still run.
    static let lineCheck: TimeInterval = 0.25

    private let folders: ApprovalFolders
    private let ledger: MuxifyPaths?
    private let offer: ApprovalOffer
    private let joinLimit: TimeInterval
    private let lock = NSLock()
    private let finished = DispatchSemaphore(value: 0)
    // `lock` guards these.
    private var connections: [ObjectIdentifier: (socket: RendezvousSocket, watches: Bool)] = [:]
    private var everWatched = false
    /// Set once, by the first that decides: nothing else decides after it.
    private var outcome: (decision: String?, closed: ApprovalClosed.By)?

    /// Nil when the payload names no conversation. `ledger` names the state whose Request ledger gets the row of the
    /// winning answer.
    public init?(agent: AgentKind, payload: Data, timeout: TimeInterval?, folders: ApprovalFolders, ledger: MuxifyPaths?,
                 joinLimit: TimeInterval = ApprovalHook.joinLimit, now: Date = Date()) {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: payload),
              let conversation = value["session_id"]?.string, !conversation.isEmpty else { return nil }
        let id = String(format: "%08x", UInt32.random(in: 0...UInt32.max))
        offer = ApprovalOffer(id: id, agent: agent, conversation: conversation, payload: value,
                              deadline: timeout.map { now.timeIntervalSince1970 + $0 })
        self.folders = folders
        self.ledger = ledger
        self.joinLimit = joinLimit
    }

    public var id: String { offer.id }

    /// Waits for the decision, or returns nil at once when nobody watches. Blocks the calling thread.
    public func run() -> String? {
        guard folders.prepare() == nil, folders.isWatched(offer.conversation) else { return nil }
        let path = folders.socket(conversation: offer.conversation, id: offer.id)
        guard let listener = Self.listen(at: path) else { return nil }
        defer {
            unlink(path)
            close(listener)
        }
        let accepting = Thread { [self] in
            while true {
                let client = accept(listener, nil, nil)
                if client < 0 {
                    if errno == EINTR { continue }
                    return
                }
                joined(RendezvousSocket(client))
            }
        }
        accepting.start()
        let queue = DispatchQueue.global()
        queue.asyncAfter(deadline: .now() + joinLimit) { [self] in
            lock.lock()
            let watched = everWatched
            lock.unlock()
            if !watched { finish(nil, closed: .terminal) }
        }
        if let deadline = offer.deadline {
            // The hook ends itself 1 s before the Agent's timeout, so the watchers hear why.
            let left = max(0, deadline - Date().timeIntervalSince1970 - 1)
            queue.asyncAfter(deadline: .now() + left) { [self] in finish(nil, closed: .timeout) }
        }
        let signals = [SIGTERM, SIGINT, SIGHUP].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
            source.setEventHandler { [self] in finish(nil, closed: endedFromOutside()) }
            source.resume()
            return source
        }
        // The Agent reads the decision from the shell that it started for the hook, and that shell from this process. When
        // the Agent ends the shell, or ends itself, nobody takes the decision any more, and an answer must not win.
        let line = ProcessLine()
        let lineWatch = DispatchSource.makeTimerSource(queue: queue)
        lineWatch.schedule(deadline: .now() + Self.lineCheck, repeating: Self.lineCheck)
        lineWatch.setEventHandler { [self] in
            if !line.isWhole { finish(nil, closed: endedFromOutside()) }
        }
        lineWatch.resume()
        signal(SIGPIPE, SIG_IGN)
        finished.wait()
        signals.forEach { $0.cancel() }
        lineWatch.cancel()
        lock.lock()
        let decision = outcome?.decision
        let all = connections.values.map(\.socket)
        lock.unlock()
        all.forEach { $0.shutDown() }
        return decision
    }

    /// Why the hook ends when something else ends it: at its deadline the Agent stopped it, else something else did.
    private func endedFromOutside() -> ApprovalClosed.By {
        offer.deadline.map { $0 - Date().timeIntervalSince1970 < 3 } ?? false ? .timeout : .interrupt
    }

    /// Listens at `path`. The socket takes that name only once it listens: a bound socket refuses a connection until then.
    private static func listen(at path: String) -> Int32? {
        let unready = ApprovalFolders.unready(path)
        guard var address = BrowserAgentChannel.address(unready) else { return nil }
        unlink(unready)
        let descriptor = socket(AF_UNIX, rendezvousStream, 0)
        guard descriptor >= 0 else { return nil }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Glue.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(unready, 0o600) == 0, Glue.listen(descriptor, 16) == 0, rename(unready, path) == 0 else {
            if bound == 0 { unlink(unready) }
            close(descriptor)
            return nil
        }
        return descriptor
    }

    private func joined(_ socket: RendezvousSocket) {
        var late: ApprovalClosed.By?
        // The offer is the first line, sent before `announce` can see the connection, so no watcher hears an Approval
        // close before it hears the Approval.
        let admitted = socket.send(RendezvousLine.encode(RendezvousLine.FromHook(offer: offer))) { [self] in
            lock.lock()
            defer { lock.unlock() }
            if let outcome {
                late = outcome.closed
                return false
            }
            connections[ObjectIdentifier(socket)] = (socket, false)
            return true
        }
        guard admitted else {
            // A watcher that joins after the decision hears how the Approval closed, and nothing else.
            if let late { socket.send(RendezvousLine.encode(RendezvousLine.FromHook(closed: late))) }
            return
        }
        Thread { [self] in
            while let line = socket.readLine() {
                guard let op = try? JSONDecoder().decode(RendezvousLine.Op.self, from: line) else { continue }
                heard(op, on: socket)
            }
            left(socket)
        }.start()
    }

    private func heard(_ op: RendezvousLine.Op, on socket: RendezvousSocket) {
        let key = ObjectIdentifier(socket)
        switch op.op {
        case "watch", "list":
            lock.lock()
            connections[key]?.watches = op.op == "watch"
            if op.op == "watch" { everWatched = true }
            let nobody = everWatched && !connections.values.contains { $0.watches }
            lock.unlock()
            if nobody { finish(nil, closed: .terminal) }
        case "answer":
            guard claim(op.decision, closed: op.decision == nil ? .terminal : .chat) else { return }
            // Only the winner gets here. Its row goes in before the reply, so a resend that reaches a Host Server after
            // this hook ends finds it.
            if let ledger, let request = op.request.flatMap(RequestID.init) {
                try? RequestLedger(paths: ledger).finish(PendingRequest(answer: request, approval: offer.id), reply: RequestReply(stdout: ""))
            }
            announce(winner: (socket, op.request))
        case "close":
            finish(nil, closed: op.by ?? .terminal)
        default:
            break
        }
    }

    private func left(_ socket: RendezvousSocket) {
        lock.lock()
        connections[ObjectIdentifier(socket)] = nil
        let nobody = everWatched && !connections.values.contains { $0.watches }
        lock.unlock()
        if nobody { finish(nil, closed: .terminal) }
    }

    private func finish(_ decision: String?, closed: ApprovalClosed.By) {
        if claim(decision, closed: closed) { announce(winner: nil) }
    }

    /// Takes the decision, when nothing took it before. True for the one call that takes it.
    private func claim(_ decision: String?, closed: ApprovalClosed.By) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard outcome == nil else { return false }
        outcome = (decision, closed)
        return true
    }

    /// After the claim: the winner hears `answered`, then every connection hears how the Approval closed, and `run` returns.
    private func announce(winner: (RendezvousSocket, String?)?) {
        lock.lock()
        let closed = outcome?.closed ?? .terminal
        let all = connections.values.map(\.socket)
        lock.unlock()
        if let (socket, request) = winner {
            socket.send(RendezvousLine.encode(RendezvousLine.FromHook(answered: .init(request: request))))
        }
        let line = RendezvousLine.encode(RendezvousLine.FromHook(closed: closed))
        all.forEach { $0.send(line) }
        finished.signal()
    }
}

/// The line of parents from this process up to the init process, as it was at the start. A process that ends gives its
/// children to the init process (or to a subreaper) at once, also while it waits to be reaped, so the line breaks at the
/// first ancestor that ends, and a reused pid cannot mend it.
struct ProcessLine {
    private var links: [(child: pid_t, parent: pid_t)] = []

    init() {
        var child = getpid(), parent = getppid()
        while parent > 1, links.count < 64 {
            links.append((child, parent))
            guard let next = Self.parent(of: parent) else { break }
            (child, parent) = (parent, next)
        }
    }

    var isWhole: Bool { links.allSatisfy { Self.parent(of: $0.child) == $0.parent } }

    /// The parent of a running process, nil when it runs no more.
    static func parent(of pid: pid_t) -> pid_t? {
        if pid == getpid() { return getppid() }
        #if canImport(Darwin)
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
        #else
        // `/proc/<pid>/stat`: the pid, the name in parentheses, the state, then the parent.
        guard let stat = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8), let end = stat.lastIndex(of: ")") else { return nil }
        let fields = stat[stat.index(after: end)...].split(separator: " ")
        return fields.count > 1 ? pid_t(fields[1]) : nil
        #endif
    }
}

// MARK: - A watcher

/// A watcher's side of the rendezvous: the presence files of the conversations that it watches, and one connection to each
/// Approval of a conversation that it shows. The Conversation Feed tells it what it shows, and hears each Approval that
/// opens and closes. Its state belongs to its own queue; events come on that queue.
public final class ApprovalWatcher: @unchecked Sendable {
    public enum Mode: Equatable, Sendable {
        /// A Chat View shows the conversation: the connection holds the hook.
        case watch
        /// Only a Terminal View shows it: the connection learns of the Approval and does not hold it.
        case list
    }

    public enum Event: Sendable {
        case opened(ApprovalOffer)
        case closed(ApprovalClosed, conversation: String)
    }

    /// How many ended Approvals a watcher remembers. An answer that comes later than this many ends gets `unknown`.
    static let endedLimit = 256
    /// How often a watcher looks that its folders and presence files are still in place. A `/tmp` cleaner takes a file
    /// that nobody used for 3 days (macOS) or 10 days (systemd).
    public static let refreshInterval: TimeInterval = 3600

    private let folders: ApprovalFolders
    /// The watcher's own part of its presence file names. Each App Window has a watcher in the one app process, so the
    /// pid alone does not tell two watchers apart.
    private let owner = "\(getpid()).\(String(format: "%08x", UInt32.random(in: 0...UInt32.max)))"
    private let queue = DispatchQueue(label: "dev.muxify.approval-watcher")
    private let event: @Sendable (Event) -> Void
    private let log: @Sendable (String) -> Void
    // Only `queue` touches these.
    private var modes: [String: Mode] = [:]
    private var presence: [String: Int32] = [:]
    /// The open connections: a closed or dropped one leaves, with its socket and its offer.
    private var connections: [String: Connection] = [:]
    /// The Approvals that ended, oldest first, at most `endedLimit`.
    private var ended: [(id: String, end: End)] = []
    private var folderWatcher: FolderWatcher?
    private var refresher: DispatchSourceTimer?
    private var stopped = false

    private final class Connection {
        let socket: RendezvousSocket
        let conversation: String
        var offer: ApprovalOffer?
        var mode: Mode
        var answers: [(request: String?, done: @Sendable (ApprovalAnswerResult) -> Void)] = []

        init(socket: RendezvousSocket, conversation: String, mode: Mode) {
            self.socket = socket
            self.conversation = conversation
            self.mode = mode
        }
    }

    /// How an Approval that this watcher joined ended. Its socket is not joined again, and a late answer gets its refusal.
    private enum End {
        case closed(ApprovalClosed.By)
        /// The hook named another conversation, or spoke a version that this watcher does not know.
        case foreign
    }

    /// `log` gets each problem that turns Approvals off, once in the process. Every `refresh` seconds the watcher makes
    /// again what a cleaner took.
    public init(folders: ApprovalFolders, refresh: TimeInterval = ApprovalWatcher.refreshInterval,
                log: @escaping @Sendable (String) -> Void = { _ in }, event: @escaping @Sendable (Event) -> Void) {
        self.folders = folders
        self.log = log
        self.event = event
        if let problem = folders.socketProblem { report(problem) }
        let refresher = DispatchSource.makeTimerSource(queue: queue)
        refresher.schedule(deadline: .now() + refresh, repeating: refresh)
        refresher.setEventHandler { [weak self] in
            guard let self, !stopped, !modes.isEmpty, keepInPlace() else { return }
            scan()
        }
        refresher.resume()
        self.refresher = refresher
    }

    /// Shows `conversation` with `mode`, or no longer shows it with nil.
    public func show(_ conversation: String, _ mode: Mode?) {
        queue.async { [self] in
            guard !stopped, modes[conversation] != mode else { return }
            modes[conversation] = mode
            if mode != .watch { releasePresence(conversation) }
            for (id, connection) in connections where connection.conversation == conversation {
                if let mode {
                    connection.mode = mode
                    if connection.offer != nil { connection.socket.send(Self.op(mode)) }
                } else {
                    drop(id)
                }
            }
            if mode != nil, keepInPlace() { scan() }
        }
    }

    /// The open Approvals of a conversation, in the order they came.
    public func offers(of conversation: String) -> [ApprovalOffer] {
        queue.sync {
            connections.values.filter { $0.conversation == conversation }
                .compactMap(\.offer).sorted { ($0.deadline ?? 0, $0.id) < ($1.deadline ?? 0, $1.id) }
        }
    }

    /// The offer of an open Approval.
    public func offer(_ id: String) -> ApprovalOffer? {
        queue.sync { connections[id]?.offer }
    }

    /// Sends an answer to the hook of `id`: a decision, or none to give the Approval back to the terminal.
    public func answer(_ id: String, request: RequestID?, decision: String?, done: @escaping @Sendable (ApprovalAnswerResult) -> Void) {
        queue.async { [self] in
            if let connection = connections[id], connection.offer != nil {
                connection.answers.append((request?.rawValue, done))
                connection.socket.send(RendezvousLine.encode(RendezvousLine.Op(op: "answer", request: request?.rawValue, decision: decision)))
            } else if case .closed(let by) = ended.last(where: { $0.id == id })?.end {
                done(.init(refusal: by == .chat ? .answered : .stale))
            } else {
                done(.init(refusal: .unknown))
            }
        }
    }

    /// The terminal answered the Approval: the hook gives it back to the terminal and every watcher hears it closed.
    public func closeByTerminal(_ id: String) {
        queue.async { [self] in
            connections[id]?.socket.send(RendezvousLine.encode(RendezvousLine.Op(op: "close", by: .terminal)))
        }
    }

    public func stop() {
        queue.sync {
            stopped = true
            refresher?.cancel()
            folderWatcher?.stop()
            folderWatcher = nil
            for conversation in Array(presence.keys) { releasePresence(conversation) }
            for id in Array(connections.keys) { drop(id) }
        }
    }

    // MARK: Presence

    /// Puts back what this watcher needs in the folders: the folders, a presence file for each watched conversation, and
    /// the folder event. It touches each file that it holds, so a cleaner never finds it old. False when the folders
    /// are not safe: then the watcher holds no presence and joins no hook.
    private func keepInPlace() -> Bool {
        if let problem = folders.prepare() {
            report(problem)
            for conversation in Array(presence.keys) { releasePresence(conversation) }
            return false
        }
        for path in [folders.root, folders.approvals, folders.watching].map(\.path) { utimes(path, nil) }
        for (conversation, descriptor) in presence {
            if file(at: presencePath(conversation), is: descriptor) {
                futimes(descriptor, nil)
            } else {
                releasePresence(conversation)
            }
        }
        for (conversation, mode) in modes where mode == .watch { holdPresence(conversation) }
        // inotify hears a folder, not a name, so a folder made again needs a new watch. Linux can give the new folder the
        // number of the old one, so the watch starts again each time; the caller scans after it.
        folderWatcher?.stop()
        let watcher = FolderWatcher(queue: queue) { [weak self] in self?.scan() }
        watcher.watch([folders.approvals.path])
        folderWatcher = watcher
        return true
    }

    private func holdPresence(_ conversation: String) {
        guard presence[conversation] == nil else { return }
        // The file takes its name only once it is locked. A hook's check never finds it unlocked, so it never takes it
        // for a dead watcher's file and removes it, and its shared lock never meets this exclusive one.
        let path = presencePath(conversation)
        let unnamed = folders.watching.appendingPathComponent(".\(conversation).\(owner)").path
        let descriptor = open(unnamed, O_RDWR | O_CREAT | O_TRUNC, 0o600)
        guard descriptor >= 0 else { return report("approvals off: cannot make a presence file in \(folders.watching.path): \(Self.error())") }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0, rename(unnamed, path) == 0 else {
            report("approvals off: cannot lock a presence file in \(folders.watching.path): \(Self.error())")
            unlink(unnamed)
            close(descriptor)
            return
        }
        presence[conversation] = descriptor
    }

    private func releasePresence(_ conversation: String) {
        guard let descriptor = presence.removeValue(forKey: conversation) else { return }
        if file(at: presencePath(conversation), is: descriptor) { unlink(presencePath(conversation)) }
        close(descriptor)
    }

    private func presencePath(_ conversation: String) -> String {
        folders.watching.appendingPathComponent("\(conversation).\(owner)").path
    }

    // MARK: Finding hooks

    /// Connects to each socket of a conversation that it shows and that it has not joined yet.
    private func scan() {
        guard !stopped else { return }
        let tags = Dictionary(modes.keys.map { (ApprovalFolders.tag(of: $0), $0) }, uniquingKeysWith: { first, _ in first })
        guard !tags.isEmpty, let names = try? FileManager.default.contentsOfDirectory(atPath: folders.approvals.path) else { return }
        for name in names {
            let parts = name.split(separator: ".")
            guard parts.count == 2, parts[0].count == 8, parts[1].count == 8, let conversation = tags[String(parts[0])],
                  let mode = modes[conversation] else { continue }
            let id = String(parts[1])
            guard connections[id] == nil, !ended.contains(where: { $0.id == id }) else { continue }
            let path = folders.approvals.appendingPathComponent(name).path
            let (socket, refused) = RendezvousSocket.connect(to: path)
            guard let socket else {
                if refused { unlink(path) }
                continue
            }
            let connection = Connection(socket: socket, conversation: conversation, mode: mode)
            connections[id] = connection
            // The thread holds the socket until the connection ends, so the socket's descriptor closes with the thread.
            Thread { [weak self] in
                while let line = socket.readLine() {
                    guard let message = try? JSONDecoder().decode(RendezvousLine.FromHook.self, from: line) else { continue }
                    self?.queue.async { self?.heard(message, id: id, connection: connection) }
                }
                self?.queue.async { self?.closed(id: id, connection: connection, by: nil) }
            }.start()
        }
    }

    private func heard(_ message: RendezvousLine.FromHook, id: String, connection: Connection) {
        // A line that comes after the connection closed or was dropped is too late: an offer then must open nothing.
        guard connections[id] === connection else { return }
        if let offer = message.offer {
            // Two conversations can share a tag, and a newer hook can speak a version that this watcher does not know.
            guard offer.v == ApprovalOffer.version, offer.id == id, offer.conversation == connection.conversation else {
                return end(id, .foreign)
            }
            connection.offer = offer
            connection.socket.send(Self.op(connection.mode))
            event(.opened(offer))
        }
        if let answered = message.answered, let at = connection.answers.firstIndex(where: { $0.request == answered.request }) {
            connection.answers.remove(at: at).done(.won)
        }
        if let by = message.closed { closed(id: id, connection: connection, by: by) }
    }

    /// The hook closed the Approval, or, with no `by`, the connection ended with no `closed` line: the hook was killed.
    private func closed(id: String, connection: Connection, by: ApprovalClosed.By?) {
        guard connections[id] === connection else { return }
        // A killed hook ends with no `closed` line: at its deadline the Agent stopped it, else something else did.
        let by = by ?? (connection.offer?.deadline.map { $0 - Date().timeIntervalSince1970 < 3 } ?? false ? .timeout : .interrupt)
        let offer = connection.offer
        end(id, .closed(by))
        if offer != nil { event(.closed(ApprovalClosed(id: id, by: by), conversation: connection.conversation)) }
    }

    /// The connection leaves, and the Approval is remembered as ended.
    private func end(_ id: String, _ end: End) {
        guard let connection = connections.removeValue(forKey: id) else { return }
        let refusal: ApprovalAnswerResult.Refusal = if case .closed(.chat) = end { .answered } else { .stale }
        for answer in connection.answers { answer.done(.init(refusal: refusal)) }
        connection.socket.shutDown()
        ended.append((id, end))
        if ended.count > Self.endedLimit { ended.removeFirst(ended.count - Self.endedLimit) }
    }

    /// This watcher no longer shows the conversation: the connection leaves and the Approval is not remembered, so the
    /// watcher joins it again when it shows the conversation again.
    private func drop(_ id: String) {
        guard let connection = connections.removeValue(forKey: id) else { return }
        for answer in connection.answers { answer.done(.init(refusal: .stale)) }
        connection.socket.shutDown()
    }

    // MARK: Reports

    /// Each problem once in the process: every App Window has a watcher, and they all meet the same folders.
    private func report(_ problem: String) {
        if Self.reported.insert(problem) { log(problem) }
    }

    private static let reported = ReportedProblems()

    private final class ReportedProblems: @unchecked Sendable {
        private let lock = NSLock()
        private var all: Set<String> = []

        /// True the first time `problem` comes.
        func insert(_ problem: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return all.insert(problem).inserted
        }
    }

    private static func error() -> String { String(cString: strerror(errno)) }

    private static func op(_ mode: Mode) -> Data {
        RendezvousLine.encode(RendezvousLine.Op(op: mode == .watch ? "watch" : "list"))
    }
}
