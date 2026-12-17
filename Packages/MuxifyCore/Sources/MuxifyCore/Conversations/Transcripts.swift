import Foundation

/// The folders in which the Agent CLIs keep their Transcripts. OpenCode keeps none: `opencode export` prints a
/// conversation.
public struct TranscriptRoots: Equatable, Sendable {
    public let claude: URL
    public let codex: URL
    public let pi: URL
    /// The folder in which Claude Code keeps the output files of each session's background tasks:
    /// `<project>/<session>/tasks/<task-id>.output` below it.
    public let claudeTasks: URL

    /// Honors CLAUDE_CONFIG_DIR, CLAUDE_CODE_TMPDIR and CODEX_HOME, as the CLIs do.
    public init(environment: [String: String], home: URL) {
        func folder(_ name: String) -> URL? { environment[name].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) } }
        claude = (folder("CLAUDE_CONFIG_DIR") ?? home.appendingPathComponent(".claude")).appendingPathComponent("projects")
        codex = (folder("CODEX_HOME") ?? home.appendingPathComponent(".codex")).appendingPathComponent("sessions")
        pi = home.appendingPathComponent(".pi/agent/sessions")
        claudeTasks = (folder("CLAUDE_CODE_TMPDIR") ?? URL(fileURLWithPath: "/tmp")).appendingPathComponent("claude-\(getuid())")
    }

    /// The folder that holds every Transcript of `kind`, at any depth.
    public func folder(for kind: AgentKind) -> URL? {
        switch kind {
        case .claude: return claude
        case .codex: return codex
        case .pi: return pi
        case .opencode, .named: return nil
        }
    }

    /// The Transcript file of `conversation`. `recorded` is the path its Extension wrote on the Pane or in the report: it
    /// is used, with no walk of the folder, when it names a regular file whose name ends with the conversation id. Else
    /// the folder is walked, as for an older Extension. Nil when neither finds a file, or when the id is not safe to read.
    public func transcript(of conversation: AgentConversation, recorded: String?) -> URL? {
        if let file = recordedTranscript(of: conversation, recorded: recorded) {
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder), !isFolder.boolValue { return file }
        }
        guard conversation.hasSafeID, let root = folder(for: conversation.kind), let matches = Self.fileName(of: conversation),
              let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                                         options: [.skipsHiddenFiles]) else { return nil }
        for case let file as URL in files where matches(file.lastPathComponent) { return file }
        return nil
    }

    /// The file that `recorded` names for `conversation`, whether or not it exists yet: a new conversation's Transcript is
    /// written after its id is known. Nil when the path is empty or its name does not end with the conversation id.
    public func recordedTranscript(of conversation: AgentConversation, recorded: String?) -> URL? {
        guard conversation.hasSafeID, let recorded, !recorded.isEmpty, let matches = Self.fileName(of: conversation) else { return nil }
        let file = URL(fileURLWithPath: recorded)
        return matches(file.lastPathComponent) ? file : nil
    }

    private static func fileName(of conversation: AgentConversation) -> ((String) -> Bool)? {
        let id = conversation.id
        switch conversation.kind {
        case .claude: return { $0 == id + ".jsonl" }
        case .codex: return { $0.hasSuffix("-\(id).jsonl") }
        case .pi: return { $0.hasSuffix("_\(id).jsonl") }
        case .opencode, .named: return nil
        }
    }

    /// The kind whose folder holds `file`, through symlinks too.
    public func kind(ofTranscriptAt file: URL) -> AgentKind? {
        let transcript = Folder.local(file.path)
        return AgentKind.builtIn.first { kind in
            folder(for: kind).map { Folder.local($0.path).contains(transcript) } ?? false
        }
    }
}

/// Reads a Transcript into Entries, Markers and Turn Spans, numbered in the order of the conversation.
public enum TranscriptReader {
    /// Reads the file in pieces. The Agent can be writing its last line, so a last line without a newline counts only
    /// when it is complete JSON. The sub-agents that its Entries started are found from the file's folder.
    public static func conversation(inFile file: URL, kind: AgentKind) throws -> Conversation {
        guard case .jsonLines = TranscriptFormat.of(kind) else {
            return conversation(in: try Data(contentsOf: file), kind: kind)
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var decoder = TranscriptDecoder(kind: kind)
        while let chunk = try handle.read(upToCount: 1 << 16), !chunk.isEmpty { decoder.append(chunk) }
        decoder.append(Data(), endOfInput: true)
        var threads = SubagentThreads(kind: kind, transcript: file)
        for (index, found) in threads.find(startedBy: decoder.entries) { decoder.attach(found, toEntryAt: index) }
        return Conversation(entries: decoder.entries, markers: decoder.markers, turns: decoder.turns)
    }

    /// Reads a whole Transcript, or the output of `opencode export`. Data has no folder, so no Entry gets a thread.
    public static func conversation(in data: Data, kind: AgentKind) -> Conversation {
        var decoder = TranscriptDecoder(kind: kind)
        switch TranscriptFormat.of(kind) {
        case .jsonLines:
            decoder.append(data, endOfInput: true)
        case .document(let decode):
            if let root = try? JSONSerialization.jsonObject(with: data) { decoder.add(decode(root)) }
        }
        return Conversation(entries: decoder.entries, markers: decoder.markers, turns: decoder.turns)
    }
}
