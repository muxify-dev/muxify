import Foundation

/// The Sessions and the Board of the Environment, in the order that Muxify shows them, from one read of the
/// records and one tmux snapshot: what `muxify environment show` prints. A client draws each array in the order it
/// comes and sorts nothing, so the card rules stay in MuxifyCore. Every missing value is encoded as null, never left out.
public struct EnvironmentSnapshot: Codable, Hashable, Sendable {
    /// A Tag that the Config defines, with its colour for light and dark appearance.
    public struct DefinedTag: Codable, Hashable, Sendable {
        public struct Color: Codable, Hashable, Sendable {
            /// A system colour name or `#rrggbb`.
            public var light: String
            public var dark: String
        }

        public var name: String
        public var color: Color

        public init(_ definition: TagDefinition) {
            name = definition.tag.name
            switch definition.color {
            case .single(let color): self.color = Color(light: color.text, dark: color.text)
            case .pair(let light, let dark): color = Color(light: light.text, dark: dark.text)
            }
        }
    }

    /// An Agent in a Window's Pane, as a client opens its conversation (ADR 0129).
    public struct PaneAgent: Codable, Hashable, Sendable {
        public enum Phase: String, Codable, Hashable, Sendable {
            /// Its program runs, or Muxify typed it, and it has not reported a conversation: the Send box is off.
            case starting
            /// It reported. With no `conversation`, a Codex that has no report yet: an empty chat, with Send on.
            case running
        }

        public var pane: String
        public var kind: AgentKind
        public var phase: Phase
        @EncodesNull public var conversation: String?
        /// While `starting`: when the Host first saw the start, in seconds since 1970 by the Host's clock.
        @EncodesNull public var since: Int?

        /// The Agent that a client can follow in `pane`; nil when none.
        init?(_ pane: TmuxPane) {
            switch pane.chatPhase {
            case .none: return nil
            case .starting(let start): self.init(pane: pane.id, kind: start.kind, phase: .starting, conversation: start.conversation, since: start.since)
            case .running(let kind, let conversation): self.init(pane: pane.id, kind: kind, phase: .running, conversation: conversation, since: nil)
            }
        }

        private init(pane: String, kind: AgentKind, phase: Phase, conversation: String?, since: Int?) {
            self.pane = pane
            self.kind = kind
            self.phase = phase
            self.conversation = conversation
            self.since = since
        }
    }

    public struct Window: Codable, Hashable, Sendable {
        public var id: String
        public var index: Int
        public var name: String
        public var active: Bool
        @EncodesNull public var mark: AgentMark?
        /// The Window's Browser Tabs (ADR 0127): empty for a Window with no Tabs. An older Host CLI leaves the key out.
        public var browserTabs: [TabSummary]?
        /// The Agents that a client can follow in the Window's Panes, in tmux order (ADR 0129): empty for a Window with
        /// none. An older Host CLI leaves the key out, and its client keeps the rule it had.
        public var agents: [PaneAgent]?

        private enum CodingKeys: String, CodingKey {
            case id, index, name, active, mark, agents
            case browserTabs = "browser_tabs"
        }
    }

    /// One live Session, as Sessions mode shows it.
    public struct Session: Codable, Hashable, Sendable {
        public var id: String
        public var name: String
        /// tmux `session_activity`, in seconds since 1970.
        public var activity: Int
        @EncodesNull public var mark: CardMark?
        /// The open Topic it is in; nil for a No Topic Session, a Board Session or not.
        @EncodesNull public var topic: String?
        public var windows: [Window]

        private enum CodingKeys: String, CodingKey { case id, name, activity, mark, topic, windows }
    }

    /// An open Topic as its card shows it.
    public struct Topic: Codable, Hashable, Sendable {
        public var id: String
        /// What the card shows: the title, else "Untitled N".
        public var label: String
        @EncodesNull public var note: String?
        /// The names only, in Config order, then those that the Config no longer defines, A→Z. With Tags off, none.
        public var tags: [Tag]
        public var state: TopicState

        private enum CodingKeys: String, CodingKey { case id, label, note, tags, state }
    }

    /// One card of the Board. Each card has `sessions`: the Topic's own Session order, the one live Board Session, or
    /// none for a Dormant Board Session.
    public enum Card: Codable, Hashable, Sendable {
        case topic(Topic, mark: CardMark?, sessions: [String])
        /// A live Board Session.
        case session(String, mark: CardMark?)
        /// A Dormant Board Session: its id, which Reopen takes as its target, and the name its Session had. It is a
        /// kind of its own, not a `session` with no Session, so a reader that knows only the other kinds can draw it
        /// as a card it does not know.
        case dormantSession(id: String, name: String)

        private enum Kind: String, Codable { case topic, session, dormantSession = "dormant_session" }
        private enum CodingKeys: String, CodingKey { case kind, mark, topic, sessions, id, name }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            switch try values.decode(Kind.self, forKey: .kind) {
            case .topic:
                self = .topic(try values.decode(Topic.self, forKey: .topic), mark: try values.decodeIfPresent(CardMark.self, forKey: .mark),
                              sessions: try values.decode([String].self, forKey: .sessions))
            case .session:
                let sessions = try values.decode([String].self, forKey: .sessions)
                guard sessions.count == 1 else {
                    throw DecodingError.dataCorruptedError(forKey: .sessions, in: values, debugDescription: "expected one Session")
                }
                self = .session(sessions[0], mark: try values.decodeIfPresent(CardMark.self, forKey: .mark))
            case .dormantSession:
                self = .dormantSession(id: try values.decode(String.self, forKey: .id), name: try values.decode(String.self, forKey: .name))
            }
        }

        public func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .topic(let topic, let mark, let sessions):
                try values.encode(Kind.topic, forKey: .kind)
                try values.encode(mark, forKey: .mark)
                try values.encode(topic, forKey: .topic)
                try values.encode(sessions, forKey: .sessions)
            case .session(let session, let mark):
                try values.encode(Kind.session, forKey: .kind)
                try values.encode(mark, forKey: .mark)
                try values.encode([session], forKey: .sessions)
            case .dormantSession(let id, let name):
                try values.encode(Kind.dormantSession, forKey: .kind)
                try values.encode(id, forKey: .id)
                try values.encode(name, forKey: .name)
                try values.encode([String](), forKey: .sessions)
            }
        }
    }

    /// The cards that are not Pinned, cut at the Bench line. `kind` is `bench_line`; a reader that did not declare
    /// `bench-line` gets the old form instead (`LegacyUnpinned`).
    public enum Unpinned: Codable, Hashable, Sendable {
        /// The cards above the Bench line and the cards below it, top first (ADR 0106).
        case benchLine(above: [Card], below: [Card])

        private enum Kind: String, Codable { case benchLine = "bench_line" }
        private enum CodingKeys: String, CodingKey { case kind, above, below }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            _ = try values.decode(Kind.self, forKey: .kind)
            self = .benchLine(above: try values.decode([Card].self, forKey: .above), below: try values.decode([Card].self, forKey: .below))
        }

        public func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .benchLine(let above, let below):
                try values.encode(Kind.benchLine, forKey: .kind)
                try values.encode(above, forKey: .above)
                try values.encode(below, forKey: .below)
            }
        }
    }

    /// The Tags that the Config defines, in Config order.
    public var tags: [DefinedTag]
    /// Every live Session once, in tmux order: Sessions mode.
    public var sessions: [Session]
    /// The Pinned cards, Topics and Board Sessions, in the order the user gave.
    public var pinned: [Card]
    public var unpinned: Unpinned
    /// The Sessions in no open Topic and not a Board Session, in tmux order. They have no card in the Sidebar.
    public var noTopic: [String]

    /// Every card in list order: the Pinned cards, then the others.
    public var cards: [Card] {
        switch unpinned {
        case .benchLine(let above, let below): return pinned + above + below
        }
    }

    private enum CodingKeys: String, CodingKey {
        case tags, sessions, pinned, unpinned
        case noTopic = "no_topic"
    }

    /// `tabs` gives each Window its Browser Tabs, and `listsAgents` its Agents; without them, no Window has the key.
    public init(contents: TopicContents, tmux: TmuxSnapshot, topics: Config.Topics, notifications: Config.Notifications,
                tabs: ((TmuxWindow) -> [TabSummary])? = nil, listsAgents: Bool = false) {
        let marks = AgentMarks(tmux.agents, notifications: notifications)
        let list = Board(records: contents.records, benchLine: contents.benchLine, boardSessions: contents.boardSessions, windows: tmux.windows,
                              marks: marks, topics: topics)
        let firsts = TopicSessionOrder.firstWindows(tmux.windows, record: nil, order: topics.sessionOrder)
        func topic(of window: TmuxWindow) -> String? {
            if case .topic(let id) = list.group(of: window) { return id }
            return nil
        }

        tags = topics.tags?.definitions.map(DefinedTag.init) ?? []
        sessions = firsts.map { window in
            Session(id: window.sessionID, name: window.sessionName, activity: window.sessionActivity,
                    mark: marks.sessions[window.sessionID].map(CardMark.agent), topic: topic(of: window),
                    windows: tmux.windows.filter { $0.sessionID == window.sessionID }.sorted { $0.index < $1.index }.map { member in
                        Window(id: member.id, index: member.index, name: member.name, active: member.isActive, mark: marks.windows[member.id],
                               browserTabs: tabs?(member),
                               agents: listsAgents ? tmux.panes.filter { $0.windowID == member.id }.compactMap(PaneAgent.init) : nil)
                    })
        }
        pinned = list.pinned.map(Card.init)
        let cut = list.cut
        unpinned = .benchLine(above: cut.above.map(Card.init), below: cut.below.map(Card.init))
        noTopic = firsts.filter { list.group(of: $0) == .noTopic }.map(\.sessionID)
    }
}

extension EnvironmentSnapshot.Card {
    init(_ card: Board.Card) {
        switch card.subject {
        case .session(let boardSession):
            self = card.sessions.first.map { .session($0, mark: card.mark) } ?? .dormantSession(id: boardSession.id, name: card.label)
        case .topic(let record):
            let topic = EnvironmentSnapshot.Topic(id: record.id, label: card.label, note: record.note, tags: card.tags.map(\.tag),
                                                  state: card.state)
            self = .topic(topic, mark: card.mark, sessions: card.sessions)
        }
    }
}

extension MarkColor.Single {
    /// As the Config writes it: a system colour name, or `#rrggbb`.
    var text: String {
        switch self {
        case .system(let name): return name.rawValue
        case .rgb(let red, let green, let blue): return String(format: "#%02x%02x%02x", red, green, blue)
        }
    }
}
