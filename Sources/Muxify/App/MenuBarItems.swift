import AppKit
import MuxifyCore

/// One item of a menu of the menu bar, as the focused App Window's store and Config make it when the menu fills.
/// `MainMenu` shows each one as an `NSMenuItem`; a test reads the same items to see what the menu bar offers.
enum MenuBarItem {
    /// An item of Muxify's own.
    case command(MenuCommand)
    /// An item of AppKit's, which sends `action` to the first responder that takes it.
    case standard(String, Selector, key: String = "", modifiers: NSEvent.ModifierFlags = .command)
    case separator
}

/// What a Muxify item says, its shortcut, whether it can act and shows a check mark, and what it does when chosen.
struct MenuCommand {
    let title: String
    var trigger: KeyTrigger?
    var isEnabled = true
    var isChecked = false
    let action: () -> Void
}

/// The File, View and Browser menus for one App Window's store and its Config (ADR 0083). Their titles, check marks,
/// enabled states and shortcuts follow that App Window, so the menu fills them again each time it opens. With no
/// store, as when no App Window is focused, an item that needs one is disabled.
@MainActor struct MenuBarItems {
    let store: WorkspaceStore?
    let config: Config
    /// File › New Muxify Window: the app makes the App Window.
    let newAppWindow: () -> Void

    private var keybinds: Keybinds { config.keybinds }

    var file: [MenuBarItem] {
        let store = self.store
        /// Only an App Window whose Environment serves Topics offers them.
        let topicsAvailable = store.map { $0.link.features.contains(.topics) && !$0.changingTopic } ?? false
        let topicsEnabled = store?.board.topicsEnabled == true
        let hasWindow = store?.selectedWindow != nil
        let remoteActionEnabled = store.map { $0.link.isOnThisMac || $0.isConnected } ?? false
        return [
            item("New Muxify Window", keybinds.firstTrigger(for: .newAppWindow), action: newAppWindow),
            .separator,
            item("New Topic…", keybinds.firstTrigger(for: .newTopic),
                 enabled: store.map { $0.canPlace(.topics) && !$0.changingTopic } ?? false) { store?.presentNewTopic() },
            item("Move Pane…", keybinds.firstTrigger(for: .movePane), enabled: topicsAvailable && hasWindow) {
                store?.presentMovePane(nil)
            },
            item("Move Window…", keybinds.firstTrigger(for: .moveWindow), enabled: topicsAvailable && topicsEnabled && hasWindow) {
                store?.presentMoveWindow()
            },
            item("Move Session…", keybinds.firstTrigger(for: .moveSession), enabled: topicsAvailable && topicsEnabled && hasWindow) {
                store?.presentMoveSession()
            },
            item("Add a Session to Topic…", keybinds.firstTrigger(for: .addSessionToTopic),
                 enabled: topicsAvailable && store?.activeTopicID != nil) { store?.presentAddSession() },
            item("Settle Topic…", keybinds.firstTrigger(for: .settleTopic), enabled: topicsAvailable && store?.activeTopicID != nil) {
                store?.presentSettleTopic()
            },
            .separator,
            // Enabled with any current target, so the shortcut always reaches `markCurrentRead` and its Pill.
            item("Mark Read", keybinds.firstTrigger(for: .markRead), enabled: store?.currentReadTarget != nil) {
                store?.markCurrentRead()
            },
            item("Mark Unread", keybinds.firstTrigger(for: .markUnread),
                 enabled: store?.canChangeRead(.unread, in: store?.currentReadTarget) == true) {
                store?.changeRead(.unread, in: store?.currentReadTarget)
            },
            item("Mark All as Read", keybinds.firstTrigger(for: .markAllRead), enabled: store?.canChangeRead(.read, in: .environment) == true) {
                store?.changeRead(.read, in: .environment)
            },
            .separator,
            item("New Tab", KeyTrigger(modifiers: .command, key: .character("t")), enabled: store != nil) {
                store?.browserCommand(opensBrowser: true) { $0.newTab() }
            },
            item("New tmux Window", enabled: remoteActionEnabled) { store?.newWindow() },
            item("New Session in This Folder", enabled: remoteActionEnabled) { store?.newSession() },
            // Two separators, as the SwiftUI shell had them. AppKit adds Close All (⌥⌘W) as Close's alternate.
            .separator,
            .separator,
            .standard("Close", #selector(NSWindow.performClose(_:)), key: "w"),
        ]
    }

    var view: [MenuBarItem] {
        let store = self.store
        let config = self.config
        return [
            item(store?.sidebarShown == true ? "Hide Sidebar" : "Show Sidebar", keybinds.firstTrigger(for: .toggleSidebar),
                 enabled: store != nil) { store?.toggleSidebar() },
            item("Use Sidebar Rail", keybinds.firstTrigger(for: .toggleSidebarRail),
                 enabled: store != nil, checked: store?.sidebarRail == true) { store?.toggleSidebarRail() },
            item(store?.sidebarPeek == .pinned ? "Close Sidebar Peek" : "Peek Sidebar", keybinds.firstTrigger(for: .peekSidebar),
                 enabled: store?.sidebarRailShown == true) { store?.peekSidebar() },
            item(store?.sidebarModeSwitchTitle ?? "Switch to Sessions", keybinds.firstTrigger(for: .toggleSidebarMode),
                 enabled: store.map { $0.sidebarModeSwitchRefusal == nil } ?? false) { store?.toggleSidebarMode() },
            item("Show Sessions", enabled: store != nil, checked: store?.sessionsVisible ?? true) { store?.sessionsVisible.toggle() },
            item("Show Agents", enabled: store.map { config.sidebar.agents[$0.shownSidebarMode] == nil } ?? false,
                 checked: store?.agentsVisible ?? true) { store?.agentsVisible.toggle() },
            item("Show Panes", enabled: store != nil && config.sidebar.panes == nil, checked: store?.panesVisible ?? false) {
                store?.panesVisible.toggle()
            },
            item(store?.presentsBench == true ? "Hide Bench" : "Show Bench", keybinds.firstTrigger(for: .toggleBench),
                 enabled: store?.canToggleBench == true) { store?.toggleBenchPresentation() },
            item(store?.currentGitView?.isOpen == true ? "Hide Git View" : "Show Git View", keybinds.firstTrigger(for: .toggleGitView),
                 enabled: store.map { $0.selectedWindow != nil && $0.gitViewRefusal == nil } ?? false) { store?.toggleGitView() },
            item(store?.activeChatPane != nil ? "Show Terminal View" : "Show Chat View", keybinds.firstTrigger(for: .toggleChatView),
                 enabled: store?.chatOfferedPane != nil) { store?.toggleChatView() },
            .separator,
        ] + config.commandPalettes.map { palette in
            // The Command Palettes; their keybindings act in the key monitor.
            item(palette.name, palette.triggers.first, enabled: store != nil) { store?.palette.toggle(palette) }
        }
    }

    /// Browser shortcuts act outside the terminal; in the terminal the user's Ghostty/tmux bindings own these keys.
    var browser: [MenuBarItem] {
        let store = self.store
        let activeTabHasPage = store?.currentBrowser?.activeTab?.hasPage == true
        let activeTabShowsPage = store?.currentBrowser?.activeTab?.showsPage == true
        let hasBrowser = store?.currentBrowser != nil
        return [
            item(store?.panelLayout.shows(.browser) == true ? "Hide Browser" : "Show Browser", keybinds.firstTrigger(for: .toggleBrowser),
                 enabled: store?.canToggle(.browser) == true) { store?.toggle(.browser) },
            item(store?.panelLayout.shows(.terminal) == true ? "Hide Terminal" : "Show Terminal", keybinds.firstTrigger(for: .toggleTerminal),
                 enabled: store?.canToggle(.terminal) == true) { store?.toggle(.terminal) },
            item(store?.panelLayout.maximized == nil ? "Maximize" : "Restore", keybinds.firstTrigger(for: .toggleMaximize),
                 enabled: store?.canToggleMaximize == true) { store?.toggleMaximize() },
            item("Maximize Terminal", keybinds.firstTrigger(for: .toggleMaximizeTerminal), enabled: store?.canMaximize(.terminal) == true,
                 checked: store?.panelLayout.maximized == .terminal) { store?.toggleMaximize(.terminal) },
            item("Maximize Browser", keybinds.firstTrigger(for: .toggleMaximizeBrowser), enabled: store?.canMaximize(.browser) == true,
                 checked: store?.panelLayout.maximized == .browser) { store?.toggleMaximize(.browser) },
            .separator,
            item("Open Location…", KeyTrigger(modifiers: .command, key: .character("l"))) {
                store?.browserCommand(opensBrowser: true) { _ in store?.focusAddressBar() }
            },
            .separator,
            item("Find…", keybinds.firstTrigger(for: .findInPage), enabled: activeTabShowsPage) {
                store?.browserCommand { $0.activeTab?.showFind() }
            },
            item("Find Next", enabled: activeTabShowsPage) { store?.browserCommand { $0.activeTab?.findNext() } },
            item("Find Previous", enabled: activeTabShowsPage) { store?.browserCommand { $0.activeTab?.findPrevious() } },
            .separator,
            item("Close Tab", keybinds.firstTrigger(for: .closeTab)) { store?.browserCommand { $0.closeActiveTab() } },
            item("Close Other Tabs", enabled: (store?.currentBrowser?.tabs.count ?? 0) > 1) { store?.currentBrowser?.closeOtherTabs() },
            item("Close Tabs…", enabled: store?.canCloseTabs == true) { store?.presentCloseTabs() },
            item("Reopen Closed Tab", keybinds.firstTrigger(for: .reopenClosedTab), enabled: store?.currentBrowser?.canReopenClosedTab == true) {
                store?.currentBrowser?.reopenClosedTab()
            },
            item("Show Next Tab", keybinds.firstTrigger(for: .selectNextTab)) { store?.browserCommand { $0.selectTab(offset: 1) } },
            item("Show Previous Tab", keybinds.firstTrigger(for: .selectPrevTab)) { store?.browserCommand { $0.selectTab(offset: -1) } },
            .separator,
            item("Back", keybinds.firstTrigger(for: .browserBack)) { store?.browserCommand { $0.activeTab?.goBack() } },
            item("Forward", keybinds.firstTrigger(for: .browserForward)) { store?.browserCommand { $0.activeTab?.goForward() } },
            item("Reload Page", KeyTrigger(modifiers: .command, key: .character("r"))) {
                store?.browserCommand { $0.activeTab?.reloadOrStop() }
            },
            item("Copy URL", KeyTrigger(modifiers: [.command, .shift], key: .character("c")), enabled: activeTabHasPage) {
                store?.browserCommand { $0.activeTab?.copyURL() }
            },
            item("Show Developer Tools", KeyTrigger(modifiers: [.command, .option], key: .character("i")),
                 enabled: store?.panelLayout.shows(.browser) == true && activeTabShowsPage) {
                store?.browserCommand { $0.activeTab?.showDeveloperTools() }
            },
            .separator,
            item("Focus Terminal", keybinds.firstTrigger(for: .focusTerminal), enabled: hasBrowser) { store?.focus(.terminal) },
            item("Focus Browser", keybinds.firstTrigger(for: .focusBrowser), enabled: hasBrowser) { store?.focus(.browser) },
            item("Toggle Focus", keybinds.firstTrigger(for: .toggleFocus), enabled: hasBrowser) { store?.toggleFocus() },
        ]
    }

    private func item(_ title: String, _ trigger: KeyTrigger? = nil, enabled: Bool = true, checked: Bool = false,
                      action: @escaping () -> Void) -> MenuBarItem {
        .command(MenuCommand(title: title, trigger: trigger, isEnabled: enabled, isChecked: checked, action: action))
    }
}
