import Foundation
import MuxifyCore

extension TopicGroupID {
    var isBoardSession: Bool {
        if case .session = self { return true }
        return false
    }

    /// The card's place in the Board's order; No Topic has none.
    var listID: BoardCardID? {
        switch self {
        case .topic(let id): return .topic(id)
        case .session(let id): return .session(id)
        case .noTopic: return nil
        }
    }

    init?(_ listID: BoardCardID) {
        switch listID {
        case .topic(let id): self = .topic(id)
        case .session(let id): self = .session(id)
        }
    }
}

/// The side of a card that Move Bench Line Above or Below puts the Bench line on.
enum BenchLineSide { case above, below }

/// A place for the Bench line among the cards that are not Pinned, as the drag of the line names it.
enum BenchLineSlot: Equatable {
    case top
    case after(BoardCardID)
}

/// What a Sidebar drag moves, or lands next to: a card, or the Bench line, which is no card (ADR 0106). It exists in the
/// app only, so a card operation never meets the line: ⌃N, Hints and every list of cards hold `BoardCardID`.
enum BoardDragID: Hashable {
    case card(BoardCardID)
    /// A card of another shown Environment, by its item id on the one Board (ADR 0141).
    case environmentCard(String)
    case benchLine
}

/// The group row after the open Topics and the No Topic card in the Board view.
enum TopicGroup: String, CaseIterable {
    case settled

    var title: String { rawValue.capitalized }
    var accessibilityID: String { rawValue + "-topics" }
}

/// Which group is open and how many pages the Settled group shows. At most one group is open, and only for a while:
/// it follows the Active Topic, so it is view state that no restart keeps.
struct TopicGroupsState: Equatable {
    static let pageSize = 15

    var open: TopicGroup? {
        didSet { if oldValue == .settled, open != .settled { settledPages = 1 } }
    }
    private(set) var settledPages = 1
    private var followed: Place?

    private struct Place: Equatable {
        let topic: TopicGroupID?
        let group: TopicGroup?
    }

    /// A header click opens its group and closes the other one, or closes its own.
    mutating func toggle(_ group: TopicGroup) { open = open == group ? nil : group }

    mutating func showMoreSettled() { settledPages += 1 }

    /// Opens the group that lists the Active Topic, with the Settled pages that reach its row, and closes the open group
    /// when the Active Topic is on the Board, a Board Session or No Topic. Only a change of the Active Topic or of
    /// the group that lists it does this, so a header click stays while the user works in the same Topic.
    mutating func follow(_ model: BoardModel) {
        let place = Place(topic: model.activeTopic, group: model.activeTopicGroup)
        guard place != followed else { return }
        followed = place
        open = place.group
        if place.group == .settled, case .topic(let id)? = place.topic, let index = model.settledTopicIDs.firstIndex(of: id) {
            settledPages = max(settledPages, index / Self.pageSize + 1)
        }
    }
}

/// What Move Up and Move Down do to a card, as MuxifyCore decides it for the CLI too (`TopicCards.step`).
struct CardSteps: Equatable {
    let up: TopicCards.Outcome
    let down: TopicCards.Outcome
    /// While more than one Environment is shown, the steps of a card of a keyed Environment on the one Board, which win
    /// over `up` and `down` (ADR 0141).
    var oneBoard: OneBoardSteps? = nil

    func outcome(_ step: TopicCards.Step) -> TopicCards.Outcome {
        switch step {
        case .up: return up
        case .down: return down
        }
    }

    func canMove(_ step: TopicCards.Step) -> Bool {
        if let oneBoard { return oneBoard.move(step) != .atEnd }
        switch outcome(step) {
        case .reorder, .bench, .unbench, .unbenchSession: return true
        case .atEnd, .hidden: return false
        }
    }
}

/// Move Up and Move Down of a card on the one Board of several Environments.
struct OneBoardSteps: Equatable {
    let up: OneBoard<BoardModel.ListItem>.Move
    let down: OneBoard<BoardModel.ListItem>.Move

    func move(_ step: TopicCards.Step) -> OneBoard<BoardModel.ListItem>.Move {
        switch step {
        case .up: up
        case .down: down
        }
    }
}

/// Which Agents the Agents section lists: every Agent, or those of what the
/// user looks at, the Active Topic (No Topic included) or the selected Window's Session.
enum AgentsScopeTarget: Equatable {
    case everyAgent
    case topic(TopicGroupID, title: String)
    case session(id: String, name: String)
    case window(id: String, title: String)

    /// The name the Agents section header shows, nil for every Agent.
    var name: String? {
        switch self {
        case .everyAgent: return nil
        case .topic(_, let title): return title
        case .session(_, let name): return name
        case .window(_, let title): return title
        }
    }
}

struct TopicSessionID: Hashable {
    let topic: TopicGroupID
    let session: String
}

struct TopicSelection: Equatable {
    var windowID: String?
    private(set) var activeTopic: TopicGroupID?
    /// The open Topic cards and Settled rows. A new Active Topic opens alone; the user opens or closes any of them.
    private(set) var openTopics: Set<TopicGroupID> = []
    /// The Window last looked at in each Topic and in No Topic, for going back there.
    private(set) var lastWindowByGroup: [TopicGroupID: String] = [:]
    /// The Window that each Topic showed before its current one: its Last Window on the Board (ADR 0128). tmux keeps
    /// `last-window` for each Session, which does not follow a Topic across its Sessions.
    private(set) var previousWindowByGroup: [TopicGroupID: String] = [:]

    mutating func select(windowID: String?, activeTopic: TopicGroupID?) {
        let changedTopic = self.activeTopic != activeTopic
        if changedTopic { openTopics = Self.opening(activeTopic) }
        let left = self.windowID
        self.activeTopic = activeTopic
        let changedWindow = self.windowID != windowID
        self.windowID = windowID
        guard changedWindow || changedTopic, let activeTopic, let windowID else { return }
        lastWindowByGroup[activeTopic] = windowID
        // A Window the user left for another Window of the same Topic. Entering a Topic leaves nothing behind in it.
        if changedWindow, !changedTopic, let left { previousWindowByGroup[activeTopic] = left }
    }

    /// Takes the state the user asks for, not a toggle: a press on a card that a new Active Topic opened a moment
    /// before then leaves it open, as the user saw it.
    mutating func setTopic(_ id: TopicGroupID, open: Bool) {
        if open { openTopics.insert(id) } else { openTopics.remove(id) }
    }

    /// The open Topics for `activeTopic`: those the user left open, or the new Active Topic alone
    /// until `select` catches up with it.
    func openTopics(for activeTopic: TopicGroupID?) -> Set<TopicGroupID> {
        self.activeTopic == activeTopic ? openTopics : Self.opening(activeTopic)
    }

    /// No Topic has no card to open: the Topic list shows only the opened No Topic Session.
    private static func opening(_ activeTopic: TopicGroupID?) -> Set<TopicGroupID> {
        guard let activeTopic, activeTopic != .noTopic else { return [] }
        return [activeTopic]
    }
}

/// The Session cards' rule, beside `TopicSelection`: what stays open when the Location moves between Sessions.
/// Sessions mode and the No Topic and Board Session cards in the Board view share the one list it acts on.
enum SessionCardSelection {
    /// The open Session cards after the Location's Session changes from `previous` to `session`. The Location's
    /// card opens; with `one` it opens alone. A card opened by hand stays open while the Session stays the same.
    static func open(_ cards: Set<String>, from previous: String?, to session: String?,
                     rule: Config.Sidebar.SessionCards) -> Set<String> {
        guard let session, previous != session else { return cards }
        switch rule {
        case .one: return [session]
        case .any: return cards.union([session])
        }
    }
}

/// The Environment a card is of, as the one Board names it (ADR 0141).
struct CardEnvironment: Equatable {
    static let localName = "Local"

    let name: String
    let isLocal: Bool
    /// Its Host state: a card of an Environment that is not live is dimmed, and ⚠ starts its details line while it
    /// warns.
    var state: HostState = .live

    /// The grey name at the start of the card's details line: a Host's name. A Local card shows none.
    var shownName: String? { isLocal ? nil : name }
    /// What VoiceOver reads after a card's title while more than one Environment is shown, Local too.
    var spoken: String { ", on " + name + state.spoken }
}

extension CardEnvironment {
    @MainActor init(_ shown: ShownEnvironment) {
        self.init(name: shown.name, isLocal: shown.environment == nil, state: shown.state)
    }
}

/// A shown Environment other than the App Window's own, as the one Board reads it (ADR 0141).
struct OtherBoard {
    let environment: CardEnvironment
    /// Its place in the Environment menu, which breaks a tie of keys.
    let rank: Int
    let contents: TopicContents
    let windows: [TmuxWindow]
    let agents: [Agent]
}

/// The Environments of the one Board: the App Window's own, and the other shown ones.
struct ShownBoards {
    let own: CardEnvironment
    let ownRank: Int
    let others: [OtherBoard]
}

struct BoardModel {
    /// A Window a Settled Topic's record remembers. Reopen rebuilds it; the row only shows it.
    struct RememberedWindow: Identifiable, Equatable {
        let id: String
        let name: String
        let directory: String
    }

    /// A Pane row under a Window with 2 or more Panes, shown while Show Panes is on.
    struct PaneRow: Identifiable, Equatable {
        let pane: TmuxPane
        let window: TmuxWindow
        /// The Agent the Pane runs, for its Status dot.
        let agent: Agent?
        /// False when the Pane rows stand in for the Session's only Window row.
        let isUnderWindowRow: Bool
        var id: String { pane.id }
    }

    /// The rows of a live Session: its Windows and, with Show Panes on, their Panes.
    struct SessionChildren: Equatable {
        enum Item: Identifiable, Equatable {
            case window(TmuxWindow)
            case pane(PaneRow)

            var id: String {
                switch self {
                case .window(let window): return window.id
                case .pane(let row): return row.id
                }
            }

            /// The Window the row stands for, or the Window of the Pane.
            var window: TmuxWindow {
                switch self {
                case .window(let window): return window
                case .pane(let row): return row.window
                }
            }
        }

        let windows: [TmuxWindow]
        let items: [Item]
        /// The Session's only Window when its Pane rows take the Window row's place.
        /// A click on the Session row selects it.
        let replacedWindow: TmuxWindow?

        /// `panes` is nil when Show Panes is off.
        init(windows: [TmuxWindow], panes: [String: [TmuxPane]]?, agents: [String: Agent]) {
            self.windows = windows
            func paneRows(_ window: TmuxWindow, underWindowRow: Bool) -> [PaneRow] {
                let shown = panes?[window.id] ?? []
                guard shown.count > 1 else { return [] }
                return shown.sorted { $0.index < $1.index }.map {
                    PaneRow(pane: $0, window: window, agent: agents[$0.id], isUnderWindowRow: underWindowRow)
                }
            }
            let soleWindowPanes = windows.count == 1 ? paneRows(windows[0], underWindowRow: false) : []
            if !soleWindowPanes.isEmpty {
                replacedWindow = windows[0]
                items = soleWindowPanes.map(Item.pane)
            } else {
                replacedWindow = nil
                items = windows.flatMap { [Item.window($0)] + paneRows($0, underWindowRow: true).map(Item.pane) }
            }
        }
    }

    /// A row of an open Topic's one list: a Window, or the Pane that stands for it, with the folder of its Session
    /// (ADR 0128).
    struct TopicWindow: Identifiable, Equatable {
        let item: SessionChildren.Item
        let sessionID: String
        /// The Session's base name, with " 2", " 3" after an earlier Session of the Topic that has the same one.
        let folderLabel: String
        var id: String { item.id }
    }

    struct Session: Identifiable, Equatable {
        enum Contents: Equatable {
            case live(SessionChildren)
            case remembered([RememberedWindow])
        }

        let id: TopicSessionID
        let baseName: String
        let contents: Contents
        var windows: [TmuxWindow] {
            if case .live(let children) = contents { return children.windows }
            return []
        }
    }

    struct Row: Identifiable, Equatable {
        enum Kind: Equatable {
            case open
            /// `settledDate` is nil when the record's date does not parse.
            case settled(settledDate: Date?)
        }

        let id: TopicGroupID
        let title: String
        let kind: Kind
        /// The Topic Unread mark or its strongest Agent mark.
        let mark: CardMark?
        /// Agent marks beside the rows of an expanded Active Topic, keyed by Window or replacing Pane ID.
        var agentSpines: [String: AgentMark] = [:]
        var usesRowMarks = false
        var isUnread = false
        let isPinned: Bool
        let sessions: [Session]
        let isExpanded: Bool
        /// Nil for a Settled Topic.
        let state: TopicState?
        /// The Topic Note from the record. A Board Session has none.
        var note: String? = nil
        /// The Topic Windows of the card: the live Sessions in Session order, and in each the order of tmux's Window
        /// index. The Sidebar draws this list and the Window keys count it.
        var topicWindows: [TopicWindow] {
            var seen: [String: Int] = [:]
            return sessions.flatMap { session -> [TopicWindow] in
                guard case .live(let children) = session.contents else { return [] }
                // `available` makes a second Session of a folder `gs+2`, which the label shows as `gs 2`.
                let stem = SessionNaming.stem(of: session.baseName)
                let number = seen[stem, default: 0] + 1
                seen[stem] = number
                let label = number == 1 ? stem : "\(stem) \(number)"
                return children.items.map { TopicWindow(item: $0, sessionID: session.id.session, folderLabel: label) }
            }
        }
        /// The Windows of `topicWindows`, a Window once however many Pane rows it has.
        var windows: [TmuxWindow] { distinctWindows.map(\.item.window) }
        var distinctWindows: [TopicWindow] {
            var seen: Set<String> = []
            return topicWindows.filter { seen.insert($0.item.window.id).inserted }
        }
        /// "Dormant", or "Empty" for an open Topic that remembers no Session and offers Add a Session.
        var idleLabel: String? {
            switch state {
            case .dormant?: return "Dormant"
            case .empty?: return "Empty"
            case .live?, nil: return nil
            }
        }
    }

    /// A group row and the Topic rows it shows. Absent from `groups` when it holds no Topic.
    struct Group: Identifiable {
        let kind: TopicGroup
        let topics: [Row]
        /// Settled Topics after the shown pages; "Show 15 more" adds them.
        let hiddenCount: Int
        let isExpanded: Bool
        var id: TopicGroup { kind }
        var count: Int { topics.count + hiddenCount }
    }

    /// Benched cards that a drag across the Bench line shows for a moment while the Bench is hidden. The user's choice
    /// to show or hide the Bench stays as it is.
    enum BenchPeek: Equatable {
        /// A card above the line crossed the hidden line, or the line is lifted: the Bench shows until the card goes back above the line or the drag ends.
        case all
        /// The card that a move sent to the hidden Bench shows under the line, then folds into it.
        case card(TopicGroupID)
    }

    /// A card of another shown Environment, as the one Board lists it. The App Window's own cards are `Row`s.
    struct EnvironmentCard: Identifiable, Equatable {
        let environment: CardEnvironment
        let card: BoardCardID
        let title: String
        let mark: CardMark?
        let isPinned: Bool
        let state: TopicState
        let note: String?
        /// How many Windows its live Sessions have.
        let windowCount: Int
        let place: SortKey
        /// Its Environment sends keys, so a drag can put it among the cards of every Environment.
        let isKeyed: Bool

        /// A card id is unique only on its Host, so the row's id names the Environment too.
        var id: String { (TopicGroupID(card)?.accessibilityID ?? "") + "-on-" + environment.name }
    }

    /// One item of the Board, in the order the Sidebar shows them.
    enum ListItem: Identifiable {
        case card(Row)
        /// A card of another shown Environment (ADR 0141).
        case environmentCard(EnvironmentCard)
        /// The Bench line: the cards above it show, the cards below it wait on the Bench.
        case benchLine(isBenchShown: Bool)
        case noTopicSession(Session)

        static let benchLineID = "bench-line"

        var id: String {
            switch self {
            case .benchLine: return Self.benchLineID
            case .card(let row): return row.id.accessibilityID
            case .environmentCard(let card): return card.id
            case .noTopicSession: return TopicGroupID.noTopic.accessibilityID
            }
        }

        var isCard: Bool {
            switch self {
            case .card, .environmentCard: return true
            case .benchLine, .noTopicSession: return false
            }
        }

        var dragSlot: StackSlot<BoardDragID> {
            switch self {
            case .card(let row): return row.id.listID.map { .item(.card($0)) } ?? .fixed(id)
            case .benchLine: return .item(.benchLine)
            case .environmentCard(let card): return card.isKeyed ? .item(.environmentCard(card.id)) : .fixed(id)
            case .noTopicSession: return .fixed(id)
            }
        }

        /// The card in its own Environment's terms, and the name of that Environment: nil for the App Window's own. Nil
        /// for the Bench line and a No Topic Session.
        var boardCard: (card: BoardCardID, environment: String?)? {
            switch self {
            case .card(let row): return row.id.listID.map { ($0, nil) }
            case .environmentCard(let card): return (card.card, card.environment.name)
            case .benchLine, .noTopicSession: return nil
            }
        }

        /// The Hint and the card key of the item: a card of any shown Environment. The Bench line has none.
        var quickSwitchTarget: QuickSwitchTarget? {
            if case .environmentCard(let card) = self { return .environmentCard(card.id) }
            return cardID?.quickSwitchTarget
        }

        /// The card's Topic, Board Session or No Topic; nil for the Bench line.
        var cardID: TopicGroupID? {
            switch self {
            case .card(let row): return row.id
            case .noTopicSession: return .noTopic
            case .benchLine, .environmentCard: return nil
            }
        }
    }

    /// The open Topics and the Board Sessions, in one order; `groups` lists the others. No Topic has no row.
    let rows: [Row]
    /// The Next Topic after `card` leaves the list together with the Topics `others`: the nearest card below it that the Sidebar
    /// shows and that stays. With no such card, the first card above the Bench line that stays, also when the Bench is
    /// empty, so a Settle above the line does not go to a hidden Bench. Else the nearest row below that stays, else above;
    /// on the Board, never a Pinned card.
    func nextTopic(after card: TopicGroupID, skipping others: Set<String> = []) -> TopicGroupID {
        guard let index = rows.firstIndex(where: { $0.id == card }) else { return .noTopic }
        func stays(_ row: Row) -> Bool {
            if row.id == card { return false }
            if case .topic(let other) = row.id { return !others.contains(other) }
            return true
        }
        let shown = list.compactMap { item -> Row? in
            if case .card(let row) = item { return row }
            return nil
        }
        if let position = shown.firstIndex(where: { $0.id == card }) {
            if let below = shown[(position + 1)...].first(where: stays) { return below.id }
            if isBoardView, let first = shown.first(where: { !$0.isPinned && stays($0) }) { return first.id }
        }
        let candidate = { (row: Row) in stays(row) && !(isBoardView && row.isPinned) }
        return rows[(index + 1)...].first(where: candidate)?.id ?? rows[..<index].last(where: candidate)?.id ?? .noTopic
    }

    /// The title of the Topic whose Session this is, among the open and shown Settled Topics. Nil for a
    /// Session in no Topic, and for a Board Session, which is its own row.
    func topicTitle(ofSession sessionID: String) -> String? {
        let all = rows + groups.flatMap(\.topics)
        let row = all.first { row in
            if case .topic = row.id { return row.sessions.contains { $0.id.session == sessionID } }
            return false
        }
        return row?.title
    }

    /// The Pinned cards and the cards above the Bench line, then the Bench line, the opened No Topic Session and the Benched cards that
    /// show, in list order. Without a Bench: the cards of `rows`, then the opened No Topic Session.
    let list: [ListItem]
    /// The rail and the Topic step keys share this order, even while the Sidebar shows Sessions.
    let rowsAboveBenchLine: [Row]
    /// The Board in two parts: the items that stay at the top of the Sidebar (the Pinned cards and the cards above the line, the
    /// Bench line and the opened No Topic Session), and the Benched cards that show, which scroll alone under them.
    /// `bench` is nil without a Bench line, and then every item is in `top`.
    var listParts: (top: ArraySlice<ListItem>, bench: ArraySlice<ListItem>?) {
        guard let line = list.firstIndex(where: { $0.id == ListItem.benchLineID }) else { return (list[...], nil) }
        let start = list[(line + 1)...].firstIndex(where: \.isCard) ?? list.endIndex
        return (list[..<start], list[start...])
    }

    /// The Benched cards that show, in list order. Empty without a Bench line.
    var benchCardIDs: [TopicGroupID] { listParts.bench?.compactMap(\.cardID) ?? [] }

    func isBenched(_ id: TopicGroupID) -> Bool { benchCardIDs.contains(id) }

    /// The Location's card while it is on the Bench, shown or hidden. The Bench shows with this card where it was, and
    /// without one it shows at its top.
    var benchedLocation: TopicGroupID? {
        guard let activeTopic, isBenched(activeTopic) else { return nil }
        return activeTopic
    }

    /// Whether the Board shows the card now: not on a hidden Bench, and not in Sessions mode.
    func shows(_ card: TopicGroupID) -> Bool {
        list.contains { $0.cardID == card }
    }

    /// Whether the Bench shows; nil while the Board has no Bench line.
    var isBenchShown: Bool? {
        list.lazy.compactMap { item -> Bool? in
            if case .benchLine(let shown) = item { return shown }
            return nil
        }.first
    }

    /// The cards of `rows` cut at the Bench line, as MuxifyCore orders them for the CLI too (`TopicCards`).
    private let cards: BenchLineCut<BoardCard>

    /// The Sidebar is in the Board view: the list shows the Pinned cards and the cards above the Bench line.
    var isBoardView: Bool { mode == .board }

    /// The cards that are not Pinned, cut at the Bench line, as `Board` cuts them. It does not follow the Sidebar mode,
    /// so the Bench Actions work in Sessions mode too.
    let cut: BenchLineCut<Row>

    /// Where the Bench line goes for Move Bench Line Above or Below of `card`: directly above the card is directly below
    /// the card before it, or the top of the cards that are not Pinned when it is the first of them. Nil when the line is
    /// there already, and for a Pinned card or a card that is not on the Board.
    func benchLineSlot(_ side: BenchLineSide, of card: BoardCardID) -> BenchLineSlot? {
        let cards = (cut.above + cut.below).compactMap(\.id.listID)
        guard let index = cards.firstIndex(of: card) else { return nil }
        let lineIsBelow = index < cut.above.count
        switch side {
        case .below: return lineIsBelow && index == cut.above.count - 1 ? nil : .after(card)
        case .above:
            if !lineIsBelow && index == cut.above.count { return nil }
            return index == 0 ? .top : .after(cards[index - 1])
        }
    }

    /// The slots of `list` that the item `id` can reach in a drag: the cards with its Pin and, among the cards that are
    /// not Pinned, the Bench line, which the user drags too, and the opened No Topic Session, which a card passes. A card
    /// lands next to a card on either side of the line.
    func dragSlots(around id: ListItem.ID) -> [StackSlot<BoardDragID>] {
        func isPinned(_ item: ListItem) -> Bool {
            switch item {
            case .card(let row): return row.isPinned
            case .environmentCard(let card): return card.isPinned
            case .benchLine, .noTopicSession: return false
            }
        }
        guard let dragged = list.first(where: { $0.id == id }) else { return [] }
        return list.filter { isPinned($0) == isPinned(dragged) }.map(\.dragSlot)
    }

    /// What Move Up and Move Down do to a card of the Board, with the Bench as the Sidebar shows it now.
    func steps(of id: BoardCardID) -> CardSteps {
        guard isBoardView else { return CardSteps(up: .hidden, down: .hidden) }
        let benchShown = isBenchShown == true
        return CardSteps(up: TopicCards.step(id, .up, in: cards, benchShown: benchShown),
                         down: TopicCards.step(id, .down, in: cards, benchShown: benchShown),
                         oneBoard: TopicGroupID(id).flatMap { oneBoardSteps(of: $0.accessibilityID) })
    }

    /// The steps of a card of another shown Environment: among the cards of every Environment when its Host sends keys,
    /// else among its Host's own cards, as that Host moves them.
    func steps(of card: EnvironmentCard) -> CardSteps {
        if let oneBoard = oneBoardSteps(of: card.id) { return CardSteps(up: .hidden, down: .hidden, oneBoard: oneBoard) }
        guard isBoardView, let order = otherOrders[card.environment.name] else { return CardSteps(up: .hidden, down: .hidden) }
        let benchShown = isBenchShown == true
        return CardSteps(up: TopicCards.step(card.card, .up, in: order, benchShown: benchShown),
                         down: TopicCards.step(card.card, .down, in: order, benchShown: benchShown))
    }

    private func oneBoardSteps(of itemID: String) -> OneBoardSteps? {
        guard let oneBoard else { return nil }
        let cut = oneBoard.board.cut
        guard let part = (cut.pinned + cut.above + cut.below).first(where: { $0.card.id == itemID })?.part else { return nil }
        let lineKey = oneBoard.lineKeys[part]
        func move(_ step: TopicCards.Step) -> OneBoard<ListItem>.Move? {
            oneBoard.board.move(step, of: { $0.card.id == itemID }, lineKey: lineKey)
        }
        guard let up = move(.up), let down = move(.down) else { return nil }
        return OneBoardSteps(up: up, down: down)
    }

    /// The opened No Topic Session has no card until it is a Board Session, but Move Up adds it to the Board (`TopicCards.stepSessionWithoutCard`).
    func steps(of id: TopicGroupID) -> CardSteps {
        if let listID = id.listID { return steps(of: listID) }
        guard id == .noTopic, openedNoTopicSession != nil, isBoardView else { return CardSteps(up: .hidden, down: .hidden) }
        return CardSteps(up: TopicCards.stepSessionWithoutCard(.up), down: TopicCards.stepSessionWithoutCard(.down))
    }

    /// Every live No Topic Session, on the Board or not. The Command Palette reaches each of them.
    let noTopicSessions: [Session]
    /// The live Board Sessions, by Session ID.
    let sessionIDsOnBoard: Set<String>
    /// The id of each live Board Session, by Session ID.
    let boardSessionsBySession: [String: String]
    /// The No Topic Session of the selected Window. The Topic list shows it as one card after the open Topics, or under
    /// the Bench line.
    /// Nil while the Active Topic is a Topic.
    let openedNoTopicSession: Session?
    /// Settled, after the Topics rows in the Board view. Empty in Sessions mode.
    let groups: [Group]
    /// Every Settled Topic, newest first.
    let settledTopicIDs: [String]
    /// The group that lists the Active Topic. Nil for a Topic on the Board, a Board Session and No Topic.
    var activeTopicGroup: TopicGroup? {
        guard case .topic(let id)? = activeTopic else { return nil }
        return settledTopicIDs.contains(id) ? .settled : nil
    }
    /// The card of the Active Topic or Board Session, in the rows or in the Settled group. Nil for No Topic.
    var activeCard: Row? {
        guard let active = activeTopic, active != .noTopic else { return nil }
        return (rows + groups.flatMap(\.topics)).first { $0.id == active }
    }
    /// The Windows that the Window keys count on the Board: the Topic Windows of the Active Topic's card, in the order
    /// the card lists them. Nil in Sessions mode and for No Topic, where the keys count the Windows of one Session.
    var activeTopicWindows: [TmuxWindow]? {
        guard mode == .board, let card = activeCard else { return nil }
        let windows = card.windows
        return windows.isEmpty ? nil : windows
    }
    /// The title each row shows, by Topic id: open and the Settled Topics on the shown pages.
    let titles: [String: String]
    /// The name of any Topic, open or Settled, as its card shows it.
    let labels: TopicLabels
    let visibleAgents: [Agent]
    let agentsScope: AgentsScopeTarget
    /// The line under each listed Agent, by Pane ID: its Topic's title in the Board view, its Session's name in
    /// Sessions mode. Empty when the section lists one Topic or Session, which the header already names.
    let agentGroups: [String: String]
    /// The Agent mark each Session card's spine shows in Sessions mode, by Session ID.
    let sessionMarks: [String: AgentMark]
    let windowMarks: [String: AgentMark]
    /// The Agent mark of each Agent's own row, by Pane ID: its Pane row, its Agents row and its Command Palette result.
    let agentMarks: [String: AgentMark]
    /// The rows under each Session row in Sessions mode, by Session ID.
    let sessionChildren: [String: SessionChildren]
    /// Each live Session as a Topic lists it, by Session ID, for its SessionPath name in the sidebar Formats.
    let topicSessions: [String: Session]
    let activeTopic: TopicGroupID?
    let board: Board
    /// The Active Topic when it has no live Session, which the terminal area shows in place of a Window: an empty
    /// Topic, or a Dormant or Settled one, or a Dormant Board Session, with its Reopen choice.
    let emptyTopic: Row?
    let topicsEnabled: Bool
    let sessionsEnabled: Bool
    /// The App Window's own Environment while more than one is shown, which every own card names; nil with one shown.
    let cardEnvironment: CardEnvironment?
    /// The Pinned cards and the cards above the Bench line, in list order: the cards that the rail gives a cell with a
    /// card key. While more than one Environment is shown, those of every Environment.
    var itemsAboveBenchLine: [ListItem] {
        guard let cards = oneBoardCards else { return rowsAboveBenchLine.map(ListItem.card) }
        return cards.pinned + cards.above
    }

    /// The card of another shown Environment that the one Board lists with this item id.
    func environmentCard(_ id: String) -> EnvironmentCard? {
        list.lazy.compactMap { item -> EnvironmentCard? in
            if case .environmentCard(let card) = item, card.id == id { return card }
            return nil
        }.first
    }

    /// What a drop does on the one Board (ADR 0141): `put_card` at a key between the new neighbours of any Environment,
    /// or Bench or Unbench where no key fits on the dropped side of the card's own line. Nil with one Environment
    /// shown, or for a card of an Environment that sends no keys.
    func drop(_ dragged: BoardDragID, at placement: DropPlacement<BoardDragID>) -> OneBoard<ListItem>.Move? {
        guard let oneBoard else { return nil }
        func itemID(_ id: BoardDragID) -> ListItem.ID? {
            switch id {
            case .card(let card): return TopicGroupID(card)?.accessibilityID
            case .environmentCard(let id): return id
            case .benchLine: return nil
            }
        }
        let cut = oneBoard.board.cut
        guard let moved = itemID(dragged),
              let part = (cut.pinned + cut.above + cut.below).first(where: { $0.card.id == moved })?.part else { return nil }
        let spot: OneBoard<ListItem>.Drop
        switch placement {
        case .before(.benchLine): spot = .lastAbove
        case .after(.benchLine): spot = .firstBelow
        case .before(let anchor): spot = .before { $0.card.id == itemID(anchor) }
        case .after(let anchor): spot = .after { $0.card.id == itemID(anchor) }
        }
        return oneBoard.board.move(of: { $0.card.id == moved }, to: spot, lineKey: oneBoard.lineKeys[part])
    }

    /// The cards of the one Board, cut at each Environment's own Bench line, while more than one Environment is shown;
    /// nil with one shown. The list hides the Bench as with one; this has every card.
    var oneBoardCards: BenchLineCut<ListItem>? { oneBoard?.board.cut.compactMap(\.card) }
    /// The cards that Choose Unbenched lists, in list order, and the ids of those above a Bench line: every open card
    /// that is not Pinned. While more than one Environment is shown they are the cards of every Environment (ADR 0141),
    /// above each one's own line.
    var unbenchedChoice: (listed: [ListItem], above: Set<String>) {
        if let cards = oneBoardCards { return (cards.above + cards.below, Set(cards.above.map(\.id))) }
        return (rows.filter { !$0.isPinned }.map(ListItem.card), Set(cut.above.map { $0.id.accessibilityID }))
    }

    /// Where the cards `chosen` go on the one Board, once each Environment shows its chosen cards above its own line.
    /// Nil with one Environment shown.
    func placing(chosen: [String]) -> OneBoard<ListItem>.Placement? {
        oneBoard.map { $0.board.placing(chosen, id: \.id, lineKeys: $0.lineKeys) }
    }

    /// The one Board while more than one Environment is shown, with each part's Bench line key; nil with one shown.
    private let oneBoard: (board: OneBoard<ListItem>, lineKeys: [SortKey?])?
    /// The cards of each other shown Environment in its own order, by its name, which a Host without keys moves among.
    private let otherOrders: [String: BenchLineCut<BoardCard>]
    let mode: SidebarMode
    var showsToggle: Bool { topicsEnabled && sessionsEnabled }

    init(records: [TopicRecord], benchLine: SortKey? = nil, boardSessions: [BoardSession] = [], windows: [TmuxWindow], config: Config,
         selection: TopicSelection,
         location: Location? = nil,
         mode: SidebarMode = .board, groups groupsState: TopicGroupsState = TopicGroupsState(), benchShown: Bool = false,
         benchPeek: BenchPeek? = nil,
         agents: [Agent] = [], panes: [TmuxPane]? = nil, shown: ShownBoards? = nil) {
        topicsEnabled = config.sidebar.board
        sessionsEnabled = config.sidebar.sessions
        self.mode = config.sidebar.shownMode(chosen: mode)
        let marks = AgentMarks(agents, notifications: config.notifications)
        let board = Board(records: records, benchLine: benchLine, boardSessions: boardSessions, windows: windows, marks: marks, topics: config.topics)
        self.board = board
        sessionIDsOnBoard = board.sessionIDsOnBoard
        boardSessionsBySession = board.boardSessionsBySession
        cards = board.order
        let groupID = board.group(of:)
        let windowsByID = Dictionary(windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let agentMarks = marks.panes
        self.agentMarks = agentMarks
        sessionMarks = marks.sessions
        windowMarks = marks.windows
        let panesByWindow = panes.map { Dictionary(grouping: $0, by: \.windowID) }
        let agentsByPane = Dictionary(agents.map { ($0.paneID, $0) }, uniquingKeysWith: { first, _ in first })
        func children(_ windows: [TmuxWindow]) -> SessionChildren {
            SessionChildren(windows: windows, panes: panesByWindow, agents: agentsByPane)
        }
        sessionChildren = Dictionary(grouping: windows, by: \.sessionID).mapValues(children)

        let selectedWindow = windows.first { $0.id == location?.windowID?.rawValue }
        let page: TopicGroupID?
        switch location {
        case .window:
            activeTopic = selectedWindow.map(groupID)
            page = nil
        case .emptyTopic(let group):
            activeTopic = group
            page = group == .noTopic ? nil : group
        case nil:
            activeTopic = nil
            page = nil
        }
        let active = activeTopic
        let openTopics = selection.openTopics(for: active)
        let grouped = Dictionary(grouping: windows, by: groupID)
        /// The Sessions of `members` in the order `sessionIDs` gives, each with its Window and Pane rows.
        func sessions(of id: TopicGroupID, members: [TmuxWindow], order sessionIDs: [String], record: TopicRecord?) -> [Session] {
            sessionIDs.map { sessionID -> Session in
                let windows = members.filter { $0.sessionID == sessionID }
                let identity = TopicSessionID(topic: id, session: sessionID)
                return Session(id: identity, baseName: SessionNaming.base(of: windows[0].sessionName, topic: record),
                               contents: .live(children(windows)))
            }
        }
        func row(_ card: Board.Card) -> Row {
            let id = card.id
            let sessions = sessions(of: id, members: grouped[id] ?? [], order: card.sessions, record: card.record)
            let usesRowMarks = id == active && openTopics.contains(id)
            var spines: [String: AgentMark] = [:]
            if usesRowMarks {
                for session in sessions {
                    guard case .live(let children) = session.contents else { continue }
                    for item in children.items {
                        switch item {
                        case .window(let window): spines[item.id] = marks.windows[window.id]
                        case .pane(let row) where !row.isUnderWindowRow:
                            spines[item.id] = agentMarks[row.id]
                        case .pane: break
                        }
                    }
                }
            }
            return Row(id: id, title: card.label, kind: .open, mark: card.mark, agentSpines: spines,
                       usesRowMarks: usesRowMarks, isUnread: card.record?.isUnread ?? false,
                       isPinned: card.isPinned, sessions: sessions, isExpanded: openTopics.contains(id), state: card.state,
                       note: card.record?.note)
        }
        let labels = board.labels
        self.labels = labels
        let rows = board.cards.map(row)
        let rowsByID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let cut = board.cut.compactMap { rowsByID[$0.id] }
        self.cut = cut
        let outsideTopics = windows.filter { window in
            switch groupID(window) {
            case .topic: return false
            case .session, .noTopic: return true
            }
        }
        noTopicSessions = sessions(of: .noTopic, members: outsideTopics,
                                   order: TopicSessionOrder.firstWindows(outsideTopics, record: nil, order: config.topics.sessionOrder).map(\.sessionID),
                                   record: nil)
        openedNoTopicSession = active == .noTopic ? noTopicSessions.first { $0.id.session == selectedWindow?.sessionID } : nil
        topicSessions = Dictionary((rows.flatMap(\.sessions) + noTopicSessions).map { ($0.id.session, $0) },
                                   uniquingKeysWith: { first, _ in first })
        self.rows = rows
        rowsAboveBenchLine = rows.filter(\.isPinned) + cut.above
        let others = shown.map { $0.others } ?? []
        cardEnvironment = others.isEmpty ? nil : shown?.own
        if let shown, !others.isEmpty, self.mode == .board {
            let places = Dictionary(board.cards.map { ($0.id, $0.place) }, uniquingKeysWith: { first, _ in first })
            let own = OneBoard<ListItem>.Part(cut: BenchLineCut(pinned: rows.filter(\.isPinned).map(ListItem.card), above: cut.above.map(ListItem.card),
                                                                below: cut.below.map(ListItem.card), line: nil), isKeyed: board.isKeyed)
            let otherParts = others.map { ($0, Self.part(of: $0, config: config)) }
            otherOrders = Dictionary(otherParts.map { ($0.0.environment.name, $0.1.board.order) }, uniquingKeysWith: { first, _ in first })
            let parts = ([(shown.ownRank, own, benchLine)] + otherParts.map { other, part in
                (other.rank, OneBoard<ListItem>.Part(cut: part.cut.compactMap(ListItem.environmentCard), isKeyed: part.board.isKeyed),
                 other.contents.benchLine?.place)
            }).sorted { $0.0 < $1.0 }
            let oneBoard = OneBoard(parts.map(\.1), place: { item in
                switch item {
                case .card(let row): return places[row.id] ?? SortKey(legacyOrder: 0)
                case .environmentCard(let card): return card.place
                case .benchLine, .noTopicSession: return SortKey(legacyOrder: 0)
                }
            }, id: \.id)
            self.oneBoard = (oneBoard, parts.map(\.2))
            let merged = oneBoard.cut.compactMap(\.card)
            list = Self.list(merged, benchShown: benchShown, peek: benchPeek, location: active, noTopic: openedNoTopicSession)
        } else {
            oneBoard = nil
            otherOrders = [:]
            list = Self.list(self.mode == .board ? rowsAboveBenchLine : rows, cut: self.mode == .board ? cut : nil, benchShown: benchShown,
                             peek: benchPeek, location: active, noTopic: openedNoTopicSession)
        }
        let settled = records.filter { $0.settledAt != nil }
            .sorted { ($0.settledAt ?? "", $0.id) > ($1.settledAt ?? "", $1.id) }
        settledTopicIDs = settled.map(\.id)
        if let page, let row = rows.first(where: { $0.id == page }) {
            emptyTopic = row
        } else if case .topic(let id)? = page, let record = settled.first(where: { $0.id == id }) {
            emptyTopic = Self.settledRow(record, labels: labels, sessionPaths: config.sessionPaths, expanded: openTopics)
        } else {
            emptyTopic = nil
        }
        let settledRows = settled.prefix(groupsState.settledPages * TopicGroupsState.pageSize)
            .map { Self.settledRow($0, labels: labels, sessionPaths: config.sessionPaths, expanded: openTopics) }
        groups = self.mode == .board ? [
            Group(kind: .settled, topics: settledRows,
                  hiddenCount: settled.count - settledRows.count, isExpanded: groupsState.open == .settled),
        ].filter { $0.count > 0 } : []
        titles = Dictionary((rows + settledRows).compactMap { row -> (String, String)? in
            if case .topic(let id) = row.id { return (id, row.title) }
            return nil
        }, uniquingKeysWith: { first, _ in first })
        let scope: AgentsScopeTarget
        if config.sidebar.agentsScope[self.mode] == .active, self.mode == .board, let activeTopic {
            let title = rows.first { $0.id == activeTopic }?.title ?? emptyTopic?.title ?? "No Topic"
            scope = .topic(activeTopic, title: title)
        } else {
            switch (config.sidebar.agentsScope[self.mode], selectedWindow) {
            case (.all, _), (_, nil): scope = .everyAgent
            case (.window, let window?): scope = .window(id: window.id, title: window.displayTitle)
            case (.active, let window?): scope = .session(id: window.sessionID, name: window.sessionName)
            }
        }
        agentsScope = scope
        let scoped = agents.filter { agent in
            switch scope {
            case .everyAgent: return true
            case .topic(let id, _): return windowsByID[agent.windowID].map(groupID) == id
            case .session(let id, _): return agent.sessionID == id
            case .window(let id, _): return agent.windowID == id
            }
        }
        let titlesByGroup = Dictionary(rows.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        let groupsBySession = self.mode == .sessions
        agentGroups = scope != .everyAgent ? [:] : Dictionary(scoped.map { agent in
            let group = groupsBySession ? agent.sessionName
                : windowsByID[agent.windowID].map(groupID).flatMap { titlesByGroup[$0] } ?? "No Topic"
            return (agent.paneID, group)
        }, uniquingKeysWith: { first, _ in first })
        visibleAgents = scoped.filter { agentMarks[$0.paneID]?.isNotification == true }
            + scoped.filter { agentMarks[$0.paneID] == .working }
            + scoped.filter { agentMarks[$0.paneID] == nil }
    }

    /// The one Board's list (ADR 0141): the Pinned cards and the cards above the Bench line of every shown Environment,
    /// then the Bench line, the opened No Topic Session and the Benched cards that show. While the Bench is hidden, only
    /// the Location's card and the card that `peek` holds show from it, as with one Environment.
    private static func list(_ merged: BenchLineCut<ListItem>, benchShown: Bool, peek: BenchPeek?, location: TopicGroupID?,
                             noTopic: Session?) -> [ListItem] {
        let opened = noTopic.map { [ListItem.noTopicSession($0)] } ?? []
        let shown = benchShown || peek == .all
        let benchCards = shown ? merged.below : merged.below.filter { item in
            guard case .card(let row) = item else { return false }
            return row.id == location || peek == .card(row.id)
        }
        return merged.pinned + merged.above + [.benchLine(isBenchShown: shown)] + opened + benchCards
    }

    /// The cards of another shown Environment, cut at its own Bench line, with the Board they come from.
    private static func part(of other: OtherBoard, config: Config) -> (cut: BenchLineCut<EnvironmentCard>, board: Board) {
        let board = Board(records: other.contents.records, benchLine: other.contents.benchLine?.place,
                          boardSessions: other.contents.boardSessions, windows: other.windows,
                          marks: AgentMarks(other.agents, notifications: config.notifications), topics: config.topics)
        let windows = Dictionary(grouping: other.windows, by: \.sessionID).mapValues(\.count)
        let cut = board.cut.compactMap { card -> EnvironmentCard? in
            guard let id = card.id.listID else { return nil }
            return EnvironmentCard(environment: other.environment, card: id, title: card.label, mark: card.mark, isPinned: card.isPinned,
                                   state: card.state, note: card.record?.note,
                                   windowCount: card.sessions.reduce(0) { $0 + (windows[$1] ?? 0) }, place: card.place,
                                   isKeyed: board.isKeyed)
        }
        return (cut, board)
    }

    /// The Pinned cards, then the cards above the Bench line, then the Bench line and the Benched cards (`BenchLineCut`). A
    /// shown Bench shows each Benched card at its place in the list. While the Bench is hidden, only the Location's card
    /// and the card that `peek` holds show from it. The opened No Topic Session shows right under the Bench line and
    /// counts toward nothing. The line shows also when no card is below it, so the user can drag it. Without `cut`, every card is in list order.
    private static func list(_ rows: [Row], cut: BenchLineCut<Row>?, benchShown: Bool, peek: BenchPeek?, location: TopicGroupID?,
                             noTopic: Session?) -> [ListItem] {
        let opened = noTopic.map { [ListItem.noTopicSession($0)] } ?? []
        guard let cut else { return rows.map(ListItem.card) + opened }
        let front = rows.map(ListItem.card)
        let shown = benchShown || peek == .all
        let benchCards = shown ? cut.below : cut.below.filter { $0.id == location || peek == .card($0.id) }
        return front + [.benchLine(isBenchShown: shown)] + opened + benchCards.map(ListItem.card)
    }

    /// A Settled Topic's row, with the Sessions and Windows its record remembers.
    static func settledRow(_ record: TopicRecord, labels: TopicLabels, sessionPaths: [SessionPath],
                           expanded: Set<TopicGroupID>) -> Row {
        let id = TopicGroupID.topic(record.id)
        let settledDate = record.settledDate
        let sessions = record.sessions.enumerated().compactMap { index, session -> Session? in
            guard let path = session["directory"]?.string, let savedID = session["id"]?.string else { return nil }
            let identity = TopicSessionID(topic: id, session: savedID)
            let windows = (session["windows"]?.array ?? []).enumerated().map { position, window in
                RememberedWindow(id: "\(record.id)-\(index)-\(position)", name: window["name"]?.string ?? "shell",
                                 directory: window["directory"]?.string ?? path)
            }
            return Session(id: identity, baseName: session["base_name"]?.string ?? session["name"]?.string ?? "Session",
                           contents: .remembered(windows))
        }
        return Row(id: id, title: labels.label(of: record), kind: .settled(settledDate: settledDate),
                   mark: CardMark(unread: record.isUnread, agent: nil), isPinned: record.isPinned, sessions: sessions,
                   isExpanded: expanded.contains(id), state: nil, note: record.note)
    }

    /// A Window that left its Session's Worktree for the main working copy of the SessionPath.
    /// It compares against the Session's own Worktree, so in a bare layout, where every
    /// Worktree sits inside the SessionPath folder, a Window in its own Worktree is not flagged.
    /// `folders` resolves on the machine that has the folders, so a Remote Environment's paths never touch this Mac's disk.
    static func usesMainWorkingCopy(_ window: TmuxWindow, record: TopicRecord?, folders: FolderResolver) -> Bool {
        guard let saved = record?.session(of: window), let worktree = saved["worktree_path"]?.string.map(folders.folder),
              let repository = saved["repository_path"]?.string.map(folders.folder) else { return false }
        let folder = folders.folder(window.path)
        return repository.contains(folder) && !worktree.contains(folder)
    }
}
