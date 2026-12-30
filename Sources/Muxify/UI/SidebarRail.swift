import MuxifyCore
import SwiftUI

extension BoardModel {
    /// The open cards that the Board shows under its line, in list order: a Benched Location and the opened No Topic
    /// Session. The rail shows a cell for each under its line. They have no card key, so a cell shows the title's first letter.
    var openBelowBenchLine: [QuickSwitchTarget] {
        let benched = benchedLocation.flatMap(\.quickSwitchTarget)
        let noTopic = list.lazy.compactMap { item -> QuickSwitchTarget? in
            if case .noTopicSession(let opened) = item { return .session(opened.id.session) }
            return nil
        }.first
        return [noTopic, benched].compactMap { $0 }
    }
}

extension SidebarPeek {
    /// The card that a peek of the Board shows: the hovered card, or the Location in a held or pinned peek.
    func boardTarget(hovered: QuickSwitchTarget?, location: QuickSwitchTarget?) -> QuickSwitchTarget? {
        switch self {
        case .closed: nil
        case .hover: hovered
        case .held, .pinned: location
        }
    }
}

struct SidebarRail: View {
    let store: WorkspaceStore
    let peekWidth: CGFloat
    @State private var pointer = RailPointer()
    @State private var cells = HoverPointer<QuickSwitchTarget>()
    @Environment(\.scheduler) private var scheduler
    private static let cellSpacing: CGFloat = 4

    private var hovered: QuickSwitchTarget? { cells.item }

    private var location: QuickSwitchTarget? {
        store.shownSidebarMode == .board ? store.board.activeTopic?.quickSwitchTarget
            : store.selectedWindow.map { .session($0.sessionID) }
    }

    private var target: QuickSwitchTarget? {
        if store.shownSidebarMode == .board {
            return store.sidebarPeek.boardTarget(hovered: hovered, location: location)
        }
        return store.sidebarPeek == .hover ? hovered ?? location : location
    }

    var body: some View {
        let board = store.board
        VStack(spacing: 0) {
            if board.showsToggle {
                Button { store.toggleSidebarMode() } label: {
                    Image(systemName: board.mode == .board ? "square.grid.2x2" : "list.bullet")
                        .frame(width: 34, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(store.sidebarModeSwitchTitle)
                .accessibilityIdentifier("rail-mode")
                .help(store.sidebarModeSwitchTitle)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: Self.cellSpacing) {
                        if store.sessionsVisible {
                            if board.mode == .board {
                                let items = board.itemsAboveBenchLine
                                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                    if let target = item.quickSwitchTarget {
                                        boardCell(item, hint: index + 1, board: board)
                                            .modifier(CellPosition(target: target, cells: cells, gap: Self.cellSpacing, clearOnExit: true))
                                    }
                                }
                                let opened = board.openBelowBenchLine
                                if board.isBenchShown != nil || !opened.isEmpty {
                                    Divider().frame(width: 30).padding(.top, 4)
                                        .onSidebarHover(gap: Self.cellSpacing) { cells.pointer(isOnLine: $0, scheduler: scheduler) }
                                }
                                ForEach(opened, id: \.self) { target in
                                    openedCell(target, board: board)
                                        .modifier(CellPosition(target: target, cells: cells, gap: Self.cellSpacing, clearOnExit: true))
                                }
                            } else if board.sessionsEnabled {
                                ForEach(Array(store.sessions.enumerated()), id: \.element.id) { index, session in
                                    let state = store.sessionCardState(session, showsAllRows: false)
                                    RailCell(hint: index + 1, title: state.formatted.title,
                                             mark: state.mark, selected: state.holdsSelection,
                                             host: railHost(board.cardEnvironment), shown: state,
                                             go: { store.goToSession(session.id) }) { _ in
                                        SessionCardMenu(store: store, state: state).body
                                    }
                                    .equatable()
                                    .modifier(CellPosition(target: .session(session.id), cells: cells, gap: Self.cellSpacing))
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.never)
                .onChange(of: location, initial: true) { _, target in
                    if let target { proxy.scrollTo(target) }
                }
            }
        }
        .coordinateSpace(name: "sidebar-rail")
        .modifier(SidebarSelection(store: store))
        .contentShape(Rectangle())
        .onSidebarHover { pointer.overRail($0, store: store) }
        .onChange(of: store.sidebarPeek) { _, peek in
            if peek == .closed {
                cells.clear()
                pointer.panelClosed()
            }
        }
        .onChange(of: store.palette.isOpen) { _, open in
            guard open else { return }
            pointer.cancel()
            if store.sidebarPeek == .hover { store.sidebarPeek = .closed }
        }
        .onDisappear { pointer.cancel() }
        .background {
            PeekPanel(store: store, width: peekWidth, pointer: pointer, target: target,
                      peek: store.palette.isOpen ? .closed : store.sidebarPeek)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar-rail")
    }

    /// Every Host of the Config counts for the letters, so a Host that the user hides changes no other cell.
    private func railHost(_ environment: CardEnvironment?) -> RailHost? {
        environment.map { environment in
            RailHost(environment: environment,
                     letters: environment.shownName.flatMap { HostLetters.letters(of: store.remoteEnvironments.map(\.name))[$0] })
        }
    }

    @ViewBuilder
    private func openedCell(_ target: QuickSwitchTarget, board: BoardModel) -> some View {
        if let row = board.rows.first(where: { $0.id.quickSwitchTarget == target }) {
            boardCell(row, hint: nil, board: board)
        } else if case .session(let id) = target, let session = store.sessions.first(where: { $0.id == id }) {
            let state = store.sessionCardState(session, showsAllRows: false)
            RailCell(hint: nil, title: state.formatted.title, mark: state.mark, selected: state.holdsSelection,
                     host: railHost(board.cardEnvironment), shown: state,
                     go: { store.goToSession(session.id) }) { _ in
                SessionCardMenu(store: store, state: state).body
            }
            .equatable()
        }
    }

    @ViewBuilder
    private func boardCell(_ item: BoardModel.ListItem, hint: Int?, board: BoardModel) -> some View {
        switch item {
        case .card(let row): boardCell(row, hint: hint, board: board)
        case .environmentCard(let card):
            // A card of another shown Environment (ADR 0141): a click goes there in this App Window (ADR 0142).
            RailCell(hint: hint, title: card.title, mark: card.mark, selected: false,
                     host: railHost(card.environment), shown: card, go: { store.go(to: card) }) { _ in
                Button("Go to Topic") { store.go(to: card) }
            }
            .equatable()
        case .benchLine, .noTopicSession: EmptyView()
        }
    }

    @ViewBuilder
    private func boardCell(_ row: BoardModel.Row, hint: Int?, board: BoardModel) -> some View {
        let state = store.topicCardState(row, titles: board.titles, holdsSelection: row.id == board.activeTopic, showsAllRows: false)
        let steps = board.steps(of: row.id)
        RailCell(hint: hint, title: state.formatted.title, mark: row.mark, selected: state.holdsSelection,
                 host: railHost(board.cardEnvironment), shown: RailCardShown(state: state, steps: steps), go: { store.goToTopic(row.id) }) { accessibility in
            if case .session(let id) = row.id {
                BoardSessionMenu(store: store, state: state, boardSession: id, steps: steps).body
            } else {
                let menu = TopicCardMenu(store: store, state: state, steps: steps)
                if accessibility { menu.actions } else { menu.body }
            }
        }
        .equatable()
    }
}

/// The Environment of a cell's card, as the cell shows it: the Host's letters, none for Local. VoiceOver says its name.
private struct RailHost: Equatable {
    let environment: CardEnvironment
    let letters: String?
}

private struct CellPosition: ViewModifier {
    let target: QuickSwitchTarget
    let cells: HoverPointer<QuickSwitchTarget>
    /// The space between two cells.
    let gap: CGFloat
    var clearOnExit = false
    @Environment(\.scheduler) private var scheduler

    func body(content: Content) -> some View {
        content
            .onSidebarHover(gap: gap) { inside in
                if inside || clearOnExit { cells.pointer(isInside: inside, item: target, scheduler: scheduler) }
            }
            .id(target)
    }
}

/// What the menu of a Board card's cell shows.
private struct RailCardShown: Equatable {
    let state: TopicCardState
    let steps: CardSteps
}

/// A cell draws again only when what it or its menu shows changed, not on each build of the Board: `go` and `menu`
/// read only what `shown` holds.
private struct RailCell<Shown: Equatable, Menu: View>: View, Equatable {
    /// The card key's number; nil for an open card under the Bench line, which has none.
    let hint: Int?
    let title: String
    let mark: CardMark?
    let selected: Bool
    /// The Environment of the card while more than one is shown.
    let host: RailHost?
    let shown: Shown
    let go: () -> Void
    @ViewBuilder var menu: (Bool) -> Menu

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.hint == rhs.hint && lhs.title == rhs.title && lhs.mark == rhs.mark && lhs.selected == rhs.selected
            && lhs.host == rhs.host && lhs.shown == rhs.shown
    }

    var body: some View {
        let _ = BodyCount.tick("RailCell")
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Button(action: go) {
            Text(hint.map(String.init) ?? String(title.prefix(1)).uppercased())
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .frame(width: 34, height: 34)
                .background(shape.fill(.primary.opacity(selected ? 0.1 : 0.04)))
                .overlay(alignment: .leading) {
                    if let mark {
                        RowMarkSpine(mark: mark).frame(width: 3, height: 19).padding(.leading, 3)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if let letters = host?.letters {
                        Text(letters)
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.trailing, 4)
                            .padding(.bottom, 2)
                    }
                }
                .overlay {
                    if selected { BalatroBorder(angle: 0, shape: shape) }
                    else { shape.strokeBorder(.primary.opacity(0.1)) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel((hint.map { "\($0) \(title)" } ?? title) + (host?.environment.spoken ?? ""))
        .accessibilityValue(selected ? "selected" : "")
        .accessibilityIdentifier("rail-cell-\(key)")
        .accessibilityActions { menu(true) }
        .contextMenu { menu(false) }
    }

    /// The identifier part of the cell: its number, or "below" for an open card under the Bench line.
    private var key: String { hint.map(String.init) ?? "below-\(title)" }
}
