import Foundation

/// The cards of the Board, as the Sidebar shows them now. Move Topic Up and Down step among these, so the CLI and
/// the Sidebar cannot disagree about a card's neighbor (ADR 0039).
public enum TopicCards {
    public enum Step: Equatable, Sendable { case up, down }

    /// What one step does, one case for each effect.
    public enum Outcome: Equatable, Sendable {
        /// The card goes before or after a neighbor among the cards with its Pin. The Bench line is a neighbor, so a
        /// card that steps past it goes across (ADR 0106).
        case reorder(TopicPlacement)
        /// Up from a Benched card when the Bench is hidden, so it has no card above it to reorder with: it goes last
        /// above the Bench line.
        case unbench
        /// Up from the No Topic Session that has no card: it becomes a Board Session directly above the Bench line.
        case addToBoard
        /// The card is first (`up`) or last (`down`) among the cards with its Pin.
        case atEnd
        /// The list has no such card.
        case hidden
    }

    /// The open Topics, the Board Sessions, live or Dormant, and the Bench line, in list order: Pinned first.
    /// `benchLine` is the Bench line's stored order; see `BoardCard.all` for the case that none is stored.
    public static func order(records: [TopicRecord], boardSessions: [BoardSession] = [], benchLine: Double? = nil,
                             defaultLinePosition: Int = Config.Topics.defaultInPlay) -> [BoardCard] {
        TopicOrder.sorted(BoardCard.all(records: records, boardSessions: boardSessions, benchLine: benchLine,
                                        defaultLinePosition: defaultLinePosition))
    }

    /// What one step does to the card. The Bench line counts as a neighbor, so the card moves one place in the whole
    /// list of the cards that are not Pinned. A hidden Bench has no card to reorder with below the line, so Up from a
    /// Benched card then unbenches it.
    public static func step(_ id: BoardCardID, _ step: Step, in cards: [BoardCard], benchShown: Bool = true) -> Outcome {
        guard let card = cards.first(where: { $0.id == id }), !card.isBenchLine else { return .hidden }
        let zone = TopicOrder.sorted(cards).filter { $0.isPinned == card.isPinned }
        if card.isPinned || benchShown { return neighbor(of: id, step, in: zone) }
        let cut = BenchLineCut(zone, isLine: \.isBenchLine)
        guard cut.below.contains(where: { $0.id == id }) else { return neighbor(of: id, step, in: zone) }
        return step == .up ? .unbench : .atEnd
    }

    /// What one step does to the No Topic Session that has no card. Only Up does anything: it makes a Board Session.
    public static func stepSessionWithoutCard(_ step: Step) -> Outcome {
        step == .up ? .addToBoard : .hidden
    }

    private static func neighbor(of id: BoardCardID, _ step: Step, in zone: [BoardCard]) -> Outcome {
        guard let index = zone.firstIndex(where: { $0.id == id }) else { return .hidden }
        switch step {
        case .up: return index > 0 ? .reorder(.before(zone[index - 1].id)) : .atEnd
        case .down: return index + 1 < zone.count ? .reorder(.after(zone[index + 1].id)) : .atEnd
        }
    }
}
