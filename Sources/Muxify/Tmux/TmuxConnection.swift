import Foundation
import MuxifyCore

extension TmuxServer {
    /// The local server the app works on. A verify run's server starts without the user's tmux config: its
    /// hooks act on the app's clients and leave errors in the throwaway server's Panes.
    static let app: TmuxServer = {
        #if DEBUG
        if TestDriver.isRunning { return TmuxServer(configPath: "/dev/null") }
        #endif
        return .local
    }()
}

/// A Remote Environment's server for the requests that need no Topic record.
extension TmuxConnection: TmuxRunning {}

/// The tmux execution seam. Every operation captures this immutable target;
/// changing the active Environment never retargets work already in flight.
final class TmuxConnection: @unchecked Sendable {
    private let id = UUID()
    let remote: RemoteSSH?
    private let runner = CommandRunner()
    private let queue = DispatchQueue(label: "muxify.tmux.connection", qos: .userInitiated)
    private let attachmentQueue = DispatchQueue(label: "muxify.attachments", qos: .userInitiated)
    private let lock = NSLock()
    private var retired = false
    private var localMarker: (option: String, pid: Int, registered: Bool)?
    /// The App Window's Client marker option on this Mac, which its publisher's Listener follows; nil gives each
    /// replacement an option of its own.
    private let localMarkerOption: String?
    /// Runs a switch on the App Window's Listener, after its Colour Report; false when the switch runs here.
    private let switchOnListener: ((_ client: String, _ target: String) throws -> Bool)?
    /// Where the Terminal's command on this Mac writes its tmux Client's exit status, as a Remote Environment's writes
    /// SSH's: Ghostty's own is that of `login`.
    private let localExitFile: URL?
    /// The server on this Mac that the connection runs on: the app's, or a test's throwaway server.
    private let localServer: TmuxServer
    /// The master that `openMaster` started, and the input its session reads, while it runs.
    private var master: (process: Process, input: Pipe)?

    init(environment: RemoteEnvironment?, sshExecutable: String = "/usr/bin/ssh") throws {
        remote = try environment.map { try RemoteSSH(environment: $0, sshExecutable: sshExecutable) }
        localMarkerOption = nil
        switchOnListener = nil
        localExitFile = environment == nil ? Self.makeLocalExitFile() : nil
        localServer = .app
    }

    /// The connection to this Mac's server, `server`. `clientMarker` is the App Window's Client marker option.
    /// `switchOnListener` runs a `switchClient` on the App Window's Listener, as `EnvironmentPublisher.switchClient`
    /// does, and returns false when there is none.
    init(server: TmuxServer = .app, clientMarker: String? = nil,
         switchOnListener: ((_ client: String, _ target: String) throws -> Bool)? = nil) {
        localServer = server
        remote = nil
        localMarkerOption = clientMarker
        self.switchOnListener = switchOnListener
        localExitFile = Self.makeLocalExitFile()
    }

    private static func makeLocalExitFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("muxify-client-exit-\(UUID().uuidString)")
    }

    var isOnThisMac: Bool { remote == nil }

    func invocation(_ args: [String]) throws -> CommandInvocation {
        if let remote { return remote.command(args) }
        return try localServer.invocation(args)
    }

    /// Where native Panes get their tmux from: this server, or the remote one over its SSH master.
    @MainActor
    func paneSource(scheduler: any Scheduler) -> any PaneSource {
        let invocation = { [self] (args: [String]) in try self.invocation(args) }
        guard let remote else { return TmuxPaneSource(invocation: invocation, scheduler: scheduler) }
        return TmuxPaneSource(invocation: invocation, terminalInvocation: { remote.terminalChannel($0) },
                              marker: remote.markerOption, open: { [self] in try openMaster(onEnd: {}) }, scheduler: scheduler,
                              name: remote.environment.name)
    }

    func run(_ args: [String]) throws -> String {
        lock.lock()
        let stopped = retired
        lock.unlock()
        guard !stopped else { throw TmuxError.cancelled }
        return try runner.run(invocation(args))
    }

    /// Runs a view command on the tmux queue, in the order asked. `ownClient` is the Client that a command acting as
    /// a Client must still find at its tty; a Remote Environment's `RemoteSSH` checks that itself against its marker.
    func view(_ command: ViewCommand, ownClient: ViewCommandExecutor.Client?,
              completion: @escaping (Result<String, Error>) -> Void) {
        queue.async {
            let result = Result {
                try ViewCommandExecutor(ownClient: ownClient, run: self.run, switchOnListener: self.switchOnListener).run(command)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// Runs a /bin/sh `script` on the Environment's machine: over the SSH master for a Remote Environment, else here.
    /// Off the tmux queue, so a slow script never holds up tmux commands. Only the Sessions-only link's own reads (the
    /// Config, Session Paths, the Panes' command lines, an upload) and the Host CLI install chain run one.
    func runScript(_ script: String, arguments: [String], timeout: TimeInterval) throws -> String {
        try runScript(script, arguments: arguments, timeout: timeout, inputFile: nil)
    }

    func runScript(_ script: String, arguments: [String] = [], timeout: TimeInterval = 20, inputFile: URL? = nil) throws -> String {
        lock.lock()
        let stopped = retired
        lock.unlock()
        guard !stopped else { throw TmuxError.cancelled }
        let invocation = remote?.script(script, arguments: arguments)
            ?? CommandInvocation(executable: "/bin/sh", arguments: ["-c", script, "muxify"] + arguments)
        return try runner.run(invocation, timeout: timeout, inputFile: inputFile)
    }

    /// The processes on `terminals`, for `PaneCommandLines`. Nil when the read fails.
    func processes(on terminals: [String]) -> String? {
        isOnThisMac ? PaneProcesses.rows(on: terminals, runner: runner) : try? runScript(PaneCommandLines.script)
    }

    /// Resolve the actual Pane of this Client before the upload, independently
    /// of the Sidebar's polling snapshot. A slow upload never blocks tmux reads.
    func pasteAttachments(_ attachments: TerminalAttachments, client: String, ownClient: ViewCommandExecutor.Client? = nil,
                          completion: @escaping (Result<String, Error>) -> Void) {
        let executor = ViewCommandExecutor(ownClient: ownClient, run: run)
        queue.async {
            let target = Result { try executor.run(.clientPane(client: client)).trimmingCharacters(in: .newlines) }
            self.attachmentQueue.async {
                let result = Result {
                    defer { if !self.isOnThisMac { attachments.removeLocalCopy() } }
                    let pane = try target.get()
                    guard TerminalAttachments.isPane(pane) else { throw TmuxError.notReady }
                    var words: [String] = []
                    for item in attachments.items {
                        switch item {
                        case .text(let text): words.append(text)
                        case .file(let file):
                            let path = self.isOnThisMac
                                ? file.path
                                : try self.runScript(TerminalAttachments.uploadScript, arguments: [file.lastPathComponent],
                                                     timeout: 120, inputFile: file)
                            guard path.hasPrefix("/") else { throw TmuxError.notReady }
                            words.append(TerminalAttachments.word(forPath: path))
                        }
                    }
                    try executor.run(.paste(pane: pane, text: words.joined(separator: " ")))
                    return pane
                }
                DispatchQueue.main.async { completion(result) }
            }
        }
    }

    /// Serializes marker writes with removal, so a late registration cannot
    /// survive detach or retirement. Each replacement writes the App Window's option again, or one of its own.
    func updateLocalClient(_ client: TmuxClient?) {
        guard isOnThisMac else { return }
        queue.async {
            self.lock.lock()
            let stopped = self.retired
            self.lock.unlock()
            guard !stopped else { return }
            if self.localMarker?.pid == client?.pid, self.localMarker?.registered != false { return }
            if let marker = self.localMarker {
                do {
                    _ = try self.run(["set-option", "-su", marker.option])
                    self.localMarker = nil
                } catch {
                    Diagnostics.report("could not remove Client marker: \(error)")
                    return
                }
            }
            // The store passes only the App Window's own Client, which with native Panes is a control client.
            guard let client else { return }
            let option = self.localMarkerOption
                ?? ClientMarker.option(nonce: UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())
            let value = ([String(client.pid), client.name, NSHomeDirectory(), Tmux.hostName, "local"]
                + (client.isControl ? [ClientMarker.control] : [])).joined(separator: Tmux.separator)
            self.localMarker = (option, client.pid, false)
            do {
                _ = try self.run(["set-option", "-sq", option, value])
                self.localMarker = (option, client.pid, true)
            } catch { Diagnostics.report("could not register Client marker: \(error)") }
        }
    }

    /// Opens an SSH master with no Terminal (`RemoteSSH.masterInvocation`), unless a master answers already, and returns
    /// once one answers. It throws with SSH's last lines when the master ends first, or after `timeout`; `onEnd` runs
    /// when a master that answered ends before the connection retires. It blocks, so call it off the main thread.
    /// Nothing on this Mac.
    func openMaster(timeout: TimeInterval = 30, onEnd: @escaping @Sendable () -> Void) throws {
        guard let remote else { return }
        let checker = CommandRunner()
        func answers() -> Bool { (try? checker.run(remote.control("check"), timeout: 1)) != nil }
        if answers() { return }
        let invocation = remote.masterInvocation()
        let errorFile = remote.directory.appendingPathComponent("master-stderr")
        FileManager.default.createFile(atPath: errorFile.path, contents: nil)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: invocation.executable)
        process.arguments = invocation.arguments
        let input = Pipe()
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle(forWritingAtPath: errorFile.path)
        lock.lock()
        guard !retired else { lock.unlock(); throw TmuxError.cancelled }
        let earlier = master
        master = (process, input)
        lock.unlock()
        stop(earlier?.process)
        try process.run()
        // clock: a blocking wait for a real SSH process off the main thread, where the main actor's Scheduler cannot run.
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline, !answers() { // clock: the same wait's deadline.
            Thread.sleep(forTimeInterval: 0.2)
        }
        // Another master, such as an attach's, may answer on the socket: the connection then uses that one.
        if answers() {
            process.terminationHandler = { [weak self] _ in
                guard let self else { return }
                self.lock.lock()
                let current = !self.retired && self.master?.process === process
                self.lock.unlock()
                if current { onEnd() }
            }
            if !process.isRunning { process.terminationHandler = nil }
            return
        }
        let status = process.isRunning ? 255 : process.terminationStatus
        stop(process)
        let lines = ((try? String(contentsOf: errorFile, encoding: .utf8)) ?? "")
            .split(separator: "\n").suffix(3).joined(separator: "\n")
        throw TmuxError.failed(status: status, stderr: lines.isEmpty ? "the SSH connection did not open" : lines)
    }

    private func stop(_ process: Process?) {
        guard let process else { return }
        process.terminationHandler = nil
        if process.isRunning { process.terminate() }
    }

    func snapshot() throws -> TmuxSnapshot {
        guard let remote else { return stamped(try localServer.snapshot(using: run)) }
        guard (try? runner.run(remote.control("check"), timeout: 1)) != nil else { throw TmuxError.notReady }
        let marker = try run(["show-option", "-sqv", remote.markerOption])
            .trimmingCharacters(in: .newlines).components(separatedBy: Tmux.separator)
        let control = marker.count == 6 && marker[5] == ClientMarker.control
        guard marker.count == (control ? 6 : 5), marker[4] == "remote", let pid = Int(marker[0]), !marker[1].isEmpty
        else { throw TmuxError.notReady }
        var snapshot = try Tmux.readSnapshot(using: run)
        guard let client = snapshot.clients.first(where: { $0.pid == pid && $0.name == marker[1] && $0.isControl == control }) else {
            throw TmuxError.notReady
        }
        snapshot.ownClientTTY = client.name
        snapshot.stampHost(home: marker[2], hostName: marker[3])
        return stamped(snapshot)
    }

    /// `value` with each Window stamped as this connection's, as a read through it stamps them.
    func stamped(_ value: TmuxSnapshot) -> TmuxSnapshot {
        var snapshot = value
        for index in snapshot.windows.indices {
            snapshot.windows[index].sourceID = "\(id.uuidString):\(snapshot.serverID ?? "")"
        }
        return snapshot
    }

    var closedSnapshot: TmuxSnapshot? { remote?.closedSnapshot.map(stamped) }

    /// The inventory of a Remote Environment whose native Panes' Client ended, with nil when it does not answer.
    func readClosedSnapshot(_ completion: @escaping @MainActor (TmuxSnapshot?) -> Void) {
        queue.async { [self] in
            let text = remote.flatMap { try? runner.run($0.closingInvocation()) }
            let snapshot = text.flatMap { remote?.snapshot(reported: $0) }.map(stamped)
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(snapshot) } }
        }
    }

    func terminalCommand(_ args: [String], target: String? = nil, picksLatestSession: Bool = true,
                         newSession: RemoteSSH.NewSession? = nil, hidesStatusLine: Bool = false) throws -> String {
        if let remote {
            return remote.terminalCommand(target: target, picksLatestSession: picksLatestSession, newSession: newSession,
                                          hidesStatusLine: hidesStatusLine)
        }
        var tmux = try invocation(args).commandLine
        if hidesStatusLine {
            // The Client lists itself as a Muxify Terminal and sets the hooks before it attaches, so no frame shows
            // tmux's status line (`TmuxStatusLine`, ADR 0104). With `exec`, the shell's pid is the Client's.
            let setup = TmuxStatusLine.attachSetup(tmux: try invocation([]).commandLine)
            tmux = CommandInvocation(executable: "/bin/sh", arguments: ["-c", "\(setup)\nexec \(tmux)"]).commandLine
        }
        guard let localExitFile else { return tmux }
        try? FileManager.default.removeItem(at: localExitFile)
        let script = """
        \(tmux)
        status=$?
        printf '%s\\n' "$status" > \(Tmux.shellQuote(localExitFile.path))
        exit "$status"
        """
        return CommandInvocation(executable: "/bin/bash", arguments: ["-c", script]).commandLine
    }

    /// The exit status of the last Terminal's tmux Client on this Mac, once it exited: 0 after its Session ended or
    /// it detached, 1 after the server was killed.
    var localClientExitStatus: Int? {
        localExitFile.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// Cancel old operations immediately. Flush only idempotent edits and Browser state,
    /// then close our master (never the remote tmux server). Called off-main.
    func retire(flushing commands: [[String]] = [], edits: [TabReplica.Batch] = []) {
        lock.lock()
        guard !retired else { lock.unlock(); return }
        retired = true
        lock.unlock()
        runner.cancel()
        // Drain a registration that was already running before cancellation.
        let localOption = queue.sync { localMarker?.option }
        let finalRunner = CommandRunner()
        let masterAvailable = remote.map { (try? finalRunner.run($0.control("check"), timeout: 1)) != nil } ?? true
        if masterAvailable {
            let editor = WindowTabEditor { try finalRunner.run(self.invocation($0), timeout: 2) }
            for batch in edits { _ = try? editor.apply(batch.edits, to: batch.window) }
            var flush = commands
            if let localOption { flush.append(["set-option", "-su", localOption]) }
            if let remote { flush.append(["set-option", "-su", remote.markerOption]) }
            if !flush.isEmpty, let invocation = try? invocation(Array(flush.joined(separator: [";"]))) {
                _ = try? finalRunner.run(invocation, timeout: 2)
            }
        }
        if let remote { _ = try? finalRunner.run(remote.control("exit"), timeout: 1) }
        lock.lock()
        let master = self.master
        self.master = nil
        lock.unlock()
        stop(master?.process)
    }

    func cleanup() {
        remote?.cleanup()
        if let localExitFile { try? FileManager.default.removeItem(at: localExitFile) }
    }
}

extension TmuxConnection: ScriptRunning {}
