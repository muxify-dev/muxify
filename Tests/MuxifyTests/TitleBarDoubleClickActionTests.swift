import AppKit
import XCTest

final class TitleBarDoubleClickActionTests: XCTestCase {
    func testTheMacOSSettingNamesTheAction() {
        XCTAssertEqual(TitleBarDoubleClickAction(setting: "Fill"), .fill)
        XCTAssertEqual(TitleBarDoubleClickAction(setting: "Maximize"), .zoom)
        XCTAssertEqual(TitleBarDoubleClickAction(setting: "Minimize"), .minimize)
        XCTAssertEqual(TitleBarDoubleClickAction(setting: "None"), .noAction)
        XCTAssertEqual(TitleBarDoubleClickAction(setting: nil), .zoom, "unset")
        XCTAssertEqual(TitleBarDoubleClickAction(setting: "Shade"), .zoom, "an unknown value")
    }

    @MainActor func testEachActionCallsItsWindowMethod() {
        _ = NSApplication.shared
        let cases: [(TitleBarDoubleClickAction, [String])] = [
            (.zoom, ["zoom"]), (.minimize, ["miniaturize"]), (.noAction, []), (.fill, ["_zoomFill"]),
        ]
        for (action, calls) in cases {
            let window = Window(hasFill: true)
            action.perform(on: window)
            XCTAssertEqual(window.calls, calls, "\(action)")
        }
    }

    @MainActor func testFillZoomsWhenTheWindowHasNoPrivateFill() {
        _ = NSApplication.shared
        let window = Window(hasFill: false)
        TitleBarDoubleClickAction.fill.perform(on: window)
        XCTAssertEqual(window.calls, ["zoom"])
    }

    /// Records the calls in place of moving a window on screen, and has `_zoomFill:` only when told to.
    private final class Window: NSWindow {
        private let hasFill: Bool
        var calls: [String] = []

        init(hasFill: Bool) {
            self.hasFill = hasFill
            super.init(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                       styleMask: [.titled, .miniaturizable, .resizable], backing: .buffered, defer: true)
            isReleasedWhenClosed = false
        }

        override func responds(to selector: Selector!) -> Bool {
            selector == NSSelectorFromString("_zoomFill:") ? hasFill : super.responds(to: selector)
        }

        override func zoom(_ sender: Any?) { calls.append("zoom") }

        override func miniaturize(_ sender: Any?) { calls.append("miniaturize") }

        @objc(_zoomFill:) func zoomFill(_ sender: Any?) { calls.append("_zoomFill") }
    }
}
