import XCTest
@testable import MuxifyCore

/// New Topic and New Worktree make the new thing on the Target, Local until the user picks another machine (ADR 0150).
@MainActor
final class PlacingTests: XCTestCase {
    private let hetzner = RemoteEnvironment(name: "Hetzner", host: "hetzner", username: "user")

    /// The App Window on this Mac in Topic a, with Hetzner and its Topic b shown beside it.
    private func twoEnvironments() async throws -> (AppHarness, OtherEnvironment) {
        let app = try AppHarness(self, topics: [AppHarness.topic("a", order: 1)])
        try await app.show(app.session("a", topic: "a"))
        let other = try app.environment(hetzner, topics: [AppHarness.topic("b", order: 2)], onThisMac: false)
        try other.tmux.setOption(other.tmux.newSession("b"), "@muxify_topic", "b")
        app.show(hetzner, link: other.link)
        await app.until("the Board did not list Hetzner's card: \(app.board)") { app.board.contains("b on Hetzner") }
        return (app, other)
    }

    private func visitHetzner(_ app: AppHarness) async throws {
        let card = try XCTUnwrap(app.store.board.list.lazy.compactMap { item -> BoardModel.EnvironmentCard? in
            if case .environmentCard(let card) = item, card.card == .topic("b") { return card }
            return nil
        }.first)
        app.store.go(to: card)
        await app.until("the Location did not go to b") { app.store.activeEnvironment == self.hetzner && app.store.board.activeTopic == .topic("b") }
    }

    private func machines(_ app: AppHarness) -> [String] { app.store.palette.machineButtons.map(\.environment.name) }
    private func target(_ app: AppHarness) -> String? { app.store.palette.placingMachine?.environment.name }

    @discardableResult
    private func press(_ keys: String, _ app: AppHarness) throws -> Bool {
        app.store.palette.handleMachineKey(try KeyTrigger(keys))
    }

    private func titles(_ topics: TopicStore) throws -> [String?] { try topics.read().records.map(\.title) }

    // MARK: The Target

    func testTheMachineKeysPickTheTargetAndThePickLastsUntilThePaletteCloses() async throws {
        let (app, _) = try await twoEnvironments()
        app.palette.run("New Topic…")
        XCTAssertEqual(machines(app), ["Local", "Hetzner"])
        XCTAssertEqual(target(app), "Local")

        XCTAssertTrue(try press("opt+2", app))
        XCTAssertEqual(target(app), "Hetzner")
        XCTAssertEqual(app.palette.breadcrumb?.hasPrefix("Hetzner · "), true, "\(String(describing: app.palette.breadcrumb))")
        XCTAssertTrue(try press("opt+9", app), "a machine key with no button must not reach the App Window")
        XCTAssertEqual(target(app), "Hetzner")

        app.palette.type("")
        app.palette.back()
        XCTAssertEqual(machines(app), [], "Commands makes nothing")
        app.palette.type("New Topic")
        app.palette.press("command-New Topic…")
        XCTAssertEqual(target(app), "Hetzner", "the pick lasts while the palette is open")

        app.palette.close()
        app.palette.run("New Topic…")
        XCTAssertEqual(target(app), "Local", "a new palette starts on Local")
    }

    func testOneShownEnvironmentHasNoMachineButtons() async throws {
        let app = try AppHarness(self, topics: [AppHarness.topic("a", order: 1)])
        try await app.show(app.session("a", topic: "a"))
        app.palette.run("New Topic…")
        XCTAssertEqual(machines(app), [])
        XCTAssertFalse(try press("opt+1", app))
        app.palette.type("Ideas")
        app.palette.accept()
        try await app.until("the Topic was not made") { try self.titles(app.topics).contains("Ideas") }
        await app.until("Add a Session did not open") { app.palette.breadcrumb?.contains("Ideas") == true }
    }

    // MARK: New Topic

    func testNewTopicOnAHostGoesThereAndOpensAddASession() async throws {
        let (app, other) = try await twoEnvironments()
        app.palette.run("New Topic…")
        XCTAssertTrue(try press("opt+2", app))
        app.palette.type("Ideas")
        app.palette.accept()
        await app.until("Add a Session did not open on Hetzner: \(String(describing: app.palette.breadcrumb))") {
            app.store.activeEnvironment == self.hetzner && app.palette.breadcrumb?.contains("Ideas") == true
        }
        XCTAssertTrue(try titles(other.topics).contains("Ideas"))
        XCTAssertFalse(try titles(app.topics).contains("Ideas"))
        try await app.until("the Location did not go to the new Topic") {
            if case .topic(let id)? = app.store.board.activeTopic { return try other.topics.read().records.first { $0.id == id }?.title == "Ideas" }
            return false
        }
        XCTAssertEqual(app.alerts, [])
    }

    func testNewTopicGoesToLocalWhileTheLocationIsOnAHost() async throws {
        let (app, other) = try await twoEnvironments()
        try await visitHetzner(app)
        app.palette.run("New Topic…")
        XCTAssertEqual(target(app), "Local")
        app.palette.type("Ideas")
        app.palette.accept()
        await app.until("Add a Session did not open on Local") {
            app.store.activeEnvironment == nil && app.palette.breadcrumb?.contains("Ideas") == true
        }
        XCTAssertTrue(try titles(app.topics).contains("Ideas"))
        XCTAssertFalse(try titles(other.topics).contains("Ideas"))
        let ideas = try XCTUnwrap(app.topics.read().records.first { $0.title == "Ideas" }?.id)
        await app.until("the new Topic is not last on the one Board: \(app.board)") { Array(app.board.prefix(3)) == ["a", "b on Hetzner", ideas] }
    }

    func testAFailedRequestStaysInTheStepAndSaysWhy() async throws {
        let (app, other) = try await twoEnvironments()
        app.palette.run("New Topic…")
        XCTAssertTrue(try press("opt+2", app))
        app.palette.type("Ideas")
        other.link.failsRequests = TopicFailure(kind: .tmuxFailed, phase: .nothingChanged, message: "The disk is full.")
        app.palette.accept()
        await app.until("the step does not say why: \(String(describing: app.palette.note))") {
            app.palette.note == "Could not save the Topic. The disk is full."
        }
        XCTAssertEqual(app.palette.query, "Ideas")
        XCTAssertNil(app.store.activeEnvironment)
        XCTAssertEqual(app.alerts, [])
        XCTAssertTrue(try press("opt+1", app))
        XCTAssertNotEqual(app.palette.note, "Could not save the Topic. The disk is full.", "the reason is of the other machine")
    }

    func testAClosedPaletteMakesTheTopicAndTheAppWindowStays() async throws {
        let (app, other) = try await twoEnvironments()
        app.palette.run("New Topic…")
        XCTAssertTrue(try press("opt+2", app))
        app.palette.type("Ideas")
        app.palette.accept()
        app.palette.close()
        try await app.until("Hetzner did not make the Topic") { try self.titles(other.topics).contains("Ideas") }
        // A Host pushes its records after a write; this one sends them when asked.
        other.link.reloadTopics()
        await app.until("the Board did not list the new card: \(app.board)") { app.board.contains("Ideas on Hetzner") }
        XCTAssertNil(app.store.activeEnvironment)
        XCTAssertFalse(app.palette.isOpen)
    }

    func testAMachineThatIsNotLiveMakesNothing() async throws {
        let (app, other) = try await twoEnvironments()
        other.link.serverCannotRun(.tooOld("muxify 1a2b3c4 1700000000"))
        await app.until("Hetzner is still live") { app.store.paletteMachines.last?.environment.state.isLive == false }
        app.palette.run("New Topic…")
        XCTAssertTrue(try press("opt+2", app))
        app.palette.type("Ideas")
        XCTAssertFalse(app.store.palette.canAccept)
        XCTAssertEqual(app.palette.note?.contains("Hetzner"), true, "\(String(describing: app.palette.note))")
        app.palette.accept()
        XCTAssertEqual(other.link.requests, [])
        XCTAssertTrue(app.sentNothing, "no other machine takes its place")

        XCTAssertTrue(try press("opt+1", app))
        XCTAssertTrue(app.store.palette.canAccept)
    }

    // MARK: New Worktree

    func testNewWorktreeListsTheRepositoriesOfTheTargetAndMakesTheWorktreeThere() async throws {
        let root = try ownState()
        for folder in ["local/alpha", "host/beta"] {
            let path = root.url.appendingPathComponent(folder).path
            for arguments in [["init", "-q", "-b", "main", path], ["-C", path, "commit", "-q", "--allow-empty", "-m", "init"]] {
                _ = try Shell.run("/usr/bin/git", ["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgSign=false"]
                                  + arguments, directory: root.url.path)
            }
        }
        let (app, other) = try await twoEnvironments()
        app.link.sessionPathAnswer = { SessionPathDiscovery.output(for: $0) }
        other.link.sessionPathAnswer = { SessionPathDiscovery.output(for: $0) }
        try app.writeConfig("sessions:\n  paths:\n    - path: \(root.url.path)/local/*\n")
        app.store.refreshSessionPaths()
        other.link.send(.config(.host(HostConfig(path: "/home/u/.config/muxify/config.yaml", home: "/home/u",
                                                 text: "sessions:\n  paths:\n    - path: \(root.url.path)/host/*\n"))))
        await app.until("the looks did not find both repositories") {
            app.store.paletteMachines.map { $0.sessionPaths.map(\.name) } == [["alpha"], ["beta"]]
        }

        app.palette.run("New Worktree…")
        XCTAssertEqual(app.palette.rows.map(\.title.text), ["alpha"])
        XCTAssertTrue(try press("opt+2", app))
        XCTAssertEqual(app.palette.rows.map(\.title.text), ["beta"])
        app.palette.accept()
        XCTAssertEqual(machines(app), [], "the first step chose the machine")
        XCTAssertEqual(app.palette.breadcrumb, "Hetzner · New Worktree › beta")
        app.palette.type("fix")
        app.palette.accept()
        guard case .worktreeStart(let draft)? = app.store.palette.flow else { return XCTFail("no start step: \(String(describing: app.palette.breadcrumb))") }
        app.store.createWorktree(from: draft.choice, name: "fix", start: .head, on: "Hetzner")
        await app.until("Hetzner did not get the request") { !other.link.requests.isEmpty }
        guard case .createWorktree("fix", let from, .head, true)? = other.link.requests.last?.command else {
            return XCTFail("\(other.link.requests)")
        }
        XCTAssertEqual(from.map { URL(fileURLWithPath: $0).lastPathComponent }, "beta")
        XCTAssertTrue(app.link.requests.isEmpty)
    }

    // MARK: Go to…

    /// Puts the look's cache of this test in its own folder.
    private func ownState() throws -> TestDirectory {
        let root = try TestDirectory()
        let before = ProcessInfo.processInfo.environment["XDG_STATE_HOME"]
        setenv("XDG_STATE_HOME", root.url.appendingPathComponent("state").path, 1)
        addTeardownBlock { if let before { setenv("XDG_STATE_HOME", before, 1) } else { unsetenv("XDG_STATE_HOME") } }
        return root
    }

    /// Makes the folder `site`, which the Config of Hetzner names and that of Local does not.
    private func giveSite(to other: OtherEnvironment, _ app: AppHarness, in root: TestDirectory) async throws {
        try FileManager.default.createDirectory(at: root.url.appendingPathComponent("host/site"), withIntermediateDirectories: true)
        other.link.sessionPathAnswer = { SessionPathDiscovery.output(for: $0) }
        other.link.send(.config(.host(HostConfig(path: "/home/u/.config/muxify/config.yaml", home: "/home/u",
                                                 text: "sessions:\n  paths:\n    - path: \(root.url.path)/host/*\n"))))
        await app.until("the look did not find the folder") { app.store.paletteMachines.last?.sessionPaths.map(\.name) == ["site"] }
    }

    private func openGoTo(_ app: AppHarness) { app.store.palette.toggle(app.store.config.goToPalette) }

    func testGoToListsTheTopicsOfEveryMachineAndGoesToTheirs() async throws {
        let (app, _) = try await twoEnvironments()
        openGoTo(app)
        XCTAssertEqual(machines(app), ["Local", "Hetzner"])
        XCTAssertEqual(target(app), "Local")
        app.palette.type("b")
        let row = try XCTUnwrap(app.palette.rows.first { $0.id == "topic-b-on-Hetzner" }, "\(app.palette.rows.map(\.id))")
        XCTAssertTrue(row.detail.text.contains("Hetzner"), row.detail.text)
        XCTAssertEqual(app.store.palette.actions(for: row), [.jumpTo])
        app.palette.press(row.id)
        await app.until("the Location did not go to b") { app.store.activeEnvironment == self.hetzner && app.store.board.activeTopic == .topic("b") }
        XCTAssertFalse(app.palette.isOpen)
    }

    func testAFolderThatOnlyAHostHasStartsItsSessionThere() async throws {
        let root = try ownState()
        let (app, other) = try await twoEnvironments()
        try await giveSite(to: other, app, in: root)
        openGoTo(app)
        app.palette.type("site")
        XCTAssertEqual(app.palette.rows.map(\.title.text), ["site"])
        XCTAssertEqual(app.palette.rows.first?.id.hasSuffix("/host/site-on-Hetzner"), true, "\(app.palette.rows.map(\.id))")
        XCTAssertEqual(app.palette.note, "↩ starts a Session on Hetzner.")

        other.link.failsRequests = TopicFailure(kind: .tmuxFailed, phase: .nothingChanged, message: "The disk is full.")
        app.palette.accept()
        await app.until("the palette does not say why: \(String(describing: app.palette.note))") {
            app.palette.note == "Could not start the Session. The disk is full."
        }
        XCTAssertNil(app.store.activeEnvironment)
        app.palette.type("sit")
        XCTAssertEqual(app.palette.note, "↩ starts a Session on Hetzner.", "the reason goes with the next key")

        other.link.failsRequests = nil
        app.palette.accept()
        await app.until("the App Window did not go to the new Session") {
            app.store.activeEnvironment == self.hetzner && app.store.selectedWindow?.sessionName == "site"
        }
        XCTAssertFalse(app.palette.isOpen)
        XCTAssertEqual(app.alerts, [])
    }

    func testAMachineThatIsNotLiveStartsNoSessionFromGoToAndOffersTryNow() async throws {
        let root = try ownState()
        let (app, other) = try await twoEnvironments()
        try await giveSite(to: other, app, in: root)
        other.link.serverCannotRun(.tooOld("muxify 1a2b3c4 1700000000"))
        await app.until("Hetzner is still live") { app.store.paletteMachines.last?.environment.state.isLive == false }
        openGoTo(app)
        app.palette.type("site")
        XCTAssertEqual(app.palette.rows.map(\.id), [], "Local is the Target, and Hetzner can start nothing")

        XCTAssertTrue(try press("opt+2", app))
        let row = try XCTUnwrap(app.palette.rows.first)
        XCTAssertEqual(app.store.palette.actions(for: row), [.jumpTo, .tryNow])
        XCTAssertEqual(app.palette.note?.contains("Hetzner"), true, "\(String(describing: app.palette.note))")
        app.palette.accept()
        XCTAssertTrue(app.palette.isOpen)
        XCTAssertEqual(other.link.requests, [])
        XCTAssertTrue(app.sentNothing, "no other machine takes its place")
    }

    func testTheMachineButtonsOfGoToShowOnlyWithTheSessionsSource() async throws {
        let (app, _) = try await twoEnvironments()
        openGoTo(app)
        app.store.palette.toggleSource(.sessions)
        XCTAssertEqual(machines(app), [], "with Topics alone, no row makes anything")
        app.store.palette.toggleSource(.sessions)
        XCTAssertTrue(try press("opt+2", app))
        XCTAssertEqual(target(app), "Hetzner")
    }
}
