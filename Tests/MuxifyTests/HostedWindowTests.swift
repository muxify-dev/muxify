import AppKit
import SwiftUI
import XCTest
import MuxifyTestSupport
@testable import MuxifyCore

/// The hosted window of the view tests: it takes no focus from the user, and a test reads and presses its elements.
@MainActor
final class HostedWindowTests: XCTestCase {
    /// A window that says it can become key, as an App Window does.
    private final class KeyableWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
    }

    func testAHostedWindowTakesNoFocusAndAWindowThatAsksToBeKeyDoesNotBecomeKey() {
        _ = NSApplication.shared
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
        XCTAssertEqual(NSApp.activationPolicy(), .prohibited, "the test process could become active and take the keyboard")

        let hosted = HostedWindow(Text("hosted"), size: NSSize(width: 100, height: 50))
        defer { hosted.close() }
        XCTAssertFalse(hosted.window.isVisible, "a hosted window came on screen")

        // An App Window can become key, but only in the active app. Even on screen, behind every window and outside
        // every screen, makeKey does nothing here: a test cannot have a key window.
        let keyable = KeyableWindow(contentRect: NSRect(x: -30000, y: -30000, width: 100, height: 50),
                                    styleMask: .borderless, backing: .buffered, defer: false)
        keyable.isReleasedWhenClosed = false
        keyable.orderBack(nil)
        defer { keyable.orderOut(nil) }
        XCTAssertFalse(NSScreen.screens.contains { $0.frame.intersects(keyable.frame) }, "the window is where the user sees it")
        keyable.makeKey()
        waitForTheMainQueue()
        XCTAssertFalse(keyable.isKeyWindow, "a window became key without the app becoming active")

        XCTAssertFalse(NSApp.isActive, "the test process became the active app")
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.processIdentifier, frontmost,
                       "a hosted window changed the frontmost app")
    }

    func testATestReadsAndPressesTheElementsOfASwiftUIView() {
        var presses = 0
        let view = VStack(spacing: 0) {
            Text("Hello").frame(height: 20).accessibilityIdentifier("greeting")
            Button("Press") { presses += 1 }.accessibilityIdentifier("button")
            Image(systemName: "bell").accessibilityLabel("Bell").accessibilityIdentifier("bell")
            Color.clear.frame(height: 10).accessibilityElement().accessibilityIdentifier("acted")
                .accessibilityAction(named: "Act") { presses += 10 }
        }
        let hosted = HostedWindow(view, size: NSSize(width: 200, height: 120))
        defer { hosted.close() }

        let greeting = hosted.element("greeting")
        XCTAssertEqual(greeting?.role, NSAccessibility.Role.staticText.rawValue)
        XCTAssertEqual(hosted.element("bell")?.role, NSAccessibility.Role.image.rawValue)
        XCTAssertEqual(hosted.element("bell")?.label, "Bell")
        let button = hosted.element("button")
        XCTAssertEqual(button?.title.isEmpty == false ? button?.title : button?.label, "Press")
        XCTAssertLessThan(try XCTUnwrap(button?.frame.maxY), try XCTUnwrap(greeting?.frame.minY) + 0.5,
                          "the frames are not in the window's coordinates with y up: \(String(describing: greeting?.frame)) \(String(describing: button?.frame))")

        XCTAssertTrue(hosted.press("button"))
        XCTAssertEqual(presses, 1)
        XCTAssertTrue(hosted.perform("Act", on: "acted"))
        XCTAssertEqual(presses, 11)
    }
}
