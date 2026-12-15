import AppKit
import SwiftUI
import XCTest
import MuxifyTestSupport
@testable import MuxifyCore

/// While a menu or a drag has the pointer, AppKit sends no exit to the rail or the peek. When either ends, the hover peek
/// checks where the pointer is, and closes as after an exit when the pointer is off the rail and the peek.
@MainActor
final class PeekPanelPointerTests: XCTestCase {
    private func hoverPeek() async throws -> (AppHarness, NSWindow, NSWindow) {
        _ = NSApplication.shared
        let app = try AppHarness(self, topics: [AppHarness.topic("peek")])
        app.store.sidebarMode = .board
        try await app.show(try app.session("base"))
        app.store.toggleSidebarRail()
        let host = NSHostingView(rootView: SidebarRail(store: app.store, peekWidth: 300)
            .modifier(AppWindowEnvironment(store: app.store, config: app.store.config))
            .environment(\.scheduler, app.clock))
        // Far from the real pointer, so that the pointer is on neither the rail nor the peek.
        let pointer = NSEvent.mouseLocation
        let origin = NSPoint(x: pointer.x > 2000 ? pointer.x - 3000 : pointer.x + 2000, y: pointer.y)
        let window = NSWindow(contentRect: NSRect(origin: origin, size: NSSize(width: 44, height: 600)), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        addTeardownBlock { @MainActor in
            window.childWindows?.forEach { window.removeChildWindow($0); $0.orderOut(nil) }
            window.contentView = nil
        }
        app.store.sidebarPeek = .hover
        var panel: NSWindow?
        for _ in 0..<20 where panel == nil {
            host.layoutSubtreeIfNeeded()
            await Task.yield()
            panel = window.childWindows?.first
        }
        return (app, window, try XCTUnwrap(panel, "the hover peek opened no panel"))
    }

    private func release(in panel: NSWindow, at screen: NSPoint) {
        let event = NSEvent.mouseEvent(with: .leftMouseUp, location: panel.convertPoint(fromScreen: screen), modifierFlags: [],
                                       timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
                                       clickCount: 1, pressure: 0)!
        panel.sendEvent(event)
    }

    func testAReleaseOffTheRailAndThePeekClosesTheHoverPeek() async throws {
        let (app, window, panel) = try await hoverPeek()
        release(in: panel, at: NSPoint(x: panel.frame.midX, y: panel.frame.midY))
        app.clock.advance(by: .seconds(1))
        XCTAssertEqual(app.store.sidebarPeek, .hover, "a release on the peek keeps it open")
        release(in: panel, at: NSPoint(x: window.frame.midX, y: window.frame.midY))
        app.clock.advance(by: .seconds(1))
        XCTAssertEqual(app.store.sidebarPeek, .hover, "a release on the rail keeps it open")
        release(in: panel, at: NSPoint(x: panel.frame.maxX + 200, y: panel.frame.midY))
        app.clock.advance(by: .milliseconds(299))
        XCTAssertEqual(app.store.sidebarPeek, .hover)
        app.clock.advance(by: .milliseconds(1))
        XCTAssertEqual(app.store.sidebarPeek, .closed, "a drag that ends off both closes the peek 0.3 seconds later")
    }

    func testTheEndOfAMenuWithThePointerOffBothClosesTheHoverPeek() async throws {
        let (app, _, _) = try await hoverPeek()
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: NSMenu())
        app.clock.advance(by: .milliseconds(300))
        XCTAssertEqual(app.store.sidebarPeek, .closed)
    }

    func testTheEndOfAMenuLeavesAPinnedPeekOpen() async throws {
        let (app, _, _) = try await hoverPeek()
        app.store.peekSidebar()
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: NSMenu())
        app.clock.advance(by: .seconds(1))
        XCTAssertEqual(app.store.sidebarPeek, .pinned)
    }
}
