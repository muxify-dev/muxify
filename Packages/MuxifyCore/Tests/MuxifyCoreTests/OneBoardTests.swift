import XCTest
@testable import MuxifyCore

/// The one Board of several Environments (ADR 0141), as the phone lists it (phone ADR 0082).
final class OneBoardTests: XCTestCase {
    private struct Card: Equatable {
        let id: String
        let key: SortKey
    }

    private func card(_ id: String, _ key: String) -> Card { Card(id: id, key: SortKey(key)!) }

    private func part(pinned: [Card] = [], above: [Card], below: [Card] = [], keyed: Bool = true) -> OneBoard<Card>.Part {
        .init(cut: BenchLineCut(pinned: pinned, above: above, below: below, line: nil), isKeyed: keyed)
    }

    private func names(_ parts: [OneBoard<Card>.Part]) -> [[String]] {
        let cut = OneBoard(parts, place: \.key, id: \.id).cut
        return [cut.pinned, cut.above, cut.below].map { $0.map { "\($0.part):\($0.card.id)" } }
    }

    func testTheCardsOfTwoEnvironmentsSortByKeyInEachGroupAndEachLineCutsOnlyItsOwnCards() {
        let local = part(pinned: [card("p", "1")], above: [card("a", "2"), card("c", "4")], below: [card("x", "5")])
        let host = part(pinned: [card("q", "0V")], above: [card("b", "3"), card("d", "6")], below: [card("y", "3V")])
        XCTAssertEqual(names([local, host]), [["1:q", "0:p"], ["0:a", "1:b", "0:c", "1:d"], ["1:y", "0:x"]],
                       "Pinned first, then every card above its own line by key, then the Bench by key")
    }

    func testATieGoesToTheEnvironmentThenToTheCard() {
        let local = part(above: [card("b", "2"), card("a", "2")])
        let host = part(above: [card("a", "2")])
        XCTAssertEqual(names([host, local])[1], ["0:a", "1:a", "1:b"], "the first Environment wins a tie, then the card's id")
    }

    func testAnEnvironmentWithoutKeysIsOneBlockAtTheEndOfEachGroupInItsOwnOrder() {
        let keyed = part(pinned: [card("p", "5")], above: [card("a", "2"), card("b", "8")], below: [card("x", "9")])
        let old = part(pinned: [card("r", "1")], above: [card("z", "1"), card("m", "0V")], below: [card("w", "1")], keyed: false)
        XCTAssertEqual(names([old, keyed]), [["1:p", "0:r"], ["1:a", "1:b", "0:z", "0:m"], ["1:x", "0:w"]])
    }
}
