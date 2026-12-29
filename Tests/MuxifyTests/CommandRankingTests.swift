import XCTest
@testable import MuxifyCore

/// The order of the Commands palette for a query, in the states that hide one Command of a pair.
final class CommandRankingTests: XCTestCase {
    /// Every panel shows, the Window is not maximized and the Board is the Sidebar mode.
    private let layout: [PaletteCommand] = [.maximize, .showSidebar, .switchToSessions, .showTerminal, .showBrowser]
    /// The current Topic is above the Bench line, and the Bench is hidden.
    private var aboveTheLine: [PaletteCommand] { layout + [.unbench, .hideBench, .unpinTopic, .markUnread] }
    /// The current Topic is first on the Bench, and the Bench shows.
    private var onTheBench: [PaletteCommand] { layout + [.bench, .showBench, .replaceFromBench, .moveBenchLineAbove, .unpinTopic, .markUnread] }
    private var pinned: [PaletteCommand] {
        layout + [.unbench, .bench, .hideBench, .pinTopic, .moveBenchLineAbove, .moveBenchLineBelow, .replaceFromBench, .markUnread]
    }

    private func titles(_ query: String, hiding hidden: [PaletteCommand], runs: [PaletteCommand: Date] = [:]) -> [String] {
        list(query, hiding: hidden, runs: runs).rows.map(\.title.text)
    }

    private func list(_ query: String, hiding hidden: [PaletteCommand], runs: [PaletteCommand: Date] = [:]) -> PickList<PaletteItem> {
        let catalog = PaletteCatalog(windows: [], agents: [], now: Date(), commands: PaletteCommand.allCases.filter { !hidden.contains($0) }, commandRuns: runs)
        return catalog.list([.commands], query: query, rules: .standard)
    }

    func testTheShownCommandOfAPairAnswersToItsHiddenPartnersTitle() {
        let cases: [(state: String, hidden: [PaletteCommand], query: String, first: [String])] = [
            ("on the Bench", onTheBench, "bench",
             ["Unbench", "Hide Bench", "Raise the Bench line", "Lower the Bench line", "Move Bench Line Below", "Choose Unbenched…"]),
            ("above the line", aboveTheLine, "bench",
             ["Bench", "Show Bench", "Raise the Bench line", "Lower the Bench line", "Move Bench Line Above", "Move Bench Line Below",
              "Replace from Bench…", "Choose Unbenched…"]),
            ("above the line", aboveTheLine, "unbench", ["Bench", "Choose Unbenched…"]),
            ("Pinned", pinned, "pin", ["Unpin", "Set Topic Note…", "Clear Topic Note"]),
            ("nothing to Mark Read", layout + [.markRead, .unbench, .hideBench, .unpinTopic], "read", ["Mark Unread", "Mark All as Read"]),
            ("both Mark Read and Mark Unread show", layout + [.unbench, .hideBench, .unpinTopic], "read",
             ["Mark Read", "Mark All as Read", "Reload Config", "Reload Page", "Rename a Window…", "Mark Unread"]),
            ("on the Bench", onTheBench, "show bench", ["Hide Bench"]),
            ("on the Bench", onTheBench, "show", ["Hide Sidebar", "Hide Bench", "Hide Terminal", "Hide Browser", "Show Next Session"]),
        ]
        for (state, hidden, query, first) in cases {
            XCTAssertEqual(Array(titles(query, hiding: hidden).prefix(first.count)), first, "\"\(query)\" with the current Topic \(state)")
        }
    }

    func testARowThatMatchedOnlyItsPartnersTitleShowsNoMarks() {
        let unbench = list("bench", hiding: onTheBench).rows.first
        XCTAssertEqual(unbench?.title, .plain("Unbench"))
        XCTAssertEqual(unbench?.detail, .plain(""))
    }

    func testTheLastRunOrdersOnlyCommandsWithAnEqualScore() {
        let runs: [PaletteCommand: Date] = [.moveTopicUp: Date(timeIntervalSince1970: 2), .moveSession: Date(timeIntervalSince1970: 1)]
        XCTAssertEqual(Array(titles("move", hiding: aboveTheLine, runs: runs).prefix(4)),
                       ["Move Topic Up", "Move Session…", "Move Pane…", "Move Window…"])
        XCTAssertEqual(titles("bench", hiding: onTheBench, runs: [.chooseUnbenched: Date()]).last, "Choose Unbenched…",
                       "a recent run does not lift a weaker match")
    }

    func testPartnersArePairs() {
        for command in PaletteCommand.allCases {
            if let partner = command.partner { XCTAssertEqual(partner.partner, command, "\(command) and \(partner)") }
        }
    }
}
