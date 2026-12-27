import AppKit
import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

final class HintTests: XCTestCase {
    func testDelayDuplicateEventsAndChangedModifiers() {
        var hold = HintHoldState()
        hold.receive(.modifiers(.control), at: 0)
        hold.receive(.modifiers(.control), at: 0.2)
        hold.advance(to: 0.349)
        XCTAssertNil(hold.visibleModifiers)
        hold.advance(to: 0.35)
        XCTAssertEqual(hold.visibleModifiers, .control)
        hold.receive(.modifiers([.control, .command]), at: 0.4)
        XCTAssertNil(hold.visibleModifiers)
        hold.advance(to: 0.749)
        XCTAssertNil(hold.visibleModifiers)
        hold.advance(to: 0.75)
        XCTAssertEqual(hold.visibleModifiers, [.control, .command])
        hold.receive(.modifiers(.command), at: 1)
        XCTAssertNil(hold.visibleModifiers)
        hold.receive(.modifiers([]), at: 1.1)
        hold.advance(to: 10)
        XCTAssertNil(hold.visibleModifiers)
    }

    func testKeySuppressesPartialReleaseAndResetCancelsPendingTimer() {
        var hold = HintHoldState()
        hold.receive(.modifiers([.control, .command]), at: 0)
        hold.receive(.keyDown(18), at: 0.1)
        hold.receive(.keyUp(18), at: 0.2)
        hold.receive(.modifiers(.control), at: 0.3)
        hold.advance(to: 2)
        XCTAssertNil(hold.visibleModifiers)
        hold.receive(.modifiers([]), at: 2)
        hold.receive(.modifiers(.control), at: 3)
        hold.receive(.reset, at: 3.1)
        hold.advance(to: 4)
        XCTAssertNil(hold.visibleModifiers)
        hold.receive(.modifiers(.control), at: 5)
        hold.advance(to: 6)
        XCTAssertNil(hold.visibleModifiers)
        hold.receive(.modifiers([]), at: 6)
        hold.receive(.modifiers(.option), at: 7)
        hold.advance(to: 7.35)
        XCTAssertEqual(hold.visibleModifiers, .option)
    }

    func testLetterHeldBeforeModifierPreventsHintsThroughModifierRelease() {
        var hold = HintHoldState()
        hold.receive(.keyDown(0), at: 0)
        hold.receive(.modifiers(.control), at: 0.1)
        hold.advance(to: 1)
        XCTAssertNil(hold.visibleModifiers)
        hold.receive(.modifiers([]), at: 1)
        hold.receive(.modifiers(.command), at: 2)
        hold.advance(to: 3)
        XCTAssertNil(hold.visibleModifiers)
        hold.receive(.keyUp(0), at: 3)
        hold.advance(to: 4)
        XCTAssertNil(hold.visibleModifiers)
        hold.receive(.modifiers([]), at: 4)
        hold.receive(.modifiers(.command), at: 5)
        hold.advance(to: 6)
        XCTAssertEqual(hold.visibleModifiers, .command)
    }

    private func config(_ yaml: String) throws -> Config {
        try Config.load(path: "/config.yaml") { _ in yaml }.get()
    }

    private let targets = QuickSwitchTargets(cards: [.topic("first"), .session("second")],
                                             windows: [.window("@1"), .window("@2")], topicWindows: [], tabs: [.tab(UUID())],
                                             sessions: [], topics: [])

    func testResolvedConfigClaimsAndRemapsSelectPositionNotPrintedDigit() throws {
        let config = try config("""
        keybindings:
          select_card_1: []
          select_card_2: [ctrl+7, ctrl+x, ctrl+cmd+2]
          select_window_1: ctrl+1
          focus_terminal: [ctrl+8, ctrl+t, alt+0]
        command_palettes:
          - name: Claimed
            keybinding: ctrl+3
            sources: windows
        """)
        let hints = HintPresentation(modifiers: .control, keybinds: config.keybinds, targets: targets,
                                     sidebar: true, browser: true, terminal: true)
        XCTAssertTrue(hints[.topic("first")].isEmpty)
        XCTAssertEqual(hints[.session("second")].map(\.symbol), ["⌃7", "⌃X"])
        XCTAssertEqual(hints[.window("@1")].map(\.symbol), ["⌃1"])
        XCTAssertEqual(hints[.terminal].map(\.symbol), ["⌃8"])
        XCTAssertNil(config.keybinds.action(for: try KeyTrigger("ctrl+3"), focus: nil))
        XCTAssertNil(config.keybinds.action(for: try KeyTrigger("ctrl+2"), focus: nil))
        XCTAssertEqual(config.keybinds.action(for: try KeyTrigger("ctrl+7"), focus: nil), .selectCard2)
        XCTAssertEqual(targets.target(for: .card(2)), .session("second"))
        let combined = HintPresentation(modifiers: [.control, .command], keybinds: config.keybinds, targets: targets,
                                       sidebar: true, browser: true, terminal: true)
        XCTAssertEqual(combined[.session("second")].map(\.symbol), ["⌃⌘2"])
        XCTAssertTrue(combined[.terminal].isEmpty)
    }

    func testHiddenPanelsAndMissingPositionsHaveNoHints() {
        for modifiers in [KeyTrigger.Modifiers.control, .option, .command] {
            let hints = HintPresentation(modifiers: modifiers, keybinds: .defaults, targets: targets,
                                         sidebar: false, browser: false, terminal: false)
            for target in targets.cards.compactMap { $0 } + targets.windows + targets.tabs + [.terminal] {
                XCTAssertTrue(hints[target].isEmpty)
            }
        }
        for position in [-1, 0, 3, 9, 10] { XCTAssertNil(targets.target(for: .card(position))) }
        let reordered = QuickSwitchTargets(cards: targets.cards.reversed(), windows: [], topicWindows: [], tabs: [], sessions: [], topics: [])
        XCTAssertEqual(reordered.target(for: .card(1)), .session("second"))
    }

    func testHintsConfigDefaultsAndValidation() throws {
        let defaults = try config("").hints
        XCTAssertEqual(defaults.holdDelay, 0.35)
        XCTAssertTrue(defaults.cards.always && defaults.cards.hold)
        XCTAssertFalse(defaults.windows.always)
        XCTAssertTrue(defaults.windows.hold && defaults.tabs.always && defaults.tabs.hold && defaults.terminal.hold)
        for bad in ["true", "-1", ".inf", ".nan", "'0.2'", "null"] {
            let parsed = try config("hints: { hold_delay: \(bad) }")
            XCTAssertEqual(parsed.hints.holdDelay, 0.35, bad)
            XCTAssertEqual(parsed.problems.count, 1, bad)
        }
        let parsed = try config("hints: { hold_delay: false, cards: {always: false}, windows: {always: true}, tabs: {hold: false}, terminal: {always: true, hold: false} }")
        XCTAssertNil(parsed.hints.holdDelay)
        XCTAssertFalse(parsed.hints.cards.always)
        XCTAssertTrue(parsed.hints.windows.always)
        XCTAssertFalse(parsed.hints.tabs.hold)
        XCTAssertFalse(parsed.hints.terminal.hold)
        XCTAssertEqual(parsed.problems.count, 1)
        let remote = try Config.load(path: "/config.yaml", isRemote: true) { _ in "hints: {hold_delay: 0}" }.get()
        XCTAssertEqual(remote.hints.holdDelay, 0)
    }

    func testRestKeysUseFirstUsualModifierTriggerAndStopAtNine() throws {
        let config = try config("""
        hints:
          windows: {always: true}
        keybindings:
          select_card_1: [alt+j, ctrl+x, ctrl+y]
          select_window_1: ctrl+w
        """)
        let cards = (1...10).map { QuickSwitchTarget.topic(String($0)) }
        let targets = QuickSwitchTargets(cards: cards, windows: [.window("@1")], topicWindows: [], tabs: (1...10).map { _ in .tab(UUID()) },
                                         sessions: [], topics: [])
        let hints = HintPresentation(modifiers: nil, keybinds: config.keybinds, targets: targets,
                                     sidebar: true, browser: true, terminal: true, config: config.hints)
        XCTAssertEqual(hints.restKey(for: cards[0]), "X")
        XCTAssertEqual(hints.restKey(for: cards[8]), "9")
        XCTAssertNil(hints.restKey(for: cards[9]))
        XCTAssertNil(hints.restKey(for: .window("@1")))
        XCTAssertEqual(hints.restKey(for: targets.tabs[8]), "9")
        XCTAssertNil(hints.restKey(for: targets.tabs[9]))
        XCTAssertNil(hints.restKey(for: .terminal))
        XCTAssertTrue((cards + targets.windows).allSatisfy { hints[$0].isEmpty })
    }

    func testSurfaceSwitchesDoNotRemoveShortcuts() throws {
        let config = try config("""
        hints:
          cards: {always: false, hold: false}
          windows: {always: false, hold: false}
          tabs: {always: false, hold: false}
          terminal: {hold: false}
        """)
        for modifiers in [KeyTrigger.Modifiers.control, .command, .option] {
            let hints = HintPresentation(modifiers: modifiers, keybinds: config.keybinds, targets: targets,
                                         sidebar: true, browser: true, terminal: true, config: config.hints)
            for target in targets.cards.compactMap { $0 } + targets.windows + targets.tabs + [.terminal] {
                XCTAssertNil(hints.restKey(for: target))
                XCTAssertTrue(hints[target].isEmpty)
            }
        }
        XCTAssertEqual(config.keybinds.action(for: try KeyTrigger("ctrl+1"), focus: nil), .selectCard1)
    }

    func testLiveDelayChangesAndDisabledHoldPreserveSuppression() {
        var hold = HintHoldState()
        hold.receive(.modifiers(.control), at: 0)
        hold.configure(delay: 0, at: 0.1)
        XCTAssertEqual(hold.visibleModifiers, .control)
        hold.configure(delay: nil, at: 0.2)
        XCTAssertNil(hold.visibleModifiers)
        hold.advance(to: 10)
        XCTAssertNil(hold.visibleModifiers)
        hold.receive(.keyDown(0), at: 11)
        hold.receive(.keyUp(0), at: 12)
        hold.configure(delay: 0, at: 13)
        XCTAssertNil(hold.visibleModifiers)
        hold.receive(.modifiers([]), at: 14)
        hold.receive(.modifiers(.option), at: 15)
        XCTAssertEqual(hold.visibleModifiers, .option)
    }

    func testDefaultActionsAndTerminalMenuTrigger() throws {
        let config = try config("")
        for position in 1...9 {
            XCTAssertEqual(config.keybinds.action(for: try KeyTrigger("ctrl+\(position)"), focus: nil), ConfigAction(rawValue: "select_card_\(position)"))
            XCTAssertEqual(config.keybinds.action(for: try KeyTrigger("alt+\(position)"), focus: nil), ConfigAction(rawValue: "select_tab_\(position)"))
        }
        XCTAssertEqual(config.keybinds.firstTrigger(for: .focusTerminal), try KeyTrigger("cmd+shift+j"))
        for modifier in ["ctrl", "alt"] {
            XCTAssertEqual(config.keybinds.action(for: try KeyTrigger(modifier + "+0"), focus: nil), .focusTerminal)
        }
    }

    /// Window `@<id>`, alone in Session `$<id>` unless `session` names another. A `guest` one points at the Board Session whose id
    /// is the Session's tmux id.
    private func window(_ id: String, session: String? = nil, index: Int = 0, topic: String? = nil, guest: Bool = false) -> TmuxWindow {
        let session = session ?? id
        return .fixture(id: "@" + id, sessionID: "$" + session, sessionName: "session-" + session, index: index, paneTitle: "shell",
                        path: "/tmp", isActive: index == 0, topicID: topic, savedSessionID: guest ? "$" + session : "")
    }

    func testTopicsModeCardsArePinnedThenDormantTopicsWithoutNoTopicSessions() {
        var pinned = TopicRecord(id: "pinned")
        pinned.isPinned = true
        let records = [TopicRecord(id: "dormant"), pinned]
        let windows = [window("1"), window("2")]
        let sessions = windows.map { SessionGroup(id: $0.sessionID, name: $0.sessionName, windows: [$0]) }
        let topics = BoardModel(records: records, windows: windows, config: Config(), selection: TopicSelection())
        XCTAssertEqual(QuickSwitchTargets(model: topics, sessions: sessions.map(SessionsListItem.session), windows: windows, tabIDs: []).cards,
                       [.topic("pinned"), .topic("dormant")])
        var selection = TopicSelection()
        selection.windowID = "@1"
        let opened = BoardModel(records: records, windows: windows, config: Config(), selection: selection,
                        location: selection.windowLocation)
        XCTAssertEqual(opened.openedNoTopicSession?.id.session, "$1")
        XCTAssertEqual(QuickSwitchTargets(model: opened, sessions: sessions.map(SessionsListItem.session), windows: windows, tabIDs: []).cards,
                       [.topic("pinned"), .topic("dormant")])
        let sessionMode = BoardModel(records: records, windows: windows, config: Config(),
                                      selection: TopicSelection(), mode: .sessions)
        XCTAssertEqual(QuickSwitchTargets(model: sessionMode, sessions: sessions.reversed().map(SessionsListItem.session), windows: [], tabIDs: []).cards,
                       [.session("$2"), .session("$1")])
    }

    func testABoardSessionsCardIsNumberedAmongTheCardsInListOrder() {
        var pinned = TopicRecord(id: "pinned")
        pinned.isPinned = true
        pinned.order = 5
        var first = TopicRecord(id: "first")
        first.order = 0
        var last = TopicRecord(id: "last")
        last.order = 2
        let windows = [window("1", guest: true), window("2")]
        let sessions = windows.map { SessionGroup(id: $0.sessionID, name: $0.sessionName, windows: [$0]) }
        var selection = TopicSelection()
        selection.windowID = "@1"
        let topics = BoardModel(records: [last, first, pinned], boardSessions: [BoardSession(id: "$1", order: 1)], windows: windows, config: Config(),
                                 selection: selection,
                        location: selection.windowLocation)
        XCTAssertEqual(QuickSwitchTargets(model: topics, sessions: sessions.map(SessionsListItem.session), windows: windows, tabIDs: []).cards,
                       [.topic("pinned"), .topic("first"), .boardSession("$1"), .topic("last")],
                       "a Board Session is a card at its place in the list")
        XCTAssertEqual(topics.activeTopic, .session("$1"))
        XCTAssertEqual(topics.rows.first { $0.id == .session("$1") }?.isExpanded, true, "going into a Board Session opens its card")
        XCTAssertEqual(topics.rows.first { $0.id == .session("$1") }?.sessions.map(\.id.session), ["$1"])
        XCTAssertNil(topics.openedNoTopicSession, "a Board Session has its own card, not the No Topic card")
        XCTAssertEqual(topics.nextTopic(after: .topic("first")), .session("$1"), "a Board Session can be the Next Topic")
    }

    func testStepWrapsAndStartsAtAnEndWithoutACurrentTarget() {
        let targets = QuickSwitchTargets(cards: [], windows: [.window("@1"), .window("@2")], topicWindows: [], tabs: [],
                                         sessions: [.session("$1"), .session("$2"), .session("$3")],
                                         topics: [.topic("a"), .boardSession("$9")])
        XCTAssertEqual(targets.step(.session, .next, from: .session("$1")), .session("$2"))
        XCTAssertEqual(targets.step(.session, .next, from: .session("$3")), .session("$1"))
        XCTAssertEqual(targets.step(.session, .previous, from: .session("$1")), .session("$3"))
        XCTAssertEqual(targets.step(.session, .previous, from: .session("$3")), .session("$2"))
        XCTAssertEqual(targets.step(.window, .next, from: .window("@2")), .window("@1"))
        XCTAssertEqual(targets.step(.topic, .next, from: .topic("a")), .boardSession("$9"))
        XCTAssertEqual(targets.step(.topic, .previous, from: .topic("a")), .boardSession("$9"))
        XCTAssertEqual(targets.step(.topic, .next, from: nil), .topic("a"))
        XCTAssertEqual(targets.step(.topic, .previous, from: nil), .boardSession("$9"))
        XCTAssertEqual(targets.step(.session, .next, from: .session("$7")), .session("$1"))
        XCTAssertEqual(targets.step(.session, .previous, from: .session("$7")), .session("$3"))
        let lone = QuickSwitchTargets(cards: [], windows: [], topicWindows: [], tabs: [], sessions: [.session("$1")], topics: [])
        XCTAssertEqual(lone.step(.session, .next, from: .session("$1")), .session("$1"))
        XCTAssertNil(lone.step(.window, .next, from: .window("@1")), "no Windows, no step")
        XCTAssertNil(lone.step(.topic, .previous, from: nil))
    }

    func testStepListsFollowTheActiveTopicInTopicsMode() {
        var pinned = TopicRecord(id: "pinned")
        pinned.isPinned = true
        var work = TopicRecord(id: "work")
        work.order = 0
        var dormant = TopicRecord(id: "dormant")
        dormant.order = 2
        let windows = [window("1", topic: "work"), window("2"), window("3", topic: "work"), window("4", guest: true),
                       window("5", topic: "pinned"), window("6")]
        let sessions = windows.map { SessionGroup(id: $0.sessionID, name: $0.sessionName, windows: [$0]) }
        func targets(selecting windowID: String?, mode: SidebarMode = .board) -> QuickSwitchTargets {
            var selection = TopicSelection()
            selection.windowID = windowID
            let model = BoardModel(records: [dormant, work, pinned], boardSessions: [BoardSession(id: "$4", order: 3)], windows: windows, config: Config(),
                                    selection: selection,
                                                    location: selection.windowLocation, mode: mode)
            return QuickSwitchTargets(model: model, sessions: sessions.map(SessionsListItem.session), windows: [], tabIDs: [])
        }
        let rows: [QuickSwitchTarget] = [.topic("pinned"), .topic("work"), .topic("dormant"), .boardSession("$4")]

        let inWork = targets(selecting: "@1")
        XCTAssertEqual(inWork.topics, rows, "Pinned first, then the cards in list order, no No Topic")
        XCTAssertEqual(Set(inWork.sessions), [.session("$1"), .session("$3")], "only the Active Topic's Sessions")
        XCTAssertEqual(inWork.step(.topic, .next, from: .topic("dormant")), .boardSession("$4"))
        XCTAssertEqual(inWork.step(.topic, .next, from: .boardSession("$4")), .topic("pinned"))

        let inNoTopic = targets(selecting: "@2")
        XCTAssertEqual(inNoTopic.sessions, [.session("$2"), .session("$6")], "No Topic Sessions without the one on the Board")
        XCTAssertEqual(inNoTopic.topics, rows)

        XCTAssertEqual(targets(selecting: "@4").sessions, [.session("$4")], "a Board Session steps only to itself")
        XCTAssertEqual(targets(selecting: nil).sessions, [])

        let sessionMode = targets(selecting: "@1", mode: .sessions)
        XCTAssertEqual(sessionMode.sessions, sessions.map { .session($0.id) }, "every Session in Sessions mode")
        XCTAssertEqual(sessionMode.topics, rows, "the Board order in Sessions mode too")
    }

    func testTopicWindowStepGoesThroughEveryWindowOfTheActiveTopic() {
        var work = TopicRecord(id: "work")
        work.order = 0
        let windows = [window("1", session: "1", index: 0, topic: "work"), window("2", session: "1", index: 1, topic: "work"),
                       window("3", session: "2", index: 0, topic: "work"), window("4", session: "2", index: 1, topic: "work"),
                       window("5", session: "3", index: 0)]
        let sessions = ["$1", "$2", "$3"].map { id in
            SessionGroup(id: id, name: "session-" + id.dropFirst(), windows: windows.filter { $0.sessionID == id })
        }
        func targets(selecting windowID: String, mode: SidebarMode = .board) -> QuickSwitchTargets {
            var selection = TopicSelection()
            selection.windowID = windowID
            let model = BoardModel(records: [work], windows: windows, config: Config(), selection: selection,
                            location: selection.windowLocation, mode: mode)
            let session = windows.first { $0.id == windowID }?.sessionID
            return QuickSwitchTargets(model: model, sessions: sessions.map(SessionsListItem.session), windows: windows.filter { $0.sessionID == session },
                                      tabIDs: [])
        }
        let inWork = targets(selecting: "@2")
        XCTAssertEqual(inWork.topicWindows, ["@1", "@2", "@3", "@4"].map(QuickSwitchTarget.window),
                       "every Window of the Active Topic, Session by Session")
        XCTAssertEqual(inWork.step(.topicWindow, .next, from: .window("@2")), .window("@3"), "goes on into the next Session")
        XCTAssertEqual(inWork.step(.topicWindow, .next, from: .window("@4")), .window("@1"))
        XCTAssertEqual(inWork.step(.topicWindow, .previous, from: .window("@1")), .window("@4"))
        XCTAssertEqual(inWork.step(.window, .next, from: .window("@2")), .window("@1"), "a Window step stays in the Session")
        XCTAssertNil(inWork.target(for: .window(3)), "numbered Windows stay in the Session")

        XCTAssertEqual(targets(selecting: "@5").topicWindows, [.window("@5")], "the No Topic Sessions' Windows")
        XCTAssertEqual(targets(selecting: "@2", mode: .sessions).topicWindows, [.window("@1"), .window("@2")],
                       "only the Session's Windows in Sessions mode")
    }

    func testAppKitModifiersAndNumberedTriggerUseExactSet() throws {
        let flags: NSEvent.ModifierFlags = [.control, .option, .capsLock, .numericPad]
        XCTAssertEqual(KeyTrigger.Modifiers(flags), [.control, .option])
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [.control, .shift], timestamp: 0, windowNumber: 0, context: nil,
            characters: "!", charactersIgnoringModifiers: "1", isARepeat: false, keyCode: 18))
        let layout = try XCTUnwrap(KeyboardLayout(inputSourceID: "com.apple.keylayout.US"))
        XCTAssertEqual(KeyTrigger(event, layout: layout), try KeyTrigger("ctrl+shift+1"))
    }

    @MainActor
    func testTabJumpShowsHiddenBrowserAndRequestsFocus() throws {
        let browser = Browser(windowID: "@1", stored: StoredBrowser(
            tabURLs: ["https://one.test", "https://two.test"], layout: PanelLayout(shown: .terminal)))
        defer { browser.tearDown() }
        let tab = browser.tabs[1]
        browser.jumpTo(tab)
        XCTAssertTrue(browser.activeTab === tab)
        XCTAssertTrue(browser.layout.shows(.browser))
        XCTAssertEqual(browser.focusRequest, .page)
    }

    @MainActor
    func testATabJumpWritesTheChosenTabAndTheShownBrowserToItsTmuxWindow() async throws {
        let state = try TestDirectory()
        let window = TmuxWindow.fixture(id: "@1", sessionID: "$1", sessionName: "topic",
                                        storedBrowser: StoredBrowser(tabURLs: ["about:blank#one", "about:blank#two"], layout: PanelLayout(shown: .terminal)))
        let link = FakeEnvironmentLink()
        link.initial = [.snapshot(TmuxSnapshot(windows: [window], clients: [], panes: [], serverRunning: true, serverID: "test"))]
        _ = NSApplication.shared
        let store = WorkspaceStore(configStore: ConfigStore(path: state.url.appendingPathComponent("config.yaml").path),
                                   browserHistory: BrowserHistory(paths: MuxifyPaths(environment: ["XDG_STATE_HOME": state.url.path], home: "/nonexistent")),
                                   defaults: isolatedDefaults(), visitStore: isolatedVisits(), links: AppWindowLinks { _ in link })
        store.startLinkForTesting()
        let browser = store.browser(for: "@1")
        defer { browser.tearDown() }
        browser.jumpTo(browser.tabs[1])
        await eventually("the Tab jump did not write the second Tab and the shown Browser to the Window") {
            link.commands.contains { command in
                if case .setBrowserView(window: "@1", let view, position: 1) = command { return view.activeTab == browser.tabs[1].id && view.layout.shows(.browser) }
                return false
            }
        }
    }

    @MainActor
    func testTheRestKeysFollowAConfigReloadAndTheWindowRestKeyComesWithWindowsAlways() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-hints-\(UUID().uuidString).yaml").path
        try "keybindings:\n  select_window_1: ctrl+w\n".write(toFile: path, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }
        var first = TopicRecord(id: "first", title: "Pinned Topic")
        first.isPinned = true
        let window = TmuxWindow.fixture(id: "@1", sessionID: "$1", sessionName: "topic", topicID: "first")
        let link = FakeEnvironmentLink()
        link.initial = [.topics(TopicContents(records: [first])),
                        .snapshot(TmuxSnapshot(windows: [window], clients: [], panes: [], serverRunning: true, serverID: "test"))]
        _ = NSApplication.shared
        link.runsRequests = true
        let configStore = ConfigStore(path: path)
        let store = WorkspaceStore(configStore: configStore, defaults: isolatedDefaults(), visitStore: isolatedVisits(), links: AppWindowLinks { _ in link })
        store.startLinkForTesting()
        store.sidebarMode = .board
        store.sidebarVisible = true
        store.sessionsVisible = true
        // The Window of a Location: a test has no Terminal to keep one.
        func windowRestKey() -> String? {
            HintPresentation(modifiers: nil, keybinds: store.config.keybinds, targets: QuickSwitchTargets(
                cards: [], windows: [.window("@1")], topicWindows: [], tabs: [], sessions: [], topics: []),
                             sidebar: true, browser: true, terminal: true, config: store.config.hints).restKey(for: .window("@1"))
        }
        XCTAssertEqual(store.hintPresentation.restKey(for: .topic("first")), "1")
        XCTAssertNil(windowRestKey(), "windows: {always: false} by default")

        try "keybindings:\n  select_card_1: [ctrl+j, ctrl+k]\nhints:\n  windows: {always: true}\n".write(toFile: path, atomically: true, encoding: .utf8)
        configStore.reload()
        XCTAssertEqual(store.hintPresentation.restKey(for: .topic("first")), "J", "the reload did not change the card's rest key")
        XCTAssertEqual(windowRestKey(), "1", "the Window has no rest key of select_window_1's ⌘1 with windows: {always: true}")

        try "hints:\n  cards: {always: false, hold: false}\n  windows: {always: false, hold: false}\n".write(toFile: path, atomically: true, encoding: .utf8)
        configStore.reload()
        XCTAssertNil(store.hintPresentation.restKey(for: .topic("first")))
        XCTAssertNil(windowRestKey())
    }
}
