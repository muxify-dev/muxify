import AppKit
import GhosttyKit
import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// What a native Pane shows after its size changed, against what tmux has of it: a throwaway tmux server with real Surfaces.
final class PaneResizeTests: NativePanesTestCase {
    private var directory: URL!
    private var server: TmuxServer!

    override func setUp() async throws {
        try await super.setUp()
        _ = try requireTmux()
        // A short path: a socket path must fit in 104 bytes.
        directory = URL(fileURLWithPath: "/tmp/mxrs-" + UUID().uuidString.prefix(8), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        server = TmuxServer(socketPath: directory.appendingPathComponent("s").path, configPath: "/dev/null")
    }

    override func tearDown() async throws {
        try await super.tearDown()
        if let server, let actual = try? server.run(["display-message", "-p", "#{socket_path}"]),
           actual.trimmingCharacters(in: .whitespacesAndNewlines) == server.socketPath {
            _ = try? server.run(["kill-server"])
        }
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    /// Prints long lines, and then draws a box again and again from the line where it began, by the size it has at that
    /// moment, as Claude Code does. It ends its drawing when `stop` exists.
    private static let redraws = """
    import os, sys, time
    print("\\n".join(f"{n} " + "word " * (n % 60) for n in range(80)))
    drawn = 0
    log = open("drawn", "wb", buffering=0)
    step = 0
    while True:
        last = os.path.exists("stop")
        size = os.get_terminal_size()
        lines = ["+" + "-" * (size.columns - 2) + "+", "| step %d" % step, "x" * (size.columns - 1), "> "]
        up = "\\033[%dA" % (drawn - 1) if drawn else ""
        sys.stdout.write("\\r" + up + "\\033[J" + "\\r\\n".join(lines))
        sys.stdout.flush()
        log.write(b".")
        drawn, step = len(lines), step + 1
        if last: break
        time.sleep(0.003)
    open("stopped", "w").close()
    time.sleep(1000)
    """

    func testAPaneShowsWhatTmuxHasAfterResizesWhileItsProgramDraws() async throws {
        let window = try await drawing(beside: "seq -s ' ' 1 900; exec cat")
        var random = SystemRandomNumberGenerator()
        for _ in 0..<25 {
            panes.setFrameSize(NSSize(width: .random(in: 300...800, using: &random), height: .random(in: 120...500, using: &random)))
            await drawSome(&random)
        }
        try await stopDrawing()
        try await expectWhatTmuxHas(in: window, ["the program that draws", "the long line"])
    }

    func testThePanesLeftShowWhatTmuxHasAfterOthersAreRemoved() async throws {
        let window = try await drawing(beside: "seq -s ' ' 1 900; exec cat")
        var random = SystemRandomNumberGenerator()
        for step in 0..<12 {
            let split = step % 2 == 0 ? "-h" : "-v"
            let new = try value(["split-window", split, "-P", "-F", "#{pane_id}", "-t", "\(window.rawValue).\(step / 2 % 2)", "exec cat"])
            await drawSome(&random)
            _ = try server.run(["kill-pane", "-t", new])
            await drawSome(&random)
        }
        try await stopDrawing()
        await eventually("the removed Panes stayed") { self.surfaces.count == 2 }
        try await expectWhatTmuxHas(in: window, ["the program that draws", "the long line"])
    }

    /// Shows a Window whose left Pane draws all the time, with `command` in the right one.
    private func drawing(beside command: String) async throws -> WindowID {
        try Data(Self.redraws.utf8).write(to: directory.appendingPathComponent("draw.py"))
        let window = try XCTUnwrap(WindowID(rawValue: try value(["new-session", "-d", "-x", "80", "-y", "24", "-c", directory.path,
                                                                "-P", "-F", "#{window_id}", "exec python3 draw.py"])))
        _ = try server.run(["split-window", "-h", "-c", directory.path, "-t", window.rawValue, command])
        try show(TmuxPaneSource(invocation: server.invocation), window: window)
        await eventually("no Panes") { self.surfaces.count == 2 && self.screen(self.surfaces[0]).contains("step") }
        return window
    }

    /// Waits for some more drawings, so that the next size comes between any two of them, or in one.
    private func drawSome(_ random: inout SystemRandomNumberGenerator) async {
        let enough = drawings + .random(in: 0...6, using: &random)
        await eventually("the program does not draw") { self.drawings >= enough }
    }

    /// The program adds a byte to this file with each drawing.
    private var drawings: Int { (try? Data(contentsOf: directory.appendingPathComponent("drawn")).count) ?? 0 }

    private func stopDrawing() async throws {
        FileManager.default.createFile(atPath: directory.appendingPathComponent("stop").path, contents: nil)
        await eventually("the program did not stop") {
            FileManager.default.fileExists(atPath: self.directory.appendingPathComponent("stopped").path)
        }
    }

    private func expectWhatTmuxHas(in window: WindowID, _ names: [String]) async throws {
        for (index, name) in names.enumerated() {
            var shown = "", had = ""
            try await eventually("\(name)\n--- the Pane shows\n\(shown)\n--- tmux has\n\(had)") {
                shown = self.rows(of: self.surfaces[index])
                had = Self.trimmed(try self.server.run(["capture-pane", "-p", "-t", "\(window.rawValue).\(index)"]))
                return shown == had
            }
        }
    }

    private func value(_ arguments: [String]) throws -> String {
        try server.run(arguments).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Each row by itself: `screen` joins a row to the next one where Ghostty has it as wrapped, and tmux can differ on that.
    private func rows(of view: TerminalSurfaceView) -> String {
        guard let surface = view.surface, let grid = view.grid else { return "" }
        return Self.trimmed((0..<grid.rows).map { row in
            func point(_ x: Int) -> ghostty_point_s {
                ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_EXACT, x: UInt32(x), y: UInt32(row))
            }
            var text = ghostty_text_s()
            guard ghostty_surface_read_text(surface, ghostty_selection_s(top_left: point(0), bottom_right: point(grid.columns - 1),
                                                                         rectangle: false), &text) else { return "" }
            defer { ghostty_surface_free_text(surface, &text) }
            return text.text.map { String(decoding: UnsafeRawBufferPointer(start: $0, count: Int(text.text_len)), as: UTF8.self) } ?? ""
        }.joined(separator: "\n"))
    }

    /// Without the empty cells after each line, and the empty lines after the last one.
    private static func trimmed(_ screen: String) -> String {
        var lines = screen.components(separatedBy: "\n").map { $0.replacing(/\s+$/, with: "") }
        while lines.last == "" { lines.removeLast() }
        return lines.joined(separator: "\n")
    }
}
