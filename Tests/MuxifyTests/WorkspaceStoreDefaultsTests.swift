import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// A store keeps its view state in the UserDefaults it is given, so tests running at the same time never share it.
@MainActor
final class WorkspaceStoreDefaultsTests: XCTestCase {
    func testAStoreOnItsOwnSuiteKeepsItsSidebarModeAndOpenSessionCardsThereAndLeavesStandardAlone() {
        let standard = UserDefaults.standard
        let modeBefore = standard.object(forKey: "sidebarWorkView") as? String
        let cardsBefore = standard.object(forKey: "expandedSessions") as? [String]
        let defaults = isolatedDefaults()
        let visits = isolatedVisits()
        let config = ConfigStore(path: "/nonexistent/muxify-store-defaults.yaml")

        let store = WorkspaceStore(configStore: config, defaults: defaults, visitStore: visits, links: .app())
        let mode: SidebarMode = modeBefore == SidebarMode.sessions.rawValue ? .board : .sessions
        store.sidebarMode = mode
        store.openSessionCards = ["muxify-test-card"]

        XCTAssertEqual(defaults.string(forKey: "sidebarWorkView"), mode.rawValue)
        XCTAssertEqual(defaults.stringArray(forKey: "expandedSessions"), ["muxify-test-card"])
        let reopened = WorkspaceStore(configStore: config, defaults: defaults, visitStore: visits, links: .app())
        XCTAssertEqual(reopened.sidebarMode, mode, "a store built on the same suite reads the mode back")
        XCTAssertEqual(reopened.openSessionCards, ["muxify-test-card"])

        XCTAssertEqual(standard.object(forKey: "sidebarWorkView") as? String, modeBefore)
        XCTAssertEqual(standard.object(forKey: "expandedSessions") as? [String], cardsBefore)
    }

    func testAStoreReadsThisMacsVisitsFromTheStateDatabaseAndTakesTheHostCLIsWhenAPaletteOpens() throws {
        let defaults = isolatedDefaults()
        let visits = isolatedVisits()
        let app = VisitKey.directory("/work/app"), old = VisitKey.session(name: "old"), phone = VisitKey.directory("/work/phone")
        try visits.add([app: Date(timeIntervalSince1970: 10)])
        try visits.add([.directory("/work/box"): Date(timeIntervalSince1970: 20)], environment: "box")
        defaults.set(["session:old": 5.0], forKey: LegacyVisits.defaultsKey)
        let store = WorkspaceStore(configStore: ConfigStore(path: "/nonexistent/muxify-store-visits.yaml"), defaults: defaults, visitStore: visits, links: .app())
        XCTAssertEqual(store.visits.times, [app: Date(timeIntervalSince1970: 10), old: Date(timeIntervalSince1970: 5)],
                       "this Mac's visits and the ones UserDefaults had, without a Remote Environment's")
        XCTAssertNil(defaults.object(forKey: LegacyVisits.defaultsKey))

        try visits.add([phone: Date(timeIntervalSince1970: 30)])
        XCTAssertNil(store.visits.last(phone))
        store.reloadVisits()
        XCTAssertEqual(store.visits.last(phone), Date(timeIntervalSince1970: 30), "a visit that the Host CLI saved for the phone")
        XCTAssertEqual(store.visits.last(app), Date(timeIntervalSince1970: 10))
    }

    func testGoToRanksTheTopicVisitedLastFirstAlsoInAStoreMadeAgainOnTheSameStateDatabase() throws {
        let visits = isolatedVisits()
        // What the store writes when the user goes to a Window of sw-first, then of sw-second.
        try visits.add([.topic(.topic("sw-first")): Date(timeIntervalSince1970: 100)])
        try visits.add([.topic(.topic("sw-second")): Date(timeIntervalSince1970: 200)])
        let records = ["sw-first", "sw-second"].map { TopicRecord(id: $0, title: $0) }
        let windows = [TmuxWindow.fixture(id: "@1", sessionID: "$1", sessionName: "beta/sw-first", topicID: "sw-first"),
                       TmuxWindow.fixture(id: "@2", sessionID: "$2", sessionName: "beta/sw-second", topicID: "sw-second")]
        for restart in [false, true] {
            let link = FakeEnvironmentLink()
            link.initial = [.topics(TopicContents(records: records)),
                            .snapshot(TmuxSnapshot(windows: windows, clients: [], panes: [], serverRunning: true, serverID: "test"))]
            let store = store(on: link, visits: visits)
            store.palette.toggle(store.config.goToPalette)
            XCTAssertEqual(store.palette.results.rows.map(\.id).filter { $0.hasPrefix("topic-") }, ["topic-sw-second", "topic-sw-first"],
                           restart ? "the store made again lost the visit order" : "the Topic visited last is not first")
        }
    }
}
