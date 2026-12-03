import Foundation

/// One message, tool call or tool result in an Agent's conversation.
public struct Entry: Hashable, Sendable {
    public enum Role: String, CaseIterable, Codable, Sendable {
        case user, assistant
        case toolCall = "tool_call"
        case toolResult = "tool_result"
        /// A slash command or a `!` shell command that the person ran. It opens a turn.
        case command
        /// What a command printed. It opens no turn.
        case commandOutput = "command_output"
        /// A background task that finished, which the harness reports with no word from the person.
        case notice

        public var isTool: Bool { self == .toolCall || self == .toolResult }
        /// An Entry that the harness writes, as a command, its output or a notice, and not the person or the model.
        public var isHarness: Bool { self == .command || self == .commandOutput || self == .notice }
    }

    /// The position in the whole decoded conversation. It does not change while the vendor only adds to the
    /// Transcript, and no selection changes it.
    public let index: Int
    public let at: Date?
    public let role: Role
    /// The tool's name, for a tool call or a tool result.
    public let tool: String?
    /// For a tool call, the tool input as compact JSON.
    public let text: String
    /// The vendor's id of a tool call. A tool result has the id of the call it answers. Nil when the vendor gives none.
    public let call: String?
    /// On a tool call that starts sub-agents: their conversations, in the order the call started them. One call can start
    /// several.
    public let threads: [ThreadRef]
    /// A user Entry that the vendor writes for the app and not for the person, which an app draws as a Marker.
    public let meta: Meta?
    /// On a `notice`: what the harness said about the task.
    public let notice: Notice?
    /// The number of user turns that began up to and including this Entry. Zero before the first one.
    public let turn: Int

    public enum Meta: String, Hashable, Sendable {
        case compactSummary = "compact_summary"
        case interrupt
    }

    /// What a task notification says: how the task ended and, for an Agent, how much it did. The Entry's `text` is the
    /// task's result.
    public struct Notice: Hashable, Sendable {
        public let status: String?
        public let summary: String
        public let toolUses: Int?
        public let durationMs: Int?
        /// The id of the task, which is the id of the sub-agent thread when the task is a sub-agent.
        public let taskID: String?

        public init(status: String? = nil, summary: String, toolUses: Int? = nil, durationMs: Int? = nil, taskID: String? = nil) {
            self.status = status
            self.summary = summary
            self.toolUses = toolUses
            self.durationMs = durationMs
            self.taskID = taskID
        }
    }

    public init(index: Int, at: Date?, role: Role, tool: String? = nil, text: String, call: String? = nil, threads: [ThreadRef] = [],
                meta: Meta? = nil, notice: Notice? = nil, turn: Int = 0) {
        self.index = index
        self.at = at
        self.role = role
        self.tool = tool
        self.text = text
        self.call = call
        self.threads = threads
        self.meta = meta
        self.notice = notice
        self.turn = turn
    }
}

extension Entry {
    /// This Entry as the call that starts `threads`.
    func starting(_ threads: [ThreadRef]) -> Entry {
        Entry(index: index, at: at, role: role, tool: tool, text: text, call: call, threads: threads, meta: meta, notice: notice, turn: turn)
    }
}

/// The conversation of a sub-agent that an Entry started.
public struct ThreadRef: Hashable, Sendable {
    /// The id the CLI gives the sub-agent's conversation.
    public let id: String
    public let kind: AgentKind
    public let title: String

    public init(id: String, kind: AgentKind, title: String) {
        self.id = id
        self.kind = kind
        self.title = title
    }
}

/// Something that happened between two Entries and has no Entry of its own.
public struct Marker: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable {
        case compacted, resumed, aborted
        case apiError = "api_error"
    }

    /// The index of the Entry after the Marker. The Entry count when the Marker is last.
    public let before: Int
    public let kind: Kind
    public let at: Date?

    public init(before: Int, kind: Kind, at: Date? = nil) {
        self.before = before
        self.kind = kind
        self.at = at
    }
}

/// The start, end and outcome of a turn, from its Transcript.
public struct TurnSpan: Hashable, Sendable {
    public enum End: String, Codable, Sendable {
        case done, failed, aborted
    }

    public let turn: Int
    public let started: Date
    public let ended: Date?
    public let durationMs: Int?
    public let end: End?

    public init(turn: Int, started: Date, ended: Date? = nil, durationMs: Int? = nil, end: End? = nil) {
        self.turn = turn
        self.started = started
        self.ended = ended
        self.durationMs = durationMs
        self.end = end
    }
}

/// What a Transcript holds: its Entries in order, the Markers between them and the spans of its turns.
public struct Conversation: Hashable, Sendable {
    public let entries: [Entry]
    public let markers: [Marker]
    public let turns: [Int: TurnSpan]

    public init(entries: [Entry], markers: [Marker], turns: [Int: TurnSpan] = [:]) {
        self.entries = entries
        self.markers = markers
        self.turns = turns
    }
}

/// An Agent's conversation: the kind of its CLI and the id that the CLI gives it.
public struct AgentConversation: Hashable, Sendable {
    public let kind: AgentKind
    public let id: String

    public init(kind: AgentKind, id: String) {
        self.kind = kind
        self.id = id
    }

    /// The id becomes part of a file name or a command line, so it may hold only letters, digits, `_` and `-`.
    public var hasSafeID: Bool {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        return !id.isEmpty && id.unicodeScalars.allSatisfy(allowed.contains)
    }

    /// The conversation of the Agent that runs in `pane`. Nil when no Agent runs there or it has no id yet.
    public init?(in pane: TmuxPane) {
        guard Agent.runs(in: pane), let kind = AgentKind(rawValue: pane.agent), !pane.agentConversation.isEmpty else { return nil }
        self.init(kind: kind, id: pane.agentConversation)
    }
}

extension TopicRecord {
    /// The conversations of the Agents in the Topic's live Panes, then those that its remembered Sessions keep,
    /// each id once.
    public func agentConversations(in snapshot: TmuxSnapshot) -> [AgentConversation] {
        let windowIDs = Set(snapshot.windows.filter { $0.topicID == id }.map(\.id))
        var conversations = snapshot.panes.filter { windowIDs.contains($0.windowID) }.compactMap(AgentConversation.init(in:))
        func remembered(_ fields: JSONValue) -> AgentConversation? {
            guard let kind = fields["agent"]?.string.flatMap(AgentKind.init(rawValue:)),
                  let id = fields["agent_conversation"]?.string, !id.isEmpty else { return nil }
            return AgentConversation(kind: kind, id: id)
        }
        for window in sessions.flatMap({ $0["windows"]?.array ?? [] }) {
            conversations += [window].compactMap(remembered) + (window["panes"]?.array ?? []).compactMap(remembered)
        }
        var seen: Set<String> = []
        return conversations.filter { seen.insert($0.id).inserted }
    }
}
