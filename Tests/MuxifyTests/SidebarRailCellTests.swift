import AppKit
import SwiftUI
import XCTest
import MuxifyTestSupport
@testable import MuxifyCore

/// A rail cell only switches to its card. Pin and Settle are on the card in the peek and in the cell's menu.
@MainActor
final class SidebarRailCellTests: XCTestCase {
    func testARailCellHasNoPinOrSettleControlOfItsOwn() async throws {
        _ = NSApplication.shared
        HostedWindow.buildAccessibility()
        let app = try AppHarness(self, topics: [AppHarness.topic("rail-cell")])
        app.store.sidebarMode = .board
        let base = try app.session("base")
        let host = NSHostingView(rootView: SidebarRail(store: app.store, peekWidth: 300)
            .modifier(AppWindowEnvironment(store: app.store, config: app.store.config))
            .environment(\.scheduler, app.clock))
        host.frame = NSRect(x: 0, y: 0, width: 44, height: 600)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil }
        try await app.show(base)

        var ids: [String] = []
        for _ in 0..<6 where !ids.contains("rail-cell-1") {
            await settle(window)
            ids = identifiers(in: window)
        }
        XCTAssertTrue(ids.contains("rail-cell-1"), "the rail has no cell: \(ids)")
        XCTAssertEqual(ids.filter { $0.hasPrefix("rail-pin-") || $0.hasPrefix("rail-settle-") }, [])
    }

    private func settle(_ window: NSWindow) async {
        for _ in 0..<3 {
            window.layoutIfNeeded()
            window.contentView?.layoutSubtreeIfNeeded()
            await Task.yield()
            CATransaction.flush()
        }
    }

    private func identifiers(in window: NSWindow) -> [String] {
        var found: [String] = []
        func walk(_ object: NSObject, depth: Int) {
            guard depth < 60 else { return }
            if let id = object.value(forKey: "accessibilityIdentifier") as? String, !id.isEmpty { found.append(id) }
            for child in object.value(forKey: "accessibilityChildren") as? [NSObject] ?? [] { walk(child, depth: depth + 1) }
        }
        walk(window, depth: 0)
        return found
    }
}
