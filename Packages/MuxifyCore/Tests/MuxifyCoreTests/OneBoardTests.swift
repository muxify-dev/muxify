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

    // MARK: Move Up and Move Down across Environments

    private let fixed = SortKey.DigitSource { 1 }

    private func move(_ step: TopicCards.Step, _ id: String, of part: Int, in parts: [OneBoard<Card>.Part], line: String?) -> OneBoard<Card>.Move? {
        OneBoard(parts, place: \.key, id: \.id).move(step, of: { $0.part == part && $0.card.id == id }, lineKey: line.flatMap(SortKey.init),
                                                      digits: fixed)
    }

    private func put(_ move: OneBoard<Card>.Move?) -> SortKey? {
        if case .put(let key) = move { return key }
        return nil
    }

    func testAStepPutsTheCardBetweenTheTwoCardsOfAnyEnvironmentItGoesBetween() throws {
        let local = part(above: [card("a", "2"), card("c", "6")])
        let host = part(above: [card("b", "4"), card("d", "8")])
        let up = try XCTUnwrap(put(move(.up, "c", of: 0, in: [local, host], line: "Z")), "Move Up of c goes above the Host's b")
        XCTAssertTrue(SortKey("2")! < up && up < SortKey("4")!, "\(up) is between a and b")
        let down = try XCTUnwrap(put(move(.down, "a", of: 0, in: [local, host], line: "Z")))
        XCTAssertTrue(SortKey("4")! < down && down < SortKey("6")!, "Move Down of a goes below the Host's b, \(down)")
    }

    func testAStepNeverPutsTheCardPastItsOwnBenchLine() {
        // Local's line is at 5, the Host's at 9: the Host's 7 is above its line, but past Local's.
        let local = part(above: [card("a", "2")], below: [card("x", "6")])
        let host = part(above: [card("b", "7")])
        XCTAssertEqual(move(.down, "a", of: 0, in: [local, host], line: "5"), .bench,
                       "no key above Local's line fits below the Host's b, so the step Benches the card")
        let up = move(.up, "x", of: 0, in: [local, part(above: [card("b", "3")], below: [card("y", "5V")])], line: "5")
        let key = put(up)
        XCTAssertNotNil(key, "the Host's y is past Local's line too, so x goes above it, \(String(describing: up))")
        XCTAssertTrue(key.map { SortKey("5")! < $0 && $0 < SortKey("5V")! } ?? false, "and stays on the Bench")
        XCTAssertEqual(move(.up, "x", of: 0, in: [local, part(above: [], below: [card("y", "4")])], line: "5"), .unbench,
                       "the Host's y is above Local's line, so going above it Unbenches x")
    }

    func testTheEndsOfEachGroupAreAsOnOneEnvironment() {
        let local = part(pinned: [card("p", "1")], above: [card("a", "2")], below: [card("x", "6")])
        let parts = [local, part(above: [card("b", "3")])]
        XCTAssertEqual(move(.up, "p", of: 0, in: parts, line: "5"), .atEnd)
        XCTAssertEqual(move(.down, "p", of: 0, in: parts, line: "5"), .atEnd, "a Pinned card stays among the Pinned cards")
        XCTAssertEqual(move(.up, "a", of: 0, in: parts, line: "5"), .atEnd)
        XCTAssertEqual(move(.down, "b", of: 1, in: parts, line: nil), .bench, "the last card above the lines goes to the Bench")
        XCTAssertEqual(move(.up, "x", of: 0, in: parts, line: "5"), .unbench)
        XCTAssertEqual(move(.down, "x", of: 0, in: parts, line: "5"), .atEnd)
    }

    func testACardOfAnEnvironmentWithoutKeysIsNoNeighbourAndHasNoStep() {
        let local = part(above: [card("a", "2"), card("c", "6")])
        let old = part(above: [card("z", "4")], keyed: false)
        XCTAssertNil(move(.up, "z", of: 1, in: [local, old], line: nil), "an old Host moves its card with move_card")
        XCTAssertEqual(move(.down, "c", of: 0, in: [local, old], line: nil), .bench, "the old Host's block is no neighbour")
    }

    // MARK: A drop across Environments

    private func drop(_ id: String, of part: Int, _ drop: OneBoard<Card>.Drop, in parts: [OneBoard<Card>.Part], line: String?) -> OneBoard<Card>.Move? {
        OneBoard(parts, place: \.key, id: \.id).move(of: { $0.part == part && $0.card.id == id }, to: drop,
                                                      lineKey: line.flatMap(SortKey.init), digits: fixed)
    }

    private func at(_ id: String, of part: Int) -> (OneBoard<Card>.Entry) -> Bool { { $0.part == part && $0.card.id == id } }

    func testADropPutsTheCardBetweenItsNewNeighboursOfAnyEnvironment() throws {
        let local = part(above: [card("a", "2"), card("c", "6")])
        let host = part(above: [card("b", "4"), card("d", "8")])
        let key = try XCTUnwrap(put(drop("d", of: 1, .before(at("c", of: 0)), in: [local, host], line: "Z")))
        XCTAssertTrue(SortKey("4")! < key && key < SortKey("6")!, "\(key) is between the Host's b and the own c")
        let first = try XCTUnwrap(put(drop("c", of: 0, .before(at("a", of: 0)), in: [local, host], line: "Z")))
        XCTAssertTrue(first < SortKey("2")!, "\(first) is above every card")
    }

    func testADropNeverPutsTheCardPastItsOwnBenchLine() throws {
        // The Host's line is at 5: the own c at 6 is above the own line, but past the Host's.
        let local = part(above: [card("a", "2"), card("c", "6")])
        let host = part(above: [card("b", "4")], below: [card("y", "5V")])
        let above = try XCTUnwrap(put(drop("y", of: 1, .before(at("c", of: 0)), in: [local, host], line: "5")))
        XCTAssertTrue(SortKey("4")! < above && above < SortKey("5")!, "the Host's y stays above the Host's line: \(above)")
        let below = try XCTUnwrap(put(drop("b", of: 1, .firstBelow, in: [local, host], line: "5")))
        XCTAssertTrue(SortKey("5")! < below && below < SortKey("5V")!, "the Host's b goes first below its own line: \(below)")
        XCTAssertEqual(drop("y", of: 1, .after(at("c", of: 0)), in: [local, host], line: "5"), .unbench,
                       "after c is past the Host's line: y goes last above that line, as Unbench does")
        XCTAssertEqual(drop("y", of: 1, .lastAbove, in: [part(above: [card("a", "2")]), part(above: [card("b", "5")], below: [card("y", "6")])],
                            line: "5"), .unbench, "no key fits above the Host's line: y goes last above it, as Unbench does")
    }

    func testAPinnedCardDropsOnlyAmongThePinnedCardsAndACardWithoutKeysHasNoDrop() {
        let local = part(pinned: [card("p", "1")], above: [card("a", "2")])
        let old = part(above: [card("z", "1")], keyed: false)
        XCTAssertEqual(drop("p", of: 0, .after(at("a", of: 0)), in: [local, old], line: "Z"), .atEnd)
        XCTAssertNil(drop("z", of: 1, .before(at("a", of: 0)), in: [local, old], line: nil))
    }

    // MARK: The order hold

    private func record(_ id: String, _ key: String, title: String? = nil) -> TopicRecord {
        var record = TopicRecord(id: id, title: title ?? id, slug: id)
        record.sortKey = SortKey(key)
        return record
    }

    func testAHeldOrderKeepsTheCardsAndTheirPlacesAndTakesEverythingElseFromTheLiveContents() {
        let held = TopicContents(records: [record("a", "2"), record("b", "4"), record("gone", "6")],
                                 benchLine: BenchLinePlace(order: 5, sortKey: SortKey("5")),
                                 boardSessions: [BoardSession(id: "s", order: 3, sortKey: SortKey("3"))])
        var settled = record("gone", "6")
        settled.settledAt = "2026-12-19"
        var pinned = record("a", "1", title: "A renamed")
        pinned.isPinned = true
        let live = TopicContents(records: [pinned, record("b", "0"), record("new", "1"), settled],
                                 benchLine: BenchLinePlace(order: 1, sortKey: SortKey("1")),
                                 boardSessions: [BoardSession(id: "s", order: 9, sortKey: SortKey("9"), session: .object(["name": .string("renamed")]))])
        let shown = live.holdingOrder(of: held)
        XCTAssertEqual(shown.records.map(\.id), ["a", "b", "gone"], "a card that came waits, and a card that left stays")
        XCTAssertEqual(shown.records.map { $0.sortKey?.rawValue }, ["2", "4", "6"], "every card keeps its held key")
        XCTAssertEqual(shown.records[0].title, "A renamed", "a name applies at once")
        XCTAssertFalse(shown.records[0].isPinned, "a Pin is an order change, held too")
        XCTAssertNil(shown.records[2].settledAt, "a Settle is held too")
        XCTAssertEqual(shown.benchLine?.sortKey, SortKey("5"), "the Bench line keeps its held key")
        XCTAssertEqual(shown.boardSessions.map { $0.sortKey?.rawValue }, ["3"])
        XCTAssertEqual(shown.boardSessions[0].name, "renamed")
        XCTAssertEqual(live.holdingOrder(of: live), live, "nothing changes while nothing came")
    }
}
