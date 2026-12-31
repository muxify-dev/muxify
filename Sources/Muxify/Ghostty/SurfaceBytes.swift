import Foundation
import GhosttyKit

/// The bytes of a Surface that runs no program, in both directions.
///
/// Output goes to libghostty on a thread of its own, as a program's output does: while it reads the bytes, Ghostty can
/// wait for the app to take its messages, which only the main thread does. So the main thread never gives the bytes to
/// Ghostty itself, and where it waits for the thread, it takes the messages meanwhile. `write` and `close` are for the
/// main thread.
final class SurfaceBytes: @unchecked Sendable {
    /// `write` waits while more than this is not read yet, so a flood stays with its sender.
    static let backlogLimit = 1 << 20
    /// The most that Ghostty reads in one hold of its lock, between which the Surface draws and can close.
    private static let sliceBytes = 16 * 1024

    private let onInput: (Data) -> Void
    private let recorder: PaneRecorder?
    /// Guards what follows it.
    private let condition = NSCondition()
    /// `sized` marks a screen, which waits until the terminal has the view's grid.
    private var waiting: [(bytes: Data, sized: Bool, since: TimeInterval, done: @MainActor () -> Void)] = []
    /// The grid that the view asked Ghostty for, and the one that the terminal last reported.
    private var asked: Grid?
    private var reported: Grid?
    private var backlog = 0
    private var closed = false
    private var reading = false

    private struct Grid: Equatable {
        let rows: Int
        let columns: Int
    }

    /// The view's grid changed. The terminal takes it later, on the Surface's IO thread.
    func resized(rows: Int, columns: Int) {
        recorder?.record(.resized(columns: columns, rows: rows))
        condition.lock()
        let grid = Grid(rows: rows, columns: columns)
        // A report of an earlier grid says nothing about this one.
        if grid != asked { reported = nil }
        asked = grid
        condition.broadcast()
        condition.unlock()
    }

    init(recorder: PaneRecorder? = nil, onInput: @escaping (Data) -> Void) {
        self.recorder = recorder
        self.onInput = onInput
    }

    /// A Surface whose program is the app. The caller keeps `self` until it has freed the Surface.
    func makeSurface(_ app: ghostty_app_t, _ config: ghostty_surface_config_s) -> ghostty_surface_t? {
        var config = config
        config.receive_userdata = Unmanaged.passUnretained(self).toOpaque()
        // On the Surface's IO thread.
        config.receive_buffer = { userdata, bytes, count in
            guard let userdata, let bytes else { return }
            Unmanaged<SurfaceBytes>.fromOpaque(userdata).takeUnretainedValue().received(Data(bytes: bytes, count: count))
        }
        guard let surface = ghostty_surface_new(app, &config) else { return nil }
        reading = true
        let thread = Thread { self.read(into: surface) }
        thread.name = "muxify.surface-bytes"
        thread.qualityOfService = .userInteractive
        // Ghostty's parser gets more than the 512 KB of a secondary thread's stack on its own threads.
        thread.stackSize = 8 << 20
        thread.start()
        return surface
    }

    /// With `sized`, the bytes wait until the terminal has the view's grid. They must start with a full reset. `done`
    /// runs once Ghostty has read them.
    func write(_ bytes: Data, sized: Bool = false, done: @escaping @MainActor () -> Void = {}) {
        condition.lock()
        if !closed, !bytes.isEmpty {
            waiting.append((bytes, sized, recorder?.now() ?? 0, done))
            backlog += bytes.count
            condition.broadcast()
        }
        condition.unlock()
        wait { backlog > Self.backlogLimit }
    }

    /// Runs `done` once Ghostty has read all that it got before. After `close()` it never runs.
    func afterOutput(_ done: @escaping @MainActor () -> Void) {
        condition.lock()
        if !closed {
            waiting.append((Data(), false, recorder?.now() ?? 0, done))
            condition.broadcast()
        }
        condition.unlock()
    }

    /// Drops what is not read yet, and returns when the thread is out of the Surface, which can then be freed.
    func close() {
        condition.lock()
        closed = true
        waiting = []
        backlog = 0
        condition.broadcast()
        condition.unlock()
        wait { reading }
    }

    private func wait(while busy: () -> Bool) {
        condition.lock()
        defer { condition.unlock() }
        while busy() {
            // clock: a wait for the thread, which holds this thread; a test cannot run it ahead.
            if condition.wait(until: Date(timeIntervalSinceNow: 0.001)) { continue }
            condition.unlock()
            GhosttyRuntime.shared.tick()
            condition.lock()
        }
    }

    private func read(into surface: ghostty_surface_t) {
        condition.lock()
        var reports = false
        while !closed {
            guard let next = waiting.first else {
                condition.wait()
                continue
            }
            if next.sized, let asked, asked != reported {
                if reports {
                    condition.wait()
                } else {
                    // Mode 2048: the terminal says its size now, and after each resize.
                    reports = true
                    feed("\u{1b}[?2048h", to: surface)
                }
                continue
            }
            if reports {
                reports = false
                feed("\u{1b}[?2048l", to: surface)
                continue
            }
            let bytes = next.bytes
            waiting.removeFirst()
            var start = bytes.startIndex
            while start < bytes.endIndex, !closed {
                let slice = bytes[start..<min(start + Self.sliceBytes, bytes.endIndex)]
                condition.unlock()
                recorder?.record(.ghostty(slice))
                autoreleasepool {
                    slice.withUnsafeBytes { raw in
                        ghostty_surface_write_buffer(surface, raw.bindMemory(to: UInt8.self).baseAddress, UInt(raw.count))
                    }
                }
                condition.lock()
                start = slice.endIndex
                if !closed { backlog -= slice.count }
                condition.broadcast()
            }
            if !bytes.isEmpty { recorder?.ghosttyRead(since: next.since) }
            DispatchQueue.main.async { [self] in
                // Only the main thread sets `closed`, so it reads it without the lock.
                if !closed { next.done() }
            }
        }
        reading = false
        condition.broadcast()
        condition.unlock()
    }

    /// Gives the terminal the app's own bytes, between those of the output. Called with the lock held.
    private func feed(_ text: String, to surface: ghostty_surface_t) {
        condition.unlock()
        recorder?.record(.ghostty(Data(text.utf8)))
        autoreleasepool {
            Array(text.utf8).withUnsafeBufferPointer { ghostty_surface_write_buffer(surface, $0.baseAddress, UInt($0.count)) }
        }
        condition.lock()
    }

    private func received(_ data: Data) {
        // A size report, `CSI 48 ; rows ; columns ; height ; width t`, is for `read`: no program asked this terminal.
        if data.starts(with: Data("\u{1b}[48;".utf8)), data.last == UInt8(ascii: "t") {
            let fields = String(decoding: data.dropFirst(5), as: UTF8.self).split(separator: ";")
            if fields.count == 4, let rows = Int(fields[0]), let columns = Int(fields[1]) {
                condition.lock()
                reported = Grid(rows: rows, columns: columns)
                condition.broadcast()
                condition.unlock()
                return
            }
        }
        DispatchQueue.main.async { [self] in
            // Only the main thread sets `closed`, so it reads it without the lock.
            if !closed { onInput(data) }
        }
    }
}
