import AppKit
import GhosttyKit
import MuxifyTestSupport
import XCTest
@testable import MuxifyCore

/// Runs real Ghostty Surfaces, on no screen: `.app` ones, and a `.program` one beside them.
@MainActor
final class TerminalSurfaceIOTests: XCTestCase {
    private let delegate = SurfaceDelegate()
    private var directory: URL!
    private var views: [TerminalSurfaceView] = []

    override func setUp() async throws {
        _ = NSApplication.shared
        GhosttyRuntime.shared.start(ghosttyConfigFile: nil, theme: nil)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("surface-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        views.forEach { $0.close() }
        views = []
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    override class func tearDown() {
        MainActor.assumeIsolated { GhosttyRuntime.shared.stop() }
        super.tearDown()
    }

    func testTheSameBytesGiveTheSameScreenFromAProgramAndFromTheApp() async throws {
        let text = "\u{1b}cfirst\r\n\u{1b}[41mred\u{1b}[0m and ünïcode 漢字\r\n\tafter a tab\r\n"
            + String(repeating: "wrapped ", count: 40) + "\u{1b}[10;5Hthere\u{1b}[3;3H"
        let (program, app) = try await bothShow(Data(text.utf8))
        XCTAssertEqual(screen(app), screen(program))
        XCTAssertEqual(cursor(app), cursor(program))
        XCTAssertTrue(screen(app).contains("and ünïcode 漢字"), screen(app))
    }

    func testAPanesScreenGivesItsModesAlternateScreenAndCursor() async throws {
        let state = "history_size=1 alternate_on=1 alternate_saved_x=2 alternate_saved_y=1 cursor_x=4 cursor_y=3 "
            + "cursor_flag=1 pane_height=20 wrap_flag=1 keypad_cursor_flag=1"
        func lines(_ text: String...) -> [Data] { text.map { Data($0.utf8) } }
        let bytes = PaneScreen(state: state, history: lines("scrolled"), visible: lines("alternate one", "two"),
                               saved: lines("normal one", "normal two"), pending: []).bytes
        var input = Data()
        let (program, app) = try await bothShow(bytes) { input.append($0) }
        XCTAssertEqual(screen(app), screen(program))
        XCTAssertEqual(cursor(app), cursor(program))
        XCTAssertTrue(screen(app).contains("alternate one\ntwo"), screen(app))
        XCTAssertFalse(screen(app).contains("normal"), screen(app))

        // Cursor keys are in application mode.
        press(app, keyCode: 126, characters: "\u{F700}", modifiers: [.function, .numericPad])
        await eventually("no arrow: \(input.debugDescription)") { text(input).contains("\u{1b}OA") }
        app.write(Data("\u{1b}[?1049l".utf8))
        await eventually("no normal screen") { self.screen(app).contains("normal one\nnormal two") }
    }

    func testARevealedPaneGetsFocusOnlyWhenTheWindowSelectsIt() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = try XCTUnwrap(window.contentView)
        var input = Data()
        let other = try surface(.app { _ in })
        host.addSubview(other)
        XCTAssertTrue(window.makeFirstResponder(other))
        let pane = try surface(.app { input.append($0) })
        host.addSubview(pane)
        pane.isHidden = true
        pane.isHidden = false
        pane.write(Data("\u{1b}[?1004h\u{1b}[6n".utf8))
        await eventually("no cursor report") { text(input).hasSuffix("R") }
        for visit in 1...2 {
            if visit == 2 {
                pane.removeFromSuperview()
                host.addSubview(pane)
            }
            input = Data()
            XCTAssertTrue(window.makeFirstResponder(pane))
            XCTAssertTrue(window.makeFirstResponder(other))
            await eventually("wrong focus on visit \(visit): \(text(input))") {
                text(input) == "\u{1b}[I\u{1b}[O"
            }
        }
    }

    func testTypedTextKeysPasteMouseFocusAndAnswersReachOnInput() async throws {
        var input = Data()
        let view = try surface(.app { input.append($0) })
        view.write(Data("\u{1b}[6n".utf8))
        await eventually("no answer to the query: \(text(input))") { text(input) == "\u{1b}[1;1R" }

        input = Data()
        press(view, keyCode: 0, characters: "a")
        press(view, keyCode: 126, characters: "\u{F700}", modifiers: [.function, .numericPad])
        await eventually("no typed text and arrow: \(text(input))") { text(input) == "a\u{1b}[A" }

        view.write(Data("\u{1b}[?2004h\u{1b}[?1004h\u{1b}[?1000h\u{1b}[?1006h\u{1b}[6n".utf8))
        await eventually("the modes are not set: \(text(input))") { text(input).hasSuffix("R") }
        input = Data()
        view.insertText("pasted", replacementRange: NSRange(location: NSNotFound, length: 0))
        await eventually("no paste: \(text(input))") { text(input).contains("\u{1b}[200~pasted\u{1b}[201~") }
        _ = view.resignFirstResponder()
        _ = view.becomeFirstResponder()
        await eventually("no focus reports: \(text(input))") { text(input).contains("\u{1b}[O\u{1b}[I") }
        let click = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: NSPoint(x: 5, y: view.bounds.height - 5), modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        view.mouseDown(with: click)
        await eventually("no mouse report: \(text(input))") { text(input).contains("\u{1b}[<0;1;1M") }
    }

    func testAResizeReachesTheSurfacesGrid() async throws {
        var input = Data()
        let view = try surface(.app { input.append($0) })
        let wide = try XCTUnwrap(view.grid).columns
        view.setFrameSize(NSSize(width: 300, height: 200))
        let narrow = try XCTUnwrap(view.grid).columns
        XCTAssertLessThan(narrow, wide)
        // The terminal takes the size on the Surface's IO thread, so the test asks until it answers with it: the
        // cursor goes as far right as it can, and then says where it is.
        await eventually("the terminal did not take \(narrow) columns: \(text(input))") {
            view.write(Data("\u{1b}[999C\u{1b}[6n".utf8))
            return text(input).hasSuffix(";\(narrow)R")
        }
    }

    func testTwoSurfacesEachShowAndAnswerTheirOwnBytes() async throws {
        var first = Data(), second = Data()
        let one = try surface(.app { first.append($0) }), two = try surface(.app { second.append($0) })
        one.write(Data("one ".utf8))
        two.write(Data("\r\ntwo ".utf8))
        one.write(Data("more\u{1b}[6n".utf8))
        two.write(Data("more\u{1b}[6n".utf8))
        await eventually("no answers") { text(first) == "\u{1b}[1;9R" && text(second) == "\u{1b}[2;9R" }
        XCTAssertEqual([screen(one), screen(two)], ["one more", "\ntwo more"])
    }

    /// Each title is a message that only the main thread takes, and the app's mailbox holds 64.
    func testAWriteOfMoreMessagesThanTheAppsMailboxHoldsReturns() async throws {
        let view = try surface(.app { _ in })
        let titles = String(repeating: "\u{1b}]0;title\u{7}", count: 200_000)
        XCTAssertGreaterThan(titles.utf8.count, SurfaceBytes.backlogLimit)
        view.write(Data((titles + "after").utf8))
        await eventually("not all was read: \(screen(view))") { self.screen(view) == "after" }
    }

    func testClosingWhileBytesStillComeEndsTheSurface() throws {
        let flood = Data(String(repeating: "\u{1b}]0;t\u{7}a line of output\r\n", count: 100_000).utf8)
        for round in 0..<20 {
            var view: TerminalSurfaceView? = try XCTUnwrap(TerminalSurfaceView(io: .app { _ in }, delegate: delegate))
            view?.write(flood)
            // Both ways to the end: `close()`, and the last reference.
            if round.isMultiple(of: 2) {
                view?.close()
                XCTAssertNil(view?.surface)
                view?.write(flood)
            }
            view = nil
        }
        GhosttyRuntime.shared.tick()
    }

    // MARK: Helpers

    /// With no `size` it keeps the grid it was made with. A new size reaches the terminal later, on the Surface's IO
    /// thread, so bytes written at once are read at the old size.
    private func surface(_ io: SurfaceIO, size: NSSize? = NSSize(width: 900, height: 600)) throws -> TerminalSurfaceView {
        let view = try XCTUnwrap(TerminalSurfaceView(io: io, delegate: delegate))
        if let size { view.setFrameSize(size) }
        views.append(view)
        return view
    }

    /// A Surface whose program prints `bytes`, and one that gets them from the test, when both show them.
    private func bothShow(_ bytes: Data, onInput: @escaping (Data) -> Void = { _ in }) async throws
        -> (program: TerminalSurfaceView, app: TerminalSurfaceView) {
        let file = directory.appendingPathComponent("bytes")
        // The answer to the query after them is the sign that a Surface read all.
        try (bytes + Data("\u{1b}[6n".utf8)).write(to: file)
        var answered = false
        let answer = directory.appendingPathComponent("answered")
        let script = directory.appendingPathComponent("program")
        try "stty raw -echo; cat '\(file.path)'; dd bs=1 count=1 of='\(answer.path)' 2>/dev/null; exec sleep 100\n"
            .write(to: script, atomically: true, encoding: .utf8)
        let program = try surface(.program(command: "/bin/sh '\(script.path)'", workingDirectory: nil),
                                  size: nil)
        let app = try surface(.app { data in
            answered = true
            onInput(data)
        }, size: nil)
        app.write(bytes + Data("\u{1b}[6n".utf8))
        await eventually("the program's Surface did not read all") {
            (try? Data(contentsOf: answer))?.isEmpty == false
        }
        await eventually("the app's Surface did not read all") { answered }
        return (program, app)
    }

    private func press(_ view: TerminalSurfaceView, keyCode: UInt16, characters: String,
                       modifiers: NSEvent.ModifierFlags = []) {
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 1, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)
        else { return XCTFail("no event") }
        view.keyDown(with: event)
    }

    /// The text of the rows on the screen, without the empty ones at the end.
    private func screen(_ view: TerminalSurfaceView) -> String {
        guard let surface = view.surface else { return "" }
        let selection = ghostty_selection_s(
            top_left: ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0),
            bottom_right: ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0),
            rectangle: false)
        var text = ghostty_text_s()
        guard ghostty_surface_read_text(surface, selection, &text) else { return "" }
        defer { ghostty_surface_free_text(surface, &text) }
        let read = text.text.map { String(decoding: Data(bytes: $0, count: Int(text.text_len)), as: UTF8.self) } ?? ""
        return String(read.reversed().drop(while: \.isWhitespace).reversed())
    }

    private func cursor(_ view: TerminalSurfaceView) -> [Double] {
        guard let surface = view.surface else { return [] }
        var x = 0.0, y = 0.0, width = 0.0, height = 0.0
        ghostty_surface_ime_point(surface, &x, &y, &width, &height)
        return [x, y]
    }
}

private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

private final class SurfaceDelegate: GhosttyRuntimeDelegate {
    func ghosttyOpenURL(_ url: URL) {}
    func ghosttyNewTab() {}
    func ghosttyNewWindow() {}
    func ghosttyNewSplit(_ direction: ghostty_action_split_direction_e) {}
    func ghosttyGotoSplit(_ direction: ghostty_action_goto_split_e) {}
    func ghosttyToggleSplitZoom() {}
    func ghosttyStartSearch() {}
    func ghosttyEqualizeSplits() {}
    func ghosttyGotoTab(_ tab: Int32) {}
    func ghosttySurfaceClosed(_ view: TerminalSurfaceView) {}
    func ghosttyThemeChanged(_ theme: TerminalTheme) {}
    func ghosttyReloadConfig() {}
}
