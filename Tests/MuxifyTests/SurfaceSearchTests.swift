import XCTest
import GhosttyKit
@testable import MuxifyCore
import MuxifyTestSupport

/// Find in Pane in the Surface of a native Pane (ADR 0051), with Ghostty's own search.
final class SurfaceSearchTests: NativePanesTestCase {
    private let source = FakePaneSource()
    private let finder = PaneFinder()
    private var sentToTmux: [ViewCommand] = []
    private var lines = ""
    private var screenOfLines: Data { Data(("\u{1b}c" + lines).utf8) }
    private let left = PaneID(rawValue: "%1")!, right = PaneID(rawValue: "%2")!

    override func setUp() async throws {
        try await super.setUp()
        try show(source, window: WindowID(rawValue: "@1"))
        try layout(active: left)
        // 300 lines of which three match.
        lines = (1...300).map { $0 % 100 == 0 ? "needle \($0)" : "line \($0)" }.joined(separator: "\r\n")
        source.onEvent(.screen(left, screenOfLines))
        await eventually("no lines") { self.screen(self.surfaces[0]).contains("needle 300") }
        finder.windowID = { "@1" }
        finder.surfaceSearch = { [weak self] in { self?.panes.search($0) } }
        finder.view = { [weak self] command, completion in
            self?.sentToTmux.append(command)
            if case .findInPane = command { completion(.success("%1 1  5 2 7\n")) }
            return true
        }
    }

    private func layout(active: PaneID) throws {
        let size = try XCTUnwrap(source.sizes.last), width = size.columns / 2
        source.onEvent(.layout(try XCTUnwrap(WindowLayout(
            "0000,\(size.columns)x\(size.rows),0,0{\(width)x\(size.rows),0,0,1,\(size.columns - width - 1)x\(size.rows),\(width + 1),0,2}")),
            zoomed: nil, active: active))
    }

    private func waitFor(_ status: FindStatus) async {
        await eventually("not \(status) but \(finder.findStatus)") { self.finder.findStatus == status }
    }

    func testTheStepsGoFromTheNewestMatchToOlderOnesAndTheEndShowsTheNewestOutput() async throws {
        finder.show()
        finder.findQuery = "needle"
        await waitFor(.match(index: 0, total: 3))
        finder.findNext()
        await waitFor(.match(index: 1, total: 3))
        await eventually("the Pane did not scroll") { self.screen(self.surfaces[0]).contains("needle 200") }
        finder.findPrevious()
        await waitFor(.match(index: 0, total: 3))

        finder.findQuery = "needle 1"
        await waitFor(.match(index: 0, total: 1))
        await eventually("the Pane did not scroll") { self.screen(self.surfaces[0]).contains("needle 100") }
        finder.findQuery = "nowhere"
        await waitFor(.notFound)

        finder.close()
        await eventually("the newest output does not show") { self.screen(self.surfaces[0]).contains("needle 300") }
        XCTAssertEqual(sentToTmux, [])
    }

    func testTheSearchGoesOnInTheScreenThatFollowsAResize() async throws {
        finder.show()
        finder.findQuery = "needle"
        await waitFor(.match(index: 0, total: 3))
        finder.findNext()
        await waitFor(.match(index: 1, total: 3))
        source.onEvent(.screen(left, screenOfLines))
        // The place of the current match is gone with the old lines, so the search starts at the newest one again.
        await waitFor(.match(index: 0, total: 3))
        finder.findNext()
        await waitFor(.match(index: 1, total: 3))
        await eventually("the Pane did not scroll") { self.screen(self.surfaces[0]).contains("needle 200") }
    }

    func testEachNewQueryHasItsOwnCurrentMatch() async throws {
        finder.show()
        for query in ["needle", "Needle", "NEEDLE 2", "needle"] {
            finder.findQuery = query
            await waitFor(.match(index: 0, total: query == "NEEDLE 2" ? 1 : 3))
        }
        // Typed faster than Ghostty reports.
        for _ in 1...20 {
            for length in 1...6 { finder.findQuery = String("needle".prefix(length)) }
            await waitFor(.match(index: 0, total: 3))
            finder.findQuery = "line 1"
            finder.findQuery = "nowhere"
            await waitFor(.notFound)
        }
    }

    func testASearchWithoutAnAnswerAsksAgainOnTheNextStep() async throws {
        finder.surfaceSearch = { { _ in } }
        finder.show()
        finder.findQuery = "needle"
        finder.surfaceSearch = { [weak self] in { self?.panes.search($0) } }
        finder.findNext()
        await waitFor(.match(index: 0, total: 3))
    }

    func testTheSearchStaysInItsPaneAndOnlyThatPanesEscapeClosesIt() async throws {
        finder.show()
        finder.findQuery = "needle"
        await waitFor(.match(index: 0, total: 3))

        try layout(active: right)
        XCTAssertFalse(finder.closeIfPaneIsActive(), "the key of another Pane was taken")
        XCTAssertTrue(finder.isShown)
        finder.findNext()
        await waitFor(.match(index: 1, total: 3))

        try layout(active: left)
        XCTAssertTrue(finder.closeIfPaneIsActive(), "the program gets the key too")
        XCTAssertFalse(finder.isShown)
    }

    func testTheWheelScrollsTheLinesOfItsPane() async throws {
        let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 50, wheel2: 0, wheel3: 0))
        surfaces[0].scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
        await eventually("the Pane did not scroll: \(screen(surfaces[0]))") { !self.screen(self.surfaces[0]).contains("needle 300") }
        XCTAssertTrue(source.sent.isEmpty, "the wheel went to tmux")
    }

    func testTheWheelGoesToAProgramThatTakesTheMouse() async throws {
        source.onEvent(.output(left, Data("\u{1b}[?1000h\u{1b}[?1006h".utf8)))
        let surface = surfaces[0], wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 3, wheel2: 0, wheel3: 0))
        // The Surface reads the output on a thread of its own.
        await eventually("the program did not take the mouse") { surface.surface.map(ghostty_surface_mouse_captured) == true }
        surface.mouseMoved(with: try mouse(.mouseMoved, in: surface, x: 30, y: 30))
        surface.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
        await eventually("no report of the wheel: \(source.sent)") { self.source.sent.contains { $0.pane == self.left } }
        XCTAssertTrue(screen(surface).contains("needle 300"), "the Pane scrolled too")
    }

    func testADragSelectsInItsPaneOnly() async throws {
        let surface = surfaces[0], y = surface.bounds.midY
        surface.mouseDown(with: try mouse(.leftMouseDown, in: surface, x: 4, y: y))
        // Far over the divider, into the other Pane.
        surface.mouseDragged(with: try mouse(.leftMouseDragged, in: surface, x: surface.bounds.width + 200, y: y))
        surface.mouseUp(with: try mouse(.leftMouseUp, in: surface, x: surface.bounds.width + 200, y: y))
        XCTAssertTrue(ghostty_surface_has_selection(try XCTUnwrap(surface.surface)))
        XCTAssertFalse(ghostty_surface_has_selection(try XCTUnwrap(surfaces[1].surface)))
        XCTAssertTrue(source.sent.isEmpty, "the drag went to tmux")
    }

    private func mouse(_ type: NSEvent.EventType, in surface: TerminalSurfaceView, x: CGFloat, y: CGFloat) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: surface.convert(NSPoint(x: x, y: y), to: nil), modifierFlags: [],
                                         timestamp: 0, windowNumber: surface.window?.windowNumber ?? 0, context: nil,
                                         eventNumber: 0, clickCount: 1, pressure: 1))
    }

    func testAPaneWithMoreLinesInTmuxIsSearchedInCopyMode() {
        source.gaveAllLines = false
        finder.show()
        finder.findQuery = "Needle"
        XCTAssertTrue(sentToTmux.contains { if case .findInPane(.query, "needle", "@1", _) = $0 { true } else { false } }, "\(sentToTmux)")
        finder.close()
        XCTAssertEqual(sentToTmux.last, .cancelFind(pane: "%1"))
    }

    func testAPaneThatIsGoneLeavesTheSearchToTheActiveOne() async throws {
        finder.show()
        finder.findQuery = "needle"
        await waitFor(.match(index: 0, total: 3))
        let size = try XCTUnwrap(source.sizes.last)
        source.onEvent(.layout(try XCTUnwrap(WindowLayout("0000,\(size.columns)x\(size.rows),0,0,2")), zoomed: nil, active: right))
        finder.findNext()
        await waitFor(.notFound)
    }

    /// `ui.find_colors` are Ghostty's search colors, with the text that tmux's style has too.
    func testTheFindColorsAreGhosttysSearchColors() {
        XCTAssertEqual(FindColors().ghosttySettings, """
        search-background = #ffd54f
        search-foreground = #000000
        search-selected-background = #ff9600
        search-selected-foreground = #000000
        """)
    }
}
