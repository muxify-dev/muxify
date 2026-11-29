import XCTest
@testable import MuxifyCore

final class TopicCardsStepTests: XCTestCase {
    private func cut(_ list: String) -> BenchLineCut<BoardCard> { SidebarNotation(list).cut }

    /// With a shown Bench, a step goes one place in the list, and the line is a neighbor like a card.
    func testEachStepGoesAsFarAsTheEndOfItsPinAndAcrossTheLine() {
        let cases: [(list: String, card: String, step: TopicCards.Step, outcome: TopicCards.Outcome, why: String)] = [
            ("a b | c", "a", .down, .reorder(.after(.topic("b"))), "above the line, a step swaps with the neighbor"),
            ("a b | c", "a", .up, .atEnd, "the first card has no Up"),
            ("a b | c", "b", .down, .bench, "Down from the last card above the line moves it across"),
            ("a b | c d", "c", .up, .unbench, "Up from the first card below the line moves it across"),
            ("a b | c d", "c", .down, .reorder(.after(.topic("d"))), "below the line, a step swaps with the neighbor"),
            ("a b | c d", "d", .down, .atEnd, "the last card has no Down"),
            ("📌p 📌q a b | c", "p", .down, .reorder(.after(.topic("q"))), "a Pinned card steps among the Pinned cards"),
            ("📌p 📌q a b | c", "q", .down, .atEnd, "a Pinned card does not cross into the others"),
            ("a ~s | c", "~s", .down, .bench, "a Board Session steps across the line as a Topic does"),
            ("a ~s b | c", "~s", .up, .reorder(.before(.topic("a"))), "a Board Session steps among the cards"),
            ("| a", "a", .up, .unbench, "with nothing above the line, the first card below it can still go across"),
        ]
        for (list, card, step, outcome, why) in cases {
            let id: BoardCardID = card.hasPrefix("~") ? .session(String(card.dropFirst())) : .topic(card)
            XCTAssertEqual(TopicCards.step(id, step, in: cut(list)), outcome, "\(list): \(card) \(step): \(why)")
        }
    }

    func testAHiddenBenchUnbenchesFromEveryBenchedCardAndHasNoDown() {
        let list = cut("a b | c d e")
        for id in ["c", "d", "e"] {
            XCTAssertEqual(TopicCards.step(.topic(id), .up, in: list, benchShown: false), .unbench, id)
            XCTAssertEqual(TopicCards.step(.topic(id), .down, in: list, benchShown: false), .atEnd, id)
        }
        XCTAssertEqual(TopicCards.step(.topic("b"), .down, in: list, benchShown: false), .bench,
                       "the cards above the line do not depend on the Bench")
    }

    func testAMissingCardIsNeverSteppedAndANoTopicSessionAddsToTheBoardOnUp() {
        let list = cut("a | b")
        XCTAssertEqual(TopicCards.step(.topic("gone"), .up, in: list), .hidden)
        XCTAssertEqual(TopicCards.stepSessionWithoutCard(.up), .unbenchSession)
        XCTAssertEqual(TopicCards.stepSessionWithoutCard(.down), .hidden)
    }
}
