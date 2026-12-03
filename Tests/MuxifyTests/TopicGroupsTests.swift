import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

final class TopicGroupsTests: XCTestCase {
    private func window(_ id: String, session: String, topic: String?) -> TmuxWindow {
        .fixture(id: id, sessionID: session, sessionName: "app/" + (topic ?? "plain"), name: "editor", paneTitle: "editor",
                 path: "/work/app", topicID: topic, sessionPath: "/work/app")
    }

    private func settled(_ id: String, at: String) -> TopicRecord {
        var record = TopicRecord(id: id, title: id.capitalized)
        record.settledAt = at
        record.sessions = [.object(["id": .string("saved"), "name": .string("app/fix-links"), "base_name": .string("app/fix-links"), "directory": .string("/work/app"),
                                    "windows": .array([.object(["name": .string("server"), "directory": .string("/work/app/srv")]),
                                                       .object(["name": .string("shell")])])])]
        return record
    }

    private func model(_ records: [TopicRecord], windows: [TmuxWindow] = [], mode: SidebarMode = .board,
                       groups: TopicGroupsState = TopicGroupsState(), selection: TopicSelection = TopicSelection(), location: Location? = nil) -> BoardModel {
        BoardModel(records: records, windows: windows, config: Config(), selection: selection,
                        location: location ?? selection.windowLocation, mode: mode, groups: groups)
    }

    func testGroupsFollowTheOpenTopicsInTopicsModeOnlyAndHideWhenEmpty() {
        let open = TopicRecord(id: "open", title: "Open")
        let records = [open, settled("done", at: "2026-10-01T10:00:00Z")]
        let windows = [window("@1", session: "$1", topic: "open"), window("@2", session: "$2", topic: nil)]
        let topics = model(records, windows: windows)
        XCTAssertEqual(topics.rows.map(\.id), [.topic("open")])
        XCTAssertEqual(topics.groups.map(\.kind), [.settled])
        XCTAssertEqual(topics.groups.map(\.count), [1])
        XCTAssertEqual(topics.groups.map(\.isExpanded), [false], "the group is collapsed until the user opens it")
        XCTAssertEqual(model(records, windows: windows, mode: .sessions).groups.map(\.kind), [])
        XCTAssertEqual(model([open]).groups.map(\.kind), [])
    }

    func testTitlesNameOpenAndShownSettledTopics() {
        let untitled = TopicRecord(id: "blank")
        let records = [TopicRecord(id: "open", title: "Open"), untitled]
            + (1...16).map { settled("done-\($0)", at: "2026-10-\(String(format: "%02d", $0))T10:00:00Z") }
        let titles = model(records).titles
        XCTAssertEqual(titles["open"], "Open")
        XCTAssertEqual(titles["blank"], "Untitled 1", "an untitled Topic keeps the number its row shows")
        XCTAssertEqual(titles["done-16"], "Done-16")
        XCTAssertNil(titles["done-1"], "a Settled Topic beyond the shown page has no row and no title")
    }

    func testSettledRowsShowNewestFirstAndSettleDateAndRememberedSessions() {
        let records = [settled("older", at: "2026-10-01T10:00:00Z"), settled("newer", at: "2026-10-05T10:00:00Z")]
        var selection = TopicSelection()
        selection.setTopic(.topic("newer"), open: true)
        let group = model(records, selection: selection).groups.first { $0.kind == .settled }!
        XCTAssertEqual(group.topics.map(\.id), [.topic("newer"), .topic("older")])
        XCTAssertEqual(group.topics[0].kind, .settled(settledDate: date("2026-10-05T10:00:00Z")))
        XCTAssertEqual(group.topics[1].kind, .settled(settledDate: date("2026-10-01T10:00:00Z")))
        XCTAssertTrue(group.topics[0].isExpanded)
        XCTAssertNotEqual(group.topics[0].state, .dormant, "a Settled Topic is not Dormant, it is done")
        let session = group.topics[0].sessions[0]
        XCTAssertEqual(session.baseName, "app/fix-links")
        guard case .remembered(let windows) = session.contents else { return XCTFail("remembered Windows expected") }
        XCTAssertEqual(windows.map(\.name), ["server", "shell"])
        XCTAssertEqual(windows.map(\.directory), ["/work/app/srv", "/work/app"])
        XCTAssertTrue(session.windows.isEmpty, "remembered Windows are never live Windows")
    }

    func testSettledGroupShowsFifteenPerPageAndCollapsingResetsThePages() {
        let records = (0..<32).map { settled(String(format: "topic-%02d", $0), at: String(format: "2026-09-%02dT10:00:00Z", $0 % 30 + 1)) }
        var state = TopicGroupsState()
        state.toggle(.settled)
        let firstPage = model(records, groups: state).groups[0]
        XCTAssertEqual(firstPage.count, 32)
        XCTAssertEqual(firstPage.topics.count, 15)
        XCTAssertEqual(firstPage.hiddenCount, 17)
        XCTAssertEqual(firstPage.topics.first?.id, .topic("topic-29"), "the newest Settled Topic comes first")
        state.showMoreSettled()
        let secondPage = model(records, groups: state).groups[0]
        XCTAssertEqual(secondPage.topics.count, 30)
        XCTAssertEqual(secondPage.hiddenCount, 2)
        state.showMoreSettled()
        XCTAssertEqual(model(records, groups: state).groups[0].hiddenCount, 0)
        state.toggle(.settled)
        state.toggle(.settled)
        XCTAssertEqual(model(records, groups: state).groups[0].topics.count, 15, "collapsing Settled forgets the extra pages")
        XCTAssertTrue(model(records, groups: state).groups[0].isExpanded)
    }

    /// A press on a Settled card goes to the Topic, as on any card: its page shows the Reopen choice, and nothing is
    /// Reopened until the user picks one.
    @MainActor
    func testGoingToAClosedSettledCardShowsItsReopenChoiceInItsGroupAndReopensNothing() {
        let link = FakeEnvironmentLink()
        link.initial = [.topics(TopicContents(records: [settled("done", at: "2026-10-01T10:00:00Z")]))]
        let store = store(on: link)
        store.goToTopic(.topic("done"))
        XCTAssertEqual(store.location, .emptyTopic(.topic("done")), "the Settled card did not show its page")
        XCTAssertEqual(store.board.emptyTopic?.id, .topic("done"), "the page is not the Reopen choice of the Settled Topic")
        XCTAssertEqual(store.board.activeTopicGroup, .settled, "the Settled Topic left its group")
        XCTAssertFalse(store.changingTopic, "going to a Settled Topic started a request")
        waitForTheMainQueue()
        XCTAssertEqual(link.requests, [], "going to a Settled Topic Reopened it")
    }

    /// A press on a Dormant card goes to the Topic and Reopens it at once: the user gets its Session back, and no
    /// Reopen choice waits for a pick, as it does for a Settled card.
    @MainActor
    func testGoingToADormantCardReopensItAtOnceWithNoReopenChoice() async {
        var dormant = settled("dormant", at: "2026-10-01T10:00:00Z")
        dormant.settledAt = nil
        let link = FakeEnvironmentLink()
        link.initial = [.topics(TopicContents(records: [dormant]))]
        let store = store(on: link)
        store.goToTopic(.topic("dormant"))
        await eventually("going to the Dormant Topic sent no request") { link.requests.count == 1 && !store.changingTopic }
        XCTAssertEqual(link.requests, [EnvironmentRequest(.reopen, target: .topic(.id("dormant")))],
                       "going to the Dormant Topic did not Reopen it")
        XCTAssertNotEqual(store.location, .emptyTopic(.topic("dormant")), "going to the Dormant Topic showed its Reopen choice")
    }

    func testTheOpenGroupFollowsTheActiveTopicOnlyWhenItsPlaceChanges() {
        let older = (0..<20).map { settled(String(format: "old-%02d", $0), at: "2026-09-01T10:00:00Z") }
        let records = [TopicRecord(id: "open", title: "Open"), settled("done", at: "2026-10-01T10:00:00Z")] + older
        let windows = [window("@1", session: "$1", topic: "open"), window("@3", session: "$3", topic: nil)]
        var state = TopicGroupsState()
        func follow(window: String? = nil, empty: String? = nil, records: [TopicRecord] = records) {
            var selection = TopicSelection()
            selection.windowID = window
            state.follow(model(records, windows: windows, groups: state, selection: selection, location: empty.map { .emptyTopic(.topic($0)) }))
        }

        follow(empty: "old-00")
        XCTAssertEqual(state.open, .settled, "going to a Settled Topic opens the Settled group")
        XCTAssertEqual(state.settledPages, 2, "the Settled group shows the page that lists the Active Topic")
        state.toggle(.settled)
        XCTAssertEqual(state.settledPages, 1)
        follow(empty: "old-00")
        XCTAssertNil(state.open, "a header click stays while the Active Topic stays in its group")

        state.toggle(.settled)
        follow(window: "@1")
        XCTAssertNil(state.open, "going to a Topic on the Board closes the open group")
        state.toggle(.settled)
        follow(window: "@3")
        XCTAssertNil(state.open, "going to No Topic closes the open group")

        follow(empty: "done")
        XCTAssertEqual(state.open, .settled)
        var reopened = records
        reopened[1].settledAt = nil
        follow(empty: "done", records: reopened)
        XCTAssertNil(state.open, "a Reopen of the Active Topic closes the group")
    }

    private func date(_ stored: String) -> Date {
        ISO8601DateFormatter().date(from: stored)!
    }
}
