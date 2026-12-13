import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// What the menu bar and Commands offer for the Sidebar's modes and Move, as the Config and the App Window's state
/// set it (ADR 0083): the item that switches between the Board and Sessions, Show Panes, and Move Session.
@MainActor
final class SidebarModeMenuTests: XCTestCase {
    private typealias Topic = AppHarness

    /// An App Window that shows a Topic's Session, with Agents off in the Sidebar as the swipe suite has it.
    private func showingATopic(config: String = "sidebar:\n  agents: false\n") async throws -> AppHarness {
        let app = try AppHarness(self, config: config)
        try await app.showTopic("swipe")
        return app
    }

    func testTheViewMenuItemSwitchesBetweenTheModesAndLeavesTheWindowWhereItIs() async throws {
        let app = try await showingATopic()
        let window = app.terminalWindow
        XCTAssertEqual(app.store.shownSidebarMode, .board)
        XCTAssertTrue(app.menu.choose("View", "Switch to Sessions"), "the item is missing or disabled")
        XCTAssertEqual(app.store.shownSidebarMode, .sessions)
        XCTAssertNotNil(app.menu.item("View", "Switch to Board"), "the item does not say it switches back")
        XCTAssertTrue(app.menu.choose("View", "Switch to Board"))
        XCTAssertEqual(app.store.shownSidebarMode, .board)
        XCTAssertEqual(app.terminalWindow, window, "a switch of the Sidebar's mode moved the Terminal's Client")
        XCTAssertTrue(app.sentNothing, "a switch of the Sidebar's mode sent a request")
    }

    func testTheSidebarItemNamesWhatChoosingItDoes() async throws {
        let app = try await showingATopic()
        XCTAssertTrue(app.store.sidebarShown)
        XCTAssertNil(app.menu.item("View", "Show Sidebar"), "the View menu offers Show Sidebar while the Sidebar shows")
        XCTAssertTrue(app.menu.choose("View", "Hide Sidebar"), "the item is missing or disabled")
        XCTAssertFalse(app.store.sidebarShown, "Hide Sidebar did not hide the Sidebar")
        XCTAssertNil(app.menu.item("View", "Hide Sidebar"), "the View menu offers Hide Sidebar while the Sidebar is hidden")
        XCTAssertTrue(app.menu.choose("View", "Show Sidebar"), "the item is missing or disabled")
        XCTAssertTrue(app.store.sidebarShown, "Show Sidebar did not show the Sidebar")
    }

    func testRailAndPeekKeysFollowTheViewMenuAndEscapeClosesEitherPeek() async throws {
        let app = try await showingATopic(config: """
        keybindings:
          toggle_sidebar_rail: ctrl+alt+r
          peek_sidebar: ctrl+alt+p
        """)
        XCTAssertEqual(app.menu.item("View", "Use Sidebar Rail")?.isChecked, false)
        XCTAssertFalse(app.menu.choose("View", "Peek Sidebar"))
        app.keys.press("ctrl+alt+r")
        XCTAssertEqual(app.menu.item("View", "Use Sidebar Rail")?.isChecked, true)
        app.store.sidebarPeek = .hover
        app.keys.press("escape")
        XCTAssertEqual(app.store.sidebarPeek, .closed)
        app.store.sidebarPeek = .hover
        app.keys.press("ctrl+alt+p")
        XCTAssertEqual(app.store.sidebarPeek, .pinned)
        app.keys.press("escape")
        XCTAssertEqual(app.store.sidebarPeek, .closed)
        XCTAssertFalse(app.keys.press("escape", acts: false))
        XCTAssertTrue(app.menu.choose("View", "Peek Sidebar"))
        app.keys.press("ctrl+alt+p")
        XCTAssertEqual(app.store.sidebarPeek, .closed)
        app.keys.press("ctrl+alt+p")
        XCTAssertTrue(app.menu.choose("View", "Hide Sidebar"))
        XCTAssertEqual(app.store.sidebarPeek, .closed)
        XCTAssertTrue(app.menu.choose("View", "Show Sidebar"))
        XCTAssertTrue(app.store.sidebarRailShown)
        app.keys.press("ctrl+alt+p")
        XCTAssertTrue(app.menu.choose("View", "Use Sidebar Rail"))
        XCTAssertFalse(app.store.sidebarRailShown)
        XCTAssertEqual(app.store.sidebarPeek, .closed)
    }

    func testTheBenchKeyPinsThePeekEvenWhenTheBenchWasAlreadyOpen() async throws {
        let app = try AppHarness(self, topics: [Topic.topic("a", order: 0), Topic.topic("b", order: 1)], benchLineAfter: "a")
        let window = try app.session("a", topic: "a")
        try await app.show(window)
        try await app.recordsRead()
        XCTAssertTrue(app.menu.choose("View", "Use Sidebar Rail"))
        app.keys.press("shift+cmd+s")
        XCTAssertEqual(app.store.sidebarPeek, .pinned)
        XCTAssertEqual(app.store.board.isBenchShown, true)
        app.keys.press("escape")
        XCTAssertTrue(app.menu.choose("View", "Show Bench"))
        XCTAssertEqual(app.store.sidebarPeek, .pinned)
        XCTAssertEqual(app.store.board.isBenchShown, true)
        app.keys.press("shift+cmd+s")
        XCTAssertEqual(app.store.sidebarPeek, .closed)
        XCTAssertEqual(app.store.board.isBenchShown, false)
    }

    func testCommandsOfferOnlyTheSwitchToTheOtherModeAndItRunsAtOnce() async throws {
        let app = try await showingATopic()
        app.palette.open(.commands, query: "Switch to")
        XCTAssertNotNil(app.palette.row("command-Switch to Sessions"), "Commands lacks Switch to Sessions: \(app.palette.rowIDs)")
        XCTAssertNil(app.palette.row("command-Switch to Board"), "the Board shows, yet Commands offers Switch to Board")
        app.palette.press("command-Switch to Sessions")
        XCTAssertFalse(app.palette.isOpen, "the Command did not close the palette")
        await app.until("the Command did not show Sessions") { app.store.shownSidebarMode == .sessions }
    }

    func testWithOneModeOffNeitherTheMenuNorCommandsOfferTheSwitch() async throws {
        let app = try await showingATopic()
        try app.writeConfig("sidebar:\n  agents: false\n  sessions: false\n")
        let item = try XCTUnwrap(app.menu.item("View", "Switch to Sessions"))
        XCTAssertFalse(item.isEnabled, "the View menu item is enabled with Sessions off")
        app.palette.open(.commands, query: "Switch to")
        XCTAssertEqual(app.palette.query, "Switch to", "Commands did not keep the query")
        XCTAssertNil(app.palette.row("command-Switch to Sessions"), "Commands offers a switch with Sessions off")
        XCTAssertNil(app.palette.row("command-Switch to Board"), "Commands offers a switch with Sessions off")
    }

    func testMoveSessionIsDisabledWhileTheBoardIsOffAndEnabledAgainWhenItComesBack() async throws {
        let app = try await showingATopic(config: "")
        XCTAssertEqual(app.menu.item("File", "Move Session…")?.isEnabled, true)
        try app.writeConfig("sidebar:\n  board: false\n")
        XCTAssertEqual(app.menu.item("File", "Move Session…")?.isEnabled, false, "Move Session… stays enabled with the Board off")
        XCTAssertFalse(app.menu.choose("File", "Move Session…"))
        XCTAssertFalse(app.palette.isOpen, "Move opened")
        try app.writeConfig("")
        XCTAssertTrue(app.menu.choose("File", "Move Session…"), "Move Session… did not come back with the Board")
        XCTAssertTrue(app.palette.isOpen, "Move Session… did not open Move")
    }

    func testSidebarPanesTrueShowsThePaneRowsWhateverShowPanesSays() async throws {
        let app = try AppHarness(self)
        try await app.showTopic("layout-open")
        let window = try XCTUnwrap(app.terminalWindow)
        let panes = [try XCTUnwrap(app.tmux.panes.first { $0.windowID == window }).id, try app.tmux.splitWindow(window)]
        await app.until("the store did not read the second Pane") { app.store.panes.count == 2 }
        XCTAssertEqual(app.paneRows(ofTopic: "layout-open"), [], "Pane rows show with the default Config and Show Panes off")
        XCTAssertEqual(app.menu.item("View", "Show Panes")?.isChecked, false)
        try app.writeConfig("sidebar:\n  panes: true\n")
        XCTAssertEqual(app.paneRows(ofTopic: "layout-open"), panes, "sidebar.panes: true shows no Pane rows")
        let item = try XCTUnwrap(app.menu.item("View", "Show Panes"))
        XCTAssertFalse(item.isEnabled, "Show Panes can change what the Config sets")
        XCTAssertFalse(app.menu.choose("View", "Show Panes"))
        XCTAssertEqual(app.paneRows(ofTopic: "layout-open"), panes, "Show Panes hides the Pane rows that the Config shows")
    }
}
