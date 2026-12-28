import XCTest
@testable import MuxifyCore

final class WindowTabsTests: XCTestCase {
    private struct Case: Decodable {
        let name: String
        let tabs: [WindowTab]
        let edit: TabEdit
        let expected: [WindowTab]
        let instead: [String: UUID]?
        let closed: [ClosedTabs]?
        let expected_closed: [ClosedTabs]?
    }

    private struct Cases: Decodable { let cases: [Case] }

    func testOnlyAnAddressOfOneMachineHasANameOnItsMachine() {
        let names = ["http://localhost:5173/app": "localhost:5173", "https://APP.localhost/": "app.localhost", "http://127.0.0.1/": "127.0.0.1",
                     "http://0.0.0.0:80/": "0.0.0.0:80", "http://[::1]:3000/": "[::1]:3000", "file:///tmp/a%20page.html": "a page.html"]
        for (url, name) in names { XCTAssertEqual(TabURL.nameOnItsMachine(url), name) }
        for url in ["", "about:blank", "https://example.com/localhost", "http://localhost.test/", "http://home.tail.ts.net:5173/", "http://10.0.0.1/"] {
            XCTAssertNil(TabURL.nameOnItsMachine(url), url)
        }
    }

    func testTheSharedEditCases() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "tab-edit-cases.json", withExtension: nil, subdirectory: "Fixtures"))
        for item in try JSONDecoder().decode(Cases.self, from: Data(contentsOf: url)).cases {
            var tabs = WindowTabs(item.tabs, closed: item.closed ?? [])
            XCTAssertEqual(tabs.apply(item.edit), item.tabs != item.expected, item.name)
            XCTAssertEqual(tabs.tabs, item.expected, item.name)
            if let closed = item.expected_closed { XCTAssertEqual(tabs.closed, closed, item.name) }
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
                                                        "https://a.test https://b.test https://c.test", "7", ""]))
        let tabs = WindowTabs(window: "@1", options: options)
        XCTAssertFalse(options.hasIDs)
        XCTAssertEqual(tabs.revision, 7)
        XCTAssertEqual([tabs.tabs[0].id, tabs.tabs[2].id], [c, a])
        XCTAssertFalse([a, b, c].contains(tabs.tabs[1].id), "a new page never takes the id of a closed Tab")
        XCTAssertEqual(tabs, WindowTabs(window: "@1", options: options), "every client gives the new page the same id")
    }

    func testAWindowKeepsTheNewestClosesThatFit() {
        func close(_ number: Int, _ url: String, _ title: String = "") -> ClosedTabs {
            ClosedTabs(id: UUID(), tabs: [ClosedTab(tab: WindowTab(id: UUID(), url: url, title: title), index: number)])
        }
        let many = (0..<25).map { close($0, "https://\($0).test/") }
        XCTAssertEqual(many.limited, Array(many.suffix(20)))
        let page = "https://a.test/" + String(repeating: "x", count: 3000)
        let long = (0..<4).map { close($0, page) }
        XCTAssertEqual(long.limited, Array(long.suffix(2)), "the oldest go first")

        let tabs = (0..<30).map { ClosedTab(tab: WindowTab(id: UUID(), url: "https://a.test/\($0)", title: String(repeating: "'", count: 200)), index: $0) }
        let untitled = [ClosedTabs(id: UUID(), tabs: tabs)].limited
        XCTAssertEqual(untitled[0].tabs.map(\.tab.id), tabs.map(\.tab.id), "one long Close loses its titles before its Tabs")
        XCTAssertEqual(Set(untitled[0].tabs.map(\.tab.title)), [""])
        let huge = [ClosedTabs(id: UUID(), tabs: (0..<4).map { ClosedTab(tab: WindowTab(id: UUID(), url: page), index: $0) })].limited
        XCTAssertEqual(huge[0].tabs.map(\.index), [0, 1])
    }

    func testReopenSkipsACloseWhoseTabsAreOpen() {
        let open = WindowTab(id: UUID(), url: "https://a.test/"), gone = WindowTab(id: UUID(), url: "https://b.test/")
        let old = ClosedTabs(id: UUID(), tabs: [ClosedTab(tab: gone, index: 0)]), half = ClosedTabs(id: UUID(), tabs: [ClosedTab(tab: open, index: 0)])
        XCTAssertEqual(WindowTabs([open], closed: [old, half]).newestClosed, old)
        XCTAssertNil(WindowTabs([open], closed: [half]).newestClosed)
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
        let tabs = WindowTabs([WindowTab(id: UUID(), url: "https://a.test", title: "A"), WindowTab(id: UUID(), url: "https://b.test", title: "")],
                              closed: [ClosedTabs(id: UUID(), tabs: [ClosedTab(tab: WindowTab(id: UUID(), url: "https://c.test"), index: 1)])], revision: 3)
        let edited = StoredBrowser(tabs: tabs, view: BrowserView(activeTab: tabs.tabs[1].id))
        let untouched = StoredBrowser(tabURLs: ["https://a.test"], window: "@1")
        for browser in [edited, untouched] {
            let window = TmuxWindow.fixture(id: "@1", storedBrowser: browser)
            XCTAssertEqual(try JSONDecoder().decode(TmuxWindow.self, from: JSONEncoder().encode(window)).storedBrowser, browser)
        }
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(untouched), as: UTF8.self).contains("tab_ids"))
    }
}
