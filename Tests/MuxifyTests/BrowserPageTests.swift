import AppKit
import WebKit
import XCTest
import MuxifyTestSupport
@testable import MuxifyCore

/// Find in Page, Vim Keys and Escape in a text field (BrowserPageScripts, PageFinder) on a real WebKit page, in a
/// hosted window. The page is a local file; nothing goes to the network.
///
/// The keys are dispatched inside the page, as a key that WebKit delivers reaches the page's listeners. A Vim Key then
/// makes the app press the key it stands for, which WebKit scrolls for. The page counts those keys (`native`, only
/// WebKit makes a trusted event) and the keys that no listener took (`passed`).
@MainActor
final class BrowserPageTests: XCTestCase {
    private var folder: URL!
    private var tab: BrowserTab?
    private var hosted: HostedWindow?

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-browser-page-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.page.write(to: folder.appendingPathComponent("page.html"), atomically: true, encoding: .utf8)
        try "<!doctype html><p>needle in a sandboxed frame</p>"
            .write(to: folder.appendingPathComponent("frame.html"), atomically: true, encoding: .utf8)
    }

    override func tearDown() async throws {
        BrowserPageScripts.setVimKeys(true)
        tab?.close()
        hosted?.close()
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Find in Page

    func testFindScrollsToAMatchBelowThePage() async throws {
        let tab = try await open("find=scroll")
        await find("distant marker", in: tab, status: .match(index: 0, total: 1))
        await eventually("Find in Page did not scroll to the distant marker") { await self.number("scrollY") > 1000 }
    }

    func testFindCountsAndReachesAMatchInAnIframeAndPreviousWraps() async throws {
        let tab = try await open("find=frame&frame")
        await find("needle", in: tab, status: .match(index: 0, total: 5))
        tab.findPrevious()
        await eventually("Find Previous did not wrap to the last match: \(tab.findStatus)") { tab.findStatus == .match(index: 4, total: 5) }
    }

    func testFindScrollsAMatchThatAScrollerClips() async throws {
        let tab = try await open("find=clipped")
        await find("clipped marker", in: tab, status: .match(index: 0, total: 1))
        await eventually("Find in Page did not scroll the inner scroller to the clipped marker") {
            await self.number("inner.scrollTop") > 0
        }
    }

    func testFindSkipsAMatchInAFixedPanelBelowTheViewport() async throws {
        let tab = try await open("find=sheet&sheet")
        await find("needle", in: tab, status: .match(index: 0, total: 4))
    }

    func testFindSkipsAMatchWithVisibilityHidden() async throws {
        let tab = try await open("find=invisible&invisible")
        await find("needle", in: tab, status: .match(index: 0, total: 4))
    }

    func testFindShowsNotFound() async throws {
        let tab = try await open("find=missing")
        await find("no such text", in: tab, status: .notFound)
    }

    // MARK: Vim Keys

    func testShiftGGoesToTheBottomAndGGToTheTop() async throws {
        _ = try await open("keys=G,gg")
        try await press("G")
        await eventually("G did not go to the bottom") { await self.position() == "bottom" }
        try await press("gg")
        await eventually("gg did not go to the top") { await self.position() == "top" }
    }

    func testDScrollsMostOfAScreen() async throws {
        _ = try await open("keys=d")
        try await press("d")
        await eventually("d did not scroll the page by most of a screen") { await self.number("scrollY") > 300 }
    }

    func testShiftHGoesBackAndShiftLGoesForward() async throws {
        _ = try await open("history")
        try await run("location.hash = 'second'")
        try await press("H")
        await eventually("H did not go back") { await self.string("location.hash") == "" }
        try await press("L")
        await eventually("L did not go forward") { await self.string("location.hash") == "#second" }
    }

    func testJInATextFieldReachesThePageAndDoesNotScroll() async throws {
        _ = try await open("focus")
        try await run("field.focus()")
        try await press("jjj")
        try await keysDone()
        let state = (await number("passed"), await number("native"), await number("scrollY"), await number("inner.scrollTop"))
        XCTAssertTrue(state == (3, 0, 0, 0), "Vim Keys took j from a text field: (keys passed to the page, keys pressed for it, scrollY, inner scrollTop) \(state)")
    }

    func testAKeyThePageUsesDoesNotScroll() async throws {
        _ = try await open("pagekeys")
        try await press("jjj")
        try await keysDone()
        let state = (await number("native"), await number("scrollY"))
        XCTAssertTrue(state == (0, 0), "Vim Keys pressed a key the page used: (keys pressed for it, scrollY) \(state)")
    }

    // MARK: Escape in a text field

    func testEscapeInATextFieldGivesUpItsFocusSoVimKeysScrollAgain() async throws {
        _ = try await open("focus")
        try await run("field.focus()")
        try await press("Escape")
        let active = await string("document.activeElement.tagName")
        XCTAssertEqual(active, "BODY", "Escape did not take focus from the text field")
        // G scrolls at once, where an arrow key's scroll waits for the display's frames, which a locked Mac does not draw.
        try await press("G")
        await eventually("a Vim Key did not scroll the page after Escape left the text field") { await self.position() == "bottom" }
    }

    func testAnEscapeThePageUsesKeepsFocusInTheTextField() async throws {
        _ = try await open("focus&pagekeys")
        try await run("field.focus()")
        try await press("Escape")
        let active = await string("document.activeElement.tagName")
        XCTAssertEqual(active, "INPUT", "Escape left a text field although the page used the key")
    }

    func testEscapeLeavesATextFieldWithVimKeysOff() async throws {
        BrowserPageScripts.setVimKeys(false)
        _ = try await open("focus")
        try await run("field.focus()")
        try await press("Escape")
        let active = await string("document.activeElement.tagName")
        XCTAssertEqual(active, "BODY", "Escape did not take focus from the text field with browser.vim_keys off")
    }


    // MARK: The page

    /// A Tab that shows the fixture page with `query`, in a hosted window, once the page and its frames have loaded.
    private func open(_ query: String, file: StaticString = #filePath, line: UInt = #line) async throws -> BrowserTab {
        let url = try XCTUnwrap(URL(string: folder.appendingPathComponent("page.html").absoluteString + "?" + query))
        let tab = BrowserTab(url: url)
        self.tab = tab
        hosted = HostedWindow(tab.pageView, size: NSSize(width: 800, height: 600))
        // `complete` comes after every frame of the page has loaded, and so after each frame's find script has told the
        // app its document: the script runs at the end of its document, before the frame's load event.
        await eventually("the Tab did not load the fixture page", file: file, line: line) {
            await self.string("document.readyState") == "complete" && !tab.isLoading
        }
        return tab
    }

    /// Types `query` into the find field and waits for the find status.
    private func find(_ query: String, in tab: BrowserTab, status: FindStatus, file: StaticString = #filePath, line: UInt = #line) async {
        tab.showFind()
        tab.findQuery = query
        await eventually("Find in Page did not show \(status) for \(query): \(tab.findStatus)", file: file, line: line) {
            tab.findStatus == status
        }
    }

    /// Dispatches each key of `keys`, down and up, at the element that has focus.
    private func press(_ keys: String) async throws {
        try await run("for (const key of \(Self.json(keys == "Escape" ? [keys] : keys.map(String.init)))) { send(key, 'keydown'); send(key, 'keyup'); }")
    }

    /// Returns when every key that the app pressed for a key dispatched before has reached the page: the app hears of a
    /// Vim Key in a message before the reply to a later script, and its key reaches the page before a script sent after it.
    private func keysDone() async throws {
        try await run("0")
        try await run("0")
    }

    private func run(_ script: String) async throws {
        _ = try await tab?.webView.evaluateJavaScript(script + "; 0")
    }

    private func number(_ expression: String) async -> Double {
        (try? await tab?.webView.evaluateJavaScript(expression) as? NSNumber)?.doubleValue ?? -1
    }

    private func string(_ expression: String) async -> String? {
        try? await tab?.webView.evaluateJavaScript(expression) as? String
    }

    /// `top`, `bottom` or the scroll position between them.
    private func position() async -> String? { await string("position()") }

    private static func json(_ value: [String]) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: value), encoding: .utf8)!
    }

    /// The fixture of the e2e checks before them: needles in the page, in an inner scroller, below the page, crossing an
    /// inline element, and, by the query, in an iframe, in a panel that a transform keeps below the viewport and with
    /// visibility: hidden. `pagekeys` makes the page take every key.
    private static let page = """
    <!doctype html>
    <html><head><meta charset="utf-8"><style>
      body { margin: 0; font: 16px sans-serif; }
      #inner { height: 150px; overflow: auto; border: 1px solid gray; }
      #inner div { height: 2000px; }
      .spacer { height: 4000px; }
    </style></head><body>
    <input id="field">
    <div id="inner"><div>inner scroller<p style="margin-top: 300px">clipped marker</p></div></div>
    <p>needle one</p>
    <p>nee<b>dle</b> two crosses an inline element</p>
    <p>needle three</p>
    <div class="spacer"></div>
    <p>needle and the distant marker</p>
    <div class="spacer"></div>
    <script>
      const params = new URLSearchParams(location.search);
      let passed = 0, native = 0;
      // Registered after the Vim Keys listener, so it sees whether Vim Keys took the key.
      addEventListener('keydown', (event) => { if (!event.defaultPrevented) passed++; });
      // Only WebKit makes a trusted key, so it counts the keys that Vim Keys pressed in place of a letter.
      addEventListener('keydown', (event) => { if (event.isTrusted) native++; });
      // WebKit's animated scroll for Home or End can stop a point short of its end, so each end takes 2 points.
      const position = () => {
        const bottom = document.scrollingElement.scrollHeight - innerHeight;
        return scrollY < 2 ? 'top' : Math.abs(scrollY - bottom) < 2 ? 'bottom' : String(Math.round(scrollY));
      };
      const send = (key, type) => (document.activeElement || document.body).dispatchEvent(
        new KeyboardEvent(type, { key, bubbles: true, cancelable: true, composed: true }));
      if (params.has('frame')) {
        const frame = document.createElement('iframe');
        frame.sandbox = 'allow-scripts';
        frame.src = 'frame.html';
        document.body.prepend(frame);
      }
      if (params.has('sheet')) {
        const sheet = document.createElement('aside');
        sheet.style.cssText = 'position: fixed; left: 0; right: 0; top: 0; height: 50vh; transform: translateY(100vh)';
        sheet.innerHTML = '<div style="height: 100%; overflow: auto">needle in a closed sheet</div>';
        document.body.append(sheet);
      }
      if (params.has('invisible')) document.body.insertAdjacentHTML('beforeend', '<p style="visibility: hidden">needle unseen</p>');
      if (params.has('pagekeys')) document.addEventListener('keydown', (event) => event.preventDefault());
    </script>
    </body></html>
    """
}
