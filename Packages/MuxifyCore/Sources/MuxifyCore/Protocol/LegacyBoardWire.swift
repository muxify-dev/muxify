import Foundation

// The wire form of the Board for a reader that did not declare `bench-line` (ADR 0106): the `in_play` form of `unpinned`,
// and the `open_place` card of a reader that did not declare `board` (ADR 0086). These types only encode: the Host and
// `muxify environment show --json` write them, and no code of Muxify reads them. They are the one place that holds the
// old form of a snapshot. `BoardForm` chooses them, and protocol 3 deletes this file with them (ADR 0106, "The removal of
// the mapping").

/// A card in the old form: a card of the Board, or the Open Place that stands for a Dormant Board Session in the `in_play`
/// places of a reader without `board`, so each place keeps its number.
public enum LegacyCard: Encodable, Equatable, Sendable {
    case card(EnvironmentSnapshot.Card)
    case openPlace(id: String)

    private enum CodingKeys: String, CodingKey { case kind, id, sessions }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .card(let card): try card.encode(to: encoder)
        case .openPlace(let id):
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode("open_place", forKey: .kind)
            try values.encode(id, forKey: .id)
            try values.encode([String](), forKey: .sessions)
        }
    }
}

/// `unpinned` as `in_play`: the cards above the line as `places` (the place number is the index + 1), no `guests`, the
/// cards below as `bench`, and `limit` the number of cards above.
public struct LegacyUnpinned: Encodable, Equatable, Sendable {
    public var limit: Int
    public var places: [LegacyCard]
    public var bench: [LegacyCard]

    private enum CodingKeys: String, CodingKey { case kind, limit, places, guests, bench }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode("in_play", forKey: .kind)
        try values.encode(limit, forKey: .limit)
        try values.encode(places, forKey: .places)
        try values.encode([LegacyCard](), forKey: .guests)
        try values.encode(bench, forKey: .bench)
    }
}

/// The `EnvironmentSnapshot` of a reader without `bench-line`. With `withoutBoard`, a reader without `board` as well: no
/// Dormant Board Session, an Open Place with the Board Session's id in its place, and, as that reader knows only
/// Topics among the Pinned cards, a live Pinned Board Session as a No Topic Session in `no_topic`. A fill of that place
/// fails, because it is not open (`BoardForm.command`).
public struct LegacySnapshot: Encodable, Equatable, Sendable {
    public var tags: [EnvironmentSnapshot.DefinedTag]
    public var sessions: [EnvironmentSnapshot.Session]
    public var pinned: [EnvironmentSnapshot.Card]
    public var unpinned: LegacyUnpinned
    public var noTopic: [String]

    private enum CodingKeys: String, CodingKey {
        case tags, sessions, pinned, unpinned
        case noTopic = "no_topic"
    }

    public init(_ snapshot: EnvironmentSnapshot, withoutBoard: Bool = false) {
        let above: [EnvironmentSnapshot.Card], below: [EnvironmentSnapshot.Card]
        switch snapshot.unpinned {
        case .benchLine(let cardsAbove, let cardsBelow): (above, below) = (cardsAbove, cardsBelow)
        }
        tags = snapshot.tags
        sessions = snapshot.sessions
        if withoutBoard {
            func isDormant(_ card: EnvironmentSnapshot.Card) -> Bool { if case .dormantSession = card { true } else { false } }
            pinned = snapshot.pinned.filter { if case .topic = $0 { true } else { false } }
            let pinnedSessions = Set(snapshot.pinned.compactMap { if case .session(let id, _) = $0 { id } else { nil } })
            noTopic = snapshot.sessions.map(\.id).filter { snapshot.noTopic.contains($0) || pinnedSessions.contains($0) }
            unpinned = LegacyUnpinned(limit: above.count,
                                      places: above.map { card in
                                          if case .dormantSession(let id, _) = card { .openPlace(id: id) } else { .card(card) }
                                      },
                                      bench: below.filter { !isDormant($0) }.map(LegacyCard.card))
        } else {
            pinned = snapshot.pinned
            noTopic = snapshot.noTopic
            unpinned = LegacyUnpinned(limit: above.count, places: above.map(LegacyCard.card), bench: below.map(LegacyCard.card))
        }
    }
}

/// What `muxify environment show --json` prints, and the `snapshot` item for a reader without `bench-line`: an
/// `EnvironmentShown` with the old `unpinned`. `environment show --json` has no negotiation, so it also carries
/// `bench_line_board`, the form of the Bench line.
public struct LegacyShown: Encodable, Equatable, Sendable {
    public var snapshot: LegacySnapshot
    public var sidebar: EnvironmentShown.Sidebar
    public var capabilities: [String]?
    public var benchLineBoard: EnvironmentSnapshot.Unpinned?

    private enum CodingKeys: String, CodingKey {
        case capabilities, sidebar
        case benchLineBoard = "bench_line_board"
    }

    init(_ shown: EnvironmentShown, withoutBoard: Bool) {
        snapshot = LegacySnapshot(shown.snapshot, withoutBoard: withoutBoard)
        sidebar = shown.sidebar
        capabilities = shown.capabilities
    }

    /// `environment show --json`: the `in_play` form in `unpinned`, and the Bench line form in `bench_line_board`.
    public init(forEnvironmentShow snapshot: EnvironmentSnapshot, sidebar: EnvironmentShown.Sidebar, capabilities: [String]?) {
        self.snapshot = LegacySnapshot(snapshot)
        self.sidebar = sidebar
        self.capabilities = capabilities
        benchLineBoard = snapshot.unpinned
    }

    public func encode(to encoder: Encoder) throws {
        try snapshot.encode(to: encoder)
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(sidebar, forKey: .sidebar)
        try values.encodeIfPresent(capabilities, forKey: .capabilities)
        try values.encodeIfPresent(benchLineBoard, forKey: .benchLineBoard)
    }
}
