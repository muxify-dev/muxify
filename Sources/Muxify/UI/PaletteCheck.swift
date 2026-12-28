import Foundation
import MuxifyCore

/// What a check step does with the rows that go on from it. Each Action that starts with a check step is a case, and
/// the compiler finds every place that must answer for it.
enum CheckAction: Equatable {
    /// Choose Unbenched (ADR 0107): every open card that is not Pinned, with the cards above the Bench line checked.
    /// Going on gives each checked card a position, and the checked cards are then the cards above the line. The
    /// unchecked cards that were above it go first below it, and a Board Session among them leaves the Board.
    case chooseUnbenched
    /// Close Tabs…: every Tab of the Active Topic, by Window. Going on closes the checked Tabs.
    case closeTabs

    var title: String {
        switch self {
        case .chooseUnbenched: "Choose Unbenched"
        case .closeTabs: "Close Tabs"
        }
    }

    var placeholder: String {
        switch self {
        case .chooseUnbenched: "Topics and Board Sessions"
        case .closeTabs: "Tabs of this Topic"
        }
    }

    /// What ↩ does now, with the title of the row when it goes on with only one.
    func goingOn(_ count: Int, title: String) -> String {
        switch self {
        case .chooseUnbenched: "↩ goes on with " + (count == 1 ? title : "\(count) cards")
        case .closeTabs: "↩ closes " + (count == 1 ? title : "\(count) Tabs")
        }
    }

    /// What going on with `count` rows does, for the note line.
    func outcome(_ count: Int) -> String {
        switch self {
        case .chooseUnbenched:
            guard count > 0 else { return "Nothing checked: ↩ goes on with the highlighted card." }
            return "\(count) checked: \(count == 1 ? "it goes" : "they go") above the Bench line. The unchecked cards that were above it go first below it, and a Board Session among them leaves the Board."
        case .closeTabs:
            return count == 0 ? "Nothing checked" : "\(count) checked: Reopen Closed Tab brings \(count == 1 ? "it" : "them") back, in each Window"
        }
    }

    /// Runs the Action on the rows that go on, in list order.
    @MainActor func goOn(with ids: [String], in palette: CommandPalette) {
        switch self {
        case .chooseUnbenched:
            palette.order(OrderDraft(cards: ids))
        case .closeTabs:
            palette.close()
            palette.store?.closeTabs(Set(ids.compactMap(UUID.init(uuidString:))))
        }
    }
}

/// A check step (ADR 0035): the ids of the rows that the user checked. The step lists the order, so the set keeps none.
struct CheckDraft: Equatable {
    let action: CheckAction
    var checked: Set<String> = []

    /// Checks every row of `ids`, or unchecks them when all are already checked: ⌘A.
    mutating func flip(_ ids: Set<String>) {
        if ids.isSubset(of: checked) { checked.subtract(ids) } else { checked.formUnion(ids) }
    }

    /// What ↩ on the row of `id` goes on with: the checked rows on any row, else this row.
    func goingOn(from id: String) -> Set<String> { checked.isEmpty ? [id] : checked }
}

extension CommandPalette {
    /// Every row that the step can list, in list order.
    private func checkSections(_ action: CheckAction) -> [PickSectionInput<PaletteItem>] {
        guard let store else { return [] }
        switch action {
        case .chooseUnbenched:
            // While more than one Environment is shown, they are the cards of each (ADR 0141), so a card goes by the id of
            // its item on the one Board, which no other Environment's card has.
            return [PickSectionInput(id: "topics", title: "Board", rule: .ranked(showsWhenEmpty: true),
                                     candidates: store.board.unbenchedChoice.listed.map { itemCandidate($0, choice: .check($0.id)) })]
        case .closeTabs:
            return store.topicTabs.map { window, tabs in
                PickSectionInput(id: "tabs-" + window.id, title: window.sessionName + " › " + window.displayTitle,
                                 rule: .ranked(showsWhenEmpty: true), candidates: tabs.map(tabCandidate))
            }
        }
    }

    private func tabCandidate(_ tab: WindowTab) -> PickCandidate<PaletteItem> {
        let isEmpty = tab.url == "about:blank"
        return PickCandidate(id: "tab-" + tab.id.uuidString, kind: .window, title: isEmpty ? "New Tab" : tab.title.isEmpty ? tab.url : tab.title,
                             fields: isEmpty || tab.title.isEmpty ? [] : [.detail(tab.url)],
                             pick: .available(PaletteItem(ref: .choice(.check(tab.id.uuidString)), systemImage: "globe")))
    }

    private func checkID(_ item: PaletteItem?) -> String? {
        guard case .choice(.check(let id))? = item?.ref else { return nil }
        return id
    }

    /// `ids` in list order, without the rows that the step no longer lists.
    func listOrder(_ ids: Set<String>, _ action: CheckAction) -> [String] {
        checkSections(action).flatMap(\.candidates).compactMap { checkID($0.pick.payload) }.filter(ids.contains)
    }

    func checkedIDs(_ draft: CheckDraft) -> [String] { listOrder(draft.checked, draft.action) }

    /// A row stays in its place when it is checked.
    func checkRows(_ draft: CheckDraft) -> PickList<PaletteItem> {
        FuzzyRanker.list(checkSections(draft.action), query: FuzzyQuery(query), rules: PickRules())
    }

    private func checkRow(of row: PickRow<PaletteItem>?) -> String? { checkID(row?.pick.payload) }

    /// Whether the row's box is checked; nil outside a check step.
    func rowCheck(_ row: PickRow<PaletteItem>) -> Bool? {
        guard case .check(let draft)? = flow, let id = checkRow(of: row) else { return nil }
        return checkedIDs(draft).contains(id)
    }

    /// How many rows are checked and what going on does with them, the checked rows that the filter hides, and what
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
            let title = checkSections(draft.action).flatMap(\.candidates).first { checkID($0.pick.payload) == ordered.first }?.title
            parts.append(draft.action.goingOn(ordered.count, title: title ?? ""))
        }
        return parts.joined(separator: " · ")
    }

    /// Changes the checks and keeps the highlighted row.
    private func updateCheck(_ draft: CheckDraft, highlighting id: String?) {
        replaceFlow(.check(draft))
        selectedID = id
    }

    /// Space, ⇥ or a click on a row checks or unchecks it.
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
