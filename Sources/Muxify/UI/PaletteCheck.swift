import MuxifyCore

/// What a check step does with the cards that go on from it. Each Action that starts with a check step is a case, and
/// the compiler finds every place that must answer for it.
enum CheckAction: Equatable {
    /// Choose Unbenched (ADR 0107): every open card that is not Pinned, with the cards above the Bench line checked.
    /// Going on gives each checked card a position, and the checked cards are then the cards above the line. The
    /// unchecked cards that were above it go first below it, and a Board Session among them leaves the Board.
    case chooseUnbenched

    var title: String {
        switch self {
        case .chooseUnbenched: "Choose Unbenched"
        }
    }

    /// The cards that the step lists, in list order. While more than one Environment is shown, they are the cards of
    /// each (ADR 0141), so a card goes by the id of its item on the one Board, which no other Environment's card has.
    func listed(_ topics: BoardModel) -> [BoardModel.ListItem] {
        switch self {
        case .chooseUnbenched: topics.unbenchedChoice.listed
        }
    }

    /// What going on with `count` cards does, for the note line.
    func outcome(_ count: Int) -> String {
        switch self {
        case .chooseUnbenched:
            guard count > 0 else { return "Nothing checked: ↩ goes on with the highlighted card." }
            return "\(count) checked: \(count == 1 ? "it goes" : "they go") above the Bench line. The unchecked cards that were above it go first below it, and a Board Session among them leaves the Board."
        }
    }

    /// Runs the Action on the cards that go on, in list order.
    @MainActor func goOn(with ids: [String], in palette: CommandPalette) {
        switch self {
        case .chooseUnbenched:
            palette.order(OrderDraft(cards: ids))
        }
    }
}

/// A check step (ADR 0035): the cards that the user checked. The step lists the order, so the set keeps none.
struct CheckDraft: Equatable {
    let action: CheckAction
    var checked: Set<String> = []

    /// Checks every card of `ids`, or unchecks them when all are already checked: ⌘A.
    mutating func flip(_ ids: Set<String>) {
        if ids.isSubset(of: checked) { checked.subtract(ids) } else { checked.formUnion(ids) }
    }

    /// What ↩ on the row of `id` goes on with: the checked cards on any row, else this row's card.
    func goingOn(from id: String) -> Set<String> { checked.isEmpty ? [id] : checked }
}

extension CommandPalette {
    /// `ids` in list order, without the cards that the step no longer lists.
    func listOrder(_ ids: Set<String>, _ action: CheckAction) -> [String] {
        guard let board = store?.board else { return [] }
        return action.listed(board).map(\.id).filter(ids.contains)
    }

    func checkedIDs(_ draft: CheckDraft) -> [String] { listOrder(draft.checked, draft.action) }

    /// One row for each card that the step lists. A row stays in its place when it is checked.
    func checkRows(_ draft: CheckDraft) -> PickList<PaletteItem> {
        guard let board = store?.board else { return .empty }
        let candidates = draft.action.listed(board).map { itemCandidate($0, choice: .check($0.id)) }
        return FuzzyRanker.list([PickSectionInput(id: "topics", title: "Board", rule: .ranked(showsWhenEmpty: true),
                                                  candidates: candidates)], query: FuzzyQuery(query), rules: PickRules())
    }

    private func checkRow(of row: PickRow<PaletteItem>?) -> String? {
        guard case .choice(.check(let id))? = row?.pick.payload?.ref else { return nil }
        return id
    }

    /// Whether the row's box is checked; nil outside a check step.
    func rowCheck(_ row: PickRow<PaletteItem>) -> Bool? {
        guard case .check(let draft)? = flow, let id = checkRow(of: row) else { return nil }
        return checkedIDs(draft).contains(id)
    }

    /// How many cards are checked and what going on does with them, the checked cards that the filter hides, and what
    /// ↩ does now.
    func checkNote(_ draft: CheckDraft) -> String? {
        let ids = checkedIDs(draft)
        let list = results
        var parts = [draft.action.outcome(ids.count)]
        let shown = Set(list.rows.compactMap(checkRow(of:)))
        let hidden = ids.filter { !shown.contains($0) }.count
        if hidden > 0 { parts.append("\(hidden) checked \(hidden == 1 ? "is" : "are") not shown") }
        if let id = checkRow(of: selected(in: list)) {
            let ordered = listOrder(draft.goingOn(from: id), draft.action)
            parts.append("↩ goes on with " + (ordered.count == 1 ? itemTitle(ordered[0]) : "\(ordered.count) cards"))
        }
        return parts.joined(separator: " · ")
    }

    /// Changes the checks and keeps the highlighted row.
    private func updateCheck(_ draft: CheckDraft, highlighting id: String?) {
        replaceFlow(.check(draft))
        selectedID = id
    }

    /// Space, ⇥ or a click on a row checks or unchecks its card.
    func check(_ id: String, highlighting rowID: String?) {
        guard case .check(var draft) = flow else { return }
        draft.checked = Set(checkedIDs(draft))
        draft.flip([id])
        updateCheck(draft, highlighting: rowID)
    }

    func checkSelected() {
        let row = selected(in: results)
        guard let id = checkRow(of: row) else { return }
        check(id, highlighting: row?.id)
    }

    /// ⌘A: checks every row that the filter shows, or unchecks them when all are checked.
    func checkShown() {
        guard case .check(var draft) = flow else { return }
        draft.checked = Set(checkedIDs(draft))
        draft.flip(Set(results.rows.compactMap(checkRow(of:))))
        updateCheck(draft, highlighting: selectedID)
    }

    /// ↩ on a row of a check step.
    func returnOnCheck(_ id: String) {
        guard case .check(let draft) = flow else { return }
        draft.action.goOn(with: listOrder(draft.goingOn(from: id), draft.action), in: self)
    }
}
