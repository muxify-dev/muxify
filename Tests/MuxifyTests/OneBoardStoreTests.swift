import AppKit
import XCTest
@testable import MuxifyCore

/// The one Board of several shown Environments (ADR 0141). Each test shows a second Environment through its link, as
/// its show switch does (ADR 0144).
@MainActor
final class OneBoardStoreTests: XCTestCase {
    private let hetzner = RemoteEnvironment(name: "Hetzner", host: "hetzner", username: "user")

    private func record(_ id: String, key: String?, pinned: Bool = false) -> TopicRecord {
        var record = TopicRecord(id: id, title: id, slug: id)
        record.sortKey = key.flatMap(SortKey.init)
        record.isPinned = pinned
        return record
    }

    /// A Host's link that sends `records` and a Session in Topic `live`, as its Host Server does.
    private func host(_ records: [TopicRecord], live: String? = nil) throws -> FakeEnvironmentLink {
        let tmux = FakeTmux()
        if let live {
            let session = tmux.newSession(live)
            try tmux.setOption(session, "@muxify_topic", live)
        }
        let link = FakeEnvironmentLink(isOnThisMac: false, tmux: tmux)
        link.initial = [.topics(TopicContents(records: records))]
        return link
    }

    func testAShownEnvironmentsCardsSortAmongTheOwnByKeyAndNameTheirHost() async throws {
        let app = try AppHarness(self, topics: [AppHarness.topic("a", order: 1), AppHarness.topic("c", order: 3)])
        try await app.recordsRead()
        XCTAssertEqual(app.board, ["a", "c", "bench line"], "one Environment shown: the Board as before")
        XCTAssertNil(app.store.board.cardEnvironment, "with one Environment shown no card names it")

        let link = try host([record("b", key: SortKey(legacyOrder: 2).rawValue), record("p", key: SortKey(legacyOrder: 9).rawValue, pinned: true)],
                            live: "b")
        app.show(hetzner, link: link)
        await app.until("the Board did not list the Host's cards") { app.board.contains("b on Hetzner") }
        XCTAssertEqual(app.board, ["p on Hetzner", "a", "b on Hetzner", "c", "bench line"],
                       "Pinned first, then every card by its key")
        XCTAssertEqual(app.store.board.cardEnvironment, CardEnvironment(name: "Local", isLocal: true),
                       "own cards name Local while two Environments are shown")
        let card = try XCTUnwrap(app.store.board.list.lazy.compactMap { item -> BoardModel.EnvironmentCard? in
            if case .environmentCard(let card) = item, card.card == .topic("b") { return card }
            return nil
        }.first)
        XCTAssertEqual(card.environment.shownName, "Hetzner", "a Host's card shows the Host's name")
        XCTAssertEqual(card.environment.spoken, ", on Hetzner")
        XCTAssertNil(app.store.board.cardEnvironment?.shownName, "a Local card shows no name")
        await app.until("the Host's Session did not count") { app.store.board.list.contains { item in
            if case .environmentCard(let card) = item { return card.card == .topic("b") && card.windowCount == 1 && card.state == .live }
            return false
        } }

        app.hide(hetzner)
        XCTAssertEqual(app.board, ["a", "c", "bench line"], "a hidden Environment leaves no card")
        XCTAssertNil(app.store.board.cardEnvironment)
        await app.until("the hidden Environment's link was not retired") { link.isRetired }
    }

    func testAHostWithoutKeysIsOneBlockAtTheEndOfItsGroupAndAChangeOnTheHostShowsAtOnce() async throws {
        let app = try AppHarness(self, topics: [AppHarness.topic("a", order: 1), AppHarness.topic("c", order: 3)])
        try await app.recordsRead()
        let link = try host([record("y", key: nil), record("x", key: nil)])
        app.show(hetzner, link: link)
        await app.until("the Board did not list the Host's cards") { app.board.contains("x on Hetzner") }
        XCTAssertEqual(app.board.prefix(4), ["a", "c", "x on Hetzner", "y on Hetzner"],
                       "a Host that sends no keys comes after the keyed cards, in its own order")

        link.send(.topics(TopicContents(records: [record("y", key: nil)])))
        XCTAssertEqual(app.board, ["a", "c", "y on Hetzner", "bench line"], "a Host's change did not show")
    }

    private func card(_ id: String, of app: AppHarness) -> BoardModel.EnvironmentCard? {
        app.store.board.list.lazy.compactMap { item -> BoardModel.EnvironmentCard? in
            if case .environmentCard(let card) = item, card.card == .topic(id) { return card }
            return nil
        }.first
    }

    func testMoveUpPutsAnOwnCardAboveAHostsCardAndSendsTheHostsCardsMoveToItsHost() async throws {
        let app = try AppHarness(self, topics: [AppHarness.topic("a", order: 1), AppHarness.topic("c", order: 3)])
        try await app.recordsRead()
        let link = try host([record("b", key: SortKey(legacyOrder: 2).rawValue)])
        link.runsRequests = true
        app.show(hetzner, link: link)
        await app.until("the Board did not list the Host's card") { app.board.contains("b on Hetzner") }

        app.store.moveCard(.topic("c"), .up)
        await app.until("Move Up did not put c above the Host's b: \(app.board)") { app.board.prefix(3) == ["a", "c", "b on Hetzner"] }
        let c = try XCTUnwrap(try app.record("c")?.sortKey)
        XCTAssertTrue(SortKey(legacyOrder: 1) < c && c < SortKey(legacyOrder: 2), "c's new key \(c) is between a and b")
        XCTAssertTrue(link.requests.isEmpty, "the own card's move goes to its own Environment only")

        let b = try XCTUnwrap(card("b", of: app))
        XCTAssertTrue(app.store.board.steps(of: b).canMove(.up), "b can go above c, a card of another Environment")
        app.store.moveCard(b, .up)
        await app.until("Move Up of the Host's card was not sent to the Host") { !link.requests.isEmpty }
        guard case .putCard(let key) = link.requests[0].command else { return XCTFail("\(link.requests[0]) is no put_card") }
        XCTAssertEqual(link.requests[0].target, .topic(.id("b")))
        XCTAssertTrue(try XCTUnwrap(try app.record("a")?.sortKey) < key && key < c, "the Host's b goes between a and c, \(key)")
    }

    func testACardOfAHostWithoutKeysMovesAmongItsOwnCards() async throws {
        let app = try AppHarness(self, topics: [AppHarness.topic("a", order: 1)])
        try await app.recordsRead()
        let link = try host([record("x", key: nil), record("y", key: nil)])
        link.runsRequests = true
        app.show(hetzner, link: link)
        await app.until("the Board did not list the Host's cards") { app.board.contains("y on Hetzner") }
        let x = try XCTUnwrap(card("x", of: app))
        XCTAssertFalse(app.store.board.steps(of: x).canMove(.up), "x is first of its own Host's cards")
        app.store.moveCard(x, .down)
        await app.until("Move Down was not sent to the Host") { !link.requests.isEmpty }
        XCTAssertEqual(link.requests.map(\.command), [.moveCard(.down)], "the Host moves the card with move_card")
    }

    // MARK: The order hold

    /// The store with its own a and c, and a Host whose b sorts between them.
    private func heldBoard() async throws -> (AppHarness, FakeEnvironmentLink) {
        let app = try AppHarness(self, topics: [AppHarness.topic("a", order: 1), AppHarness.topic("c", order: 3)])
        try await app.recordsRead()
        let link = try host([record("b", key: SortKey(legacyOrder: 2).rawValue)])
        link.runsRequests = true
        app.show(hetzner, link: link)
        await app.until("the Board did not list the Host's card") { app.board.contains("b on Hetzner") }
        return (app, link)
    }

    /// The Host moves b to the end and renames it.
    private func moveBToTheEnd(_ link: FakeEnvironmentLink) {
        var moved = record("b", key: SortKey(legacyOrder: 4).rawValue)
        moved.title = "B"
        link.send(.topics(TopicContents(records: [moved, record("new", key: SortKey(legacyOrder: 0).rawValue)])))
    }

    func testWhileThePeekIsOpenAHostsOrderChangeWaitsAndItsNameAppliesAtOnce() async throws {
        let (app, link) = try await heldBoard()
        app.store.sidebarPeek = .pinned
        moveBToTheEnd(link)
        XCTAssertEqual(app.board.prefix(3), ["a", "B on Hetzner", "c"], "the order holds while the peek is open, and the name applies")
        app.store.sidebarPeek = .closed
        XCTAssertEqual(app.board.prefix(4), ["new on Hetzner", "a", "c", "B on Hetzner"], "the order applies when the peek closes")
    }

    func testWhileACardKeysModifierIsDownAHostsOrderChangeWaits() async throws {
        let (app, link) = try await heldBoard()
        app.store.receiveHintInput(.modifiers([.command]))
        app.store.receiveHintInput(.modifiers([.control]))
        moveBToTheEnd(link)
        XCTAssertEqual(app.board.prefix(3), ["a", "B on Hetzner", "c"], "⌃ is the modifier of the card keys: the Hints stay on their cards")
        app.store.receiveHintInput(.modifiers([]))
        XCTAssertEqual(app.board.prefix(4), ["new on Hetzner", "a", "c", "B on Hetzner"])

        app.store.receiveHintInput(.modifiers([.command]))
        link.send(.topics(TopicContents(records: [record("b", key: SortKey(legacyOrder: 2).rawValue)])))
        XCTAssertEqual(app.board.prefix(3), ["a", "b on Hetzner", "c"], "⌘ alone shows no card Hints, so nothing holds")
    }

    func testWhileADragRunsAHostsOrderChangeWaitsButAChangeMadeOnThisMacAppliesAtOnce() async throws {
        let (app, link) = try await heldBoard()
        app.store.isDraggingCard = true
        moveBToTheEnd(link)
        XCTAssertEqual(app.board.prefix(3), ["a", "B on Hetzner", "c"], "the order holds while a drag runs")

        let b = try XCTUnwrap(card("b", of: app))
        app.store.moveCard(b, .up)
        await app.until("Move Up was not sent to the Host") { !link.requests.isEmpty }
        link.send(.topics(TopicContents(records: [record("b", key: SortKey(legacyOrder: 0.5).rawValue)])))
        XCTAssertEqual(app.board.prefix(3), ["b on Hetzner", "a", "c"], "the change this Mac made applied at once")
        app.store.isDraggingCard = false
    }

    // MARK: The Bench line across Hosts

    /// Own a and c above the line; the Host's b above its own line, and its d below it.
    private func benchBoard() async throws -> (AppHarness, FakeEnvironmentLink) {
        let app = try AppHarness(self, topics: [AppHarness.topic("a", order: 1), AppHarness.topic("c", order: 3)])
        try await app.recordsRead()
        let link = try host([])
        link.initial = [.topics(TopicContents(records: [record("b", key: SortKey(legacyOrder: 2).rawValue),
                                                        record("d", key: SortKey(legacyOrder: 4).rawValue)],
                                              benchLine: BenchLinePlace(order: 3.5, sortKey: SortKey(legacyOrder: 3.5))))]
        link.runsRequests = true
        app.show(hetzner, link: link)
        await app.until("the Board did not list the Host's cards") { app.board.contains("b on Hetzner") }
        app.store.toggleBench()
        XCTAssertEqual(app.board, ["a", "b on Hetzner", "c", "bench line", "d on Hetzner"])
        return (app, link)
    }

    func testRaiseBenchesTheLastCardAboveOnItsOwnHostAndLowerUnbenchesTheFirstCardBelowOnItsOwnHost() async throws {
        let (app, link) = try await benchBoard()
        XCTAssertTrue(app.store.canMoveBenchLine(.down))
        app.store.moveBenchLine(.down)
        await app.until("Lower did not go to the Host of d") { !link.requests.isEmpty }
        XCTAssertEqual(link.requests.map(\.command), [.moveBenchLine(.down)], "the Host's own line passes its d")
        link.send(.topics(TopicContents(records: [record("b", key: SortKey(legacyOrder: 2).rawValue), record("d", key: SortKey(legacyOrder: 4).rawValue)],
                                        benchLine: BenchLinePlace(order: 5, sortKey: SortKey(legacyOrder: 5)))))
        XCTAssertEqual(app.board, ["a", "b on Hetzner", "c", "d on Hetzner", "bench line"])

        app.store.moveBenchLine(.up)
        await app.until("Raise did not go to the Host of d, the last card above") { link.requests.count == 2 }
        XCTAssertEqual(link.requests.map(\.command), [.moveBenchLine(.down), .moveBenchLine(.up)])
        link.send(.topics(TopicContents(records: [record("b", key: SortKey(legacyOrder: 2).rawValue), record("d", key: SortKey(legacyOrder: 4).rawValue)],
                                        benchLine: BenchLinePlace(order: 3.5, sortKey: SortKey(legacyOrder: 3.5)))))

        app.store.moveBenchLine(.up)
        await app.until("Raise did not bench the own c, the last card above: \(app.board)") {
            app.board == ["a", "b on Hetzner", "bench line", "c", "d on Hetzner"]
        }
        XCTAssertEqual(link.requests.count, 2, "Raise of an own card goes to the own Environment only")
    }

    func testANewTopicAndAnUnpinnedCardGoLastAboveTheBenchLineOfEveryShownEnvironment() async throws {
        let (app, link) = try await benchBoard()
        link.send(.topics(TopicContents(records: [record("b", key: SortKey(legacyOrder: 8).rawValue), record("d", key: SortKey(legacyOrder: 10).rawValue)],
                                        benchLine: BenchLinePlace(order: 9, sortKey: SortKey(legacyOrder: 9)))))
        XCTAssertEqual(app.board, ["a", "c", "b on Hetzner", "bench line", "d on Hetzner"])
        app.store.createTopic(title: "New", on: "Local")
        await app.until("the new Topic is not there") { app.store.records.contains { $0.title == "New" } }
        let new = try XCTUnwrap(app.store.records.first { $0.title == "New" }?.id)
        XCTAssertEqual(app.board, ["a", "c", "b on Hetzner", new, "bench line", "d on Hetzner"])
        XCTAssertTrue(link.requests.isEmpty)

        app.store.pin(.topic("a"), true)
        await app.until("a is not Pinned") { app.board.first == "a" && app.store.records.first { $0.id == "a" }?.isPinned == true }
        app.store.pin(.topic("a"), false)
        await app.until("Unpin did not put a last above the line: \(app.board)") {
            app.board == ["c", "b on Hetzner", new, "a", "bench line", "d on Hetzner"]
        }
    }

    func testAHostGetsTheLastKeyOfEveryShownEnvironmentOnlyWhenItKnowsPlaceAfter() async throws {
        let (app, link) = try await benchBoard()
        let c = try XCTUnwrap(try app.record("c")?.sortKey)
        let d = try XCTUnwrap(app.store.board.list.lazy.compactMap { item -> BoardModel.EnvironmentCard? in
            if case .environmentCard(let card) = item, card.card == .topic("d") { return card }
            return nil
        }.first)
        app.store.moveCard(d, .up)
        await app.until("Unbench did not go to the Host") { link.requests.count == 1 }
        XCTAssertEqual(link.requests.last?.command, .unbenchTopic(after: c), "own c is the last card above the line of all")

        link.features.remove(.placeAfter)
        app.store.moveCard(d, .up)
        await app.until("Unbench did not go to the Host") { link.requests.count == 2 }
        XCTAssertEqual(link.requests.last?.command, .unbenchTopic())
    }

    func testTheDragOfTheBenchLineAndMoveBenchLineAboveAndBelowGoWhileSeveralEnvironmentsAreShown() async throws {
        let (app, link) = try await benchBoard()
        XCTAssertFalse(app.store.canDragBenchLine, "each Environment has its own line: a drop has no one place")
        XCTAssertFalse(app.store.canMoveBenchLine(.above, of: .topic("c")))
        XCTAssertFalse(app.store.canMoveBenchLine(.below, of: .topic("a")))
        app.store.moveBenchLine(after: .topic("a"))
        XCTAssertEqual(app.board, ["a", "b on Hetzner", "c", "bench line", "d on Hetzner"], "a drop of the line does nothing")
        XCTAssertTrue(link.requests.isEmpty)

        app.hide(hetzner)
        XCTAssertTrue(app.store.canDragBenchLine, "with one Environment shown the line drags as before")
        XCTAssertTrue(app.store.canMoveBenchLine(.above, of: .topic("c")))
    }

    // MARK: Choose Unbenched across Hosts

    private let farKey = "zzzy", farLine = "zzzz", farBench = "zzzzy"

    /// Own a, e, c, d, and a Host with q and b above its line. The Host's keys are far above the own ones.
    private func chooseBoard() async throws -> (AppHarness, FakeEnvironmentLink) {
        let app = try AppHarness(self, topics: [AppHarness.topic("a", order: 1), AppHarness.topic("e", order: 2),
                                                AppHarness.topic("c", order: 3), AppHarness.topic("d", order: 4)])
        try await app.recordsRead()
        let link = try host([])
        link.initial = [.topics(TopicContents(records: [record("q", key: "zzzx"), record("b", key: farKey)],
                                              benchLine: BenchLinePlace(order: 9, sortKey: SortKey(farLine))))]
        link.runsRequests = true
        app.show(hetzner, link: link)
        await app.until("the Board did not list the Host's cards") { app.board.contains("b on Hetzner") }
        XCTAssertEqual(app.board, ["a", "e", "c", "d", "q on Hetzner", "b on Hetzner", "bench line"])
        return (app, link)
    }

    func testChooseUnbenchedListsTheCardsOfEveryShownEnvironmentInBoardOrderWithEachOwnLinesCardsChecked() async throws {
        let (app, link) = try await chooseBoard()
        // The Host's x is below its line.
        link.send(.topics(TopicContents(records: [record("q", key: "zzzx"), record("b", key: farKey), record("x", key: farBench)],
                                        benchLine: BenchLinePlace(order: 9, sortKey: SortKey(farLine)))))
        app.palette.run("Choose Unbenched…")
        XCTAssertEqual(app.palette.rowIDs, ["topic-a", "topic-e", "topic-c", "topic-d", "topic-q-on-Hetzner", "topic-b-on-Hetzner", "topic-x-on-Hetzner"])
        XCTAssertEqual(app.palette.rowIDs.map { app.palette.isChecked($0) }, [true, true, true, true, true, true, false],
                       "the cards above each Environment's own line start checked")
        XCTAssertEqual(app.palette.text(of: "topic-b-on-Hetzner")?.contains("Hetzner"), true, "a card of a Host names its Host")
        XCTAssertEqual(app.palette.text(of: "topic-a")?.contains("Hetzner"), false)
    }

    func testChooseUnbenchedSendsEachEnvironmentItsOwnCardsInTheChosenOrderAndPutsTheHostsCardBetweenTwoOwn() async throws {
        let (app, link) = try await chooseBoard()
        app.palette.run("Choose Unbenched…")
        app.palette.press("topic-e")
        app.palette.press("topic-q-on-Hetzner")
        app.palette.accept()
        app.palette.press("position-topic-a")
        app.palette.press("position-topic-b-on-Hetzner")
        app.palette.press("position-topic-c")
        await app.until("Choose Unbenched did not reach the Host: \(link.requests)") { !link.requests.isEmpty }
        XCTAssertEqual(link.requests.map(\.command), [.chooseUnbenched([.topic(.id("b"))])], "the Host gets its own cards only")
        await app.until("the own Environment did not change: \(app.board)") { app.board.prefix(3) == ["a", "c", "d"] }

        // The Host puts b above its line and q below it, with the keys it had.
        link.send(.topics(TopicContents(records: [record("b", key: farKey), record("q", key: farBench)],
                                        benchLine: BenchLinePlace(order: 9, sortKey: SortKey(farLine)))))
        await app.until("no put_card went to the Host: \(link.requests)") { link.requests.count == 2 }
        guard case .putCard(let key) = link.requests[1].command else { return XCTFail("\(link.requests[1]) is no put_card") }
        XCTAssertEqual(link.requests[1].target, .topic(.id("b")))
        let a = try XCTUnwrap(try app.record("a")?.sortKey), c = try XCTUnwrap(try app.record("c")?.sortKey)
        XCTAssertTrue(a < key && key < c, "b's key \(key) is between the own a \(a) and c \(c)")
        XCTAssertFalse(app.link.requests.contains { if case .putCard = $0.command { true } else { false } }, "no own card needs a key")

        link.send(.topics(TopicContents(records: [record("b", key: key.rawValue), record("q", key: farBench)],
                                        benchLine: BenchLinePlace(order: 9, sortKey: SortKey(farLine)))))
        XCTAssertEqual(app.board, ["a", "b on Hetzner", "c", "d", "bench line"], "the one Board shows the chosen order")
        XCTAssertEqual(link.requests.count, 2, "the order is right: no more requests")
    }

    func testAnEnvironmentWithNoChosenCardAndCardsAboveItsLineSendsThemBelowItWhileAnotherIsChosen() async throws {
        let (app, link) = try await chooseBoard()
        app.palette.run("Choose Unbenched…")
        for id in ["topic-a", "topic-e", "topic-d", "topic-q-on-Hetzner", "topic-b-on-Hetzner"] { app.palette.press(id) }
        app.palette.accept()
        await app.until("the Host got no request: \(link.requests)") { !link.requests.isEmpty }
        XCTAssertEqual(link.requests.map(\.command), [.moveBenchLine(.top)], "its cards above the line go below it, in their order")
        link.send(.topics(TopicContents(records: [record("q", key: "zzzx"), record("b", key: farKey)],
                                        benchLine: BenchLinePlace(order: 0, sortKey: SortKey("1")))))
        await app.until("the Board did not show only c above the lines: \(app.board)") { app.board == ["c", "bench line"] }
        XCTAssertEqual(link.requests.count, 1, "one card on one Environment needs no put_card")
    }

    func testAHostWithoutBenchLineGetsNoRequestAndALaterChangeOnItSendsNoPutCard() async throws {
        let (app, link) = try await chooseBoard()
        link.features.remove(.benchLine)
        app.palette.run("Choose Unbenched…")
        for id in ["topic-e", "topic-d", "topic-q-on-Hetzner"] { app.palette.press(id) }
        app.palette.accept()
        for id in ["position-topic-a", "position-topic-b-on-Hetzner"] { app.palette.press(id) }
        await app.sent(1)
        XCTAssertEqual(app.link.requests.map(\.command), [.chooseUnbenched([.topic(.id("a")), .topic(.id("c"))])])

        // The Host's own user benches q, so the Host shows only b above its line.
        link.send(.topics(TopicContents(records: [record("b", key: farKey), record("q", key: farBench)],
                                        benchLine: BenchLinePlace(order: 9, sortKey: SortKey(farLine)))))
        // The Sidebar hides the Bench, so q comes from the one Board's cut.
        let q = try XCTUnwrap(app.store.board.oneBoardCards?.below.lazy.compactMap { item -> BoardModel.EnvironmentCard? in
            if case .environmentCard(let card) = item, card.card == .topic("q") { return card }
            return nil
        }.first)
        app.store.moveCard(q, .up)
        await app.until("Move Up of q did not reach the Host: \(link.requests)") { link.requests.contains { $0.target == .topic(.id("q")) } }
        XCTAssertEqual(link.requests.map(\.target), [.topic(.id("q"))], "only the user's own move goes to the Host")
    }

    // MARK: Hints, card keys, the rail and the drag across Hosts

    func testTheCardKeysAndTheRailReachTheCardsOfEveryShownEnvironmentAndGoThereInTheSameAppWindow() async throws {
        let (app, _) = try await heldBoard()
        let b = try XCTUnwrap(card("b", of: app))
        let targets = app.store.quickSwitchTargets
        XCTAssertEqual(targets.cards.prefix(3), [.topic("a"), .environmentCard(b.id), .topic("c")], "⌃2 is the Host's b")
        XCTAssertEqual(targets.topics, Array(targets.cards.prefix(3)), "Next Topic steps through the cards of every shown Environment")
        XCTAssertEqual(app.store.board.itemsAboveBenchLine.map(\.quickSwitchTarget), Array(targets.cards.prefix(3)),
                       "the rail has a cell for each, in the one Board's order")
        app.store.quickSwitch(.card(2))
        XCTAssertEqual(app.store.activeEnvironment, hetzner, "the card key of the Host's card makes the Location's Environment the Host")
    }

    func testADropPutsAnOwnCardOrAHostsCardBetweenItsNewNeighboursOfAnyEnvironment() async throws {
        let (app, link) = try await heldBoard()
        let b = try XCTUnwrap(card("b", of: app))
        app.store.drop(.card(.topic("c")), at: .before(.environmentCard(b.id)))
        await app.until("the drop did not put c above the Host's b: \(app.board)") { app.board.prefix(3) == ["a", "c", "b on Hetzner"] }
        XCTAssertTrue(link.requests.isEmpty, "the own card's drop goes to its own Environment only")

        app.store.drop(.environmentCard(b.id), at: .before(.card(.topic("a"))))
        await app.until("the drop of the Host's card was not sent to the Host") { !link.requests.isEmpty }
        guard case .putCard(let key) = link.requests[0].command else { return XCTFail("\(link.requests[0]) is no put_card") }
        XCTAssertEqual(link.requests[0].target, .topic(.id("b")))
        XCTAssertTrue(key < (try XCTUnwrap(try app.record("a")?.sortKey)), "the Host's b goes above a, \(key)")
    }

    // MARK: Host state

    private struct ReadFailed: Error {}

    private func states(of app: AppHarness) -> [String: HostState] {
        Dictionary((app.store.shownStates ?? []).map { ($0.name, $0.state) }, uniquingKeysWith: { first, _ in first })
    }

    func testOneShownEnvironmentHasNoStatusButton() async throws {
        let app = try AppHarness(self, topics: [AppHarness.topic("a", order: 1)])
        try await app.recordsRead()
        XCTAssertNil(app.store.shownStates, "with one Environment shown the header shows the Environment badge of today")
    }

    func testAShownHostIsConnectingUntilItsFirstReadAndShowsASpinnerOnlyAfterHalfASecond() async throws {
        let app = try AppHarness(self, topics: [AppHarness.topic("a", order: 1)])
        try await app.recordsRead()
        let link = try host([])
        link.initial = []
        var release: CheckedContinuation<Void, Never>?
        link.afterRead = { await withCheckedContinuation { release = $0 } }
        app.show(hetzner, link: link)
        XCTAssertEqual(states(of: app), ["Local": .live, "Hetzner": .connecting(isSlow: false)])
        XCTAssertEqual(app.store.shownStates?.map(\.name), ["Local", "Hetzner"], "in the order of the Environment menu")
        XCTAssertEqual(EnvironmentStatusLabel.notLive(app.store.shownStates ?? []), 0, "a quick connect shows nothing")

        app.clock.advance(by: .milliseconds(499))
        XCTAssertEqual(states(of: app)["Hetzner"], .connecting(isSlow: false))
        app.clock.advance(by: .milliseconds(1))
        XCTAssertEqual(states(of: app)["Hetzner"], .connecting(isSlow: true))
        XCTAssertEqual(EnvironmentStatusLabel.notLive(app.store.shownStates ?? []), 1, "the button counts a slow connect")

        await app.until("the first read did not start") { release != nil }
        release?.resume()
        await app.until("the read did not make the Host live") { self.states(of: app)["Hetzner"] == .live }
        XCTAssertEqual(EnvironmentStatusLabel.notLive(app.store.shownStates ?? []), 0)
        link.send(.topics(TopicContents(records: [record("b", key: SortKey(legacyOrder: 2).rawValue)])))
        XCTAssertEqual(card("b", of: app)?.environment.state, .live, "a live Host's cards are not dimmed")
    }

    func testAShownHostOpensAnotherMasterAfterABreakWithoutATap() async throws {
        let app = try AppHarness(self, topics: [AppHarness.topic("a", order: 1)])
        try await app.recordsRead()
        let link = try host([record("b", key: SortKey(legacyOrder: 2).rawValue)])
        app.show(hetzner, link: link)
        await app.until("the Host did not go live") { self.states(of: app)["Hetzner"] == .live }
        link.send(.unreachable(TmuxError.failed(status: 255, stderr: "Connection reset by peer")))
        XCTAssertEqual(link.listingOpens, 2)
        XCTAssertEqual(states(of: app)["Hetzner"], .live)
        XCTAssertNotNil(card("b", of: app))
    }

    func testARefusedHostOnTheBoardSaysWhyAndWaitsForTheUser() async throws {
        let app = try AppHarness(self, topics: [])
        try await app.recordsRead()
        let link = FakeEnvironmentLink(isOnThisMac: false)
        link.initial = []
        app.show(hetzner, link: link)
        link.send(.unreachable(TmuxError.failed(status: 255, stderr: "Permission denied (publickey).")))
        app.clock.advance(by: .seconds(90))
        XCTAssertEqual(link.listingOpens, 1)
        XCTAssertEqual(states(of: app)["Hetzner"]?.repair?.rawValue, "Sign in with SSH")
        XCTAssertTrue(states(of: app)["Hetzner"]?.words(of: "Hetzner").contains("Permission denied") == true)
        let refused = try XCTUnwrap(app.store.shownStates?.last)
        app.store.repairHost(refused)
        XCTAssertEqual(app.store.activeEnvironment?.name, "Hetzner")
        XCTAssertEqual(HostState.refused(DisconnectCause(.serverMissing)).repair, .config)
        XCTAssertEqual(HostState.refused(DisconnectCause(.hostKey)).repair, .signIn)
    }

    func testTheBoardRetriesQuietlyForTenSecondsThenOffersTryNowAndStopsWhenHidden() async throws {
        let app = try AppHarness(self, topics: [])
        try await app.recordsRead()
        let link = FakeEnvironmentLink(isOnThisMac: false)
        link.initial = []
        app.show(hetzner, link: link)
        let loss = EnvironmentEvent.unreachable(TmuxError.failed(status: 255, stderr: "Connection timed out"))
        link.send(loss)
        XCTAssertEqual(link.listingOpens, 2)
        for (index, seconds) in [1, 2, 5].enumerated() {
            link.send(loss)
            app.clock.advance(by: .seconds(seconds))
            XCTAssertEqual(link.listingOpens, index + 3)
        }
        link.send(loss)
        app.clock.advance(by: .milliseconds(1999))
        XCTAssertEqual(states(of: app)["Hetzner"], .connecting(isSlow: false))
        app.clock.advance(by: .milliseconds(1))
        let shown = try XCTUnwrap(app.store.shownStates?.last)
        XCTAssertEqual(shown.state.words(of: "Hetzner"), "Reconnecting to Hetzner")
        app.store.tryAgain(shown)
        XCTAssertEqual(link.listingOpens, 6)
        link.send(loss)
        app.hide(hetzner)
        app.clock.advance(by: .seconds(90))
        XCTAssertEqual(link.listingOpens, 6)
    }

    func testAnActionEndsTheBoardsQuietWaitAndAnAnswerStopsTheRetries() async throws {
        let app = try AppHarness(self, topics: [])
        try await app.recordsRead()
        let link = FakeEnvironmentLink(isOnThisMac: false)
        link.initial = []
        app.show(hetzner, link: link)
        let shown = try XCTUnwrap(app.store.shownEnvironments.first)
        let loss = EnvironmentEvent.unreachable(TmuxError.failed(status: 255, stderr: "Connection timed out"))
        link.send(loss)
        link.send(loss)
        shown.userActed()
        XCTAssertEqual(shown.state, .reconnecting)
        link.send(.topics(TopicContents(records: [])))
        app.clock.advance(by: .seconds(90))
        XCTAssertEqual(link.listingOpens, 2)
        XCTAssertEqual(shown.state, .live)
    }

    func testTheBoardChecksTheHostOnWakeAndWaitsEightSeconds() async throws {
        let app = try AppHarness(self, topics: [])
        try await app.recordsRead()
        let link = try host([])
        app.show(hetzner, link: link)
        let shown = try XCTUnwrap(app.store.shownEnvironments.first)
        await app.until("the Host did not go live") { shown.state.isLive }
        var resume: CheckedContinuation<Void, Never>?
        link.afterRead = { await withCheckedContinuation { resume = $0 } }
        shown.didWake()
        await app.until("no wake check") { resume != nil }
        link.afterRead = nil
        app.clock.advance(by: .milliseconds(7999))
        XCTAssertEqual(link.listingOpens, 1)
        app.clock.advance(by: .milliseconds(1))
        XCTAssertEqual(link.listingOpens, 2)
        resume?.resume()
    }

    func testAnUnreachableHostsCardsWarnAndTryAgainReadsIt() async throws {
        let app = try AppHarness(self, topics: [AppHarness.topic("a", order: 1)])
        try await app.recordsRead()
        let link = try host([record("b", key: SortKey(legacyOrder: 2).rawValue)])
        app.show(hetzner, link: link)
        await app.until("the Host did not go live") { self.states(of: app)["Hetzner"] == .live }
        XCTAssertEqual(link.listingOpens, 1, "a shown Host opens its link to list it, with no Terminal there (ADR 0142)")
        let live = try XCTUnwrap(card("b", of: app))
        XCTAssertFalse(app.store.canTryAgain(live.environment), "a live Host has no Try Again")

        link.send(.unreachable(ReadFailed()))
        let b = try XCTUnwrap(card("b", of: app), "an unreachable Host keeps its last cards")
        XCTAssertEqual(b.environment.state, .unreachable)
        XCTAssertTrue(b.environment.state.isWarning, "its cards show ⚠")
        XCTAssertEqual(b.environment.spoken, ", on Hetzner, unreachable")
        XCTAssertTrue(app.store.canTryAgain(b.environment), "its card menu offers Try Again")
        XCTAssertEqual(EnvironmentStatusLabel.spoken(on: "Local", app.store.shownStates ?? []), "Local, 2 Environments shown, 1 not live")
        XCTAssertEqual(HostState.unreachable.words(of: "Hetzner"), "Could not reach Hetzner")

        app.store.tryAgain(b.environment)
        XCTAssertEqual(card("b", of: app)?.environment.state, .connecting(isSlow: false), "Try Again connects, the cards stay dimmed")
        await app.until("Try Again did not read the Host again") { self.states(of: app)["Hetzner"] == .live }
        XCTAssertEqual(link.restarts, 0, "a Host whose server runs is only read again")
        XCTAssertEqual(link.listingOpens, 2, "Try Again opens a master that ended again")
    }

    func testAReadThatFindsTheLinkNotReadyLeavesTheHostConnecting() async throws {
        let app = try AppHarness(self, topics: [AppHarness.topic("a", order: 1)])
        try await app.recordsRead()
        let link = FakeEnvironmentLink(isOnThisMac: false)
        app.show(hetzner, link: link)
        link.send(.unreachable(TmuxError.notReady))
        XCTAssertEqual(states(of: app)["Hetzner"], .connecting(isSlow: false))
    }

    func testASessionsOnlyHostHasNoCardsAndTryAgainStartsItsServerAgain() async throws {
        let app = try AppHarness(self, topics: [AppHarness.topic("a", order: 1)])
        try await app.recordsRead()
        let link = try host([record("b", key: SortKey(legacyOrder: 2).rawValue)])
        app.show(hetzner, link: link)
        await app.until("the Board did not list the Host's card") { app.board.contains("b on Hetzner") }

        link.serverCannotRun(.tooOld("0.1"))
        XCTAssertEqual(app.board, ["a", "bench line"], "a Sessions-only Host has no cards")
        XCTAssertEqual(states(of: app)["Hetzner"], .sessionsOnly(.tooOld("0.1")))
        XCTAssertEqual(HostState.sessionsOnly(.tooOld("0.1")).words(of: "Hetzner"),
                       "Topics are unavailable: the Host's muxify is too old (0.1)", "the menu shows the reason's words")
        let shown = try XCTUnwrap(app.store.shownStates?.last)
        XCTAssertTrue(app.store.canTryAgain(shown))

        app.store.tryAgain(shown)
        XCTAssertEqual(link.restarts, 1, "Try Again starts the Host Server again")
        link.send(.topics(TopicContents(records: [record("b", key: SortKey(legacyOrder: 2).rawValue)])))
        await app.until("the Host's cards did not come back") { app.board.contains("b on Hetzner") }
        XCTAssertEqual(states(of: app)["Hetzner"], .live)
    }

    func testAHostServerThatStopsThreeTimesInAMinuteLeavesTheHostSessionsOnly() async throws {
        let app = try AppHarness(self, topics: [AppHarness.topic("a", order: 1)])
        try await app.recordsRead()
        let link = try host([record("b", key: SortKey(legacyOrder: 2).rawValue)])
        app.show(hetzner, link: link)
        await app.until("the Host did not go live") { self.states(of: app)["Hetzner"] == .live }
        link.send(.serverStopped(lastLine: "panic"))
        link.send(.serverStopped(lastLine: "panic"))
        XCTAssertEqual(link.restarts, 2, "each of the first two stops starts the server again")
        XCTAssertEqual(states(of: app)["Hetzner"], .live)
        link.send(.serverStopped(lastLine: "panic"))
        XCTAssertEqual(link.restarts, 2)
        XCTAssertEqual(states(of: app)["Hetzner"], .sessionsOnly(.stoppedRepeatedly("panic")))
        XCTAssertFalse(app.board.contains("b on Hetzner"))
    }
}
