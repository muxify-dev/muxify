import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// Runs the Pane source against a throwaway tmux server.
@MainActor
final class TmuxPaneSourceTests: XCTestCase {
    var directory: URL!
    var server: TmuxServer!
    var source: TmuxPaneSource!
    var events: [PaneSourceEvent] = []
    /// What the source of `makeSource` wrote to the log.
    var log: [String] = []

    override func setUp() async throws {
        _ = try requireTmux()
        // A short path: a socket path must fit in 104 bytes.
        directory = URL(fileURLWithPath: "/tmp/mxps-" + UUID().uuidString.prefix(8), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // `-S` names the server on each command line, whatever `$TMUX` says.
        server = TmuxServer(socketPath: directory.appendingPathComponent("s").path, configPath: "/dev/null")
        source = TmuxPaneSource(invocation: server.invocation)
        source.onEvent = { [unowned self] in events.append($0) }
    }

    override func tearDown() async throws {
        source?.close()
        if let server, let actual = try? server.run(["display-message", "-p", "#{socket_path}"]),
           actual.trimmingCharacters(in: .whitespacesAndNewlines) == server.socketPath {
            _ = try? server.run(["kill-server"])
        }
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    func testAShownWindowGivesItsLayoutAtTheAskedSizeThenEachPanesScreen() async throws {
        let window = try start("printf 'one\\n'; exec cat")
        let second = try split("printf '\\033[41mtwo\\033[0m\\n'; exec cat")
        let first = try pane("\(window.rawValue).0")
        try await printed("one", in: first)
        try await printed("two", in: second)
        source.show(window, columns: 100, rows: 30)
        try await eventually("no screen of both Panes") { self.screens(of: first) != [] && self.screens(of: second) != [] }

        guard case .layout(let layout, let zoomed, let active) = events.first else { return XCTFail("no layout first: \(events)") }
        XCTAssertEqual([layout.columns, layout.rows], [100, 30])
        XCTAssertEqual(layout.panes.map(\.id), [first, second])
        XCTAssertNil(zoomed)
        XCTAssertEqual(active, second)
        XCTAssertEqual(events.count, 3, "\(events)")
        XCTAssertTrue(screens(of: first)[0].contains("one"))
        XCTAssertTrue(screens(of: second)[0].contains("\u{1b}[41mtwo"))
        XCTAssertEqual(source.limits, PaneSourceLimits(version: try value("#{version}")))
    }

    func testOutputAfterTheScreenComesOnceAndInOrder() async throws {
        let window = try start("i=0; while [ $i -lt 100000 ]; do i=$((i+1)); echo line-$i; done; exec cat")
        let id = try pane(window.rawValue)
        try await eventually("the Pane did not start to print") { try self.value("#{history_size}", of: id.rawValue) != "0" }
        source.show(window, columns: 80, rows: 24)
        try await eventually("the last line did not come", timeout: 30) { self.text(of: id).contains("line-100000") }
        XCTAssertFalse(screens(of: id)[0].contains("line-100000"), "the screen was read after the Pane printed all")

        // The screen and the output after it have each line once. A line that the screen has a part of goes on in the
        // output, after the sequences that put the cursor back.
        let joined = text(of: id).replacing(/\u{1b}(\[[?0-9;]*[a-zA-Z]|c)/, with: "").filter { !$0.isNewline }
        let numbers = joined.matches(of: /line-(\d+)/).compactMap { Int($0.1) }
        XCTAssertEqual(numbers, Array((numbers.first ?? 1)...100_000))
    }

    func testASurfaceHasAllTheLinesOfAShortHistoryAndNotThoseBehindAnAlternateScreen() async throws {
        let window = try start("seq 1 100; exec cat"), short = try pane(window.rawValue)
        try server.run(["set-option", "-g", "history-limit", "9000"])
        let long = try split("seq 1 \(TmuxPaneSource.historyLines + 500); exec cat")
        let editor = try split("seq 1 100; printf '\\033[?1049hfull'; exec cat")
        let onlyEditor = try split("printf '\\033[?1049hfull'; exec cat")
        try await printed("100", in: short)
        try await printed("\(TmuxPaneSource.historyLines + 500)", in: long)
        try await printed("full", in: editor)
        try await printed("full", in: onlyEditor)
        source.show(window, columns: 80, rows: 60)
        try await eventually("no screen") { self.screens(of: onlyEditor) != [] }

        var answers: [PaneID: Bool] = [:]
        for pane in [short, long, editor, onlyEditor] { source.gaveAllLines(of: pane) { answers[pane] = $0 } }
        try await eventually("no answer") { answers.count == 4 }
        XCTAssertEqual(answers, [short: true, long: false, editor: false, onlyEditor: true])
    }

    func testAnotherSizeGivesANewLayoutAndAnotherWindowItsOwnScreens() async throws {
        let window = try start("exec sleep 1000")
        let other = try XCTUnwrap(WindowID(rawValue: try server.run(
            ["new-session", "-d", "-s", "other", "-P", "-F", "#{window_id}", "printf 'there\\n'; exec cat"])
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        let first = try pane(window.rawValue), second = try pane(other.rawValue)
        try await printed("there", in: second)
        source.show(window, columns: 80, rows: 24)
        await eventually("no screen") { !self.screens(of: first).isEmpty }
        events = []

        source.show(window, columns: 90, rows: 20)
        await eventually("tmux did not take the size") { self.lastLayout.map { [$0.layout.columns, $0.layout.rows] } == [90, 20] }
        await eventually("no screen at the new size") { !self.screens(of: first).isEmpty }

        events = []
        source.show(other, columns: 90, rows: 20)
        await eventually("no screen of the other Window") { self.text(of: second).contains("there") }
        guard case .layout(let layout, _, _) = events.first else { return XCTFail("no layout first: \(events)") }
        XCTAssertEqual(layout.panes.map(\.id), [second])
        try server.run(["send-keys", "-t", second.rawValue, "-l", "typed"])
        await eventually("no output of the other Window") { self.text(of: second).contains("typed") }
    }

    func testASplitGivesTheNewPanesScreenAndAKilledPaneLeavesTheLayout() async throws {
        let window = try start("exec sleep 1000")
        let first = try pane(window.rawValue)
        source.show(window, columns: 80, rows: 24)
        try await eventually("no screen") { !self.screens(of: first).isEmpty }
        events = []

        let second = try split("printf 'new\\n'; exec cat")
        try await eventually("no screen of the new Pane") { self.text(of: second).contains("new") }
        guard case .layout(let split, _, _) = events.first else { return XCTFail("no layout first: \(events)") }
        XCTAssertEqual(split.panes.map(\.id), [first, second])
        try await eventually("no screen of the Pane that the split made smaller") { !self.screens(of: first).isEmpty }
        try await eventually("the new Pane is not the active one") { self.lastLayout?.active == second }

        events = []
        try server.run(["select-pane", "-t", first.rawValue])
        try await eventually("the first Pane is not the active one") { self.lastLayout?.active == first }
        try server.run(["select-pane", "-t", second.rawValue])
        try await eventually("the new Pane is not the active one again") { self.lastLayout?.active == second }
        XCTAssertEqual(screens(of: first) + screens(of: second), [], "a Pane that kept its size got a second screen")

        try server.run(["resize-pane", "-Z", "-t", second.rawValue])
        try await eventually("no Zoom") { self.lastLayout?.zoomed == second }
        XCTAssertEqual(lastLayout?.layout.panes.map(\.id), [second])
        events = []
        try server.run(["resize-pane", "-Z", "-t", second.rawValue])
        try await eventually("no screen of the Pane that the Zoom hid") { !self.screens(of: first).isEmpty }

        try server.run(["kill-pane", "-t", second.rawValue])
        try await eventually("the killed Pane stayed") { self.lastLayout?.layout.panes.map(\.id) == [first] }
        XCTAssertEqual(lastLayout?.active, first)
    }

    func testAFloodPausesThePaneAndItStartsAgainFromTheNewestScreen() async throws {
        let done = directory.appendingPathComponent("done").path
        let go = directory.appendingPathComponent("go").path
        // It prints for longer than the pause limit, so that output waits longer than the limit.
        let window = try start("""
        while [ ! -e \(go) ]; do sleep 0.1; done; end=$(($(date +%s) + \(TmuxPaneSource.pauseAfterSeconds + 3))); \
        while [ $(date +%s) -lt $end ]; do yes flood | head -n 2000; done; echo NEWEST; touch \(done); exec cat
        """)
        let id = try pane(window.rawValue)
        // The app's Listener takes no output, so tmux reads on while the source is behind. With no such client tmux
        // holds the program back instead, and nothing is paused or lost.
        let listener = TmuxEvents()
        defer { listener.stop() }
        listener.start(invocation: server.invocation)
        await eventually("the Listener did not attach") { (try? self.value("#{session_attached}")) == "1" }
        var stalled = false
        source.onEvent = { [unowned self] event in
            events.append(event)
            // The app takes no more until the Pane has printed all, so tmux pauses the Pane.
            if case .output = event, !stalled {
                stalled = true
                eventually("the flood did not end", timeout: 30) { FileManager.default.fileExists(atPath: done) }
            }
        }
        source.show(window, columns: 80, rows: 24)
        await eventually("no screen") { !self.screens(of: id).isEmpty }
        XCTAssertTrue(FileManager.default.createFile(atPath: go, contents: nil))
        await eventually("no newest screen", timeout: 30) { self.screens(of: id).count > 1 && self.text(of: id).contains("NEWEST") }
    }

    /// tmux drops the output that waits for a client when the client leaves the Pane's Session. In 3.8a it then goes on
    /// from before the dropped bytes, so each new output is old text, and the newest characters come one key late.
    func testTypedTextIsNotLateAfterTheSourceLeftAPrintingPaneAndCameBack() async throws {
        let stop = directory.appendingPathComponent("stop").path
        let window = try start("yes & while [ ! -e \(stop) ]; do sleep 0.1; done; kill $!; wait; clear; printf 'quiet\\n'; exec cat")
        let other = try start("exec sleep 1000")
        let printing = try pane(window.rawValue), still = try pane(other.rawValue)
        for _ in 0..<6 {
            events = []
            source.show(window, columns: 80, rows: 24)
            await eventually("no output of the printing Pane") {
                self.events.contains { if case .output(printing, _) = $0 { true } else { false } }
            }
            events = []
            source.show(other, columns: 80, rows: 24)
            await eventually("no screen of the other Window") { !self.screens(of: still).isEmpty }
        }
        XCTAssertTrue(FileManager.default.createFile(atPath: stop, contents: nil))
        try await printed("quiet", in: printing)
        events = []
        source.show(window, columns: 80, rows: 24)
        await eventually("no screen of the Pane") { self.text(of: printing).contains("quiet") }

        for letter in ["h", "e", "l", "l", "o"] { try server.run(["send-keys", "-t", printing.rawValue, "-l", letter]) }
        try await printed("hello", in: printing)
        await eventually("tmux has the typed text, and the Surface got \(text(of: printing).suffix(40).debugDescription)") {
            self.text(of: printing).hasSuffix("hello")
        }
    }

    func testACharacterCutBetweenTwoOutputsAndASequenceCutAtTheScreenComeWhole() async throws {
        let go = directory.appendingPathComponent("go").path
        let wait = "while [ ! -e \(go)$n ]; do sleep 0.1; done"
        // The sequence is cut where the screen is read; the € is cut between two outputs.
        let window = try start("printf 'a\\033[3'; n=1; \(wait); printf '1mred\\342\\202'; n=2; \(wait); printf '\\254\\n'; exec cat")
        let id = try pane(window.rawValue)
        try await printed("a", in: id)
        source.show(window, columns: 80, rows: 24)
        try await eventually("no screen") { !self.screens(of: id).isEmpty }
        XCTAssertTrue(screens(of: id)[0].hasSuffix("\u{1b}[3"), screens(of: id)[0].debugDescription)

        XCTAssertTrue(FileManager.default.createFile(atPath: go + "1", contents: nil))
        try await eventually("no first half") { self.text(of: id).contains("1mred") }
        XCTAssertTrue(FileManager.default.createFile(atPath: go + "2", contents: nil))
        try await eventually("the character did not come whole") { self.text(of: id).contains("1mred€") }
    }

    func testATitleOfAProgramShowsNothingAlsoWhereTheScreenCutsIt() async throws {
        let go = directory.appendingPathComponent("go").path
        let wait = "while [ ! -e \(go)$n ]; do sleep 0.1; done"
        let window = try start("printf 'a\\033kcut-'; n=1; \(wait); printf 'title\\033\\\\b\\033kwhole-title\\033\\\\c\\n'; exec cat")
        let id = try pane(window.rawValue)
        try await printed("a", in: id)
        source.show(window, columns: 80, rows: 24)
        try await eventually("no screen") { !self.screens(of: id).isEmpty }
        XCTAssertTrue(FileManager.default.createFile(atPath: go + "1", contents: nil))
        try await eventually("no output") { self.text(of: id).contains("c\r\n") }
        XCTAssertFalse(text(of: id).contains("cut-"), text(of: id).debugDescription)
        XCTAssertFalse(text(of: id).contains("title"), text(of: id).debugDescription)
        try await printed("abc", in: id)
    }

    func testAProgramsModesAndItsAlternateScreenAreInTheScreen() async throws {
        let window = try start("printf 'below\\n\\033[?1049h\\033[?1000h\\033[?1006h\\033[?2004h\\033[?25labove'; exec sleep 1000")
        let id = try pane(window.rawValue)
        try await printed("above", in: id)
        source.show(window, columns: 80, rows: 24)
        try await eventually("no screen") { !self.screens(of: id).isEmpty }

        let screen = screens(of: id)[0]
        let parts = screen.components(separatedBy: "\u{1b}[?1049h")
        XCTAssertEqual(parts.count, 2, screen.debugDescription)
        XCTAssertTrue(parts[0].contains("below"))
        for part in ["above", "\u{1b}[?1000h", "\u{1b}[?1006h", "\u{1b}[?25l"] { XCTAssertTrue(parts.last!.contains(part), part.debugDescription) }
    }

    /// Each Pane prints what a counted line after the ninth request would be. A Pane with no history shows only its first
    /// line to the read of the lines above the screen, and one of the five Panes is read by that request.
    func testNoTextOfAPaneEndsTheReadOfItsScreen() async throws {
        let command = "printf 'muxify-pane-source-9\\nlast'; exec cat"
        let window = try start(command)
        for _ in 0..<4 {
            _ = try split(command)
            try server.run(["select-layout", "even-horizontal"])
        }
        let panes = try server.run(["list-panes", "-F", "#{pane_id}"]).split(separator: "\n").compactMap { PaneID(rawValue: String($0)) }
        for pane in panes { try await printed("last", in: pane) }
        source.show(window, columns: 200, rows: 24)
        for pane in panes { await eventually("no screen of \(pane.rawValue)") { self.text(of: pane).contains("last") } }
    }

    func testTheServersEndEndsTheSourceOnce() async throws {
        let window = try start("exec sleep 1000")
        source.show(window, columns: 80, rows: 24)
        try await eventually("no layout") { self.lastLayout != nil }
        try server.run(["kill-server"])
        try await eventually("no end") { self.ends.count == 1 }
        source.show(window, columns: 90, rows: 24)
        XCTAssertEqual(ends.count, 1)
    }

    func testADetachEndsTheSourceAsItEndsATerminal() async throws {
        let window = try start("exec cat")
        source.show(window, columns: 80, rows: 24)
        try await eventually("no layout") { self.lastLayout != nil }

        try server.run(["detach-client", "-s", try value("#{session_id}")])

        try await eventually("no end") { !self.ends.isEmpty }
        XCTAssertEqual(ends, [nil])
        XCTAssertEqual(try server.run(["list-clients"]), "")
    }

    /// The Panes made after the attach get the variables that `update-environment` names, as with any other terminal.
    func testTheSessionGetsTheTerminalsEnvironment() async throws {
        let window = try start("exec cat")
        try server.run(["set-option", "-g", "update-environment", "MUXIFY_TERMINAL"])
        source.show(window, columns: 80, rows: 24)
        try await eventually("no layout") { self.lastLayout != nil }

        XCTAssertEqual(try server.run(["show-environment", "MUXIFY_TERMINAL"]), "MUXIFY_TERMINAL=1\n")
    }

    func testAClientMoveBeforeTheFirstLayoutReplacesTheInitialPick() async throws {
        let first = try start("exec cat")
        source.show(nil, columns: 80, rows: 24)
        await eventually("no initial Window") { self.events.contains(.windowChanged(first)) }
        let name = try server.run(["list-clients", "-F", "#{client_name}"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let next = try start("exec cat")
        _ = try server.run(["switch-client", "-c", name, "-t", next.rawValue])
        source.show(first, columns: 80, rows: 24)
        await eventually("lost the move before the first layout") { self.events.contains(.windowChanged(next)) }
    }

    func testANewSizeDoesNotUndoAClientMoveThatTheSourceHasNotHeardOf() async throws {
        let first = try start("exec cat")
        source.show(first, columns: 80, rows: 24)
        await eventually("no layout") { self.lastLayout != nil }
        let name = try server.run(["list-clients", "-F", "#{client_name}"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let next = try start("exec cat")
        source.onEvent = { [unowned self] event in
            events.append(event)
            if case .windowChanged(let window) = event { source.show(window, columns: 90, rows: 20) }
        }

        // No await between the two: the source reads nothing of the move before the new size.
        _ = try server.run(["switch-client", "-c", name, "-t", next.rawValue])
        source.show(first, columns: 90, rows: 20)
        await eventually("the source did not follow the move") {
            self.lastLayout?.layout.panes.map(\.id) == [try? self.pane(next.rawValue)].compactMap { $0 }
        }
        XCTAssertEqual(try server.run(["list-clients", "-F", "#{window_id}"]), next.rawValue + "\n")
    }

    func testWithNoWindowTheSourceNamesTheOneThatTmuxPicksAndThenShowsIt() async throws {
        let window = try start("exec cat")
        source.show(nil, columns: 80, rows: 24)

        try await eventually("no Window") { self.events.contains(.windowChanged(window)) }
        XCTAssertNil(lastLayout)
        source.show(window, columns: 80, rows: 24)
        try await eventually("no layout") { self.lastLayout != nil }
    }

    func testAWindowThatIsNotThereEndsTheSourceWithWhatTmuxSaid() async throws {
        _ = try start("exec sleep 1000")
        source.show(try XCTUnwrap(WindowID(rawValue: "@99")), columns: 80, rows: 24)
        try await eventually("no end") { !self.ends.isEmpty }
        XCTAssertTrue(ends[0]?.contains("@99") == true, "\(ends)")
    }

    func testAClosedSourceGivesNoMoreEvents() async throws {
        let window = try start("exec cat")
        source.show(window, columns: 80, rows: 24)
        try await eventually("no layout") { self.lastLayout != nil }
        source.close()
        events = []
        try await eventually("the client stayed") { try self.value("#{session_attached}") == "0" }
        XCTAssertEqual(events, [])
    }

    func testOlderTmuxVersionsLackMore() {
        XCTAssertEqual(PaneSourceLimits(version: "3.2a"), [.noKeyTables, .noColourReports, .noFloatingPlaces, .lateKeys, .noMenus])
        XCTAssertEqual(PaneSourceLimits(version: "3.4"), [.noColourReports, .noFloatingPlaces, .lateKeys, .noMenus])
        XCTAssertEqual(PaneSourceLimits(version: "3.5a"), [.noFloatingPlaces, .lateKeys, .noMenus])
        XCTAssertEqual(PaneSourceLimits(version: "3.7c"), [.noFloatingPlaces, .lateKeys, .noMenus])
        XCTAssertEqual(PaneSourceLimits(version: "next-3.9"), [])
        XCTAssertEqual(PaneSourceLimits(version: "master"), [])
    }

    func testABackgroundIsNotSetWhileANewLineScrolls() {
        let screen = PaneScreen(state: "history_size=0", history: [],
                                visible: ["\u{1b}[48;5;9mred", "", "\u{1b}[49mplain"].map { Data($0.utf8) }, saved: [], pending: [])
        XCTAssertTrue(String(decoding: screen.bytes, as: UTF8.self)
            .contains("\u{1b}[48;5;9mred\u{1b}[49m\r\n\u{1b}[48;5;9m\u{1b}[49m\r\n\u{1b}[48;5;9m\u{1b}[49mplain"))
    }

    // MARK: -

    func start(_ command: String) throws -> WindowID {
        let id = try server.run(["new-session", "-d", "-x", "80", "-y", "24", "-P", "-F", "#{window_id}", command])
        return try XCTUnwrap(WindowID(rawValue: id.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    func split(_ command: String) throws -> PaneID {
        let id = try server.run(["split-window", "-h", "-P", "-F", "#{pane_id}", command])
        return try XCTUnwrap(PaneID(rawValue: id.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    func pane(_ target: String) throws -> PaneID {
        try XCTUnwrap(PaneID(rawValue: try value("#{pane_id}", of: target)))
    }

    func value(_ format: String, of target: String? = nil) throws -> String {
        try server.run(["display-message", "-p"] + (target.map { ["-t", $0] } ?? []) + [format])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func printed(_ text: String, in pane: PaneID) async throws {
        try await eventually("the Pane did not print \(text)") {
            try self.server.run(["capture-pane", "-p", "-t", pane.rawValue]).contains(text)
        }
    }

    func screens(of pane: PaneID) -> [String] {
        events.compactMap { if case .screen(pane, let data) = $0 { String(decoding: data, as: UTF8.self) } else { nil } }
    }

    /// What the Pane's Surface got since its last screen, that screen first. Its bytes are joined before they are read
    /// as text, as one output can end in the middle of a character.
    func text(of pane: PaneID) -> String {
        var bytes = Data()
        for event in events {
            switch event {
            case .screen(pane, let data): bytes = data
            case .output(pane, let data): bytes.append(data)
            default: break
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    var lastLayout: (layout: WindowLayout, zoomed: PaneID?, active: PaneID)? {
        events.reversed().lazy.compactMap {
            if case .layout(let layout, let zoomed, let active) = $0 { (layout, zoomed, active) } else { nil }
        }.first
    }

    var ends: [String?] {
        events.compactMap { if case .ended(let reason) = $0 { .some(reason) } else { nil } }
    }
}
