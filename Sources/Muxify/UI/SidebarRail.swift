import MuxifyCore
import SwiftUI

extension SidebarPeek {
    func boardAnchor(hovered: QuickSwitchTarget?, location: QuickSwitchTarget?) -> PeekAnchor? {
        switch self {
        case .closed, .held: nil
        case .hover: hovered.map { PeekAnchor(target: $0, top: 0) }
        case .pinned: location.map { PeekAnchor(target: $0, top: 0) }
        }
    }
}

struct SidebarRail: View {
    let store: WorkspaceStore
    let peekWidth: CGFloat
    @State private var pointer = RailPointer()
    @State private var hovered: QuickSwitchTarget?
    @State private var tops: [QuickSwitchTarget: CGFloat] = [:]

    private var location: QuickSwitchTarget? {
        store.shownSidebarMode == .board ? store.board.activeTopic?.quickSwitchTarget
            : store.selectedWindow.map { .session($0.sessionID) }
    }

    private var anchor: PeekAnchor? {
        if store.shownSidebarMode == .board {
            return store.sidebarPeek.boardAnchor(hovered: hovered, location: location)
        }
        let target = store.sidebarPeek == .hover ? hovered ?? location : location
        guard let target, let top = tops[target] else { return nil }
        return PeekAnchor(target: target, top: top - (store.board.showsToggle ? 30 : 0))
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
                                            .modifier(CellPosition(target: target, tops: $tops, hovered: $hovered, clearOnExit: true))
                                    }
                                }
                                if board.isBenchShown != nil {
                                    Divider().frame(width: 30).padding(.top, 4)
                                }
                            } else if board.sessionsEnabled {
                                ForEach(Array(store.sessions.enumerated()), id: \.element.id) { index, session in
                                    let state = store.sessionCardState(session, showsAllRows: false)
                                    RailCell(store: store, hint: index + 1, title: state.formatted.title,
                                             mark: state.mark, selected: state.holdsSelection,
                                             go: { store.goToSession(session.id) }) { _ in
                                        SessionCardMenu(store: store, state: state).body
                                    }
                                    .modifier(CellPosition(target: .session(session.id), tops: $tops, hovered: $hovered))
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
            PeekPanel(store: store, width: peekWidth, pointer: pointer, anchor: anchor,
                      peek: store.palette.isOpen ? .closed : store.sidebarPeek)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar-rail")
    }

    @ViewBuilder
    private func boardCell(_ row: BoardModel.Row, hint: Int, board: BoardModel) -> some View {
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
    @Binding var tops: [QuickSwitchTarget: CGFloat]
    @Binding var hovered: QuickSwitchTarget?
    var clearOnExit = false

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("sidebar-rail")).minY } action: {
                tops[target] = $0
            }
            .onSidebarHover { inside in
                if inside { hovered = target }
                else if clearOnExit && hovered == target { hovered = nil }
            }
            .onDisappear { tops[target] = nil }
            .id(target)
    }
}

private struct RailCell<Menu: View>: View {
    let store: WorkspaceStore
    let hint: Int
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
            Text(String(hint))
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
        .accessibilityLabel("\(hint) \(title)")
        .accessibilityValue(selected ? "selected" : "")
        .accessibilityIdentifier("rail-cell-\(hint)")
        .accessibilityActions { menu(true) }
        .contextMenu { menu(false) }
        .overlay(alignment: .trailing) {
            if let row {
                VStack(spacing: 0) {
                    if case .topic(let id) = row.id {
                        pin(.topic(id), pinned: row.isPinned)
                        Spacer(minLength: 0)
                        corner("checkmark", label: "Settle", id: "rail-settle-\(hint)") {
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

    private func pin(_ card: WorkspaceStore.ActionCard, pinned: Bool) -> some View {
        corner(pinned ? "pin.fill" : "pin", label: pinned ? "Unpin" : "Pin", id: "rail-pin-\(hint)") {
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
