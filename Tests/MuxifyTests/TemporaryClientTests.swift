import IOSurface
import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// The temporary Client of native Panes, and the marker of their own Client, against a throwaway tmux server.
final class TemporaryClientTests: NativePanesTestCase {
    private var directory: URL!
    private var server: TmuxServer!
    private var source: TmuxPaneSource!
    private var window: WindowID!
    private var pane: PaneID!

    override func setUp() async throws {
        _ = try requireTmux()
        try await super.setUp()
        // A short path: a socket path must fit in 104 bytes.
        directory = URL(fileURLWithPath: "/tmp/mxtc-" + UUID().uuidString.prefix(8), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // `-S` names the server on each command line, whatever `$TMUX` says.
        server = TmuxServer(socketPath: directory.appendingPathComponent("s").path, configPath: "/dev/null")
        let id = try server.run(["new-session", "-d", "-s", "work", "-x", "80", "-y", "24", "-P", "-F", "#{window_id} #{pane_id}", "cat"])
            .split(whereSeparator: \.isWhitespace).map(String.init)
        window = try XCTUnwrap(WindowID(rawValue: id[0]))
        pane = try XCTUnwrap(PaneID(rawValue: id[1]))
        try server.run(["set-option", "-g", "status-keys", "emacs"])
    }

    override func tearDown() async throws {
        try await super.tearDown()
        if let server, let actual = try? server.run(["display-message", "-p", "#{socket_path}"]),
           actual.trimmingCharacters(in: .whitespacesAndNewlines) == server.socketPath {
            _ = try? server.run(["kill-server"])
        }
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func attach(marker: String? = nil, scheduler: any Scheduler = SystemScheduler.shared) async throws {
        source = TmuxPaneSource(invocation: server.invocation, marker: marker)
        try show(source, window: window, scheduler: scheduler)
        await eventually("no Pane") { !self.surfaces.isEmpty && self.source.clientName != nil }
    }

    /// Types `F5`, which `command` is bound to, and waits for the temporary Client.
    private func open(_ command: [String], scheduler: any Scheduler = SystemScheduler.shared) async throws -> TerminalSurfaceView {
        try server.run(["bind-key", "-n", "F5"] + command)
        try await attach(scheduler: scheduler)
        // The source reads the bindings before it shows the Window.
        press(surfaces[0], keyCode: 96, characters: "\u{F708}", modifiers: [.function])
        await eventually("no temporary Client") { self.panes.screen != nil }
        return try XCTUnwrap(panes.screen?.view)
    }

    private var clients: Int { (try? server.run(["list-clients", "-F", "#{client_name}"]).split(separator: "\n").count) ?? 0 }

    private func waitForTheEnd(_ message: String) async {
        await eventually("\(message): \(clients) Clients") { self.panes.screen == nil && self.clients == 1 }
    }

    private var paneText: String { (try? server.run(["capture-pane", "-p", "-t", pane.rawValue])) ?? "" }

    private func option(_ name: String) throws -> String {
        try server.run(["show-option", "-gqv", name]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func testAQuestionEndsTheClientOnEitherAnswerAndRunsOnYes() async throws {
        let view = try await open(["confirm-before", "-p", "really?", "set-option -g @done 1"])
        await eventually("no question: \(screen(view))") { self.screen(view).contains("really?") }
        press(view, keyCode: 45, characters: "n")
        await waitForTheEnd("the no left the Client")
        XCTAssertEqual(try option("@done"), "")

        press(surfaces[0], keyCode: 96, characters: "\u{F708}", modifiers: [.function])
        await eventually("no second Client") { self.panes.screen != nil }
        let second = try XCTUnwrap(panes.screen?.view)
        await eventually("no question") { self.screen(second).contains("really?") }
        press(second, keyCode: 16, characters: "y")
        await waitForTheEnd("the yes left the Client")
        XCTAssertEqual(try option("@done"), "1")
    }

    func testAPromptEndsTheClientWhenItIsCancelled() async throws {
        let view = try await open(["command-prompt", "-p", "name", "set-option -g @done '%%'"])
        await eventually("no prompt: \(screen(view))") { self.screen(view).contains("name") }

        // Not Escape: tmux can read its one byte as the start of an answer that the Surface writes just after it.
        press(view, keyCode: 8, characters: "\u{3}", modifiers: [.control])

        await waitForTheEnd("the cancelled prompt left the Client")
    }

    func testAPopupEndsTheClientWithItsProgram() async throws {
        let view = try await open(["display-popup", "-E", "printf 'in the popup'; read line"])
        await eventually("no popup: \(screen(view))") { self.screen(view).contains("in the popup") }

        press(view, keyCode: 36, characters: "\r")

        await waitForTheEnd("the closed popup left the Client")
    }

    func testAMenuEndsTheClientOnceItCloses() async throws {
        let view = try await open(["display-menu", "-T", "choices", "first", "f", "set-option -g @done 1"])
        await eventually("no menu: \(screen(view))") { self.screen(view).contains("choices") }

        press(view, keyCode: 3, characters: "f")

        await waitForTheEnd("the closed menu left the Client")
        XCTAssertEqual(try option("@done"), "1")
    }

    func testAMenuKeepsTheStylesOfItsTexts() async throws {
        let view = try await open(["display-menu", "-T", "#[align=centre]styled #{session_name}", "Go #[underscore]there", "g",
                                   "set-option -g @done 1"])
        await eventually("no menu: \(screen(view))") { self.screen(view).contains("styled work") }
        XCTAssertTrue(screen(view).contains("Go there"), screen(view))
        XCTAssertFalse(screen(view).contains("#["), screen(view))

        press(view, keyCode: 5, characters: "g")

        await waitForTheEnd("the closed menu left the Client")
    }

    /// In braces, `\;` is an argument: here of the inner `bind-key`, whose binding has two commands.
    func testAnArgumentInBracesStaysAsItIsBound() async throws {
        let file = directory.appendingPathComponent("bindings")
        try #"bind-key -n F5 confirm-before -p "really?" { bind-key -n F6 set-option -g @one 1 \; set-option -g @two 2 }"#
            .write(to: file, atomically: true, encoding: .utf8)
        try server.run(["source-file", file.path])
        try await attach()
        press(surfaces[0], keyCode: 96, characters: "\u{F708}", modifiers: [.function])
        await eventually("no temporary Client") { self.panes.screen != nil }
        let view = try XCTUnwrap(panes.screen?.view)
        await eventually("no question: \(screen(view))") { self.screen(view).contains("really?") }

        press(view, keyCode: 16, characters: "y")

        await waitForTheEnd("the yes left the Client")
        XCTAssertEqual(try option("@two"), "", "a command of the inner binding ran at once")
        // tmux 3.7 lists nothing when it gets a key.
        await eventually("no inner binding") {
            (try? self.server.run(["list-keys", "-T", "root"]))?.split(separator: "\n").contains { $0.contains(" F6 ") && $0.contains("@two") } == true
        }
    }

    func testAChooserKeepsTheClientUntilItCloses() async throws {
        let view = try await open(["choose-tree", "-Zs"])
        await eventually("no chooser") { (try? self.server.run(["display-message", "-p", "-t", self.pane.rawValue, "#{pane_mode}"]))?
            .contains("tree-mode") == true }
        XCTAssertNotNil(panes.screen)

        await eventually("no chooser on the screen: \(screen(view))") { self.screen(view).contains("work") }
        press(view, keyCode: 12, characters: "q")

        await waitForTheEnd("the closed chooser left the Client")
    }

    /// The keys of copy mode go through the Client, and the one after its end goes to the program.
    func testCopyModeShowsTheHistoryUntilItEnds() async throws {
        try server.run(["set-option", "-g", "mode-keys", "vi"])
        try server.run(["respawn-pane", "-k", "-t", pane.rawValue, "seq 1 200; exec cat"])
        await eventually("no lines") { self.paneText.contains("200") }
        let view = try await open(["copy-mode"])
        await eventually("copy mode does not show") { self.screen(view).contains("200") }

        press(view, keyCode: 5, characters: "g")
        await eventually("not the top of the history: \(screen(view))") {
            self.screen(view).split(separator: "\n").first?.split(separator: " ").first == "1"
        }
        press(view, keyCode: 12, characters: "q")
        press(view, keyCode: 7, characters: "x")

        await waitForTheEnd("the end of copy mode left the Client")
        await eventually("the key after copy mode got lost: \(paneText)") { self.paneText.contains("x") }
        XCTAssertFalse(paneText.contains("q"), paneText)
    }

    /// The Client covers every Pane, so it must not show before it has tmux's screen: an empty one is a blink.
    func testTheClientIsClearUntilItHasDrawnTheScreen() async throws {
        // The Client looks at its picture only when this clock moves.
        let scheduler = VirtualScheduler()
        let view = try await open(["copy-mode"], scheduler: scheduler)
        XCTAssertEqual(view.alphaValue, 0, "an empty Client covers the Panes")

        // The test's window is on no screen, where Ghostty stops drawing.
        view.setVisible(true)
        await eventually("no text in the picture") { view.showsText }
        // tmux can draw the Window once before it runs copy-mode, so its status line is the sign, and not "[0/0]".
        let text = screen(view).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        XCTAssertTrue(text.contains("[work]"), "a picture before tmux drew: \(text.debugDescription)")
        scheduler.advance(by: .milliseconds(10))
        XCTAssertEqual(view.alphaValue, 1, "the Client has its picture and does not show")
    }

    func testAClientThatDrawsNothingShowsAfterTheLimit() async throws {
        let scheduler = VirtualScheduler()
        let source = FakePaneSource()
        source.screenClient = ScreenClient(invocation: CommandInvocation(executable: "/bin/cat", arguments: []), takesKeys: true)
        try show(source, window: nil, scheduler: scheduler)
        source.onEvent(.screenCommand("", pane: try XCTUnwrap(PaneID(rawValue: "%1"))))
        let view = try XCTUnwrap(panes.screen?.view)

        scheduler.advance(by: TemporaryClient.textLimit - .milliseconds(100))
        XCTAssertEqual(view.alphaValue, 0)
        scheduler.advance(by: .milliseconds(200))
        XCTAssertEqual(view.alphaValue, 1)
    }

    func testAPictureOfAreasAndACursorShowsNoText() throws {
        let cell = (width: 16, height: 32)
        let area = CGRect(x: 4, y: 68, width: 796, height: 512)
        XCTAssertFalse(try picture([]).showsText(cell: cell), "an empty picture")
        XCTAssertFalse(try picture([area, CGRect(x: 4, y: 4, width: 16, height: 32)]).showsText(cell: cell), "a block cursor")
        let hollow = [CGRect(x: 500, y: 4, width: 2, height: 32), CGRect(x: 514, y: 4, width: 2, height: 32)]
        XCTAssertFalse(try picture([area] + hollow).showsText(cell: cell), "the cursor without Focus")
        // As short as "[0/0]", which copy mode draws over an empty Pane.
        let glyphs = (0..<5).map { CGRect(x: 720 + $0 * 16, y: 8, width: 4, height: 24) }
        XCTAssertTrue(try picture([area] + glyphs).showsText(cell: cell), "five characters")
    }

    /// A picture of 800x640 pixels in one colour, with `areas` in another.
    private func picture(_ areas: [CGRect]) throws -> IOSurfaceRef {
        let surface = try XCTUnwrap(IOSurfaceCreate([kIOSurfaceWidth: 800, kIOSurfaceHeight: 640, kIOSurfaceBytesPerElement: 4,
                                                     kIOSurfacePixelFormat: 0x4247_5241] as CFDictionary))
        IOSurfaceLock(surface, [], nil)
        defer { IOSurfaceUnlock(surface, [], nil) }
        for y in 0..<640 {
            for x in 0..<800 {
                let colour: UInt32 = areas.contains { $0.contains(CGPoint(x: x, y: y)) } ? 0xFF89_982E : 0xFFFC_F6E5
                IOSurfaceGetBaseAddress(surface).storeBytes(of: colour, toByteOffset: y * IOSurfaceGetBytesPerRow(surface) + x * 4, as: UInt32.self)
            }
        }
        return surface
    }

    func testTheClientFollowsTheModeOfTheActivePane() async throws {
        let other = try XCTUnwrap(PaneID(rawValue: try server.run(["split-window", "-d", "-t", pane.rawValue, "-P", "-F", "#{pane_id}", "cat"])
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        try await attach()
        try server.run(["copy-mode", "-t", pane.rawValue])
        await eventually("no Client for the mode that a script started") { self.panes.screen != nil && self.clients == 2 }

        try server.run(["select-pane", "-t", other.rawValue])
        await waitForTheEnd("the Client stayed over a Pane with no mode")
        try server.run(["select-pane", "-t", pane.rawValue])
        await eventually("no Client for the Pane that is still in the mode") { self.panes.screen != nil && self.clients == 2 }

        try server.run(["send-keys", "-t", pane.rawValue, "-X", "cancel"])
        await waitForTheEnd("the end of the mode left the Client")
    }

    func testAListOfTheKeysShowsUntilItCloses() async throws {
        // tmux 3.7 shows a list of one line as a message.
        for key in ["x", "y"] { try server.run(["bind-key", "-T", "mine", key, "display-message", "only mine"]) }
        let view = try await open(["list-keys", "-T", "mine"])
        await eventually("no list: \(screen(view))") { self.screen(view).contains("only mine") }

        press(view, keyCode: 12, characters: "q")

        await waitForTheEnd("the closed list left the Client")
    }

    /// The Surface has the last lines only, so the match in an older one shows in copy mode.
    func testFindInALongHistoryShowsTheMatchInCopyMode() async throws {
        try server.run(["set-option", "-g", "history-limit", "9000"])
        // The limit is of new Panes.
        try server.run(["split-window", "-t", pane.rawValue, "echo needle; seq 1 \(TmuxPaneSource.historyLines + 500); exec cat"])
        try server.run(["kill-pane", "-t", pane.rawValue])
        pane = try XCTUnwrap(PaneID(rawValue: try server.run(["display-message", "-p", "#{pane_id}"]).trimmingCharacters(in: .whitespacesAndNewlines)))
        await eventually("no lines") { self.paneText.contains("\(TmuxPaneSource.historyLines + 500)") }
        try await attach()
        let finder = PaneFinder()
        finder.windowID = { [window] in window?.rawValue }
        finder.surfaceSearch = { [weak self] in { self?.panes.search($0) } }
        finder.view = { [server] command, completion in
            completion(Result { try server!.run(ViewCommandExecutor.arguments(for: command)) })
            return true
        }

        finder.show()
        finder.findQuery = "needle"

        await eventually("no Client with the match") { self.panes.screen.map { self.screen($0.view).contains("needle") } == true }
        // tmux 3.4 does not count the matches.
        XCTAssertNotEqual(finder.findStatus, .notFound)
        finder.close()
        await waitForTheEnd("the end of the search left the Client")
    }

    func testACommandThatFailsLeavesNoClient() async throws {
        try server.run(["bind-key", "-n", "F5", "command-prompt", "-p", "name", "set-option -g @done '%%'"])
        try await attach()

        source.onEvent(.screenCommand("display-popup -t nowhere:9", pane: pane))

        await waitForTheEnd("the failed command left the Client")
    }

    /// The marker that the source writes over SSH names its control client, which the app and the CLI then accept.
    func testTheSourcesMarkerNamesItsControlClient() async throws {
        let marker = "@muxify_client_test"
        try await attach(marker: marker)
        await eventually("no marker") { (try? self.server.run(["show-option", "-sqv", marker]))?.isEmpty == false }

        let value = try server.run(["show-option", "-sqv", marker]).trimmingCharacters(in: .newlines)
        let clients = try server.snapshot().clients
        let named = try XCTUnwrap(ClientMarker.client(value, in: clients), "\(value) names none of \(clients)")
        XCTAssertEqual(named.tty, source.clientName)
        XCTAssertTrue(ClientMarker.isControl(value))
        XCTAssertEqual(value.components(separatedBy: Tmux.separator)[2], NSHomeDirectory())
    }
}
