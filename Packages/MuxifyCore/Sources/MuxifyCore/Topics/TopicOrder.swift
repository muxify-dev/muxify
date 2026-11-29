import Foundation

/// One card of the Board's order: an open Topic or a Board Session (ADR 0106). The Bench line is not a card: it has no
/// id, so no card operation can name it.
public enum BoardCardID: Hashable, Sendable {
    case topic(String)
    /// A Board Session, by its id: the row id of the `board_sessions` table.
    case session(String)
}

/// A Board Session: the row of the `board_sessions` table that gives a No Topic Session a card on the Board. It keeps
/// the card's order, in the same scale as the Topic records, its Pin, and the Session's Remembered Session, in the shape
/// of one entry of a Topic record's `sessions`. The live Session points at it with `@muxify_session_id`, so a tmux
/// restart does not end it: with no such Session, the Board Session is Dormant, and Reopen creates its Session again.
public struct BoardSession: Codable, Equatable, Sendable {
    /// The tmux option where an older Muxify kept the order of a Session's card, its Lock. Muxify reads it once, to
    /// import that card as a Board Session.
    public static let legacyOption = "@muxify_lock"

    public let id: String
    public var order: Double
    /// The card is Pinned, as a Pinned Topic is: above every card that is not Pinned, and so above the Bench line.
    public var isPinned: Bool
    public var session: JSONValue

    public init(id: String, order: Double, isPinned: Bool = false, session: JSONValue = .object([:])) {
        self.id = id
        self.order = order
        self.isPinned = isPinned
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

    private enum CodingKeys: String, CodingKey { case id, order, isPinned = "pinned", guest, session }

    /// As every key of the `environment` subscription, each one but the id decodes when it is missing.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try values.decode(String.self, forKey: .id), order: try values.decodeIfPresent(Double.self, forKey: .order) ?? 0,
                  isPinned: try values.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false,
                  session: try values.decodeIfPresent(JSONValue.self, forKey: .session) ?? .object([:]))
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(order, forKey: .order)
        // An optional key: absent is false, so the row of a card that is not Pinned reads as before.
        if isPinned { try values.encode(isPinned, forKey: .isPinned) }
        // The Guest mark is gone from the domain, but protocol 2 never lets a key leave (ADR 0086, rule 1), so the old
        // key still goes out, always false.
        try values.encode(false, forKey: .guest)
        try values.encode(session, forKey: .session)
    }
}

/// A card of the Board: an open or Settled Topic, or a Board Session.
public enum BoardCard: Equatable, Sendable {
    case topic(TopicRecord)
    case session(BoardSession)

    public static func all(records: [TopicRecord], boardSessions: [BoardSession] = []) -> [BoardCard] {
        records.map(BoardCard.topic) + boardSessions.map(BoardCard.session)
    }

    public var id: BoardCardID {
        switch self {
        case .topic(let record): return .topic(record.id)
        case .session(let session): return .session(session.id)
        }
    }

    public var order: Double? {
        switch self {
        case .topic(let record): return record.order
        case .session(let session): return session.order
        }
    }

    public var isPinned: Bool {
        switch self {
        case .topic(let record): return record.isPinned
        case .session(let session): return session.isPinned
        }
    }

    /// The order as the sort reads it: a card with no finite order counts as 0.
    var rank: Double {
        guard let order, order.isFinite else { return 0 }
        return order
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
        }
    }
}

/// The Board as its order operations see it: the Pinned cards, then the other cards cut at the Bench line, those above
/// it, which show, and those below it, the Bench (ADR 0106), and the line's own stored order. The line is not a card, so
/// a card list never holds it. Every operation of `TopicOrder` takes a cut and puts the arrangement that it wants back
/// through `landing`.
public struct BenchLineCut<Card> {
    public let pinned: [Card]
    public let above: [Card]
    public let below: [Card]
    /// The order of the Bench line, in the same scale as the cards' orders.
    public let line: Double

    public init(pinned: [Card] = [], above: [Card], below: [Card], line: Double) {
        self.pinned = pinned
        self.above = above
        self.below = below
        self.line = line
    }

    public func compactMap<T>(_ transform: (Card) -> T?) -> BenchLineCut<T> {
        BenchLineCut<T>(pinned: pinned.compactMap(transform), above: above.compactMap(transform),
                        below: below.compactMap(transform), line: line)
    }
}

extension BenchLineCut where Card == BoardCard {
    /// The open cards of `cards` in order, cut by their order at the Bench line `line`: a card whose order is not past
    /// the line's is above it, so a card and the line with one order put the card above.
    public init(_ cards: [BoardCard], line: Double) {
        let open = TopicOrder.sorted(cards)
        let others = open.filter { !$0.isPinned }
        self.init(pinned: open.filter(\.isPinned), above: others.filter { $0.rank <= line },
                  below: others.filter { $0.rank > line }, line: line)
    }

    var cards: [BoardCard] { pinned + above + below }

    func card(_ id: BoardCardID) -> BoardCard? { cards.first { $0.id == id } }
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

/// What a change of the Board writes: the cards with a new order, the Bench line's new order when it moved, and the
/// Board Sessions whose cards leave the Board.
public struct BoardChange: Equatable, Sendable {
    public var entries: [BoardCard]
    public var benchLine: Double?
    public var endedSessions: [String]

    public init(_ entries: [BoardCard] = [], benchLine: Double? = nil, endedSessions: [String] = []) {
        self.entries = entries
        self.benchLine = benchLine
        self.endedSessions = endedSessions
    }
}

extension Array where Element == BoardCard {
    public var records: [TopicRecord] {
        compactMap { if case .topic(let record) = $0 { return record }; return nil }
    }

    public var boardSessions: [BoardSession] {
        compactMap { if case .session(let session) = $0 { return session }; return nil }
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

/// The order of the Board (ADR 0106). Topics and Board Sessions share it, with the Bench line, and a Board Session moves
/// and clamps by the rules of a Topic that is not Pinned. Each operation takes the Board's `BenchLineCut` and returns
/// only what it changed.
///
/// The Sidebar shows the cards above the Bench line and hides those below it. The Bench holds only Topics: a change that
/// would send a Board Session from above the line to below it takes its card off the Board.
public enum TopicOrder {
    public enum Failure: Error, CustomStringConvertible {
        case sourceUnavailable, anchorUnavailable
        /// Replace from Bench and Bench: the card is not above the Bench line. Replace from Bench and Unbench: the card
        /// is not below it.
        case notAboveLine, notBelowLine
        /// A Pinned card is neither above nor below the Bench line.
        case pinned
        /// Choose Unbenched: a card is chosen twice.
        case chosenTwice

        public var description: String {
            switch self {
            case .sourceUnavailable: return "The card is no longer on the Board."
            case .anchorUnavailable: return "The card at the drop position is no longer on the Board."
            case .notAboveLine: return "The card is not above the Bench line: it is below it, or Pinned."
            case .notBelowLine: return "The card is not below the Bench line."
            case .pinned: return "A Pinned card is neither above nor below the Bench line."
            case .chosenTwice: return "A card is chosen twice."
            }
        }
    }

    /// The open cards, the Pinned cards first, then the others; each part in its own hand-set order.
    public static func sorted(_ entries: [BoardCard]) -> [BoardCard] {
        entries.filter(\.isOpen).sorted {
            if $0.isPinned != $1.isPinned { return $0.isPinned }
            if $0.rank != $1.rank { return $0.rank < $1.rank }
            if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
            return $0.tieBreak < $1.tieBreak
        }
    }

    /// The card `id` when it exists and is not Pinned: the cards that cross the Bench line, trade or anchor it. A card
    /// that is not there throws `missing`.
    static func unpinnedCard(_ id: BoardCardID, in cut: BenchLineCut<BoardCard>, missing: Failure = .sourceUnavailable) throws -> BoardCard {
        guard let card = cut.card(id) else { throw missing }
        guard !card.isPinned else { throw Failure.pinned }
        return card
    }

    // MARK: - The operations

    /// A move stays among the cards with the same pin: an anchor in the other part puts the card at the edge of its own.
    /// The Bench line is a neighbor like a card, so a card moves across it. A Board Session that crosses from above the
    /// line to below it leaves the Board.
    public static func moving(_ id: BoardCardID, to placement: TopicPlacement, in cut: BenchLineCut<BoardCard>) throws -> BoardChange {
        guard let source = cut.card(id) else { throw Failure.sourceUnavailable }
        guard let anchor = cut.card(placement.anchorID) else { throw Failure.anchorUnavailable }
        guard id != placement.anchorID else { return BoardChange() }
        let original = source.isPinned ? cut.pinned.map(Slot.card) : cut.slots
        let target: TopicPlacement? = anchor.isPinned == source.isPinned ? placement : nil
        var slots = original.filter { $0.id != .card(id) }
        let index: Int
        switch (target, source.isPinned) {
        case (.before(let anchor)?, _): index = slots.firstIndex { $0.id == .card(anchor) }!
        case (.after(let anchor)?, _): index = slots.firstIndex { $0.id == .card(anchor) }! + 1
        case (nil, true): index = slots.count
        case (nil, false): index = 0
        }
        slots.insert(.card(source), at: index)
        guard slots.map(\.id) != original.map(\.id) else { return BoardChange() }
        return source.isPinned ? numbering(slots, moved: [.card(id)]) : cut.landing(slots, moved: [.card(id)])
    }

    /// Pin puts the card, a Topic or a Board Session, last among the Pinned cards. Unpin puts it last above the Bench
    /// line (ADR 0106).
    public static func pinning(_ id: BoardCardID, _ pinned: Bool, in cut: BenchLineCut<BoardCard>) throws -> BoardChange {
        guard let found = cut.card(id) else { throw Failure.sourceUnavailable }
        guard found.isPinned != pinned else { return BoardChange() }
        guard pinned else { return placingLastAbove(found.pinned(false), in: cut) }
        return numbering((cut.pinned + [found.pinned(true)]).map(Slot.card), moved: [.card(id)])
    }

    /// Places a Topic that Reopen or Start Fresh brings back at the top of the Bench: first below the Bench line. A
    /// Pinned Topic has no Bench, so it goes last among the Pinned cards.
    public static func inserting(_ card: BoardCard, in cut: BenchLineCut<BoardCard>) -> BoardChange {
        guard !card.isPinned else { return numbering((cut.pinned.filter { $0.id != card.id } + [card]).map(Slot.card), moved: [.card(card.id)]) }
        return cut.landing(above: cut.above.filter { $0.id != card.id }, below: [card] + cut.below.filter { $0.id != card.id },
                           moved: [.card(card.id)])
    }

    /// A new Topic, a new Board Session, a card that Unpin brings back and a card that Unbench brings up go directly
    /// above the Bench line: last above it, and no other card moves.
    public static func placingLastAbove(_ card: BoardCard, in cut: BenchLineCut<BoardCard>) -> BoardChange {
        cut.landing(above: cut.above.filter { $0.id != card.id } + [card], below: cut.below.filter { $0.id != card.id },
                    moved: [.card(card.id)])
    }

    /// Choose Unbenched (ADR 0107): `chosen` go above the Bench line in this order, and every other card that is not
    /// Pinned goes below it in its current relative order. A Board Session that was above and is not chosen leaves the
    /// Board.
    public static func choosingUnbenched(_ chosen: [BoardCardID], in cut: BenchLineCut<BoardCard>) throws -> BoardChange {
        guard Set(chosen).count == chosen.count else { throw Failure.chosenTwice }
        let cards = try chosen.map { try unpinnedCard($0, in: cut) }
        let taken = Set(chosen)
        let others = (cut.above + cut.below).filter { !taken.contains($0.id) }
        // The Benched cards that stay Benched keep their orders; everything else is placed before them.
        let staying = Set(cut.below.map(\.id)).subtracting(taken)
        let moved = Set((cards + others).map(\.id).filter { !staying.contains($0) }.map(SlotID.card) + [.line])
        return cut.landing(above: cards, below: others, moved: moved)
    }

    /// Replace from Bench: `benched`, below the Bench line, takes the position of `card`, above it, and `card` goes to
    /// the end of the list. A Board Session that goes there leaves the Board.
    public static func replacingFromBench(_ card: BoardCardID, with benched: BoardCardID, in cut: BenchLineCut<BoardCard>) throws -> BoardChange {
        guard let replaced = cut.above.first(where: { $0.id == card }) else { throw Failure.notAboveLine }
        guard let incoming = cut.below.first(where: { $0.id == benched }) else { throw Failure.notBelowLine }
        return cut.landing(above: cut.above.map { $0.id == card ? incoming : $0 },
                           below: cut.below.filter { $0.id != benched } + [replaced], moved: [.card(card), .card(benched)])
    }

    /// A trade: two cards that are not Pinned exchange their positions, and no other card moves, across the Bench line
    /// too. A Board Session that lands below the line leaves the Board.
    public static func trading(_ card: BoardCardID, with other: BoardCardID, in cut: BenchLineCut<BoardCard>) throws -> BoardChange {
        let source = try unpinnedCard(card, in: cut)
        let anchor = try unpinnedCard(other, in: cut, missing: .anchorUnavailable)
        func swapped(_ cards: [BoardCard]) -> [BoardCard] { cards.map { $0.id == card ? anchor : $0.id == other ? source : $0 } }
        return cut.landing(above: swapped(cut.above), below: swapped(cut.below), moved: [.card(card), .card(other)])
    }

    /// Bench: the card above the Bench line goes first below it. A Board Session leaves the Board.
    public static func benching(_ id: BoardCardID, in cut: BenchLineCut<BoardCard>) throws -> BoardChange {
        guard let card = cut.above.first(where: { $0.id == id }) else { throw Failure.notAboveLine }
        return cut.landing(above: cut.above.filter { $0.id != id }, below: [card] + cut.below, moved: [.card(id)])
    }

    /// Unbench: the card below the Bench line goes last above it, and no other card moves.
    public static func unbenching(_ id: BoardCardID, in cut: BenchLineCut<BoardCard>) throws -> BoardChange {
        guard let card = cut.below.first(where: { $0.id == id }) else { throw Failure.notBelowLine }
        return placingLastAbove(card, in: cut)
    }

    /// Raise the Bench line: it moves above the last card above it, which is below it now. A Board Session leaves the
    /// Board then, live or Dormant. With no card above it, nothing changes.
    public static func raisingBenchLine(in cut: BenchLineCut<BoardCard>) -> BoardChange {
        guard let passed = cut.above.last else { return BoardChange() }
        return cut.landing(above: Array(cut.above.dropLast()), below: [passed] + cut.below, moved: [.line])
    }

    /// Lower the Bench line: it moves below the first card below it, which is above it now. With no card below it,
    /// nothing changes.
    public static func loweringBenchLine(in cut: BenchLineCut<BoardCard>) -> BoardChange {
        guard let passed = cut.below.first else { return BoardChange() }
        return cut.landing(above: cut.above + [passed], below: Array(cut.below.dropFirst()), moved: [.line])
    }

    /// Moves the Bench line to directly after the card `id`, or, with no `id`, above the first card that is not Pinned. A
    /// Board Session that was above and is below now leaves the Board.
    public static func movingBenchLine(after id: BoardCardID?, in cut: BenchLineCut<BoardCard>) throws -> BoardChange {
        if let id { _ = try unpinnedCard(id, in: cut, missing: .anchorUnavailable) }
        let cards = cut.above + cut.below
        let count = id.map { id in cards.firstIndex { $0.id == id }! + 1 } ?? 0
        return cut.landing(above: Array(cards[..<count]), below: Array(cards[count...]), moved: [.line])
    }

    // MARK: - Landing

    /// An entry of the order that is not Pinned: a card or the Bench line.
    enum SlotID: Hashable {
        case card(BoardCardID)
        case line
    }

    enum Slot: Equatable {
        case card(BoardCard)
        case line(Double)

        var id: SlotID {
            switch self {
            case .card(let card): return .card(card.id)
            case .line: return .line
            }
        }

        var rank: Double {
            switch self {
            case .card(let card): return card.rank
            case .line(let order): return order
            }
        }

        func with(order: Double) -> Slot {
            switch self {
            case .card(let card): return .card(card.with(order: order))
            case .line: return .line(order)
            }
        }
    }

    /// `slots` with a new order for each of `moved`, and the entries that changed. A moved entry gets a finite order
    /// strictly between the entries on each side of it that did not move, and no other entry changes. Only when no such
    /// order fits, because the entries that stay are not in increasing order or two of them have no room between them,
    /// every entry is numbered 0, 1, 2… by its place.
    static func numbering(_ slots: [Slot], moved: Set<SlotID>) -> BoardChange {
        let placed = fitting(slots, moved: moved) ?? slots.enumerated().map { $1.with(order: Double($0)) }
        var change = BoardChange()
        for (old, new) in zip(slots, placed) where moved.contains(old.id) || old != new {
            switch new {
            case .card(let card): change.entries.append(card)
            case .line(let order): change.benchLine = order
            }
        }
        return change
    }

    private static func fitting(_ slots: [Slot], moved: Set<SlotID>) -> [Slot]? {
        let staying = slots.filter { !moved.contains($0.id) }.map(\.rank)
        guard zip(staying, staying.dropFirst()).allSatisfy({ $0 < $1 }) else { return nil }
        var placed = slots
        var start = 0
        while start < slots.count {
            guard moved.contains(slots[start].id) else {
                start += 1
                continue
            }
            let end = slots[start...].firstIndex { !moved.contains($0.id) } ?? slots.count
            guard let orders = spread(end - start, between: start > 0 ? slots[start - 1].rank : nil,
                                      and: end < slots.count ? slots[end].rank : nil) else { return nil }
            for (offset, order) in orders.enumerated() { placed[start + offset] = slots[start + offset].with(order: order) }
            start = end
        }
        return placed
    }

    /// `count` increasing, finite orders strictly between `lower` and `upper`; nil when they do not fit. With neither
    /// bound the first order is -1.
    private static func spread(_ count: Int, between lower: Double?, and upper: Double?) -> [Double]? {
        let orders: [Double]
        switch (lower, upper) {
        case (nil, nil): orders = (0..<count).map { Double($0) - 1 }
        case (let lower?, nil): orders = (0..<count).map { lower + Double($0 + 1) }
        case (nil, let upper?): orders = (0..<count).map { upper - Double(count - $0) }
        case (let lower?, let upper?):
            orders = (0..<count).map { index in
                let share = Double(index + 1) / Double(count + 1)
                return lower * (1 - share) + upper * share
            }
        }
        guard orders.allSatisfy(\.isFinite), zip(orders, orders.dropFirst()).allSatisfy({ $0 < $1 }),
              orders.first.map({ first in lower.map { first > $0 } ?? true }) ?? true,
              orders.last.map({ last in upper.map { last < $0 } ?? true }) ?? true else { return nil }
        return orders
    }
}

extension BenchLineCut where Card == BoardCard {
    /// The cards that are not Pinned and the Bench line, in order.
    fileprivate var slots: [TopicOrder.Slot] { above.map(TopicOrder.Slot.card) + [.line(line)] + below.map(TopicOrder.Slot.card) }

    /// The arrangement `above`, the line and `below` as the new order of the cards that are not Pinned, when this cut is
    /// the order now: the one place where every operation turns an arrangement into writes. The entries in `moved` get
    /// an order between their new neighbors and nothing else changes (`TopicOrder.numbering`). Each Board Session that
    /// was above the line and is below it leaves the Board, since the Bench holds only Topics, and the neighbors are the
    /// cards that stay. An arrangement that changes no card's side or place changes nothing.
    fileprivate func landing(above newAbove: [BoardCard], below newBelow: [BoardCard], moved: Set<TopicOrder.SlotID>) -> BoardChange {
        guard newAbove.map(\.id) != above.map(\.id) || newBelow.map(\.id) != below.map(\.id) else { return BoardChange() }
        let wasAbove = Set(above.map(\.id))
        let ended = newBelow.compactMap { card -> String? in
            if case .session(let session) = card, wasAbove.contains(card.id) { return session.id }
            return nil
        }
        let kept = newBelow.filter { card in
            if case .session(let session) = card { return !ended.contains(session.id) }
            return true
        }
        var change = TopicOrder.numbering(newAbove.map(TopicOrder.Slot.card) + [.line(line)] + kept.map(TopicOrder.Slot.card), moved: moved)
        change.endedSessions = ended
        return change
    }

    /// `landing` of the arrangement `slots`, which holds the Bench line among the cards.
    fileprivate func landing(_ slots: [TopicOrder.Slot], moved: Set<TopicOrder.SlotID>) -> BoardChange {
        let index = slots.firstIndex { $0.id == .line }!
        func cards(_ part: ArraySlice<TopicOrder.Slot>) -> [BoardCard] {
            part.compactMap { if case .card(let card) = $0 { return card }; return nil }
        }
        return landing(above: cards(slots[..<index]), below: cards(slots[(index + 1)...]), moved: moved)
    }
}
