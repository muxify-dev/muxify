import MuxifyTestSupport
import XCTest
@testable import MuxifyCore

/// One Window of 160 by 40: a Pane on the left, and on the right a Pane above two. The JSON is tmux 3.8a's own; the text
/// form says the same.
final class WindowLayoutTests: XCTestCase {
    private static let nestedJSON = #"{"V":2,"L":{"t":"h","w":160,"h":40,"x":0,"y":0,"c":[{"t":"p","w":80,"h":40,"x":0,"y":0,"l":2,"i":0,"I":"%0"},{"t":"v","w":79,"h":40,"x":81,"y":0,"c":[{"t":"p","w":79,"h":20,"x":81,"y":0,"l":1,"i":1,"I":"%1"},{"t":"h","w":79,"h":19,"x":81,"y":21,"c":[{"t":"p","w":39,"h":19,"x":81,"y":21,"l":0,"i":2,"I":"%2"},{"t":"p","w":39,"h":19,"x":121,"y":21,"a":true,"i":3,"I":"%3"}]}]}]}}"#
    private static let nestedText = "0000,160x40,0,0{80x40,0,0,0,79x40,81,0[79x20,81,0,1,79x19,81,21{39x19,81,21,2,39x19,121,21,3}]}"
    private static let floatingJSON = #"{"V":2,"L":{"t":"h","w":160,"h":40,"x":0,"y":0,"c":[{"t":"p","w":80,"h":40,"x":0,"y":0,"l":3,"i":0,"I":"%0"},{"t":"v","w":79,"h":40,"x":81,"y":0,"c":[{"t":"p","w":79,"h":20,"x":81,"y":0,"l":0,"i":1,"I":"%1"},{"t":"p","w":80,"h":10,"x":4,"y":2,"a":true,"i":4,"z":0,"I":"%4"},{"t":"h","w":79,"h":19,"x":81,"y":21,"c":[{"t":"p","w":39,"h":19,"x":81,"y":21,"l":2,"i":2,"I":"%2"},{"t":"p","w":39,"h":19,"x":121,"y":21,"l":1,"i":3,"I":"%3"}]}]}]}}"#

    private func pane(_ id: String, _ left: Int, _ top: Int, _ columns: Int, _ rows: Int, floats: Bool = false) throws -> PlacedPane {
        PlacedPane(id: try XCTUnwrap(PaneID(rawValue: id)),
                   cells: CellRect(left: left, top: top, columns: columns, rows: rows), floats: floats)
    }

    func testOnePaneFillsItsWindowInBothForms() throws {
        for text in ["b25d,80x24,0,0,7", #"{"V":2,"L":{"t":"p","w":80,"h":24,"x":0,"y":0,"a":true,"i":0,"I":"%7"}}"#] {
            let layout = try XCTUnwrap(WindowLayout(text), text)
            XCTAssertEqual([layout.columns, layout.rows], [80, 24])
            XCTAssertEqual(layout.panes, [try pane("%7", 0, 0, 80, 24)])
            XCTAssertEqual(layout.borders, [])
        }
    }

    func testBothFormsPutThePanesOfNestedSplitsAtTheSamePlaces() throws {
        let layout = try XCTUnwrap(WindowLayout(Self.nestedJSON))
        XCTAssertEqual(layout.panes, [
            try pane("%0", 0, 0, 80, 40), try pane("%1", 81, 0, 79, 20), try pane("%2", 81, 21, 39, 19), try pane("%3", 121, 21, 39, 19),
        ])
        XCTAssertEqual(WindowLayout(Self.nestedText), layout)
    }

    func testABorderLiesBetweenTheTwoSidesOfEachSplit() throws {
        let layout = try XCTUnwrap(WindowLayout(Self.nestedText))
        XCTAssertEqual(Set(layout.borders), [
            PaneBorder(split: .right, cells: CellRect(left: 80, top: 0, columns: 1, rows: 40), handle: .before(try id("%0"))),
            PaneBorder(split: .down, cells: CellRect(left: 81, top: 20, columns: 79, rows: 1), handle: .before(try id("%1"))),
            PaneBorder(split: .right, cells: CellRect(left: 120, top: 21, columns: 1, rows: 19), handle: .before(try id("%2"))),
        ])
    }

    func testAFloatingPaneIsMarkedAndMovesNoBorder() throws {
        let layout = try XCTUnwrap(WindowLayout(Self.floatingJSON))
        XCTAssertEqual(layout.panes.filter(\.floats), [try pane("%4", 4, 2, 80, 10, floats: true)])
        XCTAssertEqual(layout.borders, WindowLayout(Self.nestedJSON)?.borders)
    }

    func testATextThatIsNotAWholeLayoutIsNone() {
        for text in ["", "b25d", "abcd,120x40,0,0", "67ca,80x24,0,0{40x24,0,0,1", "67ca,80x24,0,0{40x24,0,0,1]", "67ca,80x24,0,0,1}",
                     "67ca,80x24,0,0{}", "67ca,81x24,0,0{40x24,0,0,1,40x24,41,0,1}", String(Self.nestedJSON.dropLast()),
                     #"{"V":2,"L":{"t":"h","w":80,"h":24,"x":0,"y":0,"c":[]}}"#,
                     #"{"V":2,"L":{"t":"p","w":80,"h":24,"x":0,"y":0,"I":"7"}}"#] {
            XCTAssertNil(WindowLayout(text), text)
        }
    }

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

    private func id(_ text: String) throws -> PaneID { try XCTUnwrap(PaneID(rawValue: text)) }
}
