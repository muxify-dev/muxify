import XCTest
@testable import MuxifyCore

/// The command that Reopen leaves on a Pane waits until the App Window's Terminal shows the Pane's Window (ADR 0136).
@MainActor
final class PendingStartTests: XCTestCase {
    func testAStartThatReopenLeftRunsOnceWhenTheTerminalShowsItsWindowAndNotBefore() async throws {
        let app = try AppHarness(self)
        let shown = try app.session("shown")
        let waiting = try app.session("waiting")
        try await app.show(shown)
        let pane = try XCTUnwrap(app.tmux.panes.first { $0.windowID == waiting }).id
        try app.tmux.setPaneOption(pane, Tmux.pendingStartOption, "claude claude-personal --resume 'abc'")
        await app.until("the store did not read the waiting start") { app.store.panes.contains { !$0.pendingStart.isEmpty } }
        XCTAssertTrue(app.tmux.started.isEmpty, "a start ran in a Window that the Terminal does not show")

        try await app.show(waiting)
        await app.until("the start did not run when the Terminal showed its Window") { !app.tmux.started.isEmpty }
        XCTAssertEqual(app.tmux.started.map(\.pane), [pane])
        XCTAssertEqual(app.tmux.started.map(\.command), ["claude-personal --resume 'abc'"])
        XCTAssertEqual(app.tmux.started.map(\.agent), [.claude], "the start records the Agent that Reopen named")
        XCTAssertEqual(app.tmux.panes.first { $0.id == pane }?.pendingStart, "", "the option stays, so the next read would type it again")

        try await app.show(shown)
        try await app.show(waiting)
        XCTAssertEqual(app.tmux.started.count, 1, "the start ran again")
    }
}
