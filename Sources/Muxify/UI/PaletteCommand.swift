import AppKit
import MuxifyCore

enum PaletteCommand: String, CaseIterable {
    case newTopic = "New Topic…"
    case markRead = "Mark Read"
    case markUnread = "Mark Unread"
    case markAllRead = "Mark All as Read"
    case movePane = "Move Pane…"
    case moveWindow = "Move Window…"
    case moveSession = "Move Session…"
    case movePaneWithTab = "Move Pane with Active Tab…"
    case addSession = "Add a Session…"
    case newWindowIn = "New Window in…"
    case settleTopic = "Settle Topic…"
    case removeSessionFromTopic = "Remove Session from Topic"
    case forgetTopic = "Forget Topic…"
    case forgetSettledOlderThan = "Forget Settled Older Than…"
    case renameTopic = "Rename Topic…"
    case setTopicNote = "Set Topic Note…"
    case clearTopicNote = "Clear Topic Note"
    case renameWindow = "Rename a Window…"
    case moveTopicUp = "Move Topic Up"
    case moveTopicDown = "Move Topic Down"
    case pinTopic = "Pin"
    case unpinTopic = "Unpin"
    case unbench = "Unbench"
    case bench = "Bench"
    case maximize = "Maximize"
    case restore = "Restore"
    case maximizeTerminal = "Maximize Terminal"
    case maximizeBrowser = "Maximize Browser"
    case focusTerminal = "Focus Terminal"
    case focusBrowser = "Focus Browser"
    case zoomPane = "Zoom Pane"
    case closePane = "Close Pane"
    case splitPaneRight = "Split Pane Right"
    case splitPaneDown = "Split Pane Down"
    case splitPaneLeft = "Split Pane Left"
    case splitPaneUp = "Split Pane Up"
    case splitWindowRight = "Split Window Right"
    case splitWindowDown = "Split Window Down"
    case equalizePanes = "Equalize Panes"
    case savePaneRecording = "Save Pane Recording"
    case showSidebar = "Show Sidebar"
    case hideSidebar = "Hide Sidebar"
    case useSidebarRail = "Use Sidebar Rail"
    case useFullSidebar = "Use Full Sidebar"
    case peekSidebar = "Peek Sidebar"
    case closeSidebarPeek = "Close Sidebar Peek"
    case switchToSessions = "Switch to Sessions"
    case switchToBoard = "Switch to Board"
    case showBench = "Show Bench"
    case hideBench = "Hide Bench"
    case chooseUnbenched = "Choose Unbenched…"
    case raiseBenchLine = "Raise the Bench line"
    case lowerBenchLine = "Lower the Bench line"
    case moveBenchLineAbove = "Move Bench Line Above"
    case moveBenchLineBelow = "Move Bench Line Below"
    case replaceFromBench = "Replace from Bench…"
    case showTerminal = "Show Terminal"
    case hideTerminal = "Hide Terminal"
    case showBrowser = "Show Browser"
    case hideBrowser = "Hide Browser"
    case nextSession = "Show Next Session"
    case previousSession = "Show Previous Session"
    case nextTopic = "Show Next Topic"
    case previousTopic = "Show Previous Topic"
    case newAppWindow = "New Muxify Window"
    case newWindow = "New tmux Window"
    case newSession = "New Session in This Folder"
    case newWorktree = "New Worktree…"
    case removeWorktree = "Remove Worktree…"
    case settings = "Settings"
    case permissions = "Permissions"
    case openConfig = "Open Config"
    case openConfigOn = "Open Config on…"
    case reloadConfig = "Reload Config"
    case installExtensions = "Install Extensions"
    case installCLI = "Install Command Line Tool"
    case checkForUpdates = "Check for Updates"
    case newTab = "New Tab"
    case closeTab = "Close Tab"
    case closeOtherTabs = "Close Other Tabs"
    case closeTabs = "Close Tabs…"
    case reopenClosedTab = "Reopen Closed Tab"
    case openLocation = "Open Location"
    case nextTab = "Show Next Tab"
    case previousTab = "Show Previous Tab"
    case back = "Back"
    case forward = "Forward"
    case reloadPage = "Reload Page"
    case copyURL = "Copy URL"
    case developerTools = "Show Developer Tools"
    case clearBrowserHistory = "Clear Browser History…"

    /// The keybinding that does what this Command does, so the row shows its shortcut.
    var keybinding: ConfigAction? {
        switch self {
        case .newTopic: .newTopic
        case .markRead: .markRead
        case .markUnread: .markUnread
        case .markAllRead: .markAllRead
        case .movePane: .movePane
        case .moveWindow: .moveWindow
        case .moveSession: .moveSession
        case .addSession: .addSessionToTopic
        case .newWindowIn: .newWindowIn
        case .settleTopic: .settleTopic
        case .removeSessionFromTopic: .removeSessionFromTopic
        case .forgetTopic: .forgetTopic
        case .renameTopic: .renameTopic
        case .setTopicNote: .setTopicNote
        case .moveTopicUp: .moveTopicUp
        case .moveTopicDown: .moveTopicDown
        case .pinTopic, .unpinTopic: .togglePinTopic
        case .newAppWindow: .newAppWindow
        case .settings: .openSettings
        case .maximize, .restore: .toggleMaximize
        case .maximizeTerminal: .toggleMaximizeTerminal
        case .maximizeBrowser: .toggleMaximizeBrowser
        case .focusTerminal: .focusTerminal
        case .focusBrowser: .focusBrowser
        case .zoomPane: .toggleZoomPane
        case .closePane: .closePane
        case .splitPaneRight: .splitPaneRight
        case .splitPaneDown: .splitPaneDown
        case .splitPaneLeft: .splitPaneLeft
        case .splitPaneUp: .splitPaneUp
        case .splitWindowRight: .splitWindowRight
        case .splitWindowDown: .splitWindowDown
        case .equalizePanes: .equalizePanes
        case .nextTab: .selectNextTab
        case .previousTab: .selectPrevTab
        case .back: .browserBack
        case .forward: .browserForward
        case .closeTab: .closeTab
        case .reopenClosedTab: .reopenClosedTab
        case .showSidebar, .hideSidebar: .toggleSidebar
        case .useSidebarRail, .useFullSidebar: .toggleSidebarRail
        case .peekSidebar, .closeSidebarPeek: .peekSidebar
        case .switchToSessions, .switchToBoard: .toggleSidebarMode
        case .showBench, .hideBench: .toggleBench
        case .chooseUnbenched: .chooseUnbenched
        case .raiseBenchLine: .raiseBenchLine
        case .lowerBenchLine: .lowerBenchLine
        case .moveBenchLineAbove: .moveBenchLineAbove
        case .moveBenchLineBelow: .moveBenchLineBelow
        case .replaceFromBench: .replaceFromBench
        case .showTerminal, .hideTerminal: .toggleTerminal
        case .showBrowser, .hideBrowser: .toggleBrowser
        case .nextSession: .selectNextSession
        case .previousSession: .selectPrevSession
        case .nextTopic: .selectNextTopic
        case .previousTopic: .selectPrevTopic
        default: nil
        }
    }

    /// The CLI verbs that make the same change (ADR 0039).
    var mirror: CLIMirror {
        switch self {
        case .newTopic: .verb(.topicNew)
        case .markRead: .verbs([.topicMarkRead, .windowMarkRead, .agentMarkRead])
        case .markUnread: .verbs([.topicMarkUnread, .windowMarkUnread, .agentMarkUnread])
        case .markAllRead: .verb(.markAllRead)
        case .movePane, .moveWindow, .movePaneWithTab: .verb(.windowMove)
        case .moveSession: .verb(.sessionMove)
        case .addSession: .verb(.topicAddSession)
        case .newWindowIn: .verb(.windowNew)
        case .settleTopic: .verb(.topicSettle)
        case .removeSessionFromTopic: .verb(.sessionRemoveFromTopic)
        case .forgetTopic: .verb(.topicForget)
        case .forgetSettledOlderThan: .verb(.topicForgetSettled)
        case .renameTopic: .verb(.topicRename)
        case .setTopicNote, .clearTopicNote: .verb(.topicNote)
        case .renameWindow: .verb(.windowRename)
        case .moveTopicUp, .moveTopicDown: .verbs([.topicMove, .sessionMove])
        case .chooseUnbenched: .verb(.topicChooseUnbenched)
        case .raiseBenchLine, .lowerBenchLine, .moveBenchLineAbove, .moveBenchLineBelow: .verb(.boardBenchLine)
        case .replaceFromBench: .verb(.topicReplaceFromBench)
        case .pinTopic: .verb(.topicPin)
        case .unpinTopic: .verb(.topicUnpin)
        case .unbench: .verb(.topicUnbench)
        case .bench: .verb(.topicBench)
        case .newWindow: .verb(.windowNew)
        case .newSession: .verb(.sessionNew)
        case .newWorktree: .verb(.worktreeCreate)
        case .removeWorktree: .verb(.worktreeRemove)
        case .zoomPane: .verb(.windowZoom)
        case .closePane: .verb(.paneKill)
        case .splitPaneRight, .splitPaneDown, .splitPaneLeft, .splitPaneUp, .splitWindowRight, .splitWindowDown:
            .noMirror("An Agent splits a Pane with tmux's own split-window.")
        case .equalizePanes:
            .noMirror("An Agent spreads a Window's Panes out with tmux's own select-layout.")
        case .savePaneRecording:
            .noMirror("It saves what the user sees in one App Window, when the user sees a fault there.")
        case .maximize, .restore, .maximizeTerminal, .maximizeBrowser, .focusTerminal, .focusBrowser, .showSidebar, .hideSidebar,
             .useSidebarRail, .useFullSidebar, .peekSidebar, .closeSidebarPeek,
             .switchToSessions, .switchToBoard, .showTerminal, .hideTerminal, .showBrowser, .hideBrowser, .nextSession, .previousSession, .nextTopic, .previousTopic,
             .newAppWindow, .showBench, .hideBench:
            .noMirror("It changes only the view of one App Window.")
        case .newTab, .closeTab, .reopenClosedTab, .openLocation, .nextTab, .previousTab, .back, .forward, .reloadPage, .copyURL, .developerTools:
            .noMirror("It changes only the Browser of one App Window.")
        case .closeOtherTabs, .closeTabs:
            .noMirror("An Agent closes each Tab with muxify browser close --tab.")
        case .clearBrowserHistory:
            .noMirror("It removes a file of this Mac's app, which no Agent reads.")
        case .settings, .openConfig, .openConfigOn, .reloadConfig, .installExtensions, .installCLI:
            .noMirror("It sets up the app. An Agent edits the Config file directly.")
        case .permissions:
            .noMirror("It shows what macOS lets this Mac's Session Helper do, which no Agent changes.")
        case .checkForUpdates:
            .noMirror("It updates the app on this Mac, whose Update Button shows the result.")
        }
    }

    /// The name of the case, which a new title does not change: the key of its runs in the state database.
    var storedName: String { String(describing: self) }

    /// The Command that the state shows in this one's place, such as Unpin for Pin. While the state hides the partner,
    /// this Command also matches the partner's title, so "bench" finds Unbench on a Benched Topic.
    var partner: PaletteCommand? {
        switch self {
        case .pinTopic: .unpinTopic
        case .unpinTopic: .pinTopic
        case .bench: .unbench
        case .unbench: .bench
        case .markRead: .markUnread
        case .markUnread: .markRead
        case .showBench: .hideBench
        case .hideBench: .showBench
        case .useSidebarRail: .useFullSidebar
        case .useFullSidebar: .useSidebarRail
        case .peekSidebar: .closeSidebarPeek
        case .closeSidebarPeek: .peekSidebar
        case .showSidebar: .hideSidebar
        case .hideSidebar: .showSidebar
        case .showTerminal: .hideTerminal
        case .hideTerminal: .showTerminal
        case .showBrowser: .hideBrowser
        case .hideBrowser: .showBrowser
        case .maximize: .restore
        case .restore: .maximize
        case .switchToSessions: .switchToBoard
        case .switchToBoard: .switchToSessions
        case .newTopic, .markAllRead, .movePane, .moveWindow, .moveSession, .movePaneWithTab, .addSession, .newWindowIn, .settleTopic,
             .removeSessionFromTopic, .forgetTopic, .forgetSettledOlderThan, .renameTopic, .setTopicNote, .clearTopicNote,
             .renameWindow, .moveTopicUp, .moveTopicDown, .maximizeTerminal, .maximizeBrowser, .focusTerminal,
             .focusBrowser, .zoomPane, .closePane, .splitPaneRight, .splitPaneDown, .splitPaneLeft, .splitPaneUp, .splitWindowRight,
             .splitWindowDown, .equalizePanes, .savePaneRecording, .chooseUnbenched, .raiseBenchLine, .lowerBenchLine, .moveBenchLineAbove,
             .moveBenchLineBelow, .replaceFromBench, .nextSession, .previousSession, .nextTopic, .previousTopic, .newAppWindow,
             .newWindow, .newSession, .newWorktree, .removeWorktree, .settings, .permissions, .openConfig, .openConfigOn, .reloadConfig,
             .installExtensions, .installCLI, .checkForUpdates, .newTab, .closeTab, .closeOtherTabs, .closeTabs, .reopenClosedTab, .openLocation, .nextTab,
             .previousTab, .back, .forward, .reloadPage, .copyURL, .developerTools, .clearBrowserHistory: nil
        }
    }

    /// Whether ↩ on its row opens a step that asks for something. Such a Command keeps the palette open, and its title
    /// ends with "…" (ADR 0154).
    var opensStep: Bool {
        switch self {
        case .newTopic, .movePane, .moveWindow, .moveSession, .movePaneWithTab, .addSession, .newWindowIn, .settleTopic,
             .forgetTopic, .forgetSettledOlderThan, .renameTopic, .setTopicNote, .renameWindow, .chooseUnbenched,
             .replaceFromBench, .newWorktree, .removeWorktree, .openConfigOn, .closeTabs, .clearBrowserHistory:
            true
        case .markRead, .markUnread, .markAllRead, .removeSessionFromTopic, .clearTopicNote, .moveTopicUp, .moveTopicDown,
             .pinTopic, .unpinTopic, .unbench, .bench, .maximize, .restore, .maximizeTerminal, .maximizeBrowser,
             .focusTerminal, .focusBrowser, .zoomPane, .closePane, .splitPaneRight, .splitPaneDown, .splitPaneLeft,
             .splitPaneUp, .splitWindowRight, .splitWindowDown, .equalizePanes, .savePaneRecording, .showSidebar, .hideSidebar,
             .useSidebarRail, .useFullSidebar, .peekSidebar, .closeSidebarPeek, .switchToSessions, .switchToBoard, .showBench, .hideBench,
             .raiseBenchLine, .lowerBenchLine, .moveBenchLineAbove, .moveBenchLineBelow, .showTerminal, .hideTerminal,
             .showBrowser, .hideBrowser, .nextSession, .previousSession, .nextTopic, .previousTopic, .newAppWindow,
             .newWindow, .newSession, .settings, .permissions, .openConfig, .reloadConfig, .installExtensions, .installCLI,
             .checkForUpdates, .newTab, .closeTab, .closeOtherTabs, .reopenClosedTab, .openLocation, .nextTab,
             .previousTab, .back, .forward, .reloadPage, .copyURL, .developerTools:
            false
        }
    }

    /// What ⌘↩ on the row does in place of ↩, for a Command whose stronger form stops processes (ADR 0014).
    var commandReturnTitle: String? {
        switch self {
        case .removeSessionFromTopic: "Remove and Kill…"
        default: nil
        }
    }

    /// Commands that change the layout or move Focus. They run as their
    /// keybinding does, after the palette gives Focus back.
    var isLayout: Bool {
        switch self {
        case .maximize, .restore, .maximizeTerminal, .maximizeBrowser, .focusTerminal, .focusBrowser,
             .useSidebarRail, .useFullSidebar, .peekSidebar, .closeSidebarPeek,
             .showSidebar, .hideSidebar, .switchToSessions, .switchToBoard, .showTerminal, .hideTerminal, .showBrowser, .hideBrowser: true
        default: false
        }
    }
}

extension CommandPalette {
    var commands: [PaletteCommand] {
        guard let store else { return [] }
        let canChangeTopics = store.link.features.contains(.topics) && !store.changingTopic && store.board.topicsEnabled
        let hasOpenTopic = store.records.contains { $0.id == store.activeTopicID && $0.settledAt == nil }
        return PaletteCommand.allCases.filter { command in
            switch command {
            case .markRead: return store.canChangeRead(.read, in: store.currentReadTarget)
            case .markUnread: return store.canChangeRead(.unread, in: store.currentReadTarget)
            case .markAllRead: return store.canMarkAllRead
            case .newTopic: return store.canPlace(.topics) && !store.changingTopic
            case .movePane, .moveWindow, .moveSession: return canChangeTopics && store.selectedWindow != nil
            case .movePaneWithTab: return canChangeTopics && store.selectedWindow != nil && store.currentBrowser?.activeTab != nil
            case .addSession, .settleTopic: return canChangeTopics && hasOpenTopic
            case .newWindowIn: return canChangeTopics && hasOpenTopic && store.link.features.contains(.topicWindows)
            case .forgetTopic, .renameTopic, .setTopicNote: return canChangeTopics && hasOpenTopic && store.board.mode == .board
            case .forgetSettledOlderThan: return store.board.topicsEnabled && store.canForgetSettled
            case .clearTopicNote:
                return canChangeTopics && hasOpenTopic && store.board.mode == .board
                    && store.records.contains { $0.id == store.activeTopicID && $0.note != nil }
            case .removeSessionFromTopic:
                return canChangeTopics && hasOpenTopic && store.board.mode == .board
                    && store.selectedWindow?.topicID == store.activeTopicID
            case .moveTopicUp: return canChangeTopics && store.canMoveActiveCard(.previous)
            case .moveTopicDown: return canChangeTopics && store.canMoveActiveCard(.next)
            case .pinTopic, .unpinTopic:
                guard canChangeTopics, let pinned = store.currentActionCard.flatMap(store.pinState) else { return false }
                return pinned == (command == .unpinTopic)
            case .unbench: return canChangeTopics && store.currentActionCard.map { store.boardPresence(of: $0) == false } == true
            case .bench: return canChangeTopics && store.currentActionCard.map(store.canBench) == true
            case .installExtensions: return store.link.isOnThisMac
            // Only a build with an updater has it (UpdateFeed); its result shows on the Update Button.
            case .checkForUpdates: return UpdateModel.shared != nil
            case .newWorktree:
                return !store.changingTopic && ([store.sessionPaths] + store.shownEnvironments.map(\.sessionPaths)).joined()
                    .contains { !$0.layout.worktrees.isEmpty }
            case .removeWorktree: return !store.changingTopic
            case .openConfigOn: return !store.changingTopic && store.paletteMachines.count > 1
            case .nextSession, .previousSession, .nextTopic, .previousTopic:
                guard let step = command.keybinding?.step else { return false }
                return store.stepTarget(step.level, step.direction) != nil
            case .closeTab, .nextTab, .previousTab: return store.currentBrowser?.activeTab != nil
            case .closeOtherTabs: return (store.currentBrowser?.tabs.count ?? 0) > 1
            case .closeTabs: return store.canCloseTabs
            case .reopenClosedTab: return store.currentBrowser?.canReopenClosedTab == true
            case .back: return store.currentBrowser?.activeTab?.canGoBack == true
            case .forward: return store.currentBrowser?.activeTab?.canGoForward == true
            case .copyURL: return store.currentBrowser?.activeTab?.hasPage == true
            case .reloadPage, .developerTools: return store.currentBrowser?.activeTab?.showsPage == true
            case .clearBrowserHistory: return store.browserHistory.canClear
            case .maximize: return store.panelLayout.maximized == nil && store.canToggleMaximize
            case .restore: return store.currentBrowser != nil && store.panelLayout.maximized != nil
            case .maximizeTerminal: return store.panelLayout.maximized != .terminal && store.canMaximize(.terminal)
            case .maximizeBrowser: return store.panelLayout.maximized != .browser && store.canMaximize(.browser)
            case .focusTerminal, .focusBrowser: return store.currentBrowser != nil
            case .zoomPane, .splitPaneRight, .splitPaneDown, .splitPaneLeft, .splitPaneUp, .splitWindowRight, .splitWindowDown, .equalizePanes, .renameWindow: return store.selectedWindow != nil
            case .savePaneRecording: return store.canSavePaneRecording
            case .closePane: return store.link.features.contains(.closePane) && store.selectedWindow != nil
            case .useSidebarRail: return !store.sidebarRail
            case .useFullSidebar: return store.sidebarRail
            case .peekSidebar: return store.sidebarRailShown && store.sidebarPeek != .pinned
            case .closeSidebarPeek: return store.sidebarRailShown && store.sidebarPeek == .pinned
            case .showSidebar: return !store.sidebarShown
            case .hideSidebar: return store.sidebarShown
            case .switchToSessions, .switchToBoard:
                return store.sidebarModeSwitchRefusal == nil && store.sidebarModeSwitchTitle == command.rawValue
            case .showBench: return !store.presentsBench && store.canToggleBench
            case .hideBench: return store.presentsBench
            case .chooseUnbenched: return store.canChooseUnbenched
            case .raiseBenchLine: return store.canMoveBenchLine(.up)
            case .lowerBenchLine: return store.canMoveBenchLine(.down)
            case .moveBenchLineAbove: return canChangeTopics && store.currentActionCard.map { store.canMoveBenchLine(.above, of: $0) } == true
            case .moveBenchLineBelow: return canChangeTopics && store.currentActionCard.map { store.canMoveBenchLine(.below, of: $0) } == true
            case .replaceFromBench: return store.canReplaceFromBench
            case .showTerminal: return !store.panelLayout.shows(.terminal) && store.canToggle(.terminal)
            case .hideTerminal: return store.panelLayout.shows(.terminal) && store.canToggle(.terminal)
            case .showBrowser: return !store.panelLayout.shows(.browser) && store.canToggle(.browser)
            case .hideBrowser: return store.panelLayout.shows(.browser) && store.canToggle(.browser)
            default: return true
            }
        }
    }

    func shortcut(for command: PaletteCommand) -> String? {
        if let action = command.keybinding { return store?.config.keybinds.firstTrigger(for: action)?.symbol }
        switch command {
        case .newTab: return "⌘T"
        case .openLocation: return "⌘L"
        case .nextTab: return "⇧⌘]"
        case .previousTab: return "⇧⌘["
        case .back: return "⌘["
        case .forward: return "⌘]"
        case .reloadPage: return "⌘R"
        case .copyURL: return "⇧⌘C"
        case .developerTools: return "⌥⌘I"
        case .reloadConfig: return "⇧⌘,"
        default: return nil
        }
    }

    func run(_ command: PaletteCommand) {
        guard let store, commands.contains(command) else { return }
        store.recordRun(of: command)
        if command.isLayout, let action = command.keybinding {
            close()
            // close() gives Focus back in a main-queue block; this one runs after it.
            DispatchQueue.main.async { store.perform(action) }
            return
        }
        if !command.opensStep { close() }
        switch command {
        case .markRead: store.markCurrentRead()
        case .markUnread: store.changeRead(.unread, in: store.currentReadTarget)
        case .markAllRead: store.markAllRead()
        case .newTopic: store.presentNewTopic(keepingHistory: true)
        case .movePane: store.presentMovePane(nil, keepingHistory: true)
        case .movePaneWithTab: store.presentMovePane(nil, includesTab: true, keepingHistory: true)
        case .moveWindow: store.presentMoveWindow(keepingHistory: true)
        case .moveSession: store.presentMoveSession(keepingHistory: true)
        case .addSession: store.presentAddSession(keepingHistory: true)
        case .newWindowIn: store.presentNewWindowIn(keepingHistory: true)
        case .settleTopic: store.presentSettleTopic(keepingHistory: true)
        case .removeSessionFromTopic: if let window = store.selectedWindow { store.removeFromTopic(window) }
        case .forgetTopic: if let id = store.activeTopicID { store.presentForgetTopic(id, keepingHistory: true) }
        case .forgetSettledOlderThan: store.presentForgetSettled(keepingHistory: true)
        case .renameTopic: store.presentRenameTopic(keepingHistory: true)
        case .setTopicNote: store.presentSetTopicNote(keepingHistory: true)
        case .clearTopicNote: if let id = store.activeTopicID { store.setTopicNote(of: id, nil) }
        case .renameWindow:
            if let window = store.selectedWindow { begin(.text(.renameWindow(window)), text: window.name, keepingHistory: true) }
        case .unbench: if let card = store.currentActionCard { store.unbench(card) }
        case .bench: if let card = store.currentActionCard { store.bench(card) }
        case .moveTopicUp: store.moveActiveCard(.previous)
        case .moveTopicDown: store.moveActiveCard(.next)
        case .pinTopic: if let card = store.currentActionCard { store.pin(card, true) }
        case .unpinTopic: if let card = store.currentActionCard { store.pin(card, false) }
        case .showBench, .hideBench: store.toggleBenchPresentation()
        case .chooseUnbenched: store.presentChooseUnbenched(keepingHistory: true)
        case .raiseBenchLine: store.moveBenchLine(.up)
        case .lowerBenchLine: store.moveBenchLine(.down)
        case .moveBenchLineAbove: if let card = store.currentActionCard { store.moveBenchLine(.above, of: card) }
        case .moveBenchLineBelow: if let card = store.currentActionCard { store.moveBenchLine(.below, of: card) }
        case .replaceFromBench: store.presentReplaceFromBench(keepingHistory: true)
        case .nextSession, .previousSession, .nextTopic, .previousTopic:
            if let step = command.keybinding?.step { store.step(step.level, step.direction) }
        case .zoomPane: store.toggleZoomOfCurrentPane()
        case .closePane: store.closeCurrentPane()
        case .splitPaneRight: store.splitCurrentPane(.right)
        case .splitPaneDown: store.splitCurrentPane(.down)
        case .splitPaneLeft: store.splitCurrentPane(.left)
        case .splitPaneUp: store.splitCurrentPane(.up)
        case .splitWindowRight: store.splitCurrentPane(.right, full: true)
        case .splitWindowDown: store.splitCurrentPane(.down, full: true)
        case .equalizePanes: store.equalizePanes()
        case .savePaneRecording: store.savePaneRecording()
        case .newAppWindow: store.onNewAppWindow?()
        case .newWindow: store.newWindow()
        case .newSession: store.newSession()
        case .newWorktree: store.presentNewWorktree(keepingHistory: true)
        case .removeWorktree: store.presentRemoveWorktree(keepingHistory: true)
        case .settings: store.onOpenSettings?()
        case .permissions: store.onOpenPermissions?()
        case .openConfig: store.openConfig()
        case .openConfigOn: store.presentOpenConfig(keepingHistory: true)
        case .reloadConfig: store.reloadConfig()
        case .installExtensions: ExtensionsModel.shared.update()
        case .installCLI: CommandLineToolInstaller.run()
        case .checkForUpdates: UpdateModel.shared?.check()
        case .newTab: store.browserCommand(opensBrowser: true) { $0.newTab() }
        case .closeTab: store.currentBrowser?.closeActiveTab()
        case .closeOtherTabs: store.currentBrowser?.closeOtherTabs()
        case .closeTabs: store.presentCloseTabs(keepingHistory: true)
        case .reopenClosedTab: store.currentBrowser?.reopenClosedTab()
        case .openLocation: store.browserCommand(opensBrowser: true) { _ in store.focusAddressBar() }
        case .nextTab: store.currentBrowser?.selectTab(offset: 1)
        case .previousTab: store.currentBrowser?.selectTab(offset: -1)
        case .back: store.currentBrowser?.activeTab?.goBack()
        case .forward: store.currentBrowser?.activeTab?.goForward()
        case .reloadPage: store.currentBrowser?.activeTab?.reloadOrStop()
        case .copyURL: store.currentBrowser?.activeTab?.copyURL()
        case .developerTools: store.currentBrowser?.activeTab?.showDeveloperTools()
        case .clearBrowserHistory: begin(.clearHistory, keepingHistory: true)
        case .maximize, .restore, .maximizeTerminal, .maximizeBrowser, .focusTerminal, .focusBrowser,
             .useSidebarRail, .useFullSidebar, .peekSidebar, .closeSidebarPeek,
             .showSidebar, .hideSidebar, .switchToSessions, .switchToBoard, .showTerminal, .hideTerminal, .showBrowser, .hideBrowser: break
        }
    }

    /// ⌘↩ on a Command row: its `commandReturnTitle` form.
    func runCommandReturn(_ command: PaletteCommand) {
        guard let store, commands.contains(command) else { return }
        store.recordRun(of: command)
        switch command {
        case .removeSessionFromTopic:
            if let window = store.selectedWindow { begin(.confirm(PaletteConfirmation(.removeAndKill(window))), keepingHistory: true) }
        default: break
        }
    }
}
