import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// The controls on the Pane under the pointer: each acts on that Pane, whichever Pane is active.
@MainActor
final class PaneControlsTests: XCTestCase {
    /// The app showing a Session of two Panes, side by side on a grid of 80 by 24 cells of 8 by 16 points.
    private func showingTwoPanes() async throws -> (app: AppHarness, window: String, active: TmuxPane, other: TmuxPane) {
        let app = try AppHarness(self)
        try app.session("base")
        let window = try app.session("work", panes: 2)
        try await app.show(window)
        let ids = app.tmux.panes.filter { $0.windowID == window }.map(\.id)
        try app.tmux.setLayout(window, "0000,80x24,0,0{40x24,0,0,\(ids[0].dropFirst()),39x24,41,0,\(ids[1].dropFirst())}")
        let terminal = try XCTUnwrap(app.store.terminal as? FakeTerminal)
        terminal.grid = TerminalGrid(columns: 80, rows: 24, cell: CGSize(width: 8, height: 16), origin: CGPoint(x: 2, y: 2))
        await app.until("the store did not read the layout") { app.store.paneFrames != nil }
        let panes = app.store.panes.filter { $0.windowID == window }
        let active = try XCTUnwrap(panes.first { $0.id == app.store.selectedWindow?.activePaneID })
        let other = try XCTUnwrap(panes.first { $0.id != active.id })
        return (app, window, active, other)
    }

    private func panes(_ app: AppHarness, of window: String) -> [String] {
        app.tmux.panes.filter { $0.windowID == window }.sorted { $0.index < $1.index }.map(\.id)
    }

    /// The Close Pane step, once it has read what it stops.
    private func confirmStep(in app: AppHarness, note: String) async {
        await app.until("Close did not ask: \(app.palette.note ?? "no step")") {
            app.palette.row("kill-pane") != nil && app.palette.note == note
        }
    }

    /// The pixels that Ghostty reported on a 2x screen with cells of 17 by 37 and padding of 7 by 20, with the cursor in
    /// the seventh row: the baseline lies 8 pixels above the bottom of a row.
    func testTheGridStartsAfterThePaddingWhateverRowTheCursorIsIn() throws {
        for cursor in [0, 6] {
            let grid = try XCTUnwrap(TerminalGrid(columns: 80, rows: 24, cellPixels: (17, 37), screenPixels: (1400, 940),
                                                  firstText: CGPoint(x: 3.5, y: 24.5), imeBottom: CGFloat(20 + (cursor + 1) * 37) / 2, scale: 2))
            XCTAssertEqual(grid.origin, CGPoint(x: 3.5, y: 10), "cursor row \(cursor)")
            XCTAssertEqual(grid.cell, CGSize(width: 8.5, height: 18.5))
        }
        XCTAssertNil(TerminalGrid(columns: 80, rows: 24, cellPixels: (17, 37), screenPixels: (1000, 940),
                                  firstText: CGPoint(x: 3.5, y: 24.5), imeBottom: 28.5, scale: 2), "a grid wider than the screen")
    }

    func testPaneFramesLeaveRoomForTheStatusLineAndGiveAZoomedPaneTheWindowAndAFloatingPaneThePoint() throws {
        let grid = TerminalGrid(columns: 80, rows: 24, cell: CGSize(width: 10, height: 20), origin: CGPoint(x: 2, y: 4))
        let first = try XCTUnwrap(PaneID(rawValue: "%1")), second = try XCTUnwrap(PaneID(rawValue: "%2"))
        let layout = try XCTUnwrap(WindowLayout("0000,80x22,0,0{40x22,0,0,1,39x22,41,0,2}"))
        let top = try XCTUnwrap(PaneFrames(layout, zoomed: nil, statusRows: StatusRows(above: 2, below: 0), grid: grid))
        XCTAssertEqual(top[pane: second], CGRect(x: 412, y: 44, width: 390, height: 440))
        XCTAssertNil(top.pane(at: CGPoint(x: 100, y: 30)), "the status line is no Pane")
        let bottom = try XCTUnwrap(PaneFrames(layout, zoomed: nil, statusRows: StatusRows(above: 0, below: 2), grid: grid))
        XCTAssertEqual(bottom[pane: first], CGRect(x: 2, y: 4, width: 400, height: 440))
        XCTAssertNil(PaneFrames(layout, zoomed: nil, statusRows: StatusRows(above: 0, below: 1), grid: grid),
                     "a Window that is not the Terminal's size less the status line")
        let zoomed = try XCTUnwrap(PaneFrames(layout, zoomed: second, statusRows: StatusRows(above: 0, below: 2), grid: grid))
        XCTAssertEqual(zoomed[pane: second], CGRect(x: 2, y: 4, width: 800, height: 440))
        XCTAssertNil(zoomed[pane: first])
        let floating = try XCTUnwrap(WindowLayout(#"{"V":2,"L":{"t":"h","w":80,"h":24,"x":0,"y":0,"c":[{"t":"p","w":80,"h":24,"x":0,"y":0,"I":"%1"},{"t":"p","w":20,"h":6,"x":10,"y":5,"z":0,"I":"%2"},{"t":"p","w":20,"h":6,"x":20,"y":5,"z":1,"I":"%3"}]}}"#))
        let over = try XCTUnwrap(PaneFrames(floating, zoomed: nil, statusRows: StatusRows(above: 0, below: 0), grid: grid))
        XCTAssertEqual(over.pane(at: CGPoint(x: 250, y: 150)), second, "the Pane with z 0 lies on top where two floating Panes overlap")
        XCTAssertEqual(over.pane(at: CGPoint(x: 350, y: 150)), PaneID(rawValue: "%3"))
        XCTAssertEqual(over.pane(at: CGPoint(x: 10, y: 10)), first)
    }

    func testThePointerPicksThePaneUnderItAndNoneOnABorderOrWhereTheGeometryIsNotKnown() async throws {
        let (app, window, _, _) = try await showingTwoPanes()
        let ids = panes(app, of: window)
        app.store.pointerInTerminal = CGPoint(x: 400, y: 20)
        XCTAssertEqual(app.store.hoveredPane?.pane.id, ids[1])
        XCTAssertEqual(app.store.hoveredPane?.frame, CGRect(x: 330, y: 2, width: 312, height: 384))
        app.store.pointerInTerminal = CGPoint(x: 326, y: 20)
        XCTAssertNil(app.store.hoveredPane, "the border between the Panes showed controls")
        app.store.pointerInTerminal = CGPoint(x: 10, y: 20)
        XCTAssertEqual(app.store.hoveredPane?.pane.id, ids[0])
        app.store.toggleGitView()
        XCTAssertNil(app.store.hoveredPane, "controls showed over the Git View")
        app.store.toggleGitView()
        try app.tmux.setLayout(window, "0000,100x30,0,0,\(ids[0].dropFirst())")
        await app.until("controls showed on a Window that is not the Terminal's size") { app.store.hoveredPane == nil }
    }

    func testZoomAndSplitActOnThePaneOfTheControlThatIsNotActive() async throws {
        let (app, window, active, other) = try await showingTwoPanes()
        app.store.run(.zoom, on: other)
        await app.until("no Zoom: \(app.link.commands)") { app.link.commands.contains(.resizePane(target: other.id, by: .zoom)) }
        app.store.run(.splitRight, on: other)
        await app.until("no split: \(app.link.commands)") { self.panes(app, of: window).count == 3 }
        XCTAssertTrue(app.link.commands.contains(.splitPane(target: other.id, side: .right, full: nil)))
        app.store.run(.splitDown, on: other)
        await app.until("no split: \(app.link.commands)") { self.panes(app, of: window).count == 4 }
        XCTAssertFalse(app.link.commands.contains { if case .splitPane(active.id, _, _, _) = $0 { true } else { false } })
    }

    func testTheChatViewControlOfAPaneThatIsNotActiveMakesItActiveAndShowsItsChatView() async throws {
        let (app, _, _, other) = try await showingTwoPanes()
        try app.tmux.start("sleep", in: other.id)
        try app.tmux.setPaneOption(other.id, "@muxify_agent", "claude")
        try app.tmux.setPaneOption(other.id, "@muxify_agent_status", "done")
        try app.tmux.setPaneOption(other.id, "@muxify_agent_conversation", "c-1")
        await app.until("the Pane does not offer the Chat View") {
            app.store.panes.first { $0.id == other.id }.map { app.store.paneControls(of: $0).contains(.chatView) } == true
        }
        app.store.run(.chatView, on: try XCTUnwrap(app.store.panes.first { $0.id == other.id }))
        await app.until("the Chat View of the Pane does not show") { app.store.chatPane?.id == other.id }
    }

    func testCloseStopsAnIdleShellBesideOtherPanesAtOnce() async throws {
        let (app, window, active, other) = try await showingTwoPanes()
        app.store.run(.close, on: other)
        await app.sent(1)
        XCTAssertFalse(app.palette.isOpen, "Close asked about an idle shell")
        XCTAssertEqual(panes(app, of: window), [active.id])
    }

    func testCloseAsksBeforeItStopsAProgram() async throws {
        let (app, window, _, other) = try await showingTwoPanes()
        try app.tmux.start("vim", in: other.id)
        await app.until("the store did not read the program") { app.store.panes.first { $0.id == other.id }?.command == "vim" }
        app.store.run(.close, on: try XCTUnwrap(app.store.panes.first { $0.id == other.id }))
        await confirmStep(in: app, note: "This stops every process in the Pane.")
        XCTAssertTrue(app.sentNothing)
        XCTAssertEqual(panes(app, of: window).count, 2)
        app.palette.confirm()
        await app.sent(1)
        XCTAssertFalse(panes(app, of: window).contains(other.id))
    }

    func testCloseAsksWhenTheHostFindsAScriptUnderTheNameOfAShell() async throws {
        let (app, window, _, other) = try await showingTwoPanes()
        app.link.commandLines[other.id] = "bash deploy.sh"
        app.store.run(.close, on: other)
        await confirmStep(in: app, note: "bash deploy.sh runs in the Pane. This stops every process in the Pane.")
        XCTAssertEqual(panes(app, of: window).count, 2, "the script stopped without a question")
        app.palette.confirm()
        await app.until("the Pane did not close") { !self.panes(app, of: window).contains(other.id) }
    }

    func testCloseOfTheLastPaneAsksAndSaysThatTheWindowCloses() async throws {
        let app = try AppHarness(self)
        try app.session("base")
        let window = try app.session("work")
        try await app.show(window)
        app.palette.run("Close Pane")
        await confirmStep(in: app, note: "This stops every process in the Pane. It is the last Pane, so the Window closes too.")
        XCTAssertTrue(app.sentNothing)
        app.palette.confirm()
        await app.sent(1)
        XCTAssertFalse(app.tmux.windows.contains { $0.id == window })
    }

    func testCloseAsksBeforeItStopsAnAgent() async throws {
        let (app, window, _, other) = try await showingTwoPanes()
        try app.tmux.start("claude", in: other.id)
        try app.tmux.setPaneOption(other.id, "@muxify_agent", "claude")
        await app.until("the store did not read the Agent") { app.store.panes.first { $0.id == other.id }?.agent == "claude" }
        app.store.run(.close, on: try XCTUnwrap(app.store.panes.first { $0.id == other.id }))
        await confirmStep(in: app, note: "This stops every process in the Pane.")
        XCTAssertTrue(app.sentNothing)
        XCTAssertEqual(panes(app, of: window).count, 2)
    }

    func testCloseAsksWhenAnotherPaneCameSinceTheAppReadThem() async throws {
        let (app, window, _, other) = try await showingTwoPanes()
        try app.tmux.splitWindow(window)
        app.store.run(.close, on: other)
        await confirmStep(in: app, note: "This stops every process in the Pane.")
        XCTAssertEqual(panes(app, of: window).count, 3, "Close stopped a Pane of Panes that the user had not seen")
    }

    func testCloseOfAPaneThatIsGoneStopsNothing() async throws {
        let (app, window, active, other) = try await showingTwoPanes()
        try app.tmux.splitWindow(window)
        try app.tmux.killPane(other.id)
        app.store.run(.close, on: other)
        await app.sent(1)
        XCTAssertEqual(panes(app, of: window).count, 2)
        XCTAssertTrue(panes(app, of: window).contains(active.id))
    }

    func testAHostThatCannotCloseAPaneOffersNoClose() async throws {
        let (app, _, _, other) = try await showingTwoPanes()
        app.link.features.remove(.closePane)
        XCTAssertEqual(app.store.paneControls(of: other), [.zoom, .splitRight, .splitDown])
        XCTAssertFalse(app.palette.offers("Close Pane"))
    }
}
