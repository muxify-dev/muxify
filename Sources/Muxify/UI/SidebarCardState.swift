import MuxifyCore

// A switch between Sessions or Topics rebuilds `topics` and the Sidebar Formats, and moves `selectedWindowID`. A card
// or row that reads one of them in its body updates on every switch, whether or not what it shows changed. With many
// Sessions that kept the main thread busy for a quick run of switches. So the list reads the store once and hands each
// card the values it shows; a card whose values are the same as before does not update.

/// What a Window or Pane row of a Sidebar card shows.
enum SidebarRowState: Equatable {
    case window(Window)
    case pane(Pane)

    struct Window: Equatable {
        let content: SidebarFormats.WindowRowContent
        let isSelected: Bool
        let tooltips: Config.Sidebar.WindowTooltips
        let tabCount: Int
        let isGitViewOpen: Bool
        let usesMainWorkingCopy: Bool
    }

    struct Pane: Equatable {
        let formatted: SidebarFormats.Text
        let mark: AgentMark?
        /// With no Window row above it, the active Pane row shows where the user is.
        let isSelected: Bool
    }

    var window: Window? {
        if case .window(let window) = self { return window }
        return nil
    }

    var pane: Pane? {
        if case .pane(let pane) = self { return pane }
        return nil
    }
}

/// What a Session card shows, in Sessions mode and as the opened No Topic Session in the Board view.
struct SessionCardState: Equatable {
    let session: SessionGroup
    let isOpen: Bool
    let mark: CardMark?
    let formatted: SidebarFormats.Text
    let items: [BoardModel.SessionChildren.Item]
    let rows: [String: SidebarRowState]
    /// The selected Window when it is one of the card's, so a selection that moves between other cards leaves this
    /// card as it was.
    let selectedWindowID: String?
    let boardPresence: Bool?
    let canMoveBenchLineAbove: Bool
    let canMoveBenchLineBelow: Bool
    let changingTopic: Bool
    let showsAllRows: Bool
    /// Its Environment while more than one is shown (ADR 0143).
    let environment: CardEnvironment?

    var holdsSelection: Bool { selectedWindowID != nil }
}

extension WorkspaceStore {
    func sidebarRowState(_ item: BoardModel.SessionChildren.Item) -> SidebarRowState {
        switch item {
        case .window(let window):
            return .window(SidebarRowState.Window(
                content: sidebarWindowRow(window), isSelected: window.id == selectedWindowID,
                tooltips: config.sidebar.windowTooltips, tabCount: tabCount(for: window),
                isGitViewOpen: isGitViewOpen(in: window.id),
                usesMainWorkingCopy: BoardModel.usesMainWorkingCopy(
                    window, record: records.first { $0.id == window.topicID }, folders: folders)))
        case .pane(let row):
            return .pane(SidebarRowState.Pane(
                formatted: sidebarText(.pane, context: sidebarFormatContexts.panes[row.pane.id]),
                mark: board.agentMarks[row.pane.id],
                isSelected: !row.isUnderWindowRow && row.pane.isActive && row.window.id == selectedWindowID))
        }
    }

    /// The values of each row in `items`, by row ID.
    func sidebarRowStates(_ items: [BoardModel.SessionChildren.Item]) -> [String: SidebarRowState] {
        Dictionary(items.map { ($0.id, sidebarRowState($0)) }, uniquingKeysWith: { first, _ in first })
    }

    func sessionCardState(_ session: SessionGroup, showsAllRows: Bool) -> SessionCardState {
        let model = board
        let items = model.sessionChildren[session.id]?.items ?? []
        let selected = selectedWindowID.flatMap { id in session.windows.contains { $0.id == id } ? id : nil }
        return SessionCardState(
            session: session, isOpen: openSessionCards.contains(session.name),
            mark: model.sessionMarks[session.id].map(CardMark.agent),
            formatted: sidebarText(.session, context: sidebarFormatContexts.sessions[session.id]),
            items: items, rows: sidebarRowStates(items), selectedWindowID: selected,
            boardPresence: boardPresence(of: .session(session.id)),
            canMoveBenchLineAbove: canMoveBenchLine(.above, of: .session(session.id)),
            canMoveBenchLineBelow: canMoveBenchLine(.below, of: .session(session.id)),
            changingTopic: changingTopic, showsAllRows: showsAllRows, environment: model.cardEnvironment)
    }
}

/// What a Topic card or a Board Session card shows.
struct TopicCardState: Equatable {
    let topic: BoardModel.Row
    let titles: [String: String]
    let formatted: SidebarFormats.Text
    let holdsSelection: Bool
    let showsAllRows: Bool
    /// The selected Window when it is one of the card's.
    let selectedWindowID: String?
    let rows: [String: SidebarRowState]
    /// `boardPresence(of:)` and `canBench(_:)` of a Topic, for its menu.
    let boardPresence: Bool?
    let canBench: Bool
    /// `canMoveBenchLine(_:of:)` of the card, for Move Bench Line Above and Below.
    let canMoveBenchLineAbove: Bool
    let canMoveBenchLineBelow: Bool
    let changingTopic: Bool
    /// Its Environment while more than one is shown (ADR 0143).
    let environment: CardEnvironment?
}

extension WorkspaceStore {
    func topicCardState(_ topic: BoardModel.Row, titles: [String: String], holdsSelection: Bool, showsAllRows: Bool) -> TopicCardState {
        let items = topic.sessions.flatMap { session -> [BoardModel.SessionChildren.Item] in
            if case .live(let children) = session.contents { return children.items }
            return []
        }
        let selected = selectedWindowID.flatMap { id in items.contains { $0.window.id == id } ? id : nil }
        var boardPresence: Bool?
        var canBench = false
        if case .topic(let id) = topic.id {
            boardPresence = self.boardPresence(of: .topic(id))
            canBench = self.canBench(.topic(id))
        }
        let card: ActionCard? = switch topic.id {
        case .topic(let id): .topic(id)
        case .session(let id): .boardSession(id)
        case .noTopic: nil
        }
        return TopicCardState(topic: topic, titles: titles, formatted: cardText(topic),
                              holdsSelection: holdsSelection, showsAllRows: showsAllRows, selectedWindowID: selected,
                              rows: sidebarRowStates(items), boardPresence: boardPresence, canBench: canBench,
                              canMoveBenchLineAbove: card.map { canMoveBenchLine(.above, of: $0) } ?? false,
                              canMoveBenchLineBelow: card.map { canMoveBenchLine(.below, of: $0) } ?? false,
                              changingTopic: changingTopic, environment: board.cardEnvironment)
    }

    /// The title and Summary of a card on the Board, from the Topic card Formats, or from the Session card Formats for a
    /// Board Session. A Dormant Board Session has no live Session to read: its card shows the Session it remembers.
    func cardText(_ row: BoardModel.Row) -> SidebarFormats.Text {
        guard case .session(let id) = row.id else { return sidebarText(.topic, context: sidebarFormatContexts.topics[row.id]) }
        let live = row.sessions.first.flatMap { sidebarFormatContexts.sessions[$0.id.session] }
        return sidebarText(.session, context: live ?? sidebarFormatContexts.dormantBoardSessions[id])
    }
}
