import Foundation

/// Finds the sub-agent conversation that each tool call of a Transcript started. The vendors keep the link outside the
/// Transcript's records, so this reads the folder around the file.
enum SubagentThreads {
    /// The thread of each Entry that starts one, by Entry index.
    static func find(startedBy entries: [Entry], kind: AgentKind, transcript: URL) -> [Int: ThreadRef] {
        switch kind {
        case .claude: return claude(entries, transcript)
        case .codex: return codex(entries, transcript)
        case .pi, .opencode: return [:]
        }
    }

    /// `<session>/subagents/agent-<id>.meta.json` holds `toolUseId`, the call that started the sub-agent, and its
    /// `description`. It exists while the sub-agent runs, when the parent's tool result does not name the agent yet.
    private static func claude(_ entries: [Entry], _ transcript: URL) -> [Int: ThreadRef] {
        let folder = transcript.deletingPathExtension().appendingPathComponent("subagents")
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [:] }
        var byCall: [String: ThreadRef] = [:]
        for name in names where name.hasPrefix("agent-") && name.hasSuffix(".meta.json") {
            guard let data = FileManager.default.contents(atPath: folder.appendingPathComponent(name).path),
                  let meta = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let call = meta["toolUseId"] as? String else { continue }
            let id = String(name.dropFirst("agent-".count).dropLast(".meta.json".count))
            byCall[call] = ThreadRef(id: id, kind: .claude, title: meta["description"] as? String ?? "")
        }
        guard !byCall.isEmpty else { return [:] }
        return Dictionary(uniqueKeysWithValues: entries.compactMap { entry in
            guard entry.role == .toolCall, let thread = entry.call.flatMap({ byCall[$0] }) else { return nil }
            return (entry.index, thread)
        })
    }

    /// The parent's `spawn_agent` call names the child only by `task_name`. The child's rollout starts with a
    /// `session_meta` that has its `id`, its `parent_thread_id` and its `agent_path`, `/root/<task_name>`. A child never
    /// starts before its parent, so the scan covers the parent's day and the days after it.
    private static func codex(_ entries: [Entry], _ transcript: URL) -> [Int: ThreadRef] {
        let spawns: [(index: Int, name: String)] = entries.compactMap { entry in
            guard entry.role == .toolCall, entry.tool == "spawn_agent",
                  let input = try? JSONSerialization.jsonObject(with: Data(entry.text.utf8)) as? [String: Any],
                  let task = input["task_name"] as? String, let name = task.split(separator: "/").last else { return nil }
            return (entry.index, String(name))
        }
        guard !spawns.isEmpty, let parent = sessionMeta(of: transcript)?["id"] as? String else { return [:] }
        var unclaimed = spawns
        var found: [Int: ThreadRef] = [:]
        for rollout in rollouts(from: transcript) {
            guard let meta = sessionMeta(of: rollout), meta["parent_thread_id"] as? String == parent,
                  let id = meta["id"] as? String, let path = meta["agent_path"] as? String,
                  let name = path.split(separator: "/").last.map(String.init),
                  let spawn = unclaimed.firstIndex(where: { $0.name == name }) else { continue }
            found[unclaimed[spawn].index] = ThreadRef(id: id, kind: .codex, title: name)
            unclaimed.remove(at: spawn)
            if unclaimed.isEmpty { break }
        }
        return found
    }

    /// The rollouts in the transcript's day folder from the transcript on, then in each later day folder, oldest first.
    /// A folder outside `<year>/<month>/<day>` has only its own rollouts.
    private static func rollouts(from transcript: URL) -> [URL] {
        let fileManager = FileManager.default
        let day = transcript.deletingLastPathComponent()
        func names(_ folder: URL) -> [String] { ((try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
        func list(_ folder: URL, after first: String? = nil) -> [URL] {
            names(folder).filter { $0.hasPrefix("rollout-") && $0.hasSuffix(".jsonl") && $0 >= (first ?? "") }
                .map { folder.appendingPathComponent($0) }
        }
        let own = list(day, after: transcript.lastPathComponent)
        let month = day.deletingLastPathComponent(), year = month.deletingLastPathComponent()
        let root = year.deletingLastPathComponent()
        guard let d = Int(day.lastPathComponent), let m = Int(month.lastPathComponent), let y = Int(year.lastPathComponent) else { return own }
        var later: [URL] = []
        for yearName in names(root) {
            guard let yy = Int(yearName), yy >= y else { continue }
            let yearFolder = root.appendingPathComponent(yearName)
            for monthName in names(yearFolder) {
                guard let mm = Int(monthName), (yy, mm) >= (y, m) else { continue }
                let monthFolder = yearFolder.appendingPathComponent(monthName)
                for dayName in names(monthFolder) {
                    guard let dd = Int(dayName), (yy, mm, dd) > (y, m, d) else { continue }
                    later += list(monthFolder.appendingPathComponent(dayName))
                }
            }
        }
        return own + later
    }

    /// The payload of the first record of a Codex rollout, which is its `session_meta`.
    private static func sessionMeta(of rollout: URL) -> [String: Any]? {
        guard let handle = try? FileHandle(forReadingFrom: rollout) else { return nil }
        defer { try? handle.close() }
        var line = Data()
        while let chunk = try? handle.read(upToCount: 1 << 14), !chunk.isEmpty {
            if let newline = chunk.firstIndex(of: 0x0A) {
                line.append(chunk[..<newline])
                break
            }
            line.append(chunk)
        }
        let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
        guard record?["type"] as? String == "session_meta" else { return nil }
        return record?["payload"] as? [String: Any]
    }
}
