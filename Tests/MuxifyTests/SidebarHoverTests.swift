import AppKit
import SwiftUI
import XCTest

@MainActor
final class SidebarHoverTests: XCTestCase {
    func testHoverTracksTheVisibleRegionAndLeavesClicksToTheRow() throws {
        let region = SidebarHoverView(frame: NSRect(x: 0, y: 0, width: 80, height: 24))
        XCTAssertTrue(region.clipsToBounds)
        let area = try XCTUnwrap(region.trackingAreas.first { $0.owner === region })
        XCTAssertTrue(area.options.contains([.mouseEnteredAndExited, .activeAlways, .inVisibleRect]))
        XCTAssertNil(region.hitTest(NSPoint(x: 10, y: 10)))
    }

    func testOnlyThePageAtRestAcceptsAnEntryAndAnExitStillClosesTheLabel() throws {
        let host = SidebarPageHost(rootView: AnyView(EmptyView()))
        let region = SidebarHoverView(frame: .zero)
        host.addSubview(region)
        var changes = [Bool]()
        region.change = { changes.append($0) }
        func crossing(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.enterExitEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                                                 windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        }
        host.takesInput = false
        region.mouseEntered(with: try crossing(.mouseEntered))
        XCTAssertTrue(changes.isEmpty)
        host.takesInput = true
        region.mouseEntered(with: try crossing(.mouseEntered))
        host.takesInput = false
        region.mouseExited(with: try crossing(.mouseExited))
        XCTAssertEqual(changes, [true, false])
    }
}
