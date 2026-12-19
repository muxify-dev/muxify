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
