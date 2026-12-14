import AppKit
import XCTest
@testable import MuxifyCore

@MainActor
final class KeyDeliveriesTests: XCTestCase {
    private func event(_ type: NSEvent.EventType, in window: NSWindow, flags: NSEvent.ModifierFlags = [],
                       characters: String = "", keyCode: UInt16) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, characters: characters,
                                       charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
    }

    /// Taps Control and presses it again, as fast as a hand does, through the key monitor.
    private func doubleTapControl(_ app: AppHarness, in window: NSWindow) throws {
        for flags: NSEvent.ModifierFlags in [.control, [], .control] {
            _ = app.store.handleKeyEvent(try event(.flagsChanged, in: window, flags: flags, keyCode: 59))
            app.clock.advance(by: .milliseconds(100))
        }
    }

    private func appWindow(_ app: AppHarness) throws -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = app.store.terminalHost
        addTeardownBlock { window.contentView = nil }
        app.store.sidebarMode = .board
        app.store.toggleSidebarRail()
        return window
    }

    /// WebKit gives a key down that its page did not take back to the app, after its key up.
    func testAKeyDownThatWebKitGivesBackIsNoPressAndTheDoubleTapStillOpensThePeek() async throws {
        let app = try AppHarness(self)
        let window = try appWindow(app)
        try await app.show(app.session("base"))
        let down = try event(.keyDown, in: window, characters: "x", keyCode: 7)
        _ = app.store.handleKeyEvent(down)
        _ = app.store.handleKeyEvent(try event(.keyUp, in: window, characters: "x", keyCode: 7))
        XCTAssertTrue(app.store.handleKeyEvent(down) === down, "the second delivery goes on to the view")
        try doubleTapControl(app, in: window)
        XCTAssertEqual(app.store.sidebarPeek, .held(.cardModifier(.control)))
    }

    /// A Vim Key's arrow goes straight to the page. When the page cannot scroll, WebKit gives it to the app.
    func testAVimKeyArrowThatComesBackIsNoPressAndTheDoubleTapStillOpensThePeek() async throws {
        let app = try AppHarness(self)
        let window = try appWindow(app)
        try await app.show(app.session("base"))
        let arrow = try event(.keyDown, in: window, flags: [.numericPad, .function],
                              characters: String(UnicodeScalar(NSLeftArrowFunctionKey)!), keyCode: 123)
        KeyDeliveries.sent(arrow)
        XCTAssertTrue(app.store.handleKeyEvent(arrow) === arrow)
        try doubleTapControl(app, in: window)
        XCTAssertEqual(app.store.sidebarPeek, .held(.cardModifier(.control)))
    }

    /// Another press of the same key is a new `NSEvent` with the same values, and a new press.
    func testAnotherPressOfTheSameKeyIsANewPress() throws {
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let presses = try (0..<50).map { _ in try event(.keyDown, in: window, characters: "n", keyCode: 0x2D) }
        for press in presses {
            XCTAssertTrue(KeyDeliveries.isFirst(press))
            XCTAssertFalse(KeyDeliveries.isFirst(press), "the same event delivered again is no press")
        }
    }
}
