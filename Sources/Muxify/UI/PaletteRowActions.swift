import AppKit
import MuxifyCore

extension PaletteItem {
    var readTarget: ReadPlan.Place? {
        switch ref {
        case .topic(let id, _): return .topic(id)
        case .session(let session): return .session(session.id)
        case .window(let window): return .window(window.id)
        case .agent(let agent): return .pane(agent.paneID)
        case .sessionPath, .boardSession, .choice, .command, .tag: return nil
        }
    }
}

extension ReadPlan.Place {
    /// The request that `muxify <noun> mark-read` or `mark-all-read` also sends. Only Read applies to the Environment.
    func request(_ change: ReadChange) -> EnvironmentRequest? {
        switch self {
        case .environment: return change == .read ? EnvironmentRequest(.markAllRead) : nil
        case .topic(let id): return EnvironmentRequest(.markRead(change, scope: .topic), target: .topic(.id(id)))
        case .session(let id): return SessionID(rawValue: id).map { EnvironmentRequest(.markRead(change, scope: .session), target: .session($0)) }
        case .window(let id): return WindowID(rawValue: id).map { EnvironmentRequest(.markRead(change, scope: .window), target: .window($0)) }
        case .pane(let id): return PaneID(rawValue: id).map { EnvironmentRequest(.markRead(change, scope: .pane), target: .pane($0)) }
        }
    }
}

extension CommandPalette {
    func performRowAction(_ action: PaletteAction, item: PaletteItem) {
        guard let store else { return }
        if action == .markRead || action == .markUnread {
            close()
            store.changeRead(action == .markRead ? .read : .unread, in: item.readTarget)
            return
        }
        if case .boardSession(let id) = item.ref {
            switch action {
            case .startTopicFresh: close(); store.reopenBoardSession(id, .startFresh)
            case .pinTopic: close(); store.pin(.boardSession(id), true)
            case .unpinTopic: close(); store.pin(.boardSession(id), false)
            case .bench: close(); store.bench(.boardSession(id))
            case .moveBenchLineAbove: close(); store.moveBenchLine(.above, of: .boardSession(id))
            case .moveBenchLineBelow: close(); store.moveBenchLine(.below, of: .boardSession(id))
            default: break
            }
            return
        }
        if case .topic(let id, _) = item.ref,
           let topic = store.records.first(where: { $0.id == id }) {
            switch action {
            case .settleTopic: begin(.confirm(PaletteConfirmation(.settle(topic))), keepingHistory: true)
            case .forgetTopic: begin(.confirm(PaletteConfirmation(.forget(topic))), keepingHistory: true)
            case .rename: begin(.text(.renameTopic(topic)), text: topic.title ?? "", keepingHistory: true)
            case .editTags: store.presentEditTags(of: id, keepingHistory: true)
            case .setTopicNote: begin(.text(.topicNote(topic)), text: topic.note ?? "", keepingHistory: true)
            case .clearTopicNote: close(); store.setTopicNote(of: id, nil)
            case .addSessionToTopic: store.refreshSessionPaths(); begin(.addSession(topic), keepingHistory: true)
            case .newWindowIn: store.refreshSessionPaths(); begin(.newWindowIn(topic), keepingHistory: true)
            case .pinTopic: close(); store.pin(.topic(id), true)
            case .unpinTopic: close(); store.pin(.topic(id), false)
            case .unbench: close(); store.unbench(.topic(id))
            case .bench: close(); store.bench(.topic(id))
            case .moveBenchLineAbove: close(); store.moveBenchLine(.above, of: .topic(id))
            case .moveBenchLineBelow: close(); store.moveBenchLine(.below, of: .topic(id))
            case .reopenTopic: close(); store.reopenTopic(id, .reopen)
            case .startTopicFresh: close(); store.reopenTopic(id, .startFresh)
            default: break
            }
            return
        }
        let window: TmuxWindow?
        let scope: MoveDraft.Scope
        let paneID: String?
        switch item.ref {
        case .window(let value): window = value; scope = .window; paneID = nil
        case .session(let session): window = session.windows.first; scope = .session; paneID = nil
        case .agent(let agent): window = store.windows.first { $0.id == agent.windowID }; scope = .pane; paneID = agent.paneID
        default: window = nil; scope = .window; paneID = nil
        }
        switch action {
        case .revealFolder: close(); NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: item.path)
        case .move:
            if let window { begin(.move(MoveDraft(window: window, paneID: paneID ?? window.activePaneID, scope: scope)), keepingHistory: true) }
        case .rename:
            guard let window else { break }
            if scope == .session { begin(.text(.renameSession(window)), text: SessionNaming.base(of: window.sessionName,
                topic: store.records.first { $0.id == window.topicID }), keepingHistory: true) }
            else { begin(.text(.renameWindow(window)), text: window.name, keepingHistory: true) }
        case .killWindow:
            if let window { begin(.confirm(PaletteConfirmation(.killWindow(window))), keepingHistory: true) }
        case .killSession:
            if let window { begin(.confirm(PaletteConfirmation(.killSession(window))), keepingHistory: true) }
        case .unbench:
            if let window { close(); store.unbench(.session(window.sessionID)) }
        case .pinTopic:
            if let window { close(); store.pin(.session(window.sessionID), true) }
        case .unpinTopic:
            if let window { close(); store.pin(.session(window.sessionID), false) }
        case .bench:
            if let window { close(); store.bench(.session(window.sessionID)) }
        case .moveBenchLineAbove:
            if let window { close(); store.moveBenchLine(.above, of: .session(window.sessionID)) }
        case .moveBenchLineBelow:
            if let window { close(); store.moveBenchLine(.below, of: .session(window.sessionID)) }
        case .newWindow:
            if let window { close(); store.newWindow(beside: window) }
        case .removeFromTopicAndKill:
            if let window, scope == .session { begin(.confirm(PaletteConfirmation(.removeAndKill(window))), keepingHistory: true) }
        case .removeFromTopic:
            if let window {
                close()
                if scope == .session { store.removeFromTopic(window) }
                else { store.removeWindowFromTopic(window) }
            }
        default: break
        }
    }
}
