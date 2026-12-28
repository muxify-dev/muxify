import AppKit
import SwiftUI
import XCTest
import MuxifyTestSupport
@testable import MuxifyCore

/// A rail cell only switches to its card. Pin and Settle are on the card in the peek and in the cell's menu.
@MainActor
final class SidebarRailCellTests: XCTestCase {
    func testARailCellHasNoPinOrSettleControlOfItsOwn() async throws {
        let app = try AppHarness(self, topics: [AppHarness.topic("rail-cell")])
        let window = rail(of: app)
        defer { window.contentView = nil }
        try await app.show(try app.session("base"))

        var ids: [String] = []
        for _ in 0..<6 where !ids.contains("rail-cell-1") {
            await settle(window)
            ids = texts("accessibilityIdentifier", in: window)
        }
        XCTAssertTrue(ids.contains("rail-cell-1"), "the rail has no cell: \(ids)")
        XCTAssertEqual(ids.filter { $0.hasPrefix("rail-pin-") || $0.hasPrefix("rail-settle-") }, [])
    }

    func testACellSaysTheEnvironmentOfItsCardWhileSeveralAreShown() async throws {
        let app = try AppHarness(self, topics: [AppHarness.topic("a", order: 1)])
        let window = rail(of: app)
        defer { window.contentView = nil }
        try await app.show(try app.session("a", topic: "a"))
        let hetzner = RemoteEnvironment(name: "Hetzner", host: "hetzner", username: "user")
        let other = try app.environment(hetzner, topics: [AppHarness.topic("b", order: 2)], onThisMac: false)
        app.show(hetzner, link: other.link)
        await app.until("the Board did not list Hetzner's card") { app.board.contains("b on Hetzner") }

        var labels: [String] = []
        for _ in 0..<6 where !labels.contains("2 b, on Hetzner") {
            await settle(window)
            labels = texts("accessibilityLabel", in: window)
        }
        XCTAssertTrue(labels.contains("1 a, on Local"), "\(labels)")
        XCTAssertTrue(labels.contains("2 b, on Hetzner"), "\(labels)")
    }

    private func rail(of app: AppHarness) -> NSWindow {
        _ = NSApplication.shared
        HostedWindow.buildAccessibility()
        app.store.sidebarMode = .board
        let host = NSHostingView(rootView: SidebarRail(store: app.store, peekWidth: 300)
            .modifier(AppWindowEnvironment(store: app.store, config: app.store.config))
            .environment(\.scheduler, app.clock))
        host.frame = NSRect(x: 0, y: 0, width: 44, height: 600)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        return window
    }

    private func settle(_ window: NSWindow) async {
        for _ in 0..<3 {
            window.layoutIfNeeded()
            window.contentView?.layoutSubtreeIfNeeded()
            await Task.yield()
            CATransaction.flush()
        }
    }

    private func texts(_ attribute: String, in window: NSWindow) -> [String] {
        var found: [String] = []
        func walk(_ object: NSObject, depth: Int) {
            guard depth < 60 else { return }
            if let text = object.value(forKey: attribute) as? String, !text.isEmpty { found.append(text) }
            for child in object.value(forKey: "accessibilityChildren") as? [NSObject] ?? [] { walk(child, depth: depth + 1) }
        }
        walk(window, depth: 0)
        return found
    }
}
