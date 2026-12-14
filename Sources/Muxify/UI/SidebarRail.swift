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
    @State private var hovered: QuickSwitchTarget?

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
                    VStack(spacing: 4) {
                        if store.sessionsVisible {
                            if board.mode == .board {
                                let rows = board.rowsAboveBenchLine
                                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                                    if let target = row.id.quickSwitchTarget {
                                        boardCell(row, hint: index + 1, board: board)
                                            .modifier(CellPosition(target: target, hovered: $hovered, clearOnExit: true))
                                    }
                                }
                                let opened = board.openBelowBenchLine
                                if board.isBenchShown != nil || !opened.isEmpty {
                                    Divider().frame(width: 30).padding(.top, 4)
                                }
                                ForEach(opened, id: \.self) { target in
                                    openedCell(target, board: board)
                                        .modifier(CellPosition(target: target, hovered: $hovered, clearOnExit: true))
                                }
                            } else if board.sessionsEnabled {
                                ForEach(Array(store.sessions.enumerated()), id: \.element.id) { index, session in
                                    let state = store.sessionCardState(session, showsAllRows: false)
                                    RailCell(store: store, hint: index + 1, title: state.formatted.title,
                                             mark: state.mark, selected: state.holdsSelection,
                                             go: { store.goToSession(session.id) }) { _ in
                                        SessionCardMenu(store: store, state: state).body
                                    }
                                    .modifier(CellPosition(target: .session(session.id), hovered: $hovered))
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
                hovered = nil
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

    @ViewBuilder
    private func openedCell(_ target: QuickSwitchTarget, board: BoardModel) -> some View {
        if let row = board.rows.first(where: { $0.id.quickSwitchTarget == target }) {
            boardCell(row, hint: nil, board: board)
        } else if case .session(let id) = target, let session = store.sessions.first(where: { $0.id == id }) {
            let state = store.sessionCardState(session, showsAllRows: false)
            RailCell(store: store, hint: nil, title: state.formatted.title, mark: state.mark, selected: state.holdsSelection,
                     go: { store.goToSession(session.id) }) { _ in
                SessionCardMenu(store: store, state: state).body
            }
        }
    }

    @ViewBuilder
    private func boardCell(_ row: BoardModel.Row, hint: Int?, board: BoardModel) -> some View {
        let state = store.topicCardState(row, titles: board.titles, holdsSelection: row.id == board.activeTopic, showsAllRows: false)
        RailCell(store: store, hint: hint, title: state.formatted.title, mark: row.mark, selected: state.holdsSelection,
                 row: row, go: { store.goToTopic(row.id) }) { accessibility in
            if case .session(let id) = row.id {
                BoardSessionMenu(store: store, state: state, boardSession: id, steps: board.steps(of: row.id)).body
            } else {
                let menu = TopicCardMenu(store: store, state: state, steps: board.steps(of: row.id))
                if accessibility { menu.actions } else { menu.body }
            }
        }
    }
}

private struct CellPosition: ViewModifier {
    let target: QuickSwitchTarget
    @Binding var hovered: QuickSwitchTarget?
    var clearOnExit = false

    func body(content: Content) -> some View {
        content
            .onSidebarHover { inside in
                if inside { hovered = target }
                else if clearOnExit && hovered == target { hovered = nil }
            }
            .id(target)
    }
}

private struct RailCell<Menu: View>: View {
    let store: WorkspaceStore
    /// The card key's number; nil for an open card under the Bench line, which has none.
    let hint: Int?
    let title: String
    let mark: CardMark?
    let selected: Bool
    var row: BoardModel.Row?
    let go: () -> Void
    @ViewBuilder var menu: (Bool) -> Menu
    @State private var hovering = false

    var body: some View {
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
                .overlay {
                    if selected { BalatroBorder(angle: 0, shape: shape) }
                    else { shape.strokeBorder(.primary.opacity(0.1)) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(hint.map { "\($0) \(title)" } ?? title)
        .accessibilityValue(selected ? "selected" : "")
        .accessibilityIdentifier("rail-cell-\(key)")
        .accessibilityActions { menu(true) }
        .contextMenu { menu(false) }
        .overlay(alignment: .trailing) {
            if let row {
                VStack(spacing: 0) {
                    if case .topic(let id) = row.id {
                        pin(.topic(id), pinned: row.isPinned)
                        Spacer(minLength: 0)
                        corner("checkmark", label: "Settle", id: "rail-settle-\(key)") {
                            store.presentSettleTopic(id)
                        }
                    } else if case .session(let id) = row.id {
                        pin(.boardSession(id), pinned: row.isPinned)
                        Spacer(minLength: 0)
                    }
                }
                .padding(2)
                .disabled(store.changingTopic)
            }
        }
        .onSidebarHover { hovering = $0 }
    }

    /// The identifier part of the cell: its number, or "below" for an open card under the Bench line.
    private var key: String { hint.map(String.init) ?? "below-\(title)" }

    private func pin(_ card: WorkspaceStore.ActionCard, pinned: Bool) -> some View {
        corner(pinned ? "pin.fill" : "pin", label: pinned ? "Unpin" : "Pin", id: "rail-pin-\(key)") {
            store.pin(card, !pinned)
        }
    }

    private func corner(_ image: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: image).font(.system(size: 9, weight: .medium))
                .foregroundStyle(hovering ? Color.primary : Color.clear)
                .frame(width: 12, height: 12)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label) \(title)")
        .accessibilityIdentifier(id)
    }
}
