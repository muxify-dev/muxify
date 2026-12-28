import AppKit
import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// The Tabs of a Window that several clients show (ADR 0148), in the Browser and in the App Window.
@MainActor
final class SharedTabsTests: XCTestCase {
    private func tab(_ url: String, _ title: String = "") -> WindowTab { WindowTab(id: UUID(), url: url, title: title) }

    private func browser(_ tabs: [WindowTab], window: String = "@1", active: Int = 0, shown: PanelLayout.Shown = .both) -> Browser {
        let browser = Browser(windowID: window, stored: StoredBrowser(tabs: WindowTabs(tabs), view: BrowserView(
            activeTab: tabs.isEmpty ? nil : tabs[active].id, layout: PanelLayout(shown: shown))))
        addTeardownBlock { @MainActor in browser.tearDown() }
        return browser
    }

    // MARK: - The Browser

    func testATabThatAnotherClientClosedClosesAndItsNeighbourBecomesActive() {
        let tabs = [tab("https://a.test/"), tab("https://b.test/"), tab("https://c.test/")]
        let browser = browser(tabs, active: 1)
        browser.onChange = { _ in XCTFail("another client's change was written back") }
        browser.onEdit = { _, edit in XCTFail("another client's change was sent back: \(edit)") }
        Browser.follow([(browser, WindowTabs([tabs[0], tabs[2]]))])
        XCTAssertEqual(browser.tabs.map(\.id), [tabs[0].id, tabs[2].id])
        XCTAssertEqual(browser.activeTabID, tabs[2].id)
        XCTAssertFalse(browser.canReopenClosedTab)
        Browser.follow([(browser, WindowTabs())])
        XCTAssertNil(browser.activeTab)
        XCTAssertFalse(browser.layout.shows(.browser))
    }

    func testATabThatAnotherClientOpenedComesWithNoFocusAndShowsNoBrowser() {
        let first = tab("https://a.test/"), new = tab("https://new.test/", "New")
        let browser = browser([first], shown: .terminal)
        Browser.follow([(browser, WindowTabs([new, first]))])
        XCTAssertEqual(browser.tabs.map(\.displayTitle), ["New", "a.test"])
        XCTAssertEqual(browser.activeTabID, first.id)
        XCTAssertFalse(browser.layout.shows(.browser))
        XCTAssertNil(browser.focusRequest)
    }

    func testAnEmptyTabStaysOnThisMacBesideItsNeighbour() throws {
        let tabs = [tab("https://a.test/"), tab("https://b.test/")]
        let browser = browser(tabs)
        browser.onEdit = { _, edit in XCTFail("an empty Tab was shared: \(edit)") }
        browser.newTab()
        let empty = try XCTUnwrap(browser.activeTab), new = tab("https://new.test/")
        XCTAssertEqual(browser.view.activeTab, tabs[1].id, "other clients cannot find the empty Tab")
        Browser.follow([(browser, WindowTabs([tabs[1], new]))])
        XCTAssertEqual(browser.tabs.map(\.id), [tabs[1].id, empty.id, new.id])
        XCTAssertTrue(browser.activeTab === empty)
    }

    func testAPageThatShowsHereStaysWhenAnotherClientLoadsAnotherOneIntoItsTab() async throws {
        let shown = tab("about:blank#shown"), hidden = tab("https://hidden.test/")
        let browser = browser([shown, hidden])
        _ = browser.tabs[0].webView
        Browser.follow([(browser, WindowTabs([WindowTab(id: shown.id, url: "https://new.test/", title: "New"),
                                   WindowTab(id: hidden.id, url: "https://other.test/", title: "Other")]))])
        XCTAssertEqual(browser.tabs.map(\.urlString), ["about:blank#shown", "https://other.test/"])
        XCTAssertEqual(browser.tabs[1].displayTitle, "Other")
    }

    func testATabWhosePageDidNotLoadTakesTheNewAddress() async throws {
        let dead = tab("http://127.0.0.1:9/")
        let browser = browser([dead])
        _ = browser.tabs[0].webView
        await eventually("the page of a closed port did not fail") { browser.tabs[0].didNotLoad }
        Browser.follow([(browser, WindowTabs([WindowTab(id: dead.id, url: "about:blank#alive", title: "")]))])
        XCTAssertEqual(browser.tabs[0].urlString, "about:blank#alive")
        XCTAssertFalse(browser.tabs[0].didNotLoad)
    }

    func testATabThatAnotherClientMovedKeepsItsPageInTheOtherBrowser() throws {
        let tabs = [tab("about:blank#a"), tab("https://b.test/")]
        let source = browser([tabs[0]]), destination = browser([tabs[1]], window: "@2")
        let moved = source.tabs[0], page = moved.webView
        Browser.follow([(source, WindowTabs()), (destination, WindowTabs([tabs[1], tabs[0]]))])
        XCTAssertTrue(source.tabs.isEmpty)
        XCTAssertTrue(destination.tabs[1] === moved)
        XCTAssertTrue(destination.tabs[1].webView === page)
        XCTAssertEqual(destination.activeTabID, tabs[1].id)
    }

    func testEachChangeOfTheUserIsOneEditThatNamesItsTab() throws {
        let tabs = [tab("https://a.test/"), tab("https://b.test/")]
        let browser = browser(tabs), other = self.browser([], window: "@2")
        var shared = WindowTabs(tabs), edits: [TabEdit] = []
        browser.onEdit = { browser, edit in
            edits.append(edit)
            shared.apply(edit)
            Browser.follow([(browser, shared)])
        }
        let new = browser.open(URL(string: "https://new.test/")!)
        XCTAssertEqual(edits.popLast(), .open([WindowTab(id: new.id, url: "https://new.test/")], at: nil, again: true))
        browser.select(browser.tabs[0])
        browser.jumpTo(browser.tabs[1])
        browser.toggle(.browser)
        XCTAssertEqual(edits, [], "what the Window shows is not on the list")
        browser.tabs[0].load(URL(string: "https://a.test/2")!)
        XCTAssertEqual(edits.popLast(), .navigate(tabs[0].id, url: "https://a.test/2", title: ""))
        browser.close(browser.tabs[0])
        guard case .close([tabs[0].id], let entry)? = edits.popLast() else { return XCTFail("no close") }
        browser.reopenClosedTab()
        let reopened = try XCTUnwrap(browser.activeTab)
        XCTAssertEqual(edits.popLast(), .reopen(entry))
        XCTAssertEqual(browser.tabs.map(\.id), [tabs[0].id, tabs[1].id, new.id])
        browser.moveTab(reopened, to: other)
        XCTAssertEqual(edits.popLast(), .move([reopened.id], toWindow: WindowID(rawValue: "@2")!))
        browser.tabs[0].load(URL(string: "https://a.test/" + String(repeating: "x", count: WindowTab.urlLimit))!)
        XCTAssertEqual(edits, [], "no Window can hold the address")
    }

    func testTheNewestCloseComesBackFromWhicheverClientItCame() throws {
        let tabs = [tab("https://a.test/"), tab("https://b.test/"), tab("https://c.test/"), tab("https://d.test/")]
        let browser = browser(tabs, active: 1)
        var shared = WindowTabs(tabs), edits: [TabEdit] = []
        browser.onEdit = { browser, edit in
            edits.append(edit)
            shared.apply(edit)
            Browser.follow([(browser, shared)])
        }
        browser.closeActiveTab()
        shared.apply(.close([tabs[0].id, tabs[3].id], entry: UUID()))
        Browser.follow([(browser, shared)])
        XCTAssertEqual(browser.tabs.map(\.id), [tabs[2].id])
        edits = []
        browser.reopenClosedTab()
        XCTAssertEqual(browser.tabs.map(\.id), [tabs[0].id, tabs[2].id, tabs[3].id], "one Close comes back whole")
        XCTAssertEqual(browser.activeTabID, tabs[0].id)
        XCTAssertEqual(browser.focusRequest, .page)
        browser.reopenClosedTab()
        XCTAssertEqual(browser.tabs.map(\.id), [tabs[0].id, tabs[1].id, tabs[2].id, tabs[3].id])
        XCTAssertEqual(edits.count, 2)
        XCTAssertFalse(browser.canReopenClosedTab)
    }

    func testACloseThatAnotherClientReopenedIsNoLongerReopenableHere() {
        let tabs = [tab("https://a.test/"), tab("https://b.test/")], entry = UUID()
        let browser = browser(tabs)
        var shared = WindowTabs(tabs)
        shared.apply(.close([tabs[0].id], entry: entry))
        Browser.follow([(browser, shared)])
        XCTAssertTrue(browser.canReopenClosedTab)
        shared.apply(.reopen(entry))
        Browser.follow([(browser, shared)])
        XCTAssertFalse(browser.canReopenClosedTab)
        XCTAssertEqual(browser.tabs.map(\.id), tabs.map(\.id))
    }

    func testAnAddressThatNoWindowCanHoldComesBackHereOnly() {
        let browser = browser([tab("https://a.test/")])
        browser.onEdit = { _, edit in XCTFail("sent \(edit)") }
        let long = "https://a.test/" + String(repeating: "x", count: WindowTab.urlLimit)
        browser.close(browser.open(URL(string: long)!))
        browser.reopenClosedTab()
        XCTAssertEqual(browser.tabs.map(\.urlString), ["https://a.test/", long])
    }

    func testATabOfAnOlderHostBecomesTheSharedTabOfItsPage() {
        let browser = browser([])
        let opened = browser.open(URL(string: "https://a.test/")!)
        let shared = tab("https://a.test/")
        Browser.follow([(browser, WindowTabs([shared]))])
        XCTAssertEqual(browser.tabs.count, 1)
        XCTAssertTrue(browser.activeTab === opened)
        XCTAssertEqual(browser.activeTabID, shared.id)
    }

    // MARK: - The App Window

    private func app(_ tabs: [WindowTab]) async throws -> (app: AppHarness, window: String, browser: Browser) {
        let app = try AppHarness(self)
        let window = try app.session("work")
        try app.tmux.edit(window, .open(tabs, at: nil))
        try await app.show(window)
        let browser = app.store.browser(for: window)
        addTeardownBlock { @MainActor in browser.tearDown() }
        return (app, window, browser)
    }

    private func stored(_ app: AppHarness, _ window: String) -> [String] {
        app.tmux.windows.first { $0.id == window }?.storedBrowser.tabs.urls ?? []
    }

    func testTwoClientsKeepEachOthersChanges() async throws {
        let tabs = [tab("https://a.test/"), tab("https://b.test/"), tab("https://c.test/")]
        let (app, window, browser) = try await app(tabs)
        XCTAssertEqual(browser.tabs.map(\.id), tabs.map(\.id))
        try app.tmux.edit(window, .close([tabs[0].id], entry: UUID()))
        await app.until("the Tab that the other client closed stayed") { browser.tabs.map(\.id) == [tabs[1].id, tabs[2].id] }
        browser.select(browser.tabs[1])
        browser.open(URL(string: "https://new.test/")!)
        await app.until("the new Tab was not stored") { self.stored(app, window) == ["https://b.test/", "https://c.test/", "https://new.test/"] }
        browser.close(browser.tabs[0])
        await app.until("the close was not stored") { self.stored(app, window) == ["https://c.test/", "https://new.test/"] }
        XCTAssertFalse(app.link.commands.contains { if case .setBrowser = $0 { true } else { false } }, "the App Window wrote its whole list")
    }

    func testAnAppWindowThatStartsLaterReopensWhatAnotherClientClosed() async throws {
        let tabs = [tab("https://a.test/"), tab("https://b.test/")]
        let app = try AppHarness(self), window = try app.session("work")
        try app.tmux.edit(window, .open(tabs, at: nil))
        try app.tmux.edit(window, .close([tabs[0].id], entry: UUID()))
        try await app.show(window)
        let browser = app.store.browser(for: window)
        addTeardownBlock { @MainActor in browser.tearDown() }
        browser.reopenClosedTab()
        await app.until("the Tab was not stored again") { self.stored(app, window) == tabs.map(\.url) }
        XCTAssertEqual(browser.tabs.map(\.id), tabs.map(\.id))
        XCTAssertFalse(browser.canReopenClosedTab)
    }

    func testARefusedTabStaysOnThisMacWithTheReason() async throws {
        let first = tab("https://a.test/")
        let (app, window, browser) = try await app([first])
        app.link.editAnswer = { _ in .refused("The list is full.") }
        let opened = browser.open(URL(string: "https://new.test/")!)
        await app.until("no reason showed") { app.store.pills.shown?.value == "The list is full." }
        XCTAssertEqual(browser.tabs.map(\.id), [first.id, opened.id])
        XCTAssertEqual(stored(app, window), ["https://a.test/"])
        app.link.editAnswer = nil
        browser.close(opened)
        XCTAssertEqual(browser.tabs.map(\.id), [first.id])
    }

    func testEditsWaitForTheServerAndSaySoThenGo() async throws {
        let tabs = [tab("https://a.test/"), tab("https://b.test/")]
        let (app, window, browser) = try await app(tabs)
        app.link.editAnswer = { _ in .undelivered }
        browser.close(browser.tabs[0])
        XCTAssertEqual(app.store.waitingTabEdits, 0, "a short wait says nothing")
        app.clock.advance(by: .seconds(1))
        XCTAssertEqual(app.store.waitingTabEdits, 1)
        try app.tmux.edit(window, .open([tab("https://new.test/")], at: nil))
        await app.until("the other client's Tab did not come") { browser.tabs.count == 2 }
        XCTAssertFalse(browser.tabs.contains { $0.id == tabs[0].id }, "a read brought the closed Tab back")
        app.link.editAnswer = nil
        app.clock.advance(by: .seconds(1))
        await app.until("the close did not go") { self.stored(app, window) == ["https://b.test/", "https://new.test/"] }
        await app.until("the line stayed") { app.store.waitingTabEdits == 0 }
        XCTAssertEqual(Set(app.link.editBatches.map(\.id)).count, 1, "a second send is the same request")
    }

    func testAHostThatTakesNoEditsGetsTheWholeList() async throws {
        let first = tab("https://a.test/")
        let (app, window, browser) = try await app([first])
        app.link.tabWrites = .wholeList
        browser.open(URL(string: "https://new.test/")!)
        app.clock.advance(by: .milliseconds(300))
        await app.until("the whole list was not written") { self.stored(app, window) == ["https://a.test/", "https://new.test/"] }
        XCTAssertEqual(app.link.editBatches, [])
    }

    func testQuitFlushesTheEditsThatWait() async throws {
        let first = tab("https://a.test/")
        let (app, _, browser) = try await app([first])
        app.link.editAnswer = { _ in .undelivered }
        browser.close(browser.tabs[0])
        app.store.shutdown {}
        await eventually("the link was not retired") { app.link.isRetired }
        XCTAssertEqual(app.link.flushedEdits.flatMap(\.edits).count, 1)
    }

    func testAnEditOutlivesItsLinkButNotItsServer() async throws {
        let sync = TabSync(scheduler: VirtualScheduler()), first = tab("https://a.test/"), window = WindowID(rawValue: "@1")!
        func snapshot(server: String) -> TmuxSnapshot {
            TmuxSnapshot(windows: [.fixture(id: "@1", sessionID: "$1", sessionName: "work", storedBrowser: StoredBrowser(tabs: WindowTabs([first])))],
                         clients: [], panes: [], serverRunning: true, serverID: server)
        }
        let old = FakeEnvironmentLink(), next = FakeEnvironmentLink()
        try [old, next].forEach { try $0.connect() }
        sync.read(snapshot(server: "1"), through: old)
        sync.add(.close([first.id], entry: UUID()), to: window)
        sync.stop()
        XCTAssertEqual(sync.tabs(in: "@1")?.tabs, [])
        next.editAnswer = { _ in .edited(EditedTabs(windows: ["@1": WindowTabs(revision: 1)])) }
        sync.read(snapshot(server: "1"), through: next)
        await sync.settle()
        XCTAssertEqual(next.editBatches.count, 1)
        XCTAssertEqual(sync.tabs(in: "@1")?.tabs, [], "the read from before the close brought the Tab back")

        next.editAnswer = { _ in .undelivered }
        sync.add(.open([tab("https://new.test/")], at: nil), to: window)
        sync.read(snapshot(server: "2"), through: next)
        XCTAssertEqual(sync.replica.pending, [], "an edit went to another server's Window")
        XCTAssertEqual(sync.tabs(in: "@1")?.tabs, [first])
    }
}
