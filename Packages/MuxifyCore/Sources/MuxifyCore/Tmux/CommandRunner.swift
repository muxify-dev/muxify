#if canImport(Darwin)
import Darwin
#endif
import Foundation

public struct CommandInvocation: Equatable {
    public let executable: String
    public let arguments: [String]

    public init(executable: String, arguments: [String]) {
        self.executable = executable
        self.arguments = arguments
    }

    public var commandLine: String { ([executable] + arguments).map(Tmux.shellQuote).joined(separator: " ") }
}

/// Owns finite subprocesses for one connection. Both pipes are drained in
/// parallel; cancellation and deadlines cannot strand the mutation queue.
public final class CommandRunner: @unchecked Sendable {
    private let lock = NSLock()
    private var processes: [Int32: Process] = [:]
    private var cancelled = false
    private let signal: (pid_t, Int32) -> Int32

    /// How long `run` waits for the exit after the deadline. SIGKILL follows SIGTERM by 0.25 s, so a process that the
    /// kernel can end has exited well within it.
    static let exitGrace: TimeInterval = 1

    public convenience init() { self.init(signal: kill) }

    /// `signal` sends the stop signals. A test passes one that does nothing to stand in for a process that the kernel holds.
    init(signal: @escaping (pid_t, Int32) -> Int32) { self.signal = signal }

    public func run(_ invocation: CommandInvocation, timeout: TimeInterval = 10, environment: [String: String]? = nil,
             directory: String? = nil, inputFile: URL? = nil) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: invocation.executable)
        process.arguments = invocation.arguments
        if let directory { process.currentDirectoryURL = URL(fileURLWithPath: directory) }
        // On macOS, explicitly assigning nil clears the child environment.
        // Leave the property untouched to inherit AppEnvironment's locale,
        // PATH, SSH_AUTH_SOCK and other process-level fixes.
        if let environment { process.environment = environment }
        let input = try inputFile.map { try FileHandle(forReadingFrom: $0) }
        defer { try? input?.close() }
        process.standardInput = input ?? FileHandle.nullDevice
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        lock.lock()
        guard !cancelled else { lock.unlock(); throw TmuxError.cancelled }
        let exit: ProcessExit
        do { exit = try process.start() } catch { lock.unlock(); throw error }
        processes[process.processIdentifier] = process
        lock.unlock()
        defer {
            lock.lock()
            processes[process.processIdentifier] = nil
            lock.unlock()
        }

        let output = CollectedData()
        let errors = CollectedData()
        let readers = DispatchGroup()
        for (pipe, result) in [(stdout, output), (stderr, errors)] {
            readers.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                result.set((try? pipe.fileHandleForReading.readToEnd()) ?? Data())
                readers.leave()
            }
        }
        let expired = CollectedData()
        let deadline = DispatchWorkItem {
            expired.set(Data([1]))
            self.terminate(process)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        guard let ended = exit.wait(timeout: timeout + Self.exitGrace) else {
            // SIGKILL did not end the process: it waits in the kernel, such as on a wedged terminal. The caller gets
            // the timeout now, and Process reaps the process if it ever exits.
            try? stdout.fileHandleForReading.close()
            try? stderr.fileHandleForReading.close()
            throw TmuxError.timedOut
        }
        deadline.cancel()

        // A descendant could retain a pipe even after its parent exits.
        let drained = readers.wait(timeout: .now() + 1) == .success
        try? stdout.fileHandleForReading.close()
        try? stderr.fileHandleForReading.close()
        if !expired.value.isEmpty || !drained { throw TmuxError.timedOut }
        lock.lock()
        let wasCancelled = cancelled
        lock.unlock()
        if wasCancelled { throw TmuxError.cancelled }
        guard ended.status == 0 else {
            throw TmuxError.failed(
                status: ended.status,
                stderr: String(decoding: errors.value, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        return String(decoding: output.value, as: UTF8.self)
    }

    public func cancel() {
        lock.lock()
        cancelled = true
        let running = Array(processes.values)
        lock.unlock()
        running.forEach(terminate)
    }

    /// Stops the process, and on macOS what it started: Process starts each command in a process group of its own, so
    /// the signal also reaches the git that a script runs without `exec`, which would otherwise run on after its shell.
    private func terminate(_ process: Process) {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        let target = getpgid(pid) == pid ? -pid : pid
        _ = signal(target, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.25) { [signal] in
            if process.isRunning { _ = signal(target, SIGKILL) }
        }
    }

    private final class CollectedData {
        private let lock = NSLock()
        private var data = Data()
        public var value: Data { lock.lock(); defer { lock.unlock() }; return data }
        public func set(_ value: Data) { lock.lock(); data = value; lock.unlock() }
    }
}
