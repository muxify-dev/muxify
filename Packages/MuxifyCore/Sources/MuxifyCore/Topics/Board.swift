import Foundation

/// The Board from one read of the records and one tmux snapshot, with every card rule applied once: each card's
/// Sessions, mark, label, and state, and the cut at the Bench line. `muxify environment show` encodes it and the
/// Sidebar draws it, so the two cannot disagree.
public struct Board {
    /// A Topic or a Board Session, live or Dormant, as its card shows it.
    public struct Card {
        public enum Subject {
            case topic(TopicRecord)
            case session(BoardSession)
        }

        public let subject: Subject
        /// The Topic's label, or the Board Session's name: its live Session's, else the one it had when last seen.
        public let label: String
        /// The Topic Unread mark or the strongest Agent mark of its Sessions.
        public let mark: CardMark?
        /// The live Sessions in the Topic's Session order; for a Board Session, its live Session, or none when Dormant.
        public let sessions: [String]
        /// A Board Session is live or Dormant, never Empty.
        public let state: TopicState

        public var id: TopicGroupID {
            switch subject {
            case .topic(let record): return .topic(record.id)
            case .session(let session): return .session(session.id)
            }
        }

        public var record: TopicRecord? {
            if case .topic(let record) = subject { return record }
            return nil
        }

        public var isPinned: Bool {
            switch subject {
            case .topic(let record): return record.isPinned
            case .session(let session): return session.isPinned
            }
        }

        /// The key the Host sent for the card; nil from a Host that sends none.
        public var sortKey: SortKey? {
            switch subject {
            case .topic(let record): return record.sortKey
            case .session(let session): return session.sortKey
            }
        }

        /// The card's place on the shared scale (ADR 0138).
        public var place: SortKey {
            switch subject {
            case .topic(let record): return SortKey.place(key: record.sortKey, order: record.order)
            case .session(let session): return SortKey.place(key: session.sortKey, order: session.order)
            }
        }
    }

    /// The same cards as `TopicCards` takes them, cut at the Bench line, for Move Up and Move Down.
    public let order: BenchLineCut<BoardCard>
    /// The cards cut at the Bench line: the Pinned cards, the cards above it, which show, and the cards below it, which
    /// are hidden.
    public let cut: BenchLineCut<Card>
    public let labels: TopicLabels
    /// The id of each live Board Session, by the Session's tmux id.
    public let boardSessionsBySession: [String: String]
    private let openTopicIDs: Set<String>

    /// The tmux ids of the live Board Sessions.
    public var sessionIDsOnBoard: Set<String> { Set(boardSessionsBySession.keys) }

    public var pinned: [Card] { cut.pinned }

    /// Every card in list order: the Pinned cards, then those above the Bench line, then those below it.
    public var cards: [Card] { cut.pinned + cut.above + cut.below }

    public init(records: [TopicRecord], benchLine: SortKey?, boardSessions: [BoardSession] = [], windows: [TmuxWindow], marks: AgentMarks,
                topics: Config.Topics) {
        let order = TopicCards.order(records: records, boardSessions: boardSessions, benchLine: benchLine)
        let open = Set(order.cards.records.map(\.id))
        let boardSessionsBySession = order.cards.boardSessions.bySession(in: windows, open: open).mapValues(\.id)
        let labels = TopicLabels(records)
        let members = Dictionary(grouping: windows) { TopicGroupID($0, open: open, boardSessions: boardSessionsBySession) }
        self.order = order
        cut = order.compactMap { entry -> Card? in
            switch entry {
            case .session(let boardSession):
                let windows = members[.session(boardSession.id)] ?? []
                let sessions = TopicSessionOrder.firstWindows(windows, record: nil, order: topics.sessionOrder).map(\.sessionID)
                return Card(subject: .session(boardSession), label: windows.first?.sessionName ?? boardSession.name,
                            mark: marks.card(sessions: sessions).map(CardMark.agent), sessions: sessions,
                            state: sessions.isEmpty ? .dormant : .live)
            case .topic(let record):
                let sessions = TopicSessionOrder.firstWindows(members[.topic(record.id)] ?? [], record: record, order: topics.sessionOrder)
                    .map(\.sessionID)
                return Card(subject: .topic(record), label: labels.label(of: record),
                            mark: CardMark(unread: record.isUnread, agent: marks.card(sessions: sessions)), sessions: sessions,
                            state: TopicState(record: record, hasLiveSession: !sessions.isEmpty))
            }
        }
        self.labels = labels
        self.boardSessionsBySession = boardSessionsBySession
        openTopicIDs = open
    }

    /// The card that the Window's Session is on.
    public func group(of window: TmuxWindow) -> TopicGroupID {
        TopicGroupID(window, open: openTopicIDs, boardSessions: boardSessionsBySession)
    }
}
