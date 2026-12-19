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
    }

    /// The cards in list order. `line` is nil: each Environment keeps its own.
    public let cut: BenchLineCut<Entry>

    public init(_ parts: [Part], place: (Card) -> SortKey, id: (Card) -> String) {
        func group(_ cards: (BenchLineCut<Card>) -> [Card]) -> [Entry] {
            let entries = parts.enumerated().map { index, part in (part, cards(part.cut).map { Entry(part: index, card: $0) }) }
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

}

extension Board {
    /// Every card has its Host's key: a Host that declared `sort-keys` sends one for each (ADR 0140).
    public var isKeyed: Bool { cards.allSatisfy { $0.sortKey != nil } }
}
