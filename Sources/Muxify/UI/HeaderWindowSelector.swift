import SwiftUI
import MuxifyCore

struct HeaderTopicStrip {
    let title: String
    /// The Host of the Topic while more than one Environment is shown; nil for Local.
    var host: String?
    let hint: Int?
    let windows: [HeaderWindow]
}

struct HeaderWindow: Identifiable {
    let window: TmuxWindow
    var folder: String?
    var startsSession = false
    var shortcut: String?
    var mark: AgentMark?
    var id: String { window.id }
    var title: String { "\(window.index): \(window.name)" }

    var panes: String? {
        guard folder != nil else { return nil }
        if window.isZoomed { return "⤢ \(window.paneCount)" }
        return window.paneCount > 1 ? "◫ \(window.paneCount)" : nil
    }

    var menuTitle: String {
        [folder, shortcut, title, panes].compactMap { $0 }.joined(separator: "  ")
    }

    var help: String {
        guard let folder else { return window.displayTitle }
        return "\(folder)  \(window.displayTitle)"
    }
}

extension WorkspaceStore {
    /// The header's title, the Topic title or the Session name on the rail, shows that Peek Sidebar pinned the peek.
    /// A hover or held peek closes by itself, so it shows no mark.
    var headerTitleIsPinned: Bool { sidebarPeek == .pinned }

    var headerTopicStrip: HeaderTopicStrip? {
        guard sidebarRailShown, board.mode == .board, let card = board.activeCard,
              let target = card.id.quickSwitchTarget else { return nil }
        let targets = quickSwitchTargets
        let hint = targets.cards.firstIndex(of: target).map { $0 + 1 }
        var shortcuts: [QuickSwitchTarget: String] = [:]
        for action in ConfigAction.allCases {
            guard let selection = action.quickSwitchSelection, case .window = selection,
                  let window = targets.target(for: selection) else { continue }
            shortcuts[window] = config.keybinds.firstTrigger(for: action)?.symbol
        }
        let marks = board.windowMarks
        var previous: String?
        let windows = card.distinctWindows.map { row in
            defer { previous = row.sessionID }
            let window = row.item.window
            return HeaderWindow(window: window, folder: row.folderLabel, startsSession: row.sessionID != previous,
                                shortcut: shortcuts[.window(window.id)], mark: marks[window.id])
        }
        return HeaderTopicStrip(title: card.title, host: board.cardEnvironment?.shownName, hint: hint, windows: windows)
    }
}

struct HeaderWindowSelector: View {
    let store: WorkspaceStore
    let current: TmuxWindow
    let strip: HeaderTopicStrip?
    @State private var hovering = false
    @Environment(\.interfaceFontSize) private var fontSize

    private var windows: [HeaderWindow] {
        strip?.windows ?? store.presentedWindows.filter { $0.sessionID == current.sessionID }
            .sorted { $0.index < $1.index }.map { HeaderWindow(window: $0) }
    }

    var body: some View {
        let items = windows
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 3) {
                ForEach(items) { item in
                    if item.startsSession, let folder = item.folder {
                        Text(folder).font(fontSize.font(11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    HeaderTextButton(isOn: item.id == current.id, action: { store.select(item.window) }) {
                        HStack(spacing: 4) {
                            if let mark = item.mark { AgentMarkView(mark: mark) }
                            if let key = item.shortcut {
                                Text(key).font(fontSize.font(10)).foregroundStyle(.secondary)
                            }
                            Text(item.title).font(fontSize.font(12, weight: .medium, design: .monospaced))
                            if let panes = item.panes {
                                Text(panes).font(fontSize.font(11))
                                    .foregroundStyle(item.window.isZoomed ? NoteLine.color : Color.secondary)
                            }
                        }
                        .lineLimit(1)
                    }
                    .help(item.help)
                    .accessibilityIdentifier("header-window-\(item.id)")
                    .accessibilityLabel(item.menuTitle)
                    .accessibilityValue(item.id == current.id ? "selected" : "")
                }
            }
            // Measure the whole list, not a truncated version of it, before choosing the dropdown.
            .fixedSize(horizontal: true, vertical: false)

            dropdown(items)
        }
    }

    private func dropdown(_ items: [HeaderWindow]) -> some View {
        let selected = items.first { $0.id == current.id } ?? HeaderWindow(window: current)
        return Menu {
            ForEach(items) { item in
                Button { store.select(item.window) } label: {
                    if item.id == current.id {
                        Label(item.menuTitle, systemImage: "checkmark")
                    } else {
                        Text(item.menuTitle)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                if let mark = selected.mark { AgentMarkView(mark: mark) }
                Text(selected.menuTitle)
                    .font(fontSize.font(12, weight: .medium, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .font(fontSize.font(9, weight: .semibold))
            }
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 8)
            .frame(height: fontSize(24))
            .background {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.accentColor.opacity(hovering ? 0.3 : 0.22))
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        // The minimum keeps room for the menu when the Topic title (layout priority 1) takes the rest of the header.
        .frame(minWidth: fontSize(120), maxWidth: fontSize(220), alignment: .leading)
        .onHover { hovering = $0 }
        .help("Switch Window")
        .accessibilityIdentifier("header-window-menu")
        .accessibilityLabel("Windows")
        .accessibilityValue(selected.menuTitle)
        .accessibilityActions {
            ForEach(items) { item in
                Button("Select \(item.menuTitle)") { store.select(item.window) }
            }
        }
        .actsOnFirstClick()
    }
}
