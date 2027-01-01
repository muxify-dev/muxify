import AppKit
import SwiftUI
import XCTest
@testable import MuxifyCore

/// The rail and its hover peek are one area for the pointer: the last card or cell that it was on keeps the mark until it
/// goes to another one or leaves the peek.
@MainActor
final class PeekHoverMarkTests: XCTestCase {
    private var app: AppHarness!
    private var rail: HostedWindow!
    private var inside: [SidebarHoverView] = []

    private func start() async throws {
        app = try AppHarness(self, topics: ["a", "b", "c"].enumerated().map { AppHarness.topic($1, order: Double($0)) })
        app.store.sidebarMode = .board
        app.store.toggleSidebarRail()
        try await app.show(app.session("base", topic: "a"))
        rail = HostedWindow(app, size: NSSize(width: 44, height: 600)) { SidebarRail(store: $0, peekWidth: 300) }
        addTeardownBlock { @MainActor [rail] in
            rail?.window.childWindows?.forEach { rail?.window.removeChildWindow($0); $0.orderOut(nil) }
            rail?.close()
        }
        await settle()
    }

    private func settle() async {
        for _ in 0..<5 {
            await rail.settle()
            panel?.contentView?.layoutSubtreeIfNeeded()
        }
    }

    private var panel: NSWindow? { rail.window.childWindows?.first }

    private func regions(of window: NSWindow) -> [(view: SidebarHoverView, frame: NSRect)] {
        func walk(_ view: NSView) -> [SidebarHoverView] {
            ((view as? SidebarHoverView).map { [$0] } ?? []) + view.subviews.flatMap(walk)
        }
        return (window.contentView.map(walk) ?? []).map { ($0, window.convertToScreen($0.convert($0.visibleRect, to: nil))) }
    }

    /// The frames of the cells ("rail-cell-") or the cards ("card-") on the screen, from the top.
    private func items(_ prefix: String, of window: NSWindow) -> [NSRect] {
        HostedWindow.elements(of: window).filter { $0.identifier.hasPrefix(prefix) }
            .map { window.convertToScreen($0.frame) }.sorted { $0.maxY > $1.maxY }
    }

    /// Moves the pointer as AppKit reports it: an exit only for a region it left, and an entry only for a new one.
    private func move(to point: NSPoint) async throws {
        func crossing(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.enterExitEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                                 context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        }
        let window = panel.flatMap { $0.frame.contains(point) ? $0 : nil } ?? rail.window
        let now = regions(of: window).filter { $0.frame.contains(point) }.map(\.view)
        for view in inside where !now.contains(view) { view.mouseExited(with: try crossing(.mouseExited)) }
        for view in now where !inside.contains(view) { view.mouseEntered(with: try crossing(.mouseEntered)) }
        inside = now
        await settle()
    }

    /// Each card's border in the peek, from the top: "solid" and "dashes" in the many colours, "plain" in the faint one.
    private func borders() throws -> [String] {
        let panel = try XCTUnwrap(panel, "the peek is not open")
        let view = try XCTUnwrap(panel.contentView)
        let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)
        let scale = CGFloat(image.pixelsHigh) / view.bounds.height
        return try items("card-", of: panel).map { card in
            let left = card.minX - panel.frame.minX
            // The accessibility frame starts in the gap over the card, so the border is the row with the most runs under
            // its top. The card above ends over it.
            let top = panel.frame.maxY - card.maxY
            let rows = Int(top * scale)...Int((top + CardSpacing.card) * scale)
            let runs = try rows.map { row in
                var runs = 0
                var inside = false
                for x in Int((left + 20) * scale)..<Int((left + card.width - 20) * scale) {
                    let color = try XCTUnwrap(image.colorAt(x: x, y: row)?.usingColorSpace(.sRGB))
                    let parts = [color.redComponent, color.greenComponent, color.blueComponent]
                    let coloured = parts.max()! - parts.min()! > 0.25
                    if coloured && !inside { runs += 1 }
                    inside = coloured
                }
                return runs
            }.max() ?? 0
            return runs > 3 ? "dashes" : runs > 0 ? "solid" : "plain"
        }
    }

    private func openHoverPeek(onCell index: Int) async throws -> (cells: [NSRect], cards: [NSRect]) {
        try await start()
        let cells = items("rail-cell-", of: rail.window)
        XCTAssertEqual(cells.count, 3, "\(cells)")
        try await move(to: cells[index].center)
        app.clock.advance(by: .milliseconds(250))
        await settle()
        let cards = items("card-", of: try XCTUnwrap(panel, "the hover opened no peek"))
        XCTAssertEqual(cards.count, 3, "\(cards)")
        return (cells, cards)
    }

    func testTheLastCardKeepsTheMarkWhileThePointerIsOnNoCardOfThePeek() async throws {
        let (_, cards) = try await openHoverPeek(onCell: 1)
        let frame = try XCTUnwrap(panel).frame
        try await move(to: cards[1].center)
        XCTAssertEqual(try borders(), ["plain", "dashes", "plain"])

        try await move(to: NSPoint(x: frame.minX + 1, y: cards[1].minY - CardSpacing.card / 2))
        XCTAssertEqual(try borders(), ["plain", "dashes", "plain"], "beside the gap between two cards")
        try await move(to: NSPoint(x: frame.midX, y: cards[2].minY - 20))
        XCTAssertEqual(try borders(), ["plain", "dashes", "plain"], "below the last card")
        try await move(to: cards[2].center)
        XCTAssertEqual(try borders(), ["plain", "plain", "dashes"], "another card takes the mark")
        try await move(to: cards[0].center)
        XCTAssertEqual(try borders(), ["solid", "plain", "plain"], "the Location keeps its solid border under the pointer")
    }

    func testTheMarkStaysOnTheWayBetweenTheRailAndThePeek() async throws {
        let (cells, cards) = try await openHoverPeek(onCell: 1)
        let frame = try XCTUnwrap(panel).frame
        XCTAssertEqual(try borders(), ["plain", "dashes", "plain"])

        try await move(to: NSPoint(x: rail.window.frame.maxX - 1, y: cells[1].midY))
        XCTAssertEqual(try borders(), ["plain", "dashes", "plain"], "beside the cell")
        try await move(to: NSPoint(x: frame.minX + 1, y: cards[2].midY))
        XCTAssertEqual(try borders(), ["plain", "dashes", "plain"], "beside a card")
        try await move(to: cards[2].center)
        XCTAssertEqual(try borders(), ["plain", "plain", "dashes"])
        try await move(to: NSPoint(x: rail.window.frame.maxX - 1, y: cells[1].midY))
        XCTAssertEqual(try borders(), ["plain", "plain", "dashes"], "back on the rail, beside the cell")
        try await move(to: cells[1].center)
        XCTAssertEqual(try borders(), ["plain", "dashes", "plain"], "the cell takes the mark back")
    }

    func testAPinnedPeekShowsTheLocationAgainWhenThePointerLeavesIt() async throws {
        let (_, cards) = try await openHoverPeek(onCell: 1)
        try await move(to: cards[1].center)
        app.store.peekSidebar()
        await settle()
        XCTAssertEqual(app.store.sidebarPeek, .pinned)
        XCTAssertEqual(try borders(), ["plain", "dashes", "plain"])
        try await move(to: NSPoint(x: try XCTUnwrap(panel).frame.maxX + 50, y: cards[1].midY))
        XCTAssertEqual(try borders(), ["solid", "plain", "plain"])
    }

    func testThePeekForgetsTheCardWhenItCloses() async throws {
        let (cells, cards) = try await openHoverPeek(onCell: 1)
        try await move(to: cards[1].center)
        try await move(to: NSPoint(x: try XCTUnwrap(panel).frame.maxX + 50, y: cards[1].midY))
        app.clock.advance(by: .milliseconds(300))
        await settle()
        XCTAssertEqual(app.store.sidebarPeek, .closed)
        try await move(to: NSPoint(x: rail.window.frame.maxX - 1, y: cells[1].midY))
        app.clock.advance(by: .milliseconds(250))
        await settle()
        XCTAssertEqual(try borders(), ["solid", "plain", "plain"])
    }
}

private extension NSRect {
    var center: NSPoint { NSPoint(x: midX, y: midY) }
}
