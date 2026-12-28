import AppKit
import GhosttyKit
import MuxifyCore
import Observation

/// One process/Config, with independent workspaces and owned connections for
/// each native App Window. Closing a window cleans only that workspace.
@MainActor @Observable
final class AppWindows {
    let configStore: ConfigStore
    /// Where the App Windows and their stores remember view state across launches. The app passes `.standard`;
    /// a test, a suite of its own.
    @ObservationIgnored private let defaults: UserDefaults
    /// The visit times of every App Window, in the state database. A test passes one in a state folder of its own.
    @ObservationIgnored private let visitStore: VisitStore
    /// What the Git Views of each Environment last read, shared by every App Window's (ADR 0122).
    @ObservationIgnored private let gitReads = GitReadCaches()
    /// Makes the links of the App Window with this id: each has links of its own.
    @ObservationIgnored private let makeLinks: @MainActor (UUID) -> AppWindowLinks
    /// Where the Terminals of every App Window come from.
    @ObservationIgnored private let terminals: Terminals
    @ObservationIgnored private let initialEnvironmentName: String?
    /// The Environment menu's show switches, which every App Window shares and this Mac keeps (ADR 0144).
    @ObservationIgnored private var shown: ShownEnvironmentNames
    private(set) var focusedID: UUID?
    /// Opens the App Window of a request in a window controller of its own. A test replaces it to see what would open.
    @ObservationIgnored lazy var openWindow: (AppWindowRequest) -> Void = { [weak self] in self?.makeWindow(for: $0) }
    /// The Settings window's draft, kept while the window is closed (ADR 0074).
    @ObservationIgnored let settings: SettingsModel
    @ObservationIgnored private lazy var settingsWindow = SettingsWindowController(model: settings) { [weak self] in self?.showPermissions() }
    /// The grants macOS checks for the Session Helper (ADR 0115). The model opens the window by itself when one needs attention.
    @ObservationIgnored let permissions: PermissionsModel
    @ObservationIgnored private lazy var permissionsWindow = PermissionsWindowController(model: permissions)
    @ObservationIgnored private var catalog = AppWindowCatalog()
    @ObservationIgnored private var stores: [UUID: WorkspaceStore] = [:]
    @ObservationIgnored private var controllers: [UUID: AppWindowController] = [:]
    @ObservationIgnored private var nativeWindows: [UUID: NSWindow] = [:]
    @ObservationIgnored private var observers: [UUID: [NSObjectProtocol]] = [:]
    @ObservationIgnored private var isQuitting = false

    var focusedStore: WorkspaceStore? { focusedID.flatMap { stores[$0] } }
    @ObservationIgnored private(set) lazy var browserAgent = BrowserAgentService { [weak self] in self?.localStores ?? [] }

    /// The stores that show the Local Environment, the one that consumes `@muxify_open` first.
    private var localStores: [WorkspaceStore] {
        let first = catalog.window(forEnvironment: nil).flatMap { stores[$0.id] }
        return (first.map { [$0] } ?? []) + stores.values.filter { $0 !== first && $0.activeEnvironment == nil }
    }

    /// A test that hosts App Windows passes `terminals` and `links` that answer fakes.
    init(configStore: ConfigStore, defaults: UserDefaults = .standard, visitStore: VisitStore, terminals: Terminals = .ghostty,
         links: @escaping @MainActor (UUID) -> AppWindowLinks = { _ in .app() }) {
        self.configStore = configStore
        self.defaults = defaults
        self.visitStore = visitStore
        self.terminals = terminals
        makeLinks = links
        settings = SettingsModel(configStore: configStore)
        permissions = PermissionsModel(defaults: defaults)
        let remembered = defaults.string(forKey: "selectedEnvironment")
        let name = configStore.config.remoteEnvironments.first { $0.name == remembered }?.name
        initialEnvironmentName = name
        shown = ShownEnvironmentNames(defaults: defaults, remembered: name)
        permissions.showWindow = { [weak self] in self?.permissionsWindow.showWindow(nil) }
        Diagnostics.moving = { [weak self] in self?.movingState() ?? MovingState() }
    }

    /// What was moving in the focused App Window, for the Diagnostics `minute` record: the window, the Working
    /// marks of its Environment's Agents, the Sidebar mode shown and the Topic cards and Session rows it lists.
    private func movingState() -> MovingState {
        guard let id = focusedID ?? stores.keys.first, let store = stores[id] else { return MovingState() }
        let model = store.board
        let window = nativeWindows[id].map { window in
            AppWindowState(visible: window.isVisible && window.occlusionState.contains(.visible) && !window.isMiniaturized,
                           active: NSApp.isActive && (window.isKeyWindow || window.isMainWindow))
        }
        return MovingState(window: window, workingMarks: model.agentMarks.values.filter { $0 == .working }.count,
                           marksMove: configStore.config.pulse && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                           sidebar: model.mode, topicCards: model.list.filter { $0.cardID != nil }.count, sessionRows: store.sessions.count)
    }

    deinit {
        for tokens in observers.values { tokens.forEach(NotificationCenter.default.removeObserver) }
    }

    /// The App Window that launch opens, on the Environment that was focused last, when AppKit restored none.
    func openFirstWindow() {
        guard catalog.requests.isEmpty else { return }
        openWindow(catalog.openEnvironment(named: initialEnvironmentName))
    }

    /// Starts the checks of the Session Helper's grants, after the first App Window. A verify run checks nothing by
    /// itself: its checks would prompt for the helper's grants, and its window would open over the user's work.
    func startPermissionChecks() {
        #if DEBUG
        if TestDriver.isRunning { return }
        #endif
        permissions.start()
        ExtensionsModel.shared.start()
    }

    private func makeWindow(for request: AppWindowRequest) {
        controller(for: request).showWindow(nil)
    }

    /// The window of an App Window that AppKit restores at launch. AppKit puts it back where it was and shows it.
    func restoreWindow(for request: AppWindowRequest) -> NSWindow? {
        controller(for: request).window
    }

    /// Each App Window request gets one window controller, and with it one store.
    private func controller(for request: AppWindowRequest) -> AppWindowController {
        if let controller = controllers[request.id] { return controller }
        let controller = AppWindowController(request: request, store: store(for: request), windows: self)
        controllers[request.id] = controller
        return controller
    }

    func showSettings() {
        settingsWindow.showWindow(nil)
    }

    func showPermissions() {
        permissionsWindow.showWindow(nil)
        #if DEBUG
        if TestDriver.isRunning { return }
        #endif
        permissions.checkAgain()
    }

    func store(for request: AppWindowRequest) -> WorkspaceStore {
        if let store = stores[request.id] { return store }
        let shownEnvironments = environmentsToShow
        let requested = configStore.config.remoteEnvironments.first { $0.name == request.environmentName }
        // The Location is always on a shown Environment.
        let environment = shownEnvironments.contains(requested) ? requested : shownEnvironments[0]
        let store = WorkspaceStore(configStore: configStore, environment: environment, defaults: defaults, visitStore: visitStore,
                                   gitReads: gitReads, terminals: terminals, links: makeLinks(request.id))
        stores[request.id] = store
        catalog.register(request)
        catalog.updateEnvironment(request.id, name: environment?.name)
        store.showEnvironments(shownEnvironments)
        store.onToggleShown = { [weak self] name in self?.toggleShown(name) }
        store.onNewAppWindow = { [weak self] in self?.newWindow() }
        store.onOpenSettings = { [weak self] in self?.showSettings() }
        store.onOpenPermissions = { [weak self] in self?.showPermissions() }
        // The last App Window to close quits the app.
        store.onCloseAppWindow = { [weak self] in self?.nativeWindows[request.id]?.close() }
        store.shouldConsumeOpenRequests = { [weak self, weak store] in
            guard let self, let store else { return false }
            return self.catalog.window(forEnvironment: store.activeEnvironment?.name)?.id == request.id
        }
        store.serveBrowserAgent = { [weak self] socket in
            self?.browserAgent.serve(tmuxSocket: socket)
        }
        // A Host's Browser commands come through this App Window's own Host Server, so its own Browsers serve them.
        store.serveBrowserRequest = { [weak self, weak store] request in
            guard let self, let store else { return .failure("Muxify is quitting") }
            return await self.browserAgent.handle(request, in: [store])
        }
        store.onBringToFront = { [weak self] in self?.bringToFront(request.id) }
        return store
    }

    /// Reload Config: the local Config, and each Remote Environment's own.
    func reloadConfig() {
        configStore.reload()
        for store in stores.values { store.reloadEnvironmentConfig() }
    }

    /// A new App Window, on Local while Local is shown, else on the first shown Environment.
    func newWindow() {
        guard !isQuitting else { return }
        openWindow(catalog.newLocalWindow())
    }

    /// The shown Environments that the Config has, nil for Local, in the Environment menu's order.
    private var environmentsToShow: [RemoteEnvironment?] {
        shown.environments(in: configStore.config.remoteEnvironments)
    }

    /// Turns the show switch of the Environment `name`, nil for Local, in every App Window, and keeps it for the next
    /// launch. The last shown Environment stays shown.
    func toggleShown(_ name: String?) {
        guard !isQuitting, let next = shown.toggling(name, in: configStore.config.remoteEnvironments) else { return }
        shown = next
        next.save(to: defaults)
        showEnvironments()
    }

    /// Gives every App Window the shown Environments again: after a switch, and after the Config's Remote Environments
    /// changed.
    func showEnvironments() {
        let environments = environmentsToShow
        for store in stores.values { store.showEnvironments(environments) }
    }

    /// Unqualified tmux IDs/session names in macOS URLs belong to Local, not
    /// a remote server with possibly identical IDs. Deliver once per process.
    /// A hidden Local is shown first: the URL acts on it.
    func handle(_ url: URL) {
        guard !isQuitting, url.scheme == "muxify" else { return }
        if url.host == "toggle-browser" { focusedStore?.handle(url); return }
        guard ["select", "open", "topic"].contains(url.host ?? "") else { return }
        if !shown.showsLocal { toggleShown(nil) }
        let request = catalog.openEnvironment(named: nil)
        store(for: request).handle(url)
        if let window = nativeWindows[request.id] {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            focus(request.id)
        } else {
            openWindow(request)
        }
    }

    func register(_ window: NSWindow, for id: UUID) {
        guard !isQuitting else { return }
        if let existing = nativeWindows[id] {
            if existing !== window { Diagnostics.report("refusing duplicate App Window identity \(id)") }
            return
        }
        nativeWindows[id] = window
        window.tabbingMode = .disallowed
        // The verify checks find the traffic lights by these. Accessibility sees each button's cell, not the button.
        for (button, identifier) in [(NSWindow.ButtonType.closeButton, "traffic-light-close"),
                                     (.miniaturizeButton, "traffic-light-minimize"), (.zoomButton, "traffic-light-zoom")] {
            window.standardWindowButton(button)?.cell?.setAccessibilityIdentifier(identifier)
        }
        let center = NotificationCenter.default
        observers[id] = [
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.focus(id)
                    self?.stores[id]?.readActiveTopicOnEntry()
                    self?.stores[id]?.refresh()
                }
            },
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stores[id]?.stopReadingTerminal() }
            },
            center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close(id) }
            },
        ]
        // An app launched in the background gets no key window, and its menus need one to act on.
        if window.isKeyWindow || focusedID == nil { focus(id) }
    }

    func updateEnvironment(for id: UUID) {
        guard let store = stores[id] else { return }
        catalog.updateEnvironment(id, name: store.activeEnvironment?.name)
        nativeWindows[id]?.invalidateRestorableState()
        if focusedID == id { remember(store.activeEnvironment?.name) }
        updateOpenConsumers()
    }

    private func focus(_ id: UUID) {
        guard !isQuitting, let store = stores[id], nativeWindows[id] != nil else { return }
        catalog.focus(id)
        focusedID = id
        // Only the key App Window writes the Colour Reports; it writes them again as it becomes key (ADR 0098).
        for (other, each) in stores where other != id { each.setWritesColourReports(false) }
        store.setWritesColourReports(true)
        remember(store.activeEnvironment?.name)
        updateOpenConsumers()
    }

    /// Which App Window consumes `@muxify_open` follows focus, and on a Host its Host Server names its own socket in
    /// `@muxify_browser_socket` (ADR 0091), so each store hears at once whether it is the one.
    private func updateOpenConsumers() {
        for store in stores.values { store.updateOpenConsumer() }
    }

    /// Shows the App Window in front, as `open muxify://select` does locally, after a program on its Host asked it
    /// to show something. A verify run never takes focus from the user.
    private func bringToFront(_ id: UUID) {
        guard !isQuitting, let window = nativeWindows[id] else { return }
        #if DEBUG
        if TestDriver.isRunning { return }
        #endif
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        focus(id)
    }

    private func remember(_ name: String?) {
        if let name { defaults.set(name, forKey: "selectedEnvironment") }
        else { defaults.removeObject(forKey: "selectedEnvironment") }
    }

    private func close(_ id: UUID) {
        nativeWindows[id] = nil
        catalog.close(id)
        if focusedID == id { focusedID = nil }
        updateOpenConsumers()
        guard let store = stores[id] else { return }
        store.shutdown { [weak self] in
            guard let self else { return }
            self.stores[id] = nil
            self.controllers[id] = nil
            self.observers.removeValue(forKey: id)?.forEach(NotificationCenter.default.removeObserver)
        }
    }

    func shutdown(completion: @escaping () -> Void) {
        isQuitting = true
        let pending = DispatchGroup()
        // Closed windows stay in stores until their asynchronous cleanup has
        // finished, so quit also waits for retirement already in flight.
        for store in stores.values {
            pending.enter()
            store.shutdown { pending.leave() }
        }
        pending.notify(queue: .main) { [weak self] in
            self?.browserAgent.stop()
            completion()
        }
    }
}

extension AppWindows: @preconcurrency GhosttyRuntimeDelegate {
    func ghosttyOpenURL(_ url: URL) { focusedStore?.ghosttyOpenURL(url) }
    func ghosttyNewTab() { focusedStore?.ghosttyNewTab() }
    func ghosttyNewWindow() { newWindow() }
    func ghosttyNewSplit(_ direction: ghostty_action_split_direction_e) { focusedStore?.ghosttyNewSplit(direction) }
    func ghosttyGotoSplit(_ direction: ghostty_action_goto_split_e) { focusedStore?.ghosttyGotoSplit(direction) }
    func ghosttyToggleSplitZoom() { focusedStore?.ghosttyToggleSplitZoom() }
    func ghosttyStartSearch() { focusedStore?.ghosttyStartSearch() }
    func ghosttyEqualizeSplits() { focusedStore?.ghosttyEqualizeSplits() }
    func ghosttyGotoTab(_ tab: Int32) { focusedStore?.ghosttyGotoTab(tab) }
    func ghosttySurfaceClosed(_ view: TerminalSurfaceView) { view.delegate?.ghosttySurfaceClosed(view) }
    func ghosttyThemeChanged(_ theme: TerminalTheme) { stores.values.forEach { $0.ghosttyThemeChanged(theme) } }
    func ghosttyReloadConfig() { reloadConfig() }
}
