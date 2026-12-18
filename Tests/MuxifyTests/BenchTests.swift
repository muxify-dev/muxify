import AppKit
import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

final class BenchTests: XCTestCase {
    private func topic(_ id: String, order: Double, pinned: Bool = false) -> TopicRecord {
        var record = TopicRecord(id: id, title: id)
        record.order = order
        record.isPinned = pinned
        return record
    }

    /// A Pinned Topic, then a, b, c and d in that order, and a Session in No Topic.
    private var records: [TopicRecord] {
        [topic("pinned", order: 9, pinned: true), topic("a", order: 0), topic("b", order: 1), topic("c", order: 2), topic("d", order: 3)]
    }
    private var windows: [TmuxWindow] { [.fixture()] }

    /// The Topics model as the Sidebar builds it, at the Location of a Topic id, a Window id ("@…") or nowhere.
    private func model(inPlay: Int, benchShown: Bool = false, at place: String? = nil,
                       records: [TopicRecord]? = nil, windows: [TmuxWindow]? = nil,
                       boardSessions: [BoardSession] = [], benchPeek: BoardModel.BenchPeek? = nil) -> BoardModel {
        let config = Config()
        let line = BenchLineFixture(records: records ?? self.records, boardSessions: boardSessions, above: inPlay)
        let location: Location? = place.map { place in
            place.hasPrefix("@") ? .window(WindowID(rawValue: place)!) : .emptyTopic(.topic(place))
        }
        return BoardModel(records: line.records, benchLine: line.benchLine.place, boardSessions: line.boardSessions, windows: windows ?? self.windows, config: config,
                           selection: TopicSelection(), location: location, benchShown: benchShown, benchPeek: benchPeek)
    }

    private func shown(_ model: BoardModel) -> [String] { model.list.map(\.id) }

    /// The keeper of a held peek, in either phase.
    private func keeper(_ peek: SidebarPeek) -> PeekKeeper? {
        if case .held(let keeper, _) = peek { return keeper }
        return nil
    }

    func testRailKeepsPinnedAndUnbenchedHintsWhileThePeekShowsTheBench() {
        for shown in [false, true] {
            let board = model(inPlay: 2, benchShown: shown, at: "d")
            let targets = QuickSwitchTargets(model: board, sessions: [], windows: [], tabIDs: [])
            XCTAssertEqual(board.rowsAboveBenchLine.map(\.id), [.topic("pinned"), .topic("a"), .topic("b")])
            XCTAssertEqual(board.rowsAboveBenchLine.compactMap { $0.id.quickSwitchTarget }, Array(targets.cards.prefix(3)))
        }
    }

    @MainActor
    func testPeekCanRequestAlignmentBeforeTheScrollViewJoinsThePanel() {
        final class Document: NSView { override var isFlipped: Bool { true } }
        let driver = ScrollDriver()
        let view = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 300))
        let document = Document(frame: view.contentView.bounds)
        view.documentView = document
        let anchor = ScrollDriverView.Anchor()
        anchor.driver = driver
        // A card at 300...380, below the view, and not yet in the document: it comes to the bottom edge, at 80.
        driver.reveal(CGRect(x: 0, y: 300, width: 200, height: 80))
        document.addSubview(anchor)
        anchor.viewDidMoveToWindow()
        XCTAssertEqual(view.contentView.bounds.minY, 0)
        document.setFrameSize(NSSize(width: 200, height: 480))
        XCTAssertEqual(view.contentView.bounds.minY, 80)
        view.contentView.scroll(to: NSPoint(x: 0, y: 25))
        document.setFrameSize(NSSize(width: 200, height: 520))
        XCTAssertEqual(view.contentView.bounds.minY, 25)
        // A card in view does not scroll the list.
        driver.reveal(CGRect(x: 0, y: 100, width: 200, height: 80))
        XCTAssertEqual(view.contentView.bounds.minY, 25)
        // A scroll by the user cancels a request that has not run.
        driver.reveal(CGRect(x: 0, y: 560, width: 200, height: 80))
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: view)
        document.setFrameSize(NSSize(width: 200, height: 700))
        XCTAssertEqual(view.contentView.bounds.minY, 25)
    }

    func testPeekScrollsOnlyAsFarAsNeededToShowTheCard() {
        let viewport: CGFloat = 300
        func offset(_ top: CGFloat, _ height: CGFloat, at current: CGFloat) -> CGFloat? {
            PeekScroll.offset(showing: CGRect(x: 0, y: top, width: 100, height: height), viewport: viewport, current: current)
        }
        XCTAssertNil(offset(100, 80, at: 0), "a card in view")
        XCTAssertNil(offset(220, 80, at: 0), "a card whose bottom is at the bottom of the view")
        XCTAssertNil(offset(0, 80, at: 0), "a card whose top is at the top of the view")
        XCTAssertEqual(offset(221, 80, at: 0), 1, "a card below the view comes to the bottom edge")
        XCTAssertEqual(offset(900, 80, at: 0), 680)
        XCTAssertEqual(offset(100, 80, at: 150), 100, "a card above the view comes to the top edge")
        XCTAssertEqual(offset(149, 80, at: 150), 149)
        XCTAssertEqual(offset(400, 500, at: 0), 400, "a card taller than the view shows its top")
        XCTAssertEqual(offset(400, 500, at: 900), 400)
        XCTAssertNil(offset(400, 500, at: 400))
    }

    func testPeekTargetIsTheHoveredCardOrTheLocationAndAHeldPeekTracksTheLocation() {
        let hovered = QuickSwitchTarget.topic("c")
        let location = QuickSwitchTarget.topic("b")
        XCTAssertNil(SidebarPeek.closed.boardTarget(hovered: hovered, location: location))
        XCTAssertEqual(SidebarPeek.held(.cardModifier(.control), .shown).boardTarget(hovered: hovered, location: location), location)
        XCTAssertEqual(SidebarPeek.hover.boardTarget(hovered: hovered, location: location), hovered)
        XCTAssertNil(SidebarPeek.hover.boardTarget(hovered: nil, location: location))
        XCTAssertEqual(SidebarPeek.pinned.boardTarget(hovered: hovered, location: location), location)
    }

    func testPeekScrollsOncePerTargetAndAHeldPeekOpensAtItsTop() {
        var hover = PeekPosition()
        XCTAssertTrue(hover.arrive(at: .topic("b"), opensAtTop: false))
        XCTAssertFalse(hover.arrive(at: .topic("b"), opensAtTop: false), "the same target scrolls once")
        XCTAssertTrue(hover.arrive(at: .topic("c"), opensAtTop: false))
        hover.target = nil
        XCTAssertTrue(hover.arrive(at: .topic("c"), opensAtTop: false), "the pointer came back to the card")

        var held = PeekPosition()
        XCTAssertFalse(held.arrive(at: .topic("b"), opensAtTop: true), "a held peek opens at its top")
        XCTAssertFalse(held.arrive(at: .topic("b"), opensAtTop: true))
        XCTAssertTrue(held.arrive(at: .topic("c"), opensAtTop: true), "a jump scrolls to show the new Location")
        XCTAssertTrue(held.arrive(at: .topic("a"), opensAtTop: true), "a step scrolls to show the new Location")
    }

    /// Taps `modifiers` and presses them again, as fast as a hand does.
    @MainActor
    private func doubleTap(_ store: WorkspaceStore, _ clock: VirtualScheduler, _ modifiers: KeyTrigger.Modifiers = .control) {
        store.receiveModifiers([])
        store.receiveModifiers(modifiers)
        clock.advance(by: .milliseconds(100))
        store.receiveModifiers([])
        clock.advance(by: .milliseconds(100))
        store.receiveModifiers(modifiers)
    }

    @MainActor
    func testDoubleTappingTheCardModifierOpensThePeekAtOnceWithoutHoldHints() {
        let clock = VirtualScheduler()
        let store = store(on: FakeEnvironmentLink(), config: "hints: {hold_delay: false}", scheduler: clock)
        store.toggleSidebarRail()
        store.receiveModifiers(.control)
        clock.advance(by: .seconds(2))
        XCTAssertEqual(store.sidebarPeek, .closed, "a long hold is a resting finger, not a tap")
        store.receiveModifiers([])
        doubleTap(store, clock)
        XCTAssertNil(store.hintHold.visibleModifiers)
        XCTAssertEqual(store.sidebarPeek, .held(.cardModifier(.control), .shown), "the second press opens it with no wait")
        store.receiveHintInput(.keyDown(18))
        store.receiveHintInput(.keyUp(18))
        XCTAssertEqual(store.sidebarPeek, .held(.cardModifier(.control), .shown))
        store.receiveModifiers([])
        XCTAssertEqual(store.sidebarPeek, .closed)
    }

    @MainActor
    func testTheDoubleTapLimitsComeFromTheConfigAndFalseTurnsItOff() {
        let clock = VirtualScheduler()
        let store = store(on: FakeEnvironmentLink(), config: "sidebar: {peek_double_tap: {tap: 500, gap: 1000}}", scheduler: clock)
        store.toggleSidebarRail()
        store.receiveModifiers(.control)
        clock.advance(by: .milliseconds(450))
        store.receiveModifiers([])
        clock.advance(by: .milliseconds(950))
        store.receiveModifiers(.control)
        XCTAssertEqual(store.sidebarPeek, .held(.cardModifier(.control), .shown))

        let off = self.store(on: FakeEnvironmentLink(), config: "sidebar: {peek_double_tap: false}", scheduler: clock)
        off.toggleSidebarRail()
        doubleTap(off, clock)
        XCTAssertEqual(off.sidebarPeek, .closed)
    }

    @MainActor
    func testAClickBetweenTheTapsOrAKeyInThemIsNoDoubleTap() {
        let clock = VirtualScheduler()
        let store = store(on: FakeEnvironmentLink(), scheduler: clock)
        store.toggleSidebarRail()
        store.receiveModifiers(.control)
        store.receivePeekInput(.mouseDown)
        store.receiveModifiers([])
        store.receiveModifiers(.control)
        XCTAssertEqual(store.sidebarPeek, .closed, "a Control-click is no tap")
        store.receiveModifiers([])
        store.receiveModifiers(.control)
        store.receiveModifiers([])
        store.receivePeekInput(.mouseDown)
        store.receiveModifiers(.control)
        XCTAssertEqual(store.sidebarPeek, .closed, "a click between the taps")
    }

    /// macOS takes ⌃← and ⌃→ for Spaces, so the app sees only Control go down and up. Two quick ⌃→ were a double tap.
    @MainActor
    func testAKeyThatMacOSUsedInThePressIsNoTap() {
        let clock = VirtualScheduler()
        let store = store(on: FakeEnvironmentLink(), scheduler: clock)
        store.toggleSidebarRail()
        var lastKeyDown: Date?
        store.systemKeyDownAge = { lastKeyDown.map { clock.now.timeIntervalSince($0) } }
        for _ in 0..<2 {
            store.receiveModifiers(.control)
            clock.advance(by: .milliseconds(50))
            lastKeyDown = clock.now
            clock.advance(by: .milliseconds(50))
            store.receiveModifiers([])
            clock.advance(by: .milliseconds(100))
        }
        store.receiveModifiers(.control)
        XCTAssertEqual(store.sidebarPeek, .closed, "two presses of ⌃→ opened the peek")
        store.receiveModifiers([])
        clock.advance(by: .seconds(1))
        doubleTap(store, clock)
        XCTAssertEqual(store.sidebarPeek, .held(.cardModifier(.control), .shown), "a key before the tap spoiled it")
    }

    @MainActor
    func testPeekNeedsTheExactCardModifiersAndClosesOnEscapeOrFocusLoss() {
        let clock = VirtualScheduler()
        let store = store(on: FakeEnvironmentLink(), config: "keybindings: {select_card_1: ctrl+alt+1}", scheduler: clock)
        store.toggleSidebarRail()
        let chord: KeyTrigger.Modifiers = [.option, .control]
        doubleTap(store, clock, .option)
        XCTAssertEqual(store.sidebarPeek, .closed)
        doubleTap(store, clock, chord)
        XCTAssertEqual(store.sidebarPeek, .held(.cardModifier(chord), .shown))
        XCTAssertTrue(store.handleKey(KeyTrigger(modifiers: chord, key: .special(.escape)), in: nil))
        XCTAssertEqual(store.sidebarPeek, .closed)
        store.receiveModifiers([])
        doubleTap(store, clock, chord)
        XCTAssertEqual(store.sidebarPeek, .held(.cardModifier(chord), .shown))
        store.receiveHintInput(.reset)
        XCTAssertEqual(store.sidebarPeek, .closed)
        store.receiveModifiers([])
        store.receiveModifiers(chord)
        store.receiveHintInput(.keyDown(18))
        store.receiveHintInput(.keyUp(18))
        store.receiveModifiers([])
        store.receiveModifiers(chord)
        XCTAssertEqual(store.sidebarPeek, .closed)
    }

    @MainActor
    func testThePeekKeysStepOnlyWhileTheHeldPeekIsOpenAndLeaveItOpen() {
        let clock = VirtualScheduler()
        let store = store(on: FakeEnvironmentLink(), scheduler: clock)
        store.toggleSidebarRail()
        let next = KeyTrigger(modifiers: [], key: .character("n"))
        let previous = KeyTrigger(modifiers: [], key: .character("p"))
        XCTAssertEqual(store.config.keybinds.triggers[.peekNextCard], [next], "the defaults")
        XCTAssertEqual(store.config.keybinds.triggers[.peekPrevCard], [previous])
        XCTAssertEqual(store.config.keybinds.triggers[.peekToggleBench], [KeyTrigger(modifiers: [], key: .character("b"))])
        XCTAssertFalse(store.performConfiguredShortcut(next), "without a peek the key goes on to the Terminal")
        store.sidebarPeek = .hover
        XCTAssertFalse(store.performConfiguredShortcut(next), "a hover peek is no held peek")
        store.sidebarPeek = .pinned
        XCTAssertFalse(store.performConfiguredShortcut(previous))
        store.sidebarPeek = .closed
        doubleTap(store, clock)
        XCTAssertTrue(store.performConfiguredShortcut(next))
        XCTAssertTrue(store.performConfiguredShortcut(previous))
        XCTAssertEqual(store.sidebarPeek, .held(.cardModifier(.control), .shown), "a step leaves the peek open")
        store.receiveModifiers([])
        XCTAssertEqual(store.sidebarPeek, .closed)
        XCTAssertFalse(store.performConfiguredShortcut(next))
    }

    @MainActor
    func testThePeekKeysAreConfigurable() {
        let clock = VirtualScheduler()
        let store = store(on: FakeEnvironmentLink(), config: "keybindings: {peek_next_card: ctrl+j, peek_prev_card: ctrl+k}", scheduler: clock)
        store.toggleSidebarRail()
        doubleTap(store, clock)
        XCTAssertFalse(store.performConfiguredShortcut(KeyTrigger(modifiers: .control, key: .character("n"))))
        XCTAssertTrue(store.performConfiguredShortcut(KeyTrigger(modifiers: .control, key: .character("j"))))
        XCTAssertTrue(store.performConfiguredShortcut(KeyTrigger(modifiers: .control, key: .character("k"))))
    }

    @MainActor
    func testATopicStepKeyOpensThePeekWhileItsModifiersStayDown() {
        let store = store(on: FakeEnvironmentLink(), config: "keybindings: {select_next_topic: cmd+shift+right_bracket, select_prev_topic: cmd+shift+left_bracket}")
        let next = KeyTrigger(modifiers: [.command, .shift], key: .character("]"))
        let previous = KeyTrigger(modifiers: [.command, .shift], key: .character("["))
        XCTAssertTrue(store.performConfiguredShortcut(next))
        XCTAssertEqual(store.sidebarPeek, .closed, "the full Sidebar has no peek")
        store.toggleSidebarRail()
        store.receiveModifiers([.command, .shift])
        XCTAssertTrue(store.performConfiguredShortcut(next))
        XCTAssertEqual(keeper(store.sidebarPeek), .shortcut([.command, .shift]))
        XCTAssertTrue(store.performConfiguredShortcut(previous))
        XCTAssertEqual(store.sidebarPeek, .held(.shortcut([.command, .shift]), .shown), "each press steps with the peek open")
        store.receiveModifiers([.command, .shift])
        XCTAssertEqual(store.sidebarPeek, .held(.shortcut([.command, .shift]), .shown))
        store.receiveModifiers(.command)
        XCTAssertEqual(store.sidebarPeek, .closed, "releasing one of the modifiers closes it")
    }

    @MainActor
    func testAQuickStepSwitchesAtOnceAndShowsNoPeekAndAHoldShowsItAfterTheDelay() {
        let clock = VirtualScheduler()
        let (_, store) = boardStore(records, above: 3, config: "keybindings: {select_next_topic: cmd+shift+right_bracket}",
                                    scheduler: clock)
        store.toggleSidebarRail()
        let chord: KeyTrigger.Modifiers = [.command, .shift]
        let next = KeyTrigger(modifiers: chord, key: .character("]"))
        store.receiveModifiers(chord)
        XCTAssertTrue(store.performConfiguredShortcut(next))
        let first = store.board.activeTopic?.quickSwitchTarget
        XCTAssertNotNil(first, "the step switches on its press")
        XCTAssertTrue(store.sidebarPeek.isHeld, "the waiting peek takes its keys")
        XCTAssertFalse(store.sidebarPeek.isShown, "a quick step shows no peek")
        clock.advance(by: .milliseconds(299))
        XCTAssertFalse(store.sidebarPeek.isShown)
        store.receiveModifiers([])
        XCTAssertEqual(store.sidebarPeek, .closed)
        clock.advance(by: .seconds(1))
        XCTAssertEqual(store.sidebarPeek, .closed, "a release before the delay leaves no peek to show")
        XCTAssertEqual(store.board.activeTopic?.quickSwitchTarget, first, "the release does not switch")

        store.receiveModifiers(chord)
        XCTAssertTrue(store.performConfiguredShortcut(next))
        XCTAssertNotEqual(store.board.activeTopic?.quickSwitchTarget, first)
        clock.advance(by: .milliseconds(300))
        XCTAssertEqual(store.sidebarPeek, .held(.shortcut(chord), .shown), "a hold shows the peek after the delay")
    }

    @MainActor
    func testASecondStepOrPeekKeyInTheHoldShowsTheWaitingPeekAtOnce() {
        let clock = VirtualScheduler()
        let store = store(on: FakeEnvironmentLink(), config: "keybindings: {select_next_topic: cmd+shift+right_bracket}",
                          scheduler: clock)
        store.toggleSidebarRail()
        let chord: KeyTrigger.Modifiers = [.command, .shift]
        let next = KeyTrigger(modifiers: chord, key: .character("]"))
        store.receiveModifiers(chord)
        XCTAssertTrue(store.performConfiguredShortcut(next))
        clock.advance(by: .milliseconds(100))
        XCTAssertFalse(store.sidebarPeek.isShown)
        XCTAssertTrue(store.performConfiguredShortcut(next))
        XCTAssertEqual(store.sidebarPeek, .held(.shortcut(chord), .shown), "a second step shows the peek at once")
        store.receiveModifiers([])

        store.receiveModifiers(chord)
        XCTAssertTrue(store.performConfiguredShortcut(next))
        XCTAssertFalse(store.sidebarPeek.isShown)
        XCTAssertTrue(store.performConfiguredShortcut(KeyTrigger(modifiers: chord, key: .character("n"))))
        XCTAssertEqual(store.sidebarPeek, .held(.shortcut(chord), .shown), "a peek key shows the peek at once")
    }

    @MainActor
    func testEscapeGoesOnFromAWaitingPeekAndAHoverPeekOrNoDelayShowsThePeekAtOnce() {
        let clock = VirtualScheduler()
        let keys = "keybindings: {select_next_topic: cmd+shift+right_bracket}"
        let store = store(on: FakeEnvironmentLink(), config: keys, scheduler: clock)
        store.toggleSidebarRail()
        let chord: KeyTrigger.Modifiers = [.command, .shift]
        let next = KeyTrigger(modifiers: chord, key: .character("]"))
        store.receiveModifiers(chord)
        XCTAssertTrue(store.performConfiguredShortcut(next))
        XCTAssertFalse(store.handleKey(KeyTrigger(modifiers: chord, key: .special(.escape)), in: nil),
                       "nothing is on the screen to close, so Escape goes on to the Terminal")
        XCTAssertEqual(keeper(store.sidebarPeek), .shortcut(chord))
        store.receiveModifiers([])

        store.sidebarPeek = .hover
        store.receiveModifiers(chord)
        XCTAssertTrue(store.performConfiguredShortcut(next))
        XCTAssertEqual(store.sidebarPeek, .held(.shortcut(chord), .shown), "a hover peek on the screen stays there")
        store.receiveModifiers([])

        let atOnce = self.store(on: FakeEnvironmentLink(), config: keys + "\nsidebar: {peek_hold_delay: 0}", scheduler: clock)
        atOnce.toggleSidebarRail()
        atOnce.receiveModifiers(chord)
        XCTAssertTrue(atOnce.performConfiguredShortcut(next))
        XCTAssertEqual(atOnce.sidebarPeek, .held(.shortcut(chord), .shown), "0 shows the peek on the first key")
    }

    @MainActor
    func testACardKeyOnTheBoardOpensThePeekUntilItsModifierGoesUpAndInSessionsItOpensNone() {
        let store = store(on: FakeEnvironmentLink())
        store.toggleSidebarRail()
        store.receiveModifiers(.control)
        XCTAssertTrue(store.performConfiguredShortcut(KeyTrigger(modifiers: .control, key: .character("2"))))
        XCTAssertEqual(keeper(store.sidebarPeek), .shortcut(.control), "the jump keeps the peek open")
        XCTAssertTrue(store.performConfiguredShortcut(KeyTrigger(modifiers: .control, key: .character("1"))))
        XCTAssertEqual(store.sidebarPeek, .held(.shortcut(.control), .shown), "the next jump keeps it open")
        store.receiveModifiers([])
        XCTAssertEqual(store.sidebarPeek, .closed, "releasing Control closes it")
        store.sidebarMode = .sessions
        store.receiveModifiers(.control)
        store.performConfiguredShortcut(KeyTrigger(modifiers: .control, key: .character("1")))
        XCTAssertEqual(store.sidebarPeek, .closed, "in Sessions the number is a Session's, so no Board peek opens")
    }

    @MainActor
    func testTheStepRuleReadsTheModifiersOfTheKeyThatMatchedSoARebindingWorks() {
        let store = store(on: FakeEnvironmentLink(), config: "keybindings: {select_next_topic: ctrl+alt+down, select_prev_topic: left_bracket}")
        store.toggleSidebarRail()
        XCTAssertTrue(store.performConfiguredShortcut(KeyTrigger(modifiers: [.control, .option], key: .special(.down))))
        XCTAssertEqual(keeper(store.sidebarPeek), .shortcut([.control, .option]))
        store.receiveModifiers([])
        XCTAssertEqual(store.sidebarPeek, .closed)
        XCTAssertTrue(store.performConfiguredShortcut(KeyTrigger(modifiers: [], key: .character("["))))
        XCTAssertEqual(store.sidebarPeek, .closed, "a key with no modifier holds nothing")
    }

    @MainActor
    func testAStepWithNoKeyOpensNothingAndAKeyKeepsAnotherPeekAsItIs() {
        let clock = VirtualScheduler()
        let store = store(on: FakeEnvironmentLink(), config: "keybindings: {select_next_topic: cmd+shift+right_bracket}", scheduler: clock)
        store.toggleSidebarRail()
        store.step(.topic, .next)
        XCTAssertEqual(store.sidebarPeek, .closed, "a step with no key opens no peek")
        let next = KeyTrigger(modifiers: [.command, .shift], key: .character("]"))
        store.sidebarPeek = .pinned
        XCTAssertTrue(store.performConfiguredShortcut(next))
        XCTAssertEqual(store.sidebarPeek, .pinned)
        store.sidebarPeek = .closed
        doubleTap(store, clock)
        XCTAssertTrue(store.performConfiguredShortcut(next))
        XCTAssertEqual(store.sidebarPeek, .held(.cardModifier(.control), .shown), "the peek keeps what holds it")
    }

    @MainActor
    func testThePeekKeysWorkInAPeekAStepShortcutOpened() {
        let store = store(on: FakeEnvironmentLink(), config: "keybindings: {select_next_topic: cmd+shift+right_bracket}")
        store.toggleSidebarRail()
        let chord: KeyTrigger.Modifiers = [.command, .shift]
        XCTAssertFalse(store.handleKey(KeyTrigger(modifiers: chord, key: .character("x")), in: nil))
        store.receiveModifiers(chord)
        XCTAssertTrue(store.performConfiguredShortcut(KeyTrigger(modifiers: chord, key: .character("]"))))
        XCTAssertTrue(store.handleKey(KeyTrigger(modifiers: chord, key: .character("n")), in: nil), "N over the chord")
        XCTAssertTrue(store.handleKey(KeyTrigger(modifiers: chord, key: .character("p")), in: nil))
        XCTAssertFalse(store.handleKey(KeyTrigger(modifiers: chord, key: .character("x")), in: nil))
        store.receiveModifiers(chord.union(.control))
        XCTAssertEqual(keeper(store.sidebarPeek), .shortcut(chord), "Control on top of the chord keeps the peek")
        XCTAssertFalse(store.handleKey(KeyTrigger(modifiers: chord.union(.control), key: .character("n")), in: nil),
                       "⌃N over the chord is no peek key now")
        store.receiveModifiers(.control)
        XCTAssertEqual(store.sidebarPeek, .closed)
    }

    @MainActor
    func testThePeekKeysWinOverThePaletteKeysAndTheKeybindsOfTheKeepersModifiers() {
        let clock = VirtualScheduler()
        let (_, store) = boardStore(records, above: 2, config: "keybindings: {select_next_topic: cmd+shift+right_bracket}",
                                    scheduler: clock)
        store.toggleSidebarRail()
        let chord: KeyTrigger.Modifiers = [.command, .shift]
        store.receiveModifiers(chord)
        XCTAssertTrue(store.handleKey(KeyTrigger(modifiers: chord, key: .character("]")), in: nil))
        XCTAssertEqual(store.board.isBenchShown, false)
        XCTAssertTrue(store.handleKey(KeyTrigger(modifiers: chord, key: .character("b")), in: nil))
        XCTAssertEqual(store.board.isBenchShown, true, "B over the chord shows the Bench in the peek")
        XCTAssertEqual(store.sidebarPeek, .held(.shortcut(chord), .shown), "the peek stays held")
        XCTAssertTrue(store.handleKey(KeyTrigger(modifiers: chord, key: .character("p")), in: nil))
        XCTAssertFalse(store.palette.isOpen, "⇧⌘P in the peek is P, not Commands")
        XCTAssertTrue(store.handleKey(KeyTrigger(modifiers: chord, key: .character("b")), in: nil))
        XCTAssertEqual(store.board.isBenchShown, false, "B again hides the Bench")
        store.receiveModifiers([])
        XCTAssertEqual(store.sidebarPeek, .closed)

        doubleTap(store, clock)
        XCTAssertTrue(store.handleKey(KeyTrigger(modifiers: .control, key: .character("b")), in: nil))
        XCTAssertEqual(store.board.isBenchShown, true, "⌃B over the double tap's ⌃ is B")
        store.receiveModifiers([])
        XCTAssertEqual(store.board.isBenchShown, false, "the next peek starts with the Bench hidden")
        XCTAssertFalse(store.handleKey(KeyTrigger(modifiers: .control, key: .character("b")), in: nil),
                       "with no peek ⌃B goes on to the Terminal")
        XCTAssertTrue(store.handleKey(KeyTrigger(modifiers: chord, key: .character("p")), in: nil))
        XCTAssertTrue(store.palette.isOpen, "with no peek ⇧⌘P opens Commands")
    }

    @MainActor
    func testWhileTheBenchShowsInThePeekThePeekKeysStepThroughTheBenchedCards() {
        let clock = VirtualScheduler()
        let (_, store) = boardStore(records, above: 2, scheduler: clock)
        store.toggleSidebarRail()
        let next = KeyTrigger(modifiers: .control, key: .character("n"))
        let previous = KeyTrigger(modifiers: .control, key: .character("p"))
        let location = { store.board.activeTopic?.quickSwitchTarget }
        doubleTap(store, clock)
        store.quickSwitch(.card(3))
        XCTAssertEqual(location(), .topic("b"), "the last card above the Bench line")
        XCTAssertTrue(store.handleKey(next, in: nil))
        XCTAssertEqual(location(), .topic("pinned"), "with the Bench hidden the step wraps at the Bench line")
        XCTAssertTrue(store.handleKey(previous, in: nil))
        XCTAssertEqual(location(), .topic("b"))
        XCTAssertTrue(store.handleKey(KeyTrigger(modifiers: .control, key: .character("b")), in: nil))
        XCTAssertTrue(store.handleKey(next, in: nil))
        XCTAssertEqual(location(), .topic("c"), "N goes on to the first Benched card")
        XCTAssertTrue(store.handleKey(next, in: nil))
        XCTAssertEqual(location(), .topic("d"))
        XCTAssertTrue(store.handleKey(next, in: nil))
        XCTAssertEqual(location(), .topic("pinned"), "the step wraps after the last Benched card")
        XCTAssertTrue(store.handleKey(previous, in: nil))
        XCTAssertEqual(location(), .topic("d"), "P goes back into the Bench")
        XCTAssertEqual(store.sidebarPeek, .held(.cardModifier(.control), .shown))
        store.step(.topic, .next)
        XCTAssertEqual(location(), .topic("pinned"), "Show Next Topic still stops at the Bench line")
    }

    @MainActor
    func testTheDoubleTapOpensThePeekOnTheRailOnlyAndAPinSurvivesRelease() {
        let clock = VirtualScheduler()
        let store = store(on: FakeEnvironmentLink(), scheduler: clock)
        doubleTap(store, clock)
        XCTAssertEqual(store.sidebarPeek, .closed, "the full Sidebar has no peek")
        store.toggleSidebarRail()
        doubleTap(store, clock)
        XCTAssertEqual(store.sidebarPeek, .held(.cardModifier(.control), .shown))
        store.sidebarMode = .sessions
        XCTAssertEqual(store.sidebarPeek, .closed, "a switch of the Sidebar mode closes the peek")
        store.sidebarMode = .board
        doubleTap(store, clock)
        store.peekSidebar()
        store.receiveModifiers([])
        XCTAssertEqual(store.sidebarPeek, .pinned)
    }

    @MainActor
    func testInSessionsModeTheHeldPeekShowsTheBoardAndItsKeysGoToTheBoardsCards() {
        let clock = VirtualScheduler()
        let (_, store) = boardStore(records, above: 2, scheduler: clock)
        store.sidebarMode = .sessions
        store.toggleSidebarRail()
        XCTAssertEqual(store.shownSidebarMode, .sessions)
        XCTAssertEqual(store.quickSwitchTargets.cards, [])
        doubleTap(store, clock)
        XCTAssertEqual(store.sidebarPeek, .held(.cardModifier(.control), .shown))
        XCTAssertEqual(store.shownSidebarMode, .board)
        XCTAssertEqual(store.board.mode, .board)
        XCTAssertEqual(store.quickSwitchTargets.cards, [.topic("pinned"), .topic("a"), .topic("b")],
                       "a Hint in view goes to the card it is on")
        store.quickSwitch(.card(2))
        XCTAssertEqual(store.sidebarPeek, .held(.cardModifier(.control), .shown), "a jump leaves the peek open")
        store.receiveModifiers([])
        XCTAssertEqual(store.sidebarPeek, .closed)
        XCTAssertEqual(store.shownSidebarMode, .sessions, "the Sidebar shows Sessions again")
        XCTAssertEqual(store.board.mode, .sessions)
        XCTAssertEqual(store.sidebarMode, .sessions)
        XCTAssertEqual(store.quickSwitchTargets.cards, [])
    }

    @MainActor
    func testAStepShortcutOpensTheBoardPeekInSessionsModeAndNoBoardMeansNoPeek() {
        let clock = VirtualScheduler()
        let config = "keybindings: {select_next_topic: cmd+shift+right_bracket}"
        let (_, store) = boardStore(records, above: 2, config: config, scheduler: clock)
        store.sidebarMode = .sessions
        store.toggleSidebarRail()
        let chord: KeyTrigger.Modifiers = [.command, .shift]
        store.receiveModifiers(chord)
        XCTAssertTrue(store.performConfiguredShortcut(KeyTrigger(modifiers: chord, key: .character("]"))))
        XCTAssertEqual(keeper(store.sidebarPeek), .shortcut(chord))
        XCTAssertEqual(store.shownSidebarMode, .sessions, "the waiting peek leaves the rail in Sessions")
        XCTAssertEqual(store.board.mode, .sessions)
        clock.advance(by: .milliseconds(300))
        XCTAssertEqual(store.shownSidebarMode, .board)
        XCTAssertEqual(store.sidebarMode, .sessions, "the choice of the user stays")
        store.receiveModifiers([])
        XCTAssertEqual(store.shownSidebarMode, .sessions)

        let withoutBoard = self.store(on: FakeEnvironmentLink(), config: "sidebar: {board: false}", scheduler: clock)
        withoutBoard.toggleSidebarRail()
        doubleTap(withoutBoard, clock)
        XCTAssertEqual(withoutBoard.sidebarPeek, .closed, "with no Board there is nothing to peek at")
    }

    @MainActor
    func testShowBenchKeepsAnOpenPeekAsItIsAndPinsOnlyAClosedOne() {
        let clock = VirtualScheduler()
        let (_, store) = boardStore(records, above: 2, scheduler: clock)
        store.toggleSidebarRail()
        store.sidebarPeek = .hover
        store.toggleBenchPresentation()
        XCTAssertEqual(store.sidebarPeek, .hover, "Show Bench leaves a hover peek a hover peek")
        XCTAssertEqual(store.board.isBenchShown, true)
        XCTAssertTrue(store.presentsBench, "the menu offers Hide Bench")
        store.toggleBenchPresentation()
        XCTAssertEqual(store.sidebarPeek, .hover, "Hide Bench in a hover peek hides only the Bench")
        XCTAssertEqual(store.board.isBenchShown, false)
        store.sidebarPeek = .closed
        doubleTap(store, clock)
        store.toggleBench()
        XCTAssertEqual(store.sidebarPeek, .held(.cardModifier(.control), .shown), "a held peek stays held")
        XCTAssertEqual(store.board.isBenchShown, true)
        store.receiveModifiers([])
        XCTAssertEqual(store.sidebarPeek, .closed, "the held peek still closes when Control goes up")
        store.toggleBenchPresentation()
        XCTAssertEqual(store.sidebarPeek, .pinned, "with no peek open, Show Bench opens a pinned peek")
        XCTAssertEqual(store.board.isBenchShown, true)
        store.toggleBenchPresentation()
        XCTAssertEqual(store.sidebarPeek, .closed, "Hide Bench closes the pinned peek that Show Bench opened")
    }

    @MainActor
    func testThePeekForgetsShowBenchAndTheFullSidebarKeepsIt() {
        let (_, store) = boardStore(records, above: 2)
        store.toggleBench()
        XCTAssertEqual(store.board.isBenchShown, true)
        store.toggleSidebarRail()
        store.sidebarPeek = .hover
        XCTAssertEqual(store.board.isBenchShown, false)
        store.toggleBench()
        XCTAssertEqual(store.sidebarPeek, .hover)
        XCTAssertEqual(store.board.isBenchShown, true)
        store.peekSidebar()
        store.peekSidebar()
        XCTAssertEqual(store.board.isBenchShown, false)
        store.toggleSidebarRail()
        XCTAssertEqual(store.board.isBenchShown, true)
    }

    @MainActor
    func testHoverPeekWaitsForThePointerAndStaysOpenAcrossThePanelEdge() {
        let clock = VirtualScheduler()
        let store = store(on: FakeEnvironmentLink(), scheduler: clock)
        store.toggleSidebarRail()
        let pointer = RailPointer()
        pointer.overRail(true, store: store)
        clock.advance(by: .milliseconds(249))
        pointer.overRail(true, store: store)
        clock.advance(by: .milliseconds(1))
        XCTAssertEqual(store.sidebarPeek, .hover, "moving across the rail keeps the first deadline")
        pointer.overRail(false, store: store)
        clock.advance(by: .milliseconds(300))
        pointer.overRail(true, store: store)
        clock.advance(by: .milliseconds(249))
        XCTAssertEqual(store.sidebarPeek, .closed)
        pointer.overRail(false, store: store)
        clock.advance(by: .milliseconds(1))
        XCTAssertEqual(store.sidebarPeek, .closed)
        pointer.overRail(true, store: store)
        clock.advance(by: .milliseconds(250))
        XCTAssertEqual(store.sidebarPeek, .hover)
        pointer.overRail(false, store: store)
        clock.advance(by: .milliseconds(299))
        pointer.overPanel(true, store: store)
        clock.advance(by: .milliseconds(1))
        XCTAssertEqual(store.sidebarPeek, .hover)
        pointer.overPanel(false, store: store)
        clock.advance(by: .milliseconds(300))
        XCTAssertEqual(store.sidebarPeek, .closed)
        pointer.overRail(true, store: store)
        clock.advance(by: .milliseconds(250))
        pointer.overRail(false, store: store)
        store.peekSidebar()
        clock.advance(by: .milliseconds(300))
        XCTAssertEqual(store.sidebarPeek, .pinned)
    }

    func testTheBenchLineIsNoCardSoTheKeysNeverGoToIt() {
        let hidden = model(inPlay: 3, at: "@1")
        XCTAssertEqual(shown(hidden), ["topic-pinned", "topic-a", "topic-b", "topic-c", "bench-line", "no-topic"])
        let targets = QuickSwitchTargets(model: hidden, sessions: [], windows: [], tabIDs: [])
        XCTAssertEqual(targets.cards, [.topic("pinned"), .topic("a"), .topic("b"), .topic("c")], "the line has no number")
        XCTAssertEqual(targets.target(for: .card(4)), .topic("c"))
        XCTAssertNil(targets.target(for: .card(5)))
        XCTAssertEqual(targets.step(.topic, .next, from: .topic("c")), .topic("pinned"), "Next Topic wraps after the last card above the line")

        let open = model(inPlay: 3, benchShown: true, at: "@1")
        let all = QuickSwitchTargets(model: open, sessions: [], windows: [], tabIDs: [])
        XCTAssertEqual(all.cards, [.topic("pinned"), .topic("a"), .topic("b"), .topic("c"), .topic("d")])
        XCTAssertEqual(all.step(.topic, .next, from: .topic("c")), .topic("pinned"))
        XCTAssertEqual(all.step(.topic, .previous, from: .topic("pinned")), .topic("c"))
        XCTAssertEqual(all.step(.topic, .previous, from: .topic("d")), .topic("c"))
        XCTAssertEqual(all.target(for: .card(5)), .topic("d"))
    }

    func testMoveBenchLineAboveAndBelowNameTheDragThatPutsTheLineNextToTheCard() {
        // Pinned, then a, b | c, d.
        let board = model(inPlay: 2)
        XCTAssertEqual(board.benchLineSlot(.above, of: .topic("a")), .top, "the first card that is not Pinned: the top")
        XCTAssertEqual(board.benchLineSlot(.above, of: .topic("b")), .after(.topic("a")), "a card in the middle: after the card before it")
        XCTAssertEqual(board.benchLineSlot(.above, of: .topic("d")), .after(.topic("c")), "a card on the Bench goes after the card before it")
        XCTAssertEqual(board.benchLineSlot(.below, of: .topic("a")), .after(.topic("a")))
        XCTAssertEqual(board.benchLineSlot(.below, of: .topic("c")), .after(.topic("c")), "a Benched card and every card above it show")
    }

    func testMoveBenchLineAboveAndBelowAreAbsentWhereTheLineIsAlreadyThere() {
        let board = model(inPlay: 2)
        XCTAssertNil(board.benchLineSlot(.below, of: .topic("b")), "the line is directly below the last card above it")
        XCTAssertNil(board.benchLineSlot(.above, of: .topic("c")), "and directly above the first card below it")
        XCTAssertNotNil(board.benchLineSlot(.above, of: .topic("b")))
        XCTAssertNotNil(board.benchLineSlot(.below, of: .topic("c")))
        XCTAssertNil(model(inPlay: 0).benchLineSlot(.above, of: .topic("a")), "the line is above every card")
        XCTAssertNil(model(inPlay: 4).benchLineSlot(.below, of: .topic("d")), "the line is below every card")
    }

    @MainActor
    func testMoveBenchLineAboveAndBelowAskTheHostForTheDragThatPutsTheLineNextToTheCard() async {
        // a | b c
        let line = BenchLineFixture(records: [topic("a", order: 0), topic("b", order: 1), topic("c", order: 2)], above: 1)
        let link = FakeEnvironmentLink()
        link.initial = [.topics(TopicContents(records: line.records, benchLine: line.benchLine))]
        let store = store(on: link)
        func move(_ side: BenchLineSide, of card: String) async -> EnvironmentCommand? {
            let sent = link.requests.count
            store.moveBenchLine(side, of: .topic(card))
            await eventually("the move was not sent and answered") { link.requests.count > sent && !store.changingTopic }
            return link.requests.last?.command
        }
        XCTAssertFalse(store.canMoveBenchLine(.below, of: .topic("a")), "the line is already directly below a")
        XCTAssertFalse(store.canMoveBenchLine(.above, of: .topic("b")), "the line is already directly above b")
        let below = await move(.below, of: "c")
        XCTAssertEqual(below, .moveBenchLine(.after(.topic(.id("c")))), "Below on the last card shows every card")
        let middle = await move(.above, of: "c")
        XCTAssertEqual(middle, .moveBenchLine(.after(.topic(.id("b")))), "Above on a card goes after the card before it")
        let top = await move(.above, of: "a")
        XCTAssertEqual(top, .moveBenchLine(.top), "Above on the first card puts the line above every card")
    }

    func testMoveBenchLineAboveAndBelowAreNotForAPinnedCardOrOneOffTheBoard() {
        let board = model(inPlay: 2)
        XCTAssertNil(board.benchLineSlot(.above, of: .topic("pinned")))
        XCTAssertNil(board.benchLineSlot(.below, of: .topic("pinned")))
        XCTAssertNil(board.benchLineSlot(.below, of: .topic("missing")))
    }

    func testTheLineShowsWhenNoCardIsBelowItSoTheMouseCanReachIt() {
        XCTAssertEqual(shown(model(inPlay: 4, at: "d")), ["topic-pinned", "topic-a", "topic-b", "topic-c", "topic-d", "bench-line"])
        XCTAssertEqual(shown(model(inPlay: 0, at: "@1")), ["topic-pinned", "bench-line", "no-topic"],
                       "with no card above it either, the line stays directly under the Pinned cards")
    }

    func testTheNextTopicAfterACardCanBeTheDormantBoardSessionUnderItAndSettleNamesIt() {
        // Pinned, then a, ~notes | b, c, d. The Board Session has no live Session: it is Dormant.
        let notes = BoardSession(id: "notes", order: 0.5, session: .object(["name": .string("fresh-notes"), "directory": .string("/work/app")]))
        let board = model(inPlay: 2, at: "a", boardSessions: [notes])
        XCTAssertEqual(board.nextTopic(after: .topic("a")), .session("notes"))
        // The Settle step's note, "Then opens: …", names the next card by its row's title.
        XCTAssertEqual(board.rows.first { $0.id == .session("notes") }?.title, "fresh-notes")
        XCTAssertEqual(board.rows.first { $0.id == .session("notes") }?.idleLabel, "Dormant")
    }

    func testTheNextTopicIsTheNextCardThatShowsElseTheFirstInPlayCard() {
        // In Play: a, b. Bench: c, d.
        XCTAssertEqual(model(inPlay: 2, at: "a").nextTopic(after: .topic("a")), .topic("b"), "the next In Play card")
        XCTAssertEqual(model(inPlay: 2, at: "b").nextTopic(after: .topic("b")), .topic("a"),
                       "the last In Play card goes to the first, not to the hidden Bench")
        XCTAssertEqual(model(inPlay: 2, benchShown: true, at: "b").nextTopic(after: .topic("b")), .topic("c"),
                       "a shown Bench shows the next card")
        XCTAssertEqual(model(inPlay: 2, at: "d").nextTopic(after: .topic("d")), .topic("a"),
                       "a Benched card under a hidden Bench goes to the first In Play card")
        XCTAssertEqual(model(inPlay: 3, at: "b").nextTopic(after: .topic("b")), .topic("c"), "the line is no Next Topic")
        XCTAssertEqual(model(inPlay: 3, at: "c").nextTopic(after: .topic("c")), .topic("a"), "it is not the line that comes after the last card")
        XCTAssertEqual(model(inPlay: 4, at: "d").nextTopic(after: .topic("d")), .topic("a"),
                       "with an empty Bench and no Bench line, the last In Play card still goes to the first")
        let pinnedBetween = [topic("a", order: 0), topic("pinned", order: 1, pinned: true), topic("c", order: 2)]
        XCTAssertEqual(model(inPlay: 1, at: "a", records: pinnedBetween).nextTopic(after: .topic("a")), .topic("c"),
                       "with no other In Play card, a Benched card, not the Pinned Topic next in the order")
        XCTAssertEqual(model(inPlay: 1, at: "a", records: Array(pinnedBetween.prefix(2))).nextTopic(after: .topic("a")), .noTopic,
                       "with only a Pinned Topic left, no Topic")
        XCTAssertEqual(model(inPlay: 2, at: "@1", windows: [.fixture(savedSessionID: "$1")], boardSessions: [BoardSession(id: "$1", order: 1.5)])
                        .nextTopic(after: .session("$1")), .topic("a"),
                       "a Board Session, the last card that shows, goes to the first card above the line")
        let onlyInPlay = model(inPlay: 1, at: "a")
        XCTAssertEqual(onlyInPlay.nextTopic(after: .topic("a")), .topic("b"), "with no other card In Play, a Benched card")
        XCTAssertFalse(onlyInPlay.shows(.topic("b")), "which Bench does not open, because the Bench hides it")
    }

    func testMoveUpAndMoveDownEnableAcrossTheLineAndTheHiddenBenchEnablesUpFromEveryBenchedCard() {
        let hidden = model(inPlay: 2)
        XCTAssertFalse(hidden.steps(of: TopicGroupID.topic("pinned")).canMove(.up), "a Pinned card stays among the Pinned cards")
        XCTAssertFalse(hidden.steps(of: TopicGroupID.topic("a")).canMove(.up), "the first card has no Up")
        XCTAssertEqual(hidden.steps(of: TopicGroupID.topic("b")).down, .bench, "the last card above the line goes across it")
        for card in ["c", "d"] {
            XCTAssertTrue(hidden.steps(of: TopicGroupID.topic(card)).canMove(.up), "Up from the Benched \(card) is Unbench")
            XCTAssertEqual(hidden.steps(of: TopicGroupID.topic(card)).up, .unbench)
            XCTAssertFalse(hidden.steps(of: TopicGroupID.topic(card)).canMove(.down), "no card shows below the Bench")
        }

        let shown = model(inPlay: 2, benchShown: true)
        XCTAssertEqual(shown.steps(of: TopicGroupID.topic("c")).up, .unbench)
        XCTAssertEqual(shown.steps(of: TopicGroupID.topic("d")).up, .reorder(.before(.topic("c"))))
        XCTAssertTrue(shown.steps(of: TopicGroupID.topic("c")).canMove(.down))
        XCTAssertFalse(shown.steps(of: TopicGroupID.topic("d")).canMove(.down))
    }

    func testTheOpenedNoTopicSessionMovesUpToAddItToTheBoard() {
        let inPlay = model(inPlay: 2, at: "@1")
        XCTAssertEqual(inPlay.steps(of: TopicGroupID.noTopic).up, .unbenchSession)
        XCTAssertTrue(inPlay.steps(of: TopicGroupID.noTopic).canMove(.up))
        XCTAssertFalse(inPlay.steps(of: TopicGroupID.noTopic).canMove(.down))
        XCTAssertFalse(model(inPlay: 2, at: "a").steps(of: TopicGroupID.noTopic).canMove(.up), "no Session is opened in No Topic")
    }

    func testABoardSessionStepsAmongTheCardsAndDownAcrossTheLine() {
        let topics = model(inPlay: 3, windows: [.fixture(savedSessionID: "$1")], boardSessions: [BoardSession(id: "$1", order: 1.5)])
        XCTAssertEqual(topics.steps(of: TopicGroupID.session("$1")).up, .reorder(.before(.topic("b"))))
        XCTAssertTrue(topics.steps(of: TopicGroupID.session("$1")).canMove(.up))
        XCTAssertEqual(topics.steps(of: TopicGroupID.session("$1")).down, .bench, "which takes its card off the Board")
    }

    func testABoardSessionAboveTheLineShowsAmongTheCardsAndOneBelowItIsHiddenWithTheBench() {
        let windows: [TmuxWindow] = [.fixture(id: "@2", sessionID: "$2", savedSessionID: "$2")]
        let session = [BoardSession(id: "$2", order: 0.5)]
        let placed = model(inPlay: 2, windows: windows, boardSessions: session)
        XCTAssertEqual(shown(placed), ["topic-pinned", "topic-a", "board-session-$2", "bench-line"])
        XCTAssertEqual(placed.cut.below.map(\.id), [.topic("b"), .topic("c"), .topic("d")])
        XCTAssertEqual(placed.steps(of: TopicGroupID.session("$2")).down, .bench)
        let below = model(inPlay: 1, windows: windows, boardSessions: session)
        XCTAssertEqual(shown(below), ["topic-pinned", "topic-a", "bench-line"], "a card below the line is hidden, as a Benched Topic is")
        XCTAssertEqual(below.cut.below.map(\.id), [.session("$2"), .topic("b"), .topic("c"), .topic("d")])
    }

    private func cards(_ model: BoardModel) -> [QuickSwitchTarget] {
        QuickSwitchTargets(model: model, sessions: [], windows: [], tabIDs: []).cards
    }

    func testWithNoCardLeftForTheBenchTheListKeepsTheBenchLineAndItIsNoCard() {
        let wide = model(inPlay: 4, at: "@1")
        XCTAssertEqual(shown(wide), ["topic-pinned", "topic-a", "topic-b", "topic-c", "topic-d", "bench-line", "no-topic"])
        XCTAssertEqual(wide.list.compactMap(\.cardID?.quickSwitchTarget), wide.rows.compactMap(\.id.quickSwitchTarget))
        XCTAssertEqual(wide.isBenchShown, false, "the line is there, with an empty Bench behind it")
    }

    func testPinnedCardsAlwaysShowAndDoNotCountTowardInPlay() {
        let topics = model(inPlay: 2)
        XCTAssertEqual(shown(topics), ["topic-pinned", "topic-a", "topic-b", "bench-line"])
        XCTAssertEqual(topics.isBenchShown, false)
        XCTAssertEqual(topics.rows.filter(\.isPinned).map(\.id), [.topic("pinned")], "only the Pinned card says Pinned")
        XCTAssertEqual(topics.rows.map(\.id), [.topic("pinned"), .topic("a"), .topic("b"), .topic("c"), .topic("d")],
                       "the Bench changes what shows, not the order of the cards")
        XCTAssertEqual(shown(model(inPlay: 2, benchShown: true)),
                       ["topic-pinned", "topic-a", "topic-b", "bench-line", "topic-c", "topic-d"])
    }

    func testChooseUnbenchedListsEveryCardAboveAndBelowTheLine() {
        let withSession = model(inPlay: 2, windows: [.fixture(id: "@2", sessionID: "$2", savedSessionID: "$2")],
                                boardSessions: [BoardSession(id: "$2", order: 0.5)])
        XCTAssertEqual(CheckAction.chooseUnbenched.listed(withSession).map(\.id),
                       [.topic("a"), .session("$2"), .topic("b"), .topic("c"), .topic("d")], "Choose Unbenched lists a Board Session")
    }

    func testAHiddenBenchShowsOnlyTheLocationsCardUnderTheLine() {
        let topics = model(inPlay: 2, at: "d")
        XCTAssertEqual(shown(topics), ["topic-pinned", "topic-a", "topic-b", "bench-line", "topic-d"])
        XCTAssertEqual(topics.isBenchShown, false, "a jump to a Benched card does not show the whole Bench")
    }

    func testTheNoTopicSessionShowsRightUnderTheLineWhetherTheBenchShowsOrNot() {
        XCTAssertEqual(shown(model(inPlay: 2, at: "@1")),
                       ["topic-pinned", "topic-a", "topic-b", "bench-line", "no-topic"])
        XCTAssertEqual(shown(model(inPlay: 2, benchShown: true, at: "@1")),
                       ["topic-pinned", "topic-a", "topic-b", "bench-line", "no-topic", "topic-c", "topic-d"])
    }

    func testAShownBenchShowsTheLocationsCardAtItsPlaceInTheList() {
        let topics = model(inPlay: 2, benchShown: true, at: "d")
        XCTAssertEqual(shown(topics), ["topic-pinned", "topic-a", "topic-b", "bench-line", "topic-c", "topic-d"],
                       "nothing reorders for display")
        XCTAssertEqual(topics.benchedLocation, .topic("d"))
        XCTAssertEqual(model(inPlay: 2, at: "d").benchedLocation, .topic("d"), "the hidden Bench shows the Location's card")
        XCTAssertNil(model(inPlay: 2, benchShown: true, at: "a").benchedLocation, "an In Play card is not on the Bench")
        XCTAssertNil(model(inPlay: 2, benchShown: true, at: "@1").benchedLocation, "the opened No Topic Session is not on the Bench")
    }

    func testTheRailShowsTheOpenCardsUnderTheBenchLine() {
        XCTAssertEqual(model(inPlay: 2, at: "d").openBelowBenchLine, [.topic("d")], "a Benched Location")
        XCTAssertEqual(model(inPlay: 2, benchShown: true, at: "d").openBelowBenchLine, [.topic("d")],
                       "only the open card, not the whole Bench")
        XCTAssertEqual(model(inPlay: 2, at: "@1").openBelowBenchLine, [.session(TmuxWindow.fixture().sessionID)], "the opened No Topic Session")
        XCTAssertEqual(model(inPlay: 2, at: "a").openBelowBenchLine, [], "a card above the line has its numbered cell")
    }

    func testTheListSplitsIntoTheTopThatStaysAndTheBenchedCardsThatScroll() {
        let topics = model(inPlay: 2, benchShown: true, at: "@1")
        XCTAssertEqual(topics.listParts.top.map(\.id), ["topic-pinned", "topic-a", "topic-b", "bench-line", "no-topic"])
        XCTAssertEqual(topics.listParts.bench?.map(\.id), ["topic-c", "topic-d"])
        XCTAssertEqual(topics.benchCardIDs, [.topic("c"), .topic("d")])
        XCTAssertTrue(topics.isBenched(.topic("c")))
        XCTAssertFalse(topics.isBenched(.topic("a")))
        XCTAssertEqual(model(inPlay: 2).listParts.bench?.map(\.id), [], "a hidden Bench away from the Location shows no card")
        let wide = model(inPlay: 4, at: "@1")
        XCTAssertEqual(wide.listParts.bench?.map(\.id), [], "with no card below the line, the Bench holds nothing")
        XCTAssertEqual(wide.listParts.top.map(\.id), shown(wide))
        XCTAssertEqual(wide.benchCardIDs, [])
    }

    func testADragShowsBenchedCardsOnlyForAMoment() {
        XCTAssertEqual(shown(model(inPlay: 2, benchPeek: .all)),
                       ["topic-pinned", "topic-a", "topic-b", "bench-line", "topic-c", "topic-d"],
                       "an In Play card that crosses the hidden line opens the Bench")
        XCTAssertEqual(shown(model(inPlay: 2, at: "b", benchPeek: .card(.topic("c")))),
                       ["topic-pinned", "topic-a", "topic-b", "bench-line", "topic-c"],
                       "the card that a move sent to the hidden Bench shows under the line until it folds in")
        XCTAssertEqual(model(inPlay: 2, benchPeek: .all).isBenchShown, true)
    }

    func testADragReachesTheCardsWithItsPinAndTheLineItemAndTheNoTopicSessionStayAmongThem() {
        let topics = model(inPlay: 2, benchShown: true, at: "@1")
        let unpinned: [StackSlot<BoardDragID>] = [.item(.card(.topic("a"))), .item(.card(.topic("b"))), .item(.benchLine), .fixed("no-topic"),
                                                  .item(.card(.topic("c"))), .item(.card(.topic("d")))]
        XCTAssertEqual(topics.dragSlots(around: "topic-a"), unpinned)
        XCTAssertEqual(topics.dragSlots(around: "topic-d"), unpinned)
        XCTAssertEqual(topics.dragSlots(around: "bench-line"), unpinned, "the line slides with the cards it is between")
        XCTAssertEqual(topics.dragSlots(around: "topic-pinned"), [.item(.card(.topic("pinned")))], "a Pinned card reaches no card that is not Pinned")
    }

    func testWhileTheBenchIsHiddenEveryCardCanReachTheOtherSideOfTheLine() {
        let topics = model(inPlay: 2, at: "d")
        let unpinned: [StackSlot<BoardDragID>] = [.item(.card(.topic("a"))), .item(.card(.topic("b"))), .item(.benchLine), .item(.card(.topic("d")))]
        XCTAssertEqual(topics.dragSlots(around: "topic-a"), unpinned, "an In Play card can cross the hidden line")
        XCTAssertEqual(topics.dragSlots(around: "topic-d"), unpinned)
        let onBoard = model(inPlay: 2, at: "@2", windows: [.fixture(), .fixture(id: "@2", sessionID: "$2", savedSessionID: "$2")],
                           boardSessions: [BoardSession(id: "$2", order: 0.5)])
        XCTAssertEqual(onBoard.dragSlots(around: "board-session-$2"),
                       [.item(.card(.topic("a"))), .item(.card(.session("$2"))), .item(.benchLine)])
    }

    func testUnderTheShownLineTheBenchedCardsReorderAmongEachOtherAroundTheLocationsCard() {
        let records = records + [topic("e", order: 4)]
        let topics = model(inPlay: 2, benchShown: true, at: "d", records: records)
        XCTAssertEqual(shown(topics), ["topic-pinned", "topic-a", "topic-b", "bench-line", "topic-c", "topic-d", "topic-e"])
        let unpinned: [StackSlot<BoardDragID>] = [.item(.card(.topic("a"))), .item(.card(.topic("b"))), .item(.benchLine),
                                                  .item(.card(.topic("c"))), .item(.card(.topic("d"))), .item(.card(.topic("e")))]
        XCTAssertEqual(topics.dragSlots(around: "topic-c"), unpinned, "the Location's card is a place to land as each other card")
        XCTAssertEqual(topics.dragSlots(around: "topic-d"), unpinned)
        XCTAssertEqual(topics.dragSlots(around: "topic-a"), unpinned)
    }

    func testHintsNumberOnlyTheCardsThatShowInTheirOrder() {
        let hidden = model(inPlay: 2, at: "d")
        XCTAssertEqual(cards(hidden), [.topic("pinned"), .topic("a"), .topic("b"), .topic("d")])
        let targets = QuickSwitchTargets(model: hidden, sessions: [], windows: [], tabIDs: [])
        XCTAssertEqual(targets.target(for: .card(4)), .topic("d"))
        XCTAssertNil(targets.target(for: .card(5)), "past the cards that show, a card key does nothing")
        XCTAssertEqual(targets.step(.topic, .next, from: .topic("b")), .topic("pinned"), "skip the Benched Location")
        XCTAssertEqual(targets.step(.topic, .next, from: .topic("d")), .topic("pinned"), "and wraps after the cards that show")
        XCTAssertEqual(hidden.nextTopic(after: .topic("b")), .topic("d"), "the Next Topic after Settle is the next card that shows")
        XCTAssertEqual(cards(model(inPlay: 2, benchShown: true, at: "@1")),
                       [.topic("pinned"), .topic("a"), .topic("b"), .topic("c"), .topic("d")])
        let shownAtD = model(inPlay: 2, benchShown: true, at: "d")
        XCTAssertEqual(cards(shownAtD), [.topic("pinned"), .topic("a"), .topic("b"), .topic("c"), .topic("d")],
                       "a shown Bench numbers its cards in list order, also with the Location on it")
        XCTAssertEqual(QuickSwitchTargets(model: shownAtD, sessions: [], windows: [], tabIDs: []).target(for: .card(4)), .topic("c"))
    }

    func testSessionsModeHasNoBench() {
        let line = BenchLineFixture(records: records, above: 2)
        let sessions = BoardModel(records: line.records, benchLine: line.benchLine.place, windows: windows, config: Config(),
                                  selection: TopicSelection(), mode: .sessions)
        XCTAssertNil(sessions.isBenchShown)
        let targets = QuickSwitchTargets(model: sessions, sessions: [], windows: [], tabIDs: [])
        XCTAssertEqual(targets.topics, [.topic("pinned"), .topic("a"), .topic("b")])
    }

    func testTopicStepsStayPutWhenEveryTopicIsBenched() {
        let board = model(inPlay: 0, benchShown: true, at: "a", records: [topic("a", order: 0)])
        let targets = QuickSwitchTargets(model: board, sessions: [], windows: [], tabIDs: [])
        XCTAssertNil(targets.step(.topic, .next, from: .topic("a")))
        XCTAssertNil(targets.step(.topic, .previous, from: .topic("a")))
    }

    // MARK: The Commands of the Board

    /// A store whose link has `records` behind a Bench line after the first `above` cards.
    @MainActor
    private func boardStore(_ records: [TopicRecord], above: Int, config: String = "", scheduler: any Scheduler = SystemScheduler.shared) -> (FakeEnvironmentLink, WorkspaceStore) {
        let line = BenchLineFixture(records: records, above: above)
        let link = FakeEnvironmentLink()
        link.initial = [.topics(TopicContents(records: line.records, benchLine: line.benchLine))]
        let store = store(on: link, config: config, scheduler: scheduler)
        store.sidebarMode = .board
        return (link, store)
    }

    /// Runs `command` from Commands and waits for the request that it sends.
    @MainActor
    private func run(_ command: PaletteCommand, on link: FakeEnvironmentLink, by store: WorkspaceStore) async -> EnvironmentRequest? {
        let sent = link.requests.count
        store.palette.run(command)
        await eventually("\(command.rawValue) sent no request") { link.requests.count > sent && !store.changingTopic }
        return link.requests.last
    }

    @MainActor
    func testRaiseAndLowerTheBenchLineCommandsMoveTheLinePastOneCard() async {
        let (link, store) = boardStore([topic("a", order: 0), topic("b", order: 1), topic("c", order: 2)], above: 2)
        XCTAssertTrue(store.palette.commands.contains(.raiseBenchLine))
        XCTAssertTrue(store.palette.commands.contains(.lowerBenchLine))
        let raise = await run(.raiseBenchLine, on: link, by: store)
        XCTAssertEqual(raise, EnvironmentRequest(.moveBenchLine(.up)))
        let lower = await run(.lowerBenchLine, on: link, by: store)
        XCTAssertEqual(lower, EnvironmentRequest(.moveBenchLine(.down)))
    }

    @MainActor
    func testADropNextToTheBenchLineUnbenchesOrBenchesTheCard() async {
        let (link, store) = boardStore([topic("a", order: 0), topic("b", order: 1), topic("c", order: 2)], above: 1)
        await eventually("the Board did not read its records") { store.board.cut.below.count == 2 }
        func drop(_ id: String, _ placement: DropPlacement<BoardDragID>) async -> EnvironmentRequest? {
            let sent = link.requests.count
            placement.move(.topic(id), in: store)
            await eventually("the drop sent no request") { link.requests.count > sent && !store.changingTopic }
            return link.requests.last
        }
        let up = await drop("b", .before(.benchLine))
        XCTAssertEqual(up, EnvironmentRequest(.unbenchTopic, target: .topic(.id("b"))), "last above the line is Unbench")
        let down = await drop("a", .after(.benchLine))
        XCTAssertEqual(down, EnvironmentRequest(.benchTopic, target: .topic(.id("a"))), "first on the Bench is Bench")
        let next = await drop("c", .after(.card(.topic("a"))))
        XCTAssertEqual(next, EnvironmentRequest(.moveCard(.after(.topic(.id("a")))), target: .topic(.id("c"))))
    }

    func testAPinnedCardDroppedFarBelowStaysAmongThePinnedCards() {
        let topics = model(inPlay: 2, benchShown: true, at: "@1")
        let order = topics.dragSlots(around: "topic-pinned")
        let layout = StackLayout(heights: Dictionary(uniqueKeysWithValues: order.map { ($0, 40) }), spacing: 6, dividerItems: [.benchLine])
        XCTAssertNil(layout.placement(of: .card(.topic("pinned")), at: 1000, in: order),
                     "the Bench line is not in a Pinned card's list, so the card cannot cross it")
    }

    @MainActor
    func testMoveTopicDownAndUpMoveTheCardOfTheLocationAndKeepTheLocation() async {
        let (link, store) = boardStore([topic("a", order: 0), topic("b", order: 1), topic("c", order: 2), topic("d", order: 3)], above: 2)
        store.showTopic(.topic("b"))
        XCTAssertEqual(store.location, .emptyTopic(.topic("b")))
        let down = await run(.moveTopicDown, on: link, by: store)
        XCTAssertEqual(down, EnvironmentRequest(.moveCard(.down), target: .topic(.id("b"))))
        XCTAssertEqual(store.location, .emptyTopic(.topic("b")), "Move Topic Down left the Location")
        // The Host moves b across the line, a c | b d, and the next read of tmux follows.
        let moved = BenchLineFixture(records: [topic("a", order: 0), topic("c", order: 1), topic("b", order: 2), topic("d", order: 3)], above: 2)
        link.send(.topics(TopicContents(records: moved.records, benchLine: moved.benchLine)))
        link.send(.snapshot(TmuxSnapshot(windows: [], clients: [], panes: [], serverRunning: true, serverID: "test")))
        let up = await run(.moveTopicUp, on: link, by: store)
        XCTAssertEqual(up, EnvironmentRequest(.unbenchTopic, target: .topic(.id("b"))), "Move Topic Up from the Bench is Unbench")
        XCTAssertEqual(store.location, .emptyTopic(.topic("b")), "Move Topic Up left the Location")
    }

    @MainActor
    func testTheMoveTopicUpRowShowsItsShortcutAndMovesTheActiveTopicUp() async throws {
        let (link, store) = boardStore([topic("pinned", order: -300, pinned: true), topic("upper", order: -200), topic("current", order: 0)], above: 3)
        store.showTopic(.topic("current"))
        store.palette.toggle(.commands)
        store.palette.query = "Move Topic Up"
        let row = try XCTUnwrap(store.palette.results.rows.first { $0.id == "command-Move Topic Up" }, "Move Topic Up is not in Commands")
        XCTAssertEqual(row.trailing, "⌥⌘↑")
        store.palette.perform(.jumpTo, on: row)
        await eventually("Move Topic Up sent no request") { link.requests.count == 1 && !store.changingTopic }
        XCTAssertEqual(link.requests, [EnvironmentRequest(.moveCard(.up), target: .topic(.id("current")))])
    }

    @MainActor
    func testCommandsOfferPinForATopicThatIsNotPinnedAndUnpinForAPinnedOne() async {
        let (link, store) = boardStore([topic("loose", order: 0), topic("held", order: 1, pinned: true)], above: 2)
        store.showTopic(.topic("loose"))
        XCTAssertTrue(store.palette.commands.contains(.pinTopic))
        XCTAssertFalse(store.palette.commands.contains(.unpinTopic), "Unpin shows for a Topic that is not Pinned")
        let pin = await run(.pinTopic, on: link, by: store)
        XCTAssertEqual(pin, EnvironmentRequest(.pin, target: .topic(.id("loose"))))

        store.showTopic(.topic("held"))
        XCTAssertTrue(store.palette.commands.contains(.unpinTopic))
        XCTAssertFalse(store.palette.commands.contains(.pinTopic), "Pin shows for a Pinned Topic")
        let unpin = await run(.unpinTopic, on: link, by: store)
        XCTAssertEqual(unpin, EnvironmentRequest(.unpin, target: .topic(.id("held"))))
    }

    @MainActor
    func testSettleOfTheOnlyTopicSaysThatNoTopicOpensNext() async {
        XCTAssertEqual(model(inPlay: 1, at: "a", records: [topic("a", order: 0)]).nextTopic(after: .topic("a")), .noTopic,
                       "with no other Topic, No Topic")
        let (link, store) = boardStore([topic("alone", order: 0)], above: 1)
        link.settleAnswer = []
        store.showTopic(.topic("alone"))
        store.presentSettleTopic()
        await eventually("Settle did not finish checking Sessions and Worktrees") { store.palette.canAccept }
        XCTAssertEqual(store.palette.stepNote, "Then opens: No Topic")
    }
}
