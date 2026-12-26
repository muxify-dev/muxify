import MuxifyTestSupport
import XCTest
@testable import MuxifyCore

/// How the store attaches a Terminal with native Panes.
@MainActor
final class NativePanesStoreTests: XCTestCase {
    func testWithNativePanesOnTheTerminalGetsASourceForTheWindow() async throws {
        let app = try AppHarness(self, config: "ui:\n  native_panes: true\n")
        let source = FakePaneSource()
        app.link.panes = source
        let session = app.tmux.newSession("work")
        let window = try XCTUnwrap(app.tmux.windows.first { $0.sessionID == session }?.id)
        app.store.refresh()
        await eventually("no Terminal") { app.store.terminal != nil }

        let terminal = try XCTUnwrap(app.store.terminal as? FakeTerminal)
        XCTAssertIdentical(terminal.panes?.source, source)
        XCTAssertEqual(terminal.panes?.window?.rawValue, window)
    }

    func testWithNativePanesOffTheTerminalAttachesItsOwnClient() async throws {
        let app = try AppHarness(self)
        app.link.panes = FakePaneSource()
        _ = app.tmux.newSession("work")
        app.store.refresh()
        await eventually("no Terminal") { app.store.terminal != nil }

        XCTAssertNil((app.store.terminal as? FakeTerminal)?.panes)
    }

    func testAMissingAbilityIsExplainedOnceForEachVersion() throws {
        let app = try AppHarness(self)

        app.store.explainLimit(.noKeyTables, version: "3.3a")
        XCTAssertEqual(app.store.pills.shown?.title, "Your tmux key bindings need tmux 3.4")
        let first = app.store.pills.shown

        app.store.explainLimit(.noKeyTables, version: "3.3a")
        XCTAssertEqual(app.store.pills.shown, first)

        app.store.explainLimit(.noKeyTables, version: "3.3")
        XCTAssertNotEqual(app.store.pills.shown, first)
    }
}
