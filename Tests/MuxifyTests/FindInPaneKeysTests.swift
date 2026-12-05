import AppKit
import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// The keys of Find in Pane (ADR 0051) on an App Window whose Terminal is in a hidden window, so that it can have
/// Focus: the find field's keys step through the matches and close the bar, and Esc typed in the Terminal closes the
/// bar only while the searched Pane is its Window's active Pane. PaneSearchTests proves what tmux does with the search.
@MainActor
final class FindInPaneKeysTests: XCTestCase {
    /// An App Window that shows a Session with `panes` Panes and searches its active Pane for "needle"; returns the
    /// harness, the hidden window of its Terminal, and the searched Pane.
    private func searching(panes: Int = 1) async throws -> (AppHarness, HostedWindow, String) {
        let app = try AppHarness(self)
        let window = try app.session("find", panes: panes)
        try await app.show(window)
        let hosted = HostedWindow(app.store.terminalHost, size: NSSize(width: 900, height: 600))
        addTeardownBlock { hosted.close() }
        app.store.showFindInPane()
        XCTAssertTrue(app.store.paneFinder.isShown, "Find in Pane did not show the find bar")
        // The find field reports its Focus, as it does when it becomes the first responder.
        app.store.paneFinder.findFieldHasFocus = true
        app.store.paneFinder.findQuery = "needle"
        await app.until("the query searched no Pane: \(app.link.commands)") { !app.tmux.copyModePanes.isEmpty }
        return (app, hosted, try XCTUnwrap(app.tmux.copyModePanes.first))
    }

    private func steps(_ app: AppHarness) -> [PaneSearch.Step] {
        app.link.commands.compactMap { if case .findInPane(let step, _, _, _) = $0 { step } else { nil } }
    }

    func testTheFindKeysOfTheFieldStepAndClose() async throws {
        let (app, _, pane) = try await searching()
        app.keys.press("enter")
        await app.until("Return in the find field did not go to the next match: \(steps(app))") { self.steps(app).last == .next }
        app.keys.press("shift+enter")
        await app.until("Shift Return in the find field did not go to the previous match: \(steps(app))") {
            self.steps(app).last == .previous
        }
        app.keys.press("escape")
        XCTAssertFalse(app.store.paneFinder.isShown, "Esc in the find field did not close Find in Pane")
        await app.until("Esc left the Pane in copy mode") { !app.tmux.copyModePanes.contains(pane) }
    }

    func testEscapeInTheTerminalClosesTheBarWhileTheSearchedPaneIsActive() async throws {
        let (app, hosted, pane) = try await searching()
        app.store.paneFinder.findFieldHasFocus = false
        hosted.window.makeFirstResponder(app.store.terminal)
        XCTAssertTrue(app.store.terminalHasFocus, "the Terminal does not have Focus")
        // tmux gives Esc to the active Pane, so the key goes on to the Terminal.
        app.keys.press("escape", acts: false)
        await app.until("Esc in the Terminal did not close Find in Pane") { !app.store.paneFinder.isShown }
        await app.until("Esc left the Pane in copy mode") { !app.tmux.copyModePanes.contains(pane) }
    }

    func testEscapeInAnotherPaneKeepsTheBar() async throws {
        let (app, hosted, pane) = try await searching(panes: 2)
        let other = try XCTUnwrap(app.tmux.panes.first { $0.windowID == app.terminalWindow && $0.id != pane }).id
        _ = try app.tmux.run(["select-pane", "-t", other])
        app.store.paneFinder.findFieldHasFocus = false
        hosted.window.makeFirstResponder(app.store.terminal)
        XCTAssertTrue(app.store.terminalHasFocus, "the Terminal does not have Focus")
        let asked = app.link.commands.count
        app.keys.press("escape", acts: false)
        await app.until("Esc in the Terminal did not ask whether the searched Pane is active") {
            app.link.commands.dropFirst(asked).contains(.paneIsActive(pane: pane))
        }
        await waitForTheMainQueueAsync()
        XCTAssertTrue(app.store.paneFinder.isShown, "Esc in another Pane closed Find in Pane")
        XCTAssertTrue(app.tmux.copyModePanes.contains(pane), "Esc in another Pane ended the search")
    }
}
