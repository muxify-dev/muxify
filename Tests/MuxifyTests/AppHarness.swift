import AppKit
import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// One App Window for a test, without the app, Ghostty or a screen: a `WorkspaceStore` on a fake link to a tmux server
/// and Topic records in memory (`FakeTmux`, a `TopicStore` in the test's folder), with a virtual clock. The store runs
/// its requests in a real `EnvironmentService` on them, as on this Mac.
///
/// A test makes the state with the fixtures, acts as the user does with the verbs, each of which calls the store's
/// own method that the view calls, and asserts on what the models and the fakes hold. tmux and the records answer at
/// once; what the store does later, after a read or a request, a test waits for with `until`.
@MainActor
final class AppHarness {
    let tmux = FakeTmux()
    let topics: TopicStore
    let link: FakeEnvironmentLink
    /// The tmux servers and links of the other Environments that a test shows.
    let servers = FakeServers()
    let clock = VirtualScheduler()
    /// The Browser History of this App Window, in the test's folder; on while the Config's `browser.history` is.
    let history: BrowserHistory
    let store: WorkspaceStore
    private(set) var palette: PaletteDriver!
    private(set) var keys: KeyDriver!
    private(set) var menu: MenuDriver!
    /// The Config file, which `writeConfig` changes.
    let configPath: String
    /// The files that the app showed in this Mac's editor.
    private(set) var editedFiles: [String] = []
    /// Every alert the store showed, as its title and text.
    private(set) var alerts: [String] = []

    /// A store on a server with no Session, with the Config `config` and the Topic records `records`. With
    /// `benchLineAfter`, the Bench line is directly after that Topic's card; else it is after every card.
    init(_ test: XCTestCase, config: String = "", topics records: [TopicRecord] = [], benchLineAfter card: String? = nil,
         terminals: Terminals? = nil) throws {
        let state = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-app-\(UUID().uuidString)")
        test.addTeardownBlock { try? FileManager.default.removeItem(at: state) }
        topics = TopicStore(paths: MuxifyPaths(environment: ["XDG_STATE_HOME": state.path], home: "/nonexistent"))
        try topics.write { transaction in
            for record in records { try Self.put(record, in: &transaction) }
            if let card { try transaction.moveBenchLine(after: .topic(card)) } else { transaction.benchLine = Self.lineAfterEveryCard }
        }
        link = .local(tmux: tmux, topics: topics)
        configPath = state.appendingPathComponent("config.yaml").path
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        try config.write(toFile: configPath, atomically: true, encoding: .utf8)
        // A read the store applies asks whether the app is active.
        _ = NSApplication.shared
        link.runsRequests = true
        let tmux = tmux
        let servers = servers
        history = BrowserHistory(paths: MuxifyPaths(environment: ["XDG_STATE_HOME": state.path], home: "/nonexistent"), writeDelay: 0)
        let configStore = ConfigStore(path: configPath)
        store = WorkspaceStore(configStore: configStore, browserHistory: history, defaults: test.isolatedDefaults(),
                               visitStore: test.isolatedVisits(), scheduler: clock,
                               terminals: terminals ?? Terminals(theme: { nil }, failure: { nil }, make: { servers.terminal($0, otherwise: tmux) }),
                               links: AppWindowLinks { [link] environment in environment.flatMap { servers.links[$0.name] } ?? servers.local ?? link })
        configStore.showInEditor = { [unowned self] url in editedFiles.append(url.path) }
        store.start()
        // `start()` turns on the key monitor, which reads when the user last pressed a key on this Mac. A test sees only
        // the keys it sends, so typing during a run does not spoil a double tap.
        store.systemKeyDownAge = { nil }
        // ConfigStore turns the app's one Browser History on and off; this one follows the Config the same way.
        history.setEnabled(store.config.browser.history)
        store.showAlert = { [unowned self] title, text in alerts.append(title + ": " + text) }
        palette = PaletteDriver(app: self)
        keys = KeyDriver(app: self)
        menu = MenuDriver(app: self)
    }

    // MARK: Fixtures

    /// A Bench line below every card that a test makes, as the e2e records put it.
    static let lineAfterEveryCard = BenchLinePlace(order: 1e9, sortKey: SortKey("zzzzzzzzzzzzzzzzzzzz"))

    /// A Topic record as `muxify topic new` writes it: its id is its title and its slug.
    static func topic(_ id: String, order: Double? = nil, pinned: Bool = false, note: String? = nil,
                      settledAt: String? = nil) -> TopicRecord {
        var record = TopicRecord(id: id, title: id, slug: id)
        record.order = order
        record.isPinned = pinned
        record.note = note
        record.settledAt = settledAt
        return record
    }

    /// A Session made from outside the app, in `topic` when it names one, with `panes` Panes in its one Window;
    /// returns that Window's id.
    @discardableResult
    func session(_ name: String, topic: String? = nil, panes: Int = 1) throws -> String {
        let session = tmux.newSession(name)
        if let topic { try tmux.setOption(session, "@muxify_topic", topic) }
        let window = try XCTUnwrap(tmux.windows.first { $0.sessionID == session }).id
        for _ in 1..<max(panes, 1) { try tmux.splitWindow(window) }
        return window
    }

    /// Writes a Topic record from outside the app, as `muxify topic new` does, and the link tells the store.
    func addTopic(_ record: TopicRecord) throws {
        try topics.write { try Self.put(record, in: &$0) }
        link.reloadTopics()
    }

    /// Another Environment for the one Board (ADR 0141): Topic records and a tmux server of its own, and a link to them
    /// that the App Window's Terminal attaches through when it goes there (ADR 0142). With `onThisMac`, the link is made
    /// as the local link is; else as the link of a Host whose Host Server serves and tells of each change.
    func environment(_ environment: RemoteEnvironment, topics records: [TopicRecord], onThisMac: Bool = true) throws -> OtherEnvironment {
        let state = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-app-\(UUID().uuidString)")
        let topics = TopicStore(paths: MuxifyPaths(environment: ["XDG_STATE_HOME": state.path], home: "/nonexistent"))
        try topics.write { transaction in
            for record in records { try Self.put(record, in: &transaction) }
            transaction.benchLine = Self.lineAfterEveryCard
        }
        let tmux = FakeTmux()
        let link: FakeEnvironmentLink
        if onThisMac {
            link = .local(tmux: tmux, topics: topics)
        } else {
            link = .host(tmux: tmux, topics: topics)
            link.serve()
            link.startListening()
        }
        link.runsRequests = true
        link.server = environment.name
        servers.tmux[environment.name] = tmux
        servers.links[environment.name] = link
        return OtherEnvironment(link: link, tmux: tmux, topics: topics)
    }

    /// Shows `environment`, nil for Local, beside the shown ones through `link`, as its show switch in the Environment
    /// menu does (ADR 0144).
    func show(_ environment: RemoteEnvironment?, link: FakeEnvironmentLink) {
        if let environment { servers.links[environment.name] = link } else { servers.local = link }
        store.showEnvironments(shownEnvironments + [environment])
    }

    /// Hides `environment`, nil for Local, as its show switch does. The last shown one stays shown.
    func hide(_ environment: RemoteEnvironment?) {
        store.showEnvironments(shownEnvironments.filter { $0 != environment })
    }

    private var shownEnvironments: [RemoteEnvironment?] { store.environmentsToShow ?? [store.activeEnvironment] }

    /// A new Topic goes directly above the Bench line; a record with an order keeps it, with the key of that number.
    private static func put(_ record: TopicRecord, in transaction: inout TopicTransaction) throws {
        try transaction.create(record)
        if let order = record.order { try transaction.update(record.id) { $0.order = order; $0.sortKey = SortKey(legacyOrder: order) } }
    }

    /// A Topic with a live Session of the same name that the App Window shows.
    func showTopic(_ id: String, order: Double? = nil, note: String? = nil) async throws {
        try addTopic(Self.topic(id, order: order, note: note))
        try await show(session(id, topic: id))
    }

    /// Waits until the store has read every Topic record, as it does after launch.
    func recordsRead(file: StaticString = #filePath, line: UInt = #line) async throws {
        let ids = Set(try topics.read().records.map(\.id))
        await until("the store did not read the Topic records", file: file, line: line) { Set(self.store.records.map(\.id)) == ids }
    }

    /// The user saves `yaml` as the Config and chooses Reload Config.
    func writeConfig(_ yaml: String) throws {
        try yaml.write(toFile: configPath, atomically: true, encoding: .utf8)
        store.reloadConfig()
    }

    // MARK: The Terminal

    /// The App Window shows `window`, as a press on its Sidebar row does. With no Terminal yet, the store attaches one
    /// there. The store attaches one at launch, as the app does, to the Window of the latest Session; a press on the
    /// Window that the Terminal shows already moves nothing.
    func show(_ window: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        await until("the store never read the Window \(window)", file: file, line: line) { self.storeWindow(window) != nil }
        if terminalWindow != window || store.selectedWindowID != window {
            store.select(try XCTUnwrap(storeWindow(window), file: file, line: line))
        }
        await until("the App Window does not show \(window)", file: file, line: line) {
            self.store.selectedWindowID == window && self.terminalWindow == window
        }
    }

    /// The Window that the Terminal's Client shows in tmux.
    var terminalWindow: String? {
        guard let tty = store.terminal?.ttyName else { return nil }
        return tmux.clients.first { $0.tty == tty }?.windowID
    }

    private func storeWindow(_ id: String) -> TmuxWindow? { store.windows.first { $0.id == id } }

    // MARK: What the user sees

    /// The Session of the Window `window`.
    func sessionOf(_ window: String) -> String? {
        tmux.windows.first { $0.id == window }?.sessionID
    }

    /// The Topic or No Topic Session whose Empty Topic page shows in the Terminal's place, nil while a Window shows.
    var emptyTopicPage: TopicGroupID? {
        if case .emptyTopic(let group) = store.location { return group }
        return nil
    }

    /// The Pane rows that the card of the Topic `id` lists, by Pane id.
    func paneRows(ofTopic id: String) -> [String] {
        let sessions = store.board.rows.first { $0.id == .topic(id) }?.sessions ?? []
        return sessions.flatMap { session -> [String] in
            guard case .live(let children) = session.contents else { return [] }
            return children.items.compactMap { if case .pane(let row) = $0 { row.pane.id } else { nil } }
        }
    }

    /// The Hint that the target shows, as the Hint views draw it: the held keys' symbols while the modifier keys are
    /// held, else the key at rest, else nil.
    func hint(_ target: QuickSwitchTarget) -> String? {
        let hints = store.hintPresentation
        let held = hints[target]
        return held.isEmpty ? hints.restKey(for: target) : held.map(\.symbol).joined(separator: " ")
    }

    /// The record of the Topic `id` as the state database holds it now.
    func record(_ id: String) throws -> TopicRecord? {
        try topics.read().records.first { $0.id == id }
    }

    /// The Sidebar's Board as it lists it: each card by its Topic's id or as `board session <name>`, the Bench line, the
    /// opened No Topic Session as `no topic session <session id>`, a card of another shown Environment as `<title> on
    /// <Environment>`. A Benched card shows only while it is the Location's.
    var board: [String] {
        store.board.list.map { item in
            switch item {
            case .card(let row):
                if case .topic(let id) = row.id { return id }
                return "board session " + row.title
            case .benchLine: return "bench line"
            case .noTopicSession(let session): return "no topic session " + session.id.session
            case .environmentCard(let card): return card.title + " on " + card.environment.name
            }
        }
    }

    /// Waits until `condition` holds: the store acts on a read of tmux or on a request's answer in a later job of the
    /// main queue.
    func until(_ message: @autoclosure () -> String, file: StaticString = #filePath, line: UInt = #line,
               _ condition: () throws -> Bool) async rethrows {
        try await eventually(message(), file: file, line: line, until: condition)
    }

    /// No Environment request went out, and none is starting. The store marks a request at once but sends it in a later
    /// job, so `link.requests` alone misses a request that a test did not wait for.
    var sentNothing: Bool { link.requests.isEmpty && !store.changingTopic }

    /// Waits until the store has the answer of its `count`th Environment request, and returns that request.
    @discardableResult
    func sent(_ count: Int, file: StaticString = #filePath, line: UInt = #line) async -> EnvironmentRequest? {
        await until("the store did not finish request \(count): \(link.requests)", file: file, line: line) {
            self.link.requests.count >= count && !self.store.changingTopic
        }
        return link.requests.count >= count ? link.requests[count - 1] : nil
    }
}

/// The user's verbs in a Command Palette (ADR 0014), each the store's own method behind the palette's view: open a
/// palette, type, press a row or one of its actions, accept with ↩ or ⌘↩, go Back with ⌫, cancel with ⎋.
@MainActor
struct PaletteDriver {
    unowned let app: AppHarness
    private var palette: CommandPalette { app.store.palette }

    enum Name: String {
        case commands = "Commands"
        case goTo = "Go to…"
    }

    /// Opens the palette of the Config by its name, as its keybinding does, and types `query`.
    func open(_ name: Name, query: String = "", file: StaticString = #filePath, line: UInt = #line) {
        open(named: name.rawValue, query: query, file: file, line: line)
    }

    func open(named name: String, query: String = "", file: StaticString = #filePath, line: UInt = #line) {
        guard let config = app.store.config.commandPalettes.first(where: { $0.name == name }) else {
            return XCTFail("the Config has no palette \(name)", file: file, line: line)
        }
        if palette.isOpen { palette.close() }
        palette.toggle(config)
        type(query)
    }

    /// Replaces the text of the search field, as typing or a paste does.
    func type(_ text: String) { palette.query = text }

    /// Opens Commands with the Command's title as the query and presses its row, as ↩ on it does.
    func run(_ command: String, file: StaticString = #filePath, line: UInt = #line) {
        open(.commands, query: command, file: file, line: line)
        press("command-" + command, file: file, line: line)
    }

    /// Whether Commands lists the Command `command` for its title. The palette is closed after.
    func offers(_ command: String) -> Bool {
        open(.commands, query: command)
        defer { close() }
        return row("command-" + command) != nil
    }

    var isOpen: Bool { palette.isOpen }
    var query: String { palette.query }
    var breadcrumb: String? { palette.breadcrumb }
    var note: String? { palette.stepNote }
    var rows: [PickRow<PaletteItem>] { palette.results.rows }
    var rowIDs: [String] { rows.map(\.id) }

    func row(_ id: String) -> PickRow<PaletteItem>? { rows.first { $0.id == id } }

    /// The row's text as the list shows it: its title, detail and trailing text.
    func text(of id: String) -> String? {
        row(id).map { [$0.title.text, $0.machine?.text ?? "", $0.detail.text, $0.trailing ?? ""].joined(separator: " ") }
    }

    /// Whether the row of a check step shows checked.
    func isChecked(_ id: String) -> Bool? { row(id).flatMap(palette.rowCheck) }

    /// A press of the row: ↩ on it, or a check in a check step.
    func press(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let row = row(id) else { return XCTFail("no row \(id) in \(rowIDs)", file: file, line: line) }
        palette.perform(.jumpTo, on: row)
    }

    /// One of the row's ⌘K actions, by its title.
    func act(_ title: String, on id: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let row = row(id) else { return XCTFail("no row \(id) in \(rowIDs)", file: file, line: line) }
        guard let action = palette.actions(for: row).first(where: { palette.title(of: $0, for: row) == title }) else {
            return XCTFail("the row \(id) has no action \(title): \(palette.actions(for: row).map { palette.title(of: $0, for: row) })",
                           file: file, line: line)
        }
        palette.perform(action, on: row)
    }

    /// ↩
    func accept() { palette.acceptSelected() }
    /// ⌘↩
    func confirm() { palette.acceptSelected(commandReturn: true) }
    /// ⌫ in the empty field.
    func back() { palette.back() }
    /// ⎋, or the Cancel button.
    func close() { palette.close() }
    /// The space key, before the field takes it.
    func space() { _ = palette.handleFlow(KeyTrigger(modifiers: [], key: .character(" "))) }
    /// Space on the highlighted row of a confirm step.
    func toggleChoice() { palette.toggleSelected() }
}

/// The keyboard as the App Window's key monitor sees it: the modifier keys held and let go, which show and hide the
/// Hints, and a key down that the open palette does not take, which goes to the Git View, the find keys, a palette's
/// keybinding and the Config's keybinds in the order the app sends it (`WorkspaceStore.handleKey`).
@MainActor
final class KeyDriver {
    unowned let app: AppHarness
    /// The modifier keys that the test holds.
    private(set) var held: KeyTrigger.Modifiers = []

    init(app: AppHarness) { self.app = app }

    /// Holds the modifier keys `modifiers` down, alone, as the user does to see the Hints.
    func hold(_ modifiers: KeyTrigger.Modifiers) {
        held = modifiers
        app.store.receiveModifiers(modifiers)
    }

    /// Holds `modifiers` until the hold delay of the Config has gone by on the clock, and waits until the Hints show.
    func holdForHints(_ modifiers: KeyTrigger.Modifiers, file: StaticString = #filePath, line: UInt = #line) async {
        hold(modifiers)
        // The hold's timer starts in a later job of the main queue, so the clock goes on in steps until it fires.
        await app.until("holding the modifier keys showed no Hints", file: file, line: line) {
            app.clock.advance(by: .milliseconds(100))
            return app.store.hintHold.visibleModifiers == modifiers
        }
    }

    /// Lets go of every modifier key.
    func release() { hold([]) }

    /// Presses the keys `keys` and lets them go: its modifiers go down, then the key goes down and up, then the
    /// modifiers go back to what the test holds. `keys` is a symbol as the palette shows it, such as ⌥⌘↑, for a
    /// keybinding of the Config, or a key as the Config spells it, such as `ctrl+2` or `escape`. With `acts`, the
    /// key must take an action.
    @discardableResult
    func press(_ keys: String, acts: Bool = true, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        guard let trigger = (try? KeyTrigger(keys))
                ?? app.store.config.keybinds.triggers.values.joined().first(where: { $0.symbol == keys }) else {
            XCTFail("no keybinding has the keys \(keys)", file: file, line: line)
            return false
        }
        XCTAssertFalse(app.palette.isOpen, "\(keys) goes to the palette's field: use the palette's verbs", file: file, line: line)
        let before = held
        if trigger.modifiers != held { app.store.receiveModifiers(trigger.modifiers) }
        app.store.receiveHintInput(.keyDown(0))
        let took = app.store.handleKey(trigger, in: nil)
        app.store.receiveHintInput(.keyUp(0))
        if trigger.modifiers != before { app.store.receiveModifiers(before) }
        if acts { XCTAssertTrue(took, "\(keys) did nothing", file: file, line: line) }
        return took
    }
}

/// The menu bar, as the focused App Window fills it when a menu opens (`MenuBarItems`): an item's title, shortcut,
/// enabled state and check mark, and choosing it.
@MainActor
struct MenuDriver {
    unowned let app: AppHarness

    private var items: MenuBarItems { MenuBarItems(store: app.store, config: app.store.config) {} }

    /// The Muxify items of the menu `menu`, by title.
    func items(in menu: String) -> [MenuCommand] {
        let list: [MenuBarItem] = switch menu {
        case "File": items.file
        case "View": items.view
        case "Browser": items.browser
        default: []
        }
        return list.compactMap { if case .command(let command) = $0 { command } else { nil } }
    }

    /// The item `title` of the menu `menu`, as the menu shows it now.
    func item(_ menu: String, _ title: String) -> MenuCommand? {
        items(in: menu).first { $0.title == title }
    }

    /// Chooses the item, as a click on it does. A disabled item does nothing, as the menu bar does not let it act.
    @discardableResult
    func choose(_ menu: String, _ title: String, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        guard let item = item(menu, title) else {
            XCTFail("the \(menu) menu has no item \(title): \(items(in: menu).map(\.title))", file: file, line: line)
            return false
        }
        guard item.isEnabled else { return false }
        item.action()
        return true
    }
}

/// The tmux servers and the links of the Environments that a test shows beside the App Window's first, by name.
@MainActor
final class FakeServers {
    var tmux: [String: FakeTmux] = [:]
    var links: [String: FakeEnvironmentLink] = [:]
    /// The link of a Local that a test shows again, in place of the App Window's first.
    var local: FakeEnvironmentLink?

    /// The Terminal of an attach to the server that the command names with `-L`, else to `first`, the App Window's
    /// first server. An attach to a Host marks its Client as the App Window's own, as a Host's bootstrap does.
    func terminal(_ launch: TerminalLaunch, otherwise first: FakeTmux) -> FakeTerminal? {
        let words = launch.command.split(separator: " ").map(String.init)
        guard let at = words.firstIndex(of: "-L"), at + 1 < words.count, let tmux = tmux[words[at + 1]] else {
            return FakeTerminal(launch: launch, tmux: first)
        }
        let terminal = FakeTerminal(launch: launch, tmux: tmux)
        if links[words[at + 1]]?.isOnThisMac == false { tmux.markedClientTTY = terminal?.ttyName }
        return terminal
    }
}

/// Another Environment that a test shows: its link, its tmux server and its Topic records.
struct OtherEnvironment {
    let link: FakeEnvironmentLink
    let tmux: FakeTmux
    let topics: TopicStore
}

/// The Terminal of a store test, in place of Ghostty: a view that attaches a Client of `FakeTmux` to the Window that the
/// attach names, as `tmux attach-session -t <session>:<window>` does in Ghostty's PTY.
@MainActor
final class FakeTerminal: NSView, Terminal {
    private(set) var ttyName: String?
    private(set) var processExited = false
    private(set) var clientEnd: AttachmentEnd?
    /// Set by a test of the Pane controls; a stand-in draws no cells.
    var grid: TerminalGrid?
    var drawsStatusLine: Bool { panes == nil }
    /// What the launch gave a Terminal with native Panes.
    private(set) var panes: (source: any PaneSource, window: WindowID?)?

    init?(launch: TerminalLaunch, tmux: FakeTmux) {
        let words = launch.command.split(separator: " ").map(String.init)
        let target: [String]
        if let panes = launch.panes, let window = tmux.windows.first(where: { $0.id == panes.window?.rawValue }) {
            target = [window.sessionID, window.id]
        } else if let at = words.firstIndex(of: "-t"), at + 1 < words.count {
            target = words[at + 1].split(separator: ":", maxSplits: 1).map(String.init)
        } else if words.contains("-L"), let latest = tmux.windows.last?.sessionID {
            // A Host's attach with no target goes to the latest Session, as its bootstrap does.
            target = [latest]
        } else {
            return nil
        }
        do {
            if target.count == 2 { try tmux.selectWindow(target[1]) }
            ttyName = try tmux.attachTerminal(to: target[0]).tty
        } catch { return nil }
        panes = launch.panes
        super.init(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
    }

    required init?(coder: NSCoder) { nil }

    func takeFocus() { window?.makeFirstResponder(self) }

    /// How often the store asked whether the Client still answers.
    private(set) var checks = 0
    func check() { checks += 1 }

    override var acceptsFirstResponder: Bool { true }

    func close() {
        processExited = true
        ttyName = nil
    }

    /// The Client ends by itself, as tmux's Client does when its server stops; the store hears of it in
    /// `terminalClosed`. With native Panes, `end` is what their source said.
    func exit(_ end: AttachmentEnd? = nil) {
        clientEnd = end
        processExited = true
    }
}
