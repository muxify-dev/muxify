import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// The Actions and Commands on the current Window, Session and Pane in the palette's view (ADR 0014), on an App
/// Window that shows a live Session.
@MainActor
final class PaletteActionsTests: XCTestCase {
    /// A palette of Windows beside Commands and Go to….
    private let windowsConfig = """
        command_palettes:
          - {name: Commands, keybinding: cmd+shift+p, sources: [commands]}
          - {name: Go to…, keybinding: cmd+p, sources: [topics, sessions]}
          - {name: Windows, keybinding: cmd+shift+w, sources: [windows]}

        """

    /// The app with a Session of two Panes that it shows.
    private func showingASession(config: String = "") async throws -> (app: AppHarness, window: String) {
        let app = try AppHarness(self, config: config)
        try app.session("base")
        let window = try app.session("work", panes: 2)
        try await app.show(window)
        return (app, window)
    }

    func testNewTmuxWindowMakesAWindowInTheSessionAndTheTerminalGoesToIt() async throws {
        let (app, window) = try await showingASession()
        let session = try XCTUnwrap(app.tmux.windows.first { $0.id == window }).sessionID
        let before = Set(app.tmux.windows.map(\.id))
        app.palette.run("New tmux Window")
        await app.until("the Terminal did not go to a new Window") { app.terminalWindow.map { !before.contains($0) } == true }
        let made = app.tmux.windows.filter { !before.contains($0.id) }
        XCTAssertEqual(made.map(\.sessionID), [session], "New tmux Window did not make one Window in the Session it shows")
        await app.until("the App Window does not show the new Window") { app.store.selectedWindowID == made.first?.id }
    }

    func testCancelOfMoveKeepsThePanesTheSessionsAndTheTopics() async throws {
        let (app, _) = try await showingASession()
        let panes = app.tmux.panes
        let records = try app.topics.read()
        app.store.presentMovePane(nil)
        XCTAssertTrue(app.palette.rowIDs.contains("new-topic"), "Move did not open on its Topics: \(app.palette.rowIDs)")
        app.palette.type("Cancelled Topic")
        app.store.palette.changeMoveScope(.window)
        app.palette.close()
        XCTAssertFalse(app.palette.isOpen, "Cancel did not close Move")
        XCTAssertTrue(app.sentNothing, "Cancel sent a request")
        XCTAssertEqual(app.tmux.panes, panes)
        XCTAssertEqual(try app.topics.read(), records)
    }

    func testKillWindowKillsOnlyOnConfirmAfterAcceptToggleAndARowPress() async throws {
        let (app, window) = try await showingASession(config: windowsConfig)
        await openKillWindow(window, in: app)
        XCTAssertEqual(app.palette.note, "This stops every process in the Window.")
        app.palette.accept()
        app.palette.toggleChoice()
        app.palette.press("kill-window")
        XCTAssertTrue(app.sentNothing, "an action other than ⌘↩ sent the kill")
        XCTAssertNotNil(app.palette.row("kill-window"), "an action other than ⌘↩ left the confirm step")
        app.palette.confirm()
        await app.sent(1)
        XCTAssertFalse(app.tmux.windows.contains { $0.id == window }, "⌘↩ did not kill the Window")
        XCTAssertFalse(app.palette.isOpen, "⌘↩ did not close the palette")
    }

    func testKillWindowAsksAgainWhenAPaneCameAfterTheReviewAndKillsOnTheNextConfirm() async throws {
        let (app, window) = try await showingASession(config: windowsConfig)
        await openKillWindow(window, in: app)
        XCTAssertEqual(app.palette.note, "This stops every process in the Window.")
        let extra = try app.tmux.splitWindow(window)
        app.palette.confirm()
        await app.until("the new Pane did not make the step ask again: \(app.palette.note ?? "no note")") {
            app.palette.note?.lowercased().contains("changed") == true
        }
        XCTAssertEqual(app.tmux.panes.first { $0.id == extra }?.windowID, window, "the kill went on over a Pane that the user never saw")
        app.palette.confirm()
        await app.until("the second ⌘↩ did not kill the reviewed Window") { !app.tmux.windows.contains { $0.id == window } }
    }

    func testEachMoveScopeOpensOnItsScopeAndBackGoesToTheSearchWithoutChangingTmux() async throws {
        let (app, _) = try await showingASession()
        let windows = app.tmux.windows, panes = app.tmux.panes
        for scope in ["Pane", "Window", "Session"] {
            app.palette.run("Move \(scope)…")
            XCTAssertEqual(app.palette.breadcrumb?.hasPrefix(scope + " "), true, "Move \(scope) opened on another scope: \(app.palette.breadcrumb ?? "none")")
            app.palette.back()
            XCTAssertEqual(app.palette.query, "Move \(scope)…", "Back did not go back to the search")
            XCTAssertNil(app.palette.breadcrumb, "Back stayed in the step")
            app.palette.close()
        }
        XCTAssertEqual(app.tmux.windows, windows)
        XCTAssertEqual(app.tmux.panes, panes)
        XCTAssertTrue(app.sentNothing, "Move sent a request")
        XCTAssertEqual(try app.topics.read().records, [])
    }

    func testRenameAWindowStartsWithItsNameKeepsBackAndSavesTheNameOfTheWindowItShows() async throws {
        let app = try AppHarness(self)
        try app.addTopic(AppHarness.topic("rename-window"))
        let window = try app.session("rename-window", topic: "rename-window")
        try await app.show(window)
        try app.tmux.renameWindow(window, to: "Before rename")
        await app.until("the store did not read the Window's name") { app.store.selectedWindow?.name == "Before rename" }
        app.palette.run("Rename a Window…")
        XCTAssertEqual(app.palette.query, "Before rename", "Rename did not start with the Window's name")
        app.palette.type("")
        app.palette.back()
        XCTAssertEqual(app.palette.query, "Rename a Window…")
        XCTAssertNil(app.palette.breadcrumb)
        app.palette.close()
        XCTAssertTrue(app.sentNothing, "Back renamed the Window")

        app.palette.run("Rename a Window…")
        app.palette.type("After rename")
        app.palette.accept()
        await app.sent(1)
        XCTAssertEqual(app.tmux.windows.first { $0.id == window }?.name, "After rename")
        XCTAssertFalse(app.palette.isOpen, "Rename did not close the palette")

        try app.addTopic(AppHarness.topic("rename-empty"))
        await app.until("the store did not read the Topic") { app.store.records.contains { $0.id == "rename-empty" } }
        app.store.goToTopic(.topic("rename-empty"))
        await app.until("the Empty Topic page did not open") { app.store.location == .emptyTopic(.topic("rename-empty")) }
        XCTAssertFalse(app.palette.offers("Rename a Window…"), "Rename a Window is offered with no Window")
    }

    func testOnANoTopicSessionCommandsLeaveOutTheTopicAndTabActions() async throws {
        let (app, _) = try await showingASession()
        for title in ["Add a Session…", "Settle Topic…", "Move Pane with Active Tab…", "Remove Session from Topic", "Forget Topic…",
                      "Rename Topic…", "Move Topic Down", "Pin", "Set Topic Note…", "Clear Topic Note"] {
            XCTAssertFalse(app.palette.offers(title), "\(title) is offered with nothing to act on")
        }
    }

    func testMaximizeTerminalShowsItsShortcutAndShowAndHideBrowserTurnTheWindowsBrowserOnAndOff() async throws {
        let (app, window) = try await showingASession()
        app.palette.open(.commands, query: "Maximize Terminal")
        XCTAssertEqual(app.palette.row("command-Maximize Terminal")?.trailing, "⌥⌘J", "Maximize Terminal does not show its shortcut")
        app.palette.close()
        func browser() -> PanelLayout.Shown? { app.tmux.windows.first { $0.id == window }?.storedBrowser.layout.shown }
        app.palette.run("Show Browser")
        XCTAssertFalse(app.palette.isOpen, "Show Browser did not close Commands")
        await app.until("Show Browser did not show the Browser") { app.store.panelLayout.shows(.browser) }
        // The store writes a Window's Browser to tmux after a burst of changes ends.
        app.clock.advance(by: .milliseconds(300))
        await app.until("Show Browser did not turn the Window's Browser on") { browser() == .both }
        app.palette.run("Hide Browser")
        await app.until("Hide Browser did not hide the Browser") { !app.store.panelLayout.shows(.browser) }
        app.clock.advance(by: .milliseconds(300))
        await app.until("Hide Browser did not turn the Window's Browser off") { browser() == .terminal }
    }

    /// The Windows palette's row of `window`, and its Kill Window action.
    private func openKillWindow(_ window: String, in app: AppHarness) async {
        app.palette.open(named: "Windows")
        app.palette.act("Kill Window", on: "window:" + window)
        XCTAssertEqual(app.palette.breadcrumb?.hasSuffix("› Kill Window"), true, "Kill Window did not open its confirm step")
        await app.until("the Kill confirm step did not finish its review: \(app.palette.rowIDs)") { app.palette.row("kill-window") != nil }
    }
}
