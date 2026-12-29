import AppKit
import XCTest
@testable import MuxifyCore

/// The Terminal follows the Location's Environment (ADR 0142).
@MainActor
final class TerminalFollowsStoreTests: XCTestCase {
    private let hetzner = RemoteEnvironment(name: "Hetzner", host: "hetzner", username: "user")

    /// The App Window on this Mac in Topic a, with Topic c below, and Hetzner shown beside it: Hetzner has Topic b with a Session in it.
    private func twoEnvironments() async throws -> (AppHarness, OtherEnvironment) {
        let app = try AppHarness(self, topics: [AppHarness.topic("a", order: 1), AppHarness.topic("c", order: 3)])
        let window = try app.session("a", topic: "a")
        try await app.show(window)
        let other = try app.environment(hetzner, topics: [AppHarness.topic("b", order: 2)], onThisMac: false)
        let session = other.tmux.newSession("b")
        try other.tmux.setOption(session, "@muxify_topic", "b")
        app.show(hetzner, link: other.link)
        await app.until("the Board did not list Hetzner's card: \(app.board)") { app.board.contains("b on Hetzner") }
        return (app, other)
    }

    private func card(_ id: String, of app: AppHarness) -> BoardModel.EnvironmentCard? {
        app.store.board.list.lazy.compactMap { item -> BoardModel.EnvironmentCard? in
            if case .environmentCard(let card) = item, card.card == .topic(id) { return card }
            return nil
        }.first
    }

    /// The Session that the App Window's Terminal shows on `tmux`.
    private func terminalSession(on tmux: FakeTmux, of app: AppHarness) -> String? {
        guard let tty = app.store.terminal?.ttyName else { return nil }
        return tmux.clients.first { $0.tty == tty && !$0.isControl }.flatMap { client in
            tmux.windows.first { $0.sessionID == client.sessionID }?.sessionName
        }
    }

    private func go(to id: String, of app: AppHarness, file: StaticString = #filePath, line: UInt = #line) throws {
        app.store.go(to: try XCTUnwrap(card(id, of: app), "no card \(id): \(app.board)", file: file, line: line))
    }

    func testTheTopicStripAndThePaletteStepsNameTheHostOnlyWhileSeveralEnvironmentsAreShown() async throws {
        let (app, _) = try await twoEnvironments()
        app.store.sidebarMode = .board
        app.store.toggleSidebarRail()
        XCTAssertEqual(app.store.headerTopicStrip?.title, "a")
        XCTAssertNil(app.store.headerTopicStrip?.host, "Local has no name")
        app.palette.run("Rename Topic…")
        XCTAssertEqual(app.palette.breadcrumb, "a › Rename")
        app.palette.close()

        try go(to: "b", of: app)
        await app.until("the Location did not go to b") { app.store.board.activeTopic == .topic("b") }
        XCTAssertEqual(app.store.headerTopicStrip?.host, "Hetzner")
        app.palette.run("Rename Topic…")
        XCTAssertEqual(app.palette.breadcrumb, "Hetzner · b › Rename")
        app.palette.run("Choose Unbenched…")
        XCTAssertEqual(app.palette.breadcrumb, "Choose Unbenched › Check", "its rows name the Environment of each card")
        app.palette.close()

        app.hide(nil)
        await app.until("Local did not hide") { app.store.shownStates == nil }
        XCTAssertNil(app.store.headerTopicStrip?.host, "one Environment shown: no name")
        app.palette.run("Rename Topic…")
        XCTAssertEqual(app.palette.breadcrumb, "b › Rename")
    }

    func testAPressOnAHostsCardGoesThereInTheSameWindowAndAPressBackShowsTheKeptTerminal() async throws {
        let (app, other) = try await twoEnvironments()
        let local = try XCTUnwrap(app.store.terminal as? FakeTerminal)

        try go(to: "b", of: app)
        await app.until("the Terminal did not attach to Hetzner's b") { self.terminalSession(on: other.tmux, of: app) == "b" }
        XCTAssertEqual(app.store.activeEnvironment, hetzner, "the Location's Environment is Hetzner")
        await app.until("the Location did not go to b: \(String(describing: app.store.board.activeTopic)), \(app.board), \(String(describing: app.store.selectedWindowID)), \(app.store.windows.map(\.id))") { app.store.board.activeTopic == .topic("b") }
        XCTAssertEqual(app.board, ["a on Local", "b", "c on Local", "bench line"], "the Board keeps its order; Local's card names Local")
        XCTAssertFalse(local.processExited, "the Local Terminal stays for the next visit")
        XCTAssertFalse(app.link.isRetired, "the Local link stays")
        let host = try XCTUnwrap(app.store.terminal as? FakeTerminal)

        try go(to: "a", of: app)
        XCTAssertTrue(app.store.terminal === local, "the visit back shows the kept Local Terminal")
        XCTAssertEqual([local.checks, host.checks], [1, 0], "only the kept Terminal that shows again finds out whether its Client answers")
        XCTAssertNil(app.store.activeEnvironment)
        await app.until("the Location did not go back to a") { app.store.board.activeTopic == .topic("a") }
        XCTAssertEqual(app.tmux.clients.filter { !$0.isControl }.count, 1, "no second attachment to this Mac")
        XCTAssertFalse(host.processExited, "Hetzner's Terminal stays for the next visit")

        try go(to: "b", of: app)
        XCTAssertTrue(app.store.terminal === host, "the next visit shows the kept Hetzner Terminal")
        XCTAssertEqual(other.tmux.clients.filter { !$0.isControl }.count, 1, "no second attachment to Hetzner")
    }

    func testACardOfTheLeftEnvironmentStillRunsItsActionsThere() async throws {
        let (app, other) = try await twoEnvironments()
        try go(to: "b", of: app)
        await app.until("the Terminal did not attach to Hetzner's b") { self.terminalSession(on: other.tmux, of: app) == "b" }

        let sentToHetzner = other.link.requests.count
        let a = try XCTUnwrap(card("a", of: app))
        app.store.moveCard(a, .down)
        await app.until("Move Down of Local's card did not go to Local") { app.link.requests.contains { $0.target == .topic(.id("a")) } }
        XCTAssertEqual(other.link.requests.count, sentToHetzner, "Hetzner got Local's move")
    }

    func testHidingAVisitedEnvironmentClosesItsTerminalAndHidingTheLocationsGoesBack() async throws {
        let (app, other) = try await twoEnvironments()
        let local = try XCTUnwrap(app.store.terminal as? FakeTerminal)
        try go(to: "b", of: app)
        await app.until("the Terminal did not attach to Hetzner's b") { self.terminalSession(on: other.tmux, of: app) == "b" }
        let host = try XCTUnwrap(app.store.terminal as? FakeTerminal)

        app.hide(hetzner)
        XCTAssertTrue(app.store.terminal === local, "hiding the Location's Environment goes to the other shown one")
        XCTAssertNil(app.store.activeEnvironment)
        XCTAssertEqual(app.board, ["a", "c", "bench line"])
        await app.until("hiding an Environment did not retire its link and close its Terminal") {
            other.link.isRetired && host.processExited
        }
        XCTAssertFalse(local.processExited)
    }

    func testHidingTheOnlyShownEnvironmentDoesNothing() async throws {
        let (app, other) = try await twoEnvironments()
        app.hide(hetzner)
        await app.until("the hidden Environment's link was not retired") { other.link.isRetired }
        app.hide(nil)
        XCTAssertNil(app.store.activeEnvironment)
        XCTAssertNotNil(app.store.terminal)
        XCTAssertFalse(app.link.isRetired, "the App Window keeps the Location's Environment")
    }

    func testAKeptTerminalWhoseClientEndedAttachesAgainOnTheNextVisit() async throws {
        let (app, other) = try await twoEnvironments()
        let local = try XCTUnwrap(app.store.terminal as? FakeTerminal)
        try go(to: "b", of: app)
        await app.until("the Terminal did not attach to Hetzner's b") { self.terminalSession(on: other.tmux, of: app) == "b" }

        local.exit()
        try go(to: "a", of: app)
        await app.until("the visit did not attach a new Local Terminal") {
            app.store.terminal.map { $0 !== local && !$0.processExited } ?? false
        }
        await app.until("the new Terminal does not show a") { self.terminalSession(on: app.tmux, of: app) == "a" }
    }

    func testNextTopicStepsIntoTheCardsOfEveryShownEnvironment() async throws {
        let (app, other) = try await twoEnvironments()
        XCTAssertTrue(app.store.quickSwitchTargets.topics.contains { if case .environmentCard = $0 { true } else { false } },
                      "the Topic steps reach Hetzner's card")
        app.store.step(.topic, .next)
        await app.until("Next Topic did not go to Hetzner's b") { self.terminalSession(on: other.tmux, of: app) == "b" }
        XCTAssertEqual(app.store.activeEnvironment, hetzner)
    }

    func testWithSeveralShownTheWindowRunsWithTheLocalConfigAndTheHostsFolders() async throws {
        let (app, other) = try await twoEnvironments()
        try app.writeConfig("ui:\n  status_line:\n    enabled: false\nsessions:\n  paths:\n    - path: /local\n")
        try go(to: "b", of: app)
        await app.until("the Terminal did not attach to Hetzner's b") { self.terminalSession(on: other.tmux, of: app) == "b" }
        other.link.send(.config(.host(HostConfig(path: "/home/u/.config/muxify/config.yaml", home: "/home/u",
                                                 text: "ui:\n  status_line:\n    enabled: true\nsessions:\n  paths:\n    - path: /srv\n"))))
        XCTAssertFalse(app.store.config.statusLine.enabled, "the window keeps the local `ui`")
        XCTAssertEqual(app.store.config.sessionRoots.map(\.path), ["/srv"], "the Host's folders come from the Host's Config")

        app.hide(hetzner)
        XCTAssertEqual(app.store.config.sessionRoots.map(\.path), ["/local"], "with one Environment shown, as before")
    }

    func testARequestToLocalCarriesLocalsFoldersWhileTheLocationIsOnAHost() async throws {
        let root = try TestDirectory()
        let before = ProcessInfo.processInfo.environment["XDG_STATE_HOME"]
        setenv("XDG_STATE_HOME", root.url.appendingPathComponent("state").path, 1)
        addTeardownBlock { if let before { setenv("XDG_STATE_HOME", before, 1) } else { unsetenv("XDG_STATE_HOME") } }
        for folder in ["local/alpha", "host/beta"] {
            try FileManager.default.createDirectory(at: root.url.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        let (app, other) = try await twoEnvironments()
        app.link.sessionPathAnswer = { SessionPathDiscovery.output(for: $0) }
        other.link.sessionPathAnswer = { SessionPathDiscovery.output(for: $0) }
        try app.writeConfig("sessions:\n  paths:\n    - path: \(root.url.path)/local/*\nworktrees:\n  root_path: /local/worktrees\n")
        app.store.refreshSessionPaths()
        await app.until("Local's look did not find alpha") { app.store.sessionPaths.map(\.name) == ["alpha"] }
        try go(to: "b", of: app)
        await app.until("the Terminal did not attach to Hetzner's b") { self.terminalSession(on: other.tmux, of: app) == "b" }
        other.link.send(.config(.host(HostConfig(path: "/home/u/.config/muxify/config.yaml", home: "/home/u",
                                                 text: "sessions:\n  paths:\n    - path: \(root.url.path)/host/*\nworktrees:\n  root_path: /srv/worktrees\n"))))
        app.store.refreshSessionPaths()
        await app.until("Hetzner's look did not find beta") { app.store.sessionPaths.map(\.name) == ["beta"] }

        app.store.moveCard(try XCTUnwrap(card("a", of: app)), .down)
        await app.until("Move Down of Local's card did not go to Local") { !app.link.services.isEmpty }
        let service = try XCTUnwrap(app.link.services.last)
        XCTAssertEqual(service.sessionPaths.map(\.name), ["alpha"], "Local's request carries Local's SessionPaths, not Hetzner's")
        XCTAssertEqual(service.worktreesRoot, "/local/worktrees", "Local's request carries Local's Muxify Worktrees' folder")
    }
}
