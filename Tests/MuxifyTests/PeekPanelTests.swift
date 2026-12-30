import AppKit
import Observation
import XCTest
@testable import MuxifyCore

@MainActor
final class PeekPanelTests: XCTestCase {
    /// Taps Control and presses it again, as fast as a hand does: this opens the held peek.
    private func doubleTapControl(_ app: AppHarness) {
        app.store.receiveModifiers([])
        app.store.receiveModifiers(.control)
        app.clock.advance(by: .milliseconds(100))
        app.store.receiveModifiers([])
        app.clock.advance(by: .milliseconds(100))
        app.store.receiveModifiers(.control)
    }

    /// SwiftUI can take more than one turn of the main queue to update the rail on a busy machine.
    private func settleUntilThePeekOpens(_ rail: HostedWindow) async {
        for _ in 0..<20 where rail.window.childWindows?.isEmpty ?? true { await rail.settle() }
    }

    /// After a switch, the next update of the rail waits behind the update of the whole Sidebar. The peek must not.
    func testReleasingTheModifierTakesThePeekOffTheScreenBeforeTheRailUpdates() async throws {
        let app = try AppHarness(self)
        app.store.sidebarMode = .board
        app.store.toggleSidebarRail()
        let rail = HostedWindow(app, size: NSSize(width: 44, height: 600)) { SidebarRail(store: $0, peekWidth: 300) }
        defer { rail.close() }
        try await app.show(app.session("base"))
        doubleTapControl(app)
        await settleUntilThePeekOpens(rail)
        XCTAssertEqual(rail.window.childWindows?.count, 1, "the held peek is open")

        app.store.receiveModifiers([])
        XCTAssertEqual(rail.window.childWindows ?? [], [], "the release takes the peek off the screen at once")
        await rail.settle()
        XCTAssertEqual(rail.window.childWindows ?? [], [])

        doubleTapControl(app)
        await settleUntilThePeekOpens(rail)
        XCTAssertEqual(rail.window.childWindows?.count, 1, "the peek opens again")
    }

    /// In Board mode the held peek shows the Board that the Sidebar already shows, so it must not build it again.
    func testTheHeldPeekInBoardModeDoesNotBuildTheBoardAgain() async throws {
        let app = try AppHarness(self)
        app.store.sidebarMode = .board
        app.store.toggleSidebarRail()
        try await app.show(app.session("base"))
        var changed = false
        withObservationTracking { _ = app.store.board } onChange: { changed = true }
        doubleTapControl(app)
        XCTAssertEqual(app.store.sidebarPeek, .held(.cardModifier(.control), .shown))
        app.store.receiveModifiers([])
        XCTAssertEqual(app.store.sidebarPeek, .closed)
        XCTAssertFalse(changed, "opening and closing the peek built the Board again")
    }
}
