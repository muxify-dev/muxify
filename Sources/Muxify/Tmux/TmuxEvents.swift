import Foundation
import Darwin
import MuxifyCore

/// Hears about tmux changes as they happen through a control-mode client
/// (`tmux -C`), so the sidebar doesn't wait for the next poll when a Window is
/// switched, added, closed or renamed. The client only listens: it gets no
/// pane output and doesn't count towards window sizes. It is not read-only:
/// tmux gives a command from outside tmux the client with the newest
/// activity, which is often this one, and a read-only client refuses commands
/// such as `send-keys` for everybody. It is the Listener of a Sessions-only App
/// Window, on the host over SSH: it sits in the Session that the Terminal's
/// Client shows there and moves with it, and writes no Colour Report.
final class TmuxEvents {
    enum Event {
        /// A Session's current Window changed (select-window, prefix+n, …).
        case sessionWindowChanged(sessionID: String, windowID: String)
        /// Anything else that may change what the sidebar shows.
        case other
    }

    /// Called on the main thread.
    var onEvent: ((Event) -> Void)?

    private var client: ControlClient?
    /// Tells the current client's callbacks from those of one already replaced.
    private var clientToken = UUID()
    private var nextStart = Date.distantPast
    private let scheduler: any Scheduler
    /// The Client that the Listener follows, by its name (`#{client_name}`, its tty), and the Session it shows.
    private var followed: (client: String, session: String?)?
    /// The Session the Listener sits in, from its own `%session-changed`; nil until it attached.
    private var listenerSession: String?
    /// The Session that the last `switch-client` asked for, until the Listener gets there.
    private var requestedSession: String?

    /// Read on the main thread.
    var isRunning: Bool { client?.isRunning == true }

    init(scheduler: any Scheduler = SystemScheduler.shared) {
        self.scheduler = scheduler
    }

    /// Attaches to the Session that tmux picks; it makes no Session, so the server still exits with the last one.
    /// Notifications cover every Session, so the client hears all of them from there, and it moves to the Session of
    /// the Client it follows. Call on the main thread.
    func start(invocation: ([String]) throws -> CommandInvocation) {
        guard !isRunning, scheduler.now >= nextStart,
              // `-E`: the Listener gives the Session it sits in none of its environment (`update-environment`).
              let invocation = try? invocation(["-C", "attach-session", "-E", "-f", "no-output,ignore-size"])
        else { return }
        stop()
        let token = UUID()
        clientToken = token
        do {
            client = try ControlClient(binary: invocation.executable, arguments: invocation.arguments, onLines: { [weak self] lines in
                let events = lines.compactMap(Self.event(from:))
                let moves = lines.compactMap(EnvironmentPublisher.sessionChange(in:))
                guard !events.isEmpty || !moves.isEmpty else { return }
                DispatchQueue.main.async {
                    guard let self, self.clientToken == token else { return }
                    if !moves.isEmpty { self.heard(moves) }
                    events.forEach { self.onEvent?($0) }
                }
            }, onExit: { [weak self] in
                guard let self, self.clientToken == token else { return }
                // A Listener that attached starts again at once while the server runs; one that never attached waits
                // a moment before the next start.
                self.nextStart = self.listenerSession == nil ? self.scheduler.now.addingTimeInterval(1) : .distantPast
                self.client = nil
                self.listenerSession = nil
                self.requestedSession = nil
            })
        } catch {
            Diagnostics.report("tmux control client failed to start: \(error)")
        }
    }

    func stop() {
        clientToken = UUID()
        client?.stop()
        client = nil
        listenerSession = nil
        requestedSession = nil
    }

    /// Follows `client`, the Terminal's Client by its name, to `session`, the Session that a read found it in; nil
    /// follows no Client. Call on the main thread.
    func follow(client: String?, session: String?) {
        followed = client.map { ($0, session) }
        moveToFollowedSession()
    }

    private func heard(_ moves: [EnvironmentPublisher.SessionChange]) {
        for move in moves {
            switch move {
            case .listener(let session):
                listenerSession = session
                requestedSession = nil
            case .client(let name, let session) where name == followed?.client:
                // The Terminal moved, by a switch that Muxify started or one made inside tmux; the Listener follows.
                followed?.session = session
            case .client: break
            }
        }
        moveToFollowedSession()
    }

    /// Moves the Listener to the followed Client's Session, on its own control connection.
    private func moveToFollowedSession() {
        guard let client, let target = followed?.session, target != listenerSession, target != requestedSession,
              EnvironmentPublisher.isSessionID(target) else { return }
        requestedSession = target
        client.send("switch-client -E -t '\(target)'")
    }

    deinit { client?.stop() }

    private static func event(from line: String) -> Event? {
        let words = line.split(separator: " ")
        guard let kind = words.first, kind.hasPrefix("%") else { return nil }
        switch kind {
        case "%begin", "%end", "%error", "%output", "%extended-output", "%exit":
            return nil
        case "%session-window-changed" where words.count >= 3:
            return .sessionWindowChanged(sessionID: String(words[1]), windowID: String(words[2]))
        default:
            return .other
        }
    }
}

/// A `tmux -C` client whose controlling terminal is a pty that only Muxify
/// holds. A control client can outlive a dead parent that only closed its
/// input; the pty hangup when Muxify ends, however it ends, stops it. Its
/// output comes through a pipe: a pty gives about 1 KB at a time, and what is
/// unread half a second after the client ends is lost.
final class ControlClient: TmuxControlClient {
    private let pid: pid_t
    private let reader: DispatchSourceRead
    private let exitSource: DispatchSourceProcess
    private let state: State

    /// The pty master and what is still to be written to it. The master is non-blocking, so a send never waits for
    /// tmux: the bytes the pty does not take wait in `pending`, in order, and the write source writes them when the
    /// pty can take more.
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        let master: Int32
        let writer: DispatchSourceWrite
        // `lock` guards these.
        var reader: DispatchSourceRead?
        var exited = false
        var stopped = false
        var pending: [UInt8] = []
        /// A new write source starts suspended; it runs only while bytes are pending.
        var writerSuspended = true

        init(master: Int32, queue: DispatchQueue) {
            self.master = master
            writer = DispatchSource.makeWriteSource(fileDescriptor: master, queue: queue)
            writer.setEventHandler { [weak self] in
                guard let self else { return }
                lock.lock()
                defer { lock.unlock() }
                guard !stopped else { return }
                flush()
            }
            // Dispatch releases the handlers once the source is cancelled, which ends this cycle.
            writer.setCancelHandler { close(self.master) }
        }

        /// Writes `bytes` after any that are pending.
        func send(_ bytes: [UInt8]) {
            lock.lock()
            defer { lock.unlock() }
            guard !stopped, !exited else { return }
            let idle = pending.isEmpty
            pending += bytes
            // With bytes pending, the write source is already waiting to write these after them.
            if idle { flush() }
        }

        /// Writes what the pty takes of `pending`, and runs the write source only while some is left. Call with
        /// `lock` held, before `stopped`.
        private func flush() {
            while !pending.isEmpty {
                let written = pending.withUnsafeBytes { write(master, $0.baseAddress, $0.count) }
                if written > 0 {
                    pending.removeFirst(written)
                } else if written < 0, errno == EINTR {
                    continue
                } else if written < 0, errno == EAGAIN {
                    break
                } else {
                    // The client has gone: nothing will read the rest.
                    pending.removeAll()
                }
            }
            if pending.isEmpty != writerSuspended {
                if pending.isEmpty { writer.suspend() } else { writer.resume() }
                writerSuspended = pending.isEmpty
            }
        }

        /// Drops what is pending and cancels both sources. Each source's cancel handler closes its descriptor, so
        /// neither watches a closed one.
        func stop() {
            lock.lock()
            defer { lock.unlock() }
            guard !stopped else { return }
            stopped = true
            pending.removeAll()
            reader?.cancel()
            writer.cancel()
            // A suspended source never runs its cancel handler, and must not be released suspended.
            if writerSuspended {
                writer.resume()
                writerSuspended = false
            }
        }
    }

    /// Starts a client for the Local Environment's publisher.
    static let start: TmuxControlClientStart = { invocation, environment, onLines, onExit in
        try ControlClient(binary: invocation.executable, arguments: invocation.arguments, environment: environment,
                          onLines: onLines, onExit: onExit)
    }

    /// Starts the client. `onLines` gets each chunk of complete output lines on a background queue, and `onExit`
    /// runs once on the main thread after the client has been reaped. Without `environment`, the client gets the
    /// app's own.
    convenience init(binary: String, arguments: [String], environment: [String: String]? = nil,
                     onLines: @escaping ([String]) -> Void, onExit: @escaping () -> Void) throws {
        var buffer = Data()
        try self.init(binary: binary, arguments: arguments, environment: environment, onBytes: { chunk in
            buffer.append(chunk)
            var lines: [String] = []
            while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                var line = buffer[buffer.startIndex..<newline]
                if line.last == UInt8(ascii: "\r") { line = line.dropLast() }
                lines.append(String(decoding: line, as: UTF8.self))
                buffer.removeSubrange(buffer.startIndex...newline)
            }
            if !lines.isEmpty { onLines(lines) }
        }, onEnd: {}, onExit: onExit)
    }

    /// Starts the client. `onBytes` gets its output as it comes, on a background queue, and `onEnd` runs there after
    /// the last of it. `onExit` runs as above. `keepsErrors` puts what the client writes to stderr in its output, such as
    /// why it could not attach.
    init(binary: String, arguments: [String], environment: [String: String]?, keepsErrors: Bool = false,
         onBytes: @escaping (Data) -> Void, onEnd: @escaping () -> Void, onExit: @escaping () -> Void) throws {
        let argv = ([binary] + arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        let envp = environment.map { $0.map { strdup("\($0.key)=\($0.value)") } + [nil] }
        defer { envp?.forEach { free($0) } }
        var master: Int32 = -1, output: Int32 = -1
        let errors: Int32 = keepsErrors ? 1 : 0
        let pid = envp.map { muxify_forkpty_exec(binary, argv, $0, errors, &master, &output) }
            ?? muxify_forkpty_exec(binary, argv, environ, errors, &master, &output)
        guard pid > 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        self.pid = pid
        for descriptor in [master, output] { _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK) }

        let queue = DispatchQueue(label: "muxify.tmux-events")
        let state = State(master: master, queue: queue)
        self.state = state
        reader = DispatchSource.makeReadSource(fileDescriptor: output, queue: queue)
        // What a full pipe holds.
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        reader.setEventHandler { [output] in
            let count = read(output, &chunk, chunk.count)
            guard count > 0 else {
                if count == 0 || (errno != EAGAIN && errno != EINTR) { state.stop() }
                return
            }
            onBytes(Data(chunk[..<count]))
        }
        reader.setCancelHandler { [output] in
            close(output)
            onEnd()
        }
        state.lock.lock()
        state.reader = reader
        state.lock.unlock()
        reader.resume()

        // The exit source keeps this client alive until it has reaped tmux.
        exitSource = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        exitSource.setEventHandler { [self] in
            if reap() { onExit() }
        }
        exitSource.resume()
        // A client that exited before the source was watching gets no event. The reader still reads what it said, to
        // the end, and then stops the state.
        if waitpid(pid, nil, WNOHANG) == pid {
            state.lock.lock()
            state.exited = true
            state.lock.unlock()
            exitSource.cancel()
            DispatchQueue.main.async(execute: onExit)
        }
    }

    var isRunning: Bool {
        state.lock.lock()
        defer { state.lock.unlock() }
        return !state.exited
    }

    /// Writes one command line to the client through the pty, after any line still pending. It never waits for the
    /// pty: what the pty does not take now, it takes when it can.
    func send(_ command: String) {
        state.send(Array((command + "\n").utf8))
    }

    /// Closing the master hangs the client up; the exit source then reaps it. What is pending is dropped.
    func stop() { state.stop() }

    /// True when this call reaped the client.
    private func reap() -> Bool {
        exitSource.cancel()
        state.lock.lock()
        guard !state.exited else { state.lock.unlock(); return false }
        state.exited = true
        state.lock.unlock()
        _ = waitpid(pid, nil, 0)
        return true
    }
}
