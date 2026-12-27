import PaneCore
import XCTest
import TmuxPanes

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

    private func id(_ text: String) throws -> PaneID { try XCTUnwrap(PaneID(rawValue: text)) }
}
