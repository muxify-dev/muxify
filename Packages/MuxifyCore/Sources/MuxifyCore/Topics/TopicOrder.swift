import Foundation

/// One card of the Board's order: an open Topic or a Board Session (ADR 0106). The Bench line is not a card: it has no
/// id, so no card operation can name it.
public enum BoardCardID: Hashable, Sendable {
    case topic(String)
    /// A Board Session, by its id: the row id of the `board_sessions` table.
    case session(String)
}

/// A Board Session: the row of the `board_sessions` table that gives a No Topic Session a card on the Board. It keeps
/// the card's place, in the same scale as the Topic records, its Pin, and the Session's Remembered Session, in the shape
/// of one entry of a Topic record's `sessions`. The live Session points at it with `@muxify_session_id`, so a tmux
/// restart does not end it: with no such Session, the Board Session is Dormant, and Reopen creates its Session again.
public struct BoardSession: Codable, Equatable, Sendable {
    /// The tmux option where an older Muxify kept the order of a Session's card, its Lock. Muxify reads it once, to
    /// import that card as a Board Session.
    public static let legacyOption = "@muxify_lock"

    public let id: String
    /// The card's place as an older Muxify and an older peer read it: a number that the Host keeps in step with the
    /// sort key whenever the order changes (`TopicTable.save`). The Board sorts by `sortKey`.
    public var order: Double
    /// The card's place in the Board's order (ADR 0138). Nil when the row came from a peer or a build that has only
    /// `order`: the sort reads `SortKey(legacyOrder:)` then.
    public var sortKey: SortKey?
    /// The card is Pinned, as a Pinned Topic is: above every card that is not Pinned, and so above the Bench line.
    public var isPinned: Bool
    public var session: JSONValue

    public init(id: String, order: Double, sortKey: SortKey? = nil, isPinned: Bool = false, session: JSONValue = .object([:])) {
        self.id = id
        self.order = order
        self.sortKey = sortKey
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

    /// The session as an older Muxify has it: with no key, so the sort reads its `order`.
    var withoutSortKey: BoardSession {
        var session = self
        session.sortKey = nil
        return session
    }

    private enum CodingKeys: String, CodingKey { case id, order, isPinned = "pinned", guest, session, sortKey = "sort_key" }

    /// As every key of the `environment` subscription, each one but the id decodes when it is missing.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try values.decode(String.self, forKey: .id), order: try values.decodeIfPresent(Double.self, forKey: .order) ?? 0,
                  sortKey: (try? values.decodeIfPresent(SortKey.self, forKey: .sortKey)) ?? nil,
                  isPinned: try values.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false,
                  session: try values.decodeIfPresent(JSONValue.self, forKey: .session) ?? .object([:]))
    }

    public func encode(to encoder: Encoder) throws { try encode(to: encoder, withSortKey: false) }

    /// With `withSortKey`, the row also carries its key, as a peer that declared `sort-keys` reads it (ADR 0140).
    func encode(to encoder: Encoder, withSortKey: Bool) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(order, forKey: .order)
        if withSortKey { try values.encodeIfPresent(sortKey, forKey: .sortKey) }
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

    public var sortKey: SortKey? {
        switch self {
        case .topic(let record): return record.sortKey
        case .session(let session): return session.sortKey
        }
    }

    /// The number that an older Muxify sorted by: a card with no finite number counts as 0.
    var number: Double {
        guard let order, order.isFinite else { return 0 }
        return order
    }

    /// The place as the sort reads it: the sort key, or for a card that has only the number of an older Muxify, the key of
    /// that number (`SortKey.place`).
    var place: SortKey { SortKey.place(key: sortKey, order: order) }

    var isOpen: Bool {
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

    /// The card as an older Muxify has it: with no key, so the sort reads its number.
    var withoutKey: BoardCard {
        switch self {
        case .topic(let record): return .topic(record.withoutSortKey)
        case .session(let session): return .session(session.withoutSortKey)
        }
    }

    fileprivate func with(key: SortKey) -> BoardCard {
        switch self {
        case .topic(var record):
            record.sortKey = key
            return .topic(record)
        case .session(var session):
            session.sortKey = key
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
/// it, which show, and those below it, the Bench (ADR 0106), and the line's own place. The line is not a card, so
/// a card list never holds it. Every operation of `TopicOrder` takes a cut and puts the arrangement that it wants back
/// through `landing`.
public struct BenchLineCut<Card> {
    public let pinned: [Card]
    public let above: [Card]
    public let below: [Card]
    /// The place of the Bench line, in the same scale as the cards' places. Nil when there is no line yet: every card is
    /// above it.
    public let line: SortKey?

    public init(pinned: [Card] = [], above: [Card], below: [Card], line: SortKey?) {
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
    /// The open cards of `cards` in order, cut by their place at the Bench line `line`: a card whose place is not past
    /// the line's is above it, so a card and the line with one place put the card above.
    public init(_ cards: [BoardCard], line: SortKey?) {
        let open = TopicOrder.sorted(cards)
        let others = open.filter { !$0.isPinned }
        func isAbove(_ card: BoardCard) -> Bool { line.map { card.place <= $0 } ?? true }
        self.init(pinned: open.filter(\.isPinned), above: others.filter(isAbove), below: others.filter { !isAbove($0) }, line: line)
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

/// What a change of the Board writes: the cards with a new place, the Bench line's new place when it moved, and the
/// Board Sessions whose cards leave the Board.
public struct BoardChange: Equatable, Sendable {
    public var entries: [BoardCard]
    public var benchLine: SortKey?
    public var endedSessions: [String]

    public init(_ entries: [BoardCard] = [], benchLine: SortKey? = nil, endedSessions: [String] = []) {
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

    /// The open cards, the Pinned cards first, then the others; each part in its own hand-set order, then by creation,
    /// newest first, then by id, for cards with one place.
    public static func sorted(_ entries: [BoardCard]) -> [BoardCard] {
        entries.filter(\.isOpen).sorted {
            if $0.isPinned != $1.isPinned { return $0.isPinned }
            if $0.place != $1.place { return $0.place < $1.place }
            if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
            return $0.tieBreak < $1.tieBreak
        }
    }

    /// The card `id` when it exists and is not Pinned: the cards that cross the Bench line or anchor it. A card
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
    public static func moving(_ id: BoardCardID, to placement: TopicPlacement, in cut: BenchLineCut<BoardCard>,
                              digits: SortKey.DigitSource = .system) throws -> BoardChange {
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
        return source.isPinned ? numbering(slots, moved: [.card(id)], digits: digits) : cut.landing(slots, moved: [.card(id)], digits: digits)
    }

    /// Puts the card at the key `key`, which a peer chose on the shared scale (ADR 0139). The key is the card's own, so the
    /// card sorts there, and its side of the Bench line follows from it: a key at or below the line's is above it, a key
    /// past it is on the Bench, where a Board Session leaves the Board. A Pinned card sorts among the Pinned cards only.
    /// A key that another card of the card's scale has is taken right after that card, so keys stay unique, and a key
    /// that the Bench line has puts the card last above it. A card that is already in that place does not change, so a
    /// second put gives the first one's result.
    public static func putting(_ id: BoardCardID, at key: SortKey, in cut: BenchLineCut<BoardCard>,
                               digits: SortKey.DigitSource = .system) throws -> BoardChange {
        guard let source = cut.card(id) else { throw Failure.sourceUnavailable }
        let peers: [Slot] = (source.isPinned ? cut.pinned.map(Slot.card) : cut.above.map(Slot.card) + [.line(cut.line)] + cut.below.map(Slot.card))
            .filter { $0.id != .card(id) }
        let taken = peers.compactMap(\.key)
        let own = source.place
        // The gap that a tie opens: after the card that has the key, or, for the line's key, last above the line. A card
        // already in that gap keeps its key.
        let gap: (lower: SortKey?, upper: SortKey?)? = if !source.isPinned, key == cut.line {
            (taken.filter { $0 < key }.max(), key)
        } else if taken.contains(key) {
            (key, taken.filter { $0 > key }.min())
        } else {
            nil
        }
        var landed = key
        if let gap {
            let inGap = (gap.lower.map { own > $0 } ?? true) && (gap.upper.map { own < $0 } ?? true)
            landed = inGap ? own : SortKey.newKeys(1, between: gap.lower, and: gap.upper, digits)[0]
        }
        let crosses = !source.isPinned && cut.line.map { landed > $0 } == true
        if crosses, case .session(let session) = source, cut.above.contains(where: { $0.id == id }) {
            return BoardChange(endedSessions: [session.id])
        }
        guard source.sortKey != landed else { return BoardChange() }
        return BoardChange([source.with(key: landed)])
    }

    /// Pin puts the card, a Topic or a Board Session, last among the Pinned cards. Unpin puts it last above the Bench
    /// line (ADR 0106), after `shared` as `placingLastAbove` does.
    public static func pinning(_ id: BoardCardID, _ pinned: Bool, in cut: BenchLineCut<BoardCard>, after shared: SortKey? = nil,
                               digits: SortKey.DigitSource = .system) throws -> BoardChange {
        guard let found = cut.card(id) else { throw Failure.sourceUnavailable }
        guard found.isPinned != pinned else { return BoardChange() }
        guard pinned else { return placingLastAbove(found.pinned(false), in: cut, after: shared, digits: digits) }
        return numbering((cut.pinned + [found.pinned(true)]).map(Slot.card), moved: [.card(id)], packing: .againstLower, digits: digits)
    }

    /// Places a Topic that Reopen or Start Fresh brings back at the top of the Bench: first below the Bench line. A
    /// Pinned Topic has no Bench, so it goes last among the Pinned cards.
    public static func inserting(_ card: BoardCard, in cut: BenchLineCut<BoardCard>, digits: SortKey.DigitSource = .system) -> BoardChange {
        guard !card.isPinned else {
            return numbering((cut.pinned.filter { $0.id != card.id } + [card]).map(Slot.card), moved: [.card(card.id)],
                             packing: .againstLower, digits: digits)
        }
        return cut.landing(above: cut.above.filter { $0.id != card.id }, below: [card] + cut.below.filter { $0.id != card.id },
                           moved: [.card(card.id)], packing: .againstUpper, digits: digits)
    }

    /// A new Topic, a new Board Session, a card that Unpin brings back and a card that Unbench brings up go directly
    /// above the Bench line: last above it, and no other card moves.
    ///
    /// `shared` is the last key above the line of any shown machine, from a client that shows several (ADR 0152). The card
    /// then goes after that key too. When the Bench line is not past `shared`, the line moves to after the card, and each
    /// Benched card that the line passed gets a new key after it, in the same order, so it stays on the Bench.
    public static func placingLastAbove(_ card: BoardCard, in cut: BenchLineCut<BoardCard>, after shared: SortKey? = nil,
                                        digits: SortKey.DigitSource = .system) -> BoardChange {
        let above = cut.above.filter { $0.id != card.id }, below = cut.below.filter { $0.id != card.id }
        guard let shared, above.last.map({ $0.place < shared }) ?? true else {
            return cut.landing(above: above + [card], below: below, moved: [.card(card.id)], packing: .againstLower, digits: digits)
        }
        if cut.line.map({ shared < $0 }) ?? true {
            return BoardChange([card.with(key: SortKey.newKeys(1, between: shared, and: cut.line, digits, packing: .againstLower)[0])])
        }
        let passed = below.prefix { $0.place <= shared }
        let next = below.dropFirst(passed.count).first?.place
        let key = SortKey.newKeys(1, between: shared, and: next, digits, packing: .againstLower)[0]
        let after = SortKey.newKeys(1 + passed.count, between: key, and: next, digits)
        return BoardChange([card.with(key: key)] + zip(passed, after.dropFirst()).map { $0.with(key: $1) }, benchLine: after[0])
    }

    /// Choose Unbenched (ADR 0107): `chosen` go above the Bench line in this order, and every other card that is not
    /// Pinned goes below it in its current relative order. A Board Session that was above and is not chosen leaves the
    /// Board.
    public static func choosingUnbenched(_ chosen: [BoardCardID], in cut: BenchLineCut<BoardCard>,
                                         digits: SortKey.DigitSource = .system) throws -> BoardChange {
        guard Set(chosen).count == chosen.count else { throw Failure.chosenTwice }
        let cards = try chosen.map { try unpinnedCard($0, in: cut) }
        let taken = Set(chosen)
        let others = (cut.above + cut.below).filter { !taken.contains($0.id) }
        // The Benched cards that stay Benched keep their places; everything else is placed before them.
        let staying = Set(cut.below.map(\.id)).subtracting(taken)
        let moved = Set((cards + others).map(\.id).filter { !staying.contains($0) }.map(SlotID.card) + [.line])
        return cut.landing(above: cards, below: others, moved: moved, digits: digits)
    }

    /// Replace from Bench: `benched`, below the Bench line, takes the position of `card`, above it, and `card` goes to
    /// the end of the list. A Board Session that goes there leaves the Board.
    public static func replacingFromBench(_ card: BoardCardID, with benched: BoardCardID, in cut: BenchLineCut<BoardCard>,
                                          digits: SortKey.DigitSource = .system) throws -> BoardChange {
        guard let replaced = cut.above.first(where: { $0.id == card }) else { throw Failure.notAboveLine }
        guard let incoming = cut.below.first(where: { $0.id == benched }) else { throw Failure.notBelowLine }
        return cut.landing(above: cut.above.map { $0.id == card ? incoming : $0 },
                           below: cut.below.filter { $0.id != benched } + [replaced], moved: [.card(card), .card(benched)], digits: digits)
    }

    /// Bench: the card above the Bench line goes first below it. A Board Session leaves the Board.
    public static func benching(_ id: BoardCardID, in cut: BenchLineCut<BoardCard>, digits: SortKey.DigitSource = .system) throws -> BoardChange {
        guard let card = cut.above.first(where: { $0.id == id }) else { throw Failure.notAboveLine }
        return cut.landing(above: cut.above.filter { $0.id != id }, below: [card] + cut.below, moved: [.card(id)],
                           packing: .againstUpper, digits: digits)
    }

    /// Unbench: the card below the Bench line goes last above it, after `shared` as `placingLastAbove` does.
    public static func unbenching(_ id: BoardCardID, in cut: BenchLineCut<BoardCard>, after shared: SortKey? = nil, digits: SortKey.DigitSource = .system) throws -> BoardChange {
        guard let card = cut.below.first(where: { $0.id == id }) else { throw Failure.notBelowLine }
        return placingLastAbove(card, in: cut, after: shared, digits: digits)
    }

    /// Raise the Bench line: it moves above the last card above it, which is below it now. A Board Session leaves the
    /// Board then, live or Dormant. With no card above it, nothing changes.
    public static func raisingBenchLine(in cut: BenchLineCut<BoardCard>, digits: SortKey.DigitSource = .system) -> BoardChange {
        guard let passed = cut.above.last else { return BoardChange() }
        return cut.landing(above: Array(cut.above.dropLast()), below: [passed] + cut.below, moved: [.line], digits: digits)
    }

    /// Lower the Bench line: it moves below the first card below it, which is above it now. With no card below it,
    /// nothing changes.
    public static func loweringBenchLine(in cut: BenchLineCut<BoardCard>, digits: SortKey.DigitSource = .system) -> BoardChange {
        guard let passed = cut.below.first else { return BoardChange() }
        return cut.landing(above: cut.above + [passed], below: Array(cut.below.dropFirst()), moved: [.line], digits: digits)
    }

    /// Moves the Bench line to directly after the card `id`, or, with no `id`, above the first card that is not Pinned. A
    /// Board Session that was above and is below now leaves the Board.
    public static func movingBenchLine(after id: BoardCardID?, in cut: BenchLineCut<BoardCard>,
                                       digits: SortKey.DigitSource = .system) throws -> BoardChange {
        if let id { _ = try unpinnedCard(id, in: cut, missing: .anchorUnavailable) }
        let cards = cut.above + cut.below
        let count = id.map { id in cards.firstIndex { $0.id == id }! + 1 } ?? 0
        return cut.landing(above: Array(cards[..<count]), below: Array(cards[count...]), moved: [.line], digits: digits)
    }

    // MARK: - Landing

    /// An entry of the order that is not Pinned: a card or the Bench line.
    enum SlotID: Hashable {
        case card(BoardCardID)
        case line
    }

    enum Slot: Equatable {
        case card(BoardCard)
        /// The Bench line, with no key when it has no place yet.
        case line(SortKey?)

        var id: SlotID {
            switch self {
            case .card(let card): return .card(card.id)
            case .line: return .line
            }
        }

        var key: SortKey? {
            switch self {
            case .card(let card): return card.place
            case .line(let key): return key
            }
        }

        func with(key: SortKey) -> Slot {
            switch self {
            case .card(let card): return .card(card.with(key: key))
            case .line: return .line(key)
            }
        }
    }

    /// `slots` with a new key for each entry that does not keep its place, and the entries that changed: the gaps
    /// between the entries that stay get `SortKey.newKeys`, and no entry that stays changes (ADR 0138). A Bench line with
    /// no key that does not move has no place to keep, so it is left out.
    static func numbering(_ slots: [Slot], moved: Set<SlotID>, packing: SortKey.Packing = .middle,
                          digits: SortKey.DigitSource = .system) -> BoardChange {
        let slots = slots.filter { $0.key != nil || moved.contains($0.id) }
        let keys = fillingGaps(slots.map { ($0.key, moved.contains($0.id)) }) { own, lower, upper in
            SortKey.newKeys(own.count, between: lower, and: upper, digits, packing: packing)
        }!
        var change = BoardChange()
        for (index, slot) in slots.enumerated() {
            // A moved card can draw the key it already has. It is in the change all the same: the caller may have changed
            // more than its key, as Reopen and Pin do, and writes only what is in the change.
            guard let key = keys[index] ?? (moved.contains(slot.id) ? slot.key : nil) else { continue }
            switch slot.with(key: key) {
            case .card(let card): change.entries.append(card)
            case .line(let key): change.benchLine = key
            }
        }
        return change
    }

    /// The one walk of the gaps (ADR 0138), on any scale of keys. `entries` are in shown order. An entry stays when it is
    /// not `moved`, has a key, and its key is in the longest strictly increasing run of such entries; the others are
    /// movers. `fill` gives the keys of the movers of one gap, from their own keys and the keys of the staying entries on
    /// each side (nil at an end), and returns nil when it cannot. The result holds each entry whose key changed, by
    /// position; nil when `fill` gave up.
    static func fillingGaps<Key: Comparable>(_ entries: [(key: Key?, moved: Bool)],
                                             fill: (_ own: [Key?], _ lower: Key?, _ upper: Key?) -> [Key]?) -> [Int: Key]? {
        let candidates = entries.indices.filter { !entries[$0].moved && entries[$0].key != nil }
        let staying = Set(longestIncreasingRun(candidates.map { entries[$0].key! }).map { candidates[$0] })
        var changed: [Int: Key] = [:]
        var start = 0
        while start < entries.count {
            guard !staying.contains(start) else {
                start += 1
                continue
            }
            let end = (start..<entries.count).first { staying.contains($0) } ?? entries.count
            guard let keys = fill(entries[start..<end].map(\.key), start > 0 ? entries[start - 1].key : nil,
                                  end < entries.count ? entries[end].key : nil) else { return nil }
            for (offset, key) in keys.enumerated() where entries[start + offset].key != key { changed[start + offset] = key }
            start = end
        }
        return changed
    }

    /// The positions of the longest strictly increasing run of `keys`, in order. The run need not be next to each other.
    static func longestIncreasingRun<Key: Comparable>(_ keys: [Key]) -> [Int] {
        var tails: [Int] = []
        var before = [Int?](repeating: nil, count: keys.count)
        for (index, key) in keys.enumerated() {
            var low = 0, high = tails.count
            while low < high {
                let middle = (low + high) / 2
                if keys[tails[middle]] < key { low = middle + 1 } else { high = middle }
            }
            before[index] = low > 0 ? tails[low - 1] : nil
            if low == tails.count { tails.append(index) } else { tails[low] = index }
        }
        var run: [Int] = []
        var at = tails.last
        while let index = at {
            run.append(index)
            at = before[index]
        }
        return run.reversed()
    }
}

extension BenchLineCut where Card == BoardCard {
    /// The cards that are not Pinned and the Bench line, in order.
    fileprivate var slots: [TopicOrder.Slot] { above.map(TopicOrder.Slot.card) + [.line(line)] + below.map(TopicOrder.Slot.card) }

    /// The arrangement `above`, the line and `below` as the new order of the cards that are not Pinned, when this cut is
    /// the order now: the one place where every operation turns an arrangement into writes. The entries in `moved` get
    /// a key between their new neighbors and nothing else changes (`TopicOrder.numbering`). Each Board Session that
    /// was above the line and is below it leaves the Board, since the Bench holds only Topics, and the neighbors are the
    /// cards that stay. An arrangement that changes no card's side or place changes nothing.
    fileprivate func landing(above newAbove: [BoardCard], below newBelow: [BoardCard], moved: Set<TopicOrder.SlotID>,
                             packing: SortKey.Packing = .middle, digits: SortKey.DigitSource) -> BoardChange {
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
        var change = TopicOrder.numbering(newAbove.map(TopicOrder.Slot.card) + [.line(line)] + kept.map(TopicOrder.Slot.card),
                                          moved: moved, packing: packing, digits: digits)
        change.endedSessions = ended
        return change
    }

    /// `landing` of the arrangement `slots`, which holds the Bench line among the cards.
    fileprivate func landing(_ slots: [TopicOrder.Slot], moved: Set<TopicOrder.SlotID>, digits: SortKey.DigitSource) -> BoardChange {
        let index = slots.firstIndex { $0.id == .line }!
        func cards(_ part: ArraySlice<TopicOrder.Slot>) -> [BoardCard] {
            part.compactMap { if case .card(let card) = $0 { return card }; return nil }
        }
        return landing(above: cards(slots[..<index]), below: cards(slots[(index + 1)...]), moved: moved, digits: digits)
    }
}
