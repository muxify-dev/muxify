import Foundation

/// The cards of the Board, as the Sidebar shows them now. Move Topic Up and Down step among these, so the CLI and
/// the Sidebar cannot disagree about a card's neighbor (ADR 0039).
public enum TopicCards {
    public enum Step: Equatable, Sendable { case up, down }

    /// What one step does, one case for each effect.
    public enum Outcome: Equatable, Sendable {
        /// The card goes before or after a neighbor among the cards on its side of the Bench line, or among the Pinned
        /// cards.
        case reorder(TopicPlacement)
        /// Down from the last card above the Bench line: the card goes first below it (ADR 0106).
        case bench
        /// Up from the first card below the Bench line, or from any Benched card when the Bench is hidden, so it has no
        /// card above it to reorder with: the card goes last above the line.
        case unbench
        /// Up from the No Topic Session that has no card, Unbench of a Session: it becomes a Board Session directly above the Bench line.
        case unbenchSession
        /// The card is first (`up`) or last (`down`) among the cards with its Pin.
        case atEnd
        /// The list has no such card.
        case hidden
    }

    /// The open Topics and the Board Sessions, live or Dormant, in list order and cut at the Bench line `benchLine`.
    public static func order(records: [TopicRecord], boardSessions: [BoardSession] = [], benchLine: SortKey?) -> BenchLineCut<BoardCard> {
        BenchLineCut(BoardCard.all(records: records, boardSessions: boardSessions), line: benchLine)
    }

    /// What one step does to the card. The Bench line counts as a neighbor: a card steps past it from one side to the
    /// other. A hidden Bench has no card to reorder with below the line, so Up from a Benched card then unbenches it.
    public static func step(_ id: BoardCardID, _ step: Step, in cut: BenchLineCut<BoardCard>, benchShown: Bool = true) -> Outcome {
        if let index = cut.pinned.firstIndex(where: { $0.id == id }) { return neighbor(index, step, in: cut.pinned) }
        if let index = cut.above.firstIndex(where: { $0.id == id }) {
            let outcome = neighbor(index, step, in: cut.above)
            return outcome == .atEnd && step == .down ? .bench : outcome
        }
        guard let index = cut.below.firstIndex(where: { $0.id == id }) else { return .hidden }
        guard benchShown else { return step == .up ? .unbench : .atEnd }
        let outcome = neighbor(index, step, in: cut.below)
        return outcome == .atEnd && step == .up ? .unbench : outcome
    }

    /// What one step does to the No Topic Session that has no card. Only Up does anything: it makes a Board Session.
    public static func stepSessionWithoutCard(_ step: Step) -> Outcome {
        step == .up ? .unbenchSession : .hidden
    }

    private static func neighbor(_ index: Int, _ step: Step, in cards: [BoardCard]) -> Outcome {
        switch step {
        case .up: return index > 0 ? .reorder(.before(cards[index - 1].id)) : .atEnd
        case .down: return index + 1 < cards.count ? .reorder(.after(cards[index + 1].id)) : .atEnd
        }
    }
}
