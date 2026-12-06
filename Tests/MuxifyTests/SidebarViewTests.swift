import AppKit
import SwiftUI
import XCTest
import MuxifyTestSupport
@testable import MuxifyCore

/// The Sidebar drawn in a hosted window on the App Harness's store: where a card puts its Tags, its Note, its Settle
/// and Reopen controls and its age, what a press on a header does, and the parts of a Window row.
@MainActor
final class SidebarViewTests: XCTestCase {
    private var app: AppHarness!
    private var base = ""
    private var sidebar: HostedWindow!

    override func tearDown() async throws {
        sidebar?.close()
        sidebar = nil
        app = nil
    }

    private static let tags = "topics:\n  tags:\n    work: {color: blue}\n    personal: {}\n"

    /// The harness with `config`, and the Sidebar as the App Window shows it, at its default width.
    private func show(config: String = "", topics: [TopicRecord] = []) async throws {
        app = try AppHarness(self, config: config, topics: topics)
        app.store.sessionsVisible = true
        app.store.agentsVisible = true
        app.store.sidebarMode = .board
        // The App Window shows a Session with no Topic, as in the e2e Sandboxes.
        base = try app.session("base")
        let width = SidebarWidth.shown(dragged: nil, size: app.store.config.interfaceFontSize)
        sidebar = HostedWindow(app, size: NSSize(width: width, height: 900)) { store in
            SidebarView(store: store, fontFamily: store.config.sidebarFontFamily)
        }
        try await app.show(base)
    }

    /// Waits until the Sidebar shows what `condition` asks of it, and returns it.
    @discardableResult
    private func until(_ message: @autoclosure () -> String, file: StaticString = #filePath, line: UInt = #line,
                       _ condition: (HostedWindow) -> Bool) async -> HostedWindow {
        await eventually(message() + "; the Sidebar shows " + sidebar.elements.filter { !$0.identifier.isEmpty }
                            .map { "\($0.identifier)=\($0.value)" }.joined(separator: " "), file: file, line: line) {
            await self.sidebar.settle()
            return condition(self.sidebar)
        }
        return sidebar
    }

    /// Opens the card or the group of the header `id`, as a press on the header does.
    private func open(_ id: String, file: StaticString = #filePath, line: UInt = #line) async {
        await until("no header \(id)", file: file, line: line) { $0.element(id) != nil }
        if sidebar.element(id)?.value.contains("expanded") != true { XCTAssertTrue(sidebar.press(id), file: file, line: line) }
        await until("\(id) did not open", file: file, line: line) { $0.element(id)?.value.contains("expanded") == true }
    }

    typealias Rect = (left: CGFloat, top: CGFloat, right: CGFloat, bottom: CGFloat)

    /// (left, top, right, bottom) of an element, with y up, as the e2e checks read a frame.
    private func rect(_ id: String) -> Rect? {
        sidebar.element(id).map { ($0.frame.minX, $0.frame.maxY, $0.frame.maxX, $0.frame.minY) }
    }

    // MARK: Tags

    /// Waits until the card of `id` shows Tags with `names` where `place` holds for the (tags, header) frames.
    private func tags(_ id: String, _ names: String, _ message: String, file: StaticString = #filePath, line: UInt = #line,
                      place: @escaping (_ tags: Rect, _ header: Rect) -> Bool = { _, _ in true }) async {
        await until("\(message): want the Tags \(names), have \(String(describing: sidebar.element("tags-topic-" + id)?.value)) at "
                    + "\(String(describing: rect("tags-topic-" + id))) in \(String(describing: rect("topic-" + id)))", file: file, line: line) { window in
            guard window.element("tags-topic-" + id)?.value == names, let tags = self.rect("tags-topic-" + id),
                  let header = self.rect("topic-" + id) else { return false }
            return place(tags, header)
        }
    }

    func testCornerTagMarksEndTheTitleLineOfAClosedCardWithASummaryInConfigOrder() async throws {
        try await show(config: Self.tags + "sidebar:\n  tag_placement: corner\n")
        try app.addTopic(AppHarness.topic("tg-corner", order: 5, pinned: true, tags: ["personal", "gone", "work"]))
        try app.session("tg-corner", topic: "tg-corner")
        await tags("tg-corner", "work, personal, gone", "a closed card with a Summary does not show three small Tag Marks in "
                   + "Config order at the right end of its title line, right of its Pin") { tags, header in
            header.top - tags.top < 14 && header.top - header.bottom > 30 && header.right - tags.right < 14 && tags.right - tags.left < 40
        }
    }

    func testCornerTagMarksEndTheTitleLineOfAnOpenCard() async throws {
        try await show(config: Self.tags + "sidebar:\n  tag_placement: corner\n")
        try app.addTopic(AppHarness.topic("tg-open", pinned: true, tags: ["work"]))
        try await app.show(app.session("tg-open", topic: "tg-open"))
        await tags("tg-open", "work", "the Active Topic card does not show its Tag Mark at the right end of its title line, right of its Pin") {
            tags, header in header.top - tags.top < 14 && header.right - tags.right < 14
        }
    }

    func testLinePlacementPutsTheChipsOnTheirOwnLineUnderTheTitle() async throws {
        try await show(config: Self.tags + "sidebar:\n  tag_placement: line\n")
        try app.addTopic(AppHarness.topic("tg-line", order: 5, tags: ["personal", "work"]))
        try app.session("tg-line", topic: "tg-line")
        await tags("tg-line", "work, personal", "the chips are not on their own line under the title") { tags, header in
            tags.left - header.left < 20 && (14..<40).contains(header.top - tags.top)
        }
    }

    func testTitlePlacementPutsTheFirstTagAndPlusNInTheTitleLineAndALongTitleWrapsUnderThem() async throws {
        try await show(config: Self.tags + "sidebar:\n  tag_placement: title\n")
        var record = AppHarness.topic("tg-title", order: 5, pinned: true, tags: ["work", "personal"])
        record.title = "A Topic title long enough to wrap onto a second line in the Sidebar card"
        try app.addTopic(record)
        try app.session("tg-title", topic: "tg-title")
        await tags("tg-title", "work, personal",
                   "the first chip and +1 are not at the right end of the title line, right of the Pin, over a wrapped title") { tags, header in
            header.top - tags.top < 14 && tags.left > (header.left + header.right) / 2 && header.right - tags.right < 14
                && header.top - header.bottom > 60
        }
    }

    func testAClosedSettledCardShowsNoTagsAndTheOpenedOneShowsThemInTheTitleLine() async throws {
        try await show(config: Self.tags + "sidebar:\n  tag_placement: corner\n",
                 topics: [AppHarness.topic("tg-settled", tags: ["work"], settledAt: "2026-01-01T00:00:00Z")])
        await open("settled-topics")
        await until("the Settled card did not show") { $0.element("topic-tg-settled") != nil }
        XCTAssertNil(sidebar.element("tags-topic-tg-settled"), "a closed Settled card shows Tags")
        XCTAssertTrue(sidebar.press("topic-tg-settled"))
        await tags("tg-settled", "work", "the opened Settled card does not show its Tag Mark in its title line") { tags, header in
            header.top - tags.top < 14
        }
    }

    // MARK: Cards

    func testATopicNoteShowsOnItsOwnLineOnOpenAndClosedCardsAndNotInTheSummary() async throws {
        try await show()
        try app.addTopic(AppHarness.topic("card-note", order: 5, note: "Repro with seed 4411"))
        let window = try app.session("card-note", topic: "card-note")
        await until("the closed card does not have the Note") { $0.element("topic-card-note")?.value.contains("Note: Repro with seed 4411") == true }
        let closed = try XCTUnwrap(sidebar.element("topic-card-note"))
        XCTAssertTrue(closed.value.hasPrefix("collapsed"), closed.text)
        XCTAssertFalse(closed.help.isEmpty, "the closed card has no Summary: \(closed.text)")
        XCTAssertFalse(closed.help.contains("Repro with seed 4411"), "the Summary of the closed card shows the Note a second time: \(closed.help)")
        try await app.show(window)
        await until("the open card does not have the Note") {
            guard let card = $0.element("topic-card-note") else { return false }
            return card.value.hasPrefix("expanded") && card.value.contains("Note: Repro with seed 4411")
        }
        app.store.setTopicNote(of: "card-note", nil)
        await until("the card still has the Note") { $0.element("topic-card-note").map { !$0.value.contains("Note:") } == true }
    }

    func testAnOpenTopicCardListsItsWindowsInOneListWithTheFolderOnEachRowAndNoSessionHeadings() async throws {
        try await show()
        try app.addTopic(AppHarness.topic("card-folders", order: 5))
        let gs = try app.session("gs/card-folders", topic: "card-folders")
        let client = try app.session("client/card-folders", topic: "card-folders")
        try await app.show(gs)
        await open("topic-card-folders")
        await until("the open card does not list both Windows") {
            $0.element("topic-window-" + gs) != nil && $0.element("topic-window-" + client) != nil
        }
        XCTAssertTrue(sidebar.elements.allSatisfy { !$0.identifier.contains("topic-card-folders-session-") }, "the open card has Session headings")
        await until("the rows do not show their folders: \(label("topic-window-" + gs, images: false)) / \(label("topic-window-" + client, images: false))") { _ in
            self.label("topic-window-" + gs, images: false).contains("gs") && self.label("topic-window-" + client, images: false).contains("client")
        }
        let one = try XCTUnwrap(rect("topic-window-" + gs)), two = try XCTUnwrap(rect("topic-window-" + client))
        XCTAssertLessThan(abs(one.bottom - two.top), 12, "the Windows of the two folders are not one list: \(one) \(two)")

        // A Topic with one Session shows no folder: the label would say nothing.
        try app.addTopic(AppHarness.topic("card-one", order: 6))
        let only = try app.session("gs/card-one", topic: "card-one")
        try await app.show(only)
        await open("topic-card-one")
        await until("the open card does not list its Window") { $0.element("topic-window-" + only) != nil }
        XCTAssertFalse(label("topic-window-" + only, images: false).contains("gs"), label("topic-window-" + only, images: false))
    }

    func testPressingTheHeaderClosesTheCardOfTheActiveTopic() async throws {
        try await show()
        try app.addTopic(AppHarness.topic("card-close", order: 5))
        let window = try app.session("card-close", topic: "card-close")
        try await app.show(window)
        await open("topic-card-close")
        await until("the open card does not list its Window") { $0.element("topic-window-" + window) != nil }
        XCTAssertTrue(sidebar.press("topic-card-close"))
        await until("the active Topic's card did not close") { $0.element("topic-window-" + window) == nil }
        XCTAssertEqual(sidebar.element("topic-card-close")?.value, "collapsed")
        XCTAssertEqual(app.store.selectedWindowID, window, "a press on the header went to another Window")
    }

    func testHiddenAgentRowsKeepASummaryLineUntilShown() async throws {
        // With manual_read on, a visit keeps the shown Agent Unread, so its line keeps its mark.
        try await show(config: "notifications:\n  manual_read: true\n")
        try app.addTopic(AppHarness.topic("overflow", order: 5))
        let first = try app.session("overflow", topic: "overflow")
        let session = try XCTUnwrap(app.sessionOf(first))
        let pane = try XCTUnwrap(app.tmux.panes.first { $0.windowID == first }).id
        try app.tmux.start("sleep", in: pane)
        for (option, value) in [("@muxify_agent", "claude"), ("@muxify_agent_status", "done"), (Tmux.agentUnreadOption, "1")] {
            try app.tmux.setPaneOption(pane, option, value)
        }
        for _ in 0..<5 { _ = try app.tmux.run(["new-window", "-d", "-t", session]) }
        let ids = try app.tmux.run(["new-window", "-d", "-P", "-F", "#{window_id} #{pane_id}", "-t", session])
            .trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ").map(String.init)
        let (last, blocked) = (ids[0], ids[1])
        try app.tmux.start("sleep", in: blocked)
        try app.tmux.setPaneOption(blocked, "@muxify_agent", "claude")
        try app.tmux.setPaneOption(blocked, "@muxify_agent_status", "blocked")
        try await app.show(first)
        await open("topic-overflow")
        await until("the hidden Agents have no summary line") { $0.element("topic-overflow-more")?.text.contains("blocked") == true }
        XCTAssertNotNil(sidebar.element("topic-agent-mark-" + first), "the shown Agent line went")
        XCTAssertNil(sidebar.element("topic-agent-mark-" + last), "the hidden Agent has its own line")
        XCTAssertTrue(sidebar.press("topic-overflow-more"))
        await until("the full list did not show a line for each Agent") {
            $0.element("topic-agent-mark-" + first) != nil && $0.element("topic-agent-mark-" + last) != nil
        }
    }

    func testTheFooterLineBesideSettleHasTheTopicsMenu() async throws {
        try await show()
        try app.addTopic(AppHarness.topic("card-area", order: 5))
        let window = try app.session("card-area", topic: "card-area")
        try await app.show(window)
        await open("topic-card-area")
        let ids = ["card-topic-card-area", "settle-topic-card-area", "topic-window-" + window]
        await until("the open card misses one of \(ids)") { window in ids.allSatisfy { window.element($0) != nil } }
        let (card, settle, row) = (rect(ids[0])!, rect(ids[1])!, rect(ids[2])!)
        XCTAssertLessThanOrEqual(settle.top, row.bottom + 1, "Settle \(settle) is not on the footer line below the row \(row)")
        XCTAssertLessThanOrEqual(card.bottom, settle.bottom, "the card \(card) does not cover the footer line with Settle \(settle)")
        XCTAssertTrue(sidebar.perform("Pin", on: ids[0]), "the card has no Pin action")
        await app.until("Pin of the card's menu did not pin the Topic") { (try? self.app.record("card-area"))??.isPinned == true }
    }

    // MARK: The Settled group

    func testAGroupHeaderPressOpensTheGroupAndDoesNotGoToATopic() async throws {
        try await show(topics: [AppHarness.topic("one-open-settled", settledAt: "2031-01-01T10:00:00Z")])
        await until("the Sidebar shows no Settled group") { $0.element("settled-topics") != nil }
        if sidebar.element("settled-topics")?.value == "expanded" { XCTAssertTrue(sidebar.press("settled-topics")) }
        await until("the Settled group did not close") { $0.element("settled-topics")?.value == "collapsed" }
        let shown = app.terminalWindow
        XCTAssertTrue(sidebar.press("settled-topics"))
        await until("the Settled header did not open its group") { $0.element("settled-topics")?.value == "expanded" }
        XCTAssertEqual(app.terminalWindow, shown, "a header press went to a Topic")
        XCTAssertNil(app.palette.breadcrumb, "a header press opened a step")
    }

    func testATopicSettledNowShowsTodayAboveItsReopenChoice() async throws {
        let now = ISO8601DateFormatter().string(from: Date())
        try await show(topics: [AppHarness.topic("age-today", settledAt: now)])
        await open("settled-topics")
        await until("the Settled card did not show") { $0.element("topic-age-today") != nil }
        if sidebar.element("reopen-topic-age-today") == nil { XCTAssertTrue(sidebar.press("topic-age-today")) }
        await until("the Settled card shows no age and Reopen") { $0.element("settled-age-age-today") != nil && $0.element("reopen-topic-age-today") != nil }
        let age = try XCTUnwrap(sidebar.element("settled-age-age-today"))
        XCTAssertTrue(age.text.contains("Today"), "the age of a Topic Settled now: \(age.text)")
        XCTAssertGreaterThanOrEqual(rect(age.identifier)!.bottom, rect("reopen-topic-age-today")!.top,
                                    "the age \(age.frame) is not above Reopen")
    }

    func testTheSettledHeaderActionOpensForgetSettledOlderThan() async throws {
        let old = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-20 * 86400))
        try await show(topics: [AppHarness.topic("forget-header", settledAt: old)])
        await until("the Sidebar shows no Settled group") { $0.element("settled-topics") != nil }
        let forget = PaletteCommand.forgetSettledOlderThan.rawValue
        XCTAssertTrue(sidebar.perform(forget, on: "settled-topics"), "the Settled header has no \(forget) action")
        await app.until("the Settled header action did not open \(forget)") { self.app.palette.breadcrumb?.contains(forget) == true }
    }

    // MARK: The parts of a Window row

    private static let parts = "sidebar:\n  formats:\n    window:\n      title: 'Parts Window'\n"

    /// The harness with the Topic `parts` and its one Session, and the Sidebar in `mode` with the card open; returns
    /// the identifier of the Window's row.
    private func showParts(_ mode: SidebarMode, config: String = parts) async throws -> String {
        if app == nil {
            try await show(config: config, topics: [AppHarness.topic("parts", order: 5)])
            partsWindow = try app.session("parts", topic: "parts")
        }
        app.store.sidebarMode = mode
        let session = try XCTUnwrap(app.tmux.windows.first { $0.id == partsWindow }).sessionID
        if mode == .board { try await app.show(partsWindow) }
        await open(mode == .board ? "topic-parts" : "session-" + session)
        let row = (mode == .board ? "topic-window-" : "session-window-") + partsWindow
        await until("the Window row is missing in \(mode)") { $0.element(row) != nil }
        return row
    }

    private var partsWindow = ""

    /// The labels of the Window row and of the parts in it, as VoiceOver reads them.
    private func label(_ row: String, images: Bool = true) -> String {
        sidebar.elements.filter { $0.identifier == row && !$0.label.isEmpty && (images || $0.role != NSAccessibility.Role.image.rawValue) }
            .map(\.label).joined(separator: ", ")
    }

    func testNativeDefaultsKeepModeSpecificPaneBadges() async throws {
        for (mode, expected) in [(SidebarMode.board, "Parts Window, 1"), (.sessions, "Parts Window")] {
            let row = try await showParts(mode)
            // The label of the app icon comes from the Mac's icon file, so the check reads the text parts only.
            await until("native badges in \(mode) differ from \(expected): \(label(row, images: false))") { _ in self.label(row, images: false) == expected }
        }
    }

    func testMixedPartsFollowTheSidebarMode() async throws {
        let config = """
        sidebar:
          formats:
            window:
              title: 'Parts Window'
              left:
                board: '#{current_app_icon} 🚀'
                sessions: '✨ #{current_app_icon}'
              right:
                board: '#{symbol:globe} #{tab_count}'
                sessions: '#{symbol:rectangle.split.2x1} #{window_panes}'

        """
        for (mode, emoji, symbol, count) in [(SidebarMode.board, "🚀", "globe", "0"), (.sessions, "✨", "rectangle.split.2x1", "1")] {
            let row = try await showParts(mode, config: config)
            await until("mixed parts did not apply in \(mode): \(label(row))") { _ in
                let label = self.label(row)
                return label.contains(emoji) && label.contains(symbol) && label.hasSuffix(count)
            }
            XCTAssertTrue(label(row).contains("Parts Window"), label(row))
            XCTAssertEqual(label(row).components(separatedBy: symbol).count - 1, 1, label(row))
            if mode == .sessions {
                let images = sidebar.elements.filter { $0.identifier == row && $0.role == NSAccessibility.Role.image.rawValue }
                XCTAssertEqual(images.count, 2, "the app icon or the SF Symbol is missing: \(images.map(\.text))")
                XCTAssertEqual(images.filter { $0.label == symbol }.count, 1, images.map(\.text).description)
            }
        }
    }

    func testATerminalBellShowsAsABellSymbol() async throws {
        try await show()
        let first = try app.session("parts-bell")
        let session = try XCTUnwrap(app.tmux.windows.first { $0.id == first }).sessionID
        let ringing = try app.tmux.run(["new-window", "-d", "-P", "-F", "#{window_id}", "-t", session + ":"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try app.tmux.ring(ringing)
        app.store.sidebarMode = .sessions
        await until("no card for the Session with the bell") { $0.element("session-" + session) != nil }
        await open("session-" + session)
        // The row's parts are elements with the row's identifier.
        await until("the Window row shows no bell") {
            $0.elements.contains { $0.identifier == "session-window-" + ringing && $0.role == NSAccessibility.Role.image.rawValue && $0.label == "Bell" }
        }
    }

}
