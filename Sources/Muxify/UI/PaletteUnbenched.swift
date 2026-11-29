import MuxifyCore

/// Choose Unbenched after its check step: one choose-a-row step for each checked card, from Position 1 (ADR 0107).
struct OrderDraft: Equatable {
    /// The checked cards, in list order.
    let cards: [TopicGroupID]
    /// The card chosen for each position so far.
    var placed: [TopicGroupID] = []

    /// The rows of the next position: the cards not placed yet, in list order, so ↩ on each position keeps the order.
    var remaining: [TopicGroupID] { cards.filter { !placed.contains($0) } }

    var position: Int { placed.count + 1 }

    /// The order to write once no choice is left: one card remains, and it takes the last position.
    var chosen: [TopicGroupID]? { remaining.count <= 1 ? placed + remaining : nil }

    /// The order that ⌘↩ writes: the chosen cards, then the others in list order.
    var listOrdered: [TopicGroupID] { placed + remaining }

    func placing(_ card: TopicGroupID) -> OrderDraft {
        var next = self
        next.placed.append(card)
        return next
    }
}

extension CommandPalette {
    /// Opens the step of the next position, or writes the order when no choice is left. Each position keeps the one
    /// before it in the history, so ⌫ in the empty field goes back one position, and from Position 1 to the checks.
    func order(_ draft: OrderDraft) {
        guard let store else { return }
        if let chosen = draft.chosen { store.chooseUnbenched(chosen) } else { begin(.order(draft), keepingHistory: true) }
    }

    /// ⌘↩: the cards that have no position yet take their list order, and the Command ends.
    func finishOrder(_ draft: OrderDraft) {
        store?.chooseUnbenched(draft.listOrdered)
    }

    /// The cards placed so far, by position.
    func orderNote(_ draft: OrderDraft) -> String {
        let placed = draft.placed.enumerated().map { "\($0.offset + 1) \(cardTitle($0.element))" }
        let parts = placed.isEmpty ? ["↩ on each position keeps the list order", "⌘↩ gives the rest their list order"]
            : ["Placed: " + placed.joined(separator: ", "), "⌫ goes back one position", "⌘↩ gives the rest their list order"]
        return parts.joined(separator: " · ")
    }

    func orderRows(_ draft: OrderDraft) -> PickList<PaletteItem> {
        guard let store else { return .empty }
        let candidates = draft.remaining.compactMap { id in store.board.rows.first { $0.id == id } }.map { cardCandidate($0, choice: .card($0.id), prefix: "position-") }
        return FuzzyRanker.list([PickSectionInput(id: "position", title: "Position \(draft.position)", rule: .ranked(showsWhenEmpty: true),
                                                  candidates: candidates)], query: FuzzyQuery(query), rules: PickRules())
    }

    /// A row for a card of the Board: a Topic, or a Board Session. A query such as `#work` narrows by Tag. A step
    /// that follows another one with the same cards gives its rows a `prefix`: SwiftUI keeps the accessibility action of
    /// a row with the same id, so a press there would still check the card.
    func cardCandidate(_ row: BoardModel.Row, choice: PaletteChoice, prefix: String = "") -> PickCandidate<PaletteItem> {
        let kind: RowKind = if case .session = row.id { .session } else { .topic }
        return PickCandidate(id: prefix + row.id.accessibilityID, kind: kind, title: row.title,
                             fields: (row.idleLabel.map { [.detail($0)] } ?? []) + row.sessions.map { .label($0.baseName) }
                                + SearchField.tags(row.tags),
                             trailing: store?.board.activeTopic == row.id ? "Active" : "", mark: row.mark,
                             pick: .available(PaletteItem(ref: .choice(choice))))
    }

    /// The title of a card of the Board.
    func cardTitle(_ id: TopicGroupID) -> String {
        if case .topic(let topic) = id { return topicTitle(id: topic) }
        return store?.board.rows.first { $0.id == id }?.title ?? ""
    }

    /// Replace from Bench: one row for each Benched card.
    func benchRows() -> PickList<PaletteItem> {
        guard let store else { return .empty }
        let cut = store.board.cut
        let candidates = cut.below.map { cardCandidate($0, choice: .card($0.id)) }
        return FuzzyRanker.list([PickSectionInput(id: "bench", title: "Bench", rule: .ranked(showsWhenEmpty: true), candidates: candidates)],
                                query: FuzzyQuery(query), rules: PickRules())
    }
}
