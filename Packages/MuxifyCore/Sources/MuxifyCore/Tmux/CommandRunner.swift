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

    public init() {}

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
            Self.terminate(process)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        let ended = exit.wait()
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
        running.forEach(Self.terminate)
    }

    /// Stops the process, and on macOS what it started: Process starts each command in a process group of its own, so
    /// the signal also reaches the git that a script runs without `exec`, which would otherwise run on after its shell.
    private static func terminate(_ process: Process) {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        let target = getpgid(pid) == pid ? -pid : pid
        kill(target, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.25) {
            if process.isRunning { kill(target, SIGKILL) }
        }
    }

    private final class CollectedData {
        private let lock = NSLock()
        private var data = Data()
        public var value: Data { lock.lock(); defer { lock.unlock() }; return data }
        public func set(_ value: Data) { lock.lock(); data = value; lock.unlock() }
    }
}
