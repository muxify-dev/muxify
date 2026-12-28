import AppKit
import SwiftUI
import XCTest
import MuxifyTestSupport
@testable import MuxifyCore

/// What reaches Browser History from a real WebKit page: a page that a Browser command loads is not a visit, and the
/// next page from the address field is. The pages are local files; nothing goes to the network.
@MainActor
final class BrowserHistoryVisitsTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-history-visits-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["agent", "typed"] {
            try "<!doctype html><title>\(name.capitalized) page</title><p>\(name)</p>"
                .write(to: page(name), atomically: true, encoding: .utf8)
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func page(_ name: String) -> URL { folder.appendingPathComponent(name + ".html") }

    func testAPageThatABrowserCommandLoadsIsNotRecorded() async throws {
        let app = try AppHarness(self, config: "browser:\n  history: true\n")
        let window = try app.session("history")
        try await app.show(window)
        // The Browser in a hidden window, so that its Tabs have web views that load.
        let hosted = HostedWindow(app, size: NSSize(width: 900, height: 600)) { BrowserPanel(browser: $0.browser(for: window), waitingEdits: 0, environmentName: "Local") }
        defer { hosted.close() }
        await hosted.settle()
        // The command waits for its page on the store's clock, so the clock goes on in steps until the command answers.
        var reply: BrowserAgentReply?
        Task {
            reply = await BrowserAgentService(stores: { [] })
                .handle(BrowserAgentRequest(window: window, command: .open(url: page("agent").absoluteString)), in: [app.store])
        }
        await app.until("the Browser command did not answer") {
            app.clock.advance(by: .milliseconds(50))
            return reply != nil
        }
        guard case .opened? = reply else { return XCTFail("the Browser command did not open its page: \(String(describing: reply))") }
        let tab = try XCTUnwrap(app.store.browser(for: window).activeTab)
        defer { tab.close() }
        // The address field's Submit loads the text that it holds in the shown Tab.
        tab.open(page("typed").absoluteString)
        await app.until("Browser History did not record the page from the address field: \(app.history.entries.keys)") {
            app.history.entries.values.contains { $0.url == self.page("typed").absoluteString }
        }
        XCTAssertFalse(app.history.entries.values.contains { $0.url == page("agent").absoluteString },
                       "Browser History recorded the page of a Browser command")
    }
}
