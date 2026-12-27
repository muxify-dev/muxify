import XCTest
@testable import MuxifyCore

final class WindowTabsTests: XCTestCase {
    private struct Case: Decodable {
        let name: String
        let tabs: [WindowTab]
        let edit: TabEdit
        let expected: [WindowTab]
        let instead: [String: UUID]?
    }

    private struct Cases: Decodable { let cases: [Case] }

    func testTheSharedEditCases() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "tab-edit-cases.json", withExtension: nil, subdirectory: "Fixtures"))
        for item in try JSONDecoder().decode(Cases.self, from: Data(contentsOf: url)).cases {
            var tabs = WindowTabs(item.tabs)
            XCTAssertEqual(tabs.apply(item.edit), item.tabs != item.expected, item.name)
            XCTAssertEqual(tabs.tabs, item.expected, item.name)
            let instead = Dictionary(uniqueKeysWithValues: (item.instead ?? [:]).map { (UUID(uuidString: $0.key)!, $0.value) })
            XCTAssertEqual(tabs.tabsInstead(of: item.edit), instead, item.name)
            // Each edit is safe twice.
            XCTAssertFalse(tabs.apply(item.edit), "\(item.name), again")
        }
    }

    func testEveryClientGivesTabsWithNoIDsTheSameOnesAndEqualPagesDifferentOnes() {
        let urls = ["https://a.test", "https://b.test", "https://a.test"]
        let tabs = WindowTabs(urls: urls, titles: [], window: "@1")
        XCTAssertEqual(tabs, WindowTabs(urls: urls, titles: [], window: "@1"))
        XCTAssertEqual(Set(tabs.tabs.map(\.id)).count, 3)
        XCTAssertTrue(Set(tabs.tabs.map(\.id)).isDisjoint(with: WindowTabs(urls: urls, titles: [], window: "@2").tabs.map(\.id)))
        XCTAssertEqual(WindowTabs(urls: Array(urls.dropLast()), titles: [], window: "@1").tabs, Array(tabs.tabs.dropLast()))
    }

    func testAListThatAnOlderMuxifyWroteKeepsTheIDOfEachPageThatIsStillThere() throws {
        let (a, b, c) = (UUID(), UUID(), UUID())
        let options = try XCTUnwrap(WindowTabs.Options(["https://c.test https://new.test https://a.test", "", "\(a) \(b) \(c)",
                                                        "https://a.test https://b.test https://c.test", "7"]))
        let tabs = WindowTabs(window: "@1", options: options)
        XCTAssertFalse(options.hasIDs)
        XCTAssertEqual(tabs.revision, 7)
        XCTAssertEqual([tabs.tabs[0].id, tabs.tabs[2].id], [c, a])
        XCTAssertFalse([a, b, c].contains(tabs.tabs[1].id), "a new page never takes the id of a closed Tab")
        XCTAssertEqual(tabs, WindowTabs(window: "@1", options: options), "every client gives the new page the same id")
    }

    func testAWindowTakesOnlyThePagesThatItCanHold() {
        for url in ["", "about:blank", "https://a.test/a b", "https://a.test/\n", "data:text/plain," + String(repeating: "x", count: 4096)] {
            XCTAssertFalse(WindowTab.canShare(url), String(url.prefix(40)))
        }
        XCTAssertTrue(WindowTab.canShare("https://a.test/?q=%20#x"))
    }

    func testTheActiveTabIsFoundByItsIDElseAtItsPosition() {
        let tabs = WindowTabs(urls: ["https://a.test", "https://b.test"], titles: [], window: "@1")
        func active(_ position: String, _ id: String) -> UUID? {
            BrowserView(tabs: tabs, activeTabOption: position, activeTabIDOption: id, shownOption: "", maximizeOption: "").activeTab
        }
        XCTAssertEqual(active("1", tabs.tabs[0].id.uuidString), tabs.tabs[0].id, "another client closed a Tab before it")
        XCTAssertEqual(active("1", ""), tabs.tabs[1].id)
        XCTAssertEqual(active("9", UUID().uuidString), tabs.tabs[1].id, "the nearest one")
    }

    /// A server names the ids only once an edit has changed the Tabs. Before that, each reader makes the same ones.
    func testAWindowsTabsKeepTheirIDsOnTheWire() throws {
        let tabs = WindowTabs([WindowTab(id: UUID(), url: "https://a.test", title: "A"), WindowTab(id: UUID(), url: "https://b.test", title: "")], revision: 3)
        let edited = StoredBrowser(tabs: tabs, view: BrowserView(activeTab: tabs.tabs[1].id))
        let untouched = StoredBrowser(tabURLs: ["https://a.test"], window: "@1")
        for browser in [edited, untouched] {
            let window = TmuxWindow.fixture(id: "@1", storedBrowser: browser)
            XCTAssertEqual(try JSONDecoder().decode(TmuxWindow.self, from: JSONEncoder().encode(window)).storedBrowser, browser)
        }
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(untouched), as: UTF8.self).contains("tab_ids"))
    }
}
