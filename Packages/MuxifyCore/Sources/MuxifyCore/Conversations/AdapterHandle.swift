import Foundation

/// The operating system's process of a Chat Adapter: its lines out, its log lines, and its end, all on the `queue` that the
/// owner names. It starts the program with no shell, through `env`, so that the program is found on the `PATH`.
final class AdapterHandle: @unchecked Sendable {
    enum Status: Equatable {
        case exited(Int32)
        case signaled(Int32)
        case couldNotStart(String)
    }

    struct Listener {
        /// A line of the standard output, with no newline.
        var line: (Data) -> Void
        /// The standard output has a line longer than `AdapterWire.maxLineBytes`. Nothing more of it is read.
        var oversize: () -> Void
        /// A line of the standard error.
        var stderr: (String) -> Void
        /// The process has exited and its standard output is read to the end: the last call.
        var ended: (Status) -> Void
    }

    var listener: Listener?
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let errors = Pipe()
    private let queue: DispatchQueue
    private let writes = DispatchQueue(label: "dev.muxify.chat-adapter-input")
    /// `writes` guards it. Each use of the input's handle runs on `writes`, after this check: `fileDescriptor` on a
    /// closed handle raises an exception that ends the process, and a descriptor read before the close could name
    /// another file by the time the write runs.
    private var inputClosed = false
    // `queue` guards these.
    private var exit: Status?
    private var outputRead = false
    private var finished = false

    init(argv: [String], environment: [String: String], directory: URL, queue: DispatchQueue) {
        self.queue = queue
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = argv
        process.environment = environment
        process.currentDirectoryURL = directory
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
    }

    /// Whether the process has exited. On `queue`.
    var hasExited: Bool { exit != nil }

    /// Starts the process and the reads of its output. A program that cannot start ends at once, with `couldNotStart`.
    func begin() {
        process.terminationHandler = { [self] process in
            let status: Status = process.terminationReason == .uncaughtSignal ? .signaled(process.terminationStatus) : .exited(process.terminationStatus)
            queue.async {
                self.exit = status
                self.finishIfDone()
            }
        }
        do {
            try process.run()
        } catch {
            queue.async {
                self.exit = .couldNotStart("\(error)")
                self.outputRead = true
                self.finishIfDone()
            }
            return
        }
        // The child holds the other ends: with ours open too, the reads would never see the end of the file.
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
        try? errors.fileHandleForWriting.close()
        ignoreBrokenPipes(on: input.fileHandleForWriting.fileDescriptor)
        let outFD = output.fileHandleForReading.fileDescriptor
        let errFD = errors.fileHandleForReading.fileDescriptor
        Thread.detachNewThread { [self] in
            readLines(from: outFD, limit: AdapterWire.maxLineBytes, onOversize: { queue.async { self.listener?.oversize() } }) { line in
                queue.async { self.listener?.line(line) }
            }
            queue.async {
                self.outputRead = true
                self.finishIfDone()
            }
        }
        Thread.detachNewThread { [self] in
            readLines(from: errFD, limit: 64 * 1024, onOversize: {}) { line in
                let text = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                queue.async { self.listener?.stderr(text) }
            }
        }
    }

    /// Writes `line` to the input, or drops it once the input is closed.
    func write(_ line: Data) {
        writes.async { [self] in
            guard !inputClosed else { return }
            _ = writeAll(line, to: input.fileHandleForWriting.fileDescriptor)
        }
    }

    func closeInput() {
        writes.async { [self] in
            guard !inputClosed else { return }
            inputClosed = true
            try? input.fileHandleForWriting.close()
        }
    }

    func terminate() {
        guard process.isRunning else { return }
        Foundation.kill(process.processIdentifier, SIGTERM)
    }

    func kill() {
        guard process.isRunning else { return }
        Foundation.kill(process.processIdentifier, SIGKILL)
    }

    private func finishIfDone() {
        guard !finished, let exit, outputRead else { return }
        finished = true
        // The read ends stay open: a reader thread may still block on one, as when a child of the Adapter keeps its
        // standard error. Each thread holds this handle, so the pipes close when the last thread is done.
        let listener = listener
        self.listener = nil
        listener?.ended(exit)
    }

    /// Reads `descriptor` to its end and gives each line. A line over `limit` bytes is reported once and then dropped with the
    /// rest of the input.
    private func readLines(from descriptor: Int32, limit: Int, onOversize: () -> Void, _ line: (Data) -> Void) {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        var dropping = false
        while true {
            let count = read(descriptor, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return }
            if dropping { continue }
            buffer.append(chunk, count: count)
            var start = buffer.startIndex
            while let newline = buffer[start...].firstIndex(of: 0x0A) {
                let found = buffer[start..<newline]
                if found.count > limit { break }
                line(Data(found))
                start = newline + 1
            }
            buffer.removeSubrange(..<start)
            if buffer.count > limit {
                dropping = true
                buffer = Data()
                onOversize()
            }
        }
    }
}
