import AppKit
import MuxifyTestSupport
import SwiftUI
import XCTest
@testable import MuxifyCore

/// The header's Window list where it does not fit, as the menu of the current Window.
@MainActor
final class HeaderWindowSelectorTests: XCTestCase {
    func testTheWindowMenuStartsAtTheLeftEdgeOfItsPlace() throws {
        let app = try AppHarness(self)
        for name in ["op", "a Window with a name that is too long for the menu"] {
            let current = HeaderWindow(window: .fixture(id: "@1", name: name))
            let others = (2...9).map { HeaderWindow(window: .fixture(id: "@\($0)", name: "another Window")) }
            let selector = HeaderWindowSelector(store: app.store, current: current.window,
                                                strip: HeaderTopicStrip(title: "Topic", hint: nil, windows: [current] + others))
            XCTAssertLessThan(try leftmostBlue(in: selector, width: 400), 3, name)
        }
    }

    /// Where the blue background of the menu starts, in points from the left of its place.
    private func leftmostBlue(in selector: HeaderWindowSelector, width: CGFloat) throws -> Int {
        let frame = NSRect(x: 0, y: 0, width: width, height: 30)
        let host = NSHostingView(rootView: HStack(spacing: 0) { selector; Spacer(minLength: 0) }
            .frame(width: width, height: 30).background(Color.white).environment(\.colorScheme, .light))
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil }
        host.frame = frame
        host.layoutSubtreeIfNeeded()
        waitForTheMainQueue()
        let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        let blue = (0..<image.pixelsWide).first { x in
            guard let color = image.colorAt(x: x, y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB) else { return false }
            return color.blueComponent > color.redComponent + 0.1
        }
        return try XCTUnwrap(blue, "the menu is not drawn") * Int(width) / image.pixelsWide
    }
}
