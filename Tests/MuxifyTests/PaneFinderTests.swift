import XCTest
@testable import Muxify
@testable import MuxifyCore

@MainActor
final class PaneFinderTests: XCTestCase {
    /// Done leaves copy mode in the Pane that the search ran in, which also takes the find colours off it
    /// (PaneSearchTests proves that tmux does so for `cancelFind`).
    func testCloseCancelsTheFindInThePaneThatTheSearchRanIn() {
        let finder = PaneFinder()
        var sent: [ViewCommand] = []
        finder.windowID = { "@1" }
        finder.view = { command, completion in
            sent.append(command)
            // The searched Pane %3 has 5 matches, the current one on line 1.
            if case .findInPane = command { completion(.success("%3 1  5 2 7\n")) }
            return true
        }
        finder.show()
        finder.findQuery = "needle"
        XCTAssertTrue(sent.contains { if case .findInPane(.query, "needle", "@1", _) = $0 { true } else { false } },
                      "the query did not search the selected Window: \(sent)")

        sent = []
        finder.close()
        XCTAssertEqual(sent, [.cancelFind(pane: "%3")], "Done did not leave copy mode in the searched Pane")
        XCTAssertFalse(finder.isShown)
    }

    /// The default `ui.find_colors` reach tmux as the match and current-match styles of the search.
    func testTheSearchUsesTheDefaultFindColorsAsTmuxStyles() {
        let store = store(on: FakeEnvironmentLink())
        XCTAssertEqual(store.paneFinder.styles(),
                       PaneSearch.Styles(match: "bg=#ffd54f,fg=#000000", current: "bg=#ff9600,fg=#000000"))
    }
}
