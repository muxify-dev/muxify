import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// An open Topic with two folders shows one list of Topic Windows, and the Window keys count it (ADR 0128).
@MainActor
final class TopicWindowsTests: XCTestCase {
    private struct Fixture {
        let app: AppHarness
        /// The Windows of `fix` in the order of its card: two in `gs`, one in `client`, one in the second `gs` Session.
        let gs1: String, gs2: String, client: String, gs3: String
        let all: [String]
    }

    private let keybindings = """
        keybindings:
          select_window_1: ctrl+w
          select_window_2: ctrl+e
          select_window_3: ctrl+r
          select_window_4: ctrl+t
          select_next_window: ctrl+alt+n
          select_prev_window: ctrl+alt+p
          toggle_last_window: ctrl+alt+l

        """

    /// The Topic `fix` with the Sessions `gs/fix` (two Windows), `client/fix` and `gs+2/fix`, oldest first.
    private func twoFolders() async throws -> Fixture {
        let app = try AppHarness(self, config: keybindings, topics: [AppHarness.topic("fix", order: 0)])
        let gs1 = try app.session("gs/fix", topic: "fix")
        let session = try XCTUnwrap(app.sessionOf(gs1))
        let gs2 = try XCTUnwrap(app.tmux.run(["new-window", "-d", "-P", "-F", "#{window_id}", "-t", session])
            .split(separator: "\n").first.map(String.init))
        let client = try app.session("client/fix", topic: "fix")
        let gs3 = try app.session("gs+2/fix", topic: "fix")
        try await app.show(gs1)
        try await app.recordsRead()
        await app.until("the store did not read every Window") { app.store.windows.count == 4 }
        return Fixture(app: app, gs1: gs1, gs2: gs2, client: client, gs3: gs3, all: [gs1, gs2, client, gs3])
    }

    func testAnOpenTopicListsItsWindowsInOneListWithTheFolderOfEachSession() async throws {
        let fixture = try await twoFolders()
        let row = try XCTUnwrap(fixture.app.store.board.rows.first { $0.id == .topic("fix") })
        XCTAssertEqual(row.topicWindows.map(\.id), fixture.all)
        XCTAssertEqual(row.topicWindows.map(\.folderLabel), ["gs", "gs", "client", "gs 2"],
                       "a second Session in a folder is gs 2, after the Session before it")
        XCTAssertEqual(row.windows.map(\.id), fixture.all)
    }

    func testTheRailHeaderUsesTheCardOrderAndConfiguredWindowKeysOnTheBoardOnly() async throws {
        let fixture = try await twoFolders()
        let store = fixture.app.store
        XCTAssertNil(store.headerTopicStrip)
        store.toggleSidebarRail()
        let strip = try XCTUnwrap(store.headerTopicStrip)
        XCTAssertEqual(strip.title, store.board.activeCard?.title)
        XCTAssertEqual(strip.hint, 1)
        XCTAssertEqual(strip.windows.map(\.id), fixture.all)
        XCTAssertEqual(strip.windows.map(\.shortcut), ["⌃W", "⌃E", "⌃R", "⌃T"])
        XCTAssertEqual(strip.windows.map(\.startsSession), [true, false, true, true])
        XCTAssertEqual(strip.windows.map(\.folder), ["gs", "gs", "client", "gs 2"])
        XCTAssertTrue(strip.windows[1].menuTitle.hasPrefix("gs  "))
        XCTAssertTrue(strip.windows[1].help.hasPrefix("gs  "))
        store.toggleSidebarMode()
        XCTAssertNil(store.headerTopicStrip)
    }

    func testTheRailHeaderTitlePinsThePeekAndShowsItInSessionsToo() async throws {
        let store = try await twoFolders().app.store
        store.toggleSidebarRail()
        store.toggleSidebarMode()
        store.toggleSidebarRail()
        XCTAssertTrue(store.sidebarRailShown)
        XCTAssertNil(store.headerTopicStrip, "Sessions mode shows the Session name, not the Topic strip")
        XCTAssertFalse(store.headerTitleIsPinned)
        store.sidebarPeek = .hover
        XCTAssertFalse(store.headerTitleIsPinned, "a hover peek closes by itself, so it shows no mark")
        store.sidebarPeek = .closed
        store.peekSidebar()
        XCTAssertEqual(store.sidebarPeek, .pinned)
        XCTAssertTrue(store.headerTitleIsPinned)
        XCTAssertEqual(store.shownSidebarMode, .sessions, "the pinned peek shows the Sidebar mode that shows")
        store.peekSidebar()
        XCTAssertEqual(store.sidebarPeek, .closed)
        XCTAssertFalse(store.headerTitleIsPinned)
    }

    func testTheRailHeaderShowsSplitsAndZoomInTheWindowListAndMenu() {
        let split = HeaderWindow(window: .fixture(paneCount: 3), folder: "gs")
        let zoom = HeaderWindow(window: .fixture(paneCount: 2, isZoomed: true), folder: "gs")
        XCTAssertNil(HeaderWindow(window: .fixture(), folder: "gs").panes)
        XCTAssertNil(HeaderWindow(window: zoom.window).panes, "The Session header stays unchanged")
        XCTAssertEqual(split.panes, "◫ 3")
        XCTAssertTrue(split.menuTitle.hasSuffix("◫ 3"))
        XCTAssertEqual(zoom.panes, "⤢ 2")
        XCTAssertTrue(zoom.menuTitle.hasSuffix("⤢ 2"))
    }

    func testTheWindowKeysCountTheTopicsWindowsAcrossItsFolders() async throws {
        let fixture = try await twoFolders()
        let app = fixture.app
        for (key, expected) in [("⌃W", fixture.gs1), ("⌃E", fixture.gs2), ("⌃R", fixture.client), ("⌃T", fixture.gs3)] {
            XCTAssertTrue(app.keys.press(key))
            await app.until("\(key) did not go to \(expected)") { app.store.selectedWindowID == expected }
        }
        // The hints number the same list.
        await app.keys.holdForHints([.control])
        for (key, window) in zip(["⌃W", "⌃E", "⌃R", "⌃T"], fixture.all) {
            XCTAssertEqual(app.hint(.window(window)), key, "the hint of \(window)")
        }
        app.keys.release()
    }

    func testNextAndPreviousWindowGoThroughTheFoldersAndWrap() async throws {
        let fixture = try await twoFolders()
        let app = fixture.app
        for expected in [fixture.gs2, fixture.client, fixture.gs3, fixture.gs1] {
            XCTAssertTrue(app.keys.press("⌃⌥N"))
            await app.until("⌃⌥N did not go to \(expected)") { app.store.selectedWindowID == expected }
        }
        for expected in [fixture.gs3, fixture.client] {
            XCTAssertTrue(app.keys.press("⌃⌥P"))
            await app.until("⌃⌥P did not go to \(expected)") { app.store.selectedWindowID == expected }
        }
    }

    func testLastWindowIsTheWindowTheTopicShowedBeforeAcrossItsFolders() async throws {
        let fixture = try await twoFolders()
        let app = fixture.app
        try await app.show(fixture.client)
        try await app.show(fixture.gs2)
        // tmux keeps no Last Window across Sessions: gs/fix last showed gs1, but the Topic showed client before gs2.
        for expected in [fixture.client, fixture.gs2, fixture.client] {
            XCTAssertTrue(app.keys.press("⌃⌥L"))
            await app.until("toggle_last_window did not go to \(expected)") { app.store.selectedWindowID == expected }
        }
    }

    func testAnotherTopicKeepsItsOwnLastWindow() async throws {
        let fixture = try await twoFolders()
        let app = fixture.app
        try app.addTopic(AppHarness.topic("other", order: 1))
        let first = try app.session("a/other", topic: "other")
        let second = try app.session("b/other", topic: "other")
        try await app.show(first)
        try await app.show(second)
        try await app.show(fixture.gs1)
        try await app.show(fixture.client)
        XCTAssertTrue(app.keys.press("⌃⌥L"))
        await app.until("the Topic's Last Window was not gs1") { app.store.selectedWindowID == fixture.gs1 }
    }
}
