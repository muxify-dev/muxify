import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// The writer on a real tmux server of its own.
final class WindowTabEditorTests: XCTestCase {
    private var directory: URL!
    private var tmux: TmuxServer!
    private var window: WindowID!

    override func setUpWithError() throws {
        _ = try requireTmux()
        // A short path: a socket path must fit in 104 bytes.
        directory = URL(fileURLWithPath: "/tmp/mxt-" + UUID().uuidString.prefix(8), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        tmux = TmuxServer(socketPath: directory.appendingPathComponent("tabs").path, configPath: "/dev/null")
        window = WindowID(rawValue: try output(["new-session", "-d", "-P", "-F", "#{window_id}", "-s", "work", "-c", directory.path]))
    }

    override func tearDownWithError() throws {
        let path = directory.appendingPathComponent("tabs").path
        if (try? output(["display-message", "-p", "#{socket_path}"])) == path { _ = try? tmux.run(["kill-server"]) }
        try? FileManager.default.removeItem(at: directory)
    }

    private func output(_ arguments: [String]) throws -> String { try tmux.run(arguments).trimmingCharacters(in: .newlines) }
    private func stored(_ window: WindowID? = nil) throws -> WindowTabs {
        try XCTUnwrap(try tmux.snapshot().windows.first { $0.id == (window ?? self.window).rawValue }).storedBrowser.tabs
    }
    @discardableResult
    private func apply(_ edits: TabEdit...) throws -> EditedTabs { try WindowTabEditor(server: tmux).apply(edits, to: window) }
    private func tab(_ url: String, _ title: String = "") -> WindowTab { WindowTab(id: UUID(), url: url, title: title) }

    func testTwentyClosesAtTheSameMomentAllStayClosed() throws {
        let tabs = (0..<24).map { tab("https://\($0).test/", "Page \($0)") }
        try apply(.open(tabs, at: nil))
        let failures = Failures()
        DispatchQueue.concurrentPerform(iterations: 20) { index in
            do { _ = try WindowTabEditor(server: tmux).apply([.close([tabs[index].id], entry: UUID())], to: window) } catch { failures.add(error) }
        }
        XCTAssertEqual(failures.all, [])
        let left = try stored()
        XCTAssertEqual(left.tabs, Array(tabs.suffix(4)))
        XCTAssertGreaterThanOrEqual(left.revision, 41, "one for the open and two for each close")
        XCTAssertEqual(Set(left.closed.flatMap { $0.tabs.map(\.tab) }), Set(tabs.prefix(20)), "each one can come back")
    }

    func testAnEditAnswersWhatTheWindowThenHoldsWhateverIsInThePagesAndTitles() throws {
        let tabs = [tab("https://a.test/?a='b'&c=%20;", "It's \"quoted\"; #{x} $HOME \\ `id` ~"), tab("https://b.test/#[x],{y};", "é 👩‍💻\n"),
                    tab("https://c.test/~x;", "-w")]
        let opened = try apply(.open(tabs, at: nil))
        XCTAssertEqual(opened.windows, [window.rawValue: try stored()])
        XCTAssertEqual(try stored().tabs, tabs)
        let entry = UUID()
        XCTAssertEqual(try apply(.close(tabs.map(\.id), entry: entry)).windows[window.rawValue], try stored())
        XCTAssertEqual(try stored().closed, [ClosedTabs(id: entry, tabs: tabs.enumerated().map { ClosedTab(tab: $1, index: $0) })])
        try apply(.reopen(entry))
        XCTAssertEqual(try stored().tabs, tabs)
        XCTAssertEqual(try output(["show-options", "-wqv", "-t", window.rawValue, Tmux.closedTabsOption]), "")
        let closed = try apply(.close([tabs[1].id], entry: UUID()), .navigate(tabs[0].id, url: "https://new.test/;", title: "New;"))
        XCTAssertEqual(try stored(), closed.windows[window.rawValue])
        XCTAssertEqual(try stored().tabs, [WindowTab(id: tabs[0].id, url: "https://new.test/;", title: "New;"), tabs[2]])
        try apply(.close(tabs.map(\.id), entry: UUID()))
        XCTAssertEqual(try stored().tabs, [])
        XCTAssertEqual(try output(["show-options", "-wqv", "-t", window.rawValue, Tmux.tabsOption]), "")
    }

    /// A client that stops between the two writes of a Close or a Reopen loses no Tab, and the same edit then does the rest.
    func testACloseOrAReopenThatStopsHalfwayLosesNoTab() throws {
        struct Stopped: Error {}
        let tabs = [tab("https://a.test/"), tab("https://b.test/")], entry = UUID()
        try apply(.open(tabs, at: nil))
        func stop(after edit: TabEdit) {
            var writes = 0
            let editor = WindowTabEditor { [tmux] arguments in
                if arguments.first == "if-shell" {
                    writes += 1
                    if writes == 2 { throw Stopped() }
                }
                return try tmux!.run(arguments)
            }
            XCTAssertThrowsError(try editor.apply([edit], to: window)) { XCTAssertTrue($0 is Stopped, "\($0)") }
        }
        let close = TabEdit.close([tabs[0].id], entry: entry)
        stop(after: close)
        XCTAssertEqual(try stored().tabs, tabs)
        XCTAssertNil(try stored().newestClosed, "Reopen offers a Tab that is open")
        try apply(close)
        XCTAssertEqual(try stored().tabs, [tabs[1]])
        XCTAssertEqual(try stored().closed.map(\.id), [entry])
        stop(after: .reopen(entry))
        XCTAssertEqual(try stored().tabs, tabs)
        XCTAssertNil(try stored().newestClosed)
        try apply(.reopen(entry))
        XCTAssertEqual(try stored().tabs, tabs)
        XCTAssertEqual(try stored().closed, [])
    }

    func testAnEditThatChangesNothingWritesNothing() throws {
        try tmux.run(StoredBrowser(tabURLs: ["https://a.test"]).setOptionArgs(windowID: window.rawValue))
        let before = try stored()
        XCTAssertEqual(try apply(.close([UUID()], entry: UUID())).windows[window.rawValue], before)
        XCTAssertEqual(try stored(), before)
        XCTAssertEqual(before.revision, 0)
    }

    func testTheTabsOfAWindowWithNoIDsTakeAnEditByTheIDThatEveryClientGivesThem() throws {
        try tmux.run(StoredBrowser(tabURLs: ["https://a.test/x,y}#z;", "https://b.test"], titles: ["A", "B"]).setOptionArgs(windowID: window.rawValue))
        let tabs = try stored().tabs
        try apply(.close([tabs[1].id], entry: UUID()))
        XCTAssertEqual(try stored().tabs, [tabs[0]])
        XCTAssertGreaterThan(try stored().revision, 0)
        XCTAssertEqual(try output(["show-options", "-wqv", "-t", window.rawValue, Tmux.tabsSeenOption]), "")
    }

    func testAWriteOfAnOlderMuxifyKeepsTheIDsAndTheNextEditStoresThem() throws {
        let tabs = [tab("https://a.test", "A"), tab("https://b.test", "B")]
        try apply(.open(tabs, at: nil))
        try tmux.run(StoredBrowser(tabURLs: ["https://b.test", "https://c.test"], titles: ["B2", "C"]).setOptionArgs(windowID: window.rawValue))
        let read = try stored().tabs
        XCTAssertEqual(read.map(\.url), ["https://b.test", "https://c.test"])
        XCTAssertEqual(read[0].id, tabs[1].id)
        try apply(.close([read[1].id], entry: UUID()))
        XCTAssertEqual(try stored().tabs, [WindowTab(id: tabs[1].id, url: "https://b.test", title: "B2")])
    }

    func testAMoveChangesBothWindowsAndASecondCopyChangesNothing() throws {
        let other = try XCTUnwrap(WindowID(rawValue: try output(["new-window", "-d", "-P", "-F", "#{window_id}", "-t", "work"])))
        let tabs = [tab("https://it's-a.test"), tab("https://b.test")]
        try apply(.open(tabs, at: nil))
        for _ in 0..<2 { try apply(.move([tabs[0].id], toWindow: other)) }
        XCTAssertEqual(try stored().tabs, [tabs[1]])
        XCTAssertEqual(try stored(other).tabs, [tabs[0]])
        XCTAssertEqual(try stored(other).revision, 1)
    }

    func testAnOpenOfAPageThatIsThereNamesItsTabForTheNextEdits() throws {
        let (here, asked) = (tab("https://a.test/", "A"), tab("https://a.test"))
        try apply(.open([here], at: nil))
        let edited = try apply(.open([asked], at: nil), .navigate(asked.id, url: "https://b.test", title: "B"))
        XCTAssertEqual(edited.opened, [asked.id: here.id])
        XCTAssertEqual(try stored().tabs, [WindowTab(id: here.id, url: "https://b.test", title: "B")])
    }

    func testAWindowThatIsGoneAndAPageThatItCannotHoldFail() throws {
        XCTAssertThrowsError(try WindowTabEditor(server: tmux).apply([.close([UUID()], entry: UUID())], to: WindowID(rawValue: "@99")!)) {
            XCTAssertEqual($0 as? TopicEditFailure, .sourceUnavailable)
        }
        XCTAssertThrowsError(try apply(.open([tab("https://a.test/a b")], at: nil))) {
            XCTAssertEqual($0 as? TabEditError, .unsharedURL("https://a.test/a b"))
        }
    }

    /// `commandLimit` is a size that tmux takes, and a larger list is refused before tmux sees it.
    func testTmuxTakesACommandOfTheLargestSizeAndALargerListIsRefusedWhole() throws {
        func page(_ length: Int) -> String { "https://a.test/" + String(repeating: "x", count: length - 15) }
        try apply(.open((0..<3).map { tab(page(4000) + String($0)) }, at: nil))
        var fits = 0
        for length in stride(from: 3900, to: 100, by: -10) {
            do { try apply(.open([tab(page(length))], at: nil)); fits = length; break } catch TabEditError.tooLarge {}
        }
        XCTAssertGreaterThan(fits, 2500, "the last command was within 10 bytes of the limit")
        let before = try stored()
        XCTAssertEqual(before.tabs.count, 4)
        XCTAssertThrowsError(try apply(.open([tab("https://b.test/" + String(repeating: "y", count: 60))], at: nil))) {
            XCTAssertEqual($0 as? TabEditError, .tooLarge)
        }
        XCTAssertEqual(try stored(), before)
    }

    private final class Failures: @unchecked Sendable {
        private let lock = NSLock()
        private var found: [String] = []
        var all: [String] { lock.withLock { found } }
        func add(_ error: Error) { lock.withLock { found.append("\(error)") } }
    }
}
