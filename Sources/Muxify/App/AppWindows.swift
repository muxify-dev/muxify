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
    /// The show switches that this Mac kept at launch. An App Window whose restore state has none takes these, whatever
    /// App Window took focus before it (ADR 0158).
    @ObservationIgnored private let shownAtLaunch: ShownEnvironmentNames
    /// The show switches that this Mac keeps: those of the App Window that was focused last.
    @ObservationIgnored private var keptShown: ShownEnvironmentNames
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
    /// This Mac's host name, which a `muxify://select` URL can name as its `host`. A test names another.
    @ObservationIgnored var machineName = Tmux.hostName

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
        shownAtLaunch = ShownEnvironmentNames(defaults: defaults, remembered: name)
        keptShown = shownAtLaunch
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

    /// The App Window that launch opens when AppKit restored none: with the switches that this Mac keeps, on the
    /// Environment that was focused last while it is shown, else on the first shown one.
    func openFirstWindow() {
        guard catalog.requests.isEmpty else { return }
        openWindow(newRequest(showing: shownAtLaunch, on: initialEnvironmentName))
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
        // Restore state from before each App Window had its own switches has none.
        let shown = request.shown ?? shownAtLaunch
        let environment = location(on: request.environmentName, showing: shown)
        let store = WorkspaceStore(configStore: configStore, environment: environment, defaults: defaults, visitStore: visitStore,
                                   gitReads: gitReads, terminals: terminals, links: makeLinks(request.id))
        stores[request.id] = store
        catalog.register(request)
        catalog.updateEnvironment(request.id, name: environment?.name)
        catalog.updateShown(request.id, shown)
        store.showEnvironments(environments(of: shown))
        store.onToggleShown = { [weak self] name in self?.toggleShown(name, in: request.id) }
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

    /// A new App Window with a copy of the focused one's switches, on Local while they show Local, else on their first
    /// shown Environment.
    func newWindow() {
        guard !isQuitting else { return }
        openWindow(newRequest(showing: shownToCopy, on: nil))
    }

    /// The switches that a new App Window starts with: the focused one's, else those that this Mac keeps.
    private var shownToCopy: ShownEnvironmentNames { focusedID.flatMap(shownNames) ?? keptShown }

    /// The show switches of the App Window `id`; nil after it closed.
    func shownNames(in id: UUID) -> ShownEnvironmentNames? { catalog.request(id)?.shown }

    private func newRequest(showing shown: ShownEnvironmentNames, on name: String?) -> AppWindowRequest {
        let request = AppWindowRequest(environmentName: location(on: name, showing: shown)?.name, shown: shown)
        catalog.register(request)
        return request
    }

    /// The Environment that an App Window with the switches `shown` opens on: the one called `name`, nil for Local, while
    /// it is shown, else the first shown one. The Location is always on a shown Environment.
    private func location(on name: String?, showing shown: ShownEnvironmentNames) -> RemoteEnvironment? {
        let environments = environments(of: shown)
        return environments[environments.firstIndex { $0?.name == name } ?? 0]
    }

    /// The Environments of `shown` that the Config has, nil for Local, in the Environment menu's order.
    private func environments(of shown: ShownEnvironmentNames) -> [RemoteEnvironment?] {
        shown.environments(in: configStore.config.remoteEnvironments)
    }

    /// Turns the show switch of the Environment `name`, nil for Local, in the App Window `id` only. Its last shown
    /// Environment stays shown.
    private func toggleShown(_ name: String?, in id: UUID) {
        guard !isQuitting, let next = shownNames(in: id)?.toggling(name, in: configStore.config.remoteEnvironments) else { return }
        catalog.updateShown(id, next)
        stores[id]?.showEnvironments(environments(of: next))
        // The window's view calls this only when the Active Environment moves.
        updateEnvironment(for: id)
    }

    /// Gives every App Window its own shown Environments again, after the Config's Remote Environments changed.
    func showEnvironments() {
        for (id, store) in stores {
            if let shown = shownNames(in: id) { store.showEnvironments(environments(of: shown)) }
        }
    }

    /// Unqualified tmux IDs/session names in macOS URLs belong to Local, not
    /// a remote server with possibly identical IDs. Deliver once per process.
    /// A `select` URL with a `host` belongs to the Environment on that machine.
    /// A store acts in its Location's Environment, so the URL goes to an App Window whose Location is on that Environment,
    /// else to a new one there. It turns no switch: the new one has the focused one's switches while they show the
    /// Environment, else only that Environment.
    func handle(_ url: URL) {
        guard !isQuitting, url.scheme == "muxify" else { return }
        if url.host == "toggle-browser" { focusedStore?.handle(url); return }
        guard ["select", "open", "topic"].contains(url.host ?? "") else { return }
        var name: String?
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if url.host == "select", let item = items.first(where: { $0.name == "host" }) {
            let machine = item.value ?? ""
            // Nil is Local, which comes first: a name of this Mac never goes to a Remote Environment.
            let environments: [RemoteEnvironment?] = [nil] + configStore.config.remoteEnvironments
            guard let environment = environments.first(where: { $0?.isOn(machine: machine) ?? isThisMac(machine) }) else {
                return showNoEnvironment(on: machine)
            }
            name = environment?.name
        }
        let only = ShownEnvironmentNames(showsLocal: name == nil, remotes: name.map { [$0] } ?? [])
        let showsIt = name.map(shownToCopy.remotes.contains) ?? shownToCopy.showsLocal
        let request = catalog.window(forEnvironment: name) ?? newRequest(showing: showsIt ? shownToCopy : only, on: name)
        store(for: request).handle(url)
        if let window = nativeWindows[request.id] {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            focus(request.id)
        } else {
            openWindow(request)
        }
    }

    private func isThisMac(_ machine: String) -> Bool {
        machine.caseInsensitiveCompare("local") == .orderedSame || RemoteEnvironment.isName(machine, ofMachineAt: machineName)
    }

    private func showNoEnvironment(on machine: String) {
        let names = (["Local"] + configStore.config.remoteEnvironments.map(\.name)).joined(separator: ", ")
        ModalAlert.show(ModalAlert.Request(
            title: "No Environment is on “\(machine)”",
            text: "Muxify did not follow the link. Its host must be the name of an Environment or the first part of its SSH host. "
                + "The Config has these Environments: \(names)."))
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

    /// Keeps what the App Window `id` shows now, after its Active Environment or its switches changed.
    func updateEnvironment(for id: UUID) {
        guard let store = stores[id] else { return }
        catalog.updateEnvironment(id, name: store.activeEnvironment?.name)
        nativeWindows[id]?.invalidateRestorableState()
        if focusedID == id { remember(store, id) }
        updateOpenConsumers()
    }

    private func focus(_ id: UUID) {
        guard !isQuitting, let store = stores[id], nativeWindows[id] != nil else { return }
        catalog.focus(id)
        focusedID = id
        // Only the key App Window writes the Colour Reports; it writes them again as it becomes key (ADR 0098).
        for (other, each) in stores where other != id { each.setWritesColourReports(false) }
        store.setWritesColourReports(true)
        remember(store, id)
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

    /// Keeps the Active Environment and the switches of the focused App Window for the next launch.
    private func remember(_ store: WorkspaceStore, _ id: UUID) {
        if let name = store.activeEnvironment?.name { defaults.set(name, forKey: "selectedEnvironment") }
        else { defaults.removeObject(forKey: "selectedEnvironment") }
        guard let shown = shownNames(in: id) else { return }
        keptShown = shown
        shown.save(to: defaults)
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
