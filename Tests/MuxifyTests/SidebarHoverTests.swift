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

    func testTheNextCardTakesThePointerWithNoMomentOnNoCardInEitherOrder() {
        for exitsFirst in [true, false] {
            let time = VirtualScheduler()
            let pointer = CardPointer()
            pointer.pointer(isInside: true, item: "a", scheduler: time)
            if exitsFirst {
                pointer.pointer(isInside: false, item: "a", scheduler: time)
                XCTAssertEqual(pointer.item, "a")
            }
            pointer.pointer(isInside: true, item: "b", scheduler: time)
            if !exitsFirst { pointer.pointer(isInside: false, item: "a", scheduler: time) }
            XCTAssertEqual(pointer.item, "b")
            time.advance(by: .seconds(1))
            XCTAssertEqual(pointer.item, "b")
        }
    }

    func testTheLastCardKeepsThePointerOnTheBenchLineUntilThePointerLeavesTheList() {
        let time = VirtualScheduler()
        let pointer = CardPointer()
        pointer.pointer(isInside: true, item: "a", scheduler: time)
        pointer.pointer(isInside: false, item: "a", scheduler: time)
        pointer.pointer(isOnLine: true, scheduler: time)
        time.advance(by: .seconds(1))
        XCTAssertEqual(pointer.item, "a")
        pointer.pointer(isOnLine: false, scheduler: time)
        time.advance(by: .seconds(1))
        XCTAssertNil(pointer.item)
    }

    func testTheHoverRegionsOfTwoCardsMeetInTheGapBetweenThem() throws {
        func card(_ id: String) -> some View {
            SidebarCard(isOpen: false, holdsSelection: false, mark: nil, identifier: id,
                        header: { Color.clear.frame(height: 40) }, content: { EmptyView() }, menu: { EmptyView() })
        }
        let host = NSHostingView(rootView: VStack(spacing: CardSpacing.card) { card("a"); card("b") }.frame(width: 180))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        func regions(in view: NSView) -> [NSView] {
            (view is SidebarHoverView ? [view] : []) + view.subviews.flatMap(regions)
        }
        // The visible part, which the tracking area follows: a clip by an ancestor would open the gap again.
        let frames = regions(in: host).map { $0.convert($0.visibleRect, to: nil) }.sorted { $0.minY < $1.minY }
        XCTAssertEqual(frames.count, 2)
        XCTAssertEqual(try XCTUnwrap(frames.first).maxY, try XCTUnwrap(frames.last).minY, accuracy: 0.01)
    }
}
