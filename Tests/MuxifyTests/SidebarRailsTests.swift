import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

@MainActor
final class SidebarRailsTests: XCTestCase {
    func testEachModeStartsOffOrFromTheSingleEarlierValue() {
        let unset = SidebarRails(defaults: isolatedDefaults())
        XCTAssertFalse(unset[.board], "no stored value uses the rail on the Board")
        XCTAssertFalse(unset[.sessions], "no stored value uses the rail in Sessions")

        let earlier = isolatedDefaults()
        earlier.set(true, forKey: "sidebarRail")
        XCTAssertTrue(SidebarRails(defaults: earlier)[.board], "the Board starts from the earlier rail")
        XCTAssertTrue(SidebarRails(defaults: earlier)[.sessions], "Sessions starts from the earlier rail")
        var rails = SidebarRails(defaults: earlier)
        rails[.sessions] = false
        XCTAssertFalse(SidebarRails(defaults: earlier)[.sessions], "the Sessions value is remembered")
        XCTAssertTrue(SidebarRails(defaults: earlier)[.board], "the Board still starts from the earlier rail")
    }

    func testUseSidebarRailChangesOnlyTheShownModeAndASwitchTakesTheOtherModesChoice() async throws {
        let app = try AppHarness(self, config: "sidebar:\n  agents: false\n")
        try await app.showTopic("rail")
        XCTAssertTrue(app.menu.choose("View", "Use Sidebar Rail"))
        XCTAssertTrue(app.store.sidebarRailShown, "Use Sidebar Rail did not show the rail on the Board")
        app.store.sidebarPeek = .hover

        XCTAssertTrue(app.menu.choose("View", "Switch to Sessions"))
        XCTAssertFalse(app.store.sidebarRailShown, "Sessions took the Board's rail")
        XCTAssertEqual(app.store.sidebarPeek, .closed, "the peek stayed open over the full Sidebar")
        XCTAssertEqual(app.menu.item("View", "Use Sidebar Rail")?.isChecked, false)

        XCTAssertTrue(app.menu.choose("View", "Switch to Board"))
        XCTAssertTrue(app.store.sidebarRailShown, "the Board forgot its rail")
    }

    func testTheHeldPeekInSessionsKeepsTheRailOfSessions() async throws {
        let app = try AppHarness(self, config: "sidebar:\n  agents: false\n")
        try await app.showTopic("rail")
        app.store.sidebarMode = .sessions
        app.store.toggleSidebarRail()
        app.store.receiveModifiers(.control)
        app.store.receiveModifiers([])
        app.store.receiveModifiers(.control)
        XCTAssertTrue(app.store.sidebarPeek.isHeld, "the double tap did not hold the peek")
        XCTAssertTrue(app.store.sidebarRailShown, "the held peek's Board took the rail away")
    }
}
