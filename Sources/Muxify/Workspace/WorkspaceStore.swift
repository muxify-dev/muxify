import AppKit
import GhosttyKit
import Observation
import MuxifyCore

enum SidebarPeek: Equatable {
    case closed, hover, pinned
    /// The held peek stays open while its keeper is satisfied. It takes its keys in both phases.
    case held(PeekKeeper, HeldPhase)

    var isHeld: Bool {
        if case .held = self { return true }
        return false
    }

    /// Whether the peek is on the screen. A held peek that waits is open only for its keys.
    var isShown: Bool {
        switch self {
        case .closed, .held(_, .waiting): false
        case .hover, .pinned, .held(_, .shown): true
        }
    }

    /// A held peek on the screen shows the Board in both Sidebar modes.
    var showsHeldBoard: Bool {
        if case .held(_, .shown) = self { return true }
        return false
    }
}

/// A held peek that a step or card key opened waits `sidebar.peek_hold_delay` before it shows, so a quick step
/// switches with no peek. The double tap shows it at once.
enum HeldPhase: Equatable {
    case waiting(until: TimeInterval)
    case shown
}

/// What keeps a held peek open. The peek closes when the modifiers on the keyboard stop satisfying it.
enum PeekKeeper: Equatable {
    /// The card modifier that the double tap pressed the second time: exactly these modifiers.
    case cardModifier(KeyTrigger.Modifiers)
    /// The modifiers of the step or card key that opened the peek: they, and any more.
    case shortcut(KeyTrigger.Modifiers)

    func keeps(_ modifiers: KeyTrigger.Modifiers) -> Bool {
        switch self {
        case .cardModifier(let held): modifiers == held
        case .shortcut(let held): modifiers.isSuperset(of: held)
        }
    }

    /// The trigger a peek key is matched as. The keeper's modifiers stay down, so a peek key pressed with them is
    /// matched without them: B pressed over ⌘⇧ or over the double tap's ⌃ is B.
    func peekKey(_ trigger: KeyTrigger) -> KeyTrigger {
        let held = switch self {
        case .cardModifier(let held), .shortcut(let held): held
        }
        guard trigger.modifiers.isSuperset(of: held) else { return trigger }
        return KeyTrigger(modifiers: trigger.modifiers.subtracting(held), key: trigger.key)
    }
}

struct SessionGroup: Identifiable, Equatable {
    let id: String
    let name: String
    var windows: [TmuxWindow]
}

/// App state: the tmux Windows in the sidebar, the one libghostty surface
/// running our tmux client, and a Browser per Window.
///
/// The terminal is a single `tmux attach` client attached straight to your
/// Sessions. Clicking a sidebar Window runs `switch-client -c <our tty> -t
/// <window>`, so tmux renders it with all its Panes, and anything you do
/// inside tmux (prefix+n, choose-tree, …) is reflected back into the sidebar.
@MainActor @Observable
final class WorkspaceStore {
    private(set) var attachmentStatus: String?
    @ObservationIgnored private var attachmentStatusID = UUID()
    @ObservationIgnored private var readVisits = AgentReadVisits()
    @ObservationIgnored private var readWindowID: String?
    @ObservationIgnored private var readGeneration = 0 { didSet { lastWrite = .now } }
    /// When the store last wrote to the server or changed what a read must show: a read of the link's that started
    /// before it may not show the write, so the store reads again itself.
    @ObservationIgnored private var lastWrite = ContinuousClock.now
    private var pendingReads = 0
    private var readSnapshotPending = false
    private var pendingReadNavigations: Set<UUID> = []

    /// When each Topic, Session and SessionPath of this App Window's Environment was last looked at; the lists rank
    /// by it. The state database keeps it, and for this Mac the Host CLI writes there too.
    private(set) var visits: VisitLog
    @ObservationIgnored private let visitStore: VisitStore
    /// Saves the visits and the Command runs in order, off the main thread: a write can wait for another process's transaction.
    @ObservationIgnored private let visitWrites = DispatchQueue(label: "muxify.visits", qos: .utility)
    /// When each Command last ran, read again each time the palette opens.
    private(set) var commandRuns: [PaletteCommand: Date] = [:]
    @ObservationIgnored private let commandRunStore: CommandRunStore
    /// The SessionPaths on this App Window's Environment, as `refreshSessionPaths` found them last.
    private(set) var sessionPaths: [SessionPath] = []
    /// The folders where a new folder becomes a SessionPath, from the same look. Empty from a server that does not print them.
    private(set) var sessionPathParents: [SessionPathParent] = []
    private(set) var sessionPathWarnings: [String] = []
    var sessionPathWarningsDismissed = false
    /// Resolves a path on this App Window's Environment: with `realpath` on this Mac, else through the SessionPaths found there.
    var folders: FolderResolver { link.isOnThisMac ? .local : .remote(sessionPaths) }
    var topicConfig: Config.Topics { configStore.config.topics }

    /// Looks for the Config's SessionPaths again, on the Environment's machine and off the main thread. A sheet
    /// or palette opens at once, and a folder made since the last look joins it a moment later. Until the first
    /// look finishes, the output of the last saved look shows. Topics read
    /// the Local SessionPaths from the Config, so a Local App Window hands them over.
    /// `then` runs after the look on the Environment's machine has finished, whatever it found.
    func refreshSessionPaths(then done: (() -> Void)? = nil) {
        let config = self.config
        let found = { [weak self] (sessionPaths: [SessionPath], parents: [SessionPathParent]) in
            guard let self, self.config.sessionRoots == config.sessionRoots, self.config.sessionAliases == config.sessionAliases else { return }
            if self.sessionPaths != sessionPaths { self.sessionPaths = sessionPaths }
            if self.sessionPathParents != parents { self.sessionPathParents = parents }
            let warnings = SessionPathDiscovery.warnings(in: sessionPaths)
            if self.sessionPathWarnings != warnings {
                self.sessionPathWarnings = warnings
                self.sessionPathWarningsDismissed = false
            }
            if self.link.isOnThisMac { self.configStore.updateSessionPaths(sessionPaths, foundFor: config) }
        }
        let roots = config.sessionRoots, aliases = config.sessionAliases
        guard !roots.isEmpty else { found([], []); done?(); return }
        let arguments = SessionPathDiscovery.arguments(for: roots)
        let cache = SessionPathCache(file: MuxifyPaths().sessionPathCache(remote: activeEnvironment?.name))
        if sessionPaths.isEmpty, let output = cache.output(for: arguments) {
            found(SessionPathDiscovery.sessionPaths(in: output, roots: roots, aliases: aliases),
                  SessionPathDiscovery.parents(in: output, roots: roots))
        }
        // A closed remote master cannot run the look; the last saved one shows.
        guard link.isOnThisMac || (isLinked && terminal != nil) else { done?(); return }
        // A look over thousands of folders takes seconds of every core, and each palette asks for one. So the asks that
        // come during a look share one look after it, which also finds a folder made since the first one started. A
        // caller that waits for the end does not share.
        let look = SessionPathLook(roots: roots, aliases: aliases, generation: generation)
        if done == nil, look == sessionPathLook {
            looksForSessionPathsAgain = true
            return
        }
        sessionPathLook = look
        looksForSessionPathsAgain = false
        send({ link -> (output: String, sessionPaths: [SessionPath], parents: [SessionPathParent])? in
            guard let output = try await link.sessionPathOutput(roots: roots, arguments: arguments) else { return nil }
            return await Task.detached(priority: .userInitiated) {
                (output, SessionPathDiscovery.sessionPaths(in: output, roots: roots, aliases: aliases),
                 SessionPathDiscovery.parents(in: output, roots: roots))
            }.value
        }) { [weak self] result in
            defer { self?.sessionPathLookEnded(look) }
            switch result {
            case .success(let look?):
                DispatchQueue.global(qos: .utility).async { cache.save(look.output, for: arguments) }
                found(look.sessionPaths, look.parents)
            case .success(nil): break
            case .failure(let error): Diagnostics.report("SessionPaths: \(error)")
            }
            done?()
        }
    }

    /// The look for SessionPaths that runs now. A look of an earlier `generation` never answers.
    private struct SessionPathLook: Equatable {
        let roots: [SessionPathRoot]
        let aliases: [String: String]
        let generation: UUID
    }
    private var sessionPathLook: SessionPathLook?
    /// Whether `sessionPaths` can still change: a look runs, or the Host has not sent the Config that names the folders.
    var isReadingFolders: Bool {
        sessionPathLook?.generation == generation || (!link.isOnThisMac && remoteConfigPath == nil)
    }
    @ObservationIgnored private var looksForSessionPathsAgain = false

    private func sessionPathLookEnded(_ look: SessionPathLook) {
        guard sessionPathLook == look else { return }
        sessionPathLook = nil
        if looksForSessionPathsAgain { refreshSessionPaths() }
    }

    @ObservationIgnored private lazy var sessionPathRowsCache = ObservedCache { [unowned self] in
        SessionPathRows.build(sessionPaths: sessionPaths, windows: windows, records: records)
    }

    var sessionPathRows: [SessionPathRow] { sessionPathRowsCache.value }

    func presentNewTopic(keepingHistory: Bool = false) {
        guard canPlace(.topics), !changingTopic else { return }
        palette.begin(.text(.newTopic), keepingHistory: keepingHistory)
    }

    /// Makes an open Topic with no Session and shows it, so the user adds its first SessionPath from there.
    func createTopic(title: String, on machine: String) {
        place(.create(title: title), as: .topic, on: machine)
    }

    /// Puts a Topic with no live Session in place of the terminal and makes it the Active Topic: an empty Topic
    /// offers Add a Session, a Dormant or Settled one offers Reopen and Start Fresh. Selecting a Window ends it.
    func showEmptyTopic(_ id: String) {
        route(.go(.emptyTopic(.topic(id))))
        // The held peek shows the Board already, and closing it must leave the Sidebar as it was.
        if !sidebarPeek.isHeld { sidebarMode = .board }
        if !palette.isOpen { terminal?.window?.makeFirstResponder(nil) }
    }

    private(set) var changingTopic = false {
        didSet {
            lastWrite = .now
            if oldValue && !changingTopic {
                DispatchQueue.main.async { [weak self] in
                    if let self, self.chosenOrder?.requested.remove(self.environmentName) != nil { self.placeChosenOrder() }
                    self?.drainTopicRequests()
                    self?.refreshIfDeferred()
                }
            }
        }
    }
    private var topicEditGeneration = 0
    /// What waits for the running Topic change: requests, and key steps that Move Topic Up and Down presses made meanwhile.
    private enum TopicIntent {
        case request(EnvironmentRequest, TopicPresentation)
        case move(ActionCard, TopicCards.Step)

        func isMove(of card: ActionCard) -> Bool {
            if case .move(card, _) = self { return true }
            return false
        }
    }
    @ObservationIgnored private var topicRequests: [TopicIntent] = []
    /// The card whose queued step is running; a failure of it drops that card's other queued steps.
    @ObservationIgnored private var stepInFlight: ActionCard?
    /// A Topic change ended and no snapshot after it is applied yet. A Session points at its Board Session with a tmux option,
    /// so until then the model can show a new Board Session as Dormant, and a queued step waits.
    @ObservationIgnored private var topicSnapshotPending = false
    private static let queuedMoveLimit = 4

    /// Move for the selected Window's Session, in the Command Palette's view. Nothing happens with Topics off.
    func presentMoveSession(keepingHistory: Bool = false) {
        guard link.features.contains(.topics), board.topicsEnabled, let window = selectedWindow else { return }
        link.reloadTopics()
        palette.openMove(window, keepingHistory: keepingHistory)
    }

    /// Move for the selected Window, in the Command Palette's view. Nothing happens with Topics off.
    func presentMoveWindow(keepingHistory: Bool = false) {
        guard link.features.contains(.topics), board.topicsEnabled, let window = selectedWindow else { return }
        link.reloadTopics()
        palette.openMove(window, scope: .window, keepingHistory: keepingHistory)
    }

    /// Types `text` into `responder`, the view that had Focus before the palette opened: at the cursor of a web
    /// page or a text field, as typed keys are. From the terminal, or from a view that takes no text, it goes to
    /// the prompt of the active Pane as one shell word.
    func paste(_ text: String, into responder: NSResponder?) {
        if let native = terminal as? NativePanes, native.isSwitching {
            native.source.sendDuringSwitch(.paste(PaletteCatalog.shellWord(text)))
            return
        }
        if !(responder is any Terminal), let input = responder as? NSTextInputClient {
            input.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            return
        }
        pasteIntoTerminal(PaletteCatalog.shellWord(text))
    }

    /// Types `text` at the prompt of the active Pane of the selected Window, without Enter.
    private func pasteIntoTerminal(_ text: String) {
        guard let pane = selectedWindow?.activePaneID, !pane.isEmpty else {
            showGoFailure("No Window is selected.")
            return
        }
        sendView(.sendKeys(target: pane, keys: [text], literal: true, client: clientTTY ?? terminalTTY)) { [weak self] result in
            if case .failure(let error) = result { self?.showGoFailure(String(describing: error)) }
        }
    }

    /// Goes to the Session in `target.directory`, or starts one there in No Topic. A second press while the
    /// first Session is still being created does nothing.
    func openDirectory(_ target: OpenDirectory) {
        if let window = EntryWindow.ofSession(windows.filter { $0.sessionName == target.name }) {
            palette.close()
            select(window)
        }
        else if !pendingOpenings.values.contains(where: { $0.name == target.name }) { startSession(in: target.directory, named: target.name) }
    }

    /// Starts another Session, allocating +2, +3, etc. in the selected row's Topic or No Topic scope.
    func newSession(in target: OpenDirectory, topic: String? = nil) {
        if let topic, link.features.contains(.topics) {
            perform(EnvironmentRequest(.addSession(sessionPath: target.directory.path, workingCopy: .directory, name: target.name), target: .topic(.id(topic))))
            return
        }
        guard pendingOpenings[target.directory] == nil else { return }
        startSession(in: target.directory, named: target.name)
    }

    /// Starts a No Topic Session at `directory` and shows it. The service names it from tmux's Sessions, so a name that
    /// a Session has gets +2. A second press before the snapshot shows the Session does nothing.
    private func startSession(in directory: Folder, named name: String) {
        // A Remote Environment with no Session has no connection to run the request on: a new one starts the Session.
        if !link.isOnThisMac, terminal == nil {
            palette.close()
            transition(to: activeEnvironment, newSession: RemoteSSH.NewSession(name: name, folder: directory.path))
            return
        }
        pendingOpenings[directory] = (name, scheduler.now.addingTimeInterval(5))
        if !perform(EnvironmentRequest(.newSession(sessionPath: directory.path, name: name)), presenting: .newSession(directory)) {
            pendingOpenings[directory] = nil
        }
    }

    /// Goes to the Topic because the user asked to: a click, a Hint key, ↩ on its palette row, Go to Topic or Next
    /// Topic. A Dormant Topic that remembers a Session and a Dormant Board Session are Reopened at once; any other card
    /// shows as in `showTopic`.
    func goToTopic(_ id: TopicGroupID) {
        if entryWindow(of: id) == nil, !changingTopic {
            switch id {
            case .topic(let topicID) where reopensOnArrival(topicID): return reopenTopic(topicID, .reopen)
            case .session(let boardSessionID) where boardSession(boardSessionID) != nil: return reopenBoardSession(boardSessionID, .reopen)
            case .topic, .session, .noTopic: break
            }
        }
        showTopic(id)
    }

    /// Shows the Topic without creating anything, as Next Topic does: its entry Window, or its Reopen choice when it
    /// is Dormant. tmux keeps each Window's active Pane, so this lands on the Pane last used there.
    func showTopic(_ id: TopicGroupID) {
        if let window = entryWindow(of: id) { select(window) }
        else if case .topic(let topicID) = id { showEmptyTopic(topicID) }
        else {
            let page: TopicGroupID = if case .session(let boardSessionID) = id, boardSession(boardSessionID) != nil { id } else { .noTopic }
            route(.go(.emptyTopic(page)))
            // The held peek shows the Board already, and closing it must leave the Sidebar as it was.
            if !sidebarPeek.isHeld { sidebarMode = .board }
            if !palette.isOpen { terminalHost.window?.makeFirstResponder(nil) }
        }
    }

    /// Goes to the Worktree because a Git View asked to (ADR 0041): the most recent Window with a Pane in it, with
    /// that Pane active, else Go to… on the Worktree's Session Path. Nothing starts until the user picks a row.
    func goToWorktree(_ worktree: Folder) {
        let window = WorktreeWindow.mostRecent(in: worktree, windows: windowsWithActivity, panes: panes, resolver: folders) {
            visits.last(.session(name: $0.sessionName))
        }
        guard let window else {
            palette.openGoTo(at: worktree)
            return
        }
        if let pane = panes.first(where: { $0.windowID == window.id && worktree.contains(folders.folder($0.path)) && !$0.path.isEmpty }),
           !pane.isActive {
            select(BoardModel.PaneRow(pane: pane, window: window, agent: nil, isUnderWindowRow: true))
        } else {
            select(window)
        }
    }

    /// Goes to the Session's active Window, as its palette row does.
    func goToSession(_ sessionID: String) {
        if let window = EntryWindow.ofSession(windows.filter { $0.sessionID == sessionID }) { select(window) }
    }

    func move(_ draft: MoveDraft, to destination: MoveDestination) {
        guard let window = windows.first(where: { $0.id == draft.window.id && $0.sourceID == draft.window.sourceID }) else { return }
        let target: EnvironmentTarget?
        switch draft.scope {
        case .pane: target = PaneID(rawValue: draft.paneID).map(EnvironmentTarget.pane)
        case .window: target = WindowID(rawValue: window.id).map(EnvironmentTarget.window)
        case .session: target = SessionID(rawValue: window.sessionID).map(EnvironmentTarget.session)
        }
        guard let target else { return }
        let to: TopicDestination
        switch destination {
        case .topic(let id): to = .topic(.id(id))
        case .noTopic: to = .newSession(topic: nil)
        case .session(let id):
            guard let session = SessionID(rawValue: id) else { return }
            to = .session(session)
        case .newSession(let topic): to = .newSession(topic: topic.map(TopicRef.id))
        case .newTopic(let title): to = .newTopic(title: title)
        case .newWindow(let title): to = .newWindow(title: title)
        }
        let tab = draft.scope == .pane && draft.includesTab ? browser(for: window.id).activeTab : nil
        perform(EnvironmentRequest(.move(to: to), target: target), presenting: .move(source: window.id, tab: tab))
    }

    private func entryWindow(of id: TopicGroupID) -> TmuxWindow? {
        if id == .noTopic {
            let open = Set(records.filter { $0.settledAt == nil }.map(\.id))
            let onBoard = board.sessionIDsOnBoard
            let members = windows.filter { ($0.topicID.map { !open.contains($0) } ?? true) && !onBoard.contains($0.sessionID) }
            if let last = members.first(where: { $0.id == topicSelection.lastWindowByGroup[.noTopic] }) { return last }
            return EntryWindow.ofSession(members)
        }
        guard let row = board.rows.first(where: { $0.id == id }) else { return nil }
        return EntryWindow.of(row, lastWindowByGroup: topicSelection.lastWindowByGroup, visits: visits)
    }

    private func showGoFailure(_ message: String) {
        showAlert("Could not go there", message)
    }

    /// The Sidebar drag: the card goes next to another card, also across the Bench line.
    func moveTopic(_ id: BoardCardID, to placement: TopicPlacement) {
        guard let target = Self.target(of: id), let anchor = Self.ref(of: placement.anchorID) else { return }
        let cut = board.cut
        if cut.below.contains(where: { $0.id.listID == placement.anchorID }) {
            peekIfLeavingHiddenBench(cut.above.map(\.id).first { $0.listID == id })
        }
        let move: CardMove = if case .before = placement { .before(anchor) } else { .after(anchor) }
        perform(EnvironmentRequest(.moveCard(move), target: target))
    }

    /// A drop next to the Bench line on its far side, where no card is next to it there: from the Bench the card goes
    /// last above the line, as Unbench does, and to the Bench it goes first below it, as Bench does.
    func dropNextToBenchLine(_ id: BoardCardID, onBench: Bool) {
        guard let target = Self.target(of: id) else { return }
        if onBench { peekIfLeavingHiddenBench(board.cut.above.map(\.id).first { $0.listID == id }) }
        perform(EnvironmentRequest(onBench ? .benchTopic : .unbenchTopic(), target: target))
    }

    /// Whether Raise or Lower the Bench line has a card to pass. Raise stops at the Pinned cards, and Lower at the end of
    /// the list. While more than one Environment is shown, the card is of any of them, and only Raise and Lower go.
    func canMoveBenchLine(_ direction: BenchLineMove) -> Bool {
        if !shownEnvironments.isEmpty {
            guard board.topicsEnabled, !changingTopic, let card = benchLineCard(direction) else { return false }
            let features = features(of: card)
            return features.contains(.topics) && features.contains(.benchLine)
        }
        guard link.features.contains(.topics), link.features.contains(.benchLine), board.topicsEnabled, !changingTopic else { return false }
        let cut = board.cut
        switch direction {
        case .up: return !cut.above.isEmpty
        case .down: return !cut.below.isEmpty
        case .after, .top: return true
        }
    }

    /// Raise (`.up`) or Lower (`.down`) the Bench line past one card. Raise can take a Board Session off the Board, as
    /// the service decides.
    func moveBenchLine(_ direction: BenchLineMove) {
        guard canMoveBenchLine(direction) else { return }
        if case .environmentCard(let card)? = benchLineCard(direction),
           let shown = shownEnvironments.first(where: { $0.name == card.environment.name }) {
            run(EnvironmentRequest(.moveBenchLine(direction)), on: shown)
        } else {
            perform(EnvironmentRequest(.moveBenchLine(direction)))
        }
    }

    /// While more than one Environment is shown, the card that Raise or Lower the Bench line passes (ADR 0141): the last
    /// card above the line on the one Board, or the first card below it. Its own Environment's line passes it, so it goes
    /// to the Bench or comes off it there, and no other Environment's line moves.
    private func benchLineCard(_ direction: BenchLineMove) -> BoardModel.ListItem? {
        guard let cards = board.oneBoardCards else { return nil }
        switch direction {
        case .up: return cards.above.last
        case .down: return cards.below.first
        case .after, .top: return nil
        }
    }

    /// The features of the Environment of a card of the one Board.
    private func features(of card: BoardModel.ListItem) -> EnvironmentFeatures {
        guard case .environmentCard(let card) = card else { return link.features }
        return shownEnvironments.first { $0.name == card.environment.name }?.link.features ?? []
    }

    /// Whether the user can drag the Bench line: the Host knows it, and only one Environment is shown. With several, each
    /// has its own line, and the one Board shows none of them where a drop could put it.
    var canDragBenchLine: Bool { link.features.contains(.benchLine) && !changingTopic && shownEnvironments.isEmpty }

    /// The Sidebar drag of the Bench line: it goes between `card` and the card after it, or, with no `card`, above the
    /// first card that is not Pinned. No card changes its order.
    func moveBenchLine(after card: BoardCardID?) {
        guard canDragBenchLine else { return }
        if let card {
            guard let ref = Self.ref(of: card) else { return }
            perform(EnvironmentRequest(.moveBenchLine(.after(ref))))
        } else {
            perform(EnvironmentRequest(.moveBenchLine(.top)))
        }
    }

    /// Whether Move Bench Line Above or Below does something for `card`: the Host knows the Bench line, and the line is
    /// not directly on that side of the card already. Never for a Pinned card, and never while more than one Environment
    /// is shown: each has its own line (ADR 0141).
    func canMoveBenchLine(_ side: BenchLineSide, of card: ActionCard) -> Bool {
        guard shownEnvironments.isEmpty, link.features.contains(.topics), link.features.contains(.benchLine), board.topicsEnabled, !changingTopic,
              let id = group(of: card).listID else { return false }
        return board.benchLineSlot(side, of: id) != nil
    }

    /// Move Bench Line Above puts the line directly above the card, so the card goes to the Bench. Move Bench Line Below
    /// puts it directly below, so the card and every card above it show. The Host gets the request of a drag.
    func moveBenchLine(_ side: BenchLineSide, of card: ActionCard) {
        guard canMoveBenchLine(side, of: card), let id = group(of: card).listID, let slot = board.benchLineSlot(side, of: id) else { return }
        switch slot {
        case .top: moveBenchLine(after: nil)
        case .after(let anchor): moveBenchLine(after: anchor)
        }
    }

    /// While the Bench is hidden, a card that goes to the Bench shows under the line until the Sidebar folds it in. It
    /// takes the place of what a drag showed of the Bench.
    private func peekIfLeavingHiddenBench(_ leaving: TopicGroupID?) {
        guard let leaving, !benchShown else { return }
        benchPeek = .card(leaving)
    }

    /// Move Up and Move Down: MuxifyCore decides the step (`TopicCards.step`) with the Bench as the Sidebar shows it.
    /// The service acts as if the Bench shows, so Unbench from a hidden Bench goes as its own request.
    func moveCard(_ id: BoardCardID, _ step: TopicCards.Step) {
        guard let target = Self.target(of: id) else { return }
        let steps = board.steps(of: id)
        let outcome: TopicCards.Outcome
        switch steps.oneBoard?.move(step) {
        case .put(let key)?:
            perform(EnvironmentRequest(.putCard(key: key), target: target))
            return
        case .atEnd?: return
        case .bench?: outcome = .bench
        case .unbench?: outcome = .unbench
        case nil: outcome = steps.outcome(step)
        }
        if outcome == .unbench, case .topic(let topic) = id {
            perform(EnvironmentRequest(.unbenchTopic(), target: .topic(.id(topic))))
            return
        }
        if outcome == .bench, board.activeTopic?.listID != id { peekIfLeavingHiddenBench(TopicGroupID(id)) }
        perform(EnvironmentRequest(.moveCard(step == .up ? .up : .down), target: target))
    }

    /// One step of a card of another shown Environment, sent to that Environment's link (ADR 0141): `put_card` at a key
    /// between the cards it goes between on the one Board, or, for a Host without keys, `move_card` among its own cards.
    func moveCard(_ card: BoardModel.EnvironmentCard, _ step: TopicCards.Step) {
        guard let shown = shownEnvironments.first(where: { $0.name == card.environment.name }),
              let target = Self.target(of: card.card) else { return }
        let steps = board.steps(of: card)
        let outcome: TopicCards.Outcome
        switch steps.oneBoard?.move(step) {
        case .put(let key)?:
            run(EnvironmentRequest(.putCard(key: key), target: target), on: shown)
            return
        case .atEnd?: return
        case .bench?: outcome = .bench
        case .unbench?: outcome = .unbench
        case nil:
            guard steps.canMove(step) else { return }
            outcome = steps.outcome(step)
        }
        if outcome == .unbench, case .topic(let topic) = card.card {
            run(EnvironmentRequest(.unbenchTopic(), target: .topic(.id(topic))), on: shown)
        } else {
            run(EnvironmentRequest(.moveCard(step == .up ? .up : .down), target: target), on: shown)
        }
    }

    /// A press, a card key, a Topic step or a rail cell on a card of another shown Environment: the Location goes to that
    /// card in this App Window, and the Terminal shows that Environment's Session (ADR 0142).
    func go(to card: BoardModel.EnvironmentCard) {
        guard let shown = shownEnvironments.first(where: { $0.name == card.environment.name }),
              let group = TopicGroupID(card.card) else { return }
        visit(shown, arrivingAt: .card(group))
    }

    /// A press or a card key on a Session of another shown Environment in Sessions mode: the Location goes to that
    /// Session in this App Window, as for a card (ADR 0142, 0143).
    func go(to session: EnvironmentSession) {
        guard let shown = shownEnvironments.first(where: { $0.name == session.environment.name }) else { return }
        visit(shown, arrivingAt: .session(session.session))
    }

    /// Makes `shown` the Environment of the Location (ADR 0142). The App Window's own Environment becomes a Shown
    /// Environment that keeps its link and its Terminal, and `shown`'s link becomes the App Window's own. Its Terminal
    /// shows again if its Client still runs, except when SSH sign-in needs a new Terminal.
    /// The Location goes to `arrival`, or stays where the Client is.
    func visit(_ shown: ShownEnvironment, arrivingAt arrival: Arrival?) {
        guard started, !isShuttingDown, !isTransitioning,
              let index = shownEnvironments.firstIndex(where: { $0 === shown }) else { return }
        choosingLaunchTopic = false
        let nativeVisit = config.nativePanes && !attachesOwnClient
        let previous = nativeVisit ? visibleContent : nil
        outgoing = nil
        (terminal as? NativePanes)?.cancelSwitch()
        let parked = leaveEnvironment()
        shown.stop()
        shownEnvironments[index] = parked
        startShowing(parked, connecting: false)
        chosenOrder = nil
        let resumed = attachesOwnClient ? nil : shown.liveTerminal
        if resumed == nil { shown.terminal?.close() }
        enter(shown.environment, through: shown.link)
        terminal = resumed
        if !nativeVisit {
            terminalHost.show(resumed)
            resumed?.check()
        }
        clearServerState(keeping: previous?.browser)
        // The Shown Environment has already read its Board. Use that read to attach to the
        // picked Window directly, before a fresh read can point at a different Session.
        var destination: WindowID?
        /// The Session of a destination that `windows` does not list yet.
        var unlisted: Target?
        if nativeVisit, resumed == nil || resumed is NativePanes {
            windows = shown.windows
            sessionActivity = shown.sessionActivity
            agents = shown.agents
            panes = []
            receive(.topics(shown.contents))
            switch arrival {
            case .window(let id, let session):
                destination = id
                unlisted = Target(sessionID: session, windowID: id.rawValue, path: nil)
            case .card(let group): destination = entryWindow(of: group).flatMap { WindowID(rawValue: $0.id) }
            case .session(let id):
                destination = EntryWindow.ofSession(windows.filter { $0.sessionID == id }).flatMap { WindowID(rawValue: $0.id) }
            case nil:
                destination = (resumed as? NativePanes)?.shownWindow ?? Self.initialWindow(in: windowsWithActivity).flatMap { WindowID(rawValue: $0.id) }
            }
        }
        if destination != nil, resumed == nil, let previous {
            outgoing = previous
        } else if nativeVisit {
            previous?.browser.tearDown()
            terminalHost.show(resumed)
            resumed?.check()
        }
        // The held order is of the Environments that are shown beside the Location's now.
        if heldOrders != nil { heldOrders = Dictionary(shownEnvironments.map { ($0.name, $0.contents) }, uniquingKeysWith: { first, _ in first }) }
        self.arrival = destination == nil ? arrival : nil
        startConnection(connected: true, destination: destination, target: unlisted)
        if nativeVisit, destination == nil, case .card(let group) = arrival {
            // A Host can send Topic records before it lists its Sessions. Select the card
            // now. The Router leaves its Empty Topic page when a read finds its Window.
            route(.go(.emptyTopic(group)))
        }
        if let reason = shown.unavailable { fallBack(reason) }
        if resumed != nil { moveFocusIntoWindow() }
    }

    /// Where the Location goes once the visited Environment's Terminal shows its Client: the card or the Session that
    /// the user went to.
    @ObservationIgnored private var arrival: Arrival?

    enum Arrival {
        case card(TopicGroupID)
        /// A Window made just before the visit, which no read lists yet: the one with the editor of Open Config on….
        case window(WindowID, session: String)
        /// A Session, by its tmux id.
        case session(String)
    }

    /// The App Window's own Environment as a Shown Environment, which keeps its link and its Terminal for the next
    /// visit (ADR 0142). The Browser state that waits goes to its server first, and the App Window stops consuming its
    /// `@muxify_open`.
    private func leaveEnvironment() -> ShownEnvironment {
        let link = self.link
        let flush = pendingBrowserCommands
        if !flush.isEmpty { Task { for command in flush { _ = try? await link.view(command) } } }
        publishedBrowserSocket = false
        link.setOpenConsumer(false)
        linkSubscription?.cancel()
        linkSubscription = nil
        isLinked = false
        return ShownEnvironment(environment: activeEnvironment, link: link, scheduler: scheduler, configStore: configStore, terminal: terminal,
                                unavailable: topicsUnavailableReason)
    }

    /// A drop of a card while more than one Environment is shown (ADR 0141): the card gets a key between its new
    /// neighbours of any Environment, by `put_card` to its own Environment, or goes next to its own Bench line.
    func drop(_ dragged: BoardDragID, at placement: DropPlacement<BoardDragID>) {
        guard !changingTopic, let move = board.drop(dragged, at: placement) else { return }
        let command: EnvironmentCommand
        switch move {
        case .put(let key): command = .putCard(key: key)
        case .bench: command = .benchTopic
        case .unbench: command = .unbenchTopic()
        case .atEnd: return
        }
        switch dragged {
        case .card(let id):
            guard let target = Self.target(of: id) else { return }
            if move == .bench { peekIfLeavingHiddenBench(TopicGroupID(id)) }
            perform(EnvironmentRequest(command, target: target))
        case .environmentCard(let id):
            guard let card = board.environmentCard(id), let shown = shownEnvironments.first(where: { $0.name == card.environment.name }),
                  let target = Self.target(of: card.card) else { return }
            run(EnvironmentRequest(command, target: target), on: shown)
        case .benchLine: return
        }
    }

    /// Runs a request on another shown Environment. Its `environment` events then show the change; a failure shows as
    /// a failure of the App Window's own request does.
    private func run(_ request: EnvironmentRequest, on shown: ShownEnvironment, answered: (@MainActor () -> Void)? = nil) {
        guard service(of: shown) != nil || shown.link.runsRequests else {
            shown.userActed()
            chosenOrder = nil
            return
        }
        Task { [weak self] in
            let response = await self?.answer(to: request, on: shown)
            guard let self, self.shownEnvironments.contains(where: { $0 === shown }) else { return }
            if case .failed(let failure)? = response { self.showFailedTopicRequest(failure) } else { answered?() }
        }
    }

    /// What another shown Environment answers to a request.
    func answer(to request: EnvironmentRequest, on shown: ShownEnvironment) async -> EnvironmentResponse {
        shown.userActed()
        // A change made on this Mac applies at once: the Environment's order no longer holds until the next hold.
        heldOrders?[shown.name] = nil
        let request = placed(request, on: shown.link)
        return await shown.link.run(request, client: nil, local: service(of: shown)) ?? .failed(Self.notConnected)
    }

    /// The request with the last Sort key above the Bench line of every shown Environment, when it puts a card there
    /// (ADR 0152): the new card then shows last above the line on the one Board, and not only among its own machine's.
    private func placed(_ request: EnvironmentRequest, on link: any EnvironmentLink) -> EnvironmentRequest {
        guard !shownEnvironments.isEmpty, link.features.contains(.placeAfter) else { return request }
        let own = TopicContents(records: records, benchLine: benchLine, boardSessions: boardSessions)
        var placed = request
        placed.command = request.command.placed(after: ([own] + shownEnvironments.map(\.contents)).compactMap(\.lastKeyAbove).max())
        return placed
    }

    /// The service for a request on another shown Environment, with that Environment's own folders (ADR 0142). Local's
    /// come from the local Config, where every Local App Window keeps the SessionPaths that it found. A Host's link runs
    /// each request in its Host Server, which reads the Host's own Config, so the Mac sends a Host no folders.
    func service(of shown: ShownEnvironment) -> EnvironmentService? {
        let local = configStore.config
        let isLocal = shown.environment == nil
        return shown.link.environmentService(sessionPaths: isLocal ? local.sessionPaths : [], topics: local.topics,
                                             notifications: local.notifications, worktreesRoot: isLocal ? local.worktreesRoot : nil)
    }

    /// A Board Session's card goes by its id, live or Dormant. Only a server that sends Board Sessions gives the Sidebar
    /// such a card, and such a server takes the `board_session` target and card.
    private static func target(of card: BoardCardID) -> EnvironmentTarget? {
        switch card {
        case .topic(let id): return .topic(.id(id))
        case .session(let id): return .boardSession(id)
        }
    }

    private static func ref(of card: BoardCardID) -> BoardCardRef? {
        switch card {
        case .topic(let id): return .topic(.id(id))
        case .session(let id): return .boardSession(id)
        }
    }

    /// A card that Pin, Unbench and Bench act on: a Topic, a live No Topic Session by its tmux id, which has a card when
    /// it is a Board Session, or a Board Session, live or Dormant, by its id.
    enum ActionCard: Equatable {
        case topic(String)
        case session(String)
        case boardSession(String)

        var target: EnvironmentTarget? {
            switch self {
            case .topic(let id): .topic(.id(id))
            case .session(let id): SessionID(rawValue: id).map(EnvironmentTarget.session)
            case .boardSession(let id): .boardSession(id)
            }
        }
    }

    /// The card that `card` is on the Board; a No Topic Session that is not a Board Session has none of its own.
    private func group(of card: ActionCard) -> TopicGroupID {
        switch card {
        case .topic(let id): .topic(id)
        case .session(let id): board.boardSessionsBySession[id].map(TopicGroupID.session) ?? .noTopic
        case .boardSession(let id): .session(id)
        }
    }

    /// Whether the card is on the Board already: false for a Benched Topic or a No Topic Session with no card, which
    /// Unbench takes, and true for a Board Session, which has its card above the Bench line or Pinned.
    /// Nil when Unbench does not apply: a Topic that is not on the Bench, a Session in an open Topic, Topics are off or
    /// Remote, or the Host does not know Unbench. A card leaves through Bench.
    func boardPresence(of card: ActionCard) -> Bool? {
        guard link.features.contains(.topics), board.topicsEnabled else { return nil }
        let present: Bool?
        switch card {
        case .session(let id):
            guard let window = windows.first(where: { $0.sessionID == id }) else { return nil }
            if let topic = window.topicID, records.contains(where: { $0.id == topic && $0.settledAt == nil }) { return nil }
            present = board.sessionIDsOnBoard.contains(id)
        case .boardSession(let id): present = boardSession(id) == nil ? nil : true
        case .topic(let id): present = board.cut.below.contains { $0.id == .topic(id) } ? false : nil
        }
        return present == false && !link.features.contains(.benchLine) ? nil : present
    }

    /// Bench applies to a card above the Bench line: a Topic or a Board Session that is not Pinned. Not to a Benched
    /// Topic or a Pinned card.
    func canBench(_ card: ActionCard) -> Bool {
        guard link.features.contains(.topics), board.topicsEnabled else { return false }
        switch card {
        case .topic(let id): return board.cut.above.contains { $0.id == .topic(id) }
        case .session, .boardSession: return boardPresence(of: card) == true && pinState(of: card) == false
        }
    }

    /// Whether the card is Pinned. Nil when Pin does not apply: a Settled Topic, a No Topic Session that has no card, or
    /// Topics are off.
    func pinState(of card: ActionCard) -> Bool? {
        guard link.features.contains(.topics), board.topicsEnabled else { return nil }
        switch card {
        case .topic(let id): return records.first { $0.id == id && $0.settledAt == nil }?.isPinned
        case .session(let id): return board.boardSessionsBySession[id].flatMap(boardSession)?.isPinned
        case .boardSession(let id): return boardSession(id)?.isPinned
        }
    }

    /// Pin and Unpin go through the Topic service, as `muxify topic pin` and `unpin` do. Unpin puts the card last above
    /// the Bench line.
    func pin(_ card: ActionCard, _ pinned: Bool) {
        guard let state = pinState(of: card), state != pinned, let target = card.target else { return }
        perform(EnvironmentRequest(pinned ? .pin : .unpin(), target: target))
    }

    /// Bench goes through the Topic service, as `muxify topic bench` does. A Topic goes to the top of the Bench; a
    /// Board Session has no record to wait there, so its card leaves the Board and a live one waits in No Topic. When the
    /// user is on the card, the Next Topic opens, as after Settle, but only when it shows: the card's Sessions stay, so
    /// with no other card above the line the user stays on it rather than on another Benched card.
    func bench(_ card: ActionCard) {
        guard canBench(card), !changingTopic else { return }
        guard let target = card.target else { return }
        let request = EnvironmentRequest(.benchTopic, target: target)
        if let next = nextCard(leaving: group(of: card)), board.shows(next) { perform(request, presenting: .goTo(next)) } else { perform(request) }
    }

    /// The card that opens when `card` leaves the Sidebar while the user is on it: the Next Topic. Nil while the user
    /// is on another card, so that the Location stays.
    private func nextCard(leaving card: TopicGroupID) -> TopicGroupID? {
        guard board.activeTopic == card, board.rows.contains(where: { $0.id == card }) else { return nil }
        return board.nextTopic(after: card)
    }

    /// The card that the Pin, Unpin, Unbench and Bench Commands act on: the Active Topic, else the Session of the
    /// Location.
    var currentActionCard: ActionCard? {
        if let id = activeTopicID { return .topic(id) }
        return selectedWindow.map { .session($0.sessionID) }
    }

    /// Unbench goes through the Topic service, as `muxify topic unbench` does (ADR 0032). A No Topic Session
    /// becomes a Board Session directly above the Bench line.
    func unbench(_ card: ActionCard) {
        guard boardPresence(of: card) == false, let target = card.target else { return }
        perform(EnvironmentRequest(.unbenchTopic(), target: target))
    }

    /// Whether Move Topic Up (`previous`) or Down (`next`) can move the card of the Active Topic or Board Session, as
    /// the card's own Move Up and Move Down do. Not at that end of the cards with its Pin, for a Settled
    /// Topic, and outside the Board view, where the cards do not show. The opened No Topic Session has Up only: Unbench.
    /// While a change runs or waits for its snapshot, a press waits in the queue instead, up to `queuedMoveLimit` for
    /// the card. The queued step is decided when it runs, so a press at the end of the cards is accepted and then does
    /// nothing.
    func canMoveActiveCard(_ direction: StepDirection) -> Bool {
        guard link.features.contains(.topics), board.mode == .board, let active = board.activeTopic else { return false }
        if changingTopic || topicSnapshotPending {
            guard let card = currentActionCard else { return false }
            return topicRequests.filter { $0.isMove(of: card) }.count < Self.queuedMoveLimit
        }
        return board.steps(of: active).canMove(direction == .previous ? .up : .down)
    }

    func moveActiveCard(_ direction: StepDirection) {
        guard canMoveActiveCard(direction), let card = currentActionCard else { return }
        topicRequests.append(.move(card, direction == .previous ? .up : .down))
        drainTopicRequests()
    }

    /// The step of a queued press, on the model as the last change left it. The card may have moved, left, or reached
    /// the end of the cards meanwhile: then this step is dropped. Each of the card's other queued steps is decided when
    /// it runs, so an Up press after a Down press past the end still makes its step.
    private func performQueuedMove(_ card: ActionCard, _ step: TopicCards.Step) {
        let group: TopicGroupID?
        switch card {
        case .topic(let id): group = .topic(id)
        case .session(let id):
            group = board.boardSessionsBySession[id].map(TopicGroupID.session) ?? (board.openedNoTopicSession?.id.session == id ? .noTopic : nil)
        case .boardSession(let id): group = .session(id)
        }
        guard let group, board.steps(of: group).canMove(step) else { return }
        stepInFlight = card
        if let id = group.listID { moveCard(id, step) } else { unbench(card) }
        if !changingTopic { stepInFlight = nil }
    }

    /// Pin or Unpin of the card of the Location, as the `pin_topic` key does.
    func togglePinOfCurrentCard() {
        guard let card = currentActionCard, let pinned = pinState(of: card) else { return }
        pin(card, !pinned)
    }

    func changeTopic(_ source: TopicMembershipPlan.Source, destination: TopicRecord? = nil, title: String = "") {
        let target: EnvironmentTarget?
        switch source {
        case .session(let window): target = SessionID(rawValue: window.sessionID).map(EnvironmentTarget.session)
        case .window(let window): target = WindowID(rawValue: window.id).map(EnvironmentTarget.window)
        case .pane(let pane, _): target = .pane(pane)
        }
        guard let target else { return }
        let to: TopicDestination = destination.map { .topic(.id($0.id)) } ?? .newTopic(title: title)
        perform(EnvironmentRequest(.move(to: to), target: target), presenting: .membership(selecting: source.window.id))
    }

    func removeWindowFromTopic(_ window: TmuxWindow) {
        var draft = MoveDraft(window: window, paneID: window.activePaneID, scope: .window)
        draft.destination = .sessions(topic: nil)
        palette.begin(.move(draft), keepingHistory: true)
    }

    func removeFromTopic(_ window: TmuxWindow) {
        guard let session = SessionID(rawValue: window.sessionID) else { return }
        perform(EnvironmentRequest(.removeFromTopic, target: .session(session)), presenting: .membership(selecting: nil))
    }

    /// The Session leaves its Topic and stops. The palette shows the Topic's next Session, or the Empty Topic.
    func removeAndKill(_ window: TmuxWindow, worktrees: [String]) {
        guard let session = SessionID(rawValue: window.sessionID) else { return }
        perform(EnvironmentRequest(.removeAndKill(worktrees: worktrees), target: .session(session)))
    }

    func presentRenameTopic(keepingHistory: Bool = false) {
        link.reloadTopics()
        guard !changingTopic, link.features.contains(.topics),
              let topic = records.first(where: { $0.id == activeTopicID && $0.settledAt == nil }) else { return }
        palette.begin(.text(.renameTopic(topic)), text: topic.title ?? "", keepingHistory: keepingHistory)
    }

    func presentAddSession(toTopic id: String? = nil, keepingHistory: Bool = false) {
        link.reloadTopics()
        let selected = id ?? activeTopicID
        guard let topic = records.first(where: { $0.id == selected && $0.settledAt == nil }),
              !changingTopic, link.features.contains(.topics) else { return }
        palette.begin(.addSession(topic), keepingHistory: keepingHistory)
        refreshSessionPaths()
    }

    /// New Window in…: the Topic's folders, and the other folders a Window can open in.
    func presentNewWindowIn(keepingHistory: Bool = false) {
        link.reloadTopics()
        guard let topic = records.first(where: { $0.id == activeTopicID && $0.settledAt == nil }),
              !changingTopic, link.features.contains([.topics, .topicWindows]) else { return }
        palette.begin(.newWindowIn(topic), keepingHistory: keepingHistory)
        refreshSessionPaths()
    }

    /// A Window in `folder`, in the Topic's Session for it: the Mac finds the Session, or adds one (ADR 0128).
    func newWindow(inFolder folder: String, ofTopic id: String) {
        perform(EnvironmentRequest(.newWindow(command: nil, directory: folder), target: .topic(.id(id))))
    }

    /// Start a Session…: the folders where the first Session can start, when the server has no Session of the user's.
    /// Muxify starts none by itself; a row starts a No Topic Session there, as Open as Session does.
    func presentStartSession(keepingHistory: Bool = false) {
        guard !changingTopic else { return }
        palette.begin(.startSession, keepingHistory: keepingHistory)
        refreshSessionPaths()
    }

    /// Start a Session… that Muxify offers by itself, on finding no Session: it never replaces a palette already open,
    /// and it waits while Topics Reopen at launch, which make Sessions.
    private func offerStartSession() {
        if !palette.isOpen, launchReopens.isEmpty { presentStartSession() }
    }

    func renameTopic(_ id: String, to title: String) {
        perform(EnvironmentRequest(.rename(title: title), target: .topic(.id(id))))
    }

    /// Set Topic Note on the open Topic `id`, else on the Active Topic.
    func presentSetTopicNote(of id: String? = nil, keepingHistory: Bool = false) {
        link.reloadTopics()
        let selected = id ?? activeTopicID
        guard !changingTopic, link.features.contains(.topics),
              let topic = records.first(where: { $0.id == selected && $0.settledAt == nil }) else { return }
        palette.begin(.text(.topicNote(topic)), text: topic.note ?? "", keepingHistory: keepingHistory)
    }

    /// Nil clears the Topic Note.
    func setTopicNote(of id: String, _ note: String?) {
        perform(EnvironmentRequest(.note(note), target: .topic(.id(id))))
    }

    /// Puts a Session before or after another Session of its Topic, which then keeps the order the user gave.
    func moveSession(_ sessionID: String, to placement: TopicSessionPlacement) {
        guard let session = SessionID(rawValue: sessionID) else { return }
        perform(EnvironmentRequest(.moveSession(to: placement), target: .session(session)))
    }

    func sortSessionsByCreation(ofTopic id: String) {
        perform(EnvironmentRequest(.sortSessions, target: .topic(.id(id))))
    }

    /// `newWorktree` opens the Session on a new Worktree from the chosen one, which starts as it says; it needs a
    /// repository row.
    func addSession(_ choice: SessionChoice, toTopic id: String, newWorktree: WorktreeStart?) {
        perform(EnvironmentRequest(.addSession(sessionPath: choice.sessionPath.folder.path,
                                               workingCopy: choice.workingCopy(newWorktree: newWorktree != nil, start: newWorktree ?? .head), name: choice.name),
                             target: .topic(.id(id))))
    }

    /// Why the last New Folder failed, which the parent step shows until the next try.
    private(set) var newFolderFailure: String?
    @ObservationIgnored private var makingFolderGeneration: UUID?
    /// Whether a New Folder waits for its Environment. A second ↩ does nothing meanwhile.
    var isMakingFolder: Bool { makingFolderGeneration == generation }

    /// New Folder: makes the folder `name` in `parent` on the Environment's machine, finds it as a SessionPath, and
    /// goes on as `purpose` says: adds its Session to a Topic, or starts a No Topic Session. A folder that is a
    /// SessionPath already is used as it is. The palette must still show the step that asked for it.
    func makeFolder(named name: String, in parent: SessionPathParent, purpose: NewFolderDraft.Purpose) {
        guard link.features.contains(.newFolder), !isMakingFolder else { return }
        let roots = config.sessionRoots
        let plan: NewSessionPath.Plan
        switch NewSessionPath.plan(name: name, in: parent, roots: roots, sessionPaths: sessionPaths) {
        case .failure(let refusal): newFolderFailure = refusal.message; return
        case .success(let made): plan = made
        }
        newFolderFailure = nil
        let token = palette.invocation
        let environment = generation
        let proceed = { [weak self] (sessionPath: SessionPath) in
            guard let self, self.generation == environment, self.palette.invocation == token,
                  let choice = SessionChoice.choices(of: sessionPath).first else { return }
            switch purpose {
            case .addSession(let topic): self.addSession(choice, toTopic: topic.id, newWorktree: nil)
            case .startSession:
                self.palette.close()
                self.openDirectory(OpenDirectory(directory: choice.directory, name: choice.name))
            }
        }
        if let existing = plan.existing { return proceed(existing) }
        makingFolderGeneration = generation
        send({ try await $0.makeSessionPath(plan.folder.path, roots: roots) }) { [weak self] result in
            guard let self else { return }
            self.makingFolderGeneration = nil
            if case .failure(let error) = result {
                self.newFolderFailure = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                return
            }
            self.refreshSessionPaths {
                guard let found = self.sessionPaths.first(where: { $0.folder.path == plan.folder.path }) else {
                    self.newFolderFailure = "\(plan.folder.path) is made, but the Session Paths do not list it."
                    return
                }
                proceed(found)
            }
        }
    }

    /// Moves a Pane into a new Untitled Topic: the Pane that the terminal shows, or the Window's or Pane's id.
    func presentMovePane(_ target: EnvironmentTarget?, includesTab: Bool = false, keepingHistory: Bool = false) {
        guard link.features.contains(.topics), let window = selectedWindow else { return }
        switch target {
        case .window(let id):
            if let source = windows.first(where: { $0.id == id.rawValue }) { palette.openMove(source, scope: .pane, includesTab: includesTab, keepingHistory: keepingHistory) }
        case .pane(let id):
            if let pane = panes.first(where: { $0.id == id.rawValue }),
               let source = windows.first(where: { $0.id == pane.windowID }) { palette.openMove(source, scope: .pane, paneID: id.rawValue, includesTab: includesTab, keepingHistory: keepingHistory) }
        default:
            palette.begin(.move(MoveDraft(window: window, paneID: window.activePaneID, scope: .pane, includesTab: includesTab, resolution: .loading)),
                          keepingHistory: keepingHistory)
            let token = palette.invocation
            let environment = generation
            let tty = clientTTY ?? terminalTTY
            let link = self.link
            Task {
                let read: Result<TmuxSnapshot, Error>
                do { read = .success(try await link.snapshot(updating: nil)) } catch { read = .failure(error) }
                guard generation == environment, palette.invocation == token,
                      case .move(let draft) = palette.flow else { return }
                let snapshot: TmuxSnapshot
                do { snapshot = try read.get() } catch {
                    palette.close()
                    showTopicFailure(error)
                    return
                }
                let windowID = snapshot.clients.first { $0.name == tty }?.windowID ?? window.id
                guard var source = snapshot.windows.first(where: { $0.id == windowID }) else {
                    palette.close()
                    return
                }
                source.sourceID = draft.window.sourceID
                palette.replaceFlow(.move(MoveDraft(window: source, paneID: source.activePaneID, scope: draft.scope,
                                                    includesTab: draft.includesTab)))
            }
        }
    }

    /// The open Topic of the Window the user looks at, or of the empty-Topic view; nil for No Topic.
    var activeTopicID: String? {
        if case .topic(let id) = board.activeTopic { return id }
        return nil
    }

    func presentSettleTopic(_ id: String? = nil, keepingHistory: Bool = false) {
        link.reloadTopics()
        let selected = id ?? activeTopicID
        if let topic = records.first(where: { $0.id == selected && $0.settledAt == nil }) { palette.begin(.confirm(PaletteConfirmation(.settle(topic))), keepingHistory: keepingHistory) }
    }

    func presentForgetTopic(_ id: String, keepingHistory: Bool = false) {
        link.reloadTopics()
        guard let topic = records.first(where: { $0.id == id }) else { return }
        guard !changingTopic, link.features.contains(.topics) else { return }
        palette.begin(.confirm(PaletteConfirmation(.forget(topic))), keepingHistory: keepingHistory)
    }

    /// Forget Settled Older Than…, with the days of `topics.forget_settled_older_than` in its field.
    func presentForgetSettled(keepingHistory: Bool = false) {
        link.reloadTopics()
        shownEnvironments.forEach { $0.link.reloadTopics() }
        guard canForgetSettled else { return }
        palette.begin(.text(.forgetSettledDays), text: String(topicConfig.forgetSettledOlderThan), keepingHistory: keepingHistory)
    }

    func forgetTopic(_ id: String, choices: [TopicSettleSession], worktrees: [String]) {
        perform(EnvironmentRequest(.forget(choices: choices, worktrees: worktrees), target: .topic(.id(id)), expectedSessionIDs: choices.map(\.id)),
                presenting: .leave(nextCard(leaving: .topic(id))))
    }

    func settleTopic(_ id: String, choices: [TopicSettleSession]) {
        perform(EnvironmentRequest(.settle(choices: choices), target: .topic(.id(id)), expectedSessionIDs: choices.map(\.id)),
                presenting: .leave(nextCard(leaving: .topic(id))))
    }

    /// Reopens the Topic, or shows its Reopen page instead when Reopen must make a Worktree again.
    func reopenTopic(_ id: String, _ choice: TopicReopening.Choice) {
        if remakesWorktrees(id, choice) { return showEmptyTopic(id) }
        reopen(.topic(.id(id)), choice)
    }

    /// The Reopen page's buttons: the page named each Worktree that Reopen makes again, so the click consents.
    func reopenTopicWithConsent(_ id: String, _ choice: TopicReopening.Choice) {
        reopen(.topic(.id(id)), choice, recreateWorktrees: true)
    }

    private func remakesWorktrees(_ id: String, _ choice: TopicReopening.Choice) -> Bool {
        guard case .success(let reopening)? = reopening(id, choice) else { return false }
        return reopening.sessions.contains { $0.remade != nil }
    }

    /// The Board Session with this id, live or Dormant; nil once its card has left the Board.
    private func boardSession(_ id: String) -> BoardSession? {
        boardSessions.first { $0.id == id }
    }

    /// Creates the Session of a Dormant Board Session again and shows it: with its Windows, Panes, Tabs and Agents for
    /// Reopen, with one shell Window for Start Fresh.
    func reopenBoardSession(_ id: String, _ choice: TopicReopening.Choice) {
        reopen(.boardSession(id), choice)
    }

    private func reopen(_ target: EnvironmentTarget, _ choice: TopicReopening.Choice, recreateWorktrees: Bool = false) {
        let command: EnvironmentCommand
        switch choice {
        case .reopen: command = .reopen
        case .startFresh: command = .startFresh
        }
        perform(EnvironmentRequest(command, target: target, recreateWorktrees: recreateWorktrees))
    }

    /// The open Topic has a Session to create, the same test that makes the empty-Topic view offer the Reopen choice.
    /// An Empty Topic remembers no Session, so going to it offers Add a Session and creates nothing implicitly.
    private func reopensOnArrival(_ id: String) -> Bool {
        guard records.contains(where: { $0.id == id && $0.settledAt == nil && !$0.sessions.isEmpty }),
              case .success(let reopening)? = reopening(id, .reopen) else { return false }
        return !reopening.sessions.isEmpty
    }

    /// What `reopenBoardSession` would create now, for the page to show before the user chooses.
    func boardSessionReopening(_ id: String, _ choice: TopicReopening.Choice) -> Result<TopicReopening.Session, Error>? {
        boardSession(id).map { boardSession in Result { try TopicReopening.Session(boardSession: boardSession, windows: windows, choice: choice) } }
    }

    /// What `reopenTopic` would create now, for the panel to show before the user chooses.
    func reopening(_ id: String, _ choice: TopicReopening.Choice) -> Result<TopicReopening, Error>? {
        guard let topic = records.first(where: { $0.id == id }) else { return nil }
        return Result {
            try TopicReopening(topic: topic, records: records, windows: windows, sessionPaths: sessionPaths,
                               folders: .onDisk, choice: choice)
        }
    }

    private func enqueueTopicRequest(_ request: EnvironmentRequest, presenting presentation: TopicPresentation = .edit) {
        topicRequests.append(.request(request, presentation))
        drainTopicRequests()
    }

    private func drainTopicRequests() {
        while !changingTopic, let next = topicRequests.first {
            switch next {
            case .request(let request, let presentation):
                topicRequests.removeFirst()
                perform(request, presenting: presentation)
            case .move(let card, let step):
                guard !topicSnapshotPending else { return }
                topicRequests.removeFirst()
                performQueuedMove(card, step)
            }
        }
    }

    /// The process's one answer per Environment, shared by every App Window.
    private static var reopenAtLaunch = ReopenAtLaunch()
    /// The cards that Reopen at launch has asked for and that have not finished.
    @ObservationIgnored private var launchReopens: Set<BoardCardID> = []

    /// `topics.reopen_at_launch`: the first snapshot of this launch Reopens every Dormant open Topic and every Dormant
    /// Board Session, one after another through the Topic request path, as going to each would, without moving the
    /// Location. A Remote Environment has no Topics: they stay on this Mac (ADR 0062).
    private func reopenDormantTopicsAtLaunch() {
        guard link.features.contains(.topics) else { return }
        let cards = Self.reopenAtLaunch.cards(in: environmentName, enabled: topicConfig.reopenAtLaunch,
                                              contents: TopicContents(records: records, benchLine: benchLine, boardSessions: boardSessions), windows: windows)
        launchReopens.formUnion(cards)
        for card in cards {
            guard let target = Self.target(of: card) else { continue }
            enqueueTopicRequest(EnvironmentRequest(.reopen, target: target), presenting: .reopenedAtLaunch(card))
        }
    }

    /// How the app shows a finished Topic request.
    enum TopicPresentation {
        case edit
        /// As `edit`; the step that made it says a failure, and a new Topic goes on to Add a Session.
        case placed(Placed)
        /// As `edit`; a failure lets the user press again at once for this folder.
        case newSession(Folder)
        /// A Session or Window that moved shows where it is now; nothing else changes.
        case membership(selecting: String?)
        /// Settle and Forget: the Topic's Sessions end or leave it, and the Location goes to the Next Topic, if any.
        case leave(TopicGroupID?)
        case move(source: String, tab: BrowserTab?)
        /// The Location goes to this card, as Go to Topic does.
        case goTo(TopicGroupID)
        /// A request of a Command that acts on every shown machine: `run` takes the answer or a failure on every exit of
        /// `perform`, also when it refuses or the App Window went to another machine, and shows the failures itself.
        case partOfAll((EnvironmentResponse) -> Void)
        /// Close Pane for an idle shell only: when the Host finds a program there, or other Panes, the palette asks.
        case closeIdlePane(TmuxPane)
        /// Reopen at launch: the Location stays. Once the last one finishes, the App Window attaches as at any launch.
        case reopenedAtLaunch(BoardCardID)

        /// Gives `run` the answer; nothing for every other request.
        var answer: (EnvironmentResponse) -> Void {
            if case .partOfAll(let answer) = self { return answer }
            return { _ in }
        }

        /// A failure that ends the request with no message: Reopen at launch has only the Config's consent, so a Topic
        /// that needs a Worktree again stays Dormant until the user opens its Reopen page.
        func endsQuietly(_ failure: TopicFailure) -> Bool {
            if case .reopenedAtLaunch = self { return failure.kind == .worktreeRecreationRefused }
            return false
        }
    }

    /// The one path for every Topic edit that the user asks for in the app. The app's unsaved memory goes to disk and to tmux first,
    /// so the service reads the same truth as any other process. A request runs on the server that the App Window
    /// shows, through its link.
    /// The pending Browser state and then `before` go to the same server first, as view commands, so the request
    /// reads what they wrote. False when the request did not start, because an edit runs or the server is gone.
    @discardableResult
    func perform(_ request: EnvironmentRequest, presenting presentation: TopicPresentation = .edit,
                 before: [ViewCommand] = []) -> Bool {
        guard !changingTopic else {
            presentation.answer(.failed(TopicFailure(kind: .storeBusy, phase: .nothingChanged, message: "Muxify runs another change.")))
            return false
        }
        if request.command.isWorktreeCommand, let refusal = worktreesRefusalFailure {
            if case .partOfAll(let answer) = presentation { answer(.failed(refusal)) } else { showFailedTopicRequest(refusal) }
            return false
        }
        let browserCommands = pendingBrowserCommands
        changingTopic = true
        topicEditGeneration += 1
        // A Remote Environment's client is on the remote server; the local terminal's tty names nothing there.
        var client = link.isOnThisMac ? clientTTY ?? terminalTTY : clientTTY
        // Reopen at launch leaves the Location where it is, so no client switches to the Topic.
        if case .reopenedAtLaunch = presentation { client = nil }
        let service = environmentService()
        guard service != nil || link.runsRequests else {
            changingTopic = false
            presentation.answer(.failed(Self.notConnected))
            return false
        }
        let environment = generation
        let invocation = palette.invocation
        let link = self.link
        let request = placed(request, on: link)
        Task { [weak self] in
            await self?.flushTopicMemory()
            await self?.tabSync.settle()
            for command in browserCommands + before { _ = try? await link.view(command) }
            let response = await link.run(request, client: client, local: service) ?? .failed(Self.notConnected)
            guard let self else { return presentation.answer(response) }
            await self.link.topicsReloaded()
            guard self.generation == environment else {
                if case .reopenedAtLaunch(let id) = presentation { self.launchReopens.remove(id) }
                self.stepInFlight = nil
                self.changingTopic = false
                self.refresh(attachIfNeeded: true)
                presentation.answer(response)
                return
            }
            self.present(response, as: presentation, invocation: invocation)
            presentation.answer(response)
        }
        return true
    }

    /// The service of the Environment that the App Window shows, from its link, with the SessionPaths as git
    /// reported them last. Nil while the link cannot run one.
    func environmentService() -> EnvironmentService? {
        link.environmentService(sessionPaths: sessionPaths, topics: topicConfig, notifications: config.notifications,
                                worktreesRoot: config.worktreesRoot)
    }

    /// The Sessions that Settle offers for the Topic, read where its records are.
    func settleChoices(for target: EnvironmentTarget) async -> Result<[TopicSettleSession], TopicFailure> {
        await link.settleChoices(for: target, local: environmentService()) ?? .failure(Self.notConnected)
    }

    /// The Sessions and Worktrees that Forget offers for the Topic, read where its records are.
    func forgetChoices(for target: EnvironmentTarget)
        async -> Result<(sessions: [TopicSettleSession], worktrees: [TopicForgetChoices.Worktree]), TopicFailure> {
        await link.forgetChoices(for: target, local: environmentService()) ?? .failure(Self.notConnected)
    }

    static let notConnected = TopicFailure(kind: .tmuxFailed, phase: .nothingChanged, message: "The Environment is not connected.")

    private func present(_ response: EnvironmentResponse, as presentation: TopicPresentation, invocation: UUID) {
        var reopenedLast = false
        if case .reopenedAtLaunch(let id) = presentation {
            launchReopens.remove(id)
            reopenedLast = launchReopens.isEmpty
        }
        topicSnapshotPending = true
        changingTopic = false
        let stepped = stepInFlight
        stepInFlight = nil
        let ownsPalette = palette.invocation == invocation
        switch response {
        case .topics, .topic, .snapshot, .worktrees, .editedTabs:
            break
        case .readChanged(let change):
            // A Read change is not shown until a snapshot after it, so the next change waits for that snapshot.
            readGeneration += 1
            readSnapshotPending = true
            // The change covers each Status that its Agents had then, also one that no read of the store found yet.
            for (pane, status) in change.agentStatuses { agentStatuses[pane.rawValue] = status }
        case .failed(let failure):
            if presentation.endsQuietly(failure) { break }
            if case .partOfAll = presentation { break }
            if let stepped { topicRequests.removeAll { $0.isMove(of: stepped) } }
            if case .newSession(let directory) = presentation { pendingOpenings[directory] = nil }
            if case .placed(let placed) = presentation, ownsPalette {
                palette.placingFailure = placed.failure(failure)
            } else if case .newSession = presentation, ownsPalette, palette.isOpen {
                palette.placingFailure = Placed.session.failure(failure)
            } else if case .closeIdlePane(let pane) = presentation, [.paneBusy, .panesChanged].contains(failure.kind), ownsPalette {
                askToClose(pane, refusal: failure.kind == .paneBusy ? failure.message : nil)
            } else if failure.kind == .topicMembershipChanged || failure.kind == .panesChanged, ownsPalette {
                if case .confirm(let draft) = palette.flow { draft.impactChanged = true }
                palette.loadFlow()
            } else {
                showFailedTopicRequest(failure)
            }
        case .changed(let change):
            switch presentation {
            case .membership(let windowID):
                if ownsPalette, case .addSession = palette.flow { palette.close() }
                if let id = windowID.flatMap(WindowID.init(rawValue:)) { route(.result(.window(id), lastStartedRead: lastStartedRead)) }
            case .leave(let next):
                if ownsPalette { palette.close() }
                route(.settled(next: next))
            case .move(let source, let tab):
                if case .window(let destination)? = change.shown {
                    if let tab, source != destination.rawValue {
                        browser(for: source).moveTab(tab, to: browser(for: destination.rawValue))
                    }
                    route(.result(.window(destination), lastStartedRead: lastStartedRead))
                }
            case .goTo(let card):
                if ownsPalette { palette.close() }
                goToTopic(card)
            case .reopenedAtLaunch:
                for worktree in change.madeWorktrees ?? [] {
                    Diagnostics.write("reopen at launch: made the Worktree \(worktree.path) again on \(worktree.branch)")
                }
            case .partOfAll:
                break
            case .edit, .closeIdlePane, .placed, .newSession:
                if ownsPalette { palette.close() }
                switch change.shown {
                case .emptyTopic(.topic(let id))?:
                    showEmptyTopic(id)
                    if case .placed(.topic) = presentation, ownsPalette { presentAddSession(toTopic: id) }
                case .window(let id)?:
                    route(.result(.window(id), lastStartedRead: lastStartedRead))
                    // A new tmux Window or Session names no Topic and leaves the Sidebar in its mode.
                    if change.topicID != nil { sidebarMode = .board }
                    moveFocusIntoWindow()
                    if !terminalRuns {
                        do {
                            if let window = try windows.first(where: { $0.id == id.rawValue })
                                ?? link.snapshotNow().windows.first(where: { $0.id == id.rawValue }) {
                                route(.attach(id), target: Target(window))
                            }
                        } catch { showTopicFailure(error) }
                    }
                case .emptyTopic?, nil:
                    break
                }
            }
        }
        // Only an edit can make a tmux Window to attach to. A Read change on a stopped server leaves it
        // stopped: an attach there would start the server with a new Session.
        var changed = false
        if case .changed = response { changed = true }
        // After the last Reopen at launch, an App Window with no Session offers Start a Session… as it would have.
        refresh(attachIfNeeded: (changed || reopenedLast) && !hasTerminalView)
    }

    /// Writes the remembered Sessions that wait for their write delay, after the writes that already run.
    private func flushTopicMemory() async {
        if !persistingTopics.isEmpty { await link.topicsCaughtUp() }
        for id in Array(topicSnapshots.keys) {
            topicPersistWork[id]?.cancel()
            topicPersistWork[id] = nil
            await persistRememberedTopic(id)
        }
    }

    func showFailedTopicRequest(_ failure: TopicFailure) {
        chosenOrder = nil
        showAlert("Could not change the Topic", words(of: failure))
    }

    /// What an alert says of a failed request. A change whose channel ended says itself what may have happened.
    func words(of failure: TopicFailure) -> String {
        failure.kind == .disconnected ? failure.message : failure.phase.summary + " " + failure.message
    }

    private func showTopicFailure(_ error: Error) {
        showTopicAlert("No changes were made.", detail: String(describing: error))
    }

    private func showTopicAlert(_ message: String, detail: String) {
        showAlert("Could not change the Topic", message + " " + detail)
    }

    /// Shows an alert with an OK button. A test replaces it to read what the App Window says.
    @ObservationIgnored var showAlert: (_ title: String, _ text: String) -> Void = { title, text in
        ModalAlert.show(ModalAlert.Request(title: title, text: text))
    }

    /// A Location can name a Window before a read lists it, so that first read records the visit too.
    private func recordVisit() {
        guard let window = selectedWindow else { return }
        let group = TopicGroupID.visited(window, open: Set(records.filter { $0.settledAt == nil }.map(\.id)))
        // A mutating call on `visits` notifies its readers even when it records nothing, and this runs on each refresh.
        var log = visits
        let now = scheduler.now
        let stamped = log.record(window, group: group, sessionPaths: sessionPaths, folders: folders, at: now)
        guard !stamped.isEmpty else { return }
        visits = log
        visitWrites.async { [visitStore, environment = activeEnvironment?.name] in
            try? visitStore.add(Dictionary(uniqueKeysWithValues: stamped.map { ($0, now) }), environment: environment)
        }
    }

    /// Takes the visits that the Host CLI saved since the last read, such as a Session the phone opened, so a list
    /// that opens now ranks by them.
    func reloadVisits() {
        var log = visits
        log.merge(storedVisits(of: activeEnvironment))
        if log != visits { visits = log }
        for shown in shownEnvironments { shown.takeVisits(storedVisits(of: shown.environment)) }
    }

    /// Takes the runs that another App Window saved since the last read.
    func reloadCommandRuns() {
        let stored = (try? commandRunStore.times()) ?? [:]
        let runs = Dictionary(PaletteCommand.allCases.compactMap { command in stored[command.storedName].map { (command, $0) } },
                              uniquingKeysWith: max)
        if runs != commandRuns { commandRuns = runs }
    }

    func recordRun(of command: PaletteCommand) {
        let now = scheduler.now
        commandRuns[command] = now
        visitWrites.async { [commandRunStore] in try? commandRunStore.add(command.storedName, at: now) }
    }

    /// A Remote Environment's visits are the ones its App Windows on this Mac recorded, kept under its name.
    private func storedVisits(of environment: RemoteEnvironment?) -> [VisitKey: Date] {
        (try? visitStore.times(environment: environment?.name)) ?? [:]
    }

    /// The Topic records, the Bench line's order and the Board Sessions, as the link's last `topics` event left them.
    private(set) var records: [TopicRecord] = []
    /// The Bench line's order; after every card until the link sends one, so every card shows.
    private(set) var benchLine: BenchLinePlace?
    private(set) var boardSessions: [BoardSession] = []
    var topicSelection = TopicSelection()
    private(set) var topicBranches = TopicBranches()
    /// The last read, so a refresh runs `ps` only when a Topic Pane starts another program.
    @ObservationIgnored private var paneCommandLines = PaneCommandLines()

    /// Whether the Settled group is open, and the Settled pages shown.
    var topicGroups = TopicGroupsState()
    private var fullBenchShown = false
    private var peekBenchShown = false
    var benchShown: Bool { sidebarRail ? peekBenchShown : fullBenchShown }
    var benchPeek: BoardModel.BenchPeek?

    /// Built again only after a change to what it reads. The Sidebar, the menus
    /// and the terminal area read it many times in each update, and each build is expensive.
    var board: BoardModel { boardCache.value }
    @ObservationIgnored private lazy var boardCache = ObservedCache { [unowned self] in buildBoard() }

    private func buildBoard() -> BoardModel {
        var config = self.config
        if !showsBoardLayout { config.sidebar.board = false }
        return BoardModel(records: records, benchLine: benchLine?.place, boardSessions: boardSessions, windows: windows, config: config,
                           selection: topicSelection, location: location, mode: chosenSidebarMode, groups: topicGroups, benchShown: benchShown,
                           benchPeek: benchPeek, agents: agents,
                           panes: panesVisible ? panes : nil, shown: shownBoards)
    }

    /// The Environments the one Board lists, ranked by the Environment menu: Local, then each Remote Environment.
    private var shownBoards: ShownBoards? {
        guard !shownEnvironments.isEmpty else { return nil }
        return ShownBoards(
            own: ownCardEnvironment,
            ownRank: environmentRank(activeEnvironment),
            others: shownEnvironments.map { shown in
                OtherBoard(environment: CardEnvironment(shown), rank: environmentRank(shown.environment),
                           contents: heldOrders?[shown.name].map(shown.contents.holdingOrder(of:)) ?? shown.contents,
                           windows: shown.windows, agents: shown.agents)
            })
    }

    /// An Environment's place in the Environment menu: Local, then each Remote Environment.
    func environmentRank(_ environment: RemoteEnvironment?) -> Int {
        guard let environment else { return 0 }
        let names = remoteEnvironments.map(\.name)
        return names.firstIndex(of: environment.name).map { $0 + 1 } ?? names.count + 1
    }

    var ownCardEnvironment: CardEnvironment {
        CardEnvironment(name: environmentName, isLocal: activeEnvironment == nil, state: ownHostState)
    }

    /// The App Window's own Host state, as its attachment says: Local is always live.
    private var ownHostState: HostState {
        if let topicsUnavailableReason { return .sessionsOnly(topicsUnavailableReason) }
        guard isRemote, !isConnected else { return .live }
        // The badge has always shown its spinner at once while the App Window connects.
        return terminalMessage == nil ? .connecting(isSlow: true) : .unreachable
    }

    /// Every shown Environment with its Host state, the App Window's own too, in the order of the Environment menu, as
    /// the header's status button lists them (ADR 0141). Nil while only one is shown: the header shows the Environment
    /// badge of today.
    var shownStates: [CardEnvironment]? {
        guard !shownEnvironments.isEmpty else { return nil }
        let names = [CardEnvironment.localName] + remoteEnvironments.map(\.name)
        let all = [ownCardEnvironment] + shownEnvironments.map(CardEnvironment.init)
        return all.sorted { (names.firstIndex(of: $0.name) ?? names.count) < (names.firstIndex(of: $1.name) ?? names.count) }
    }

    /// The Environment menu's rows (ADR 0144): Local, then each Remote Environment of the Config, each with its show
    /// switch, and its Host state while it is shown.
    var environmentMenu: [EnvironmentMenuRow] {
        let states = Dictionary(([ownCardEnvironment] + shownEnvironments.map(CardEnvironment.init)).map { ($0.isLocal ? nil : $0.name, $0.state) },
                                uniquingKeysWith: { first, _ in first })
        let names: [String?] = [nil] + remoteEnvironments.map(\.name)
        return names.map { name in
            EnvironmentMenuRow(name: name, state: isShown(name) ? states[name] ?? .connecting(isSlow: false) : nil,
                               canToggle: canToggleShown(name))
        }
    }

    /// Whether Try now can reach `environment` again: another shown Environment that is not live.
    func canTryAgain(_ environment: CardEnvironment) -> Bool {
        shownEnvironments.contains { $0.name == environment.name && !$0.state.isLive }
    }

    /// Reads another shown Environment again through its link, and starts its Host Server again when none ran.
    func tryAgain(_ environment: CardEnvironment) {
        shownEnvironments.first { $0.name == environment.name }?.tryAgain()
    }

    func repairHost(_ environment: CardEnvironment) {
        guard started, !isShuttingDown, !isTransitioning,
              let shown = shownEnvironments.first(where: { $0.name == environment.name }),
              let repair = shown.state.repair else { return }
        switch repair {
        case .signIn:
            attachesOwnClient = true
            visit(shown, arrivingAt: nil)
        case .config:
            configStore.openInEditor()
        }
    }

    /// The shown Environments other than the App Window's own, whose cards the one Board lists too (ADR 0141).
    private(set) var shownEnvironments: [ShownEnvironment] = []

    /// The Environments that this App Window shows, nil for Local, in the Environment menu's order, as the app last gave
    /// them (ADR 0158). Nil until it gives them: the store then shows only its own.
    private(set) var environmentsToShow: [RemoteEnvironment?]?
    /// Turns the show switch of an Environment, nil for Local, in this App Window: the app keeps its switches.
    @ObservationIgnored var onToggleShown: ((String?) -> Void)?

    /// Shows `environments` and hides every other. A Location on an Environment that `environments` leaves out goes to
    /// the first other shown one.
    func showEnvironments(_ environments: [RemoteEnvironment?]) {
        if started { choosingLaunchTopic = false }
        guard !environments.isEmpty else { return }
        if environmentsToShow != environments { environmentsToShow = environments }
        showWanted()
    }

    /// The Environment menu's show switch of the Environment `name`, nil for Local.
    func toggleShown(_ name: String?) {
        guard !isShuttingDown, canToggleShown(name) else { return }
        onToggleShown?(name)
    }

    func isShown(_ name: String?) -> Bool {
        (environmentsToShow ?? [activeEnvironment]).contains { $0?.name == name }
    }

    /// The last shown Environment cannot be hidden.
    func canToggleShown(_ name: String?) -> Bool {
        !isShown(name) || (environmentsToShow ?? [activeEnvironment]).count > 1
    }

    /// Shows and hides Environments until the store shows `environmentsToShow`. One whose Config changed is hidden and
    /// shown again with its new Config: a link never changes target. The store starts and ends a transition first.
    private func showWanted() {
        guard let wanted = environmentsToShow, started, !isShuttingDown, !isTransitioning else { return }
        for shown in shownEnvironments where !wanted.contains(shown.environment) { hide(shown.environment) }
        for environment in wanted where environment?.name != activeEnvironment?.name
            && !shownEnvironments.contains(where: { $0.environment == environment }) {
            let shown = ShownEnvironment(environment: environment, link: links.link(for: environment), scheduler: scheduler, configStore: configStore)
            shownEnvironments.append(shown)
            startShowing(shown, connecting: true)
        }
        if !wanted.contains(where: { $0?.name == activeEnvironment?.name }) { hide(activeEnvironment) }
    }

    private func startShowing(_ shown: ShownEnvironment, connecting: Bool) {
        shown.onContentsChange = { [weak self] in self?.placeChosenOrder() }
        shown.start(connecting: connecting)
    }

    /// Takes the cards of `environment` off the Board, retires its link and closes its Terminal. When it is the
    /// Location's Environment, the Location goes first to the first other shown Environment, where its Client is.
    private func hide(_ environment: RemoteEnvironment?) {
        if environment == activeEnvironment, let other = shownEnvironments.first { visit(other, arrivingAt: nil) }
        guard let index = shownEnvironments.firstIndex(where: { $0.environment == environment }) else { return }
        let shown = shownEnvironments.remove(at: index)
        chosenOrder = nil
        heldOrders?[shown.name] = nil
        retire(shown)
        holdOrder()
    }

    /// The contents of each other shown Environment, by its name, as they were when the order hold began (ADR 0141).
    /// While it holds, the one Board shows their cards in that order, so a card that a Host moves does not shift the
    /// Hints, the peek or a drag under the user. Names and marks apply at once. Nil while nothing holds.
    private var heldOrders: [String: TopicContents]?

    /// A drag of a card or of the Bench line runs in the Sidebar, from the press to the end of the glide.
    var isDraggingCard = false {
        didSet { if isDraggingCard != oldValue { holdOrder() } }
    }

    /// The order of the other shown Environments holds while a card key's modifiers are down, the Sidebar peek is open,
    /// or a drag runs; at their end, what came meanwhile applies. With one Environment shown nothing holds.
    private var holdsOrder: Bool {
        guard !shownEnvironments.isEmpty else { return false }
        if isDraggingCard || sidebarPeek != .closed { return true }
        let modifiers = hintHold.modifiers
        return !modifiers.isEmpty && config.keybinds.triggers.contains { action, triggers in
            guard case .card? = action.quickSwitchSelection else { return false }
            return triggers.contains { $0.modifiers == modifiers }
        }
    }

    /// Starts or ends the order hold as `holdsOrder` says.
    func holdOrder() {
        if !holdsOrder {
            if heldOrders != nil {
                heldOrders = nil
                placeChosenOrder()
            }
        } else if heldOrders == nil {
            heldOrders = Dictionary(shownEnvironments.map { ($0.name, $0.contents) }, uniquingKeysWith: { first, _ in first })
        }
    }

    private func retire(_ shown: ShownEnvironment) {
        shown.stop()
        links.retire(shown.link, flushing: [], edits: takeTabEdits(of: shown.environment), closingSurface: { shown.terminal?.close() })
    }

    var sidebarFormatContexts: SidebarFormatContexts { sidebarFormatsCache.value }
    @ObservationIgnored private lazy var sidebarFormatsCache = ObservedCache { [unowned self] in
        SidebarFormatContexts(model: board, windows: windows, panes: panes, agents: agents,
                              branches: topicBranches, records: records, boardSessions: boardSessions, sessionPaths: sessionPaths,
                              tabCounts: Dictionary(windows.map { ($0.id, tabCount(for: $0)) },
                                                    uniquingKeysWith: { first, _ in first }),
                              isOnThisMac: link.isOnThisMac, features: link.features, config: config)
    }

    func sidebarWindowRow(_ window: TmuxWindow) -> SidebarFormats.WindowRowContent {
        config.sidebar.formats.windowRow(in: sidebarFormatContexts.windows[window.id] ?? .init(), mode: board.mode)
    }

    func sidebarText(_ object: SidebarFormats.Object, context: SidebarFormat.Context?) -> SidebarFormats.Text {
        config.sidebar.formats.text(for: object, in: context ?? .init(), mode: board.mode)
    }

    /// Whether Show Bench or Hide Bench has something to do: the Bench has a card to show, or it shows and can hide. The
    /// Bench line shows also above an empty Bench, so the user can drag it, and then there is nothing to show.
    var canToggleBench: Bool {
        guard let shown = board.isBenchShown else { return false }
        return shown || !board.cut.below.isEmpty
    }

    /// Shows or hides the Bench, while the Board has one. On the rail an open peek stays as it is: a hover peek still
    /// closes when the pointer leaves. With no peek open, the Bench opens in a pinned peek.
    func toggleBench() {
        guard board.isBenchShown != nil else { return }
        benchPeek = nil
        if sidebarRail {
            peekBenchShown.toggle()
            if sidebarPeek == .closed { sidebarPeek = .pinned }
        } else {
            fullBenchShown.toggle()
        }
    }

    var presentsBench: Bool {
        board.isBenchShown == true && (!sidebarRailShown || sidebarPeek != .closed)
    }

    /// Show Bench and Hide Bench. Hide Bench closes a pinned peek, which Show Bench opened, and keeps any other peek open.
    func toggleBenchPresentation() {
        if sidebarRailShown && presentsBench && sidebarPeek == .pinned {
            sidebarPeek = .closed
        } else {
            toggleBench()
        }
    }

    /// Choose Unbenched needs a card that is not Pinned. In Sessions mode too: the Bench line is in the Board, which
    /// both modes share.
    var canChooseUnbenched: Bool {
        link.features.contains(.topics) && link.features.contains(.benchLine) && !changingTopic && board.topicsEnabled && board.rows.contains { !$0.isPinned }
    }

    /// The check step of Choose Unbenched, with the cards above the Bench line checked: of each shown Environment, above
    /// its own line.
    func presentChooseUnbenched(keepingHistory: Bool = false) {
        guard canChooseUnbenched else { return }
        let draft = CheckDraft(action: .chooseUnbenched, checked: board.unbenchedChoice.above)
        palette.begin(.check(draft), keepingHistory: keepingHistory)
    }

    /// A card that Choose Unbenched put above its Environment's line, which waits to take its place on the one Board.
    struct ChosenCard: Equatable {
        /// The id of its item on the one Board.
        let id: String
        let environment: String
        let card: BoardCardID
    }

    /// What Choose Unbenched across Hosts has sent and waits for (ADR 0141). Each Host puts its chosen cards above its
    /// line with keys of its own, so the cards of two Hosts are in the chosen order only when each of them has a new key
    /// on the one scale: the Mac gives them as soon as every Environment shows its chosen cards (`placeChosenOrder`).
    /// A later Choose Unbenched, hiding an Environment or a failed request ends the wait.
    struct ChosenOrder: Equatable {
        /// In the chosen order.
        let cards: [ChosenCard]
        /// The Environments, by name, that have not answered their request yet.
        var requested: Set<String>
    }

    @ObservationIgnored var chosenOrder: ChosenOrder?

    /// Choose Unbenched goes through the Topic service, as `muxify topic choose-unbenched` does. While more than one
    /// Environment is shown, each gets one request with its own chosen cards in the chosen order; an Environment with
    /// none of them sends its cards above the line below it (Raise the line to the top), when it has any. The cards of
    /// two Hosts take their places on the one Board when each Host shows the result (`placeChosenOrder`).
    func chooseUnbenched(_ ids: [String]) {
        chosenOrder = nil
        let items = board.unbenchedChoice.listed
        let chosen = ids.compactMap { id in items.first { $0.id == id } }
        guard let cards = board.oneBoardCards else {
            perform(EnvironmentRequest(.chooseUnbenched(chosen.compactMap { $0.boardCard.flatMap { Self.ref(of: $0.card) } })))
            return
        }
        let ownName = environmentName
        let aboveLine = Set(cards.above.compactMap { $0.boardCard.map { $0.environment ?? ownName } })
        let taken = chosen.compactMap { item in item.boardCard.map { ChosenCard(id: item.id, environment: $0.environment ?? ownName, card: $0.card) } }
        func request(of environment: String, features: EnvironmentFeatures) -> EnvironmentRequest? {
            guard features.contains(.topics), features.contains(.benchLine) else { return nil }
            let refs = taken.filter { $0.environment == environment }.compactMap { Self.ref(of: $0.card) }
            if !refs.isEmpty { return EnvironmentRequest(.chooseUnbenched(refs)) }
            return aboveLine.contains(environment) ? EnvironmentRequest(.moveBenchLine(.top)) : nil
        }
        let own = request(of: ownName, features: link.features)
        let others = shownEnvironments.compactMap { shown in request(of: shown.name, features: shown.link.features).map { (shown, $0) } }
        let requested = Set(others.map(\.0.name) + (own == nil ? [] : [ownName]))
        // A Host that cannot take its request keeps its cards above its line, so the one Board would never show the
        // chosen cards alone: then there is no wait, and no later change of that Host sends a put_card.
        let waits = Set(taken.map(\.environment)).union(aboveLine).isSubset(of: requested)
        chosenOrder = waits ? ChosenOrder(cards: taken, requested: requested) : nil
        if let own {
            guard perform(own) else { chosenOrder = nil; return }
        } else {
            palette.close()
        }
        for (shown, request) in others {
            run(request, on: shown) { [weak self] in
                self?.chosenOrder?.requested.remove(shown.name)
                self?.placeChosenOrder()
            }
        }
    }

    /// Gives the cards of Choose Unbenched their places on the one Board, once every Environment has answered and shows
    /// exactly its chosen cards above its own line: `put_card` goes to each card's own Environment, for the cards
    /// whose keys do not have the chosen order yet. Then the wait ends. Called when the contents of an Environment or an
    /// answer come.
    private func placeChosenOrder() {
        guard let order = chosenOrder, order.requested.isEmpty, heldOrders == nil, let placement = board.placing(chosen: order.cards.map(\.id)) else { return }
        guard case .ready(let puts) = placement else { return }
        chosenOrder = nil
        for put in puts {
            guard let card = order.cards.first(where: { $0.id == put.id }), let target = Self.target(of: card.card) else { continue }
            let request = EnvironmentRequest(.putCard(key: put.key), target: target)
            if let shown = shownEnvironments.first(where: { $0.name == card.environment }) {
                run(request, on: shown)
            } else {
                enqueueTopicRequest(request)
            }
        }
    }

    /// The card of the Location while it is above the Bench line and the Bench has a card for Replace from Bench to put in its place.
    /// In Sessions mode too: the Bench line is in the Board, which both modes share.
    private var replaceableCard: TopicGroupID? {
        guard link.features.contains(.topics), !changingTopic, board.topicsEnabled, let active = board.activeTopic else { return nil }
        let cards = board.cut
        return !cards.below.isEmpty && cards.above.contains { $0.id == active } ? active : nil
    }

    var canReplaceFromBench: Bool { replaceableCard != nil }

    func presentReplaceFromBench(keepingHistory: Bool = false) {
        guard let card = replaceableCard else { return }
        palette.begin(.replaceFromBench(card), keepingHistory: keepingHistory)
    }

    /// Replace from Bench goes through the Topic service, as `muxify topic replace-from-bench` does. Then the Location
    /// goes to the card that came above the line; the command line leaves the Location, as its other order verbs do.
    func replaceFromBench(_ card: TopicGroupID, with benched: TopicGroupID) {
        guard let target = card.listID.flatMap(Self.target(of:)), let ref = benched.listID.flatMap(Self.ref(of:)) else { return }
        perform(EnvironmentRequest(.replaceFromBench(with: ref), target: target), presenting: .goTo(benched))
    }

    /// Going to a Settled Topic opens its group, so the Sidebar shows it; leaving the group closes it.
    func updateTopicSelection() {
        let model = board
        var groups = topicGroups
        groups.follow(model)
        if groups != topicGroups { topicGroups = groups }
        var selection = topicSelection
        selection.select(windowID: selectedWindowID, activeTopic: model.activeTopic)
        // This runs on each refresh. An unchanged write still notifies every reader of `topics`.
        if selection != topicSelection { topicSelection = selection }
    }

    /// The Windows of the last read, each with no Session activity: that is in `sessionActivity`.
    private(set) var windows: [TmuxWindow] = []
    /// Apart from `windows`, so that typing in a Session builds no Board.
    private(set) var sessionActivity = SessionActivity()
    /// `windows` with the activity of their Sessions, for what puts them in order by activity.
    var windowsWithActivity: [TmuxWindow] { windows.withActivity(sessionActivity) }
    /// Agents reporting through their Pane's options (ADR 0004), in tmux order.
    private(set) var agents: [Agent] = []
    private(set) var panes: [TmuxPane] = []
    private(set) var serverRunning = true
    private var router = Router()
    @ObservationIgnored private var choosingLaunchTopic = true
    var location: Location? { router.location }
    var selectedWindowID: String? { location?.windowID?.rawValue }
    /// A page shows in the Terminal's place: an Empty Topic page.
    var showsPage: Bool {
        guard let location else { return false }
        return location.windowID == nil
    }

    /// What the window title names: the Location's Session.
    var locationTitle: String? {
        selectedWindow?.sessionName
    }

    /// The Sidebar follows the Router. The Header and Browser stay with the visible Panes.
    private struct PresentedWindow {
        let window: TmuxWindow
        let windows: [TmuxWindow]
        let strip: HeaderTopicStrip?
        let environment: RemoteEnvironment?
        let browser: Browser
        let head: String?
        let gitOpen: Bool
        let gitAvailable: Bool
    }

    private var outgoing: PresentedWindow?
    var waitingForPanes: Bool { outgoing != nil }
    private var visibleContent: PresentedWindow? {
        if let outgoing { return outgoing }
        guard let window = selectedWindow else { return nil }
        return PresentedWindow(window: window, windows: windows, strip: headerTopicStrip,
                               environment: activeEnvironment, browser: browser(for: window.id),
                               head: head(of: window.path), gitOpen: currentGitView?.isOpen == true, gitAvailable: gitViewRefusal == nil)
    }
    var presentedGitOpen: Bool { outgoing?.gitOpen ?? (currentGitView?.isOpen == true) }
    var presentedGitAvailable: Bool { outgoing?.gitAvailable ?? (gitViewRefusal == nil) }
    var presentedHead: String? {
        if let outgoing { return outgoing.head }
        return selectedWindow.flatMap { head(of: $0.path) }
    }
    var presentedWindow: TmuxWindow? { outgoing?.window ?? selectedWindow }
    var presentedWindows: [TmuxWindow] { outgoing?.windows ?? windows }
    var presentedStrip: HeaderTopicStrip? {
        if let outgoing { return outgoing.strip }
        return headerTopicStrip
    }
    var presentedBrowser: Browser? { outgoing?.browser ?? currentBrowser }
    var presentedLayout: PanelLayout { presentedBrowser?.layout ?? PanelLayout() }
    var presentedEnvironment: RemoteEnvironment? {
        if let outgoing { return outgoing.environment }
        return activeEnvironment
    }

    private func revealWindow() {
        guard let previous = outgoing else { return }
        outgoing = nil
        if browsers[previous.window.id] !== previous.browser { previous.browser.tearDown() }
        terminalHost.reveal()
        syncChatView()
        if !isShuttingDown, activeChatPane != nil || currentGitView?.isOpen == true { moveFocusIntoWindow() }
    }

    private func locationChanged(from old: Location?) {
        rememberSelection()
        recordVisit()
        updateTopicSelection()
        syncChatView()
        let previousID = old?.windowID?.rawValue
        guard selectedWindowID != previousID else { return }
        SwitchPace.moved(now: scheduler.now)
        // A Window starts in its Terminal, as moveFocusIntoWindow gives it, not in the side the last Window used.
        lastFocus = nil
        paneFinder.close()
        let previous = previousID.flatMap { gitViews[$0] }
        let coveredWindow = previous?.isOpen == true
        previous?.suspend()
        if let gitView = selectedWindowID.flatMap({ gitViews[$0] }), gitView.isOpen {
            gitView.resume()
        } else if coveredWindow || activeChatPane != nil {
            moveFocusIntoWindow()
        }
    }

    /// The Terminal that the last attach made, live or with its process ended; nil before an attach and after a close.
    private(set) var terminal: (any Terminal)?
    /// Makes the Terminal of each attach.
    @ObservationIgnored private let terminals: Terminals
    /// The tty of the Terminal's Client.
    private var terminalTTY: String? { terminal?.ttyName }
    /// Whether a Terminal is there, live or with its process ended.
    var hasTerminalView: Bool { terminal != nil }
    /// Whether a Terminal runs its Client.
    private var terminalRuns: Bool { terminal.map { !$0.processExited } ?? false }
    private(set) var terminalMessage: String?
    private(set) var activeEnvironment: RemoteEnvironment?
    private(set) var environmentStatus = "Local"
    private(set) var isConnected = false
    /// True only after a successful inventory, never inferred from an SSH error.
    private(set) var hasNoSessions = false
    var remoteEnvironments: [RemoteEnvironment] { configStore.config.remoteEnvironments }
    /// A Remote Environment's own Config, as last read without a syntax
    /// error; nil when that machine has none (ADR 0010). Filled only from the link's `config` events.
    private(set) var remoteConfig: LoadedConfig?
    var remoteProblemsDismissed = false
    /// The Config this App Window runs with: its Remote Environment's own when that machine has one, else the local
    /// Config. While more than one Environment is shown, the App Window runs with the local Config, and takes from the
    /// Location's Host only what names folders there (ADR 0142).
    var config: Config {
        guard let host = remoteConfig?.config else { return configStore.config }
        return shownEnvironments.isEmpty ? host : configStore.config.withFolders(of: host)
    }
    /// From the last look at `sessions.paths` on the Environment's machine.
    let palette: CommandPalette
    let pills: Pills
    /// Find in Pane, over the Terminal of the current Window.
    let paneFinder = PaneFinder()
    let hintHold: HintHold
    var isRemote: Bool { activeEnvironment != nil }
    var environmentName: String { activeEnvironment?.name ?? "Local" }
    /// The Ghostty theme's colors; the header and sidebar follow them.
    private(set) var theme: TerminalTheme?
    /// Whether this is the key App Window, whose Listener writes the Colour Reports (ADR 0098). Every App Window keeps
    /// its Listener for events; `AppWindows` moves this with focus.
    private(set) var writesColourReports = false
    /// Set when another screen took the Window that the Terminal shows (ADR 0098): the Terminal's next key or click
    /// writes its colours. The Terminal reads it on every key, so it is a plain Boolean that Observation does not track.
    @ObservationIgnored private var isWindowTaken = false
    /// The Window that another screen took, as the Listener named it last.
    @ObservationIgnored private var takenWindow: String?
    /// The Terminal's last key or click, and the last tmux command of Muxify's that can change the focus: a focus
    /// change within `ownFocusChangeDelay` after either is this Mac's user's.
    @ObservationIgnored private var lastTerminalInput = Date.distantPast
    @ObservationIgnored private var lastFocusCommand = Date.distantPast
    static let ownFocusChangeDelay: TimeInterval = 0.5

    /// The Sidebar mode the user picked. `BoardModel.mode` is the one shown, because the Config can turn a mode off.
    var sidebarMode: SidebarMode {
        didSet {
            defaults.set(sidebarMode.rawValue, forKey: "sidebarWorkView")
            if sidebarMode != oldValue {
                if sidebarMode == .sessions { settleSessionsList() }
                DiagnosticsInput.countUserAction(\.sidebarSwitches)
                receivePeekInput(.reset)
                if !sidebarRail { sidebarPeek = .closed }
            }
        }
    }
    /// The open Session cards, by name (names survive tmux server restarts, ids don't). Sessions mode and the
    /// No Topic card in the Board view share them, so a card opened in either is open in both.
    var openSessionCards: Set<String> {
        didSet { defaults.set(Array(openSessionCards), forKey: "expandedSessions") }
    }
    var sidebarVisible: Bool {
        didSet {
            defaults.set(sidebarVisible, forKey: "sidebarVisible")
            if !sidebarVisible { sidebarPeek = .closed }
        }
    }
    /// Use Sidebar Rail for the Sidebar mode that the user chose; each mode keeps its own value.
    var sidebarRail: Bool { sidebarRails[chosenShownMode] }
    private var sidebarRails: SidebarRails {
        didSet { if !sidebarRail { sidebarPeek = .closed } }
    }
    var sidebarPeek: SidebarPeek = .closed {
        didSet {
            holdOrder()
            guard sidebarPeek == .closed && oldValue != .closed else { return }
            closePeekPanel?()
            // Each write tells the Board to build again, also when the value stays the same.
            if peekBenchShown { peekBenchShown = false }
            if benchPeek != nil { benchPeek = nil }
        }
    }
    /// Takes the peek panel off the screen at once. Without it, the panel goes only in the next SwiftUI update of the
    /// rail, which comes after the update of the whole Sidebar.
    @ObservationIgnored var closePeekPanel: (() -> Void)?
    @ObservationIgnored private var peekGesture = PeekGesture()
    /// Seconds since the last key down that macOS saw in any app, also one that it used itself, such as ⌃→ for Spaces.
    /// Nil until the key monitor is on, so tests see only the keys they send.
    @ObservationIgnored var systemKeyDownAge: () -> TimeInterval? = { nil }
    /// The sidebar's two sections, shown or hidden from the View menu.
    var sessionsVisible: Bool {
        didSet {
            defaults.set(sessionsVisible, forKey: "sessionsVisible")
            if !sessionsVisible { receivePeekInput(.reset) }
        }
    }
    private var showAgents: ShowAgents
    /// Show Agents for the Sidebar mode shown now; each mode keeps its own value.
    var agentsVisible: Bool {
        get { configStore.config.sidebar.agents[shownSidebarMode] ?? showAgents[shownSidebarMode] }
        set { showAgents[shownSidebarMode] = newValue }
    }
    /// The Sidebar mode on screen. Reads only the Config and `sidebarMode`, so a menu that shows it is not
    /// rebuilt on every tmux refresh, as it would be through `topics`.
    var shownSidebarMode: SidebarMode { shownMode(chosen: chosenSidebarMode) }
    /// The Sidebar mode that the user chose, as the Config allows it. The held peek does not change it, so the rail
    /// that the held peek opened from stays.
    private var chosenShownMode: SidebarMode { shownMode(chosen: sidebarMode) }
    /// Keep the chosen width while the Host connects. Only a Sessions-only link forces the Sessions layout.
    private var showsBoardLayout: Bool { link.awaitingHostServer || link.features.contains(.topics) }
    private func shownMode(chosen: SidebarMode) -> SidebarMode {
        var sidebar = configStore.config.sidebar
        if !showsBoardLayout { sidebar.board = false }
        return sidebar.shownMode(chosen: chosen)
    }
    /// The held peek shows the Board in both modes, and its keys go to the Board's cards. It reads the peek only in
    /// Sessions mode, so that in Board mode the Board is not built again each time the peek opens and closes.
    private var chosenSidebarMode: SidebarMode {
        sidebarMode == .board || !sidebarPeek.showsHeldBoard ? sidebarMode : .board
    }
    /// Whether this App Window has a Board to show.
    private var boardAvailable: Bool {
        configStore.config.sidebar.board && link.features.contains(.topics)
    }
    /// One value for both Sidebar modes, off until the user turns it on.
    var panesVisible: Bool {
        get { configStore.config.sidebar.panes ?? showPanes }
        set { showPanes = newValue }
    }
    private var showPanes: Bool {
        didSet { defaults.set(showPanes, forKey: "panesVisible") }
    }

    var selectedWindow: TmuxWindow? {
        guard let selectedWindowID else { return nil }
        return windows.first { $0.id == selectedWindowID }
    }

    var sessions: [SessionGroup] { SessionGroup.groups(of: windows) }

    /// The cards of the Sidebar's Sessions mode: the Sessions of the Location's Environment, or while more than one
    /// Environment is shown, the Sessions of every one of them as one list by activity, in an order that stays while
    /// the list is on screen (ADR 0143).
    var sessionsList: [SessionsListItem] { sessionsListCache.value }
    @ObservationIgnored private lazy var sessionsListCache = ObservedCache { [unowned self] in buildSessionsList() }
    /// The order that the one list of Sessions keeps until it settles again.
    @ObservationIgnored private var frozenSessions: OneSessionList.Frozen?
    /// Changes each time the one list of Sessions settles.
    private var sessionsListSettles = 0

    private func buildSessionsList() -> [SessionsListItem] {
        _ = sessionsListSettles
        guard !shownEnvironments.isEmpty else {
            frozenSessions = nil
            return sessions.map(SessionsListItem.session)
        }
        let own = SessionsList.Part(environment: ownCardEnvironment, rank: environmentRank(activeEnvironment),
                                    sessions: SessionGroup.groups(of: windowsWithActivity),
                                    isOwn: true, awaitsSessions: windows.isEmpty && !hasNoSessions)
        let others = shownEnvironments.map { shown in
            SessionsList.Part(environment: CardEnvironment(shown), rank: environmentRank(shown.environment),
                              sessions: SessionGroup.groups(of: shown.windowsWithActivity), isOwn: false, awaitsSessions: shown.awaitsSessions)
        }
        return SessionsList.build([own] + others, frozen: &frozenSessions)
    }

    /// The one list of Sessions comes on screen: it sorts by activity again (ADR 0143).
    private func settleSessionsList() {
        guard !shownEnvironments.isEmpty else { return }
        frozenSessions = nil
        sessionsListSettles &+= 1
    }

    /// A press or a card key on a card of the Sessions list that is not the Location's Environment's.
    func goToEnvironmentSession(_ id: String) {
        if case .environmentSession(let session)? = sessionsList.first(where: { $0.id == id }) { go(to: session) }
    }

    @ObservationIgnored let terminalHost = TerminalHostView()
    @ObservationIgnored let configStore: ConfigStore
    @ObservationIgnored private var browsers: [String: Browser] = [:]
    /// By Environment name; nil is Local. A shown Environment keeps its own while the user visits another.
    @ObservationIgnored private var tabSyncs: [String?: TabSync] = [:]
    /// The read that had started when each Window's Browser was made. A read that started before that lists the Windows
    /// tmux had then, so it can leave out the Window of a Browser that an agent's `open` made for a new Window meanwhile.
    @ObservationIgnored private var browserMadeAfterRead: [String: Int] = [:]
    @ObservationIgnored private var topicSnapshots: [String: TmuxSnapshot] = [:]
    @ObservationIgnored private var rememberedTopics: [String: TopicRecord] = [:]
    @ObservationIgnored private var memoryServerID: String?
    @ObservationIgnored private var topicPersistWork: [String: Scheduled] = [:]
    /// The Topics whose remembered Sessions are being written now.
    @ObservationIgnored private var persistingTopics: Set<String> = []
    /// Each Window's Git View, made when it first opens and kept while the
    /// Window lives. Observed, for the sidebar's Git View icons.
    private var gitViews: [String: GitView] = [:]
    /// Each Pane's Chat View, made when a shown Window first has the Pane offer it, and kept while the Pane lives.
    @ObservationIgnored private var chatViews: [PaneID: ChatView] = [:]
    /// The view each Pane shows. Observed: the Terminal's place, the header and the View menu read it.
    private var paneViews = PaneViews()
    /// Where the pointer is over the Terminal's place, from its top left; nil while it is elsewhere.
    var pointerInTerminal: CGPoint?
    /// Where the Chat Views go; nil while the Panes' places are not known, and then the active Pane's covers all.
    private var chatFrames: PaneFrames?
    /// The Window and the Terminal's grid that `chatFrames` is for, and the wait for tmux to lay out a new grid.
    @ObservationIgnored private var chatFramesWindow: String?
    @ObservationIgnored private var chatFramesGrid: TerminalGrid?
    @ObservationIgnored private var chatFramesWait: (grid: TerminalGrid?, end: Scheduled)?
    /// The active Pane and its view at the last `syncChatView`, which is how it sees a change.
    @ObservationIgnored private var lastActivePlace: ActivePlace?
    /// Where the Pane controls and the bars are that float on the Panes: a click there is no click on the Pane under them.
    @ObservationIgnored var paneOverlays: [String: CGRect] = [:]
    /// Where the banner of Config problems is in the App Window, from its top left, while it shows. It can lie over Panes.
    @ObservationIgnored var configBanner: CGRect?
    /// A click went to the Terminal on no Pane while a Chat View takes the keys, so Focus goes back after it.
    @ObservationIgnored private var clickedBesideChat = false
    /// The Git Views' Copied commits, by repository: shared by every Window in any Worktree of it.
    @ObservationIgnored private let copiedCommits = CopiedCommits()
    /// What the Git Views of each Environment last read, shared by every App Window: this one's use its Environment's.
    @ObservationIgnored private let gitReads: GitReadCaches
    @ObservationIgnored private var persistWork: [String: Scheduled] = [:]
    /// Keep changes dirty until tmux confirms the write, including commands
    /// already submitted when a window closes. Never flush unchanged Browsers
    /// over newer state saved by another App Window.
    @ObservationIgnored private var dirtyBrowsers: [String: UUID] = [:]
    /// Windows whose `@muxify_open` we consumed and are clearing.
    @ObservationIgnored private var consumingOpen = Set<String>()
    /// The Panes whose waiting start this App Window is typing, so a read before tmux clears the option types it once.
    @ObservationIgnored private var startingPanes = Set<String>()
    @ObservationIgnored private var rememberedWindowID: String?
    @ObservationIgnored private var clientTTY: String?
    @ObservationIgnored private var lastStartedRead = 0
    /// Sessions a SessionPath row is creating, by directory, until a snapshot lists them or a few seconds pass.
    @ObservationIgnored private var pendingOpenings: [Folder: (name: String, deadline: Date)] = [:]
    /// The 1 s read, for a link that does not publish its changes.
    @ObservationIgnored private var timer: Scheduled?
    /// Whether the store polls a link that does not publish its changes: once started, not in a store test.
    @ObservationIgnored private var pollsWhenNeeded = false
    /// A change arrived while a Topic change or a read of the Agents held reads back. Nothing polls a link that
    /// publishes its changes, so the read follows once they finish.
    @ObservationIgnored private var refreshDeferred = false
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var isRefreshing = false
    /// Something changed while a snapshot was in flight; take another one.
    @ObservationIgnored private var refreshAgain = false
    /// The link's read that came with the change that asked for `refreshAgain`, for the read again to take.
    @ObservationIgnored private var readAgain: EnvironmentPublisher.SessionsRead?
    /// When the last read that the store took started. A read of the link's that started before it shows the server
    /// as it was before that read, so the store drops it, and the read numbers stay in the order the reads started.
    @ObservationIgnored private var lastTakenReadStart: ContinuousClock.Instant?
    /// Each Pane's `@muxify_agent_status` in the last snapshot, or as the last Read change wrote it, to catch changes.
    @ObservationIgnored private var agentStatuses: [String: String] = [:]
    @ObservationIgnored private var activationObserver: Any?
    @ObservationIgnored private var deactivationObserver: Any?
    @ObservationIgnored private var started = false
    /// The one way to the Active Environment's machine: `links` makes it when the Environment is chosen, and retires it
    /// when it changes. Its facts are always there; its commands go only while `isLinked`.
    private(set) var link: EnvironmentLink
    /// Where this App Window's links come from and go back to, which the app owns.
    @ObservationIgnored private let links: AppWindowLinks
    /// Whether the link connected, so commands may go through it.
    @ObservationIgnored private var isLinked = false
    @ObservationIgnored private var linkSubscription: EnvironmentSubscription?
    @ObservationIgnored private var generation = UUID()
    /// What the link was last told of `ui.status_line`, so a Config change elsewhere tells it nothing.
    @ObservationIgnored private var toldHidesStatusLine: Bool?
    /// Why this attachment shows Sessions only, once its Host Server could not run; nil until then.
    private(set) var topicsUnavailableReason: HostServerUnavailable?
    /// When the Host Server stopped during this attachment, to count 3 within 60 s.
    @ObservationIgnored private var serverStops: [Date] = []
    /// The clock of the store and of the models it makes: the system's, or a test's VirtualScheduler.
    @ObservationIgnored let scheduler: any Scheduler
    private var isTransitioning = false
    @ObservationIgnored private var reconnectWork: Scheduled?
    @ObservationIgnored private var reconnectAttempt = 0
    /// The Session of the Terminal's Client at the last read that found it, so its exit can tell a closed Session from a detach.
    @ObservationIgnored private var clientSessionID: String?
    /// A read found that Session gone while the server still ran: it ended, and tmux did not stop with it. Or the
    /// server stopped with it: the Local Client exited with 0, as tmux's Client does when its Session ends.
    @ObservationIgnored private var clientSessionEnded = false
    /// The last read started before a Local Client exited.
    @ObservationIgnored private var exitedAfterRead: Int?
    /// The exit status of the Local Client that exited last: 0 when its Session ended or it detached, 1 when the
    /// server was killed.
    @ObservationIgnored private var clientExitStatus: Int?
    @ObservationIgnored private var attachmentTarget: Target?
    @ObservationIgnored private var attachmentReadsOnArrival = false
    @ObservationIgnored private var pendingAttachment: Router.IntentID?
    @ObservationIgnored private var picksLatestSession = true
    /// The next attach runs tmux's own Client, also with native Panes on.
    @ObservationIgnored private var attachesOwnClient = false
    /// Start a Session… on a Remote Environment with no Session: the connection starts it. Used by one attachment.
    @ObservationIgnored private var startingSession: RemoteSSH.NewSession?
    @ObservationIgnored private var serverID: String?
    @ObservationIgnored private(set) var homeDirectory = NSHomeDirectory()
    /// Where the Remote Environment's Config is, or would be.
    private var remoteConfigPath: String?
    /// The next `config` event looks for the SessionPaths with the Config it brings, even when its `sessions` section
    /// did not change: after connecting, and when a Command Palette opened.
    @ObservationIgnored private var findsSessionPathsOnConfig = false
    @ObservationIgnored private var isShuttingDown = false
    @ObservationIgnored var onNewAppWindow: (() -> Void)?
    @ObservationIgnored var onOpenSettings: (() -> Void)?
    @ObservationIgnored var onOpenPermissions: (() -> Void)?
    @ObservationIgnored var onCloseAppWindow: (() -> Void)?
    @ObservationIgnored var shouldConsumeOpenRequests: (() -> Bool)?
    /// Starts serving Browser commands for the server whose socket it gets, and returns the path to publish.
    @ObservationIgnored var serveBrowserAgent: ((_ tmuxSocket: String) -> String?)?
    /// Whether this store wrote `BrowserAgentChannel.option`, so its connection removes it when it retires.
    @ObservationIgnored private var publishedBrowserSocket = false
    /// Answers a Browser command that a program on the Host sent through this App Window's Host Server (ADR 0091),
    /// with this store's Browsers. Nil while nothing serves Browser commands.
    @ObservationIgnored var serveBrowserRequest: ((BrowserAgentRequest) async -> BrowserAgentReply)?
    /// Brings this App Window to the front, after a program on the Host asked it to show something.
    @ObservationIgnored var onBringToFront: (() -> Void)?
    #if DEBUG
    @ObservationIgnored private var gitDemoObserver: NSObjectProtocol?
    #endif

    /// Browser History of this Mac, for the Browsers of this App Window.
    let browserHistory: BrowserHistory
    /// Where this store keeps the view state it remembers across launches: the Sidebar mode, the open Session
    /// cards and what the Sidebar shows. The app passes `.standard`; a test, a suite of its own.
    @ObservationIgnored private let defaults: UserDefaults

    /// `links` makes the link to each Active Environment and retires it. A store test passes links that answer a fake.
    init(configStore: ConfigStore, environment: RemoteEnvironment? = nil, browserHistory: BrowserHistory = .shared,
         defaults: UserDefaults = .standard, visitStore: VisitStore, gitReads: GitReadCaches = GitReadCaches(),
         scheduler: any Scheduler = SystemScheduler.shared, terminals: Terminals = .ghostty, links: AppWindowLinks) {
        self.scheduler = scheduler
        self.terminals = terminals
        palette = CommandPalette(scheduler: scheduler)
        pills = Pills(scheduler: scheduler)
        hintHold = HintHold(scheduler: scheduler)
        self.configStore = configStore
        self.gitReads = gitReads
        self.links = links
        link = links.link(for: environment)
        self.browserHistory = browserHistory
        self.defaults = defaults
        self.visitStore = visitStore
        commandRunStore = CommandRunStore(paths: visitStore.paths)
        LegacyVisits.move(from: defaults, to: visitStore)
        visits = VisitLog(times: (try? visitStore.times(environment: environment?.name)) ?? [:])
        sidebarMode = SidebarMode(rawValue: defaults.string(forKey: "sidebarWorkView") ?? "") ?? .board
        openSessionCards = Set(defaults.stringArray(forKey: "expandedSessions") ?? [])
        sidebarRails = SidebarRails(defaults: defaults)
        sidebarVisible = defaults.object(forKey: "sidebarVisible") as? Bool ?? true
        sessionsVisible = defaults.object(forKey: "sessionsVisible") as? Bool ?? true
        showAgents = ShowAgents(defaults: defaults)
        showPanes = defaults.bool(forKey: "panesVisible")
        activeEnvironment = environment
        palette.store = self
        #if DEBUG
        observeGitDemoRequests()
        #endif
        // Browser state used to be kept here, keyed by window id; it now lives
        // on the tmux Windows (ADR 0003).
        defaults.removeObject(forKey: "browserURLs")
        defaults.removeObject(forKey: "browserVisible")
        // Replaced by browserShare, so the Browser scales with the window.
        defaults.removeObject(forKey: "browserWidth")
    }

    func start() {
        guard !started, !isShuttingDown else { return }
        started = true
        theme = terminals.theme()
        if let failure = terminals.failure() {
            terminalMessage = failure
            return
        }
        installKeyMonitor()
        terminalHost.onFirstResponderChange = { [weak self] in self?.readFocusedPanel() }
        terminalHost.onPointerMove = { [weak self] in self?.pointerInTerminal = $0 }
        // A turn later, when the Terminal has its new size.
        terminalHost.onResize = { [weak self] in DispatchQueue.main.async { self?.syncChatView() } }
        connectPaneFinder()
        // Coming back to Muxify reads the Agents in the Window on screen.
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated {
            guard let self else { return }
            self.readActiveTopicOnEntry()
            self.settleSessionsList()
            self.refresh()
        } }
        deactivationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.stopReadingTerminal() } }
        startConnection()
        pollsWhenNeeded = true
        startPolling()
        showWanted()
    }

    /// Reads the server every second, unless the link publishes its changes itself.
    private func startPolling() {
        timer?.cancel()
        timer = nil
        guard pollsWhenNeeded, !link.publishesChanges else { return }
        timer = scheduler.every(.seconds(1)) { [weak self] in self?.refresh() }
    }

    /// For store tests: starts using the link, without the terminal, the key monitor or the poll.
    func startLinkForTesting() {
        guard !started, !isShuttingDown else { return }
        started = true
        connectPaneFinder()
        startConnection()
        showWanted()
    }

    /// Find in Pane runs its searches on this store's Environment, in the selected Window, with `ui.find_colors`.
    private func connectPaneFinder() {
        paneFinder.view = { [weak self] command, completion in self?.sendView(command, completion: completion) ?? false }
        paneFinder.surfaceSearch = { [weak self] in
            (self?.terminal as? NativePanes).map { panes in { panes.search($0) } }
        }
        paneFinder.windowID = { [weak self] in self?.selectedWindowID }
        paneFinder.styles = { [weak self] in self?.findStyles ?? PaneSearch.Styles(match: "", current: "") }
    }

    // MARK: - Environments

    func reconcileEnvironments() {
        guard let activeEnvironment else { return }
        let next = remoteEnvironments.first { $0.name == activeEnvironment.name }
        if next != activeEnvironment { transition(to: next) }
    }

    /// Reconnect after transport/config changes. A visit of another shown Environment swaps links instead (ADR 0142).
    private func transition(to next: RemoteEnvironment?, target: Target? = nil, picksLatestSession: Bool = true,
                            newSession: RemoteSSH.NewSession? = nil, readsOnArrival: Bool = false) {
        guard !isShuttingDown else { return }
        receiveHintInput(.reset)
        // A link never changes target: the new Environment gets a new one. A link made by a transition that is still
        // waiting for the old one's cleanup never connected, so it is dropped.
        choosingLaunchTopic = false
        let oldLink = link, oldEnvironment = activeEnvironment
        enter(next, through: links.link(for: next))
        attachmentTarget = target
        attachmentReadsOnArrival = readsOnArrival
        self.picksLatestSession = picksLatestSession
        startingSession = newSession
        environmentStatus = next == nil ? "Switching to Local" : "Connecting to \(next!.name)…"
        guard !isTransitioning else { return }
        isTransitioning = true
        let oldTerminal = terminal
        let flush = pendingBrowserCommands
        // The same Environment's next link sends them.
        let edits = next?.name == oldEnvironment?.name ? [] : takeTabEdits(of: oldEnvironment)
        tabSync.stop()
        oldLink.stopListening()
        linkSubscription?.cancel()
        linkSubscription = nil
        isLinked = false
        terminal = nil
        terminalHost.show(nil)
        let request = next?.name == oldEnvironment?.name ? router.intent : nil
        clearServerState()
        // A Host that did not answer is tried again, and what the user asked to see there stays wanted.
        if case .request(let request, _)? = request { route(.request(request, at: scheduler.now)) }
        links.retire(oldLink, flushing: flush, edits: edits, closingSurface: { oldTerminal?.close() }) { [weak self] in
            guard let self else { return }
            self.isTransitioning = false
            guard self.started, !self.isShuttingDown else { return }
            self.startConnection()
            self.showWanted()
        }
    }

    /// Makes `next` the Active Environment, reached through `link`: a new link, or the link of a visited Environment.
    /// What the App Window knew of the last Environment's machine goes.
    private func enter(_ next: RemoteEnvironment?, through link: EnvironmentLink) {
        // The new link may reach another server: what this App Window's Git Views read through the old one goes.
        gitReads.cache(for: activeEnvironment?.name).drop(readBy: ObjectIdentifier(self))
        if next != activeEnvironment {
            remoteConfig = nil
            remoteConfigPath = nil
            sessionPaths = []
            visits = VisitLog(times: storedVisits(of: next))
        }
        findsSessionPathsOnConfig = false
        activeEnvironment = next
        attachmentTarget = nil
        attachmentReadsOnArrival = false
        picksLatestSession = true
        startingSession = nil
        arrival = nil
        generation = UUID()
        // The next attachment tries the Host Server again.
        topicsUnavailableReason = nil
        serverStops = []
        self.link = link
        startPolling()
        attachmentStatusID = UUID()
        attachmentStatus = nil
        reconnectWork?.cancel()
        reconnectWork = nil
        isConnected = false
        terminalMessage = nil
    }

    /// Starts using the link. The link of a visited Environment is connected already, and a Terminal that still runs
    /// its Client needs no attach (ADR 0142).
    private func startConnection(connected: Bool = false, destination: WindowID? = nil, target: Target? = nil) {
        guard !isTransitioning else { return }
        if !connected {
            do { try link.connect() }
            catch {
                terminalMessage = String(describing: error)
                environmentStatus = "Could not start \(environmentName)"
                return
            }
        }
        subscribeToLink()
        if link.isOnThisMac {
            refreshSessionPaths()
            if Tmux.binary == nil {
                if waitingForPanes {
                    revealWindow()
                    terminalHost.show(terminal)
                }
                terminalMessage = "tmux was not found. Install it with `brew install tmux`."
                environmentStatus = "Local tmux was not found"
                return
            }
        }
        isLinked = true
        if let destination {
            route(.go(.window(destination), readsOnArrival: true), target: target, reconnectIfNeeded: false)
        }
        if !link.isOnThisMac {
            environmentStatus = "Connecting to \(environmentName)…"
            // A good read connects the attachment that the visit kept.
            if terminalRuns || destination != nil { refresh(); return }
            route(.attach(attachmentTarget.flatMap { WindowID(rawValue: $0.windowID) }, readsOnArrival: attachmentReadsOnArrival),
                  target: attachmentTarget, reconnectIfNeeded: false)
        } else {
            environmentStatus = "Local"
            isConnected = true
            refresh(attachIfNeeded: true)
        }
    }

    /// Every event belongs to the link that sent it, never to one that replaced it.
    private func subscribeToLink() {
        let current = generation
        reportColours()
        toldHidesStatusLine = nil
        followStatusLineSetting()
        linkSubscription = link.subscribe { [weak self] event in
            guard let self, self.generation == current else { return }
            self.receive(event)
        }
        link.serveHostRequests { [weak self] request in
            guard let self, self.generation == current else { return nil }
            return await self.serveHostRequest(request)
        }
        updateOpenConsumer()
    }

    /// What a program on the Host asked this App Window through its Host Server (ADR 0091): a Browser command, served
    /// by this store's Browsers, or a view verb's `select`, which shows the target as `muxify://select` does locally.
    private func serveHostRequest(_ request: MacRequest) async -> BrowserAgentReply? {
        switch request {
        case .browser(let browser):
            guard let serveBrowserRequest else { return nil }
            return await serveBrowserRequest(browser)
        case .select(let select):
            self.select(select)
            onBringToFront?()
            return .done
        case .ask:
            // The link asks it in the Git View whose network command it belongs to.
            return nil
        }
    }

    /// Tells the link whether this App Window consumes `@muxify_open` now, which on a Host decides whose Host Server
    /// `@muxify_browser_socket` names. Called on each read, and when another App Window takes focus.
    func updateOpenConsumer() {
        link.setOpenConsumer(shouldConsumeOpenRequests?() ?? true)
    }

    /// "Topics are unavailable on <Environment>: <reason>.", once this attachment shows Sessions only.
    var topicsUnavailableNote: String? {
        topicsUnavailableReason.map { "Topics are unavailable on \(environmentName): \($0.reason)." }
    }

    /// The Host Server stopped while the master lives: it starts again on a new channel, until it has stopped 3
    /// times within 60 s.
    private func serverStopped(lastLine: String) {
        let time = scheduler.now
        serverStops = serverStops.filter { time.timeIntervalSince($0) < 60 } + [time]
        if serverStops.count >= 3 {
            fallBack(.stoppedRepeatedly(lastLine))
        } else {
            link.restartServer()
        }
    }

    /// Shows Sessions only until the next attachment: the link's Sessions-only link takes over the same master and
    /// attach, without `retire`, and `generation` drops what the Host link still sends. Nothing retries it.
    private func fallBack(_ reason: HostServerUnavailable) {
        topicsUnavailableReason = reason
        Diagnostics.report("Host Server: \(environmentName): Sessions only: \(reason.reason)")
        guard let next = links.sessionsOnlyLink(replacing: link) else { return }
        generation = UUID()
        // The new generation drops the completions of the reads and commands still out, which would end these and the
        // Router's intents; the next read finds the Client where it is.
        isRefreshing = false
        refreshAgain = false
        readAgain = nil
        pendingReads = 0
        readSnapshotPending = false
        pendingReadNavigations.removeAll()
        route(.serverChanged)
        linkSubscription?.cancel()
        linkSubscription = nil
        link = next
        records = []
        benchLine = nil
        boardSessions = []
        subscribeToLink()
        startPolling()
        refresh()
        gitLinkChanged()
    }

    private func clearServerState(keeping browser: Browser? = nil) {
        persistWork.values.forEach { $0.cancel() }
        persistWork.removeAll()
        dirtyBrowsers.removeAll()
        for value in browsers.values where value !== browser { value.tearDown() }
        browsers.removeAll()
        removeGitViews()
        removeChatViews()
        repositoryFacts.removeAll()
        consumingOpen.removeAll()
        startingPanes.removeAll()
        agentStatuses.removeAll()
        readVisits = AgentReadVisits()
        readWindowID = nil
        clientSessionID = nil
        clientSessionEnded = false
        exitedAfterRead = nil
        clientExitStatus = nil
        readGeneration += 1
        pendingReads = 0
        pendingReadNavigations.removeAll()
        pendingAttachment = nil
        readSnapshotPending = false
        windows = []
        sessionActivity = [:]
        agents = []
        palette.close()
        route(.serverChanged)
        topicSelection = TopicSelection()
        hasNoSessions = false
        rememberedWindowID = nil
        clientTTY = nil
        serverID = nil
        isRefreshing = false
        refreshAgain = false
        readAgain = nil
        refreshDeferred = false
        serverRunning = false
        homeDirectory = NSHomeDirectory()
    }

    /// Called before AppKit commits to quitting. Snapshot UI-owned Browser
    /// state here, then wait asynchronously for every owned transport to close.
    func shutdown(completion: @escaping () -> Void) {
        receiveHintInput(.reset)
        guard !isShuttingDown else { links.whenRetired(completion); return }
        isShuttingDown = true
        revealWindow()
        started = false
        pollsWhenNeeded = false
        generation = UUID()
        timer?.cancel()
        timer = nil
        removeGitViews()
        removeChatViews()
        reconnectWork?.cancel()
        reconnectWork = nil
        persistWork.values.forEach { $0.cancel() }
        persistWork.removeAll()
        link.stopListening()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        activationObserver = nil
        if let deactivationObserver { NotificationCenter.default.removeObserver(deactivationObserver) }
        deactivationObserver = nil
        let oldLink = link
        let oldTerminal = terminal
        let flush = pendingBrowserCommands
        let edits = takeTabEdits(of: activeEnvironment)
        browsers.values.forEach { $0.tearDown() }
        browsers.removeAll()
        dirtyBrowsers.removeAll()
        linkSubscription?.cancel()
        linkSubscription = nil
        isLinked = false
        terminal = nil
        terminalHost.show(nil)
        links.retire(oldLink, flushing: flush, edits: edits, closingSurface: { oldTerminal?.close() })
        shownEnvironments.forEach(retire)
        shownEnvironments.removeAll()
        links.whenRetired(completion)
    }

    /// Sends a command through the link. Its reply belongs to the link that sent it, never to whatever
    /// Environment happens to be selected when it finishes: a reply from a retired link is dropped, and so is one whose
    /// task was cancelled.
    @discardableResult
    private func send<T>(_ command: @escaping @MainActor (EnvironmentLink) async throws -> T,
                         completion: @escaping (Result<T, Error>) -> Void) -> Task<Void, Never> {
        let link = self.link, current = generation
        return Task { [weak self] in
            let result: Result<T, Error>
            do { result = .success(try await command(link)) } catch { result = .failure(error) }
            guard let self, self.generation == current, !Task.isCancelled else { return }
            completion(result)
        }
    }

    /// Sends one of the App Window's own tmux commands through the link. False when it cannot send one now.
    @discardableResult
    private func sendView(_ command: ViewCommand, completion: ((Result<String, Error>) -> Void)? = nil) -> Bool {
        guard isLinked, !isTransitioning, link.isOnThisMac || isConnected else { return false }
        if Self.changesFocus(command) { lastFocusCommand = scheduler.now }
        send({ try await $0.view(command) }) { [weak self] result in
            self?.lastWrite = .now
            if case .failure(let error) = result {
                Diagnostics.report("tmux command failed: \(error)")
                if case .splitPane = command, case EnvironmentLinkError.refused(let reason) = error {
                    self?.showAlert("Could not confirm the split", reason)
                }
            }
            completion?(result)
        }
        return true
    }

    /// What the link says: its Topic records, a whole read, or a change to read again.
    private func receive(_ event: EnvironmentEvent) {
        switch event {
        case .topics(let contents):
            guard records != contents.records || benchLine != contents.benchLine || boardSessions != contents.boardSessions else { return }
            if records != contents.records { records = contents.records }
            if benchLine != contents.benchLine { benchLine = contents.benchLine }
            if boardSessions != contents.boardSessions { boardSessions = contents.boardSessions }
            // A page whose Topic is gone leaves now, not at the next change in tmux.
            route(.topicsChanged)
            placeChosenOrder()
        case .snapshot(let snapshot):
            lastStartedRead += 1
            accept(snapshot, readNumber: lastStartedRead, attachIfNeeded: false, branches: topicBranches)
        case .changed(let read):
            // Resolve switches against a fresh inventory. A close also moves the Client
            // to a Window tmux chose; the Router follows it once the read lists it.
            refresh(taking: read)
        case .unreachable(let error):
            readFailed(error)
        case .featuresChanged:
            // What the window offers reads `link.features`: its readers update with the link.
            withMutation(keyPath: \.link) {}
            dirtyBrowsers.keys.forEach(persistWindow)
            startPolling()
            refresh()
            gitLinkChanged()
            chatViews.values.forEach { $0.linkChanged() }
            syncChatView()
        case .serverStopped(let lastLine):
            serverStopped(lastLine: lastLine)
        case .serverUnavailable(let reason):
            fallBack(reason)
        case .config(let config):
            apply(config)
        case .focusChanged(let window):
            focusChanged(in: window)
        case .windowTaken(let window):
            markTaken(window)
        }
    }

    // MARK: - Polling

    /// `read`, the link's read that found a change, stands in for the read when one can start now. When the store wrote
    /// after that read started, the read may not show the write, and the store reads again itself.
    func refresh(attachIfNeeded: Bool = false, taking read: EnvironmentPublisher.SessionsRead? = nil) {
        guard isLinked, !isTransitioning else { return }
        // A read older than the last one taken asks for nothing: that read showed what it found.
        if let read, !read.startedAfter(lastTakenReadStart) { return }
        guard !changingTopic, pendingReads == 0 else {
            refreshDeferred = true
            return
        }
        refreshDeferred = false
        // A closed remote master cannot be polled. Its foreground owner reports
        // a final snapshot; a new attachment owns all subsequent operations.
        guard link.isOnThisMac || terminal != nil else { return }
        guard !isRefreshing else {
            // The read again takes the link's read only while no request since the last read wants one of its own.
            if !refreshAgain || readAgain != nil { readAgain = read }
            refreshAgain = true
            return
        }
        isRefreshing = true
        lastStartedRead += 1
        let readNumber = lastStartedRead
        let current = generation
        let topicGeneration = topicEditGeneration
        let readGeneration = self.readGeneration
        let records = self.records
        // The branches are read from HEAD files on this Mac.
        let onThisMac = link.isOnThisMac
        let commandLines = paneCommandLines
        let link = self.link
        Task { [weak self] in
            let result: Result<TmuxSnapshot, Error>
            let started = read?.started ?? .now
            if let read {
                result = .success(read.snapshot)
            } else {
                do { result = .success(try await link.snapshot(updating: commandLines)) } catch { result = .failure(error) }
            }
            let snapshot = try? result.get()
            let paths = (snapshot?.windows.map(\.sessionPath) ?? []) + (snapshot?.panes.map(\.path) ?? [])
            let branches = !onThisMac ? TopicBranches() : await Task.detached(priority: .userInitiated) {
                TopicBranches(records: records, paths: paths.map(Folder.local)) { try? String(contentsOfFile: $0, encoding: .utf8) }
            }.value
            guard let self, self.generation == current, self.link.isOnThisMac || self.terminal != nil else { return }
            self.isRefreshing = false
            switch result {
            case .success(let snapshot):
                guard topicGeneration == self.topicEditGeneration, readGeneration == self.readGeneration, !self.changingTopic,
                      read.map({ $0.started > self.lastWrite }) ?? true else {
                    self.refresh()
                    return
                }
                guard read?.startedAfter(self.lastTakenReadStart) ?? true else { break }
                self.lastTakenReadStart = started
                self.accept(snapshot, readNumber: readNumber, attachIfNeeded: attachIfNeeded, branches: branches)
            case .failure(let error):
                self.readFailed(error)
            }
            if self.refreshAgain {
                self.refreshAgain = false
                let read = self.readAgain
                self.readAgain = nil
                self.refresh(taking: read)
            }
        }
    }

    /// A read of the server that failed, by the store or by its link.
    private func readFailed(_ error: Error) {
        isConnected = false
        memoryServerID = nil
        if error as? TmuxError != .notReady {
            environmentStatus = "Waiting for \(environmentName): \(error)"
        }
    }

    /// The read that a change asked for while reads were held back.
    private func refreshIfDeferred() {
        guard refreshDeferred, !changingTopic, pendingReads == 0 else { return }
        refresh()
    }

    /// A good read: the connection state it proves, then what it lists.
    private func accept(_ snapshot: TmuxSnapshot, readNumber: Int, attachIfNeeded: Bool, branches: TopicBranches) {
        if !link.isOnThisMac {
            let connecting = !isConnected
            clientTTY = snapshot.ownClientTTY
            homeDirectory = snapshot.homeDirectory ?? homeDirectory
            isConnected = true
            // The SessionPaths are looked for too, so Start a Session… lists them once no Session is left.
            if connecting {
                renewRequest()
                reloadEnvironmentConfig(findingSessionPaths: true)
                // Native Panes can already have started the server when the SSH master opened.
                if !link.publishesChanges, topicsUnavailableReason == nil {
                    link.installHostCLI(environmentName: environmentName)
                }
            }
            environmentStatus = "Connected to \(environmentName)"
            reconnectAttempt = 0
            terminalMessage = nil
        } else if !isConnected {
            // A failed read while tmux starts marks a Local Environment disconnected; a good one ends that.
            isConnected = true
        }
        if topicBranches != branches { topicBranches = branches }
        paneCommandLines = snapshot.commandLines
        apply(snapshot, readNumber: readNumber, attachIfNeeded: attachIfNeeded)
    }

    private func apply(_ snapshot: TmuxSnapshot, readNumber: Int, attachIfNeeded: Bool) {
        if let serverID, let next = snapshot.serverID, serverID != next {
            clearServerState()
            clientTTY = snapshot.ownClientTTY
            homeDirectory = snapshot.homeDirectory ?? NSHomeDirectory()
        }
        serverID = snapshot.serverID
        if link.isOnThisMac {
            // The server ID is `#{pid}:#{start_time}`.
            ProcessGroupSources.setLocalTmuxServer(snapshot.serverRunning ? snapshot.serverID.flatMap { pid_t($0.prefix { $0 != ":" }) } : nil)
        }
        if serverRunning, !snapshot.serverRunning {
            browsers.values.forEach { $0.tearDown() }
            browsers.removeAll()
            removeGitViews()
            removeChatViews()
            persistWork.values.forEach { $0.cancel() }
            persistWork.removeAll()
            dirtyBrowsers.removeAll()
        }
        if !changingTopic { rememberTopics(in: snapshot) }
        let unresolvedSelectedWindowID = selectedWindow == nil ? selectedWindowID : nil
        let read = snapshot.windows.splitActivity
        if windows != read.windows { windows = read.windows }
        tabSync.read(snapshot, through: link)
        if sessionActivity != read.activity { sessionActivity = read.activity }
        let now = scheduler.now
        pendingOpenings = pendingOpenings.filter { _, opening in
            now < opening.deadline && !snapshot.windows.contains { $0.sessionName == opening.name }
        }
        hasNoSessions = snapshot.windows.isEmpty
        reopenDormantTopicsAtLaunch()
        let agents = Agent.list(panes: snapshot.panes, windows: snapshot.windows, ordered: false)
        if self.agents != agents { self.agents = agents }
        if panes != snapshot.panes {
            AgentStatusChange.list(from: panes, to: snapshot.panes).forEach { Diagnostics.write($0.text) }
            panes = snapshot.panes
        }
        readSnapshotPending = false
        if topicSnapshotPending {
            topicSnapshotPending = false
            DispatchQueue.main.async { [weak self] in self?.drainTopicRequests() }
        }
        if serverRunning != snapshot.serverRunning { serverRunning = snapshot.serverRunning }
        let ownTTY = clientTTY ?? (link.isOnThisMac ? terminalTTY : nil)
        if link.isOnThisMac, terminalRuns {
            link.updateLocalClient(snapshot.clients.first { $0.name == ownTTY })
        }
        if case .request(.topic, _)? = router.intent { link.reloadTopics() }
        let launchTopic = firstLaunchTopic()
        if case .environmentCard(let card) = launchTopic {
            go(to: card)
            return
        }
        var facts = routingFacts(snapshot: snapshot, allowAttach: attachIfNeeded)
        if choosingLaunchTopic, chosenShownMode == .board, terminal is NativePanes {
            facts.ownClientWindow = nil
        }
        let attached = facts.ownClientWindow != nil && terminalRuns ? pendingAttachment : nil
        if let attached {
            pendingAttachment = nil
            route(.commandFinished(attached, .success, lastStartedRead: lastStartedRead), facts: facts)
        }
        if case .card(let row) = launchTopic, let target = facts.entryWindows[row.id], target != location?.windowID {
            route(.go(.window(target)), facts: facts)
        } else {
            route(.read(readNumber), facts: facts)
        }
        // The Router ends the attach on a read that starts after this one, as it does after each command.
        if attached != nil { refresh() }
        readWindowID = facts.ownClientWindow?.rawValue
        if let session = windows.first(where: { $0.id == readWindowID })?.sessionID {
            clientSessionID = session
            clientSessionEnded = false
        } else if let session = clientSessionID, snapshot.serverRunning, !windows.contains(where: { $0.sessionID == session }) {
            clientSessionEnded = true
        } else if clientSessionID != nil, !snapshot.serverRunning, !hasTerminalView, let clientExitStatus {
            // tmux exits with its last Session, and nothing keeps it running; a detach leaves the server running.
            // The Client's own exit decides: 0 after its Session ended, 1 after kill-server. A read taken while
            // kill-server ran can list the server with no Session left and mark the Session ended, and Muxify then
            // quit as after the last Session.
            clientSessionEnded = clientExitStatus == 0
        }
        if isTransitioning { return }
        if let arrival, pendingAttachment == nil, terminalRuns {
            self.arrival = nil
            switch arrival {
            case .card(let id): goToTopic(id)
            case .session(let id): goToSession(id)
            case .window(let id, let session): switchClient(to: Target(sessionID: session, windowID: id.rawValue, path: nil))
            }
        }
        updateTopicSelection()
        syncChatView()
        if let unresolvedSelectedWindowID, selectedWindow?.id == unresolvedSelectedWindowID {
            moveFocusIntoWindow()
        }
        recordVisit()
        startWaitingPanes(snapshot.panes)
        consumeOpenRequests()
        publishBrowserSocket(snapshot)
        updateOpenConsumer()
        _ = updateUnread(snapshot.panes)

        // A link that publishes its changes keeps its Listener itself; the store starts the others' while a Session
        // runs. The Listener makes no Session, so it ends with the server.
        if !link.publishesChanges, snapshot.serverRunning, !windows.isEmpty, isConnected, isLinked, !link.isListening {
            link.startListening()
        }

        if snapshot.serverRunning {
            let live = Set(windows.map(\.id))
            for id in browsers.keys where !live.contains(id) && browserMadeAfterRead[id, default: 0] < readNumber {
                browsers[id]?.tearDown()
                browsers[id] = nil
                browserMadeAfterRead[id] = nil
                dirtyBrowsers[id] = nil
                persistWork.removeValue(forKey: id)?.cancel()
            }
            tabSync.keep(only: live.union(browsers.keys))
            for id in gitViews.keys where !live.contains(id) {
                gitViews.removeValue(forKey: id)?.close()
            }
            let livePanes = Set(panes.map(\.id))
            for id in chatViews.keys where !livePanes.contains(id.rawValue) {
                chatViews.removeValue(forKey: id)?.unfollow()
            }
            paneViews.keep(only: livePanes)
        }

        if let exitedAfterRead, readNumber > exitedAfterRead {
            self.exitedAfterRead = nil
            if !hasTerminalView { _ = followEndedSession() }
        }
    }

    /// A Host may list tmux before it sends its Board. Only the first Board read can choose the
    /// launch Window. Later reads and reconnects must leave the user's choice alone.
    private func firstLaunchTopic() -> BoardModel.ListItem? {
        guard isLinked, choosingLaunchTopic, !link.awaitingHostServer else { return nil }
        choosingLaunchTopic = false
        guard chosenShownMode == .board else { return nil }
        return board.itemsAboveBenchLine.first { item in
            switch item {
            case .card(let row):
                if case .topic = row.id { return !row.windows.isEmpty }
            case .environmentCard(let card):
                if case .topic = card.card { return card.state == .live && card.windowCount > 0 }
            case .benchLine, .noTopicSession: break
            }
            return false
        }
    }

    /// The current window of the most recently used Session.
    private static func initialWindow(in windows: [TmuxWindow]) -> TmuxWindow? {
        windows.filter(\.isActive).max { $0.sessionActivity < $1.sessionActivity } ?? windows.first
    }

    /// Stored server-wide in tmux rather than in preferences, so it can't
    /// outlive the server and point at a reused window id.
    private func rememberSelection() {
        guard let selectedWindowID, selectedWindowID != rememberedWindowID else { return }
        rememberedWindowID = selectedWindowID
        sendView(.setLastWindow(window: selectedWindowID))
    }

    // MARK: - Terminal

    private struct Target {
        let sessionID: String
        let windowID: String
        let path: String?

        init(_ window: TmuxWindow) {
            self.init(sessionID: window.sessionID, windowID: window.id, path: window.path)
        }

        init(sessionID: String, windowID: String, path: String?) {
            self.sessionID = sessionID
            self.windowID = windowID
            self.path = path
        }

        var tmuxTarget: String { "\(sessionID):\(windowID)" }
    }

    private static let terminalStartFailure = "Could not start the terminal."

    /// A Mac out of pseudo-terminals is a common reason a Terminal can't start, and nothing else says so: the message
    /// names who holds them when use is high, and the log gets the whole census either way.
    private func explainTerminalStartFailure() {
        let current = generation
        DispatchQueue.global(qos: .utility).async {
            let census = PTYCensus.take()
            Diagnostics.report("terminal did not start. \(census.summary)")
            guard census.isHigh else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == current, self.terminalMessage == Self.terminalStartFailure else { return }
                self.terminalMessage = "\(Self.terminalStartFailure) \(census.explanation)"
            }
        }
    }

    /// Starts our tmux client on `target`. With none on this Mac, the user chooses where the first Session starts; a
    /// Remote Environment's connection reports a server with no Session and makes none, unless Start a Session… chose one.
    /// When the Client's Session ends, `no-detach-on-destroy` (tmux 3.6+) moves it to the most recent Session left, so
    /// the Terminal stays; it exits only with the last Session.
    private func attach(to target: Target?, intent: Router.IntentID, picksLatestSession: Bool = true) {
        guard let args = target.map({ ["-u", "attach-session", "-f", "no-detach-on-destroy", "-t", $0.tmuxTarget] })
                ?? (link.isOnThisMac ? nil : []) else {
            route(.commandFinished(intent, .failure, lastStartedRead: lastStartedRead))
            offerStartSession()
            return
        }
        let newSession = startingSession
        startingSession = nil
        let hidesStatusLine = config.statusLine.enabled && link.hidesStatusLineWhenAsked
        // Native Panes draw a Window that there is: before a new Session, and after their source found none, tmux's
        // own Client draws.
        let panes = isLinked && config.nativePanes && newSession == nil && !attachesOwnClient ? nativePanes(showing: target) : nil
        attachesOwnClient = false
        let command = panes == nil ? try? link.terminalCommand(args, target: target?.tmuxTarget, picksLatestSession: picksLatestSession,
                                                               newSession: newSession, hidesStatusLine: hidesStatusLine) : ""
        guard isLinked, let command,
              let view = terminals.make(TerminalLaunch(command: command, workingDirectory: link.isOnThisMac ? target?.path : nil,
                                                     delegate: self, scheduler: scheduler, panes: panes))
        else {
            panes?.source.close()
            if waitingForPanes {
                revealWindow()
                terminalHost.show(terminal)
            }
            terminalMessage = Self.terminalStartFailure
            explainTerminalStartFailure()
            route(.commandFinished(intent, .failure, lastStartedRead: lastStartedRead))
            return
        }
        link.updateLocalClient(nil)
        if let previous = pendingAttachment {
            route(.commandFinished(previous, .failure, lastStartedRead: lastStartedRead))
        }
        pendingAttachment = intent
        exitedAfterRead = nil
        clientExitStatus = nil
        let oldTerminal = terminal
        terminal = view
        oldTerminal?.close()
        clientTTY = nil
        terminalMessage = nil
        hasNoSessions = false
        if let native = view as? NativePanes {
            follow(native)
            terminalHost.show(native, behindCurrent: waitingForPanes)
        } else {
            revealWindow()
            terminalHost.show(view)
        }
        moveFocusIntoWindow()
        let current = generation
        scheduler.after(.milliseconds(400)) { [weak self] in
            guard let self, generation == current else { return }
            refresh()
        }
    }

    /// What a Terminal with native Panes draws `target` from; without one, the last active Window of the server. A
    /// Remote Environment's Windows are not read before its first attach, so tmux then picks one.
    private func nativePanes(showing target: Target?) -> (source: any PaneSource, window: WindowID?)? {
        let window = (target?.windowID ?? Self.initialWindow(in: windowsWithActivity)?.id).flatMap(WindowID.init(rawValue:))
        guard window != nil || !link.isOnThisMac, let source = link.paneSource(scheduler: scheduler) else { return nil }
        return (source, window)
    }

    private func follow(_ native: NativePanes) {
        native.waitsForLaunchTopic = { [weak self] in
            guard let self else { return false }
            return choosingLaunchTopic && chosenShownMode == .board
        }
        native.prepareForAttach()
        native.onReveal = { [weak self, weak native] id in
            guard let self, let native, terminal === native, id == location?.windowID else { return }
            revealWindow()
        }
        native.signIn = { [weak self, weak native] in
            guard let self, let native, terminal === native, let activeEnvironment else { return }
            // The control Client cannot answer an SSH prompt. The regular Terminal can.
            attachesOwnClient = true
            transition(to: activeEnvironment, target: selectedWindow.map(Target.init))
        }
        native.openConfig = { [weak self] in self?.configStore.openInEditor() }
        native.onClientMove = { [weak self] in self?.refresh() }
        native.fontSize = { [weak self] in self?.config.interfaceFontSize ?? InterfaceFontSize() }
        native.inactiveOpacity = { [weak self] in self?.config.inactivePaneOpacity ?? Config().inactivePaneOpacity }
        native.onEnd = { [weak self, weak native] in
            if let self, let native { terminalClosed(native) }
        }
        native.explain = { [weak self] title, value in self?.pills.show(Pill(.explanation, title: title, value: value)) }
        native.onMissing = { [weak self] limit, version in self?.explainLimit(limit, version: version) }
    }

    /// Says what the Host's tmux cannot do, the first time the user comes to it, once for each Environment and version.
    func explainLimit(_ limit: PaneSourceLimits, version: String) {
        let key = "explainedPaneLimits"
        let entry = "\(activeEnvironment?.id ?? "local") \(version) \(limit.rawValue)"
        var explained = defaults.stringArray(forKey: key) ?? []
        guard !explained.contains(entry) else { return }
        explained.append(entry)
        defaults.set(explained, forKey: key)
        let missing: String
        switch limit {
        case .noKeyTables: missing = "Your tmux key bindings need tmux 3.4"
        case .noColourReports: missing = "Programs get the theme's colours from tmux 3.5"
        case .noMenus: missing = "tmux menus need tmux 3.8"
        default: missing = "Floating Panes need tmux 3.8"
        }
        pills.show(Pill(.explanation, title: missing, value: "This server runs \(version)"))
    }

    func reattach() {
        if !link.isOnThisMac { reconnectAttempt = 0; transition(to: activeEnvironment); return }
        guard let target = (selectedWindow ?? Self.initialWindow(in: windowsWithActivity)).map(Target.init) else {
            presentStartSession()
            return
        }
        route(.attach(WindowID(rawValue: target.windowID)), target: target)
    }

    func select(_ window: TmuxWindow, onFailure: ((Error) -> Void)? = nil) {
        guard windows.contains(where: { $0.id == window.id && $0.sourceID == window.sourceID }) else { return }
        guard isLinked, !isTransitioning, link.isOnThisMac || isConnected,
              let id = WindowID(rawValue: window.id) else { return }
        route(.go(.window(id), readsOnArrival: true), onFailure: onFailure)
    }

    /// Ghostty's numbered and last tab actions. Only the selected Session's
    /// Windows participate, in the same order as the Sidebar.
    private func navigateWindows(_ navigation: WindowNavigation) {
        guard let current = selectedWindow else { return }
        let siblings = quickSwitchWindows
        guard let currentIndex = siblings.firstIndex(of: current),
              let targetIndex = navigation.targetIndex(currentIndex: currentIndex, count: siblings.count)
        else { return }
        select(siblings[targetIndex])
    }

    /// `toggle_last_window`. On the Board it is the Window that the Active Topic showed before its current one, which
    /// Muxify keeps because tmux's `last-window` is a Session's, and a Topic has several. With none recorded yet, and
    /// in Sessions mode, it is the current Session's Last Window as tmux marks it. Selecting it makes the Window just
    /// left the Last Window, so the action goes back and forth. Nothing to go back to does nothing.
    private func selectLastWindow() {
        let candidates = quickSwitchWindows
        if board.activeTopicWindows != nil, let topic = board.activeTopic,
           let previous = topicSelection.previousWindowByGroup[topic], previous != selectedWindowID,
           let last = candidates.first(where: { $0.id == previous }) {
            select(last)
            return
        }
        let session = selectedWindow?.sessionID
        if let last = candidates.first(where: { $0.sessionID == session && $0.isLastWindow && $0.id != selectedWindowID }) { select(last) }
    }

    /// Shows what a `muxify://select` URL names (`muxify session open`, `window open`, `topic open`).
    func select(_ request: SelectRequest) {
        route(.request(request, at: scheduler.now))
        if started { refresh() }
    }

    /// Gives a request its whole time again once the Host answers: an SSH connection can take longer than that, and a
    /// Topic's record comes after the first read.
    private func renewRequest() {
        if case .request(let request, _)? = router.intent { route(.request(request, at: scheduler.now)) }
    }

    /// Switches to the Agent's Window with its Pane active. The Pane is
    /// selected first (tmux commands run in order) so the Window shows up
    /// with the Agent already focused.
    func select(_ agent: Agent) {
        guard agents.contains(where: { $0.id == agent.id && $0.sourceID == agent.sourceID }) else { return }
        sendView(.selectPane(target: agent.paneID))
        if let window = windows.first(where: { $0.id == agent.windowID }) {
            select(window)
        } else {
            switchClient(to: Target(sessionID: agent.sessionID, windowID: agent.windowID, path: nil))
        }
    }

    /// Shows the Pane's Window with that Pane active.
    func select(_ pane: BoardModel.PaneRow) {
        sendView(.selectPane(target: pane.pane.id))
        select(pane.window)
    }

    var currentReadTarget: ReadPlan.Place? {
        if case .emptyTopic(.topic(let id)) = location { return .topic(id) }
        return selectedWindow.map { AgentReadScope(window: $0).target }
    }

    private var canWriteAgentRead: Bool {
        isLinked && isConnected && pendingReads == 0 && !readSnapshotPending
    }

    func readDecision(_ change: ReadChange, in target: ReadPlan.Place) -> ReadPlan.Decision {
        let busy = isTransitioning || !pendingReadNavigations.isEmpty || router.intent != nil
            || (isConnected && (pendingReads > 0 || readSnapshotPending))
        return ReadPlan.decide(change, in: target, records: link.features.contains(.topics) ? records : [], agents: agents, windows: windows,
                               busy: busy, agentsWritable: canWriteAgentRead)
    }

    func canChangeRead(_ change: ReadChange, in target: ReadPlan.Place?) -> Bool {
        guard let target, case .change = readDecision(change, in: target) else { return false }
        return true
    }

    /// Mark Read or Mark Unread on a target that a row names. It does what it can, without a Pill.
    func changeRead(_ change: ReadChange, in target: ReadPlan.Place?) {
        guard let target, canChangeRead(change, in: target) else { return }
        applyRead(change, in: target)
    }

    /// The Command, the menu item and the shortcut: Mark Read on the current target. An Explanation Pill says why
    /// nothing changed, or that a Read of the Zoomed Pane left hidden Panes Unread.
    func markCurrentRead() {
        guard let target = currentReadTarget else { return }
        switch readDecision(.read, in: target) {
        case .refused(let refusal):
            if let pill = Pill(readRefusal: refusal, in: target) { pills.show(pill) }
        case .change(_, let hidden):
            applyRead(.read, in: target)
            if hidden > 0 { pills.show(Pill(readOfZoomedPaneLeaving: hidden)) }
        }
    }

    private func applyRead(_ change: ReadChange, in target: ReadPlan.Place) {
        guard let request = target.request(change) else { return }
        let visits = takeUnwrittenVisits()
        // Earlier visits must not clear a later explicit mark, so they go to tmux before the request. They go also
        // when the request cannot start, because `unreadChanges` already counts them as written.
        if !perform(request, before: visits.isEmpty ? [] : [.setAgentUnread(visits)]), !visits.isEmpty { writeUnread(visits) }
    }

    /// The Agent Unread marks of the visits that are not in tmux yet, for a Read change to send first. When Agent
    /// Unread cannot be written now, the visits start over instead.
    func takeUnwrittenVisits() -> [PaneUnread] {
        if canWriteAgentRead { return unreadChanges(panes) }
        readVisits = AgentReadVisits()
        _ = readVisits.consume(showing: shownReadScope, panes: panesInTerminalView, observing: observesTerminal)
        return []
    }

    func readActiveTopicOnEntry() {
        guard NSApp.isActive, terminalHost.window?.isKeyWindow == true,
              case .emptyTopic(.topic(let id)) = location else { return }
        readTopicsOnVisit([id])
    }

    /// A visit writes the Topic Unread here and not through `perform`: visits come with each navigation, and a
    /// request would make the next edit wait until it ends.
    private func readTopicsOnVisit(_ ids: Set<String>) {
        guard !config.notifications.manualRead, link.features.contains(.topics), !isTransitioning, !ids.isEmpty else { return }
        let link = self.link
        Task {
            do {
                try await link.markTopicsRead(ids)
            } catch let failure as TopicFailure {
                showFailedTopicRequest(failure)
            } catch {
                showTopicFailure(error)
            }
        }
    }

    func writeUnread(_ changes: [PaneUnread]) {
        readGeneration += 1
        pendingReads += 1
        readSnapshotPending = true
        sendView(.setAgentUnread(changes)) { [weak self] _ in
            guard let self else { return }
            self.pendingReads -= 1
            self.readGeneration += 1
            self.refresh()
        }
    }

    func stopReadingTerminal() {
        readVisits.hide()
        readGeneration += 1
    }

    func terminalVisibilityChanged() {
        if !panelLayout.shows(.terminal) || currentGitView?.isOpen == true { stopReadingTerminal() }
        refresh()
    }

    private var observesTerminal: Bool {
        NSApp.isActive && terminalHost.window?.isKeyWindow == true
    }

    private var shownReadScope: AgentReadScope? {
        guard !showsPage, panelLayout.shows(.terminal), currentGitView?.isOpen != true,
              activeChatPane == nil || chatFrames != nil, router.intent == nil, pendingReadNavigations.isEmpty,
              selectedWindowID == readWindowID else { return nil }
        return selectedWindow.map(AgentReadScope.init)
    }

    /// A look at the Terminal reads these alone: a Chat View lies over the terminal of its Pane.
    private var panesInTerminalView: [TmuxPane] { panes.filter { !showsChat($0) } }

    var currentReadSummary: String? {
        switch currentReadTarget {
        case .window:
            return selectedWindow.map { "Window: " + $0.displayTitle }
        case .pane(let id):
            return "Zoomed Pane: " + (panes.first { $0.id == id }?.label ?? id)
        case .topic(let id):
            return "Topic: " + (board.titles[id] ?? id)
        default: return nil
        }
    }

    private func unreadChanges(_ panes: [TmuxPane]) -> [PaneUnread] {
        let scope = shownReadScope
        let viewed = observesTerminal ? scope?.paneIDs(in: panesInTerminalView) ?? [] : []
        let entered = readVisits.entries
        let visited = router.intent == nil && pendingReadNavigations.isEmpty
            ? readVisits.consume(showing: scope, panes: panesInTerminalView, observing: observesTerminal) : []
        reportSpentVisits(entered.subtracting(readVisits.entries), to: panes, read: visited)
        var changes: [PaneUnread] = []
        for pane in panes {
            let reading: AgentReading = visited.contains(pane.id) ? .visiting : viewed.contains(pane.id) ? .viewing : .away
            let change = AgentUnread.change(for: pane, previousStatus: agentStatuses[pane.id],
                                            reading: reading, manualRead: config.notifications.manualRead)
            agentStatuses[pane.id] = pane.agentStatus
            if let unread = change { changes.append(PaneUnread(pane: pane.id, unread: unread)) }
        }
        let live = Set(panes.map(\.id))
        agentStatuses = agentStatuses.filter { live.contains($0.key) }
        return changes
    }

    /// A visit counts once, so one that leaves an Agent Unread leaves it so for good: the log says what the read saw.
    private func reportSpentVisits(_ windowIDs: Set<String>, to panes: [TmuxPane], read: Set<String>) {
        let manualRead = config.notifications.manualRead
        let left = panes.filter { windowIDs.contains($0.windowID) && $0.unread && (manualRead || !read.contains($0.id)) }
        guard !left.isEmpty else { return }
        Diagnostics.report("a visit left Agents Unread: \(left.map(\.id)) in \(windowIDs.sorted()), selected \(selectedWindowID ?? "none"), "
            + "Client on \(readWindowID ?? "none"), Terminal shown \(panelLayout.shows(.terminal)), "
            + "Git View open \(currentGitView?.isOpen == true), Chat View \(activeChatPane != nil), manual_read \(manualRead)")
    }

    private func updateUnread(_ panes: [TmuxPane]) -> Bool {
        let changes = unreadChanges(panes)
        guard !changes.isEmpty else { return false }
        writeUnread(changes)
        return true
    }

    private func routingFacts(snapshot: TmuxSnapshot? = nil, allowAttach: Bool = false) -> Router.Facts {
        let groups = Set(board.rows.map(\.id)).union([.noTopic])
        let entries = Dictionary(uniqueKeysWithValues: groups.compactMap { group -> (TopicGroupID, WindowID)? in
            guard let window = entryWindow(of: group), let id = WindowID(rawValue: window.id) else { return nil }
            return (group, id)
        })
        let tty = clientTTY ?? (link.isOnThisMac ? terminalTTY : nil)
        let client = snapshot?.clients.first { $0.name == tty }
        // The Host can still list the old Window after the control Client confirmed the pick.
        let native = terminal as? NativePanes
        let ownWindow: WindowID?
        if let confirmed = native?.confirmedClientWindow, windows.contains(where: { $0.id == confirmed.rawValue }) {
            ownWindow = confirmed
        } else if native?.isSwitching == true, native?.confirmedClientWindow != nil {
            // The new Session may be missing from an older Host inventory.
            ownWindow = nil
        } else {
            ownWindow = client.flatMap { WindowID(rawValue: $0.windowID) }
        }
        return Router.Facts(windows: windows, ownClientWindow: ownWindow,
                            records: records, entryWindows: entries, boardSessions: Set(boardSessions.map(\.id)),
                            hasTerminal: terminalRuns,
                            allowAttach: allowAttach, rememberedWindow: snapshot?.lastWindowID.flatMap(WindowID.init(rawValue:)),
                            initialWindow: Self.initialWindow(in: windowsWithActivity).flatMap { WindowID(rawValue: $0.id) }, now: scheduler.now)
    }

    private func route(_ event: Router.Event, facts: Router.Facts? = nil, target: Target? = nil,
                       reconnectIfNeeded: Bool = true, onFailure: ((Error) -> Void)? = nil) {
        switch event {
        case .go, .request, .result, .settled: choosingLaunchTopic = false
        case .attach, .read, .topicsChanged, .commandFinished, .serverChanged: break
        }
        let old = location
        let facts = facts ?? routingFacts()
        var next = router
        let effects = next.handle(event, facts)
        if next.location != old, next.location?.windowID != nil, terminal is NativePanes, outgoing == nil {
            outgoing = visibleContent
        }
        // Each tmux read routes, and an unchanged write would still build `topics` and the whole Sidebar again.
        if next != router { router = next }
        if old != location {
            if let id = location?.windowID {
                if waitingForPanes {
                    if !panelLayout.shows(.terminal) || selectedWindow?.paneCount == 0 { revealWindow() }
                    if panelLayout.shows(.browser), let tab = currentBrowser?.activeTab, tab.hasPage { _ = tab.webView }
                }
                let switchesClient = effects.contains { effect in
                    if case .switchClient = effect { return true }
                    return false
                }
                if !switchesClient, let native = terminal as? NativePanes {
                    native.show(id)
                    if !native.isSwitching { revealWindow() }
                }
            } else {
                (terminal as? NativePanes)?.cancelSwitch()
                revealWindow()
            }
            locationChanged(from: old)
        }
        for effect in effects {
            switch effect {
            case .visit(let location):
                rememberSelection()
                recordVisit()
                updateTopicSelection()
                if case .emptyTopic(.topic(let id)) = location, old != location { readTopicsOnVisit([id]) }
            case .enterRead(let id):
                readVisits.enter(windowID: id.rawValue)
            case .requestTopic(let group):
                goToTopic(group)
            case .chooseWhereToStart:
                offerStartSession()
            case .switchClient(let id, let intent):
                if let destination = windows.first(where: { $0.id == id.rawValue }).map(Target.init)
                    ?? target.flatMap({ $0.windowID == id.rawValue ? $0 : nil }) {
                    executeSwitch(to: destination, intent: intent, onFailure: onFailure)
                }
            case .attach(let id, let intent):
                let destination = id.flatMap { id in
                    windows.first(where: { $0.id == id.rawValue }).map(Target.init)
                        ?? target.flatMap { $0.windowID == id.rawValue ? $0 : nil }
                }
                if !link.isOnThisMac, !isConnected, reconnectIfNeeded {
                    let readsOnArrival: Bool
                    if case .window(let pending) = router.intent, pending.id == intent {
                        readsOnArrival = pending.readsOnArrival
                    } else {
                        readsOnArrival = false
                    }
                    transition(to: activeEnvironment, target: destination, picksLatestSession: false,
                               readsOnArrival: readsOnArrival)
                } else {
                    attach(to: destination, intent: intent, picksLatestSession: link.isOnThisMac ? true : picksLatestSession)
                }
            }
        }
    }

    private func switchClient(to target: Target, onFailure: ((Error) -> Void)? = nil) {
        guard isLinked, !isTransitioning, link.isOnThisMac || isConnected,
              let id = WindowID(rawValue: target.windowID) else { return }
        route(.go(.window(id), readsOnArrival: true), target: target, onFailure: onFailure)
    }

    private func executeSwitch(to target: Target, intent: Router.IntentID, onFailure: ((Error) -> Void)? = nil) {
        if let native = terminal as? NativePanes, terminalRuns, let id = WindowID(rawValue: target.windowID) {
            lastFocusCommand = scheduler.now
            native.show(id) { [weak self, weak native] success in
                DispatchQueue.main.async {
                    guard let self, let native, self.terminal === native else { return }
                    if success, self.location?.windowID == id {
                        self.clientSessionID = target.sessionID
                        self.clientSessionEnded = false
                    }
                    self.route(.commandFinished(intent, success ? .success : .failure, lastStartedRead: self.lastStartedRead))
                    if !success { onFailure?(TmuxError.cancelled) }
                    self.refresh()
                }
            }
            if !native.isSwitching { revealWindow() }
            moveFocusIntoWindow()
            return
        }
        moveFocusIntoWindow()
        guard terminalRuns, let tty = clientTTY ?? (link.isOnThisMac ? terminalTTY : nil) else {
            if !link.isOnThisMac {
                let readsOnArrival: Bool
                if case .window(let pending) = router.intent, pending.id == intent {
                    readsOnArrival = pending.readsOnArrival
                } else {
                    readsOnArrival = false
                }
                transition(to: activeEnvironment, target: target, picksLatestSession: false,
                           readsOnArrival: readsOnArrival)
            } else {
                attach(to: target, intent: intent)
            }
            return
        }
        clientTTY = tty
        let navigation = UUID()
        pendingReadNavigations.insert(navigation)
        sendView(.switchClient(client: tty, target: target.tmuxTarget)) { [weak self] result in
            guard let self, self.pendingReadNavigations.remove(navigation) != nil else { return }
            switch result {
            case .success:
                // tmux moved the Client there, so a Session that ends before the next read still counts as its own.
                self.clientSessionID = target.sessionID
                self.clientSessionEnded = false
                self.route(.commandFinished(intent, .success, lastStartedRead: self.lastStartedRead))
            case .failure(let error):
                self.route(.commandFinished(intent, .failure, lastStartedRead: self.lastStartedRead))
                onFailure?(error)
            }
            self.refresh()
        }
    }

    var terminalHasFocus: Bool {
        guard let terminal else { return false }
        return (terminal.window?.firstResponder as? NSView)?.isDescendant(of: terminal) == true
    }

    /// `keyFocus` as of the last change of the window's first responder, which SwiftUI cannot observe by itself. Nil
    /// while no view has it.
    private var focusedPanel: PanelLayout.Side?
    /// The side a Focus move goes to, until the first responder changes. The marker hides meanwhile, so it never
    /// shows the side that Focus is leaving.
    private var incomingFocus: PanelLayout.Side?

    /// The holder that had Focus last, for the Focus rule. A palette's field or a sheet's field is not a holder.
    private var lastFocus: FocusHolder?

    func readFocusedPanel() {
        guard let window = terminalHost.window else { return }
        focusedPanel = window.firstResponder is NSView ? keySide : nil
        incomingFocus = nil
        if window.firstResponder is NSView {
            if let holder = focusHolder { lastFocus = holder }
        } else {
            // One turn, so a route or a close that gives Focus somewhere goes first.
            DispatchQueue.main.async { [weak self] in self?.restoreFocus() }
        }
    }

    /// The holder that has Focus now, nil while a palette's field or another view has it.
    private var focusHolder: FocusHolder? {
        guard !palette.isOpen else { return nil }
        if terminalSideHasFocus { return .terminal }
        if currentGitView?.hasKeyFocus == true { return .gitView }
        if chatHasKeyFocus { return .chatView }
        return browserHasFocus ? .browser : nil
    }

    /// The Focus rule (ADR 0065): the App Window itself holds Focus only while nothing takes input, so Focus goes
    /// back to a view when the window is still the first responder a turn after it became one.
    private func restoreFocus() {
        guard let window = terminalHost.window else { return }
        let gap = FocusGap(firstResponderIsView: window.firstResponder is NSView, paletteIsOpen: palette.isOpen,
                           sheetIsOpen: window.attachedSheet != nil || NSApp.modalWindow != nil,
                           showsEmptyPage: showsPage, gitViewIsOpen: currentGitView?.isOpen == true, chatViewIsShown: activeChatPane != nil,
                           layout: panelLayout, lastFocus: lastFocus)
        switch gap.focusToRestore {
        case .terminal?: moveFocus(into: .terminal)
        case .browser?: moveFocus(into: .browser)
        case .gitView?: currentGitView?.takeFocus()
        case .chatView?: activeChatView?.takeFocus()
        case nil: break
        }
    }

    /// Only a move to the other side changes the first responder, which ends the move.
    private func expectFocus(in side: PanelLayout.Side) {
        if focusedPanel != side { incomingFocus = side }
    }

    /// `ui.focus_marker`: the side that shows the marker. None while a side is alone, with no other side to tell it
    /// from, or while a Command Palette has Focus.
    var focusMarkerSide: PanelLayout.Side? {
        guard config.focusMarker, panelLayout.shows(.terminal), panelLayout.shows(.browser), !palette.isOpen,
              incomingFocus == nil else { return nil }
        return focusedPanel
    }

    /// The Terminal or its Find in Pane field has Focus.
    private var terminalSideHasFocus: Bool { terminalHasFocus || paneFinder.findFieldHasFocus }

    /// The current Window's Browser has Focus (its page or omnibox).
    var browserHasFocus: Bool {
        !terminalSideHasFocus && currentGitView?.hasKeyFocus != true && !chatHasKeyFocus && panelLayout.shows(.browser)
    }

    private var focusedSide: PanelLayout.Side { browserHasFocus ? .browser : .terminal }

    /// The side whose keybinds act, nil while the Git View or the Chat View has Focus.
    private var keySide: PanelLayout.Side? { terminalSideHasFocus ? .terminal : browserHasFocus ? .browser : nil }

    /// What the keybinds go by: the side with Focus, or the Chat View. Nil while the Git View has Focus.
    private var keyFocus: KeyFocus? {
        keySide.map(KeyFocus.init) ?? (chatHasKeyFocus ? .chatView : nil)
    }

    func moveFocus(into side: PanelLayout.Side) {
        switch side {
        case .terminal: focusTerminal()
        case .browser: currentBrowser?.requestFocus()
        }
    }

    /// Switching Windows and closing a sheet give Focus back to the Window:
    /// to its Terminal, or to its Browser while the Terminal is hidden.
    func moveFocusIntoWindow() {
        guard !palette.isOpen else { return }
        if waitingForPanes {
            terminal?.takeFocus()
            return
        }
        // The Window's Git View, open over its sides; one just gone to
        // takes Focus once it's on screen.
        if let gitView = selectedWindowID.flatMap({ gitViews[$0] }), gitView.isOpen { return gitView.takeFocus() }
        if activeChatPane != nil { return activeChatView?.takeFocus() ?? () }
        moveFocus(into: panelLayout.shows(.terminal) ? .terminal : .browser)
    }

    /// When a side with Focus disappears, Focus moves to the side still shown.
    private func keepFocusOnScreen() {
        let layout = panelLayout
        if !layout.shows(.terminal), terminalSideHasFocus {
            currentBrowser?.requestFocus()
        } else if !layout.shows(.browser), !terminalSideHasFocus {
            focusTerminal()
        }
    }

    /// Makes the Terminal the first responder. A hidden Terminal never takes Focus.
    func focusTerminal() {
        DispatchQueue.main.async { [weak self] in
            guard let self, panelLayout.shows(.terminal), !palette.isOpen else { return }
            // The active Pane's Chat View lies over the Terminal, so Focus goes to it, not to the Terminal under it.
            if currentGitView?.isOpen != true, activeChatPane != nil { return activeChatView?.takeFocus() ?? () }
            guard let terminal, !showsPage else { return }
            expectFocus(in: .terminal)
            terminal.takeFocus()
        }
    }

    // MARK: - tmux commands

    func newWindow(beside window: TmuxWindow) {
        guard windows.contains(where: { $0.id == window.id && $0.sourceID == window.sourceID }) else { return }
        newWindow(inSession: window.sessionID)
    }

    func newWindow(inSession sessionID: String? = nil) {
        guard let sessionID = sessionID ?? selectedWindow?.sessionID ?? windows.first?.sessionID,
              let sibling = selectedWindow?.sessionID == sessionID ? selectedWindow : windows.first(where: { $0.sessionID == sessionID })
        else {
            newSession()
            return
        }
        guard let window = WindowID(rawValue: sibling.id) else { return }
        perform(EnvironmentRequest(.newWindow(command: nil), target: .window(window)))
    }

    func newSession() {
        let cwd = selectedWindow?.path ?? homeDirectory
        let topic = link.features.contains(.topics) ? records.first { $0.id == selectedWindow?.topicID && $0.settledAt == nil } : nil
        let base = selectedWindow.map { SessionNaming.base(of: $0.sessionName, topic: topic) }
            ?? SessionPath.sessionName((cwd as NSString).lastPathComponent)
        newSession(in: OpenDirectory(directory: Folder(path: cwd, real: folders.folder(cwd).real), name: base), topic: topic?.id)
    }

    /// The Window, or its whole Session with `session`, and its Panes as they are now: what the Kill confirm step
    /// shows the user. It reads tmux and changes nothing.
    func reviewKill(_ window: TmuxWindow, session: Bool, completion: @escaping (Result<(window: TmuxWindow, paneIDs: Set<String>), Error>) -> Void) {
        guard isLinked else { completion(.failure(TmuxError.notReady)); return }
        let current = generation
        let link = self.link
        Task {
            let read: Result<TmuxSnapshot, Error>
            do { read = .success(try await link.snapshot(updating: nil)) } catch { read = .failure(error) }
            let result = await Task.detached { () -> Result<(window: TmuxWindow, paneIDs: Set<String>), Error> in
                Result {
                    let snapshot = try read.get()
                    let members = snapshot.windows.filter {
                        $0.sourceID == window.sourceID && (session ? $0.sessionID == window.sessionID : $0.id == window.id)
                    }
                    guard let fresh = members.first(where: { $0.id == window.id }) ?? members.first else { throw TmuxError.notReady }
                    let windowIDs = Set(members.map(\.id))
                    return (fresh, Set(snapshot.panes.filter { windowIDs.contains($0.windowID) }.map(\.id)))
                }
            }.value
            guard self.generation == current else { return }
            completion(result)
        }
    }

    /// Kills the Window, or its whole Session, while its Panes are the `reviewed` ones. Otherwise the request fails
    /// with `panes_changed`, and the confirm step shows the Panes again.
    func kill(_ window: TmuxWindow, session: Bool, reviewed: Set<String>) {
        let target: EnvironmentTarget? = session ? SessionID(rawValue: window.sessionID).map(EnvironmentTarget.session)
                                                 : WindowID(rawValue: window.id).map(EnvironmentTarget.window)
        guard let target else { return }
        perform(EnvironmentRequest(session ? .killSession : .killWindow, target: target, expectedPaneIDs: Set(reviewed.compactMap(PaneID.init))))
    }

    func renameSession(_ window: TmuxWindow, to name: String) {
        guard windows.contains(where: { $0.sessionID == window.sessionID && $0.sourceID == window.sourceID }),
              let session = SessionID(rawValue: window.sessionID) else { return }
        perform(EnvironmentRequest(.renameSession(name: name), target: .session(session)))
    }

    func renameWindow(_ window: TmuxWindow, to name: String) {
        guard windows.contains(where: { $0.id == window.id && $0.sourceID == window.sourceID }), let id = WindowID(rawValue: window.id) else { return }
        perform(EnvironmentRequest(.renameWindow(name: name), target: .window(id)))
    }

    /// Puts a Window before or after another Window of its Session, which keeps its current Window.
    func moveWindow(_ window: TmuxWindow, to placement: DropPlacement<String>) {
        guard windows.contains(where: { $0.id == window.id && $0.sourceID == window.sourceID }),
              let anchor = windows.first(where: { $0.id == placement.anchor && $0.sourceID == window.sourceID }),
              anchor.sessionID == window.sessionID, anchor.id != window.id,
              let id = WindowID(rawValue: window.id), let anchorID = WindowID(rawValue: anchor.id) else { return }
        let to: WindowPlacement = if case .before = placement { .before(anchorID) } else { .after(anchorID) }
        perform(EnvironmentRequest(.moveWindow(to: to), target: .window(id)))
    }

    /// A click on a card's Window row selects it, and a drag moves it within its Session.
    var windowRowDrag: WindowRowDrag {
        WindowRowDrag(isEnabled: !changingTopic, select: { [weak self] in self?.select($0) },
                      move: { [weak self] in self?.moveWindow($0, to: $1) })
    }

    /// Runs a view command against the pane our client currently has focused.
    private func runOnCurrentPane(_ makeCommand: @escaping (_ paneID: String, _ windowID: String) -> ViewCommand) {
        // display-message's -c is a message recipient, not a dependable format
        // context. Another client (including the event listener) may otherwise
        // supply its current Pane. Window selection is queued before this call.
        guard let windowID = selectedWindowID else { return }
        readGeneration += 1
        pendingReads += 1
        readSnapshotPending = true
        func finished() {
            pendingReads -= 1
            readGeneration += 1
            refresh()
        }
        let submitted = sendView(.activePane(window: windowID)) { [weak self] result in
            guard let self else { return }
            guard case .success(let output) = result else { finished(); return }
            let ids = output.split(separator: " ").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard ids.count == 2 else { finished(); return }
            if !self.sendView(makeCommand(ids[0], ids[1]), completion: { _ in finished() }) { finished() }
        }
        if !submitted { finished() }
    }

    // MARK: - Config and Command Palettes

    /// Asks the link for its Config again (ADR 0010, ADR 0089): on connecting, on Reload Config and when a Command
    /// Palette opens. A Host Server pushes each edit by itself; a Sessions-only link reads the Config and the Config
    /// Overrides it names (ADR 0075) again. With `findingSessionPaths`, the SessionPaths are looked for with the
    /// Config that comes, at once on this Mac or when the link cannot answer.
    func reloadEnvironmentConfig(findingSessionPaths: Bool = false) {
        guard !link.isOnThisMac, activeEnvironment != nil, isLinked, isConnected else {
            if findingSessionPaths { refreshSessionPaths() }
            return
        }
        if findingSessionPaths { findsSessionPathsOnConfig = true }
        link.reloadConfig()
    }

    /// The link's Config replaces this App Window's whole. A syntax error keeps the last good remote Config; a Host
    /// with no Config, or this Mac, runs with the local one.
    private func apply(_ environmentConfig: EnvironmentConfig) {
        let before = config
        switch environmentConfig {
        case .local:
            remoteConfigPath = nil
            if remoteConfig != nil { remoteConfig = nil }
        case .host(let file):
            remoteConfigPath = file.path
            if let environment = activeEnvironment, let loaded = file.load(host: environment.host) {
                applyRemoteConfig(loaded)
            } else if remoteConfig != nil {
                remoteConfig = nil
            }
        }
        let sessionsChanged = config.sessionRoots != before.sessionRoots || config.sessionAliases != before.sessionAliases
        guard findsSessionPathsOnConfig || sessionsChanged else { return }
        findsSessionPathsOnConfig = false
        refreshSessionPaths()
    }

    /// A syntax error keeps the last good remote Config.
    private func applyRemoteConfig(_ result: Result<Config, ConfigSyntaxError>) {
        var loaded = remoteConfig ?? LoadedConfig()
        loaded.update(with: result)
        guard loaded != remoteConfig else { return }
        for problem in loaded.problems { Diagnostics.report("config: \(problem)") }
        remoteConfig = loaded
        remoteProblemsDismissed = false
    }

    /// Reloads the local Config with Reload Config, then this App Window's
    /// remote one.
    func reloadConfig() {
        configStore.reload()
        reloadEnvironmentConfig()
    }

    /// A Remote Environment's Config is read again whenever a palette opens,
    /// and the SessionPaths are looked for again (the last ones show meanwhile).
    func paletteDidOpen(_ palette: CommandPaletteConfig) {
        link.reloadTopics()
        // With no Remote Environment, the local Config is current and the look starts at once.
        reloadEnvironmentConfig(findingSessionPaths: true)
        if palette.allSources.contains(.sessions) { shownEnvironments.forEach { $0.refreshSessionPaths() } }
    }

    /// Open Config, from Commands and the menu: Local's while more than one machine is shown, else that of the one
    /// shown (ADR 0154).
    func openConfig() {
        openConfig(on: shownEnvironments.isEmpty ? environmentName : CardEnvironment.localName)
    }

    /// Open Config on…: the step that asks for the machine.
    func presentOpenConfig(keepingHistory: Bool = false) {
        // A Sessions-only Host sends its Config only when asked.
        shownEnvironments.forEach { $0.link.reloadConfig() }
        palette.begin(.openConfigOn, keepingHistory: keepingHistory)
    }

    /// Opens the Config of the machine `machine`. Local's opens in this Mac's editor. A Host's own opens in that
    /// Host's editor, in a new tmux Window, and the App Window goes there.
    func openConfig(on machine: String) {
        if machine == environmentName {
            openOwnConfig()
        } else if let shown = shownEnvironments.first(where: { $0.name == machine }) {
            openConfig(of: shown)
        } else if machine == CardEnvironment.localName {
            configStore.openInEditor()
        }
    }

    private func openOwnConfig() {
        guard !link.isOnThisMac else {
            configStore.openInEditor()
            return
        }
        guard isConnected else {
            showNoConfig(on: environmentName, PaletteMachine(self).connectionRefusal ?? "\(environmentName) is not connected.")
            return
        }
        guard remoteConfig != nil, let path = remoteConfigPath else {
            offerLocalConfig(insteadOf: remoteConfigPath, on: environmentName, home: homeDirectory)
            return
        }
        guard let sessionID = selectedWindow?.sessionID ?? windows.first?.sessionID else {
            showNoSessionForConfig(on: environmentName)
            return
        }
        openEditor(on: path, in: sessionID, home: homeDirectory, machine: environmentName, through: link) { [weak self] window in
            self?.switchClient(to: Target(sessionID: sessionID, windowID: window.rawValue, path: nil))
        }
    }

    private func openConfig(of shown: ShownEnvironment) {
        guard !shown.link.isOnThisMac else {
            configStore.openInEditor()
            return
        }
        guard let path = shown.configPath, PaletteMachine(shown).connectionRefusal == nil else {
            showNoConfig(on: shown.name, configRefusal(of: PaletteMachine(shown)) ?? "\(shown.name) is not connected.")
            return
        }
        guard shown.hasConfig else {
            offerLocalConfig(insteadOf: path, on: shown.name, home: shown.homeDirectory)
            return
        }
        guard let sessionID = Self.initialWindow(in: shown.windowsWithActivity)?.sessionID else {
            showNoSessionForConfig(on: shown.name)
            return
        }
        shown.userActed()
        openEditor(on: path, in: sessionID, home: shown.homeDirectory, machine: shown.name, through: shown.link) { [weak self] window in
            self?.visit(shown, arrivingAt: .window(window, session: sessionID))
        }
    }

    /// Runs the Host's editor on its Config `path` in a new Window of `sessionID`, then calls `go` with that Window.
    /// When the Window does not open or closes at once, a message says so and the App Window stays.
    private func openEditor(on path: String, in sessionID: String, home: String, machine: String, through link: EnvironmentLink,
                            go: @escaping (WindowID) -> Void) {
        let command = editorWindow(for: path, in: sessionID, home: home)
        let start = (generation: generation, location: location, invocation: palette.invocation)
        Task { [weak self] in
            do {
                let output = try await link.view(command)
                guard let window = WindowID(rawValue: output.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                    self?.showNoWindowForConfig(on: machine)
                    return
                }
                // To go to a Window that is gone would leave the App Window with no Terminal. tmux can answer for a
                // missing Window without an error, so only its id in the answer says that it is there.
                let found = try? await link.view(.activePane(window: window.rawValue))
                guard let self else { return }
                guard found?.contains(window.rawValue) == true else {
                    self.showNoConfig(on: machine, "The editor on \(machine) closed at once. Check $VISUAL and $EDITOR there.")
                    return
                }
                // A move made while the Host answered is newer, so it wins (ADR 0044).
                guard self.generation == start.generation, self.location == start.location, !self.isTransitioning,
                      self.palette.invocation == start.invocation,
                      self.link === link || self.shownEnvironments.contains(where: { $0.link === link }) else {
                    self.pills.show(Pill(.explanation, title: "Opened the Config of \(machine)", value: "In a new tmux Window there"))
                    return
                }
                go(window)
            } catch {
                Diagnostics.report("tmux command failed: \(error)")
                self?.showNoWindowForConfig(on: machine)
            }
        }
    }

    /// Why the Config of `machine` cannot open now, or nil when it can.
    func configRefusal(of machine: PaletteMachine) -> String? {
        let name = machine.environment.name
        guard !machine.environment.isLocal else { return nil }
        if let refusal = machine.connectionRefusal { return refusal }
        guard let shown = shownEnvironments.first(where: { $0.name == name }), !shown.link.isOnThisMac, shown.configPath == nil else { return nil }
        // The link of a Sessions-only Host reads the Config only once the App Window was there.
        if case .sessionsOnly = machine.environment.state { return "Go to \(name) first: Muxify has not read its Config." }
        return "Reading the Config of \(name)…"
    }

    private func editorWindow(for path: String, in sessionID: String, home: String) -> ViewCommand {
        // Run by tmux's default shell, which may be fish: plain words only. The variable has no quotes, so that
        // "code --wait" is a program and its argument.
        let editor = "sh -c " + Tmux.shellQuote("exec ${VISUAL:-${EDITOR:-vi}} \"$1\"") + " sh " + Tmux.shellQuote(path)
        return .newWindow(target: "\(sessionID):", after: false, directory: home, command: editor)
    }

    private func offerLocalConfig(insteadOf path: String?, on machine: String, home: String) {
        let file = path.map { Paths.tildify($0, home: home) } ?? "~/.config/muxify/config.yaml"
        let pressed = ModalAlert.show(ModalAlert.Request(
            title: "\(machine) has no Muxify Config",
            text: "This App Window uses your local Config. To give \(machine) its own, create \(file) there.",
            buttons: ["Open Local Config", "Cancel"]))
        if pressed == 0 { configStore.openInEditor() }
    }

    private func showNoSessionForConfig(on machine: String) {
        showNoConfig(on: machine, "\(machine) has no tmux Session for the editor's Window. Start a Session there first.")
    }

    private func showNoWindowForConfig(on machine: String) {
        showNoConfig(on: machine, "\(machine) did not open a new Window.")
    }

    private func showNoConfig(on machine: String, _ reason: String) {
        showAlert("Could not open the Config of \(machine)", reason)
    }

    /// Runs the Git View's editor command for `file` at `line` in a new Window
    /// right after `windowID`, in `directory`, and goes to it while the
    /// Location is still `windowID`. A move made while git and tmux answered
    /// is newer, so it wins (ADR 0044). When the editor's Window closes, tmux
    /// moves the Client to its last Window, the one with the Git View, and the
    /// Router follows it. On a Remote Environment tmux runs the command there,
    /// so it edits that machine's file.
    func openInEditor(file: String, line: Int, from windowID: String, in directory: String) {
        let origin = windows.first(where: { $0.id == windowID })
        guard let sessionID = origin?.sessionID ?? selectedWindow?.sessionID else { return }
        let command = config.gitView.editorShellCommand(file: file, line: line)
        let target = origin.map { "\(sessionID):\($0.id)" } ?? "\(sessionID):"
        sendView(.newWindow(target: target, after: origin != nil, directory: directory, command: command)) { [weak self] result in
            guard let self, case .success(let output) = result, self.selectedWindowID == windowID else { return }
            let editorID = output.trimmingCharacters(in: .whitespacesAndNewlines)
            self.switchClient(to: Target(sessionID: sessionID, windowID: editorID, path: nil))
        }
    }

    // MARK: - Chat View

    /// The Pane's Chat View, made on first use.
    private func chatView(for paneID: PaneID) -> ChatView {
        if let chatView = chatViews[paneID] { return chatView }
        let chatView = ChatView(paneID: paneID.rawValue, scheduler: scheduler)
        chatView.watcher = { [weak self] target, after, have, watch, onItems in
            self?.watchConversation(target, after: after, have: have, watch: watch, onItems) ?? EnvironmentSubscription {}
        }
        chatView.answerer = { [weak self] answer in
            guard let self else { throw CancellationError() }
            return try await self.link.answer(answer)
        }
        chatView.sayer = { [weak self] say in
            guard let self else { throw CancellationError() }
            return try await self.link.say(say)
        }
        chatView.showTerminal = { [weak self] in
            guard let self, let pane = panes.first(where: { $0.id == paneID.rawValue }), showsChat(pane) else { return }
            switchView(of: pane)
        }
        chatView.reader = { [weak self] request in
            guard let self else { throw CancellationError() }
            return try await self.link.conversationEntries(request)
        }
        chatView.makeRunner = { [weak self] in
            self?.chatRunner() ?? { _ in throw CancellationError() }
        }
        chatViews[paneID] = chatView
        return chatView
    }

    /// Runs tmux commands through the link of now, for one send of a Chat View. A Pane id names a Pane of one tmux server,
    /// so once the link changes, each command throws `ChatSendStop.linkChanged` and reaches no Pane.
    func chatRunner() -> ChatView.Runner {
        let link = self.link, current = generation
        return { [weak self] command in
            guard let self, self.generation == current else { throw ChatSendStop.linkChanged }
            return try await link.view(command)
        }
    }

    /// The Chat View of a Pane, once the Pane has offered one. Views don't make one, so `chatViews` changes only in actions.
    func chatView(of pane: TmuxPane) -> ChatView? {
        PaneID(rawValue: pane.id).flatMap { chatViews[$0] }
    }

    /// The Chat View that takes the keys: the active Pane's, while that Pane shows it.
    var activeChatView: ChatView? {
        activeChatPane.flatMap(chatView(of:))
    }

    /// A Chat View has Focus, the active Pane's or, just after a click in it, another's.
    private var chatHasKeyFocus: Bool { chatViews.values.contains(where: \.hasKeyFocus) }

    /// The Location's active Pane, when it offers the Chat View: the View menu's item is enabled for it.
    var chatOfferedPane: TmuxPane? {
        guard !showsPage, let window = selectedWindow,
              let pane = panes.first(where: { $0.id == window.activePaneID && $0.windowID == window.id }),
              PaneViews.offer(for: pane, features: link.features) != .none else { return nil }
        return pane
    }

    /// The active Pane, while it shows its Chat View.
    var activeChatPane: TmuxPane? {
        chatOfferedPane.flatMap { showsChat($0) ? $0 : nil }
    }

    /// The Pane offers the Chat View and is switched to it.
    func showsChat(_ pane: TmuxPane) -> Bool {
        paneViews.view(of: pane, features: link.features, opening: openingView) == .chat
    }

    /// The Panes whose Chat View is on the screen: each visible Pane of the shown Window that is switched to it. While the
    /// Panes' places are not known, the active Pane's alone.
    var chatPanes: [TmuxPane] {
        visiblePanes.filter(showsChat)
    }

    /// Where the Chat View of `pane` goes; nil is the whole area.
    func chatFrame(of pane: TmuxPane) -> CGRect? {
        PaneID(rawValue: pane.id).flatMap { chatFrames?[pane: $0] }
    }

    /// The Panes of the shown Window that have a place to draw at: a Zoomed Pane alone, and none that lies over the active
    /// Pane, as beside a floating one. With no places, the active Pane alone.
    private var visiblePanes: [TmuxPane] {
        guard !showsPage, let window = selectedWindow else { return [] }
        let members = panes.filter { $0.windowID == window.id }
        guard chatFrames != nil else { return members.filter { $0.id == window.activePaneID } }
        let active = members.first { $0.id == window.activePaneID }.flatMap(chatFrame(of:))
        return members.filter { pane in
            guard let frame = chatFrame(of: pane) else { return false }
            return pane.id == window.activePaneID || active?.intersects(frame) != true
        }
    }

    /// How much of the Chat View of `pane` stays visible: it fades with the Panes of the Terminal shown now, so none does
    /// over a Terminal that tmux draws. The Terminal knows the active Pane before the store reads it. While it names a Pane
    /// that is not on the screen here, as before the read of a split, a Chat View that still covers that Pane is clear.
    func chatOpacity(of pane: TmuxPane) -> AppearanceOpacity {
        guard let native = terminal as? NativePanes else { return .full }
        let clear: Bool
        if let active = native.activePane, !visiblePanes.contains(where: { $0.id == active.rawValue }), let place = native.activeFrame {
            clear = chatFrame(of: pane)?.contains(CGPoint(x: place.midX, y: place.midY)) ?? true
        } else {
            clear = pane.id == native.activePane?.rawValue ?? selectedWindow?.activePaneID
        }
        return clear ? .full : config.inactivePaneOpacity
    }

    /// The view that an Agent's Pane opens in, until the user switches it. The setting is this Mac's, so a Remote App Window
    /// reads it from the Local Config too.
    private var openingView: ChatOrTerminal {
        configStore.config.chatView.opensAgents ? .chat : .terminal
    }

    /// The Approvals that block the terminal of a Pane on the screen in its Terminal View: a Chat View elsewhere holds each.
    /// The bar over the Pane offers "Answer here" for it.
    var heldApprovals: [(pane: TmuxPane, approval: Approval)] {
        visiblePanes.compactMap { pane in
            guard !showsChat(pane), PaneViews.offer(for: pane, features: link.features) != .none,
                  let approval = chatView(of: pane)?.heldApproval else { return nil }
            return (pane, approval)
        }
    }

    /// Switches the active Pane between its Chat View and its Terminal View. A Pane with only its Terminal View does nothing.
    func toggleChatView() {
        guard let pane = chatOfferedPane else { return }
        switchView(of: pane)
    }

    private func switchView(of pane: TmuxPane) {
        paneViews.switchView(of: pane, to: showsChat(pane) ? .terminal : .chat)
        syncChatView()
        terminalVisibilityChanged()
    }

    private struct ActivePlace: Equatable {
        let pane: String
        let chat: Bool
    }

    /// Each Pane of the shown Window that offers the Chat View has one that follows it, so that its Entries are there when
    /// the Pane switches to it. Only one on the screen holds the Agent's hooks: in the Terminal View, an Approval goes to
    /// the terminal at once. Focus goes with the active Pane, and only when that Pane or its view changes.
    private func syncChatView() {
        guard !isShuttingDown, !waitingForPanes else { return }
        placeChatViews()
        let onScreen = Set(chatPanes.map(\.id))
        var following: Set<PaneID> = []
        if !showsPage, let window = selectedWindow {
            for pane in panes where pane.windowID == window.id && PaneViews.offer(for: pane, features: link.features) != .none {
                guard let id = PaneID(rawValue: pane.id) else { continue }
                let startedAt: Date? = if case .starting(let start) = pane.chatPhase { Date(timeIntervalSince1970: TimeInterval(start.since)) } else { nil }
                chatView(for: id).follow(watching: onScreen.contains(pane.id), startedAt: startedAt)
                following.insert(id)
            }
        }
        for (id, chatView) in chatViews where !following.contains(id) { chatView.unfollow() }

        let place = showsPage ? nil : selectedWindow.map { ActivePlace(pane: $0.activePaneID, chat: activeChatPane != nil) }
        let old = lastActivePlace
        guard place != old else { return }
        lastActivePlace = place
        let chatView = activeChatView
        for other in chatViews.values where other !== chatView { other.dropFocus() }
        if let chatView {
            if terminalHasFocus || chatHasKeyFocus { chatView.takeFocus() }
        } else if chatHasKeyFocus {
            focusTerminal()
        }
    }

    /// Reads where the Panes are. A Terminal of a new size does not match tmux's layout until tmux has laid the Window out
    /// again, so the places of before stay for a moment: without them, each resize would take the other Chat Views away.
    private func placeChatViews() {
        let frames = paneFrames
        if frames == nil, chatFrames != nil, chatFramesWindow == selectedWindowID, terminal?.grid != chatFramesGrid {
            let grid = terminal?.grid
            // Each new size waits again, so a long drag does not end the wait.
            if let chatFramesWait, chatFramesWait.grid == grid { return }
            chatFramesWait?.end.cancel()
            chatFramesWait = (grid, scheduler.after(.seconds(1)) { [weak self] in
                guard let self else { return }
                chatFramesWait = nil
                chatFramesGrid = terminal?.grid
                syncChatView()
            })
            return
        }
        chatFramesWait?.end.cancel()
        chatFramesWait = nil
        chatFramesWindow = selectedWindowID
        chatFramesGrid = terminal?.grid
        if frames != chatFrames { chatFrames = frames }
    }

    /// A mouse button went down at `point` of the Terminal's place. A click in a Pane that is not active selects it, in
    /// its Chat View, and in its Terminal View while a Chat View takes the keys: with tmux's mouse off, tmux would leave
    /// the keys to the program under that Chat View.
    func clickedPanes(at point: CGPoint) {
        clickedBesideChat = false
        guard !showsPage, !palette.isOpen,
              !paneOverlays.values.contains(where: { $0.contains(point) }), panelLayout.shows(.terminal), currentGitView?.isOpen != true,
              terminalHost.bounds.contains(point), let frames = chatFrames else { return }
        let chatTakesKeys = activeChatPane != nil
        // The divider of a side takes the clicks at the edges.
        guard terminalHost.bounds.insetBy(dx: PanelDividerView.reach, dy: 0).contains(point),
              let id = shownPane(at: point, in: frames) else { return clickedBesideChat = chatTakesKeys }
        // After a click, the Terminal shows the new active Pane before the store reads it, and a click back must count.
        let native = terminal as? NativePanes, before = native?.activePane
        guard let window = selectedWindow, id.rawValue != window.activePaneID || before.map({ $0 != id }) == true,
              chatTakesKeys || chatPanes.contains(where: { $0.id == id.rawValue }) else { return }
        // It takes the keys now: text typed before the app reads the new active Pane would go to the other Chat View.
        if chatPanes.contains(where: { $0.id == id.rawValue }) {
            chatViews[id]?.takeFocus()
            native?.showActive(id)
        }
        runOnPane(.selectPane(target: id.rawValue)) { [weak self, weak native] in
            if let native, let before, native.activePane == id { native.showActive(before) }
            // The active Pane is still the old one, so the keys go back to its view.
            if let self, terminalHasFocus || chatHasKeyFocus { focusTerminal() }
        }
    }

    /// The click on no Pane ended, such as a drag of a border.
    func releasedPanes() {
        guard clickedBesideChat else { return }
        clickedBesideChat = false
        if terminalHasFocus { focusTerminal() }
    }

    /// The Pane that the user sees at `point`: a Chat View lies over all that tmux draws, also over a floating Pane.
    private func shownPane(at point: CGPoint, in frames: PaneFrames) -> PaneID? {
        chatPanes.last { chatFrame(of: $0)?.contains(point) == true }.flatMap { PaneID(rawValue: $0.id) } ?? frames.pane(at: point)
    }

    /// The `conversation` subscription of a Pane through the link. Its items belong to the link that sends them: a new link, or
    /// new features, need a new subscription, which the Chat View makes on `linkChanged`.
    private func watchConversation(_ target: ConversationTarget, after: Int?, have: String?, watch: Bool,
                                   _ onItems: @escaping ([ConversationItem]) -> Void) -> EnvironmentSubscription {
        let current = generation
        return link.watchConversation(target, after: after, have: have, watch: watch) { [weak self] items in
            guard let self, self.generation == current else { return }
            onItems(items)
        }
    }

    private func removeChatViews() {
        chatViews.values.forEach { $0.unfollow() }
        chatViews.removeAll()
        paneViews.removeAll()
        lastActivePlace = nil
        chatFrames = nil
        chatFramesWait?.end.cancel()
        chatFramesWait = nil
    }

    // MARK: - Pane controls

    /// Where the Panes of the shown Window are on the Terminal; nil while that cannot be trusted.
    var paneFrames: PaneFrames? {
        guard let window = selectedWindow, let layout = WindowLayout(window.layout), let terminal,
              let statusRows = terminal.drawsStatusLine ? window.statusRows : StatusRows(above: 0, below: 0),
              let grid = terminal.grid else { return nil }
        return PaneFrames(layout, zoomed: window.isZoomed ? PaneID(rawValue: window.activePaneID) : nil, statusRows: statusRows, grid: grid)
    }

    /// The Pane under the pointer, whose controls show, and where it is. Nil while the Panes are not on screen.
    var hoveredPane: (pane: TmuxPane, frame: CGRect)? {
        guard config.paneControls, let pointerInTerminal, !showsPage, panelLayout.shows(.terminal), currentGitView?.isOpen != true,
              let terminal, !terminal.processExited, let frames = paneFrames, let id = shownPane(at: pointerInTerminal, in: frames),
              let frame = frames[pane: id], let pane = panes.first(where: { $0.id == id.rawValue && $0.windowID == selectedWindowID })
        else { return nil }
        return (pane, frame)
    }

    func paneControls(of pane: TmuxPane) -> [PaneControl] {
        PaneControl.allCases.filter { control in
            switch control {
            case .chatView: PaneViews.offer(for: pane, features: link.features) != .none
            case .close: link.features.contains(.closePane)
            case .zoom, .splitRight, .splitDown: true
            }
        }
    }

    /// Acts on `pane`, whichever Pane of its Window is active.
    func run(_ control: PaneControl, on pane: TmuxPane) {
        switch control {
        case .chatView:
            // Focus stays with the active Pane, so only a change of that Pane's view moves it.
            return switchView(of: pane)
        case .zoom: runOnPane(.resizePane(target: pane.id, by: .zoom))
        case .splitRight: runOnPane(.splitPane(target: pane.id, side: .right, full: nil))
        case .splitDown: runOnPane(.splitPane(target: pane.id, side: .down, full: nil))
        case .close: close(pane)
        }
        // A click on a control takes no Focus from the Terminal.
        focusTerminal()
    }

    func closeCurrentPane() {
        guard let window = selectedWindow, let pane = panes.first(where: { $0.id == window.activePaneID && $0.windowID == window.id })
        else { return }
        close(pane)
    }

    /// Closes `pane` at once where that stops only an idle shell and its Window stays. Otherwise the palette asks. tmux
    /// names a script by its shell and tells of no job, so the Host looks at the Pane's processes before it closes one
    /// without a question.
    private func close(_ pane: TmuxPane) {
        let members = panes.filter { $0.windowID == pane.windowID }
        if members.count > 1, pane.agent.isEmpty, Tmux.shellNames.contains(pane.command) {
            kill(pane, reviewed: Set(members.map(\.id)), ifIdle: true)
        } else {
            askToClose(pane)
        }
    }

    private func askToClose(_ pane: TmuxPane, refusal: String? = nil) {
        guard let window = windows.first(where: { $0.id == pane.windowID }) else { return }
        let draft = PaletteConfirmation(.killPane(window, pane))
        draft.refusal = refusal
        palette.begin(.confirm(draft), keepingHistory: palette.isOpen)
    }

    /// Closes the Pane while its Window's Panes are the `reviewed` ones, as `kill` does for a Window.
    func kill(_ pane: TmuxPane, reviewed: Set<String>, ifIdle: Bool) {
        guard let id = PaneID(rawValue: pane.id) else { return }
        perform(EnvironmentRequest(.killPane(ifIdle: ifIdle), target: .pane(id), expectedPaneIDs: Set(reviewed.compactMap(PaneID.init))),
                presenting: ifIdle ? .closeIdlePane(pane) : .edit)
    }

    // MARK: - Git View

    /// The Window's Git View, made on first use.
    func gitView(for windowID: String) -> GitView {
        if let gitView = gitViews[windowID] { return gitView }
        let gitView = GitView(windowID: windowID, scheduler: scheduler)
        gitView.store = self
        gitView.copiedStore = copiedCommits
        gitView.sharedReads = gitReads.cache(for: activeEnvironment?.name)
        gitView.watcher = RepositoryWatcher { [weak self] path, onEvent in
            self?.watchRepository(path, onEvent) ?? EnvironmentSubscription {}
        }
        gitViews[windowID] = gitView
        return gitView
    }

    /// The Git View of the Location's Window, once it has opened there; nil
    /// on an Empty Topic page. Views don't make one, so `gitViews` changes
    /// only in actions.
    var currentGitView: GitView? {
        selectedWindowID.flatMap { gitViews[$0] }
    }

    /// Shows or hides the Location's Git View. On a folder in no repository it opens none, and an Explanation Pill
    /// says why, in the Git View's own words.
    func toggleGitView() {
        guard let id = selectedWindowID else { return }
        if let folder = gitViewRefusal {
            pills.show(Pill(.explanation, title: "Not a git repository", value: folder))
            return
        }
        gitView(for: id).toggle()
    }

    /// Whether each folder of this Environment is in a git repository, and its HEAD, as the header's HEAD read last told
    /// it. A folder no read has told is unknown, and a read that could not tell changes nothing, so a Window switch
    /// keeps what its folder showed. Cleared with the server state, so each Environment has its own.
    private(set) var repositoryFacts: [String: GitHeadRead] = [:]

    /// True or false once a HEAD read told it; nil while unknown.
    func isRepository(_ folder: String) -> Bool? {
        repositoryFacts[folder]?.isRepository
    }

    /// The branch, or the short commit of a detached HEAD, that the header's last HEAD read of the folder showed.
    func head(of folder: String) -> String? {
        repositoryFacts[folder]?.head
    }

    func recordHeadRead(_ read: GitHeadRead, of folder: String) {
        guard read.isRepository != nil, repositoryFacts[folder] != read else { return }
        repositoryFacts[folder] = read
    }

    /// The folder, home shown as `~`, when a Git View may not open on it because it is in no repository. Nil while
    /// that is unknown, and while `open`, so an open Git View can still close.
    func gitViewRefusal(in folder: String, open: Bool) -> String? {
        guard !open, isRepository(folder) == false else { return nil }
        return Paths.tildify(folder, home: homeDirectory)
    }

    /// `gitViewRefusal(in:open:)` for the Location: the header hides its Git button and the View menu disables
    /// its item.
    var gitViewRefusal: String? {
        selectedWindow.flatMap { gitViewRefusal(in: $0.path, open: currentGitView?.isOpen == true) }
    }

    /// For the sidebar's Git View icon.
    func isGitViewOpen(in windowID: String) -> Bool {
        gitViews[windowID]?.isOpen == true
    }

    private func removeGitViews() {
        gitViews.values.forEach { $0.close() }
        gitViews.removeAll()
    }

    #if DEBUG
    /// Drives the Git View without keystrokes, for screenshots of a build in
    /// the background: post `dev.muxify.git` with this process's pid as the
    /// object and a `spec` (see `GitView.applyDemo`). `window=@12` selects
    /// that Window first.
    private func observeGitDemoRequests() {
        gitDemoObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("dev.muxify.git"),
            object: String(ProcessInfo.processInfo.processIdentifier), queue: .main
        ) { [weak self] note in
            let spec = note.userInfo?["spec"] as? String ?? ""
            MainActor.assumeIsolated { self?.applyGitDemo(spec) }
        }
    }

    private func applyGitDemo(_ spec: String) {
        guard terminalHost.window?.isVisible == true else { return }
        let fields = Dictionary(spec.split(separator: ";").compactMap { pair -> (String, String)? in
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            return parts.count == 2 ? (parts[0], parts[1]) : nil
        }, uniquingKeysWith: { _, last in last })
        if let id = fields["window"], let window = windows.first(where: { $0.id == id }) { select(window) }
        selectedWindowID.map(gitView(for:))?.applyDemo(fields)
    }
    #endif

    /// "The Git View is unavailable on <Environment>: <reason>." while the link reads no repository: a Remote App
    /// Window that shows Sessions only, or whose Host Server has not answered yet.
    var gitViewUnavailableMessage: String? {
        guard !link.features.contains(.git) else { return nil }
        let reason = topicsUnavailableReason?.reason ?? "the Host Server has not answered yet"
        return "The Git View is unavailable on \(environmentName): \(reason)."
    }

    /// What a Git View read fails with when `pick` finds nothing in its answer.
    nonisolated static let unaskedAnswer = GitViewError(message: "Muxify read an answer it did not ask for.")

    /// Runs one of the Git View's reads on the repository's machine through the link, and calls back with what `pick`
    /// takes of its answer. Its reply belongs to the link that sent it. Cancelling the task it returns stops the read,
    /// which then never calls back; nil when it called back at once.
    @discardableResult
    func readGit<T>(_ read: GitRead, _ pick: @escaping (GitAnswer) -> T?,
                    completion: @escaping (Result<T, Error>) -> Void) -> Task<Void, Never>? {
        if let message = gitViewUnavailableMessage {
            completion(.failure(GitViewError(message: message)))
            return nil
        }
        guard isLinked, !isTransitioning, link.isOnThisMac || isConnected else {
            completion(.failure(GitViewError(message: "Not connected to \(environmentName).")))
            return nil
        }
        return send({ link in
            guard let value = pick(try await link.git(read)) else { throw Self.unaskedAnswer }
            return value
        }, completion: completion)
    }

    /// Runs one of the Git View's writes on the repository's machine through the link, and calls back with what git
    /// printed. Its reply belongs to the link that sent it; a write is never sent again.
    func writeGit(_ write: GitWrite, completion: @escaping (Result<String, Error>) -> Void) {
        if let message = gitViewUnavailableMessage {
            completion(.failure(GitViewError(message: message)))
            return
        }
        guard isLinked, !isTransitioning, link.isOnThisMac || isConnected else {
            completion(.failure(GitViewError(message: "Not connected to \(environmentName).")))
            return
        }
        send({ try await $0.writeGit(write) }, completion: completion)
    }

    /// The `repository` subscription of a folder through the link. Its events belong to the link that sends them: a
    /// new link, or new features, need a new subscription, as `repositoryLink` tells a view.
    func watchRepository(_ path: String, _ onEvent: @escaping (RepositoryEvent) -> Void) -> EnvironmentSubscription {
        let current = generation
        return link.watchRepository(path) { [weak self] event in
            guard let self, self.generation == current else { return }
            onEvent(event)
        }
    }

    /// `watchRepository` as a stream, for a view's task: it ends the subscription when the task ends.
    func repositoryEvents(_ path: String) -> AsyncStream<RepositoryEvent> {
        AsyncStream { continuation in
            let subscription = watchRepository(path) { continuation.yield($0) }
            continuation.onTermination = { _ in
                Task { @MainActor in subscription.cancel() }
            }
        }
    }

    /// Changes with the link and with what it serves: a view's `repository` subscription is made again when it does.
    var repositoryLink: String {
        "\(generation.uuidString) \(ObjectIdentifier(link).hashValue) \(link.features.rawValue)"
    }

    /// The link, or what it serves, changed: each open Git View subscribes again and reads again.
    private func gitLinkChanged() {
        gitViews.values.forEach { $0.linkChanged() }
    }

    /// Runs one of the Git View's network commands, such as a fetch, on the repository's machine (ADR 0089). git's and
    /// ssh's questions come through askpass to `ask`, on the main thread; nil cancels the command. A question for an
    /// App Window that moved to another Environment is refused.
    func runGitNetwork(_ network: GitNetwork, ask: @escaping @MainActor (GitCredentialPrompt) async -> String?,
                       completion: @escaping (Result<String, Error>) -> Void) {
        guard isLinked, !isTransitioning, link.isOnThisMac || isConnected else {
            completion(.failure(GitViewError(message: "Not connected to \(environmentName).")))
            return
        }
        let current = generation
        let asking: GitAsk = { [weak self] request in
            await self?.askGit(request, generation: current, ask: ask) ?? nil
        }
        send({ try await $0.runGitNetwork(network, ask: asking) }, completion: completion)
    }

    private func askGit(_ request: AskRequest, generation current: UUID,
                        ask: @MainActor (GitCredentialPrompt) async -> String?) async -> String? {
        guard generation == current else { return nil }
        return await ask(GitCredentialPrompt(askpass: request.prompt, secret: request.secret))
    }

    // MARK: - Browser

    /// What the current Window shows of its Terminal and Browser.
    var panelLayout: PanelLayout { currentBrowser?.layout ?? PanelLayout() }

    /// The Window's Browser, restored from its tmux options on first use.
    func browser(for windowID: String) -> Browser {
        if let browser = browsers[windowID] { return browser }
        var stored = windows.first { $0.id == windowID }?.storedBrowser ?? StoredBrowser()
        if let shared = sharedTabs(in: windowID) { stored.tabs = shared }
        let browser = Browser(windowID: windowID, stored: stored, host: link.isOnThisMac ? nil : environmentName, history: browserHistory,
                              scheduler: scheduler)
        let current = generation
        browser.topicID = { [weak self] in self?.windows.first { $0.id == windowID }?.topicID }
        browser.onChange = { [weak self] browser in
            guard let self, self.generation == current else { return }
            if link.tabWrites == .wholeList || browser.view != browser.savedView { persistWindow(browser.windowID) }
        }
        browser.onEdit = { [weak self] browser, edit in
            guard let self, self.generation == current, link.tabWrites != .wholeList,
                  let window = WindowID(rawValue: browser.windowID) else { return }
            tabSync.add(edit, to: window)
        }
        browser.onShownChange = { [weak self] browser in
            guard let self, self.generation == current, browser.windowID == self.selectedWindowID else { return }
            if !browser.layout.shows(.terminal) { revealWindow() }
            keepFocusOnScreen()
            terminalVisibilityChanged()
        }
        browser.onFocusRequest = { [weak self] browser in
            guard let self, self.generation == current, browser.windowID == self.selectedWindowID else { return }
            expectFocus(in: .browser)
        }
        browser.onCopyURL = { [weak self] url in
            guard let self, self.generation == current else { return }
            self.pills.show(Pill(.confirmation, title: "Copied URL", value: url))
        }
        browser.onCloseTooLarge = { [weak self] kept, lost in
            guard let self, self.generation == current else { return }
            self.pills.show(Pill(closeKeeping: kept, losing: lost))
        }
        browsers[windowID] = browser
        browserMadeAfterRead[windowID] = lastStartedRead
        return browser
    }

    /// The Window's Browser if something has shown or used it, without restoring it from tmux.
    func loadedBrowser(for windowID: String) -> Browser? { browsers[windowID] }

    var currentBrowser: Browser? {
        selectedWindow.map { browser(for: $0.id) }
    }

    /// For the sidebar badge, without restoring Browsers nobody has looked at.
    func tabCount(for window: TmuxWindow) -> Int {
        browsers[window.id]?.tabs.count ?? sharedTabs(in: window.id)?.tabs.count ?? window.storedBrowser.tabs.tabs.count
    }

    /// The Tabs of the Active Topic by Window, the current Window first and then in the order of tmux. With No Topic, of
    /// the current Session. It loads no Browser.
    var topicTabs: [(window: TmuxWindow, tabs: [WindowTab])] {
        guard let current = selectedWindow else { return [] }
        let others = windows.filter {
            $0.id != current.id && (current.topicID == nil ? $0.sessionID == current.sessionID : $0.topicID == current.topicID)
        }
        return ([current] + others).compactMap { window in
            let tabs = browsers[window.id]?.windowTabs ?? (sharedTabs(in: window.id) ?? window.storedBrowser.tabs).tabs
            return tabs.isEmpty ? nil : (window, tabs)
        }
    }

    var canCloseTabs: Bool { !topicTabs.isEmpty }

    func presentCloseTabs(keepingHistory: Bool = false) {
        guard canCloseTabs else { return }
        palette.begin(.check(CheckDraft(action: .closeTabs)), keepingHistory: keepingHistory)
    }

    /// One Close in each Window that has some of the Tabs.
    func closeTabs(_ ids: Set<UUID>) {
        let shown = currentBrowser, active = shown?.activeTabID
        for window in topicTabs where window.tabs.contains(where: { ids.contains($0.id) }) {
            let browser = browser(for: window.window.id)
            browser.close(browser.tabs.filter { ids.contains($0.id) })
        }
        // The palette gives Focus back in a main-queue block, and a page that closed cannot take it. This one runs after.
        DispatchQueue.main.async { [weak self] in
            guard let self, let shown, shown === currentBrowser, shown.activeTabID != active, browserHasFocus else { return }
            shown.focusShownTab()
        }
    }

    // MARK: - Shared Tabs

    /// The shared Tabs of the Active Environment's Windows (ADR 0148).
    private var tabSync: TabSync {
        let name = activeEnvironment?.name
        if let sync = tabSyncs[name] { return sync }
        let sync = TabSync(scheduler: scheduler)
        sync.onChange = { [weak self, unowned sync] in
            if self?.tabSyncs[self?.activeEnvironment?.name] === sync { self?.followTabs() }
        }
        sync.onRefused = { [weak self, unowned sync] batch, reason in
            guard let self, tabSyncs[activeEnvironment?.name] === sync, let browser = browsers[batch.window.rawValue] else { return }
            browser.keepLocal(Set(batch.edits.flatMap { edit -> [UUID] in
                guard case .open(let tabs, _, _) = edit else { return [] }
                return tabs.map(\.id)
            }))
            pills.show(Pill(.explanation, title: "Other clients do not get this change", value: reason))
        }
        sync.onWholeList = { [weak self, unowned sync] windows in
            guard let self, tabSyncs[activeEnvironment?.name] === sync else { return }
            windows.intersection(browsers.keys).forEach(persistWindow)
        }
        tabSyncs[name] = sync
        return sync
    }

    /// How many changes of Tabs wait for the Environment.
    var waitingTabEdits: Int { tabSync.waiting }

    /// Nil while the Environment takes only whole lists.
    private func sharedTabs(in window: String) -> WindowTabs? {
        link.tabWrites == .wholeList ? nil : tabSync.tabs(in: window)
    }

    private func followTabs() {
        let focused = browserHasFocus ? currentBrowser : nil, active = focused?.activeTabID
        Browser.follow(browsers.values.compactMap { browser in sharedTabs(in: browser.windowID).map { (browser, $0) } })
        // The page that had Focus closed, so the Tab in its place takes Focus.
        if let focused, focused.activeTabID != active { focused.focusShownTab() }
    }

    /// Ends the Environment's shared Tabs, and returns the edits that its server has not answered.
    private func takeTabEdits(of environment: RemoteEnvironment?) -> [TabReplica.Batch] {
        guard let sync = tabSyncs.removeValue(forKey: environment?.name) else { return [] }
        sync.stop()
        return sync.replica.pending
    }

    var sidebarShown: Bool { sidebarVisible && !panelLayout.hidesSidebar }

    var sidebarRailShown: Bool { sidebarRail && sidebarShown }

    func toggleSidebarRail() {
        sidebarRails[chosenShownMode].toggle()
    }

    private var canHoldPeek: Bool {
        sidebarRailShown && sessionsVisible && boardAvailable && !palette.isOpen && sidebarPeek != .pinned
    }

    /// The double tap of a card modifier opens the held peek, also when hold Hints are off. A number can change
    /// the Location while the peek stays open until the modifier goes up.
    func receivePeekInput(_ event: PeekGesture.Event) {
        peekGesture.configure(config.sidebar.peekDoubleTap.map { PeekGesture.Limits(tap: $0.tap, gap: $0.gap) })
        let now = scheduler.now.timeIntervalSinceReferenceDate
        if case .modifiers = event, case .firstPress(_, let since) = peekGesture.phase,
           let age = systemKeyDownAge(), now - age > since {
            _ = peekGesture.receive(.unseenKey, at: now)
        }
        let opened = peekGesture.receive(event, at: now)
        if case .held(let keeper, _) = sidebarPeek {
            switch event {
            case .reset: sidebarPeek = .closed
            case .modifiers(let modifiers): if !keeper.keeps(modifiers) { sidebarPeek = .closed }
            case .keyDown, .keyUp, .mouseDown, .unseenKey: break
            }
            return
        }
        guard let modifiers = opened, canHoldPeek,
              config.keybinds.triggers.contains(where: { action, triggers in
                  guard case .card? = action.quickSwitchSelection else { return false }
                  return triggers.contains { $0.modifiers == modifiers }
              }) else { return }
        sidebarPeek = .held(.cardModifier(modifiers), .shown)
    }

    /// A Topic step key or a card key that has modifiers opens the held peek, which stays open while the user holds
    /// them. A card key opens it only on the Board: in Sessions the peek's Board would give its number another card.
    /// A step from Commands or the menu has no key, so it opens nothing. A held peek keeps its keeper.
    ///
    /// The peek waits `sidebar.peek_hold_delay` before it shows, so a quick step switches with no peek. A second
    /// step, card or peek key in the same hold shows it at once: the user looks for a card.
    private func holdPeek(for action: ConfigAction, pressedAs trigger: KeyTrigger) {
        let isCardKey = if case .card? = action.quickSwitchSelection { true } else { false }
        if case .held(let keeper, .waiting) = sidebarPeek {
            if action.step?.level == .topic || isCardKey || action.actsOnlyInHeldPeek { sidebarPeek = .held(keeper, .shown) }
            return
        }
        guard action.step?.level == .topic || isCardKey && shownSidebarMode == .board,
              !trigger.modifiers.isEmpty, canHoldPeek, !sidebarPeek.isHeld else { return }
        let keeper = PeekKeeper.shortcut(trigger.modifiers)
        let delay = config.sidebar.peekHoldDelay
        // A hover peek is on the screen already, so the hold keeps it there.
        guard delay > 0, sidebarPeek != .hover else {
            sidebarPeek = .held(keeper, .shown)
            return
        }
        let waiting = SidebarPeek.held(keeper, .waiting(until: scheduler.now.timeIntervalSinceReferenceDate + delay))
        sidebarPeek = waiting
        // A peek that closed or showed before the deadline is no longer `waiting`, so the timer leaves it as it is.
        scheduler.after(.seconds(delay)) { [weak self] in
            guard let self, sidebarPeek == waiting else { return }
            sidebarPeek = .held(keeper, .shown)
        }
    }

    func peekSidebar() {
        guard sidebarRailShown else { return }
        sidebarPeek = sidebarPeek == .pinned ? .closed : .pinned
    }

    func toggleSidebar() {
        commitMaximize()
        sidebarVisible.toggle()
    }

    /// Why the shown Sidebar mode cannot change, or nil when it can. Reads only the Config, as `shownSidebarMode` does.
    var sidebarModeSwitchRefusal: String? {
        if link.awaitingHostServer { return "Connecting to \(environmentName)…" }
        if !link.features.contains(.topics) { return topicsUnavailableNote ?? "A Remote App Window shows only Sessions" }
        let sidebar = configStore.config.sidebar
        if !sidebar.board { return "sidebar.board is off in the Config" }
        if !sidebar.sessions { return "sidebar.sessions is off in the Config" }
        return nil
    }

    /// "Switch to Sessions" while the Board shows, "Switch to Board" while the Sessions show.
    var sidebarModeSwitchTitle: String { "Switch to " + (shownSidebarMode == .board ? SidebarMode.sessions : .board).title }

    /// Does what the other header button does, and shows a hidden Sidebar in the other mode. When only one mode can
    /// show, an Explanation Pill says why.
    func toggleSidebarMode() {
        if let refusal = sidebarModeSwitchRefusal {
            pills.show(Pill(.explanation, title: "Not switched", value: refusal))
            return
        }
        sidebarMode = shownSidebarMode == .board ? .sessions : .board
        if !sidebarShown { toggleSidebar() }
    }

    func canToggle(_ side: PanelLayout.Side) -> Bool {
        currentBrowser != nil && panelLayout.canToggle(side)
    }

    /// Shows or hides the current Window's `side`. A side that appears takes Focus.
    func toggle(_ side: PanelLayout.Side) {
        guard let browser = currentBrowser, browser.layout.canToggle(side) else { return }
        commitMaximize()
        browser.toggle(side)
        if browser.layout.shows(side) { moveFocus(into: side) }
    }

    func canMaximize(_ side: PanelLayout.Side) -> Bool {
        currentBrowser != nil && panelLayout.canMaximize(side, sidebarShown: sidebarShown)
    }

    /// Maximizes the current Window's `side` and moves Focus into it, or
    /// restores when `side` is Maximized already.
    func toggleMaximize(_ side: PanelLayout.Side) {
        guard let browser = currentBrowser else { return }
        browser.toggleMaximize(side, sidebarShown: sidebarShown)
        if browser.layout.hidesSidebar { sidebarPeek = .closed }
        if browser.layout.maximized == side { moveFocus(into: side) }
    }

    var canToggleMaximize: Bool { canMaximize(panelLayout.maximized ?? focusedSide) }

    /// Maximizes the side that has Focus, or restores.
    func toggleMaximize() {
        toggleMaximize(panelLayout.maximized ?? focusedSide)
    }

    /// Moves Focus into the current Window's `side`, also when Maximize of the
    /// other side or a toggle hides it (`focus_terminal`, `focus_browser`).
    func focus(_ side: PanelLayout.Side) {
        currentBrowser?.reveal(side)
        moveFocus(into: side)
    }

    /// Moves Focus from the Browser to the Terminal, and from anywhere else to
    /// the Browser (`toggle_focus`).
    func toggleFocus() {
        focus(browserHasFocus ? .terminal : .browser)
    }

    /// A toggle used while Maximized starts from what is on screen: the
    /// Maximized side alone, and no Sidebar.
    private func commitMaximize() {
        guard let browser = currentBrowser, browser.layout.maximized != nil else { return }
        sidebarVisible = false
        browser.commitMaximize()
    }

    func focusAddressBar() {
        guard let browser = currentBrowser else { return }
        if !browser.layout.shows(.browser) { toggle(.browser) }
        browser.focusRequest = .addressBar
    }

    /// Menu actions for the Browser. Their shortcuts only count when Focus is
    /// outside the terminal, where Ghostty/tmux bindings own the keys;
    /// clicking the menu item always works.
    func browserCommand(opensBrowser: Bool = false, _ body: (Browser) -> Void) {
        if NSApp.currentEvent?.type == .keyDown, terminalSideHasFocus || currentGitView?.hasKeyFocus == true { return }
        if NSApp.currentEvent?.type == .keyDown, !opensBrowser, !panelLayout.shows(.browser) { return }
        guard let browser = currentBrowser else { return }
        if opensBrowser, !browser.layout.shows(.browser) { commitMaximize() }
        body(browser)
    }

    /// Opens `url` as a Tab in a Window's Browser (the current Window by
    /// default). For another Window it happens quietly: you aren't moved.
    func openInBrowser(_ url: URL, windowID: String? = nil) {
        guard let id = windowID ?? selectedWindowID else {
            NSWorkspace.shared.open(url)
            return
        }
        browser(for: id).open(url)
    }

    /// Types the start that Reopen left on each Pane of the Window that the Terminal shows (ADR 0136). The Terminal's
    /// Client is in that Window by now, so a program that asks tmux which terminal shows it, as Claude Code does once at
    /// its start, gets the answer.
    private func startWaitingPanes(_ panes: [TmuxPane]) {
        guard let window = readWindowID else { return }
        for pane in panes where pane.windowID == window && !startingPanes.contains(pane.id) {
            guard let start = AgentStart.pending(option: pane.pendingStart) else { continue }
            startingPanes.insert(pane.id)
            sendView(.startPending(pane: pane.id, command: start.command, agent: start.kind)) { [weak self] _ in
                self?.startingPanes.remove(pane.id)
            }
        }
    }

    /// Programs inside a Window open Tabs with
    /// `tmux set -w -t "$TMUX_PANE" @muxify_open <url>` (several URLs may be
    /// space-separated); we open them and clear the option.
    private func consumeOpenRequests() {
        // Several Local App Windows can see the same tmux option. Only one
        // should consume it, not open duplicate Tabs in every Browser view.
        guard shouldConsumeOpenRequests?() ?? true else { return }
        for window in windows where !window.openRequests.isEmpty && !consumingOpen.contains(window.id) {
            consumingOpen.insert(window.id)
            for request in window.openRequests {
                if let url = Omnibox.url(for: request) { openInBrowser(url, windowID: window.id) }
            }
            sendView(.clearOpenRequests(window: window.id)) { [weak self] _ in
                self?.consumingOpen.remove(window.id)
            }
        }
    }

    /// The App Window that consumes `@muxify_open` also serves Browser commands, so a Tab that an Agent opens
    /// is in the Browser that its next command reaches. Written again whenever the option differs, for
    /// example after another App Window's connection removed it.
    private func publishBrowserSocket(_ snapshot: TmuxSnapshot) {
        guard link.isOnThisMac, snapshot.serverRunning, shouldConsumeOpenRequests?() ?? true, let socket = snapshot.socketPath,
              let path = serveBrowserAgent?(socket), snapshot.browserSocket != path else { return }
        publishedBrowserSocket = true
        sendView(.setBrowserSocket(path: path))
    }

    /// Writes what the Window shows onto its tmux Window, coalescing bursts of
    /// changes (redirects, quick Tab switching) into one tmux call. While no
    /// server says which write it takes, the change stays dirty.
    private func persistWindow(_ id: String) {
        guard !isShuttingDown else { return }
        let current = generation
        let revision = UUID()
        dirtyBrowsers[id] = revision
        persistWork[id]?.cancel()
        persistWork[id] = scheduler.after(.milliseconds(300)) { [weak self] in
            guard let self, self.generation == current, let browser = self.browsers[id] else { return }
            self.persistWork[id] = nil
            guard let command = self.browserCommand(browser) else { return }
            let view = browser.view
            self.sendView(command) { [weak self] result in
                guard let self, case .success = result else { return }
                browser.savedView = view
                if self.dirtyBrowsers[id] == revision { self.dirtyBrowsers[id] = nil }
            }
        }
    }

    private func browserCommand(_ browser: Browser) -> ViewCommand? {
        switch link.tabWrites {
        case .edits?: browser.viewCommand
        case .wholeList?: .setBrowser(window: browser.windowID, browser: browser.stored)
        case nil: nil
        }
    }

    var pendingBrowserCommands: [ViewCommand] {
        dirtyBrowsers.keys.sorted().compactMap { browsers[$0].flatMap(browserCommand) }
            + (publishedBrowserSocket ? [.setBrowserSocket(path: nil)] : [])
    }

    private func rememberTopics(in snapshot: TmuxSnapshot) {
        // A Host Server writes its Topics' remembered Sessions itself, from each read it makes.
        guard !link.remembersTopics else { return }
        let continuous = snapshot.serverRunning && snapshot.serverID != nil && snapshot.serverID == memoryServerID
        memoryServerID = snapshot.serverRunning ? snapshot.serverID : nil
        for record in records {
            var previous = record
            previous.sessions = rememberedTopics[record.id]?.sessions ?? record.sessions
            if let updated = previous.remembering(snapshot, order: topicConfig.sessionOrder,
                branches: topicBranches, previously: continuous ? windows : []) {
                rememberedTopics[record.id] = updated
                topicSnapshots[record.id] = snapshot
                topicPersistWork[record.id]?.cancel()
                topicPersistWork[record.id] = nil
            }
            schedulePersist(record.id)
        }
    }

    /// Writes the Topic's remembered Sessions after the write delay, unless a write is already waiting or runs.
    private func schedulePersist(_ id: String) {
        guard topicPersistWork[id] == nil, !persistingTopics.contains(id), topicSnapshots[id] != nil else { return }
        topicPersistWork[id] = scheduler.after(.milliseconds(300)) { [weak self] in
            guard let self else { return }
            self.topicPersistWork[id] = nil
            guard !self.changingTopic else { return }
            Task { await self.persistRememberedTopic(id) }
        }
    }

    /// Writes the Sessions that the last snapshot gave the Topic onto its record: a plain update of `sessions`, with
    /// no check that `sessions` is unchanged since the snapshot (ADR 0080). The last write wins, and the save runs
    /// again after each change to the Topic's Windows. A Topic that is gone from the records is not written back.
    private func persistRememberedTopic(_ id: String) async {
        guard let updated = rememberedTopics[id], !persistingTopics.contains(id) else { return }
        persistingTopics.insert(id)
        defer { persistingTopics.remove(id) }
        let wrote: Bool
        do {
            wrote = try await link.writeTopics { try $0.remember(updated.sessions, of: id) }
        } catch {
            Diagnostics.report("remembering Topic \(id): \(error)")
            return
        }
        // A snapshot while the write ran remembered more. It is written next.
        if wrote, rememberedTopics[id]?.sessions != updated.sessions {
            persistingTopics.remove(id)
            schedulePersist(id)
            return
        }
        rememberedTopics[id] = nil
        topicSnapshots[id] = nil
    }

    // MARK: - Keyboard

    func perform(_ action: ConfigAction) {
        switch action {
        case .newAppWindow: onNewAppWindow?()
        case .openSettings: onOpenSettings?()
        case .newTopic: presentNewTopic()
        case .movePane: if link.features.contains(.topics) { presentMovePane(nil) }
        case .moveWindow: presentMoveWindow()
        case .moveSession: if link.features.contains(.topics) { presentMoveSession() }
        case .addSessionToTopic: if link.features.contains(.topics) { presentAddSession() }
        case .newWindowIn: if link.features.contains(.topics) { presentNewWindowIn() }
        case .settleTopic: if link.features.contains(.topics) { presentSettleTopic() }
        case .removeSessionFromTopic:
            if link.features.contains(.topics), !changingTopic, let window = selectedWindow, window.topicID != nil, window.topicID == activeTopicID { removeFromTopic(window) }
        case .forgetTopic: if let id = activeTopicID, records.contains(where: { $0.id == id && $0.settledAt == nil }) { presentForgetTopic(id) }
        case .renameTopic: presentRenameTopic()
        case .setTopicNote: presentSetTopicNote()
        case .moveTopicUp: moveActiveCard(.previous)
        case .moveTopicDown: moveActiveCard(.next)
        case .togglePinTopic: togglePinOfCurrentCard()
        case .markRead: markCurrentRead()
        case .markUnread: changeRead(.unread, in: currentReadTarget)
        case .markAllRead: markAllRead()
        case .toggleSidebar: toggleSidebar()
        case .toggleSidebarMode: toggleSidebarMode()
        case .toggleSidebarRail: toggleSidebarRail()
        case .peekSidebar: peekSidebar()
        case .toggleBench: toggleBenchPresentation()
        case .chooseUnbenched: presentChooseUnbenched()
        case .raiseBenchLine: moveBenchLine(.up)
        case .lowerBenchLine: moveBenchLine(.down)
        case .moveBenchLineAbove: if let card = currentActionCard { moveBenchLine(.above, of: card) }
        case .moveBenchLineBelow: if let card = currentActionCard { moveBenchLine(.below, of: card) }
        case .replaceFromBench: presentReplaceFromBench()
        case .toggleTerminal: toggle(.terminal)
        case .toggleBrowser: toggle(.browser)
        case .toggleGitView: toggleGitView()
        case .toggleChatView: toggleChatView()
        case .toggleMaximize: toggleMaximize()
        case .toggleMaximizeTerminal: toggleMaximize(.terminal)
        case .toggleMaximizeBrowser: toggleMaximize(.browser)
        case .focusTerminal: focus(.terminal)
        case .focusBrowser: focus(.browser)
        case .toggleFocus: toggleFocus()
        case .toggleZoomPane: toggleZoomOfCurrentPane()
        case .closePane: closeCurrentPane()
        case .splitPaneRight: splitCurrentPane(.right)
        case .splitPaneDown: splitCurrentPane(.down)
        case .splitPaneLeft: splitCurrentPane(.left)
        case .splitPaneUp: splitCurrentPane(.up)
        case .splitWindowRight: splitCurrentPane(.right, full: true)
        case .splitWindowDown: splitCurrentPane(.down, full: true)
        case .equalizePanes: equalizePanes()
        case .resizePaneLeft: resizeCurrentPane(.left)
        case .resizePaneRight: resizeCurrentPane(.right)
        case .resizePaneUp: resizeCurrentPane(.up)
        case .resizePaneDown: resizeCurrentPane(.down)
        case .selectPaneLeft: selectPane(.left)
        case .selectPaneRight: selectPane(.right)
        case .selectPaneUp: selectPane(.up)
        case .selectPaneDown: selectPane(.down)
        case .selectPanePrevious: selectPane(.previous)
        case .selectPaneNext: selectPane(.next)
        case .findInPane: showFindInPane()
        case .findInPage: browserCommand { $0.activeTab?.showFind() }
        case .selectNextTab: browserCommand { $0.selectTab(offset: 1) }
        case .selectPrevTab: browserCommand { $0.selectTab(offset: -1) }
        case .browserBack: browserCommand { $0.activeTab?.goBack() }
        case .browserForward: browserCommand { $0.activeTab?.goForward() }
        case .closeTab: browserCommand { $0.closeActiveTab() }
        case .reopenClosedTab: currentBrowser?.reopenClosedTab()
        case .selectCard1, .selectCard2, .selectCard3, .selectCard4, .selectCard5,
             .selectCard6, .selectCard7, .selectCard8, .selectCard9,
             .selectWindow1, .selectWindow2, .selectWindow3, .selectWindow4, .selectWindow5,
             .selectWindow6, .selectWindow7, .selectWindow8, .selectWindow9,
             .selectTab1, .selectTab2, .selectTab3, .selectTab4, .selectTab5,
             .selectTab6, .selectTab7, .selectTab8, .selectTab9:
            if let selection = action.quickSwitchSelection { quickSwitch(selection) }
        case .toggleLastWindow: selectLastWindow()
        case .peekNextCard: peekStep(.next)
        case .peekPrevCard: peekStep(.previous)
        case .peekToggleBench: toggleBench()
        case .selectNextWindow, .selectPrevWindow, .selectNextTopicWindow, .selectPrevTopicWindow,
             .selectNextSession, .selectPrevSession, .selectNextTopic, .selectPrevTopic:
            guard let step = action.step else { return }
            // Windows and Tabs share their step keys: with the Browser's Focus, a Window step goes to a Tab.
            if browserHasFocus, step.level == .window || step.level == .topicWindow {
                browserCommand { $0.selectTab(offset: step.direction == .next ? 1 : -1) }
            } else {
                self.step(step.level, step.direction)
            }
        }
    }

    /// Opens Find in Pane over the Terminal, or selects its query while it is open.
    func showFindInPane() {
        guard selectedWindow != nil, terminal != nil, !showsPage, panelLayout.shows(.terminal) else { return }
        paneFinder.show()
    }

    /// `ui.find_colors` as tmux styles.
    private var findStyles: PaneSearch.Styles {
        let (match, current) = config.findColors.highlights
        return PaneSearch.Styles(match: match.tmuxStyle, current: current.tmuxStyle)
    }

    /// Closes Find in Pane, which leaves copy mode, and gives Focus back to the Terminal.
    func closeFindInPane() {
        paneFinder.close()
        focusTerminal()
    }

    /// Runs a `keybindings.find` action on the find bar whose field has Focus. False passes the key on.
    private func performFind(_ action: FindAction) -> Bool {
        if paneFinder.isShown, paneFinder.findFieldHasFocus {
            switch action {
            case .next: paneFinder.findNext()
            case .prev: paneFinder.findPrevious()
            case .close: closeFindInPane()
            }
            return true
        }
        if paneFinder.isShown, action == .close, terminalHasFocus {
            // tmux gives the key to the active Pane. Only the searched Pane's close ends the search (ADR 0051).
            return paneFinder.closeIfPaneIsActive()
        }
        guard let browser = currentBrowser, let tab = browser.activeTab, tab.isFindShown, tab.findFieldHasFocus else { return false }
        switch action {
        case .next: tab.findNext()
        case .prev: tab.findPrevious()
        case .close:
            tab.closeFind()
            browser.requestFocus()
        }
        return true
    }

    func toggleZoomOfCurrentPane() {
        runOnCurrentPane { pane, _ in .resizePane(target: pane, by: .zoom) }
    }

    /// Splits the current Pane with tmux's own `split-window`, whatever the tmux config binds, so the new Pane is on
    /// `side` and starts in the current Pane's folder. With `full`, the new Pane spans the Window's whole edge on
    /// `side`, as `split-window -f` does; an older Host Server makes a normal split.
    func splitCurrentPane(_ side: PaneDirection, full: Bool = false) {
        runOnCurrentPane { pane, _ in .splitPane(target: pane, side: side, full: full ? true : nil) }
    }

    /// Runs a command that names its own Pane, and reads what it changed.
    private func runOnPane(_ command: ViewCommand, onFailure: @escaping () -> Void = {}) {
        readGeneration += 1
        pendingReads += 1
        readSnapshotPending = true
        let finished = { [weak self] in
            guard let self else { return }
            pendingReads -= 1
            readGeneration += 1
            refresh()
        }
        let sent = sendView(command) { result in
            if case .failure = result { onFailure() }
            finished()
        }
        if !sent {
            onFailure()
            finished()
        }
    }

    /// Makes another Pane of the current Window active with tmux's select-pane, whatever the tmux config binds:
    /// the previous and next Panes in tmux's order of the Window, the directions from the current Pane.
    private func selectPane(_ move: PaneMove) {
        switch move {
        case .previous, .next: runOnCurrentPane { _, window in .selectPane(target: window, move: move) }
        case .up, .down, .left, .right: runOnCurrentPane { pane, _ in .selectPane(target: pane, move: move) }
        }
    }

    /// Moves the current Pane's border by 10 cells, as Ghostty's resize_split does.
    private func resizeCurrentPane(_ direction: PaneDirection) {
        runOnCurrentPane { pane, _ in .resizePane(target: pane, by: .border(direction, cells: 10)) }
    }

    /// The Config's keybinds, which act before the terminal, Browser and menu
    /// see the key, so they win over Ghostty and page keybinds. ⌘W never
    /// closes the app window (which would quit Muxify).
    /// Other keys in the terminal are left to Ghostty/tmux bindings.
    private func installKeyMonitor() {
        systemKeyDownAge = { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp]) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyEvent(event)
        }
    }

    @discardableResult
    func performConfiguredShortcut(_ trigger: KeyTrigger) -> Bool {
        guard !isShuttingDown else { return false }
        guard let action = heldPeekAction(for: trigger) ?? config.keybinds.action(for: trigger, focus: keyFocus) else { return false }
        // The peek keys belong to the held peek: without it the key goes on to the Terminal, the Browser or the menu.
        if action.actsOnlyInHeldPeek, !sidebarPeek.isHeld { return false }
        // The peek opens first, so the step shows its card in the peek.
        holdPeek(for: action, pressedAs: trigger)
        perform(action)
        return true
    }

    /// The peek key that `trigger` presses in the held peek, or nil. The held peek's keys win over every other key,
    /// so ⇧⌘B over a step key's ⇧⌘ shows the Bench and does not toggle the Browser.
    private func heldPeekAction(for trigger: KeyTrigger) -> ConfigAction? {
        guard case .held(let keeper, _) = sidebarPeek else { return nil }
        return config.keybinds.action(for: keeper.peekKey(trigger), focus: keyFocus).flatMap { $0.actsOnlyInHeldPeek ? $0 : nil }
    }

    private static let closeWindow = KeyTrigger(modifiers: .command, key: .character("w"))

    #if DEBUG
    /// Performs the keybind action as its key does, with no key: only while the side it requires has Focus (ADR
    /// 0042). False when it does not act. For the test driver's `keybind` (scripts/verify/README.md).
    func performKeybind(_ action: ConfigAction) -> Bool {
        guard !isShuttingDown, action.acts(whileFocus: keyFocus), !action.actsOnlyInHeldPeek || sidebarPeek.isHeld else { return false }
        perform(action)
        return true
    }

    /// Delivers a key press as AppKit does, without the keyboard: the keybinds,
    /// then the App Window's views, then the menu (scripts/verify/README.md).
    func deliverKeyDown(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        guard let window = terminalHost.window,
              let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                           isARepeat: false, keyCode: keyCode),
              let passed = handleKeyEvent(event) else { return }
        if !window.performKeyEquivalent(with: passed) { _ = NSApp.mainMenu?.performKeyEquivalent(with: passed) }
    }
    #endif

    func handleKeyEvent(_ event: NSEvent) -> NSEvent? {
        guard !isShuttingDown, let window = terminalHost.window, event.window === window else { return event }
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            receivePeekInput(.mouseDown)
            if let content = window.contentView, let configBanner {
                let point = content.convert(event.locationInWindow, from: nil)
                if configBanner.contains(CGPoint(x: point.x, y: content.isFlipped ? point.y : content.bounds.height - point.y)) { return event }
            }
            let point = terminalHost.convert(event.locationInWindow, from: nil)
            if waitingForPanes, terminalHost.bounds.contains(point), !palette.isOpen { return nil }
            clickedPanes(at: CGPoint(x: point.x, y: terminalHost.isFlipped ? point.y : terminalHost.bounds.height - point.y))
            return event
        case .leftMouseUp:
            releasedPanes()
            return event
        default: break
        }
        if event.type == .flagsChanged {
            receiveModifiers(KeyTrigger.Modifiers(event.modifierFlags))
            return event
        }
        if event.type == .keyUp {
            receiveHintInput(.keyUp(event.keyCode))
            return event
        }
        guard KeyDeliveries.isFirst(event) else { return event }
        receiveHintInput(.keyDown(event.keyCode))
        guard let trigger = KeyTrigger(event) else { return event }
        if palette.handle(trigger, in: event) { return nil }
        // A key that composes text in an input method stays with the field.
        let composing = (event.window?.firstResponder as? NSTextView)?.hasMarkedText() == true
        return handleKey(trigger, in: window, composing: composing) ? nil : event
    }

    /// The modifier keys that are down now. Held alone, they show the Hints after the hold delay; an open palette
    /// hides them.
    func receiveModifiers(_ modifiers: KeyTrigger.Modifiers) {
        receiveHintInput(.modifiers(modifiers))
        if palette.isOpen { receiveHintInput(.reset) }
    }

    /// A key down in the App Window `window` that the open palette did not take. In order: the Sidebar peek and its keys, the Git View's keys, the
    /// find keys (not while an input method composes text), a palette's keybinding, the Config's keybinds. True when
    /// one of them took the key; false passes it on to the view with Focus and to the menu.
    func handleKey(_ trigger: KeyTrigger, in window: NSWindow?, composing: Bool = false) -> Bool {
        if !composing, trigger.modifiers.isEmpty || sidebarPeek.isHeld,
           trigger.key == .special(.escape), sidebarPeek.isShown, sidebarRailShown {
            sidebarPeek = .closed
            return true
        }
        if heldPeekAction(for: trigger) != nil { return performConfiguredShortcut(trigger) }
        if currentGitView?.handle(trigger, in: window) == true { return true }
        let config = self.config
        if !composing, let action = config.findKeybinds.action(for: trigger), performFind(action) { return true }
        if let target = config.commandPalettes.first(where: { $0.triggers.contains(trigger) }) {
            palette.toggle(target)
            return true
        }
        if performConfiguredShortcut(trigger) { return true }
        if config.keybinds.suppressesDefaultAppWindowShortcut(trigger, focus: keyFocus) { return true }
        // ⌘W that no keybind took goes on to Ghostty from the Terminal, and
        // elsewhere does nothing, so it never closes the App Window.
        return trigger == Self.closeWindow && !terminalHasFocus
    }
}

// MARK: - muxify:// URLs

extension WorkspaceStore {
    /// Scriptable entry points, e.g. from a shell inside tmux:
    ///   open "muxify://open?url=localhost:3000&window=$(tmux display -p '#{window_id}')"
    ///   open "muxify://select?window=@12"
    ///   open "muxify://select?topic=5c1e…"
    ///   open "muxify://select?host=desktop&session=game" (an Environment's machine; `AppWindows` finds its App Window)
    ///   open "muxify://toggle-browser"
    func handle(_ url: URL) {
        guard url.scheme == "muxify" else { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let value = { (name: String) in items.first { $0.name == name }?.value }

        switch url.host {
        case "topic":
            do { enqueueTopicRequest(try EnvironmentRequest(url: url)) }
            catch { showTopicFailure(error) }
        case "select":
            if let id = value("window") { select(.window(id)) }
            else if let name = value("session") { select(.session(name)) }
            else if let id = value("topic") { select(.topic(id)) }
        case "open":
            guard let input = value("url"), let target = Omnibox.url(for: input) else { return }
            openInBrowser(target, windowID: value("window"))
        case "toggle-browser":
            toggle(.browser)
        default:
            Diagnostics.report("unknown URL \(url)")
        }
    }
}

// MARK: - libghostty actions

extension WorkspaceStore: @preconcurrency GhosttyRuntimeDelegate {
    func ghosttyPasteAttachments(from pasteboard: NSPasteboard, into view: TerminalSurfaceView) -> Bool {
        // Preserve Local file drops, including directory paths. Raw clipboard
        // images are staged locally; Remote files must be transferred first.
        if link.isOnThisMac, pasteboard.types?.contains(.fileURL) == true { return false }
        do {
            guard let attachments = try TerminalAttachments.capture(pasteboard) else { return false }
            guard let terminal, view.isDescendant(of: terminal), isConnected, isLinked,
                  let client = clientTTY ?? terminal.ttyName else {
                attachments.removeLocalCopy()
                showAttachmentStatus("Could not paste: the Terminal is not connected.")
                return true
            }
            let statusID = showAttachmentStatus(link.isOnThisMac ? "Preparing attachment…" : "Uploading attachment…", dismiss: false)
            send({ try await $0.pasteAttachments(attachments, client: client) }) { [weak self] result in
                guard let self, self.attachmentStatusID == statusID else { return }
                switch result {
                case .success: self.showAttachmentStatus("Attachment pasted.")
                case .failure(let error): self.showAttachmentStatus("Could not paste attachment: \(error)")
                }
            }
        } catch {
            showAttachmentStatus("Could not prepare attachment: \(error)")
        }
        return true
    }

    @discardableResult
    private func showAttachmentStatus(_ message: String, dismiss: Bool = true) -> UUID {
        let id = UUID()
        attachmentStatusID = id
        attachmentStatus = message
        if dismiss {
            scheduler.after(.seconds(8)) { [weak self] in
                guard let self, attachmentStatusID == id else { return }
                attachmentStatus = nil
            }
        }
        return id
    }

    func ghosttyOpenURL(_ url: URL) {
        // Cmd+click on a link in the terminal opens it as a Tab in this Window's Browser, with Focus on the page.
        if let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) {
            openInBrowser(url)
            currentBrowser?.requestFocus()
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    func ghosttyThemeChanged(_ theme: TerminalTheme) {
        self.theme = theme
        reportColours()
    }

    /// Makes this App Window the one that writes the Colour Reports, which writes them now, or stops its writes.
    func setWritesColourReports(_ writes: Bool) {
        guard writes || writesColourReports else { return }
        writesColourReports = writes
        // The write covers every Pane of the Terminal's Session, so a taken Window has its colours back.
        if writes { isWindowTaken = false; takenWindow = nil }
        reportColours()
    }

    // MARK: - The screen in use writes the colours (ADR 0098)

    // The Mac app decides; the Listener only reports what it heard and writes when asked. tmux does not say which
    // Client changed the focus, so only the screen whose user made the change knows it.

    /// The Terminal's key or mouse input. When no other screen took the shown Window, it notes the time and reads one
    /// Boolean: no tmux call, lock or allocation, so typing costs nothing more. Otherwise it writes that Window once,
    /// as the next key takes the Window's size back.
    func ghosttyTerminalInput() {
        lastTerminalInput = scheduler.now
        guard isWindowTaken else { return }
        takeWindowBack()
    }

    private func takeWindowBack() {
        isWindowTaken = false
        guard let window = takenWindow else { return }
        takenWindow = nil
        writeColours(to: window)
    }

    /// A focus change in the Window that the Terminal shows: this Mac's user's when Muxify started it or the Terminal
    /// had input within `ownFocusChangeDelay`, which writes the Window; another screen's otherwise, such as Muxify
    /// Mobile's, which marks the Window taken.
    private func focusChanged(in window: String) {
        let time = scheduler.now
        let own = [lastTerminalInput, lastFocusCommand].contains { time.timeIntervalSince($0) <= Self.ownFocusChangeDelay }
        if own {
            isWindowTaken = false
            takenWindow = nil
            writeColours(to: window)
        } else {
            markTaken(window)
        }
    }

    private func markTaken(_ window: String) {
        takenWindow = window
        isWindowTaken = true
    }

    /// Only the key App Window writes.
    private func writeColours(to window: String) {
        guard writesColourReports else { return }
        link.reportColours(toWindow: window)
    }

    /// Whether `command` can change the focus in the Terminal's Session, so that a focus change right after it is
    /// Muxify's own.
    private static func changesFocus(_ command: ViewCommand) -> Bool {
        switch command {
        case .selectPane, .switchClient, .splitPane:
            true
        case .resizePane, .selectLayout, .setLastWindow, .setAgentUnread, .setBrowser, .setBrowserView, .clearOpenRequests,
             .setBrowserSocket, .activePane, .paneIsActive, .findInPane, .cancelFind, .capturePane, .sendKeys,
             .newWindow, .killSession, .clientPane, .paste, .startPending:
            false
        }
    }

    /// Tells the link whether the header shows the Session and its Windows (`ui.status_line`), so that tmux's status line
    /// does not show them a second time (ADR 0099): now, and again each time this App Window's Config changes it.
    private func followStatusLineSetting() {
        let current = generation
        let hides = withObservationTracking { config.statusLine.enabled } onChange: { [weak self] in
            // Called before the change is stored: read the new Config on the next turn.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == current else { return }
                    self.followStatusLineSetting()
                }
            }
        }
        guard hides != toldHidesStatusLine else { return }
        toldHidesStatusLine = hides
        link.hideStatusLine(hides)
    }

    /// Tells the link the Terminal's colours while this is the key App Window, so programs in the Terminal's Session
    /// get them as the answer to a colour question (ADR 0095), and no colours otherwise, so it writes none. The key App
    /// Window calls it again when it becomes key: the screen in use writes last.
    func reportColours() {
        link.reportColours(writesColourReports ? theme?.colours : nil)
    }

    func ghosttyReloadConfig() {
        reloadConfig()
    }

    func ghosttyNewTab() { newWindow() }
    func ghosttyNewWindow() { onNewAppWindow?() }

    func ghosttyNewSplit(_ direction: ghostty_action_split_direction_e) {
        let side: PaneDirection = switch direction {
        case GHOSTTY_SPLIT_DIRECTION_LEFT: .left
        case GHOSTTY_SPLIT_DIRECTION_DOWN: .down
        case GHOSTTY_SPLIT_DIRECTION_UP: .up
        default: .right
        }
        splitCurrentPane(side)
    }

    func ghosttyGotoSplit(_ direction: ghostty_action_goto_split_e) {
        switch direction {
        case GHOSTTY_GOTO_SPLIT_PREVIOUS: selectPane(.previous)
        case GHOSTTY_GOTO_SPLIT_NEXT: selectPane(.next)
        case GHOSTTY_GOTO_SPLIT_UP: selectPane(.up)
        case GHOSTTY_GOTO_SPLIT_DOWN: selectPane(.down)
        case GHOSTTY_GOTO_SPLIT_LEFT: selectPane(.left)
        default: selectPane(.right)
        }
    }

    func ghosttyToggleSplitZoom() { toggleZoomOfCurrentPane() }
    func ghosttyStartSearch() { showFindInPane() }

    func ghosttyEqualizeSplits() { equalizePanes() }

    /// Spreads the current Window's Panes out evenly with tmux's own `select-layout -E`, whatever the tmux config
    /// binds.
    func equalizePanes() {
        runOnCurrentPane { pane, _ in .selectLayout(target: pane) }
    }

    var canSavePaneRecording: Bool { PaneRecorder.isOn && (terminal as? NativePanes)?.activePane != nil }

    /// Writes the recording of the active Pane to files, and says where they are.
    func savePaneRecording(to files: PaneRecordingFiles = Diagnostics.recordings) {
        guard canSavePaneRecording, let panes = terminal as? NativePanes else { return }
        let info = Bundle.main.infoDictionary
        let app = "Muxify \(info?["CFBundleShortVersionString"] as? String ?? "-") (\(info?["CFBundleVersion"] as? String ?? "-"))"
        panes.recording { recording in
            Task.detached(priority: .userInitiated) { [weak self] in
                let saved = Result { try files.save(recording, app: app) }
                let same = recording.sameText
                await MainActor.run { self?.showSaved(saved, sameText: same) }
            }
        }
    }

    private func showSaved(_ saved: Result<URL, any Error>, sameText: Bool?) {
        switch saved {
        case .success(let folder):
            let title = switch sameText {
            case true: "Saved. The Pane has the same text as tmux"
            case false: "Saved. The Pane has other text than tmux"
            case nil: "Saved, without the text of tmux"
            }
            pills.show(Pill(.explanation, title: title, value: (folder.path as NSString).abbreviatingWithTildeInPath))
        case .failure(let error):
            let reason = (error as? PaneRecordingError)?.reason ?? error.localizedDescription
            Diagnostics.report("cannot save the Pane recording: \(reason)")
            pills.show(Pill(.explanation, title: "The Pane recording is not saved", value: reason))
        }
    }

    func ghosttyGotoTab(_ tab: Int32) {
        switch tab {
        case GHOSTTY_GOTO_TAB_PREVIOUS.rawValue: step(.window, .previous)
        case GHOSTTY_GOTO_TAB_NEXT.rawValue: step(.window, .next)
        case GHOSTTY_GOTO_TAB_LAST.rawValue: navigateWindows(.last)
        default: navigateWindows(.position(Int(tab)))
        }
    }

    func ghosttySurfaceClosed(_ view: TerminalSurfaceView) { terminalClosed(view) }

    /// Ghostty closed `view`: after its Client exited, the store follows the exit; a close request while the Client
    /// still runs keeps it. A store test closes its own Terminal here.
    func terminalClosed(_ view: any Terminal) {
        // A Surface inside native Panes is theirs to close.
        if let panes = terminal as? NativePanes, view !== panes, view.isDescendant(of: panes) {
            if let surface = view as? TerminalSurfaceView { panes.surfaceClosed(surface) }
            return
        }
        guard view === terminal else {
            view.close()
            return
        }
        // A close request (e.g. cmd+w) while tmux is still attached: keep the client.
        guard view.processExited else { return }
        link.updateLocalClient(nil)
        if let command = pendingAttachment {
            pendingAttachment = nil
            route(.commandFinished(command, .failure, lastStartedRead: lastStartedRead))
        }
        view.close()
        revealWindow()
        terminal = nil
        clientTTY = nil
        terminalHost.show(nil)
        // Native Panes' source knows how its Client ended. The link reads that from the other Terminal's script.
        // A control client gets the same clean end after a kill-server as after the last Session's end, so with the
        // server gone both count as a kill-server, which keeps the App Window open.
        let paneEnd = view.clientEnd
        let tmuxStopped = AttachmentEnd(exitStatus: 1, failureMessage: "The tmux server ended.", shouldReconnect: false, closedSnapshot: nil)
        // tmux picked no Window, as on a server with no Session: the other Terminal's script says why, and offers one.
        if let panes = view as? NativePanes, panes.shownWindow == nil {
            attachesOwnClient = true
            return transition(to: activeEnvironment)
        }
        if let end = link.attachmentEnd.map({ paneEnd ?? $0 }) {
            guard paneEnd?.exitStatus == 0 else { return remoteTerminalEnded(end) }
            let current = generation
            link.readClosedSnapshot { [weak self] snapshot in
                guard let self, generation == current, terminal == nil else { return }
                if snapshot?.serverRunning == false { return remoteTerminalEnded(tmuxStopped) }
                remoteTerminalEnded(AttachmentEnd(exitStatus: end.exitStatus, failureMessage: end.failureMessage,
                                                  shouldReconnect: end.shouldReconnect, closedSnapshot: snapshot))
            }
            return
        }
        // A read already under way may still list the Session, so only a read that starts after this one decides.
        exitedAfterRead = lastStartedRead
        // Read only once the server is gone.
        clientExitStatus = paneEnd == nil ? link.localClientExitStatus : tmuxStopped.exitStatus
        refresh()
    }

    /// A Remote Environment's Terminal ended: `end` says how, with the inventory that was left.
    private func remoteTerminalEnded(_ end: AttachmentEnd) {
        // Any snapshot submitted before exit belongs to the old live
        // attachment and must not overwrite the final inventory.
        isRefreshing = false
        refreshAgain = false
        readAgain = nil
        link.stopListening()
        isConnected = false
        let message = end.failureMessage
        if end.exitStatus == 0 {
            if let snapshot = end.closedSnapshot {
                terminalMessage = nil
                // As on this Mac: a clean exit with the server gone means the last Session ended, even when no
                // read saw the Session go before the server did.
                clientExitStatus = end.exitStatus
                // The remote home, for Start a Session… when no Session is left.
                homeDirectory = snapshot.homeDirectory ?? homeDirectory
                lastStartedRead += 1
                apply(snapshot, readNumber: lastStartedRead, attachIfNeeded: false)
                // apply may have started a recovery on another connection.
                if isTransitioning { return }
                if followEndedSession() { return }
                if hasNoSessions {
                    environmentStatus = "No tmux Sessions in \(environmentName)"
                    offerStartSession()
                    return
                }
            }
            environmentStatus = "Detached from \(environmentName)"
            terminalMessage = "Detached from remote tmux."
        } else {
            environmentStatus = "Disconnected from \(environmentName)"
            terminalMessage = message.isEmpty ? "SSH connection closed." : message
        }
        if end.shouldReconnect {
            let delay = min(pow(2, Double(min(reconnectAttempt, 5))), 30)
            reconnectAttempt += 1
            environmentStatus += ". Reconnecting in \(Int(delay))s…"
            let current = generation
            reconnectWork = scheduler.after(.seconds(delay)) { [weak self] in
                guard let self, generation == current else { return }
                transition(to: activeEnvironment, picksLatestSession: false)
            }
        }
    }

    /// After the Terminal's Client exits: when its Session ended with its last Window, not by a detach, opens the
    /// first Session left, or closes the App Window when none is left. False after a detach, or when tmux stopped.
    private func followEndedSession() -> Bool {
        guard clientSessionEnded else { return false }
        guard let first = windows.first else {
            onCloseAppWindow?()
            return true
        }
        let next = windows.first { $0.sessionID == first.sessionID && $0.isActive } ?? first
        reconnectAttempt = 0
        route(.attach(WindowID(rawValue: next.id)), target: Target(next))
        return true
    }
}

/// Plain AppKit container the SwiftUI layout embeds; the terminal surface view
/// is swapped in and out of it without SwiftUI recreating anything.
final class TerminalHostView: NSView {
    private weak var current: NSView?
    /// Called when the window's first responder changes, so the Focus marker follows Focus however it moved.
    var onFirstResponderChange: @MainActor () -> Void = {}
    /// Where the pointer is, from the top left; nil while it is elsewhere. A tracking area hears it over the Terminal and
    /// over what SwiftUI draws there, and takes no click, drag, scroll or cursor from either.
    var onPointerMove: @MainActor (CGPoint?) -> Void = { _ in }
    /// Called when the Terminal has a new size, or a new Terminal shows.
    var onResize: @MainActor () -> Void = {}
    private var responderObservation: NSKeyValueObservation?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        responderObservation = window?.observe(\.firstResponder, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.onFirstResponderChange() } }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // `.inVisibleRect` follows the view's size, so one tracking area lasts as long as the view.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .inVisibleRect, .activeAlways], owner: self))
    }

    required init?(coder: NSCoder) { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        onResize()
    }

    override func mouseEntered(with event: NSEvent) { pointerMoved(event) }
    override func mouseMoved(with event: NSEvent) { pointerMoved(event) }
    override func mouseExited(with event: NSEvent) { onPointerMove(nil) }

    private func pointerMoved(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        onPointerMove(CGPoint(x: point.x, y: isFlipped ? point.y : bounds.height - point.y))
    }

    private var previous: NSView?

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return previous == nil ? hit : self
    }

    func reveal() {
        previous?.removeFromSuperview()
        previous?.alphaValue = 1
        previous = nil
        current?.alphaValue = 1
    }

    func show(_ view: NSView?, behindCurrent: Bool = false) {
        if behindCurrent, previous == nil {
            previous = current
            previous?.alphaValue = 0.5
        } else {
            if !behindCurrent { reveal() }
            current?.removeFromSuperview()
        }
        current = view
        guard let view else { return }
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        view.alphaValue = previous == nil ? 1 : 0
        addSubview(view)
        onResize()
    }
}
