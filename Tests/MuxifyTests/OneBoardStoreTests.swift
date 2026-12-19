import AppKit
import XCTest
@testable import MuxifyCore

/// The one Board of several shown Environments (ADR 0141). Until the Environment menu can show one, only these tests
/// call `show`; each gives the store the link of a second Environment.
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
        app.store.show(hetzner, link: link)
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

        app.store.hide(hetzner)
        XCTAssertEqual(app.board, ["a", "c", "bench line"], "a hidden Environment leaves no card")
        XCTAssertNil(app.store.board.cardEnvironment)
        await app.until("the hidden Environment's link was not retired") { link.isRetired }
    }

    func testAHostWithoutKeysIsOneBlockAtTheEndOfItsGroupAndAChangeOnTheHostShowsAtOnce() async throws {
        let app = try AppHarness(self, topics: [AppHarness.topic("a", order: 1), AppHarness.topic("c", order: 3)])
        try await app.recordsRead()
        let link = try host([record("y", key: nil), record("x", key: nil)])
        app.store.show(hetzner, link: link)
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
        app.store.show(hetzner, link: link)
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
        app.store.show(hetzner, link: link)
        await app.until("the Board did not list the Host's cards") { app.board.contains("y on Hetzner") }
        let x = try XCTUnwrap(card("x", of: app))
        XCTAssertFalse(app.store.board.steps(of: x).canMove(.up), "x is first of its own Host's cards")
        app.store.moveCard(x, .down)
        await app.until("Move Down was not sent to the Host") { !link.requests.isEmpty }
        XCTAssertEqual(link.requests.map(\.command), [.moveCard(.down)], "the Host moves the card with move_card")
    }
}
