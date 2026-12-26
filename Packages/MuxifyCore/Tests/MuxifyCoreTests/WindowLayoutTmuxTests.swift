import MuxifyTestSupport
import XCTest
@testable import MuxifyCore

final class WindowLayoutTmuxTests: XCTestCase {
    /// Each border moves alone, by the Pane that its handle names, on the installed tmux.
    func testTheHandleOfABorderMovesThatBorder() throws {
        // `a|b` over `c`, left of `d`: the first Pane at the border before `d` is `b`, whose size moves `a|b`.
        try withServer { server in
            _ = try server.run(["split-window", "-h", "exec sleep 1000"])
            _ = try server.run(["split-window", "-v", "-t", ":.0", "exec sleep 1000"])
            _ = try server.run(["split-window", "-h", "-t", ":.0", "exec sleep 1000"])
            func layout() throws -> WindowLayout {
                try XCTUnwrap(WindowLayout(try server.run(["display-message", "-p", "#{window_layout}"])
                    .trimmingCharacters(in: .whitespacesAndNewlines)))
            }
            let before = try layout()
            let border = try XCTUnwrap(before.borders.first { $0.split == .right && $0.cells.rows == before.rows })
            guard case .before(let pane) = border.handle else { return XCTFail("\(border)") }
            let columns = try XCTUnwrap(before.panes.first { $0.id == pane }).cells.columns
            _ = try server.run(["resize-pane", "-t", pane.rawValue, "-x", "\(columns + 5)"])
            XCTAssertTrue(try layout().borders.contains { $0.split == .right && $0.cells.left == border.cells.left + 5 && $0.cells.rows == before.rows })

            // The same with `d` split like the left side, so that no Pane's size moves the border.
            _ = try server.run(["split-window", "-v", "-t", ":.3", "exec sleep 1000"])
            _ = try server.run(["split-window", "-h", "-t", ":.3", "exec sleep 1000"])
            XCTAssertEqual(try layout().borders.first { $0.split == .right && $0.cells.rows == before.rows }?.handle,
                           .before(pane))
            _ = try server.run(["split-window", "-h", "-t", pane.rawValue, "exec sleep 1000"])
            let both = try layout()
            let middle = try XCTUnwrap(both.borders.first { $0.split == .right && $0.cells.rows == before.rows })
            guard case .after(let last) = middle.handle else { return XCTFail("\(middle)") }
            let width = try XCTUnwrap(both.panes.first { $0.id == last }).cells.columns
            _ = try server.run(["resize-pane", "-t", last.rawValue, "-x", "\(width - 5)"])
            XCTAssertTrue(try layout().borders.contains { $0.split == .right && $0.cells.left == middle.cells.left + 5 && $0.cells.rows == before.rows })

            _ = try server.run(["split-window", "-h", "-t", last.rawValue, "exec sleep 1000"])
            let none = try layout()
            XCTAssertNil(try XCTUnwrap(none.borders.first { $0.split == .right && $0.cells.rows == before.rows }).handle)
        }
    }

    /// The installed tmux writes the form that its version has, so this reads whichever one that is.
    func testTheInstalledTmuxHasItsPanesWhereItsLayoutSays() throws {
        try withServer { server in
            for side in ["-h", "-v", "-h"] { _ = try server.run(["split-window", side, "exec sleep 1000"]) }
            let layout = try XCTUnwrap(WindowLayout(try server.run(["display-message", "-p", "#{window_layout}"])
                .trimmingCharacters(in: .whitespacesAndNewlines)))
            let places = try server.run(["list-panes", "-F", "#{pane_id} #{pane_left} #{pane_top} #{pane_width} #{pane_height}"])
            XCTAssertEqual(layout.panes.map { pane in
                "\(pane.id.rawValue) \(pane.cells.left) \(pane.cells.top) \(pane.cells.columns) \(pane.cells.rows)"
            }, places.split(separator: "\n").map(String.init))
            XCTAssertEqual(layout.panes.count, 4)
            XCTAssertEqual(layout.borders.count, 3)
        }
    }

    /// A throwaway server with one Window of one Pane.
    private func withServer(_ body: (TmuxServer) throws -> Void) throws {
        _ = try requireTmux()
        // A short path: a socket path must fit in 104 bytes.
        let directory = URL(fileURLWithPath: "/tmp/mxwl-" + UUID().uuidString.prefix(8), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let server = TmuxServer(socketPath: directory.appendingPathComponent("layout").path, configPath: "/dev/null")
        defer {
            _ = try? server.run(["kill-server"])
            try? FileManager.default.removeItem(at: directory)
        }
        _ = try server.run(["new-session", "-d", "-x", "160", "-y", "40", "exec sleep 1000"])
        try body(server)
    }
}
