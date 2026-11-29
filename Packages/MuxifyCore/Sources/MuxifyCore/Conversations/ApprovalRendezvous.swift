#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation

// How a waiting Approval hook and its watchers find each other (ADR 0109). The hook (`muxify agent approval`) listens on a
// socket of its own in `approvals/`; each watcher (the Mac app for its Local Environment, each Host Server) holds a locked
// presence file in `watching/` for each conversation that a Chat View shows, finds the socket through a folder event and
// connects. The protocol is newline JSON, local to one machine.

/// The two folders of the rendezvous, in Muxify's state folder.
public struct ApprovalFolders: Sendable {
    public let approvals: URL
    public let watching: URL

    public init(state: URL) {
        approvals = state.appendingPathComponent("approvals", isDirectory: true)
        watching = state.appendingPathComponent("watching", isDirectory: true)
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
                unlink(path)
            } else {
                watched = true
            }
            close(descriptor)
        }
        return watched
    }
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
/// `joinLimit`, when the last watcher leaves, when the terminal answered, and at its deadline: the terminal keeps the
/// Approval then.
public final class ApprovalHook: @unchecked Sendable {
    public static let joinLimit: TimeInterval = 1

    private let folders: ApprovalFolders
    private let ledger: MuxifyPaths?
    private let offer: ApprovalOffer
    private let joinLimit: TimeInterval
    private let lock = NSLock()
    private let finished = DispatchSemaphore(value: 0)
    // `lock` guards these.
    private var connections: [ObjectIdentifier: (socket: RendezvousSocket, watches: Bool)] = [:]
    private var everWatched = false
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
        guard folders.isWatched(offer.conversation) else { return nil }
        let path = folders.socket(conversation: offer.conversation, id: offer.id)
        guard (try? FileManager.default.createDirectory(at: folders.approvals, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])) != nil,
              let listener = Self.listen(at: path) else { return nil }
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
            source.setEventHandler { [self] in
                let near = offer.deadline.map { $0 - Date().timeIntervalSince1970 < 3 } ?? false
                finish(nil, closed: near ? .timeout : .interrupt)
            }
            source.resume()
            return source
        }
        signal(SIGPIPE, SIG_IGN)
        finished.wait()
        signals.forEach { $0.cancel() }
        lock.lock()
        let decision = outcome?.decision
        let all = connections.values.map(\.socket)
        lock.unlock()
        all.forEach { $0.shutDown() }
        return decision
    }

    private static func listen(at path: String) -> Int32? {
        guard var address = BrowserAgentChannel.address(path) else { return nil }
        unlink(path)
        let descriptor = socket(AF_UNIX, rendezvousStream, 0)
        guard descriptor >= 0 else { return nil }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Glue.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, Glue.listen(descriptor, 16) == 0 else {
            close(descriptor)
            return nil
        }
        return descriptor
    }

    private func joined(_ socket: RendezvousSocket) {
        lock.lock()
        guard outcome == nil else {
            lock.unlock()
            return
        }
        connections[ObjectIdentifier(socket)] = (socket, false)
        lock.unlock()
        socket.send(RendezvousLine.encode(RendezvousLine.FromHook(offer: offer)))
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
            lock.lock()
            let first = outcome == nil
            lock.unlock()
            guard first else { return }
            // The row goes in before the reply, so a resend that reaches a Host Server after this hook ends finds it.
            if let ledger, let request = op.request.flatMap(RequestID.init) {
                try? RequestLedger(paths: ledger).finish(PendingRequest(answer: request, approval: offer.id), reply: RequestReply(stdout: ""))
            }
            finish(op.decision, closed: op.decision == nil ? .terminal : .chat, winner: (socket, op.request))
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

    /// Decides once: the winner hears `answered`, then every connection hears how the Approval closed.
    private func finish(_ decision: String?, closed: ApprovalClosed.By, winner: (RendezvousSocket, String?)? = nil) {
        lock.lock()
        guard outcome == nil else {
            lock.unlock()
            return
        }
        outcome = (decision, closed)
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

    private let folders: ApprovalFolders
    private let pid = getpid()
    private let queue = DispatchQueue(label: "dev.muxify.approval-watcher")
    private let event: @Sendable (Event) -> Void
    // Only `queue` touches these.
    private var modes: [String: Mode] = [:]
    private var presence: [String: Int32] = [:]
    private var connections: [String: Connection] = [:]
    private var folderWatcher: FolderWatcher?
    private var stopped = false

    private final class Connection {
        let socket: RendezvousSocket
        let conversation: String
        var offer: ApprovalOffer?
        var mode: Mode
        var closed: ApprovalClosed.By?
        /// Dropped by this watcher: it no longer shows the conversation.
        var dropped = false
        var answers: [(request: String?, done: @Sendable (ApprovalAnswerResult) -> Void)] = []

        init(socket: RendezvousSocket, conversation: String, mode: Mode) {
            self.socket = socket
            self.conversation = conversation
            self.mode = mode
        }
    }

    public init(folders: ApprovalFolders, event: @escaping @Sendable (Event) -> Void) {
        self.folders = folders
        self.event = event
    }

    /// Shows `conversation` with `mode`, or no longer shows it with nil.
    public func show(_ conversation: String, _ mode: Mode?) {
        queue.async { [self] in
            guard !stopped, modes[conversation] != mode else { return }
            modes[conversation] = mode
            if mode == .watch { holdPresence(conversation) } else { releasePresence(conversation) }
            for connection in connections.values where connection.conversation == conversation && connection.closed == nil {
                if let mode {
                    connection.mode = mode
                    if connection.offer != nil { connection.socket.send(Self.op(mode)) }
                } else {
                    connection.dropped = true
                    connection.socket.shutDown()
                }
            }
            if mode != nil { startWatchingFolder() }
            scan()
        }
    }

    /// The open Approvals of a conversation, in the order they came.
    public func offers(of conversation: String) -> [ApprovalOffer] {
        queue.sync {
            connections.values.filter { $0.conversation == conversation && $0.closed == nil && !$0.dropped }
                .compactMap(\.offer).sorted { ($0.deadline ?? 0, $0.id) < ($1.deadline ?? 0, $1.id) }
        }
    }

    /// The offer of an open Approval.
    public func offer(_ id: String) -> ApprovalOffer? {
        queue.sync { connections[id].flatMap { $0.closed == nil ? $0.offer : nil } }
    }

    /// Sends an answer to the hook of `id`: a decision, or none to give the Approval back to the terminal.
    public func answer(_ id: String, request: RequestID?, decision: String?, done: @escaping @Sendable (ApprovalAnswerResult) -> Void) {
        queue.async { [self] in
            guard let connection = connections[id], connection.offer != nil, !connection.dropped else { return done(.init(refusal: .unknown)) }
            if let closed = connection.closed { return done(.init(refusal: closed == .chat ? .answered : .stale)) }
            connection.answers.append((request?.rawValue, done))
            connection.socket.send(RendezvousLine.encode(RendezvousLine.Op(op: "answer", request: request?.rawValue, decision: decision)))
        }
    }

    /// The terminal answered the Approval: the hook gives it back to the terminal and every watcher hears it closed.
    public func closeByTerminal(_ id: String) {
        queue.async { [self] in
            guard let connection = connections[id], connection.closed == nil else { return }
            connection.socket.send(RendezvousLine.encode(RendezvousLine.Op(op: "close", by: .terminal)))
        }
    }

    public func stop() {
        queue.sync {
            stopped = true
            folderWatcher?.stop()
            folderWatcher = nil
            for conversation in Array(presence.keys) { releasePresence(conversation) }
            for connection in connections.values {
                connection.dropped = true
                connection.socket.shutDown()
            }
        }
    }

    // MARK: Presence

    private func holdPresence(_ conversation: String) {
        guard presence[conversation] == nil else { return }
        try? FileManager.default.createDirectory(at: folders.watching, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let path = presencePath(conversation)
        let descriptor = open(path, O_RDWR | O_CREAT, 0o600)
        guard descriptor >= 0 else { return }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            return
        }
        presence[conversation] = descriptor
    }

    private func releasePresence(_ conversation: String) {
        guard let descriptor = presence.removeValue(forKey: conversation) else { return }
        unlink(presencePath(conversation))
        close(descriptor)
    }

    private func presencePath(_ conversation: String) -> String {
        folders.watching.appendingPathComponent("\(conversation).\(pid)").path
    }

    // MARK: Finding hooks

    private func startWatchingFolder() {
        guard folderWatcher == nil else { return }
        try? FileManager.default.createDirectory(at: folders.approvals, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let watcher = FolderWatcher(queue: queue) { [weak self] in self?.scan() }
        watcher.watch([folders.approvals.path])
        folderWatcher = watcher
    }

    /// Connects to each socket of a conversation that it shows and that it has no connection to yet.
    private func scan() {
        guard !stopped else { return }
        let tags = Dictionary(modes.keys.map { (ApprovalFolders.tag(of: $0), $0) }, uniquingKeysWith: { first, _ in first })
        guard !tags.isEmpty, let names = try? FileManager.default.contentsOfDirectory(atPath: folders.approvals.path) else { return }
        for name in names {
            let parts = name.split(separator: ".")
            guard parts.count == 2, parts[0].count == 8, parts[1].count == 8, let conversation = tags[String(parts[0])],
                  connections[String(parts[1])] == nil, let mode = modes[conversation] else { continue }
            let path = folders.approvals.appendingPathComponent(name).path
            let (socket, refused) = RendezvousSocket.connect(to: path)
            guard let socket else {
                if refused { unlink(path) }
                continue
            }
            let id = String(parts[1])
            let connection = Connection(socket: socket, conversation: conversation, mode: mode)
            connections[id] = connection
            Thread { [weak self] in
                while let line = socket.readLine() {
                    guard let message = try? JSONDecoder().decode(RendezvousLine.FromHook.self, from: line) else { continue }
                    self?.queue.async { self?.heard(message, id: id, connection: connection) }
                }
                self?.queue.async { self?.ended(id: id, connection: connection) }
            }.start()
        }
    }

    private func heard(_ message: RendezvousLine.FromHook, id: String, connection: Connection) {
        if let offer = message.offer {
            // Two conversations can share a tag, and a newer hook can speak a version that this watcher does not know.
            guard offer.v == ApprovalOffer.version, offer.id == id, offer.conversation == connection.conversation, !connection.dropped else {
                connection.dropped = true
                return connection.socket.shutDown()
            }
            connection.offer = offer
            connection.socket.send(Self.op(connection.mode))
            event(.opened(offer))
        }
        if let answered = message.answered, let at = connection.answers.firstIndex(where: { $0.request == answered.request }) {
            connection.answers.remove(at: at).done(.won)
        }
        if let by = message.closed { markClosed(id: id, connection: connection, by: by) }
    }

    /// The connection stays in `connections`, closed: a late answer is refused `stale`, and the socket is not joined again.
    private func ended(id: String, connection: Connection) {
        if connection.closed == nil {
            // A hook that was killed ends with no `closed` line: at its deadline the Agent stopped it, else something else did.
            let near = connection.offer?.deadline.map { $0 - Date().timeIntervalSince1970 < 3 } ?? false
            markClosed(id: id, connection: connection, by: near ? .timeout : .interrupt)
        }
    }

    private func markClosed(id: String, connection: Connection, by: ApprovalClosed.By) {
        guard connection.closed == nil else { return }
        connection.closed = by
        for answer in connection.answers { answer.done(.init(refusal: by == .chat ? .answered : .stale)) }
        connection.answers = []
        connection.socket.shutDown()
        if connection.offer != nil, !connection.dropped { event(.closed(ApprovalClosed(id: id, by: by), conversation: connection.conversation)) }
    }

    private static func op(_ mode: Mode) -> Data {
        RendezvousLine.encode(RendezvousLine.Op(op: mode == .watch ? "watch" : "list"))
    }
}
