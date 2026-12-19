import Foundation
import MuxifyCore

enum QuickSwitchSelection {
    case card(Int), window(Int), tab(Int)
}

extension ConfigAction {
    var quickSwitchSelection: QuickSwitchSelection? {
        switch self {
        case .selectCard1: .card(1)
        case .selectCard2: .card(2)
        case .selectCard3: .card(3)
        case .selectCard4: .card(4)
        case .selectCard5: .card(5)
        case .selectCard6: .card(6)
        case .selectCard7: .card(7)
        case .selectCard8: .card(8)
        case .selectCard9: .card(9)
        case .selectWindow1: .window(1)
        case .selectWindow2: .window(2)
        case .selectWindow3: .window(3)
        case .selectWindow4: .window(4)
        case .selectWindow5: .window(5)
        case .selectWindow6: .window(6)
        case .selectWindow7: .window(7)
        case .selectWindow8: .window(8)
        case .selectWindow9: .window(9)
        case .selectTab1: .tab(1)
        case .selectTab2: .tab(2)
        case .selectTab3: .tab(3)
        case .selectTab4: .tab(4)
        case .selectTab5: .tab(5)
        case .selectTab6: .tab(6)
        case .selectTab7: .tab(7)
        case .selectTab8: .tab(8)
        case .selectTab9: .tab(9)
        default: nil
        }
    }

    /// The peek keys act only while the held Sidebar peek is open.
    var actsOnlyInHeldPeek: Bool { self == .peekNextCard || self == .peekPrevCard || self == .peekToggleBench }

    var step: (level: StepLevel, direction: StepDirection)? {
        switch self {
        case .selectNextWindow: (.window, .next)
        case .selectPrevWindow: (.window, .previous)
        case .selectNextTopicWindow: (.topicWindow, .next)
        case .selectPrevTopicWindow: (.topicWindow, .previous)
        case .selectNextSession: (.session, .next)
        case .selectPrevSession: (.session, .previous)
        case .selectNextTopic: (.topic, .next)
        case .selectPrevTopic: (.topic, .previous)
        default: nil
        }
    }
}

enum StepLevel {
    case window, topicWindow, session, topic
}

enum StepDirection {
    case next, previous
}

enum QuickSwitchTarget: Hashable {
    /// `boardSession` is a Board Session's card on the Board, by its id. The Bench line is never a target.
    case topic(String), boardSession(String), session(String), window(String), tab(UUID), terminal
    /// A card of another shown Environment on the one Board, by its item id (ADR 0141).
    case environmentCard(String)
    /// A Session of another shown Environment in Sessions mode, by its item id (ADR 0143).
    case environmentSession(String)

    var accessibilityID: String {
        switch self {
        case .topic(let id): "hint-topic-" + id
        case .boardSession(let id): "hint-board-session-" + id
        case .session(let id): "hint-session-" + id
        case .window(let id): "hint-window-" + id
        case .tab(let id): "hint-tab-" + id.uuidString
        case .terminal: "hint-terminal"
        case .environmentCard(let id): "hint-environment-card-" + id
        case .environmentSession(let id): "hint-" + id
        }
    }
}

struct QuickSwitchTargets {
    /// The targets of Select Card 1 to 9, by number. The Bench line has none: it is no card.
    let cards: [QuickSwitchTarget]
    let windows: [QuickSwitchTarget]
    /// The Windows a Topic Window step goes through: the Active Topic's in Sidebar order in the Board view, the
    /// Session's in Sessions mode.
    let topicWindows: [QuickSwitchTarget]
    let tabs: [QuickSwitchTarget]
    /// The Sessions a Session step goes through: every Session in Sessions mode, the Active Topic's in the Board view.
    let sessions: [QuickSwitchTarget]
    /// Pinned cards and the other cards above the Bench line, including Board Sessions.
    let topics: [QuickSwitchTarget]
    /// The cards the peek keys go through: `topics`, and the Benched cards after them while the Bench shows.
    var peekCards: [QuickSwitchTarget] = []

    func target(for selection: QuickSwitchSelection) -> QuickSwitchTarget? {
        let targets: [QuickSwitchTarget]
        let position: Int
        switch selection {
        case .card(let value): targets = cards; position = value
        case .window(let value): targets = windows; position = value
        case .tab(let value): targets = tabs; position = value
        }
        guard (1...9).contains(position), position <= targets.count else { return nil }
        return targets[position - 1]
    }

    /// Wraps at both ends. Without `current` in the list, next starts at the first target and previous at the last.
    func step(_ level: StepLevel, _ direction: StepDirection, from current: QuickSwitchTarget?) -> QuickSwitchTarget? {
        let targets = switch level {
        case .window: windows
        case .topicWindow: topicWindows
        case .session: sessions
        case .topic: topics
        }
        return Self.step(through: targets, direction, from: current)
    }

    /// A step of the peek keys. While the Bench shows, it goes on past the Bench line through the Benched cards.
    func peekStep(_ direction: StepDirection, from current: QuickSwitchTarget?) -> QuickSwitchTarget? {
        Self.step(through: peekCards, direction, from: current)
    }

    private static func step(through targets: [QuickSwitchTarget], _ direction: StepDirection,
                             from current: QuickSwitchTarget?) -> QuickSwitchTarget? {
        guard !targets.isEmpty else { return nil }
        guard let index = current.flatMap(targets.firstIndex(of:)) else {
            return direction == .next ? targets.first : targets.last
        }
        let offset = direction == .next ? 1 : -1
        return targets[(index + offset + targets.count) % targets.count]
    }
}

extension QuickSwitchTargets {
    /// `sessions` are the cards of Sessions mode, in its order.
    init(model: BoardModel, sessions: [SessionsListItem], windows: [TmuxWindow], tabIDs: [UUID]) {
        // No Topic Sessions get no number: the Board shows at most one of them, and only while it is open.
        // Numbered jumps can reach a visible Benched card. Topic steps always stop at the Bench line; the peek keys
        // go on to the Benched cards while the Bench shows.
        // The card keys, the Topic steps and the peek keys reach the cards of every shown Environment (ADR 0141, 0142).
        let cards: [QuickSwitchTarget] = model.list.compactMap(\.quickSwitchTarget)
        let topics = model.itemsAboveBenchLine.compactMap(\.quickSwitchTarget)
        let allSessions = sessions.map(\.quickSwitchTarget)
        let sessionWindows = windows.map { QuickSwitchTarget.window($0.id) }
        let shown = model.mode == .board ? Self.sessions(of: model) : nil
        let topicWindows = model.activeTopicWindows.map { $0.map { QuickSwitchTarget.window($0.id) } }
        self.init(cards: model.mode == .board ? cards : allSessions, windows: sessionWindows,
                  topicWindows: topicWindows ?? shown.map { $0.flatMap(\.windows).map { .window($0.id) } } ?? sessionWindows,
                  tabs: tabIDs.map { .tab($0) }, sessions: shown.map { $0.map { .session($0.id.session) } } ?? allSessions,
                  topics: topics, peekCards: model.mode == .board && model.isBenchShown == true ? cards : topics)
    }

    /// The Sessions the Active Topic's card shows. No Topic has no card, so it gives its Sessions that have no
    /// Board Session card of their own.
    private static func sessions(of model: BoardModel) -> [BoardModel.Session] {
        let shown: [BoardModel.Session]
        switch model.activeTopic {
        case nil: shown = []
        case .noTopic:
            let carded = Set(model.rows.flatMap(\.sessions).map(\.id.session))
            shown = model.noTopicSessions.filter { !carded.contains($0.id.session) }
        case let active?:
            // A Settled Topic the user went to has its card in the Settled group, not in the rows.
            shown = model.activeCard?.sessions ?? []
        }
        return shown.filter { !$0.windows.isEmpty }
    }
}

extension TopicGroupID {
    var quickSwitchTarget: QuickSwitchTarget? {
        switch self {
        case .topic(let id): .topic(id)
        case .session(let id): .boardSession(id)
        case .noTopic: nil
        }
    }
}

extension WorkspaceStore {
    /// The Windows that ⌘1…⌘9, Next Window, Previous Window and Last Window go through: the Topic Windows of the Active
    /// Topic on the Board, and the Windows of the current Session in Sessions mode and for No Topic (ADR 0128).
    var quickSwitchWindows: [TmuxWindow] {
        if let topicWindows = board.activeTopicWindows { return topicWindows }
        guard let current = selectedWindow else { return [] }
        return windows.filter { $0.sessionID == current.sessionID }
    }

    var quickSwitchTargets: QuickSwitchTargets {
        QuickSwitchTargets(model: board, sessions: sessionsList, windows: quickSwitchWindows,
                           tabIDs: currentBrowser?.tabs.map(\.id) ?? [])
    }

    var hintPresentation: HintPresentation {
        HintPresentation(modifiers: palette.isOpen ? nil : hintHold.visibleModifiers,
                         keybinds: config.keybinds, targets: quickSwitchTargets,
                         sidebar: sidebarShown && sessionsVisible,
                         browser: panelLayout.shows(.browser), terminal: hasTerminalView && panelLayout.shows(.terminal)
                            && !showsPage, config: config.hints)
    }

    func receiveHintInput(_ event: HintHoldState.Event) {
        hintHold.configure(delay: config.hints.holdDelay)
        hintHold.receive(event)
        receivePeekInput(PeekGesture.Event(event))
        holdOrder()
    }

    func quickSwitch(_ selection: QuickSwitchSelection) {
        if let target = quickSwitchTargets.target(for: selection) { go(to: target) }
    }

    /// Where a step goes from the selected Window, its Session or the Active Topic's row.
    func stepTarget(_ level: StepLevel, _ direction: StepDirection) -> QuickSwitchTarget? {
        let current: QuickSwitchTarget? = switch level {
        case .window, .topicWindow: selectedWindow.map { .window($0.id) }
        case .session: selectedWindow.map { .session($0.sessionID) }
        case .topic:
            board.activeTopic?.quickSwitchTarget
        }
        return quickSwitchTargets.step(level, direction, from: current)
    }

    func step(_ level: StepLevel, _ direction: StepDirection) {
        if let target = stepTarget(level, direction) { go(to: target) }
    }

    /// A peek key's step from the Active Topic's card, into the Benched cards while the Bench shows in the peek.
    func peekStep(_ direction: StepDirection) {
        if let target = quickSwitchTargets.peekStep(direction, from: board.activeTopic?.quickSwitchTarget) { go(to: target) }
    }

    private func go(to target: QuickSwitchTarget) {
        switch target {
        case .topic(let id): goToTopic(.topic(id))
        case .boardSession(let id): goToTopic(.session(id))
        case .session(let id): goToSession(id)
        case .window(let id):
            if let window = windows.first(where: { $0.id == id }) { select(window) }
        case .tab(let id):
            if let browser = currentBrowser, let tab = browser.tabs.first(where: { $0.id == id }) {
                browser.jumpTo(tab)
            }
        case .terminal: focus(.terminal)
        case .environmentCard(let id):
            if let card = board.environmentCard(id) { go(to: card) }
        case .environmentSession(let id): goToEnvironmentSession(id)
        }
    }
}

extension PeekGesture.Event {
    init(_ event: HintHoldState.Event) {
        switch event {
        case .modifiers(let modifiers): self = .modifiers(modifiers)
        case .keyDown(let key): self = .keyDown(key)
        case .keyUp(let key): self = .keyUp(key)
        case .reset: self = .reset
        }
    }
}
