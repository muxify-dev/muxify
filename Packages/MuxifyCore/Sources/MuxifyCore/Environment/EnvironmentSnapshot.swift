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

    public struct Window: Codable, Hashable, Sendable {
        public var id: String
        public var index: Int
        public var name: String
        public var active: Bool
        @EncodesNull public var mark: AgentMark?

        private enum CodingKeys: String, CodingKey { case id, index, name, active, mark }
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
    /// none for a Dormant Board Session, and for an Open Place of the old-client mapping.
    public enum Card: Codable, Hashable, Sendable {
        case topic(Topic, mark: CardMark?, sessions: [String])
        /// A live Board Session.
        case session(String, mark: CardMark?)
        /// A Dormant Board Session: its id, which Reopen takes as its target, and the name its Session had. It is a
        /// kind of its own, not a `session` with no Session, so a reader that knows only the other kinds can draw it
        /// as a card it does not know.
        case dormantSession(id: String, name: String)
        /// Only in the `in_play` places of a reader that did not declare `board`: the old-client mapping, which protocol 3 removes (ADR 0106). No other reader gets one.
        case openPlace(id: String)

        private enum Kind: String, Codable { case topic, session, dormantSession = "dormant_session", openPlace = "open_place" }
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
            case .openPlace:
                self = .openPlace(id: try values.decode(String.self, forKey: .id))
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
            case .openPlace(let id):
                try values.encode(Kind.openPlace, forKey: .kind)
                try values.encode(id, forKey: .id)
                try values.encode([String](), forKey: .sessions)
            }
        }
    }

    /// The cards that are not Pinned, cut at the Bench line. `kind` tells the form: `bench_line` for a client that declared
    /// `bench-line`, `in_play` for the one that did not (`inPlayForm`).
    public enum Unpinned: Codable, Hashable, Sendable {
        /// The cards above the Bench line and the cards below it, top first (ADR 0106).
        case benchLine(above: [Card], below: [Card])
        /// The form of the Board before the Bench line: the places in place order (place number = index + 1), the Guests,
        /// and the Bench, top first. Only a mapping now: `guests` is empty and `limit` is the number of places.
        case inPlay(limit: Int, places: [Card], guests: [Card], bench: [Card])

        private enum Kind: String, Codable { case inPlay = "in_play", benchLine = "bench_line" }
        private enum CodingKeys: String, CodingKey { case kind, limit, places, guests, bench, above, below }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            switch try values.decode(Kind.self, forKey: .kind) {
            case .benchLine:
                self = .benchLine(above: try values.decode([Card].self, forKey: .above), below: try values.decode([Card].self, forKey: .below))
            case .inPlay:
                self = .inPlay(limit: try values.decode(Int.self, forKey: .limit), places: try values.decode([Card].self, forKey: .places),
                               guests: try values.decode([Card].self, forKey: .guests), bench: try values.decode([Card].self, forKey: .bench))
            }
        }

        public func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .benchLine(let above, let below):
                try values.encode(Kind.benchLine, forKey: .kind)
                try values.encode(above, forKey: .above)
                try values.encode(below, forKey: .below)
            case .inPlay(let limit, let places, let guests, let bench):
                try values.encode(Kind.inPlay, forKey: .kind)
                try values.encode(limit, forKey: .limit)
                try values.encode(places, forKey: .places)
                try values.encode(guests, forKey: .guests)
                try values.encode(bench, forKey: .bench)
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
        case .inPlay(_, let places, let guests, let bench): return pinned + places + guests + bench
        }
    }

    private enum CodingKeys: String, CodingKey {
        case tags, sessions, pinned, unpinned
        case noTopic = "no_topic"
    }

    public init(contents: TopicContents, tmux: TmuxSnapshot, topics: Config.Topics, notifications: Config.Notifications) {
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
                        Window(id: member.id, index: member.index, name: member.name, active: member.isActive, mark: marks.windows[member.id])
                    })
        }
        pinned = list.pinned.map(Card.init)
        let cut = list.cut
        unpinned = .benchLine(above: cut.above.map(Card.init), below: cut.below.map(Card.init))
        noTopic = firsts.filter { list.group(of: $0) == .noTopic }.map(\.sessionID)
    }
}

extension EnvironmentSnapshot {
    // The mapping for a reader that did not declare `bench-line` (ADR 0106). Protocol 3 deletes `inPlayForm`, `withoutBoard`'s
    // use of it, and the `in_play` form with them (ADR 0106, "The removal of the mapping").

    /// The view for a reader that did not declare `bench-line`: its `unpinned` is `in_play`, with the cards above the line
    /// as `places`, no `guests`, the cards below as `bench`, and `limit` the number of cards above. It has no
    /// `open_place` card. The Host runs that reader's `make_guest` as Unbench and its `choose_in_play` as Choose
    /// Unbenched…, and refuses its `fill_open_place` (`EnvironmentService.changeRecords`).
    public var inPlayForm: EnvironmentSnapshot {
        guard case .benchLine(let above, let below) = unpinned else { return self }
        var older = self
        older.unpinned = .inPlay(limit: above.count, places: above, guests: [], bench: below)
        return older
    }

    /// The view for a reader that did not declare `board`: `inPlayForm` without the Dormant Board Sessions. In an In Play
    /// place, an Open Place card with the Board Session's id stands for one, so each place keeps its number; a fill of
    /// that place fails, because it is not open. Such a reader knows only Topics among the Pinned cards, so a live
    /// Pinned Board Session is a No Topic Session there, in `no_topic`.
    public var withoutBoard: EnvironmentSnapshot {
        func live(_ cards: [Card]) -> [Card] { cards.filter { if case .dormantSession = $0 { false } else { true } } }
        func held(_ places: [Card]) -> [Card] {
            places.map { if case .dormantSession(let id, _) = $0 { .openPlace(id: id) } else { $0 } }
        }
        var older = inPlayForm
        older.pinned = pinned.filter { if case .topic = $0 { true } else { false } }
        let pinnedSessions = Set(pinned.compactMap { if case .session(let id, _) = $0 { id } else { nil } })
        older.noTopic = sessions.map(\.id).filter { noTopic.contains($0) || pinnedSessions.contains($0) }
        if case .inPlay(let limit, let places, let guests, let bench) = older.unpinned {
            older.unpinned = .inPlay(limit: limit, places: held(places), guests: live(guests), bench: live(bench))
        }
        return older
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
