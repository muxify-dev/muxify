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
    /// Guards what follows it.
    private let condition = NSCondition()
    private var waiting: [Data] = []
    private var backlog = 0
    private var closed = false
    private var reading = false

    init(onInput: @escaping (Data) -> Void) {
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

    func write(_ bytes: Data) {
        condition.lock()
        if !closed, !bytes.isEmpty {
            waiting.append(bytes)
            backlog += bytes.count
            condition.broadcast()
        }
        condition.unlock()
        wait { backlog > Self.backlogLimit }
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
        while !closed {
            guard !waiting.isEmpty else {
                condition.wait()
                continue
            }
            let bytes = waiting.removeFirst()
            var start = bytes.startIndex
            while start < bytes.endIndex, !closed {
                let slice = bytes[start..<min(start + Self.sliceBytes, bytes.endIndex)]
                condition.unlock()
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
        }
        reading = false
        condition.broadcast()
        condition.unlock()
    }

    private func received(_ data: Data) {
        DispatchQueue.main.async { [self] in
            // Only the main thread sets `closed`, so it reads it without the lock.
            if !closed { onInput(data) }
        }
    }
}
