import AppKit
import XCTest
@testable import MuxifyCore

/// The Environment menu's show switches as an App Window follows them (ADR 0144): it shows what the app gives it, and
/// its Location stays on a shown Environment.
@MainActor
final class ShowSwitchStoreTests: XCTestCase {
    private let hetzner = RemoteEnvironment(name: "Hetzner", host: "hetzner", username: "user")

    /// The App Window on this Mac with Topic a, and Hetzner's link with Topic b and a Session in it.
    private func localWithHetzner() throws -> (AppHarness, OtherEnvironment) {
        let app = try AppHarness(self, topics: [AppHarness.topic("a", order: 1)])
        let other = try app.environment(hetzner, topics: [AppHarness.topic("b", order: 2)], onThisMac: false)
        try other.tmux.setOption(other.tmux.newSession("b"), "@muxify_topic", "b")
        return (app, other)
    }

    func testHidingTheLocationsEnvironmentMovesTheLocationToAShownOne() async throws {
        let (app, other) = try localWithHetzner()
        try await app.recordsRead()
        app.store.showEnvironments([hetzner])
        XCTAssertEqual(app.store.activeEnvironment, hetzner, "the Location goes to the shown Environment")
        await app.until("the Board did not list Hetzner's cards alone: \(app.board)") { app.board == ["b", "bench line"] }
        XCTAssertNil(app.store.shownStates, "one Environment shown: the badge of today")
        await app.until("the hidden Local's link was not retired") { app.link.isRetired }
        XCTAssertEqual(other.link.listingOpens, 1, "the shown Host opened its link to list before the visit")
    }

    func testAShownHostWhoseConfigChangedIsShownAgainThroughANewLink() async throws {
        let (app, other) = try localWithHetzner()
        app.show(hetzner, link: other.link)
        await app.until("the Board did not list Hetzner's card") { app.board.contains("b on Hetzner") }

        let moved = RemoteEnvironment(name: "Hetzner", host: "hetzner-2", username: "user")
        let next = try app.environment(moved, topics: [AppHarness.topic("b2", order: 2)], onThisMac: false)
        app.store.showEnvironments([nil, moved])
        await app.until("the edited Host was not shown again: \(app.board)") { app.board.contains("b2 on Hetzner") }
        XCTAssertFalse(app.board.contains("b on Hetzner"))
        await app.until("the old link was not retired") { other.link.isRetired }
        XCTAssertEqual(next.link.listingOpens, 1)
    }

    func testTheMenuListsEveryEnvironmentWithItsSwitchAndItsState() async throws {
        let (app, other) = try localWithHetzner()
        try app.writeConfig("remote_environments:\n  - name: Hetzner\n    host: hetzner\n    username: user\n"
                            + "  - name: Studio\n    host: studio\n    username: user\n")
        XCTAssertEqual(app.store.environmentMenu.map(\.title), ["Local: Live", "Hetzner: Hidden", "Studio: Hidden"])
        XCTAssertEqual(app.store.environmentMenu.map(\.canToggle), [false, true, true], "the last shown Environment stays shown")

        app.show(hetzner, link: other.link)
        await app.until("Hetzner did not go live") { app.store.environmentMenu.map(\.title) == ["Local: Live", "Hetzner: Live", "Studio: Hidden"] }
        XCTAssertEqual(app.store.environmentMenu.map(\.canToggle), [true, true, true])
        other.link.send(.unreachable(TmuxError.timedOut))
        let row = try XCTUnwrap(app.store.environmentMenu.first { $0.name == "Hetzner" })
        XCTAssertEqual(row.title, "Hetzner: Could not reach Hetzner")
        XCTAssertEqual(row.icon, "exclamationmark.triangle")
        XCTAssertTrue(app.store.canTryAgain(try XCTUnwrap(row.cardEnvironment)), "the row has Try Again")
    }

    /// A request to Local carries Local's SessionPaths (ADR 0142). A Local that is shown beside a Host's Location
    /// finds them itself, so it needs no App Window on Local that found them first.
    func testALocalShownBesideAHostsLocationFindsLocalsSessionPaths() async throws {
        let root = try TestDirectory()
        let before = ProcessInfo.processInfo.environment["XDG_STATE_HOME"]
        setenv("XDG_STATE_HOME", root.url.appendingPathComponent("state").path, 1)
        addTeardownBlock { if let before { setenv("XDG_STATE_HOME", before, 1) } else { unsetenv("XDG_STATE_HOME") } }
        try FileManager.default.createDirectory(at: root.url.appendingPathComponent("local/alpha"), withIntermediateDirectories: true)
        let (app, _) = try localWithHetzner()
        try await app.recordsRead()
        app.store.showEnvironments([hetzner])
        await app.until("the Location did not go to Hetzner") { app.board == ["b", "bench line"] }
        try app.writeConfig("sessions:\n  paths:\n    - path: \(root.url.path)/local/*\n")

        let local = FakeEnvironmentLink.local(tmux: app.tmux, topics: app.topics)
        local.runsRequests = true
        local.sessionPathAnswer = { SessionPathDiscovery.output(for: $0) }
        app.show(nil, link: local)
        await app.until("Local's card was not shown: \(app.board)") { app.board.contains("a on Local") }
        await app.until("the shown Local did not find its SessionPaths") { app.store.configStore.config.sessionPaths.map(\.name) == ["alpha"] }
        XCTAssertEqual(local.sessionPathLooks, 1)
        let card = try XCTUnwrap(app.store.board.list.lazy.compactMap { item -> BoardModel.EnvironmentCard? in
            if case .environmentCard(let card) = item, card.card == .topic("a") { return card }
            return nil
        }.first)
        app.store.moveCard(card, .down)
        await app.until("Move Down of Local's card did not go to Local") { !local.services.isEmpty }
        XCTAssertEqual(local.services.last?.sessionPaths.map(\.name), ["alpha"], "Local's request carries Local's SessionPaths")
    }
}
