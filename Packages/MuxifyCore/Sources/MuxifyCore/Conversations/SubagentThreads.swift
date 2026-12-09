import Foundation

/// A sub-agent that `SubagentThreads` found: its thread, the call that started it, and its own Transcript file.
struct FoundThread: Equatable {
    let ref: ThreadRef
    /// The id of the call that started it, in its parent's Transcript.
    let call: String
    /// The sub-agent whose Transcript holds the call. Nil when the followed Transcript holds it.
    let parent: String?
    /// The kind of sub-agent that the call asked for, else the Agent's name.
    let name: String
    let file: URL
}

/// Finds the sub-agent conversation that each tool call of a Transcript started. The vendors keep the link outside the
/// Transcript's records, so this reads the folder around the file. It remembers what it read, so asking again as the
/// Transcript grows costs a folder listing, not a read of every file.
struct SubagentThreads {
    private let kind: AgentKind
    private let transcript: URL
    /// Claude Code: the `.meta.json` files read, and the thread that each gave, by the call that started it.
    private var readMetas: Set<String> = []
    private var byCall: [String: ThreadRef] = [:]
    /// Each sub-agent found, in the order found. For Claude Code, every sub-agent of the session at every depth.
    private(set) var found: [FoundThread] = []
    /// Codex: the parent's id, and the `session_meta` of each rollout that was read, which never changes.
    private var parentID: String?
    private var rolloutMetas: [URL: [String: Any]] = [:]

    init(kind: AgentKind, transcript: URL) {
        self.kind = kind
        self.transcript = transcript
    }

    /// Claude Code keeps every sub-agent of a session, at any depth, in one folder: `<session>/subagents/`, beside the
    /// session's `<session>.jsonl`. A sub-agent's own Transcript, `<session>/subagents/agent-<id>.jsonl`, is in it.
    static func claudeFolder(of transcript: URL) -> URL {
        isClaudeThread(transcript) ? transcript.deletingLastPathComponent()
            : transcript.deletingPathExtension().appendingPathComponent("subagents")
    }

    /// The file is a Claude sub-agent's own Transcript, not a session's.
    static func isClaudeThread(_ file: URL) -> Bool {
        file.deletingLastPathComponent().lastPathComponent == "subagents" && file.lastPathComponent.hasPrefix("agent-")
    }

    /// The threads of each of `entries` that starts some and has none yet, by Entry index.
    mutating func find(startedBy entries: [Entry]) -> [Int: [ThreadRef]] {
        let calls = entries.filter { $0.role == .toolCall && $0.threads.isEmpty }
        switch kind {
        case .claude: return claude(calls)
        case .codex: return codex(calls)
        case .pi, .opencode, .named: return [:]
        }
    }

    /// Reads the `.meta.json` files that came since the last look. For Claude Code only: a Codex sub-agent is found from
    /// its call.
    mutating func scan() {
        guard kind == .claude else { return }
        let folder = Self.claudeFolder(of: transcript)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names.sorted() where name.hasPrefix("agent-") && name.hasSuffix(".meta.json") && !readMetas.contains(name) {
            // A file that is half written does not parse yet, and is read again.
            guard let data = FileManager.default.contents(atPath: folder.appendingPathComponent(name).path),
                  let meta = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let call = meta["toolUseId"] as? String else { continue }
            readMetas.insert(name)
            let id = String(name.dropFirst("agent-".count).dropLast(".meta.json".count))
            let ref = ThreadRef(id: id, kind: .claude, title: meta["description"] as? String ?? "")
            byCall[call] = ref
            found.append(FoundThread(ref: ref, call: call, parent: meta["parentAgentId"] as? String,
                                     name: meta["agentType"] as? String ?? AgentKind.claude.displayName,
                                     file: folder.appendingPathComponent("agent-\(id).jsonl")))
        }
    }

    /// `<session>/subagents/agent-<id>.meta.json` holds `toolUseId`, the call that started the sub-agent, its
    /// `description`, its `agentType` and, for a sub-agent that another one started, `parentAgentId`. It exists while the
    /// sub-agent runs, when the parent's tool result does not name the agent yet. The call is unique, so a sub-agent's own
    /// Transcript finds the sub-agents that it started from the same folder.
    private mutating func claude(_ calls: [Entry]) -> [Int: [ThreadRef]] {
        guard !calls.isEmpty else { return [:] }
        scan()
        guard !byCall.isEmpty else { return [:] }
        return Dictionary(uniqueKeysWithValues: calls.compactMap { entry in
            entry.call.flatMap { byCall[$0] }.map { (entry.index, [$0]) }
        })
    }

    /// The parent's `spawn_agent` call names the child only by `task_name`. The child's rollout starts with a
    /// `session_meta` that has its `id`, its `parent_thread_id` and its `agent_path`, `/root/<task_name>`. A child never
    /// starts before its parent, so the scan covers the parent's day and the days after it.
    private mutating func codex(_ calls: [Entry]) -> [Int: [ThreadRef]] {
        let spawns: [(index: Int, call: String?, name: String)] = calls.compactMap { entry in
            guard entry.tool == "spawn_agent",
                  let input = try? JSONSerialization.jsonObject(with: Data(entry.text.utf8)) as? [String: Any],
                  let task = input["task_name"] as? String, let name = task.split(separator: "/").last else { return nil }
            return (entry.index, entry.call, String(name))
        }
        guard !spawns.isEmpty else { return [:] }
        if parentID == nil { parentID = sessionMeta(of: transcript)?["id"] as? String }
        guard let parent = parentID else { return [:] }
        var unclaimed = spawns
        var found: [Int: [ThreadRef]] = [:]
        for rollout in Self.rollouts(from: transcript) {
            guard let meta = cachedSessionMeta(of: rollout), meta["parent_thread_id"] as? String == parent,
                  let id = meta["id"] as? String, let path = meta["agent_path"] as? String,
                  let name = path.split(separator: "/").last.map(String.init),
                  let spawn = unclaimed.firstIndex(where: { $0.name == name }) else { continue }
            let ref = ThreadRef(id: id, kind: .codex, title: name)
            found[unclaimed[spawn].index] = [ref]
            if let call = unclaimed[spawn].call {
                self.found.append(FoundThread(ref: ref, call: call, parent: nil, name: AgentKind.codex.displayName, file: rollout))
            }
            unclaimed.remove(at: spawn)
            if unclaimed.isEmpty { break }
        }
        return found
    }

    /// A rollout's first record is read once, when it holds a `session_meta`: a rollout that is just begun is read again.
    private mutating func cachedSessionMeta(of rollout: URL) -> [String: Any]? {
        if let known = rolloutMetas[rollout] { return known }
        let meta = sessionMeta(of: rollout)
        rolloutMetas[rollout] = meta
        return meta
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
    private func sessionMeta(of rollout: URL) -> [String: Any]? {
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
