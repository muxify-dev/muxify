import XCTest

final class TerminalLinkTests: XCTestCase {
    func testAnAbsolutePathOpensAsAFile() {
        let url = TerminalLink.url("/private/tmp/scratchpad/workflow card.png")
        XCTAssertEqual(url, URL(fileURLWithPath: "/private/tmp/scratchpad/workflow card.png"))
        XCTAssertEqual(url?.scheme, "file")
    }

    func testAHomePathOpensAsAFileInHome() {
        XCTAssertEqual(TerminalLink.url("~/notes.md"), URL(fileURLWithPath: NSHomeDirectory() + "/notes.md"))
    }

    func testAWebLinkStaysAWebLink() {
        XCTAssertEqual(TerminalLink.url("https://example.com/a?b=c"), URL(string: "https://example.com/a?b=c"))
        XCTAssertEqual(TerminalLink.url("file:///tmp/a.png"), URL(string: "file:///tmp/a.png"))
    }
}
