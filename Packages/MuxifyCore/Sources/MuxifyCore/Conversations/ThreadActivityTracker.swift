import Foundation

/// Follows the Transcript of each running sub-agent of one conversation, reading only the bytes that came since the last
/// look, and says which thread's activity changed. A thread that stops running is let go: its last activity is not
/// repeated, and the Transcript is read no more.
struct ThreadActivityTracker {
    private struct Follow {
        var decoder: TranscriptDecoder
        var offset: UInt64 = 0
    }

    private var follows: [String: Follow] = [:]
    private var known: [String: ThreadActivity] = [:]
    private var order: [String] = []

    /// The activity of each running thread that has a Transcript file, in the order the threads started.
    var current: [ThreadActivity] { order.compactMap { known[$0] } }

    /// Reads what the running threads' files gained. Gives the activities that are new or changed.
    mutating func update(running: [ThreadRef], files: [String: URL], kind: AgentKind) -> [ThreadActivity] {
        let ids = Set(running.map(\.id))
        for id in follows.keys where !ids.contains(id) { follows[id] = nil }
        for id in known.keys where !ids.contains(id) { known[id] = nil }
        order = running.map(\.id)
        var changed: [ThreadActivity] = []
        for thread in running {
            guard let file = files[thread.id], let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size]) as? UInt64 else { continue }
            var follow = follows[thread.id] ?? Follow(decoder: TranscriptDecoder(kind: kind))
            if size < follow.offset { follow = Follow(decoder: TranscriptDecoder(kind: kind)) }
            let grew = size > follow.offset
            if grew { Self.read(file, into: &follow) }
            follows[thread.id] = follow
            guard grew || known[thread.id] == nil else { continue }
            let activity = ThreadActivity(thread: thread.id, entries: follow.decoder.entries)
            if known[thread.id] != activity {
                known[thread.id] = activity
                changed.append(activity)
            }
        }
        return changed
    }

    private static func read(_ file: URL, into follow: inout Follow) {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return }
        defer { try? handle.close() }
        do {
            try handle.seek(toOffset: follow.offset)
            while let chunk = try handle.read(upToCount: 1 << 16), !chunk.isEmpty {
                follow.decoder.append(chunk)
                follow.offset += UInt64(chunk.count)
            }
        } catch {
            return
        }
        follow.decoder.append(Data(), endOfInput: true)
    }
}
