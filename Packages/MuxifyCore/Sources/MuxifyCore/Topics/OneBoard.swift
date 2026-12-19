import Foundation

/// The cards of several Environments as one Board (ADR 0141): the Pinned cards of every Environment, then the cards
/// above each Environment's own Bench line, then the cards below it. The Bench line of an Environment cuts only that
/// Environment's cards. Each group sorts by Sort key, which every Host keeps on one scale (ADR 0138); a tie goes to the
/// Environment, by its place in `parts`, then to the card's id. An Environment whose cards have no keys is one block at
/// the end of each group, in its own order, as on the phone (phone ADR 0082).
public struct OneBoard<Card> {
    /// One Environment's cards, cut at its own Bench line.
    public struct Part {
        public let cut: BenchLineCut<Card>
        /// Every card of the part has its Host's key, so it sorts among the cards of other Environments.
        public let isKeyed: Bool

        public init(cut: BenchLineCut<Card>, isKeyed: Bool) {
            self.cut = cut
            self.isKeyed = isKeyed
        }
    }

    /// A card of the one Board, with its Environment's index in `parts`.
    public struct Entry {
        public let part: Int
        public let card: Card
        /// The card's place on the shared scale; nil when its Environment sends no keys.
        public let key: SortKey?
    }

    /// What one Move Up or Move Down of a card of a keyed Environment does on the one Board.
    public enum Move: Equatable, Sendable {
        /// `put_card` at this key, between the two cards of any Environment that the card goes between.
        case put(SortKey)
        /// Past the card's own Bench line: last above it, or first on the Bench, as today.
        case bench, unbench
        /// The card is first or last of its group, or no key fits.
        case atEnd
    }

    /// The cards in list order. `line` is nil: each Environment keeps its own.
    public let cut: BenchLineCut<Entry>

    public init(_ parts: [Part], place: (Card) -> SortKey, id: (Card) -> String) {
        func group(_ cards: (BenchLineCut<Card>) -> [Card]) -> [Entry] {
            let entries = parts.enumerated().map { index, part in
                (part, cards(part.cut).map { Entry(part: index, card: $0, key: part.isKeyed ? place($0) : nil) })
            }
            let keyed = entries.filter { $0.0.isKeyed }.flatMap(\.1).sorted { lhs, rhs in
                let left = place(lhs.card), right = place(rhs.card)
                if left != right { return left < right }
                if lhs.part != rhs.part { return lhs.part < rhs.part }
                return id(lhs.card) < id(rhs.card)
            }
            return keyed + entries.filter { !$0.0.isKeyed }.flatMap(\.1)
        }
        cut = BenchLineCut(pinned: group(\.pinned), above: group(\.above), below: group(\.below), line: nil)
    }

    /// One step of the card that `isMoved` finds, among the keyed cards of every Environment in its group. The new key
    /// is between the two cards it goes between, and never past `lineKey`, the card's own Environment's Bench line, so
    /// the card stays on its side of that line (phone ADR 0082). Where no key fits on that side, the step crosses the
    /// line, as it does from the last card above it or the first card below it. Nil for no such card, or a card of an
    /// Environment with no keys, which moves among its own cards with `move_card`.
    public func move(_ step: TopicCards.Step, of isMoved: (Entry) -> Bool, lineKey: SortKey?,
                     digits: SortKey.DigitSource = .system) -> Move? {
        let groups: [(OneBoardGroup, [Entry])] = [(.pinned, cut.pinned), (.above, cut.above), (.below, cut.below)]
        guard let (group, entries) = groups.first(where: { $0.1.contains(where: isMoved) }),
              let moved = entries.first(where: isMoved), moved.key != nil else { return nil }
        let index = entries.firstIndex(where: isMoved)!
        let before = entries[..<index].compactMap(\.key), after = entries[(index + 1)...].compactMap(\.key)
        var lower: SortKey?, upper: SortKey?
        switch step {
        case .up:
            guard let neighbour = before.last else { return group == .below ? .unbench : .atEnd }
            (lower, upper) = (before.dropLast().last, neighbour)
            if group == .below, let lineKey, lower.map({ $0 < lineKey }) ?? true { lower = lineKey }
        case .down:
            guard let neighbour = after.first else { return group == .above ? .bench : .atEnd }
            (lower, upper) = (neighbour, after.dropFirst().first)
            if group == .above, let lineKey, upper.map({ $0 > lineKey }) ?? true { upper = lineKey }
        }
        if let lower, let upper, lower >= upper {
            switch (group, step) {
            case (.below, .up): return .unbench
            case (.above, .down): return .bench
            default: return .atEnd
            }
        }
        let key = SortKey.newKeys(1, between: lower, and: upper, digits)[0]
        return key.rawValue.count <= SortKey.longestPut ? .put(key) : .atEnd
    }
}

extension OneBoard {
    /// A card that Choose Unbenched across Hosts puts at a key (ADR 0141).
    public struct Put: Equatable, Sendable {
        public let id: String
        public let key: SortKey
    }

    /// Where `chosen`, which Choose Unbenched sent to each Environment in this order, goes on the one Board.
    public enum Placement: Equatable, Sendable {
        /// Some Environment does not show exactly its chosen cards above its own line yet.
        case waiting
        /// Each Environment shows its chosen cards above its line, in the chosen order. `puts` are the cards that need
        /// a new key so that the one Board has the chosen order: none when it has it already.
        case ready(puts: [Put])
    }

    /// The step after Choose Unbenched sent one request to each Environment: every Host put its own chosen cards above
    /// its line in the chosen order, with keys of its own, so the cards of two Hosts can still mix on the one Board.
    /// Once each Environment shows exactly its chosen cards above its line, the cards that keep the longest run in the
    /// chosen order keep their keys, and the others get new ones between their neighbours in the run, all below the
    /// lowest line of an Environment with chosen cards, so that each card stays above its own line. The cards of an
    /// Environment with no keys are one block at the end of the group, in the order that Host put them in.
    /// A chosen card that left the Board or got Pinned no longer counts.
    public func placing(_ chosen: [String], id: (Card) -> String, lineKeys: [SortKey?], digits: SortKey.DigitSource = .system) -> Placement {
        let all = cut.pinned + cut.above + cut.below
        let onList = Set((cut.above + cut.below).map { id($0.card) })
        let chosen = chosen.filter(onList.contains)
        let parts = Dictionary(all.map { (id($0.card), $0.part) }, uniquingKeysWith: { first, _ in first })
        for part in Set(all.map(\.part)) {
            let shown = cut.above.filter { $0.part == part }.map { id($0.card) }
            if shown != chosen.filter({ parts[$0] == part }) { return .waiting }
        }
        let entries = chosen.compactMap { card in cut.above.first { id($0.card) == card } }.filter { $0.key != nil }
        let keys = entries.map { $0.key! }
        let upper = entries.compactMap { lineKeys[$0.part] }.min()
        let fits = keys.map { key in upper.map { key < $0 } ?? true }
        // The longest run of the chosen order that the keys already have, among the keys below `upper`.
        var length = [Int](repeating: 1, count: keys.count), before = [Int?](repeating: nil, count: keys.count)
        for index in keys.indices where fits[index] {
            for earlier in 0..<index where fits[earlier] && keys[earlier] < keys[index] && length[earlier] + 1 > length[index] {
                (length[index], before[index]) = (length[earlier] + 1, earlier)
            }
        }
        var kept = Set<Int>()
        var next = keys.indices.filter { fits[$0] }.max { length[$0] < length[$1] }
        while let index = next { kept.insert(index); next = before[index] }

        var puts: [Put] = []
        var lower: SortKey?
        var run: [Int] = []
        func place(below limit: SortKey?) {
            let new = SortKey.newKeys(run.count, between: lower, and: limit, digits)
            for (index, key) in zip(run, new) where key.rawValue.count <= SortKey.longestPut { puts.append(Put(id: id(entries[index].card), key: key)) }
            run = []
        }
        for index in keys.indices {
            if kept.contains(index) {
                place(below: keys[index])
                lower = keys[index]
            } else {
                run.append(index)
            }
        }
        place(below: upper)
        return .ready(puts: puts)
    }

    /// Where a drag drops a card on the one Board.
    public enum Drop {
        /// Next to the card that the closure finds.
        case before((Entry) -> Bool), after((Entry) -> Bool)
        /// Next to the Bench line where no card is next to it on that side: last above it, or first below it.
        case lastAbove, firstBelow
    }

    /// What a drop of the card that `isMoved` finds does: `put_card` at a key between its new neighbours of any
    /// Environment, never past `lineKey`, the card's own Environment's Bench line, so it lands on the side of that line
    /// where the user dropped it. Where no key fits on that side, a card that crosses the line goes next to its own line,
    /// as Bench and Unbench put it. A Pinned card moves only among the Pinned cards. Nil for no such card, or a card of
    /// an Environment with no keys.
    public func move(of isMoved: (Entry) -> Bool, to drop: Drop, lineKey: SortKey?,
                     digits: SortKey.DigitSource = .system) -> Move? {
        let groups: [(OneBoardGroup, [Entry])] = [(.pinned, cut.pinned), (.above, cut.above), (.below, cut.below)]
        guard let from = groups.first(where: { $0.1.contains(where: isMoved) })?.0,
              groups.lazy.flatMap(\.1).first(where: isMoved)?.key != nil else { return nil }
        let group: OneBoardGroup, entries: [Entry], index: Int
        switch drop {
        case .before(let anchor), .after(let anchor):
            guard let found = groups.first(where: { $0.1.contains(where: anchor) }) else { return nil }
            group = found.0
            entries = found.1.filter { !isMoved($0) }
            guard let at = entries.firstIndex(where: anchor) else { return .atEnd }
            if case .after = drop { index = at + 1 } else { index = at }
        case .lastAbove:
            (group, entries) = (.above, cut.above.filter { !isMoved($0) })
            index = entries.count
        case .firstBelow:
            (group, entries, index) = (.below, cut.below.filter { !isMoved($0) }, 0)
        }
        guard (from == .pinned) == (group == .pinned) else { return .atEnd }
        var lower = entries[..<index].compactMap(\.key).last, upper = entries[index...].compactMap(\.key).first
        if group == .above, let lineKey, upper.map({ $0 > lineKey }) ?? true { upper = lineKey }
        if group == .below, let lineKey, lower.map({ $0 < lineKey }) ?? true { lower = lineKey }
        if let lower, let upper, lower >= upper {
            switch (from, group) {
            case (.above, .below): return .bench
            case (.below, .above): return .unbench
            default: return .atEnd
            }
        }
        let key = SortKey.newKeys(1, between: lower, and: upper, digits)[0]
        return key.rawValue.count <= SortKey.longestPut ? .put(key) : .atEnd
    }
}

/// The three groups of the one Board, which a card stays in when it moves one step.
private enum OneBoardGroup { case pinned, above, below }

extension Board {
    /// Every card has its Host's key: a Host that declared `sort-keys` sends one for each (ADR 0140).
    public var isKeyed: Bool { cards.allSatisfy { $0.sortKey != nil } }
}

extension TopicContents {
    /// These contents with the cards and the order of `held`, which the one Board shows while it holds the order of an
    /// Environment (ADR 0141): during Hint keys, the Sidebar peek or a drag. A card that `held` has keeps its place, its
    /// Pin and its Settle from `held`, and takes the rest, such as its title, from these contents. A card that came
    /// since waits for the end of the hold, and a card that left stays until then, so no card moves on the screen.
    public func holdingOrder(of held: TopicContents) -> TopicContents {
        let records = Dictionary(self.records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let sessions = Dictionary(boardSessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return TopicContents(
            records: held.records.map { place in
                guard var record = records[place.id] else { return place }
                (record.order, record.sortKey, record.isPinned, record.settledAt) = (place.order, place.sortKey, place.isPinned, place.settledAt)
                return record
            },
            benchLine: held.benchLine,
            boardSessions: held.boardSessions.map { place in
                guard var session = sessions[place.id] else { return place }
                (session.order, session.sortKey, session.isPinned) = (place.order, place.sortKey, place.isPinned)
                return session
            })
    }
}
