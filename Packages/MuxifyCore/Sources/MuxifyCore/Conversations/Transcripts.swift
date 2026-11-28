import Foundation

/// The folders in which the Agent CLIs keep their Transcripts. OpenCode keeps none: `opencode export` prints a
/// conversation.
public struct TranscriptRoots: Equatable, Sendable {
    public let claude: URL
    public let codex: URL
    public let pi: URL

    /// Honors CLAUDE_CONFIG_DIR and CODEX_HOME, as the CLIs do.
    public init(environment: [String: String], home: URL) {
        func folder(_ name: String) -> URL? { environment[name].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) } }
        claude = (folder("CLAUDE_CONFIG_DIR") ?? home.appendingPathComponent(".claude")).appendingPathComponent("projects")
        codex = (folder("CODEX_HOME") ?? home.appendingPathComponent(".codex")).appendingPathComponent("sessions")
        pi = home.appendingPathComponent(".pi/agent/sessions")
    }

    /// The folder that holds every Transcript of `kind`, at any depth.
    public func folder(for kind: AgentKind) -> URL? {
        switch kind {
        case .claude: return claude
        case .codex: return codex
        case .pi: return pi
        case .opencode: return nil
        }
    }

    /// The Transcript file of `conversation`. `recorded` is the path its Extension wrote on the Pane or in the report: it
    /// is used, with no walk of the folder, when it names a regular file whose name ends with the conversation id. Else
    /// the folder is walked, as for an older Extension. Nil when neither finds a file, or when the id is not safe to read.
    public func transcript(of conversation: AgentConversation, recorded: String?) -> URL? {
        guard conversation.hasSafeID, let root = folder(for: conversation.kind) else { return nil }
        let id = conversation.id
        let matches: (String) -> Bool
        switch conversation.kind {
        case .claude: matches = { $0 == id + ".jsonl" }
        case .codex: matches = { $0.hasSuffix("-\(id).jsonl") }
        case .pi: matches = { $0.hasSuffix("_\(id).jsonl") }
        case .opencode: return nil
        }
        if let recorded, !recorded.isEmpty {
            let file = URL(fileURLWithPath: recorded)
            var isFolder: ObjCBool = false
            if matches(file.lastPathComponent), FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder), !isFolder.boolValue {
                return file
            }
        }
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                                         options: [.skipsHiddenFiles]) else { return nil }
        for case let file as URL in files where matches(file.lastPathComponent) { return file }
        return nil
    }

    /// The kind whose folder holds `file`, through symlinks too.
    public func kind(ofTranscriptAt file: URL) -> AgentKind? {
        let transcript = Folder.local(file.path)
        return AgentKind.allCases.first { kind in
            folder(for: kind).map { Folder.local($0.path).contains(transcript) } ?? false
        }
    }
}

/// Reads a Transcript into Entries and Markers, numbered in the order of the conversation.
public enum TranscriptReader {
    /// Reads the file line by line. The Agent can be writing its last line, so a last line without a newline counts
    /// only when it is complete JSON. The sub-agents that its Entries started are found from the file's folder.
    public static func conversation(inFile file: URL, kind: AgentKind) throws -> Conversation {
        guard case .jsonLines(let decode) = TranscriptFormat.of(kind) else {
            return conversation(in: try Data(contentsOf: file), kind: kind)
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var lines = LineDecoder(decode: decode)
        var pending = Data()
        while let chunk = try handle.read(upToCount: 1 << 16), !chunk.isEmpty {
            pending.append(chunk)
            var start = pending.startIndex
            while let newline = pending[start...].firstIndex(of: 0x0A) {
                lines.append(pending[start..<newline])
                start = newline + 1
            }
            pending.removeSubrange(..<start)
        }
        lines.append(pending)
        let read = number(lines.items)
        let threads = SubagentThreads.find(startedBy: read.entries, kind: kind, transcript: file)
        guard !threads.isEmpty else { return read }
        return Conversation(entries: read.entries.map { entry in threads[entry.index].map(entry.starting) ?? entry }, markers: read.markers)
    }

    /// Reads a whole Transcript, or the output of `opencode export`. Data has no folder, so no Entry gets a thread.
    public static func conversation(in data: Data, kind: AgentKind) -> Conversation {
        switch TranscriptFormat.of(kind) {
        case .jsonLines(let decode):
            var lines = LineDecoder(decode: decode)
            for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) { lines.append(line) }
            return number(lines.items)
        case .document(let decode):
            guard let root = try? JSONSerialization.jsonObject(with: data) else { return Conversation(entries: [], markers: []) }
            return number(decode(root))
        }
    }

    private struct LineDecoder {
        let decode: ([String: Any], inout [String: String]) -> [TranscriptItem]
        var toolNames: [String: String] = [:]
        var items: [TranscriptItem] = []

        mutating func append(_ line: Data) {
            guard !line.isEmpty, let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
            items += decode(record, &toolNames)
        }
    }

    /// One pass gives each Entry its index and turn and each Marker the index of the Entry after it. A Marker that repeats
    /// the one before it, with no Entry between, is dropped, so that a Marker's `before` and kind name it.
    private static func number(_ items: [TranscriptItem]) -> Conversation {
        var entries: [Entry] = []
        var markers: [Marker] = []
        var turn = 0
        for item in items {
            switch item {
            case .turnStart:
                turn += 1
            case .marker(let kind):
                let marker = Marker(before: entries.count, kind: kind)
                if !markers.reversed().prefix(while: { $0.before == marker.before }).contains(marker) { markers.append(marker) }
            case .entry(let part):
                entries.append(Entry(index: entries.count, at: part.at, role: part.role, tool: part.tool, text: part.text, call: part.call,
                                     meta: part.meta, turn: turn))
            }
        }
        return Conversation(entries: entries, markers: markers)
    }
}
