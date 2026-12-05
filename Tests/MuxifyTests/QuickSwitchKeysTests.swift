import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// The Hints that a held modifier key shows, and the keys that jump and step to cards and Windows, through the key
/// monitor's path on an App Window that shows a Pinned Topic with two Windows. HintTests prove the lists, the numbers
/// and the delay; these prove that the keys reach them.
@MainActor
final class QuickSwitchKeysTests: XCTestCase {
    private typealias Topic = AppHarness

    private struct Fixture {
        let app: AppHarness
        /// The Pinned Topic's two Windows, in one Session.
        let first: String, second: String
        /// The Session with no Topic and its Window.
        let noTopicSession: String, noTopic: String
    }

    /// The Pinned Topic `first` with a Session of two Windows, which the App Window shows; a Dormant Topic `dormant`
    /// with no Session; a No Topic Session. ⌃W is the first Window's key.
    private func showingThePinnedTopic(keybindings: String = "  select_window_1: ctrl+w\n") async throws -> Fixture {
        let app = try AppHarness(self, config: "keybindings:\n" + keybindings,
                                 topics: [Topic.topic("first", order: 0, pinned: true), Topic.topic("dormant", order: 1)])
        let first = try app.session("topic", topic: "first")
        let session = try XCTUnwrap(app.tmux.windows.first { $0.id == first }).sessionID
        let second = try XCTUnwrap(app.tmux.run(["new-window", "-d", "-P", "-F", "#{window_id}", "-t", session])
            .split(separator: "\n").first.map(String.init))
        let noTopic = try app.session("no-topic")
        let noTopicSession = try XCTUnwrap(app.tmux.windows.first { $0.id == noTopic }).sessionID
        try await app.show(first)
        try await app.recordsRead()
        XCTAssertEqual(app.hint(.topic("first")), "1", "the Pinned Topic's card shows no key at rest")
        return Fixture(app: app, first: first, second: second, noTopicSession: noTopicSession, noTopic: noTopic)
    }

    func testControlHeldShowsTheCardTheWindowAndTheTerminalHintsTogetherAndReleaseRestoresTheRestKeys() async throws {
        let fixture = try await showingThePinnedTopic()
        let app = fixture.app
        await app.keys.holdForHints(.control)
        XCTAssertEqual(app.hint(.topic("first")), "⌃1")
        XCTAssertEqual(app.hint(.window(fixture.first)), "⌃W")
        XCTAssertNotNil(app.hint(.terminal), "holding ⌃ showed no Terminal Hint")
        app.keys.release()
        XCTAssertEqual(app.hint(.topic("first")), "1", "the release did not bring the rest key back")
        XCTAssertNil(app.hint(.terminal))
    }

    func testCardKeysReachTopicsAndNeverANoTopicSession() async throws {
        let fixture = try await showingThePinnedTopic()
        let app = fixture.app
        app.keys.press("ctrl+2")
        await app.until("⌃2 did not show the Dormant Topic's page") { app.emptyTopicPage == .topic("dormant") }
        await app.keys.holdForHints(.control)
        XCTAssertNil(app.hint(.terminal), "the Dormant Topic's page has a Terminal Hint")
        app.keys.release()
        app.keys.press("ctrl+3", acts: false)
        XCTAssertEqual(app.emptyTopicPage, .topic("dormant"), "a No Topic Session has a card number")

        try await app.show(fixture.noTopic)
        XCTAssertTrue(app.board.contains("no topic session " + fixture.noTopicSession), "the opened No Topic card is missing: \(app.board)")
        await app.keys.holdForHints(.control)
        XCTAssertEqual(app.hint(.topic("first")), "⌃1")
        XCTAssertNil(app.hint(.session(fixture.noTopicSession)), "the opened No Topic card has a Hint")
        XCTAssertNil(app.hint(.boardSession(fixture.noTopicSession)), "the opened No Topic card has a Hint")
        app.keys.release()

        app.store.toggleSidebar()
        app.keys.press("ctrl+1")
        await app.until("⌃1 did not go to the Pinned Topic with the Sidebar hidden") { app.store.selectedWindowID == fixture.first }
        await app.keys.holdForHints(.control)
        XCTAssertNil(app.hint(.topic("first")), "a hidden Sidebar has Hints")
    }

    func testOpeningThePaletteClearsTheHeldHints() async throws {
        let app = try await showingThePinnedTopic().app
        await app.keys.holdForHints(.control)
        XCTAssertEqual(app.hint(.topic("first")), "⌃1")
        app.palette.open(.commands)
        XCTAssertEqual(app.hint(.topic("first")), "1", "the open palette did not clear the held Hints")
    }

    func testSessionsModeHintsFollowTheOrderOfTheSessionCards() async throws {
        let fixture = try await showingThePinnedTopic()
        let app = fixture.app
        app.store.sidebarMode = .sessions
        let cards = app.store.sessions.map(\.id)
        XCTAssertEqual(Set(cards), [app.sessionOf(fixture.first), fixture.noTopicSession], "Sessions lists other cards")
        await app.keys.holdForHints(.control)
        for (index, card) in cards.enumerated() {
            XCTAssertEqual(app.hint(.session(card)), "⌃\(index + 1)", "the card \(card) has the wrong number in \(cards)")
        }
        let key = try XCTUnwrap(cards.firstIndex(of: fixture.noTopicSession)) + 1
        app.keys.press("ctrl+\(key)")
        await app.until("⌃\(key) did not go to the No Topic Session") { app.store.selectedWindowID == fixture.noTopic }
    }

    func testTheTopicSessionAndTopicWindowStepKeysRunTheirSteps() async throws {
        let fixture = try await showingThePinnedTopic(keybindings: """
              select_next_topic: ctrl+alt+j
              select_prev_topic: ctrl+alt+k
              select_next_session: ctrl+alt+n
              select_prev_session: ctrl+alt+p
              select_next_topic_window: ctrl+alt+w
              select_prev_topic_window: ctrl+alt+q

            """)
        let app = fixture.app
        let window = try app.session("topic-steps", topic: "first")
        await app.until("the store did not read the new Session") { app.store.windows.contains { $0.id == window } }
        let topicWindows = Set([fixture.first, fixture.second, window])

        app.keys.press("⌃⌥J")
        await app.until("⌃⌥J did not show the Topic below the Pinned Topic") { app.emptyTopicPage == .topic("dormant") }
        app.keys.press("⌃⌥K")
        await app.until("⌃⌥K did not go back to the Pinned Topic") { app.store.selectedWindowID == fixture.first }
        app.keys.press("⌃⌥N")
        await app.until("⌃⌥N did not go to the next Session") { app.store.selectedWindowID == window }
        app.keys.press("⌃⌥P")
        await app.until("⌃⌥P did not go back to the Session before") { app.store.selectedWindowID == fixture.first }
        app.keys.press("⌃⌥W")
        await app.until("⌃⌥W did not go to another Window of the Topic") {
            app.store.selectedWindowID.map { $0 != fixture.first && topicWindows.contains($0) } == true
        }
        app.keys.press("⌃⌥Q")
        await app.until("⌃⌥Q did not go back to the Topic's Window before") { app.store.selectedWindowID == fixture.first }
    }

    func testTheWindowKeyGoesToThatWindowOfTheCurrentSession() async throws {
        let fixture = try await showingThePinnedTopic()
        let app = fixture.app
        try await app.show(fixture.second)
        app.keys.press("⌃W")
        await app.until("⌃W did not go to the Session's first Window") { app.store.selectedWindowID == fixture.first }
    }
}
