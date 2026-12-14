import XCTest
@testable import MuxifyCore

final class TopicOrderTests: XCTestCase {
    private func record(_ id: String, order: Double?) -> TopicRecord {
        var record = TopicRecord(id: id, title: id, slug: "untitled-" + id)
        record.order = order
        record.createdAt = "1970-01-01T00:00:00Z"
        record.sessions = [.object(["repository_path": .string("/work/app"), "future_session": .integer(42)])]
        return record
    }

    private func applying(_ edits: [BoardCard], to entries: [BoardCard]) -> [BoardCard] {
        entries.map { entry in edits.first { $0.id == entry.id } ?? entry }
            + edits.filter { edit in !entries.contains { $0.id == edit.id } }
    }

    /// Each entry's Topic id, or `session:` and its Board Session id.
    private func ids(_ entries: [BoardCard]) -> [String] {
        entries.map {
            switch $0.id {
            case .topic(let id): return id
            case .session(let id): return "session:" + id
            }
        }
    }

    /// The Board with its Bench line at `line`; with none, every card is above the line.
    private func cut(_ entries: [BoardCard], line: Double = TopicContents.lineAfterEveryCard) -> BenchLineCut<BoardCard> {
        BenchLineCut(entries, line: line)
    }

    /// The cards in order; with a `line`, the Bench line is `|` among them.
    private func shown(_ entries: [BoardCard], line: Double? = nil) -> [String] {
        guard let line else { return ids(TopicOrder.sorted(entries)) }
        let cut = cut(entries, line: line)
        return ids(cut.pinned + cut.above) + ["|"] + ids(cut.below)
    }

    /// The entries that a move writes.
    private func moving(_ id: BoardCardID, _ placement: TopicPlacement, in entries: [BoardCard], line: Double = TopicContents.lineAfterEveryCard) throws -> [BoardCard] {
        try TopicOrder.moving(id, to: placement, in: cut(entries, line: line)).entries
    }

    func testADraggedCardPassesAnotherWhenThePointerPassesItsMiddle() {
        // a at 0–40, b at 46–146, c at 152–192.
        let layout = StackLayout(heights: [.item("a"): 40, .item("b"): 100, .item("c"): 40], spacing: 6)
        let order: [StackSlot<String>] = [.item("a"), .item("b"), .item("c")]
        XCTAssertEqual(layout.top(of: .item("c"), in: order), 152)
        XCTAssertNil(layout.placement(of: "c", at: 97, in: order), "the pointer at 97 has not passed b's middle at 96")
        XCTAssertEqual(layout.placement(of: "c", at: 95, in: order), .before("b"))
        XCTAssertEqual(layout.placement(of: "c", at: 19, in: order), .before("a"), "the pointer at 19 passed a's middle at 20")
        XCTAssertEqual(layout.placement(of: "a", at: 97, in: order), .after("b"), "the pointer at 97 passed b's middle")
        XCTAssertEqual(layout.placement(of: "a", at: 400, in: order), .after("c"), "below every card goes last")
        XCTAssertNil(layout.placement(of: "b", at: 171, in: order), "a tall card passes a short one only at its middle")
        XCTAssertEqual(layout.placement(of: "b", at: 173, in: order), .after("c"))
        XCTAssertNil(layout.placement(of: "b", at: 60, in: order), "a card dropped on itself stays")
        XCTAssertNil(layout.placement(of: "d", at: 60, in: order))
    }

    func testAShortCardAndATallCardCrossAtTheSamePointer() {
        // s at 0–40 or t at 0–300, then the line, then c.
        for height: CGFloat in [40, 300] {
            let layout = StackLayout(heights: [.item("x"): height, .item("line"): 20, .item("c"): 40], spacing: 6, dividerItems: ["line"])
            let order: [StackSlot<String>] = [.item("x"), .item("line"), .item("c")]
            let line = layout.top(of: .item("line"), in: order) + 10
            XCTAssertFalse(layout.isAcross("x", at: line - 1, in: order),
                           "a card \(height) high is not across before the pointer passes the line's middle")
            XCTAssertTrue(layout.isAcross("x", at: line + 1, in: order),
                          "a card \(height) high is across once the pointer passes the line's middle")
        }
    }

    func testATallCardIsAcrossTheBenchLineOnlyWhenThePointerIs() {
        // t at 0–300, the line at 306–326 with its middle at 316, c at 332–372.
        let layout = StackLayout(heights: [.item("t"): 300, .item("line"): 20, .item("c"): 40], spacing: 6, dividerItems: ["line"])
        let order: [StackSlot<String>] = [.item("t"), .item("line"), .item("c")]
        XCTAssertFalse(layout.isAcross("t", at: 306, in: order),
                       "10 points above the line's middle, the pointer has not crossed, though t's bottom has")
        XCTAssertTrue(layout.isAcross("t", at: 326, in: order))
    }

    func testAcrossTheLineACardLandsFirstOnTheBenchOrNextToTheCardThePointerPassed() {
        // a at 0–40, the line at 46–66, b at 72–172 with its middle at 122, c at 178–218 with its middle at 198.
        let layout = StackLayout(heights: [.item("a"): 40, .item("line"): 20, .item("b"): 100, .item("c"): 40], spacing: 6, dividerItems: ["line"])
        let order: [StackSlot<String>] = [.item("a"), .item("line"), .item("b"), .item("c")]
        func placement(_ probe: CGFloat) -> DropPlacement<String>? { layout.placement(of: "a", at: probe, in: order) }
        XCTAssertEqual(placement(70), .before("b"), "past the line's middle, with no card passed, a goes first on the Bench")
        XCTAssertEqual(placement(80), .before("b"), "on b's top, above its middle")
        XCTAssertEqual(placement(123), .after("b"), "past b's middle, a lands after b, as on its own side")
        XCTAssertEqual(placement(175), .after("b"), "in the gap after b")
        XCTAssertEqual(placement(199), .after("c"))
        XCTAssertEqual(placement(500), .after("c"), "past every card it lands after the last")
    }

    func testADraggedCardStopsAtTheEndsOfItsListAndAtTheTopOfTheView() {
        let layout = StackLayout(heights: [.item("a"): 40, .item("b"): 100, .item("c"): 40], spacing: 6)
        let order: [StackSlot<String>] = [.item("a"), .item("b"), .item("c")]
        XCTAssertEqual(layout.bounded(-30, of: "b", in: order), -30, "within the list it follows the pointer")
        XCTAssertEqual(layout.bounded(1000, of: "b", in: order), 46, "it stops at the bottom of the last card")
        XCTAssertEqual(layout.bounded(-1000, of: "b", in: order), -46, "it stops at the top of the first card")
        XCTAssertEqual(layout.bounded(-1000, of: "b", in: order, headroom: 20), -20, "it stops at the top of the view first")
        XCTAssertEqual(layout.bounded(-1000, of: "b", in: order, headroom: -15), 0, "a card already past the top does not go up")
        XCTAssertEqual(layout.bounded(30, of: "b", in: order, headroom: -15), 30, "it still goes down")
    }

    func testADraggedCardPassesAFixedLineButDoesNotLandOnIt() {
        // a at 0–40, the line at 46–66, b at 72–112, c at 118–158.
        let layout = StackLayout(heights: [.item("a"): 40, .fixed("line"): 20, .item("b"): 40, .item("c"): 40], spacing: 6)
        let order: [StackSlot<String>] = [.item("a"), .fixed("line"), .item("b"), .item("c")]
        XCTAssertNil(layout.placement(of: "a", at: 80, in: order), "the pointer at 80 is past the line, above b's middle at 92")
        XCTAssertEqual(layout.placement(of: "a", at: 93, in: order), .after("b"))
        XCTAssertNil(layout.placement(of: "b", at: 27, in: order), "the pointer at 27 is above the line, below a's middle at 20")
        XCTAssertEqual(layout.placement(of: "b", at: 19, in: order), .before("a"))
        XCTAssertEqual(layout.bounded(-1000, of: "b", in: [.fixed("line"), .item("b"), .item("c")]), 0,
                       "it stops at the top of the first card, not of the line above it")
    }

    func testAPlacementKeepsTheFixedSlotsInTheirPlaces() {
        let order: [StackSlot<String>] = [.item("a"), .fixed("line"), .item("b"), .item("c")]
        XCTAssertEqual(DropPlacement.after("b").placing("a", in: order), [.item("b"), .fixed("line"), .item("a"), .item("c")])
        XCTAssertEqual(DropPlacement.before("a").placing("c", in: order), [.item("c"), .fixed("line"), .item("a"), .item("b")])
        XCTAssertEqual(DropPlacement.after("x").placing("a", in: order), order, "an anchor that left keeps the list")
    }

    func testACardThatCrossesTheDividerLandsNextToTheCardThePointerPassed() {
        // a at 0–40, b at 46–86, the line at 92–112 with its middle at 102, c at 118–158, d at 164–204.
        let layout = StackLayout(heights: [.item("a"): 40, .item("b"): 40, .item("line"): 20, .item("c"): 40, .item("d"): 40],
                                 spacing: 6, dividerItems: ["line"])
        let order: [StackSlot<String>] = [.item("a"), .item("b"), .item("line"), .item("c"), .item("d")]
        func placement(_ id: String, _ probe: CGFloat) -> DropPlacement<String>? { layout.placement(of: id, at: probe, in: order) }
        XCTAssertEqual(placement("a", 70), .after("b"), "on its own side it reorders")
        XCTAssertFalse(layout.isAcross("a", at: 101, in: order))
        XCTAssertTrue(layout.isAcross("a", at: 103, in: order), "the pointer at 103 passed the line")
        XCTAssertEqual(placement("a", 103), .before("c"), "past the line's middle, a goes first on the Bench")
        XCTAssertEqual(placement("a", 139), .after("c"), "the pointer at 139 passed c's middle at 138")
        XCTAssertEqual(placement("a", 185), .after("d"))
        XCTAssertEqual(placement("a", 300), .after("d"), "past every card it lands after the last")
        XCTAssertEqual(placement("d", 30), .before("b"), "a Benched card lands before the card above it the same way")
        XCTAssertEqual(placement("d", 10), .before("a"))
        XCTAssertNil(placement("c", 103), "the pointer at 103 is still under the line's middle, and below b's middle at 66")
        XCTAssertTrue(layout.isAcross("c", at: 101, in: order), "the pointer at 101 passed the line")
        XCTAssertEqual(placement("c", 80), .after("b"), "past the line's middle, with no card passed, c goes last above it")
        XCTAssertEqual(placement("c", 60), .before("b"))
        let undivided = StackLayout(heights: layout.heights, spacing: 6)
        XCTAssertFalse(undivided.isAcross("a", at: 160, in: order), "a list without a divider has no across")
        XCTAssertEqual(undivided.placement(of: "a", at: 160, in: order), .after("c"))
    }

    func testADropPastTheMiddleOfTheBenchLineLandsNextToTheLineOnTheOtherSide() {
        // a at 0–40, b at 46–86, the line at 92–112 with its middle at 102, c at 118–158, d at 164–204.
        let layout = StackLayout(heights: [.item("a"): 40, .item("b"): 40, .item("line"): 20, .item("c"): 40, .item("d"): 40],
                                 spacing: 6, dividerItems: ["line"])
        let order: [StackSlot<String>] = [.item("a"), .item("b"), .item("line"), .item("c"), .item("d")]
        func placement(_ id: String, _ probe: CGFloat) -> DropPlacement<String>? { layout.placement(of: id, at: probe, in: order) }
        XCTAssertEqual(placement("d", 103), .before("c"), "under the line's middle, d only passed c")
        XCTAssertEqual(placement("d", 101), .after("b"), "from below, past the line's middle: last above the line")
        XCTAssertEqual(placement("c", 101), .after("b"), "the first Benched card goes up the same way")
        XCTAssertEqual(placement("d", 65), .before("b"), "past b's middle, it lands next to b")
        XCTAssertEqual(placement("a", 101), .after("b"), "above the line's middle, a only passed b")
        XCTAssertEqual(placement("a", 103), .before("c"), "from above, past the line's middle: first on the Bench")
        XCTAssertEqual(placement("b", 103), .before("c"), "the last card above the line goes down the same way")
        XCTAssertEqual(placement("b", 139), .after("c"), "past c's middle, it lands next to c")

        // With no card on the far side, the card lands next to the line itself: Unbench or Bench does the move.
        let lone = StackLayout(heights: [.item("line"): 20, .item("c"): 40, .fixed("no-topic"): 30], spacing: 6, dividerItems: ["line"])
        XCTAssertEqual(lone.placement(of: "c", at: 9, in: [.item("line"), .item("c")]), .before("line"),
                       "with only Pinned cards above, a Benched card goes last above the line")
        XCTAssertEqual(lone.placement(of: "c", at: 100, in: [.item("c"), .item("line")]), .after("line"),
                       "with an empty Bench, the card goes first on it")
        XCTAssertEqual(lone.placement(of: "c", at: 70, in: [.item("c"), .item("line"), .fixed("no-topic")]), .after("line"),
                       "a fixed slot under the line is no card to land next to")
    }

    func testATallBenchedCardLandsBeforeASmallFirstCard() {
        // a at 0–40, the line at 46–66 with its middle at 56, t at 72–272.
        let layout = StackLayout(heights: [.item("a"): 40, .item("line"): 20, .item("t"): 200], spacing: 6, dividerItems: ["line"])
        let order: [StackSlot<String>] = [.item("a"), .item("line"), .item("t")]
        let highest = layout.bounded(-1000, of: "t", in: order)
        XCTAssertEqual(highest, -72, "t stops with its top at the top of a")
        XCTAssertEqual(layout.placement(of: "t", at: 0, in: order), .before("a"),
                       "the pointer, held on t, is at a's top")
    }

    func testWithADividerACardCanGoPastTheLineThatEndsItsList() {
        let fixed = StackLayout(heights: [.item("a"): 40, .item("b"): 40, .fixed("line"): 20], spacing: 6)
        XCTAssertEqual(fixed.bounded(1000, of: "a", in: [.item("a"), .item("b"), .fixed("line")]), 46,
                       "with a fixed slot and no divider it stops at the bottom of the last card")
        let layout = StackLayout(heights: [.item("a"): 40, .item("b"): 40, .item("line"): 20], spacing: 6, dividerItems: ["line"])
        let order: [StackSlot<String>] = [.item("a"), .item("b"), .item("line")]
        XCTAssertEqual(layout.bounded(1000, of: "a", in: order), 72,
                       "without a known view, its bottom reaches the bottom of the line")
        XCTAssertEqual(layout.bounded(1000, of: "b", in: order, footroom: 120), 120,
                       "in a view, its bottom goes past the line to the bottom of the view")
        XCTAssertFalse(layout.isAcross("b", at: 60, in: order),
                       "a pointer above the line's middle does not cross it, wherever the card's bottom is")
        XCTAssertTrue(layout.isAcross("a", at: 112, in: order),
                      "the pointer, held on a, is at a's bottom, past the line's middle")
    }

    func testADraggedCardStopsAtTheBottomOfTheView() {
        let layout = StackLayout(heights: [.item("a"): 40, .item("b"): 100, .item("c"): 40], spacing: 6)
        let order: [StackSlot<String>] = [.item("a"), .item("b"), .item("c")]
        XCTAssertEqual(layout.bounded(1000, of: "b", in: order, footroom: 20), 20, "it stops at the bottom of the view first")
        XCTAssertEqual(layout.bounded(1000, of: "b", in: order, footroom: -15), 0, "a card already past the bottom does not go down")
        XCTAssertEqual(layout.bounded(-30, of: "b", in: order, footroom: -15), -30, "it still goes up")
    }

    func testTheCardsAfterTheLastDividerStandWhereTheirAreaScrolledThem() {
        var layout = StackLayout(heights: [.item("a"): 40, .item("b"): 40, .item("line"): 20, .item("c"): 40, .item("d"): 40],
                                 spacing: 6, dividerItems: ["line"])
        let order: [StackSlot<String>] = [.item("a"), .item("b"), .item("line"), .item("c"), .item("d")]
        XCTAssertEqual(layout.placement(of: "a", at: 105, in: order), .before("c"),
                       "unscrolled, the pointer at 105 has passed the line and no card below it: a goes first on the Bench")
        XCTAssertEqual(layout.placement(of: "d", at: 64, in: order), .before("b"))
        layout.areaScroll = 50
        XCTAssertEqual(layout.top(of: .item("line"), in: order), 92)
        XCTAssertEqual(layout.top(of: .item("b"), in: order), 46)
        XCTAssertEqual(layout.top(of: .item("c"), in: order), 68)
        XCTAssertEqual(layout.placement(of: "a", at: 105, in: order), .after("c"),
                       "the pointer at 105 passed c's middle at 88, which the scroll brought up")
        XCTAssertEqual(layout.placement(of: "d", at: 34, in: order), .before("b"),
                       "the pointer at 34 passed a's middle at 20 and not b's at 66")
        XCTAssertEqual(layout.placement(of: "c", at: 135, in: order), .after("d"), "the pointer at 135 passed d's middle at 134")
        XCTAssertEqual(layout.top(of: .item("b"), in: [.item("a"), .item("b")]), 46, "a list without a divider has no area")
    }

    func testACardLandsNextToACardOnEitherSideOfTwoDividers() {
        // a 0–40, b 46–86, upper 92–112, g 118–158, h 164–204, lower 210–230, c 236–276.
        let layout = StackLayout(heights: [.item("a"): 40, .item("b"): 40, .item("upper"): 20, .item("g"): 40, .item("h"): 40,
                                           .item("lower"): 20, .item("c"): 40], spacing: 6, dividerItems: ["upper", "lower"])
        let order: [StackSlot<String>] = [.item("a"), .item("b"), .item("upper"), .item("g"), .item("h"), .item("lower"), .item("c")]
        XCTAssertEqual(layout.placement(of: "g", at: 185, in: order), .after("h"), "between the dividers, a drag reorders")
        XCTAssertEqual(layout.placement(of: "g", at: 10, in: order), .before("a"), "up across the upper divider, it lands before a")
        XCTAssertEqual(layout.placement(of: "h", at: 260, in: order), .after("c"), "down across the lower divider, it lands after c")
        XCTAssertEqual(layout.placement(of: "b", at: 260, in: order), .after("c"), "a card passes both dividers")
        XCTAssertEqual(layout.placement(of: "a", at: 67, in: order), .after("b"), "above the dividers it reorders")
    }

    func testTheBenchLineItemLandsBetweenCardsAlsoAboveTheFirstAndACardLandsNextToACardAcrossIt() {
        // a at 0–40, b at 46–86, the line at 92–112, c at 118–158, d at 164–204.
        var layout = StackLayout(heights: [.item("a"): 40, .item("b"): 40, .item("line"): 20, .item("c"): 40, .item("d"): 40], spacing: 6)
        layout.dividerItems = ["line"]
        let order: [StackSlot<String>] = [.item("a"), .item("b"), .item("line"), .item("c"), .item("d")]
        XCTAssertEqual(layout.placement(of: "line", at: 200, in: order), .after("d"), "the line goes to the end of the list")
        XCTAssertEqual(layout.placement(of: "line", at: 150, in: order), .after("c"), "past c's middle at 138")
        XCTAssertNil(layout.placement(of: "line", at: 130, in: order), "not yet past c's middle: the line stays")
        XCTAssertEqual(layout.placement(of: "line", at: 60, in: order), .before("b"), "up past b's middle at 66")
        XCTAssertEqual(layout.placement(of: "line", at: -50, in: order), .before("a"),
                       "it lands above the first card, so no card shows under the Pinned cards")
        XCTAssertEqual(layout.placement(of: "b", at: 150, in: order), .after("c"), "a card crosses the line item and lands after c")
        XCTAssertNil(layout.placement(of: "b", at: 80, in: order), "above the line a card has no landing yet")
    }

    @MainActor private func dividedDrag() -> (ListDrag<String>, [StackSlot<String>]) {
        let drag = ListDrag<String>(spacing: 6, dividerItems: ["line"])
        let all: [StackSlot<String>] = [.item("a"), .item("b"), .item("line"), .item("c"), .item("d")]
        drag.measure("line", ItemPlace(height: 20, visibleTop: 1000, footroom: 1000, windowTop: 0))
        for id in ["a", "b", "c", "d"] { drag.measure(id, ItemPlace(height: 40, visibleTop: 1000, footroom: 1000, windowTop: 0)) }
        for id in ["a", "b", "c", "d"] { drag.show(all, at: id) }
        return (drag, all)
    }

    @MainActor func testALiftedCardStaysUnderThePointerWhenTheListScrollsUnderIt() {
        let (drag, _) = dividedDrag()
        drag.press("c")
        drag.lift("c", pressedAt: 22)
        drag.follow("c", translation: 26, pointer: 500)
        XCTAssertEqual(drag.translation, 26)
        XCTAssertEqual(drag.pointer, 500)
        XCTAssertNil(drag.placement, "the pointer at 166 has not passed d's middle at 184")
        drag.measure("c", ItemPlace(height: 40, visibleTop: 980, footroom: 1020, windowTop: -20))
        XCTAssertEqual(drag.translation, 46, "its place went up 20, so it goes down 20 more from its place")
        XCTAssertEqual(drag.placement, .after("d"), "with no new pointer event, the pointer at 186 passed d's middle")
        drag.measure("c", ItemPlace(height: 40, visibleTop: 980, footroom: 10, windowTop: -20))
        XCTAssertEqual(drag.translation, 46, "a place that did not move changes nothing")
        drag.end("c", onTap: {}, onDrop: { _ in })
        XCTAssertNil(drag.pointer, "let go, the list no longer scrolls for it")
    }

    @MainActor func testALiftedCardLandsAgainWhenTheAreaUnderItScrolls() {
        let (drag, _) = dividedDrag()
        drag.press("a")
        drag.lift("a", pressedAt: 20)
        drag.follow("a", translation: 85)
        XCTAssertTrue(drag.isAcross)
        XCTAssertEqual(drag.placement, .before("c"), "the pointer at 105 passed the line's middle and not c's at 138: first on the Bench")
        drag.scrollArea(by: 50)
        XCTAssertEqual(drag.placement, .after("c"), "with no new pointer event, the scrolled Bench brought c's middle above the pointer")
    }

    @MainActor func testADropAcrossTheLineMovesTheCardNextToTheCardThePointerPassed() {
        let (drag, all) = dividedDrag()
        drag.press("a")
        drag.lift("a", pressedAt: 20)
        drag.follow("a", translation: 120)
        XCTAssertTrue(drag.isAcross)
        XCTAssertEqual(drag.placement, .after("c"), "the pointer at 140 passed c's middle at 138")
        XCTAssertEqual(drag.shift(of: .item("b"), in: all), -46, "b makes room: it moves up into a's place")
        XCTAssertEqual(drag.shift(of: .item("d"), in: all), 0, "d stays")
        drag.end("a", onTap: {}, onDrop: { _ in })
        XCTAssertEqual(drag.phase, .settling("a"))
        drag.show(all, at: "a")
        XCTAssertEqual(drag.phase, .settling("a"), "it waits until the list shows a after c")
        drag.show([.item("b"), .item("line"), .item("c"), .item("a"), .item("d")], at: "a")
        XCTAssertEqual(drag.phase, .idle)
    }

    @MainActor func testALiftedCardLandsWhereThePointerPressedIt() {
        for (pressedAt, landing) in [(CGFloat(2), DropPlacement<String>.before("c")), (38, .after("c"))] {
            let (drag, _) = dividedDrag()
            drag.press("a")
            drag.lift("a", pressedAt: pressedAt)
            drag.follow("a", translation: 120)
            XCTAssertEqual(drag.landing, landing, "pressed \(pressedAt) below a's top, the pointer is at \(pressedAt + 120)")
        }
    }

    @MainActor func testAPressedCardSinksAndAPressReleasedInPlaceIsAClickAtOnce() {
        let (drag, _) = dividedDrag()
        drag.press("a")
        XCTAssertEqual(drag.phase, .pressing("a"))
        XCTAssertEqual(drag.scale(of: "a", reducesMotion: false), ListDrag<String>.pressScale, "a pressed card sinks")
        XCTAssertEqual(drag.scale(of: "a", reducesMotion: true), 1, "with Reduce Motion a pressed card keeps its size")
        XCTAssertEqual(drag.scale(of: "b", reducesMotion: false), 1, "the other cards keep their size")
        var taps = 0
        drag.end("a", onTap: { taps += 1 }, onDrop: { _ in XCTFail("a click is no drop") })
        XCTAssertEqual(taps, 1, "let go in place, the press is a click at once")
        XCTAssertEqual(drag.phase, .idle)
        XCTAssertEqual(drag.scale(of: "a", reducesMotion: false), 1)
    }

    @MainActor func testALiftedCardGrowsFromItsPressedSize() {
        let (drag, _) = dividedDrag()
        drag.press("a")
        drag.lift("a", pressedAt: 20)
        XCTAssertEqual(drag.scale(of: "a", reducesMotion: false), ListDrag<String>.liftScale)
        drag.follow("a", translation: 120)
        XCTAssertEqual(drag.scale(of: "a", reducesMotion: false), ListDrag<String>.liftScale, "across the line it keeps its size")
    }

    @MainActor func testAPointerAboveTheViewLandsOnlyAmongTheCardsInView() {
        let (drag, _) = dividedDrag()
        drag.measure("d", ItemPlace(height: 40, visibleTop: 30, footroom: 1000, windowTop: 0))
        drag.press("d")
        drag.lift("d", pressedAt: 20)
        drag.follow("d", translation: -1000)
        XCTAssertEqual(drag.translation, -29.64, accuracy: 0.01, "d stops with its top at the top of the view")
        XCTAssertEqual(drag.landing, .before("c"),
                       "the pointer, held on d, is at d's top, above c's middle, not on a card out of view")
    }

    func testMovesUseOnlyTheMovedRankWhenThereIsAFiniteGap() throws {
        let entries = [record("a", order: 0), record("b", order: 1), record("c", order: 2), record("d", order: 3)].map(BoardCard.topic)
        let cases: [(String, TopicPlacement, [String])] = [
            ("a", .after(.topic("d")), ["b", "c", "d", "a"]),
            ("d", .before(.topic("a")), ["d", "a", "b", "c"]),
            ("d", .after(.topic("b")), ["a", "b", "d", "c"]),
            ("a", .before(.topic("c")), ["b", "a", "c", "d"]),
        ]
        for (source, placement, expected) in cases {
            let edits = try moving(.topic(source), placement, in: entries)
            XCTAssertEqual(ids(edits), [source])
            XCTAssertEqual(shown(applying(edits, to: entries)), expected)
            var original = entries.records.first { $0.id == source }!
            original.order = edits[0].order
            XCTAssertEqual(edits.records[0], original)
            XCTAssertTrue(edits[0].order!.isFinite)
        }
        XCTAssertTrue(try moving(.topic("a"), .before(.topic("a")), in: entries).isEmpty)
        XCTAssertTrue(try moving(.topic("a"), .before(.topic("b")), in: entries).isEmpty)
        XCTAssertTrue(try moving(.topic("d"), .after(.topic("c")), in: entries).isEmpty)
    }

    func testEqualAbsentAndExhaustedRanksNormalizeOnlyOpenRecords() throws {
        let cases: [[Double?]] = [[0, 0, 0, 0], [nil, nil, nil, nil], [0, 1, Double(1).nextUp, 2]]
        for ranks in cases {
            let entries = zip(["a", "b", "c", "d"], ranks).map { BoardCard.topic(record($0, order: $1)) }
            let reordered = applying(try moving(.topic("d"), .before(.topic("c")), in: entries), to: entries)
            XCTAssertEqual(shown(reordered), ["a", "b", "d", "c"])
            XCTAssertTrue(reordered.allSatisfy { $0.order?.isFinite == true })
            for old in entries.records {
                var expected = old
                expected.order = reordered.records.first { $0.id == old.id }!.order
                XCTAssertEqual(reordered.records.first { $0.id == old.id }, expected)
            }
        }
        var settled = record("settled", order: -100)
        settled.settledAt = "1970-01-01T00:00:00Z"
        let entries = [record("a", order: 0), record("b", order: 0), record("c", order: 0), settled].map(BoardCard.topic)
        let edits = try moving(.topic("c"), .before(.topic("b")), in: entries)
        XCTAssertEqual(shown(applying(edits, to: entries)), ["a", "c", "b"])
        XCTAssertFalse(ids(edits).contains("settled"))
        XCTAssertEqual(applying(edits, to: entries).records.first { $0.id == "settled" }, settled)
        XCTAssertThrowsError(try moving(.topic("settled"), .before(.topic("a")), in: entries))
        XCTAssertThrowsError(try moving(.topic("a"), .before(.topic("settled")), in: entries))
        XCTAssertThrowsError(try moving(.topic("missing"), .before(.topic("a")), in: entries))
        XCTAssertThrowsError(try moving(.topic("a"), .after(.topic("missing")), in: entries))
    }

    func testAReturningTopicGoesFirstBelowTheLineAfterMovesAndAtFiniteLimits() throws {
        let original = [record("a", order: 0), record("b", order: 1), record("c", order: 2)].map(BoardCard.topic)
        let moved = applying(try moving(.topic("c"), .before(.topic("a")), in: original, line: 0.5), to: original)
        XCTAssertEqual(shown(moved, line: 0.5), ["c", "a", "|", "b"])
        let new = TopicRecord(newTopic: "new", title: "New", slug: "new", now: Date())
        let placed = applying(TopicOrder.inserting(.topic(new), in: cut(moved, line: 0.5)).entries, to: moved)
        XCTAssertEqual(shown(placed, line: 0.5), ["c", "a", "|", "new", "b"])
        let extreme = [record("a", order: -.greatestFiniteMagnitude), record("b", order: .greatestFiniteMagnitude)].map(BoardCard.topic)
        let inserted = applying(TopicOrder.inserting(.topic(record("new", order: nil)), in: cut(extreme, line: 0)).entries, to: extreme)
        XCTAssertEqual(shown(inserted, line: 0), ["a", "|", "new", "b"], "first below the line")
        XCTAssertTrue(inserted.allSatisfy { $0.order?.isFinite == true })
        let bottom = applying(try moving(.topic("a"), .after(.topic("b")), in: extreme, line: 0), to: extreme)
        XCTAssertEqual(shown(bottom, line: 0), ["|", "b", "a"], "the renumber gives the line the order 0 too")
        XCTAssertTrue(bottom.allSatisfy { $0.order?.isFinite == true })
    }

    func testANewBoardSessionGoesDirectlyAboveTheLineAndMovesAsAnUnpinnedTopic() throws {
        var pinned = record("p", order: 9)
        pinned.isPinned = true
        let entries = [pinned, record("a", order: 0), record("b", order: 1)].map(BoardCard.topic)
            + [.session(BoardSession(id: "$1", order: 0.5))]
        XCTAssertEqual(shown(entries, line: 2), ["p", "a", "session:$1", "b", "|"])
        let appended = applying(TopicOrder.placingLastAbove(.session(BoardSession(id: "$2", order: 0)), in: cut(entries, line: 2)).entries,
                                to: entries)
        XCTAssertEqual(shown(appended, line: 2), ["p", "a", "session:$1", "b", "session:$2", "|"])
        let moved = applying(try moving(.session("$2"), .before(.topic("p")), in: appended, line: 2), to: appended)
        XCTAssertEqual(shown(moved, line: 2), ["p", "session:$2", "a", "session:$1", "b", "|"],
                       "a Board Session that is not Pinned stays below the Pinned cards")
        let added = applying(TopicOrder.inserting(.topic(record("new", order: nil)), in: cut(moved, line: 2)).entries, to: moved)
        XCTAssertEqual(shown(added, line: 2), ["p", "session:$2", "a", "session:$1", "b", "|", "new"], "a returning Topic goes first below the line")
    }

    func testARenumberGivesTheBoardSessionsTheirNewOrderToo() throws {
        let entries = [record("a", order: 0), record("b", order: Double(0).nextUp)].map(BoardCard.topic)
            + [.session(BoardSession(id: "$1", order: 2))]
        let edits = try moving(.session("$1"), .before(.topic("b")), in: entries)
        XCTAssertEqual(shown(applying(edits, to: entries)), ["a", "session:$1", "b"])
        XCTAssertEqual(edits.boardSessions.map(\.id), ["$1"])
        XCTAssertTrue(edits.allSatisfy { $0.order?.isFinite == true })
    }
}
