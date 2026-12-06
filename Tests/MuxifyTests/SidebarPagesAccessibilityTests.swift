import AppKit
import SwiftUI
import XCTest
import MuxifyTestSupport
@testable import MuxifyCore

/// An assistive app, such as VoiceOver or the verify driver, can first read the App Window after its Sidebar pages
/// came to rest.
@MainActor
final class SidebarPagesAccessibilityTests: XCTestCase {
    /// The Sidebar is in a window and at rest before anything reads its elements, as when VoiceOver starts after the
    /// window or the verify driver's first read comes late. The Board page's cards are then still in the tree.
    func testTheBoardPageHasItsCardsWhenTheFirstReadComesAfterThePagesCameToRest() async throws {
        _ = NSApplication.shared
        HostedWindow.buildAccessibility()
        let app = try AppHarness(self, topics: [AppHarness.topic("ax-card")])
        app.store.sessionsVisible = true
        app.store.agentsVisible = true
        app.store.sidebarMode = .board
        let base = try app.session("base")
        let width = SidebarWidth.shown(dragged: nil, size: app.store.config.interfaceFontSize)
        let host = NSHostingView(rootView: SidebarView(store: app.store, fontFamily: app.store.config.sidebarFontFamily)
            .modifier(AppWindowEnvironment(store: app.store, config: app.store.config))
            .environment(\.scheduler, app.clock))
        host.frame = NSRect(x: 0, y: 0, width: width, height: 900)
        // Not a HostedWindow: it reads the elements when the window opens.
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil }
        window.layoutIfNeeded()
        await settle(window)
        try await app.show(base)
        await settle(window)
        await settle(window)

        // The first read, then the later reads of an assistive app that walks the tree again.
        var ids = identifiers(in: window)
        XCTAssertTrue(ids.contains("sidebar-view-board"), "the Sidebar has no pager: \(ids)")
        for _ in 0..<3 where !ids.contains("topic-ax-card") {
            await settle(window)
            ids = identifiers(in: window)
        }
        XCTAssertTrue(ids.contains("topic-ax-card"), "the Board page has no card: \(ids)")

        app.store.sidebarMode = .sessions
        await settle(window)
        ids = identifiers(in: window)
        for _ in 0..<3 where !ids.contains("sessions-list") {
            await settle(window)
            ids = identifiers(in: window)
        }
        XCTAssertTrue(ids.contains("sessions-list"), "the Sessions page has no list: \(ids)")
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
