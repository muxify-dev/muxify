import AppKit
import SwiftUI
import MuxifyCore

// MARK: - State

@MainActor @Observable
final class CommandPalette {
    enum Presentation {
        case search(CommandPaletteConfig)
        case flow(PaletteFlow)
    }
    struct PreviousStep {
        let presentation: Presentation
        let query: String
        let selectedID: String?
        let selection: Set<PaletteSource>
    }
    private(set) var presentation: Presentation?
    var history: [PreviousStep] = []
    var invocation = UUID()
    /// Add a Session's New Worktree option. Each step starts with it off, so one SessionPath's choice never carries to the next.
    var newWorktree = false
    var target = PaletteTarget()
    /// Why the last placing request of this step failed.
    var placingFailure: String?
    /// The last ⌥1–⌥9 that picked no machine: the row it was pressed on, and why.
    struct LockedPress {
        let row: String
        let reason: String
    }
    var lockedPress: LockedPress?
    /// Why the last ⌥1–⌥9 picked no machine, until the next key, move or press. It is only of the row that was highlighted.
    var lockNote: String? {
        guard let lockedPress, selected(in: results)?.id == lockedPress.row else { return nil }
        return lockedPress.reason
    }
    /// The step that waits for its placing request on another machine. A second ↩ in it does nothing.
    var placingInvocation: UUID?
    var isPlacing: Bool { placingInvocation == invocation }
    var current: CommandPaletteConfig? {
        if case .search(let config) = presentation { return config }
        return nil
    }
    var flow: PaletteFlow? {
        if case .flow(let flow) = presentation { return flow }
        return nil
    }
    var moving: TmuxWindow? {
        if case .move(let draft) = flow { return draft.window }
        return nil
    }
    /// One line. A paste can bring line breaks, which the field editor lays out as more lines than the
    /// one-line field shows, so the text and the caret look cut off. Each becomes a space on the next turn
    /// of the main queue: the TextField takes a value written back only outside the change it reports.
    var query = "" {
        didSet {
            if query.contains(where: \.isNewline) {
                let pasted = query, line = String(query.map { $0.isNewline ? " " : $0 })
                DispatchQueue.main.async { [weak self] in if self?.query == pasted { self?.query = line } }
            }
            if query != oldValue {
                selectedID = nil
                queryRevision += 1
                forgetFailureOfRow()
                forgetLockNote()
            }
        }
    }
    private(set) var queryRevision = 0
    /// nil selects the first result.
    var selectedID: String? {
        didSet {
            if selectedID != oldValue {
                selectedFolder = flow == nil && selectedID != nil ? results.rows.first { $0.id == selectedID }?.folderName : nil
                forgetFailureOfRow()
                forgetLockNote()
            }
        }
    }
    /// The name of the selected folder row. A folder has one row, whose machine and so its id can change when a machine
    /// has read its folders; the highlight then stays on the folder.
    private var selectedFolder: String?
    func forgetLockNote() {
        if lockedPress != nil { lockedPress = nil }
    }
    /// In a list, a failure is of the row that ↩ took, so it goes when another row is selected.
    private func forgetFailureOfRow() {
        if flow == nil, placingFailure != nil { placingFailure = nil }
    }
    /// The Source buttons that are on: the palette's `sources` when it opens.
    var selection: Set<PaletteSource> = [] {
        didSet {
            if selection != oldValue {
                selectedID = nil
                forgetLockNote()
            }
        }
    }
    var showsActions = false
    var actionIndex = 0
    weak var store: WorkspaceStore?
    @ObservationIgnored private var previousResponder: NSResponder?
    #if DEBUG
    @ObservationIgnored private var demoObserver: NSObjectProtocol?
    #endif

    /// The clock of the results' expiry and of the Forget Settled step's ages.
    @ObservationIgnored let scheduler: any Scheduler

    init(scheduler: any Scheduler = SystemScheduler.shared) {
        self.scheduler = scheduler
        #if DEBUG
        observeDemoRequests()
        #endif
    }

    var isOpen: Bool { presentation != nil }

    var placeholder: String {
        if let flow { return flow.placeholder }
        return current?.placeholder ?? ""
    }

    var theme: PaletteTheme { PaletteTheme(store?.theme) }

    /// One button per Source this App Window has; ⌘1… switch them on and off.
    var sourceButtons: [PaletteSource] {
        guard let current else { return [] }
        return current.allSources.filter { $0 != .topics || catalog?.offersTopics == true }
    }

    /// The palette's own Sources that this App Window has, else every Source button.
    private var openingSelection: Set<PaletteSource> {
        let own = Set(current?.sources ?? []).intersection(sourceButtons)
        return own.isEmpty ? Set(sourceButtons) : own
    }

    /// The last Source button that is on stays on.
    func toggleSource(_ source: PaletteSource) {
        if !selection.contains(source) {
            selection.insert(source)
        } else if selection.count > 1 {
            selection.remove(source)
        }
    }

    // MARK: Results

    var catalog: PaletteCatalog? {
        guard let store else { return nil }
        let machines = machines
        return PaletteCatalog(machine: PaletteMachine(store), shown: machines, target: target.machine(in: machines).environment.name,
                              selectedWindowID: store.selectedWindowID,
                              board: store.link.features.contains(.topics) ? store.board : nil,
                              lastWindowByGroup: store.topicSelection.lastWindowByGroup, now: scheduler.now, commands: commands,
                              commandShortcuts: Dictionary(uniqueKeysWithValues: commands.compactMap { command in
                                  shortcut(for: command).map { (command, $0) }
                              }), commandSummaries: Dictionary(uniqueKeysWithValues: [PaletteCommand.markRead, .markUnread].compactMap { command in
                                  store.currentReadSummary.map { (command, $0) }
                              }), commandRuns: store.commandRuns, agentMarks: store.board.agentMarks)
    }

    @ObservationIgnored private lazy var resultsCache = ObservedCache(expiry: { $0.expiresAt }, scheduler: scheduler) { [unowned self] in
        let (list, goTo) = buildResults()
        return (list: list, goTo: goTo, expiresAt: scheduler.now.addingTimeInterval(1))
    }

    var results: PickList<PaletteItem> { resultsCache.value.list }

    /// The machines that `results` joins; nil in a step.
    var resultsGoTo: GoToMachines? { resultsCache.value.goTo }

    private func buildResults() -> (list: PickList<PaletteItem>, goTo: GoToMachines?) {
        if let flow { return (flowResults(flow), nil) }
        guard let catalog else { return (.empty, nil) }
        let goTo = catalog.goTo
        return (catalog.list(sourceButtons.filter(selection.contains), query: query, rules: current?.rules ?? .standard,
                             order: current?.order ?? .grouped, goTo: goTo), goTo)
    }

    func selected(in list: PickList<PaletteItem>) -> PickRow<PaletteItem>? {
        list.rows.first { $0.id == selectedID }
            ?? selectedFolder.flatMap { folder in list.rows.first { $0.folderName == folder } } ?? list.rows.first { $0.pick.payload != nil }
    }

    /// The actions menu's entries; Jump To is the first. A blocked row has none.
    func actions(for row: PickRow<PaletteItem>) -> [PaletteAction] {
        guard let item = row.pick.payload else { return [] }
        if flow != nil || row.kind == .command { return [.jumpTo] }
        // Every other action would need a second path to its machine. ↩ goes there, where the row has all of them.
        if let machine = item.machine {
            return [.jumpTo] + (machines.first { $0.environment.name == machine }.map { store?.canTryAgain($0.environment) == true } == true ? [.tryNow] : [])
        }
        var actions: [PaletteAction] = [.jumpTo]
        if store?.canChangeRead(.read, in: item.readTarget) == true { actions.append(.markRead) }
        if store?.canChangeRead(.unread, in: item.readTarget) == true { actions.append(.markUnread) }
        switch item.ref {
        case .topic(let id, _):
            guard let store, store.link.features.contains(.topics), let topic = store.records.first(where: { $0.id == id }) else { return actions }
            if topic.settledAt == nil {
                actions += [.settleTopic, .addSessionToTopic]
                if store.link.features.contains(.topicWindows) { actions.append(.newWindowIn) }
                actions += [.rename, .setTopicNote]
                if topic.note != nil { actions.append(.clearTopicNote) }
                actions.append(topic.isPinned ? .unpinTopic : .pinTopic)
                if store.boardPresence(of: .topic(id)) == false { actions.append(.unbench) }
                if store.canBench(.topic(id)) { actions.append(.bench) }
                actions += benchLineActions(for: .topic(id))
            }
            if topic.settledAt != nil || (!topic.sessions.isEmpty && !store.windows.contains(where: { $0.topicID == id })) {
                actions += [.reopenTopic, .startTopicFresh]
            }
            actions += [.forgetTopic]
        case .session(let session):
            if store?.link.features.contains(.topics) == true {
                actions += [.move]
                if session.windows.first?.topicID != nil { actions += [.removeFromTopic, .removeFromTopicAndKill] }
            }
            if let pinned = store?.pinState(of: .session(session.id)) { actions += [pinned ? .unpinTopic : .pinTopic] }
            if store?.boardPresence(of: .session(session.id)) == false { actions += [.unbench] }
            if store?.canBench(.session(session.id)) == true { actions += [.bench] }
            actions += benchLineActions(for: .session(session.id))
            actions += [.newSession, .rename, .newWindow, .killSession]
        case .window(let window):
            if store?.link.features.contains(.topics) == true { actions += [.move]; if window.topicID != nil { actions += [.removeFromTopic] } }
            actions += [.rename, .newWindow, .killWindow]
        case .agent:
            if store?.link.features.contains(.topics) == true { actions += [.move] }
        case .sessionPath: actions += [.newSession]
        case .boardSession(let id):
            actions += [.startTopicFresh]
            if let pinned = store?.pinState(of: .boardSession(id)) { actions += [pinned ? .unpinTopic : .pinTopic] }
            if store?.canBench(.boardSession(id)) == true { actions += [.bench] }
            actions += benchLineActions(for: .boardSession(id))
        case .choice, .command: break
        }
        if !item.path.isEmpty { actions += [.copyFolder]; if store?.link.isOnThisMac == true { actions += [.revealFolder] } }
        if item.target != nil { actions += [.copyTmuxTarget] }
        if row.paste != nil { actions += [.pasteFolder] }
        return actions
    }

    /// Move Bench Line Above and Below, for the sides where the line is not yet.
    private func benchLineActions(for card: WorkspaceStore.ActionCard) -> [PaletteAction] {
        guard let store else { return [] }
        return [(BenchLineSide.above, PaletteAction.moveBenchLineAbove), (.below, .moveBenchLineBelow)]
            .filter { store.canMoveBenchLine($0.0, of: card) }.map(\.1)
    }

    func title(of action: PaletteAction, for row: PickRow<PaletteItem>) -> String {
        guard let item = row.pick.payload else { return action.rawValue }
        switch action {
        case .jumpTo:
            switch row.kind {
            case _ where moving != nil: return "Move Here"
            case .topic:
                guard case .topic(let id, nil) = item.ref,
                      records(on: item.machine).first(where: { $0.id == id })?.sessions.isEmpty == false else { return "Go to Topic" }
                return "Reopen Topic"
            case .settled: return "Reopen Topic"
            case .session, .topicSession:
                if case .boardSession = item.ref { return "Reopen Session" }
                return "Switch to Session"
            // A SessionPath row's target is the Session ↩ goes to; without one, ↩ starts it.
            case .sessionPath, .worktree: return item.target == nil ? "Open as Session" : "Switch to Session"
            case .muxifyWorktree: return "Remove"
            case .window: return "Open Window"
            case .agent: return "Jump to Agent"
            case .command: return "Run"
            }
        case .markRead: return "Mark Read"
        case .markUnread: return "Mark Unread"
        case .newSession: return "New Session"
        case .copyFolder: return "Copy Path"
        case .copyTmuxTarget: return row.kind == .agent ? "Copy Pane ID" : "Copy tmux Target"
        case .pasteFolder: return "Paste Path"
        case .move: return "Move to…"
        case .addSessionToTopic: return "Add a Session"
        case .newWindowIn: return "New Window in…"
        case .rename: return "Rename"
        case .setTopicNote: return "Set Topic Note"
        case .clearTopicNote: return "Clear Topic Note"
        case .settleTopic: return "Settle"
        case .forgetTopic: return "Forget"
        case .reopenTopic: return "Reopen"
        case .startTopicFresh: return "Start Fresh"
        case .pinTopic: return "Pin"
        case .unpinTopic: return "Unpin"
        case .removeFromTopic: return "Remove from Topic"
        case .removeFromTopicAndKill: return "Remove from Topic and Kill…"
        case .newWindow: return "New Window"
        case .revealFolder: return "Reveal in Finder"
        case .killWindow: return "Kill Window"
        case .killSession: return "Kill Session"
        case .unbench: return "Unbench"
        case .bench: return "Bench"
        case .moveBenchLineAbove: return "Move Bench Line Above"
        case .moveBenchLineBelow: return "Move Bench Line Below"
        case .tryNow: return "Try now"
        default: return action.rawValue
        }
    }

    /// The Topic records of the Active Environment, or of another shown one.
    private func records(on machine: String?) -> [TopicRecord] {
        guard let machine else { return store?.records ?? [] }
        return machines.first { $0.environment.name == machine }?.records ?? []
    }

    /// As menus write it, e.g. `⌘C`.
    func shortcut(for action: PaletteAction) -> String? {
        store?.config.paletteKeybinds.firstTrigger(for: action)?.symbol
    }

    // MARK: Opening and closing

    /// Its own keybinding closes a palette; another palette's switches to
    /// that one and keeps what is typed.
    func toggle(_ palette: CommandPaletteConfig) {
        if current?.name == palette.name {
            close()
            return
        }
        open()
        history = []
        invocation = UUID()
        presentation = .search(palette)
        store?.paletteDidOpen(palette)
        selection = openingSelection
    }

    /// Opens Go to… on the Session Path that holds `worktree`, highlighting its row so ↩ starts a Session there.
    /// It starts nothing itself. A Worktree no Session Path holds opens it searched for by its folder's name.
    func openGoTo(at worktree: Folder) {
        guard let store else { return }
        let palette = store.config.goToPalette
        if current?.name != palette.name { toggle(palette) }
        // The Worktree is the Location's: a folder of the Target with the same name must not take its row.
        target = PaletteTarget(picked: store.environmentName)
        let choice = SessionChoice.containing(worktree, in: store.sessionPaths)
        query = choice?.displayName ?? URL(fileURLWithPath: worktree.path).lastPathComponent
        if let choice { selectedID = "session-path:\(choice.directory.path)" }
    }

    func openMove(_ window: TmuxWindow, scope: MoveDraft.Scope = .session, paneID: String? = nil,
                  includesTab: Bool = false, keepingHistory: Bool = false) {
        begin(.move(MoveDraft(window: window, paneID: paneID ?? window.activePaneID, scope: scope, includesTab: includesTab)),
              keepingHistory: keepingHistory)
    }

    func begin(_ flow: PaletteFlow, text: String = "", keepingHistory: Bool = false) {
        guard store?.changingTopic != true else { return }
        if keepingHistory, let presentation {
            history.append(PreviousStep(presentation: presentation, query: query, selectedID: selectedID, selection: selection))
        } else {
            history = []
        }
        open()
        invocation = UUID()
        presentation = .flow(flow)
        query = text
        selectedID = nil
        newWorktree = false
        placingFailure = nil
        loadFlow()
    }

    func back() {
        guard query.isEmpty else { return }
        if showsActions { showsActions = false; return }
        // At the first step ⌫ does nothing: a typo never closes the palette, only ⎋ does.
        guard !history.isEmpty else { return }
        invocation = UUID()
        let previous = history.removeLast()
        presentation = previous.presentation
        query = previous.query
        selectedID = previous.selectedID
        selection = previous.selection
        showsActions = false
        placingFailure = nil
    }

    func replaceFlow(_ flow: PaletteFlow) {
        presentation = .flow(flow)
        selectedID = nil
    }

    private func open() {
        store?.receiveHintInput(.reset)
        if !isOpen {
            store?.reloadVisits()
            store?.reloadCommandRuns()
            DiagnosticsInput.countUserAction(\.paletteOpens)
            // A field editor serves one field at a time, and the palette's field takes it: the field it edited is
            // what gets Focus back.
            let responder = store?.terminalHost.window?.firstResponder
            let editor = responder as? NSTextView
            previousResponder = editor?.isFieldEditor == true ? editor?.delegate as? NSResponder ?? responder : responder
            query = ""
            selectedID = nil
            target = PaletteTarget()
        }
        showsActions = false
        actionIndex = 0
        forgetLockNote()
    }

    /// Gives Focus back to the view that had it before the palette opened, when the palette's field has it now.
    /// Else the Focus rule (ADR 0065) gives it to the holder that had it last, once the field is gone, unless a
    /// step after the close takes it first.
    func close() {
        guard isOpen else { return }
        presentation = nil
        history = []
        invocation = UUID()
        showsActions = false
        let responder = previousResponder
        previousResponder = nil
        guard let store, let window = store.terminalHost.window,
              (window.firstResponder as? NSTextView)?.isFieldEditor == true else { return }
        DispatchQueue.main.async { [weak store] in
            guard let store, !store.palette.isOpen, let responder else { return }
            window.makeFirstResponder(responder)
        }
    }

    // MARK: Running actions

    func perform(_ action: PaletteAction, on row: PickRow<PaletteItem>) {
        guard let store, let item = row.pick.payload else { return }
        forgetLockNote()
        if case .choice(let choice) = item.ref {
            // A click on a check step's row checks it, as Space does; ↩ is what goes on.
            if case .check(let id) = choice { check(id, highlighting: row.id) }
            else if choice == .accept { acceptSelected() } else { accept(choice) }
            return
        }
        switch action {
        case .jumpTo:
            if case .command(let command) = item.ref {
                run(command)
                return
            }
            if let machine = item.machine { return store.go(to: item.ref, on: machine) }
            // Its request can fail, and the palette then says why, so the store closes it.
            if case .sessionPath(let target) = item.ref { return store.openDirectory(target) }
            close()
            switch item.ref {
            case .topic(let id, let window):
                if let window { store.select(window) } else { store.goToTopic(.topic(id)) }
            case .agent(let agent): store.select(agent)
            case .window(let window): store.select(window)
            case .session(let session):
                if let window = EntryWindow.ofSession(session.windows) { store.select(window) }
            case .boardSession(let id): store.reopenBoardSession(id, .reopen)
            case .sessionPath, .choice: break
            case .command: break
            }
        case .newSession:
            close()
            switch item.ref {
            case .sessionPath(let target): store.newSession(in: target)
            case .session(let session):
                guard let window = EntryWindow.ofSession(session.windows) else { return }
                let topic = store.link.features.contains(.topics) ? store.records.first { $0.id == window.topicID && $0.settledAt == nil } : nil
                store.newSession(in: OpenDirectory(directory: store.folders.folder(window.sessionPath.isEmpty ? window.path : window.sessionPath),
                    name: SessionNaming.base(of: window.sessionName, topic: topic)), topic: topic?.id)
            default: break
            }
        case .tryNow:
            if let machine = machines.first(where: { $0.environment.name == item.machine }) { store.tryAgain(machine.environment) }
        case .copyFolder:
            copy(item.path, title: "Copied Path", shown: Paths.tildify(item.path, home: store.homeDirectory))
        case .copyTmuxTarget:
            guard let target = item.target else { return }
            copy(target, title: row.kind == .agent ? "Copied Pane ID" : "Copied tmux Target", shown: target)
        case .pasteFolder:
            guard let paste = row.paste else { return }
            close()
            // close() gives Focus back on the next turn of the main queue; the text follows it there.
            DispatchQueue.main.async { [weak store] in store?.paste(paste, into: store?.terminalHost.window?.firstResponder) }
        default: performRowAction(action, item: item)
        }
    }

    /// The palette fades out while the Pill springs in at the App Window's bottom.
    private func copy(_ value: String, title: String, shown: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        withAnimation(.easeOut(duration: 0.12)) { close() }
        store?.pills.show(Pill(.confirmation, title: title, value: shown))
    }

    // MARK: Keys

    /// Sees each key in the App Window before the other keybinds while a
    /// palette is open and its search field has focus. ⎋, ⌘1–⌘9 and ⌥1–⌥9 are fixed;
    /// the rest come from `keybindings.command_palette`.
    func handle(_ trigger: KeyTrigger, in event: NSEvent) -> Bool {
        guard isOpen, let store else { return false }
        // Clicked away (into the terminal or a page): typing goes there.
        guard (event.window?.firstResponder as? NSTextView)?.isFieldEditor == true else {
            close()
            return false
        }
        forgetLockNote()
        if trigger == Self.escape { escape(); return true }
        if trigger == KeyTrigger(modifiers: [], key: .special(.backspace)), query.isEmpty {
            back()
            return true
        }
        if handleMachineKey(trigger) { return true }
        if flow != nil, handleFlow(trigger) { return true }
        let list = results
        let item = selected(in: list)
        if trigger == KeyTrigger(modifiers: .command, key: .special(.enter)), case .command(let command)? = item?.pick.payload?.ref,
           command.commandReturnTitle != nil {
            acceptSelected(commandReturn: true)
            return true
        }
        if let action = store.config.paletteKeybinds.action(for: trigger) {
            switch action {
            case .selectNext, .selectPrev:
                let delta = action == .selectNext ? 1 : -1
                if showsActions, let item, case let count = actions(for: item).count, count > 0 {
                    actionIndex = (actionIndex + delta + count) % count
                } else {
                    move(delta, in: list)
                }
                return true
            case .showActions:
                toggleActions(for: item)
                return true
            default:
                // With nothing to act on, ⌘C still copies the search text.
                guard let item else { return false }
                let available = actions(for: item)
                if showsActions, action == .jumpTo, !available.isEmpty {
                    perform(available[min(actionIndex, available.count - 1)], on: item)
                } else if available.contains(action) {
                    perform(action, on: item)
                }
                return true
            }
        }
        if let index = Self.commandDigits.firstIndex(of: trigger), sourceButtons.indices.contains(index) {
            toggleSource(sourceButtons[index])
            return true
        }
        return false
    }

    /// ⎋ hides the actions menu first, and closes the palette only when no menu shows.
    func escape() {
        if showsActions { showsActions = false; return }
        close()
    }

    /// The menu opens only over a row it has actions for; a blocked row has none.
    func toggleActions(for row: PickRow<PaletteItem>?) {
        actionIndex = 0
        guard let row, !actions(for: row).isEmpty else {
            showsActions = false
            return
        }
        showsActions.toggle()
    }

    /// Steps over blocked rows, as the first selection does.
    func move(_ delta: Int, in list: PickList<PaletteItem>) {
        let rows = list.rows.filter { $0.pick.payload != nil }
        guard !rows.isEmpty else { return }
        let current = rows.firstIndex { $0.id == selected(in: list)?.id } ?? 0
        selectedID = rows[(current + delta + rows.count) % rows.count].id
        showsActions = false
    }

    private static let escape = KeyTrigger(modifiers: [], key: .special(.escape))
    private static let commandDigits = (1...9).map { KeyTrigger(modifiers: .command, key: .character(Character("\($0)"))) }

    // MARK: Screenshots

    #if DEBUG
    /// Drives an instance into a state without keystrokes, for screenshots of
    /// a build running in the background: post `dev.muxify.palette` with this
    /// process's pid as the object and a `spec` such as
    /// "palette=Sessions;query=mux;down=2;actions=1;action=1;sources=agents,windows",
    /// or "close=1".
    private func observeDemoRequests() {
        demoObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("dev.muxify.palette"),
            object: String(ProcessInfo.processInfo.processIdentifier), queue: .main
        ) { [weak self] note in
            let spec = note.userInfo?["spec"] as? String ?? ""
            MainActor.assumeIsolated { self?.applyDemo(spec) }
        }
    }

    private func applyDemo(_ spec: String) {
        let fields = Dictionary(spec.split(separator: ";").compactMap { pair -> (String, String)? in
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            return parts.count == 2 ? (parts[0], parts[1]) : parts.first.map { ($0, "") }
        }, uniquingKeysWith: { _, last in last })
        if fields["close"] != nil { close(); return }
        guard let palettes = store?.config.commandPalettes,
              let palette = palettes.first(where: { $0.name == fields["palette"] }) ?? palettes.first else { return }
        if current?.name != palette.name { toggle(palette) }
        if let sources = fields["sources"] {
            selection = Set(sources.split(separator: ",").compactMap { PaletteSource(rawValue: String($0)) })
        }
        query = fields["query"] ?? ""
        for _ in 0..<(Int(fields["down"] ?? "") ?? 0) { move(1, in: results) }
        showsActions = fields["actions"] == "1"
        actionIndex = Int(fields["action"] ?? "") ?? 0
    }
    #endif
}

// MARK: - Theme

/// The Sidebar's colors (Ghostty background shaded toward the foreground)
/// plus the Ghostty theme's ANSI colors. System colors without a theme.
struct PaletteTheme {
    let chrome: Color
    let background: Color
    let foreground: Color
    let separator: Color
    let colorScheme: ColorScheme
    private let ansiColors: [Color]

    init(_ theme: TerminalTheme?) {
        if let theme {
            chrome = Color(nsColor: theme.chrome)
            background = Color(nsColor: theme.background)
            foreground = Color(nsColor: theme.foreground)
            separator = Color(nsColor: theme.separator)
            colorScheme = theme.isDark ? .dark : .light
            ansiColors = theme.ansi.map { Color(nsColor: $0) }
        } else {
            chrome = Color(nsColor: .windowBackgroundColor)
            background = Color(nsColor: .textBackgroundColor)
            foreground = Color(nsColor: .labelColor)
            separator = Color(nsColor: .separatorColor)
            colorScheme = .light
            ansiColors = []
        }
    }

    /// ANSI color `index` (0–15), or a system stand-in.
    func ansi(_ index: Int) -> Color {
        if ansiColors.indices.contains(index) { return ansiColors[index] }
        let fallback: [Color] = [.black, .red, .green, .yellow, .blue, .purple, .cyan, .white]
        return index == 8 ? .gray : fallback[index % 8]
    }

    var red: Color { ansi(1) }
    var green: Color { ansi(2) }
    var yellow: Color { ansi(3) }
    var blue: Color { ansi(4) }
    var magenta: Color { ansi(5) }
    var cyan: Color { ansi(6) }
}
