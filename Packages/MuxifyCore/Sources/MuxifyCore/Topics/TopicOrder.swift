import Foundation

/// One entry of the Board's order: an open Topic, a Board Session or the Bench line (ADR 0106).
public enum BoardCardID: Hashable, Sendable {
    case topic(String)
    /// A Board Session, by its id: the row id of the `board_sessions` table.
    case session(String)
    /// The Bench line: the one entry that cuts the cards that are not Pinned into those above it, which show, and those
    /// below it, which are hidden.
    case benchLine
}

/// A Board Session: the row of the `board_sessions` table that gives a No Topic Session a card on the Board. It keeps
/// the card's order, in the same scale as the Topic records, its Pin, the Guest mark that an older Muxify wrote (kept until protocol 3), and the Session's Remembered Session, in
/// the shape of one entry of a Topic record's `sessions`. The live Session points at it with `@muxify_session_id`, so a
/// tmux restart does not end it: with no such Session, the Board Session is Dormant, and Reopen creates its Session again.
public struct BoardSession: Codable, Equatable, Sendable {
    /// The tmux option where an older Muxify kept the order of a Session's card, its Lock. Muxify reads it once, to
    /// import that card as a Board Session.
    public static let legacyOption = "@muxify_lock"

    public let id: String
    public var order: Double
    /// The card is Pinned, as a Pinned Topic is: above every card that is not Pinned, and so above the Bench line.
    public var isPinned: Bool
    /// The Guest mark of an older Muxify. The order ignores it (ADR 0106); the state database still reads and writes it,
    /// and the import of the Bench line reads it.
    public var isGuest: Bool
    public var session: JSONValue

    public init(id: String, order: Double, isPinned: Bool = false, isGuest: Bool, session: JSONValue = .object([:])) {
        self.id = id
        self.order = order
        self.isPinned = isPinned
        self.isGuest = isGuest
        self.session = session
    }

    /// The Session's name when Muxify last saw it live.
    public var name: String { session["name"]?.string ?? id }

    /// The Windows of the live Board Session: those of the first Session that points at this row and is in no open
    /// Topic, `open`. A Session in an open Topic is never a Board Session, whatever its `@muxify_session_id` says.
    public func windows(in windows: [TmuxWindow], open: Set<String>) -> [TmuxWindow] {
        let linked = windows.filter { $0.savedSessionID == id && $0.topicID.map { !open.contains($0) } ?? true }
        guard let first = linked.first else { return [] }
        return linked.filter { $0.sessionID == first.sessionID }
    }

    private enum CodingKeys: String, CodingKey { case id, order, isPinned = "pinned", isGuest = "guest", session }

    /// As every key of the `environment` subscription, each one but the id decodes when it is missing.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try values.decode(String.self, forKey: .id), order: try values.decodeIfPresent(Double.self, forKey: .order) ?? 0,
                  isPinned: try values.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false,
                  isGuest: try values.decodeIfPresent(Bool.self, forKey: .isGuest) ?? false,
                  session: try values.decodeIfPresent(JSONValue.self, forKey: .session) ?? .object([:]))
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(order, forKey: .order)
        // An optional key: absent is false, so the row of a card that is not Pinned reads as before.
        if isPinned { try values.encode(isPinned, forKey: .isPinned) }
        try values.encode(isGuest, forKey: .isGuest)
        try values.encode(session, forKey: .session)
    }
}

public enum BoardCard: Equatable, Sendable {
    case topic(TopicRecord)
    case session(BoardSession)
    /// The Bench line, with its place in the order (ADR 0106).
    case benchLine(order: Double)

    /// The open and Settled Topics of `records`, the Board Sessions, live or Dormant, and the Bench line. `benchLine` is
    /// its stored order. The state database always stores one; with nil the list has no line, and every card is above it.
    public static func all(records: [TopicRecord], boardSessions: [BoardSession] = [], benchLine: Double? = nil) -> [BoardCard] {
        let cards = records.map(BoardCard.topic) + boardSessions.map(BoardCard.session)
        return benchLine.map { cards + [.benchLine(order: $0)] } ?? cards
    }

    public var id: BoardCardID {
        switch self {
        case .topic(let record): return .topic(record.id)
        case .session(let session): return .session(session.id)
        case .benchLine: return .benchLine
        }
    }

    public var order: Double? {
        switch self {
        case .topic(let record): return record.order
        case .session(let session): return session.order
        case .benchLine(let order): return order
        }
    }

    public var isPinned: Bool {
        switch self {
        case .topic(let record): return record.isPinned
        case .session(let session): return session.isPinned
        case .benchLine: return false
        }
    }

    public var isBenchLine: Bool {
        if case .benchLine = self { return true }
        return false
    }

    fileprivate var isOpen: Bool {
        if case .topic(let record) = self { return record.settledAt == nil }
        return true
    }

    fileprivate var createdAt: String {
        if case .topic(let record) = self { return record.createdAt ?? "" }
        return ""
    }

    fileprivate var tieBreak: String {
        switch self {
        case .topic(let record): return record.id
        case .session(let session): return session.id
        case .benchLine: return ""
        }
    }

    fileprivate func with(order: Double) -> BoardCard {
        switch self {
        case .topic(var record):
            record.order = order
            return .topic(record)
        case .session(var session):
            session.order = order
            return .session(session)
        case .benchLine:
            return .benchLine(order: order)
        }
    }

    fileprivate func pinned(_ pinned: Bool) -> BoardCard {
        switch self {
        case .topic(var record):
            record.isPinned = pinned
            return .topic(record)
        case .session(var session):
            session.isPinned = pinned
            return .session(session)
        case .benchLine:
            return self
        }
    }
}

/// The cards that are not Pinned, cut at the Bench line: those above it show, those below it are hidden (ADR 0106).
public struct BenchLineCut<Card> {
    public let above: [Card]
    public let below: [Card]

    public init(above: [Card], below: [Card]) {
        self.above = above
        self.below = below
    }

    public func compactMap<T>(_ transform: (Card) -> T?) -> BenchLineCut<T> {
        BenchLineCut<T>(above: above.compactMap(transform), below: below.compactMap(transform))
    }

    /// `cards` in order, with the Bench line among them: the cards before it are above, the cards after it below. The
    /// line itself is in neither. With no line in `cards`, every card is above it.
    public init(_ cards: [Card], isLine: (Card) -> Bool) {
        let index = cards.firstIndex(where: isLine)
        above = index.map { Array(cards[..<$0]) } ?? cards
        below = index.map { Array(cards[($0 + 1)...]) } ?? []
    }
}

extension Array where Element == BoardCard {
    public var records: [TopicRecord] {
        compactMap { if case .topic(let record) = $0 { return record }; return nil }
    }

    public var boardSessions: [BoardSession] {
        compactMap { if case .session(let session) = $0 { return session }; return nil }
    }

    /// The order of the Bench line entry, if the list has it.
    public var benchLineOrder: Double? {
        for card in self { if case .benchLine(let order) = card { return order } }
        return nil
    }
}

extension Array where Element == TopicRecord {
    /// The ids of the records that are not Settled: a Session in one of these Topics is never a Board Session.
    var openTopicIDs: Set<String> { Set(filter { $0.settledAt == nil }.map(\.id)) }
}

extension Array where Element == BoardSession {
    /// Each live Board Session, by its Session's tmux id. `open` are the open Topics. A Session points at one Board
    /// Session id, so no two Board Sessions share a Session.
    func bySession(in windows: [TmuxWindow], open: Set<String>) -> [String: BoardSession] {
        var boardSessions: [String: BoardSession] = [:]
        for boardSession in self {
            if let session = boardSession.windows(in: windows, open: open).first?.sessionID { boardSessions[session] = boardSession }
        }
        return boardSessions
    }
}

public enum TopicPlacement: Equatable, Sendable {
    case before(BoardCardID)
    case after(BoardCardID)

    public var anchorID: BoardCardID {
        switch self {
        case .before(let id), .after(let id): return id
        }
    }
}

/// What a change of the Board writes: the entries with a new order, and the Board Sessions whose cards leave the Board.
public struct BoardChange: Equatable, Sendable {
    public var entries: [BoardCard]
    public var endedSessions: [String]

    public init(_ entries: [BoardCard], endedSessions: [String] = []) {
        self.entries = entries
        self.endedSessions = endedSessions
    }
}

/// The order of the Board (ADR 0106). Topics, Board Sessions and the Bench line share it, and a Board Session moves,
/// renumbers and clamps by the rules of a Topic that is not Pinned. Each change returns only the entries it changed.
///
/// The Sidebar shows the cards that are not Pinned cut at the Bench line (`BenchLineCut`): the cards above the line
/// show, the cards below it are hidden. The Bench holds only Topics: a change that would send a Board Session from above
/// the line to below it takes its card off the Board.
public enum TopicOrder {
    public enum Failure: Error, CustomStringConvertible {
        case sourceUnavailable, anchorUnavailable
        /// Replace from Bench and Bench: the card is not above the Bench line. Replace from Bench and Unbench: the card
        /// is not below it.
        case notAboveLine, notBelowLine
        /// A Pinned card is never above or below the Bench line, and the Bench line is not a card.
        case pinned, benchLine
        /// Choose Unbenched: a card is chosen twice.
        case chosenTwice

        public var description: String {
            switch self {
            case .sourceUnavailable: return "The card is no longer on the Board."
            case .anchorUnavailable: return "The card at the drop position is no longer on the Board."
            case .notAboveLine: return "The card is not above the Bench line: it is below it, or Pinned."
            case .notBelowLine: return "The card is not below the Bench line."
            case .pinned: return "A Pinned card is neither above nor below the Bench line."
            case .benchLine: return "The Bench line is not a card."
            case .chosenTwice: return "A card is chosen twice."
            }
        }
    }

    /// The Pinned cards first, then the others; each part in its own hand-set order.
    public static func sorted(_ entries: [BoardCard]) -> [BoardCard] {
        entries.filter(\.isOpen).sorted {
            if $0.isPinned != $1.isPinned { return $0.isPinned }
            if rank($0) != rank($1) { return rank($0) < rank($1) }
            if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
            return $0.tieBreak < $1.tieBreak
        }
    }

    /// The open cards that are not Pinned, cut at the Bench line.
    public static func cut(_ entries: [BoardCard]) -> BenchLineCut<BoardCard> {
        BenchLineCut(sorted(entries).filter { !$0.isPinned }, isLine: \.isBenchLine)
    }

    /// The one-time import of the old three sections: how many of the open cards of `cards` that are not Pinned, in order,
    /// are above the Bench line when `places` In Play places hold them (see `TopicTable.importBenchLine`). It is the
    /// count up to the last card that the old Board showed. `openPlaceOrders` are the Open Place rows, each of which
    /// held a place in its order among the cards.
    static func cardsAboveInTheOldSections(_ cards: [BoardCard], openPlaceOrders: [Double], places: Int) -> Int {
        let zone = sorted(cards).filter { !$0.isPinned }
        var free = places
        var above = 0
        var pendingPlaces = openPlaceOrders.filter(\.isFinite).sorted()[...]
        for (index, card) in zone.enumerated() {
            while let place = pendingPlaces.first, place < rank(card) {
                pendingPlaces = pendingPlaces.dropFirst()
                if free > 0 { free -= 1 }
            }
            let isGuest: Bool
            switch card {
            case .topic(let record): isGuest = record.isGuest
            case .session(let session): isGuest = session.isGuest
            case .benchLine: continue
            }
            if isGuest { above = index + 1 }
            else if free > 0 {
                free -= 1
                above = index + 1
            } else if case .session = card { above = index + 1 }
        }
        return above
    }

    /// The first Bench line of an Environment: the change that puts it after the first `count` of the open cards of
    /// `cards` that are not Pinned. It holds the line and, only when no finite order fits between the card before it and
    /// the one after, the cards that are not Pinned with the orders 0, 1, 2… that make room. No other card changes.
    static func placingFirstBenchLine(after count: Int, in cards: [BoardCard]) -> BoardChange {
        let zone = sorted(cards).filter { !$0.isPinned }
        let index = min(max(count, 0), zone.count)
        let lower = index > 0 ? rank(zone[index - 1]) : nil, upper = index < zone.count ? rank(zone[index]) : nil
        if let order = rank(between: lower, and: upper) { return BoardChange([.benchLine(order: order)]) }
        let renumbered = zone.enumerated().map { $1.with(order: Double($0)) }
        return BoardChange(renumbered + [.benchLine(order: Double(index) - 0.5)])
    }

    /// A move stays among the entries with the same pin: an anchor in the other part puts the entry at the edge of its
    /// own. The Bench line is a neighbor like a card, so a card moves across it. A Board Session that crosses from above
    /// the line to below it leaves the Board.
    public static func moving(_ id: BoardCardID, to placement: TopicPlacement, in entries: [BoardCard]) throws -> BoardChange {
        let original = sorted(entries)
        guard let source = original.first(where: { $0.id == id }) else { throw Failure.sourceUnavailable }
        guard let anchor = original.first(where: { $0.id == placement.anchorID }) else { throw Failure.anchorUnavailable }
        let zone = original.filter { $0.isPinned == source.isPinned }
        let target: TopicPlacement
        if anchor.isPinned == source.isPinned { target = placement }
        else { target = source.isPinned ? .after(zone.last!.id) : .before(zone.first!.id) }
        guard id != target.anchorID else { return BoardChange([]) }
        var ordered = zone.filter { $0.id != id }
        let anchorIndex = ordered.firstIndex { $0.id == target.anchorID }!
        let index: Int
        switch target {
        case .before: index = anchorIndex
        case .after: index = anchorIndex + 1
        }
        ordered.insert(source, at: index)
        guard ordered.map(\.id) != zone.map(\.id) else { return BoardChange([]) }
        if !source.isPinned, crossing(ordered, from: zone) != [] { return landing(ordered, from: zone) }
        return BoardChange(placing(source, at: index, in: ordered, others: original.filter { $0.isPinned != source.isPinned }))
    }

    /// Pin puts the card, a Topic or a Board Session, last among the Pinned cards. Unpin puts it last above the Bench
    /// line (ADR 0106).
    public static func pinning(_ id: BoardCardID, _ pinned: Bool, in entries: [BoardCard]) throws -> BoardChange {
        guard let found = sorted(entries).first(where: { $0.id == id }), !found.isBenchLine else { throw Failure.sourceUnavailable }
        guard found.isPinned != pinned else { return BoardChange([]) }
        guard pinned else { return appendingAboveLine(found.pinned(false), in: entries) }
        return BoardChange(inserting(found.pinned(true), in: entries))
    }

    /// Places a Topic that Reopen or Start Fresh brings back at the top of the Bench: first below the Bench line. A
    /// Pinned Topic has no Bench, so it goes last among the Pinned cards.
    public static func inserting(_ record: TopicRecord, in entries: [BoardCard]) -> [BoardCard] {
        inserting(.topic(record), in: entries)
    }

    private static func inserting(_ source: BoardCard, in entries: [BoardCard]) -> [BoardCard] {
        let original = sorted(entries).filter { $0.id != source.id }
        var zone = original.filter { $0.isPinned == source.isPinned }
        let index = source.isPinned ? zone.count : min((zone.firstIndex(where: \.isBenchLine) ?? zone.count) + 1, zone.count)
        zone.insert(source, at: index)
        return placing(source, at: index, in: zone, others: original.filter { $0.isPinned != source.isPinned })
    }

    /// A new Topic, or a card that Unpin brings back, goes directly above the Bench line (D2, D7): last above it, and no
    /// other card moves.
    public static func appendingAboveLine(_ card: BoardCard, in entries: [BoardCard]) -> BoardChange {
        var zone = unpinnedZone(entries).filter { $0.id != card.id }
        zone.insert(card, at: zone.firstIndex(where: \.isBenchLine)!)
        return BoardChange(normalized(zone, from: unpinnedZone(entries)))
    }

    /// A new Topic goes directly above the Bench line.
    static func appendingAboveLine(_ record: TopicRecord, in entries: [BoardCard]) -> BoardChange {
        appendingAboveLine(.topic(record), in: entries)
    }

    /// Puts a new Board Session directly above the Bench line, as a new Topic goes.
    static func appendingBoardSession(_ session: BoardSession, in entries: [BoardCard]) -> BoardChange {
        var session = session
        // NaN is never an index, so a renumber gives the new Board Session its order too.
        session.order = .nan
        return appendingAboveLine(.session(session), in: entries)
    }

    /// Choose Unbenched (ADR 0107): `chosen` go above the Bench line in this order, and every other card that is not Pinned goes
    /// below it in its current relative order. A Board Session that was above and is not chosen leaves the Board.
    public static func choosingUnbenched(_ chosen: [BoardCardID], in entries: [BoardCard]) throws -> BoardChange {
        guard Set(chosen).count == chosen.count else { throw Failure.chosenTwice }
        let original = unpinnedZone(entries)
        let cards = try chosen.map { id in
            guard let entry = sorted(entries).first(where: { $0.id == id }) else { throw Failure.sourceUnavailable }
            guard !entry.isBenchLine else { throw Failure.benchLine }
            guard !entry.isPinned else { throw Failure.pinned }
            return entry
        }
        let taken = Set(chosen)
        let others = original.filter { !$0.isBenchLine && !taken.contains($0.id) }
        return landing(cards + [original.first(where: \.isBenchLine)!] + others, from: original)
    }

    /// Replace from Bench: `benched`, below the Bench line, takes the position of `card`, above it, and `card` goes to
    /// the end of the list. A Board Session that goes there leaves the Board.
    public static func replacingFromBench(_ card: BoardCardID, with benched: BoardCardID, in entries: [BoardCard]) throws -> BoardChange {
        let original = unpinnedZone(entries)
        let cut = BenchLineCut(original, isLine: \.isBenchLine)
        guard let replaced = cut.above.first(where: { $0.id == card }) else { throw Failure.notAboveLine }
        guard let incoming = cut.below.first(where: { $0.id == benched }) else { throw Failure.notBelowLine }
        let swapped = original.filter { $0.id != benched }.map { $0.id == card ? incoming : $0 }
        return landing(swapped + [replaced], from: original)
    }

    /// A trade: two cards that are not Pinned exchange their positions, and no other card moves, across the Bench line
    /// too. A Board Session that lands below the line leaves the Board.
    public static func trading(_ card: BoardCardID, with other: BoardCardID, in entries: [BoardCard]) throws -> BoardChange {
        let all = sorted(entries)
        guard let source = all.first(where: { $0.id == card }) else { throw Failure.sourceUnavailable }
        guard let anchor = all.first(where: { $0.id == other }) else { throw Failure.anchorUnavailable }
        guard !source.isBenchLine, !anchor.isBenchLine else { throw Failure.benchLine }
        guard !source.isPinned, !anchor.isPinned else { throw Failure.pinned }
        let original = unpinnedZone(entries)
        return landing(original.map { $0.id == card ? anchor : $0.id == other ? source : $0 }, from: original)
    }

    /// Bench: the card above the Bench line goes first below it. A Board Session leaves the Board.
    public static func benching(_ id: BoardCardID, in entries: [BoardCard]) throws -> BoardChange {
        let original = unpinnedZone(entries)
        let cut = BenchLineCut(original, isLine: \.isBenchLine)
        guard let entry = cut.above.first(where: { $0.id == id }) else { throw Failure.notAboveLine }
        return landing(cut.above.filter { $0.id != id } + [original.first(where: \.isBenchLine)!, entry] + cut.below, from: original)
    }

    /// Unbench: the card below the Bench line goes last above it, and no other card moves.
    public static func unbenching(_ id: BoardCardID, in entries: [BoardCard]) throws -> BoardChange {
        let cut = BenchLineCut(unpinnedZone(entries), isLine: \.isBenchLine)
        guard let entry = cut.below.first(where: { $0.id == id }) else { throw Failure.notBelowLine }
        return appendingAboveLine(entry, in: entries)
    }

    /// Raise the Bench line: it moves above the last card above it, which is below it now. A Board Session leaves the
    /// Board then, live or Dormant. With no card above it, nothing changes.
    public static func raisingBenchLine(in entries: [BoardCard]) -> BoardChange {
        let original = unpinnedZone(entries)
        let cut = BenchLineCut(original, isLine: \.isBenchLine)
        guard let passed = cut.above.last else { return BoardChange([]) }
        return landingLine(in: Array(cut.above.dropLast()) + [original.first(where: \.isBenchLine)!, passed] + cut.below, from: original)
    }

    /// Lower the Bench line: it moves below the first card below it, which is above it now. With no card below it,
    /// nothing changes.
    public static func loweringBenchLine(in entries: [BoardCard]) -> BoardChange {
        let original = unpinnedZone(entries)
        let cut = BenchLineCut(original, isLine: \.isBenchLine)
        guard let passed = cut.below.first else { return BoardChange([]) }
        return landingLine(in: cut.above + [passed, original.first(where: \.isBenchLine)!] + Array(cut.below.dropFirst()), from: original)
    }

    /// Moves the Bench line to directly after the card `id`, or, with no `id`, above the first card that is not Pinned. A
    /// Board Session that was above and is below now leaves the Board.
    public static func movingBenchLine(after id: BoardCardID?, in entries: [BoardCard]) throws -> BoardChange {
        if let id {
            guard let anchor = sorted(entries).first(where: { $0.id == id }) else { throw Failure.anchorUnavailable }
            guard !anchor.isBenchLine else { throw Failure.benchLine }
            guard !anchor.isPinned else { throw Failure.pinned }
        }
        let original = unpinnedZone(entries)
        var zone = original.filter { !$0.isBenchLine }
        zone.insert(original.first(where: \.isBenchLine)!, at: id.map { id in zone.firstIndex { $0.id == id }! + 1 } ?? 0)
        return landingLine(in: zone, from: original)
    }

    /// The open cards that are not Pinned in order, with the Bench line. A list with no Bench line gets one last.
    private static func unpinnedZone(_ entries: [BoardCard]) -> [BoardCard] {
        let zone = sorted(entries).filter { !$0.isPinned }
        return zone.contains(where: \.isBenchLine) ? zone : zone + [.benchLine(order: .nan)]
    }

    /// The Board Sessions that are above the Bench line in `original` and below it in `zone`.
    private static func crossing(_ zone: [BoardCard], from original: [BoardCard]) -> [String] {
        let above = Set(BenchLineCut(original, isLine: \.isBenchLine).above.map(\.id))
        return BenchLineCut(zone, isLine: \.isBenchLine).below.compactMap { card in
            if case .session(let session) = card, above.contains(card.id) { return session.id }
            return nil
        }
    }

    /// `zone` as the new order: each Board Session that `crossing` finds leaves the Board, since the Bench holds only
    /// Topics.
    private static func landing(_ zone: [BoardCard], from original: [BoardCard]) -> BoardChange {
        let ended = crossing(zone, from: original)
        let kept = zone.filter { card in
            if case .session(let session) = card { return !ended.contains(session.id) }
            return true
        }
        return BoardChange(normalized(kept, from: original), endedSessions: ended)
    }

    /// `zone` as the new order when only the Bench line moved: the line takes an order between its new neighbors, and no
    /// card changes. Only when no finite order fits there, every card that is not Pinned is renumbered. Each Board Session
    /// that `crossing` finds leaves the Board, so the neighbors are the cards that stay.
    private static func landingLine(in zone: [BoardCard], from original: [BoardCard]) -> BoardChange {
        let ended = crossing(zone, from: original)
        let kept = zone.filter { card in
            if case .session(let session) = card { return !ended.contains(session.id) }
            return true
        }
        let index = kept.firstIndex(where: \.isBenchLine)!
        return BoardChange(placing(kept[index], at: index, in: kept, others: []), endedSessions: ended)
    }

    /// Gives `source`, at `index` in `zone`, an order between its neighbors there, or renumbers every open entry
    /// when no order fits between them.
    private static func placing(_ source: BoardCard, at index: Int, in zone: [BoardCard], others: [BoardCard]) -> [BoardCard] {
        if let value = rank(between: index > 0 ? rank(zone[index - 1]) : nil,
                            and: index + 1 < zone.count ? rank(zone[index + 1]) : nil) {
            return [source.with(order: value)]
        }
        let renumbered = normalized(source.isPinned ? zone + others : others + zone)
        return renumbered.contains { $0.id == source.id } ? renumbered : renumbered + [source]
    }

    private static func rank(_ entry: BoardCard) -> Double {
        guard let order = entry.order, order.isFinite else { return 0 }
        return order
    }

    private static func rank(between lower: Double?, and upper: Double?) -> Double? {
        let candidate: Double
        switch (lower, upper) {
        case (nil, nil): return -1
        case (nil, let upper?): candidate = upper - 1 < upper ? upper - 1 : upper.nextDown
        case (let lower?, nil): candidate = lower + 1 > lower ? lower + 1 : lower.nextUp
        case (let lower?, let upper?):
            guard lower < upper else { return nil }
            let midpoint = lower / 2 + upper / 2
            candidate = midpoint > lower && midpoint < upper ? midpoint : lower.nextUp
        }
        guard candidate.isFinite, lower.map({ candidate > $0 }) ?? true,
              upper.map({ candidate < $0 }) ?? true else { return nil }
        return candidate
    }

    /// Numbers `entries` 0, 1, 2… and returns those that differ from their entry in `original`: a new order, a new
    /// mark, or an entry that `original` does not have.
    private static func normalized(_ entries: [BoardCard], from original: [BoardCard]? = nil) -> [BoardCard] {
        let original = original ?? entries
        return entries.enumerated().compactMap { index, entry in
            let placed = entry.with(order: Double(index))
            return original.contains(placed) ? nil : placed
        }
    }
}
