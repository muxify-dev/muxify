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

    private func machines(_ app: AppHarness) -> [String] { app.store.palette.machineButtons?.machines.map(\.name) ?? [] }
    private func target(_ app: AppHarness) -> String? { app.store.palette.machineButtons?.marked }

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

    /// Makes these folders in `root`, which each machine's own Config names.
    private func giveFolders(local: [String], host: [String], to other: OtherEnvironment, _ app: AppHarness, in root: TestDirectory) async throws {
        for folder in local.map({ "local/" + $0 }) + host.map({ "host/" + $0 }) {
            try FileManager.default.createDirectory(at: root.url.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        app.link.sessionPathAnswer = { SessionPathDiscovery.output(for: $0) }
        other.link.sessionPathAnswer = { SessionPathDiscovery.output(for: $0) }
        try app.writeConfig("sessions:\n  paths:\n    - path: \(root.url.path)/local/*\n")
        app.store.refreshSessionPaths()
        other.link.send(.config(.host(HostConfig(path: "/home/u/.config/muxify/config.yaml", home: "/home/u",
                                                 text: "sessions:\n  paths:\n    - path: \(root.url.path)/host/*\n"))))
        await app.until("the looks did not find the folders") {
            app.store.paletteMachines.map { Set($0.sessionPaths.map(\.name)) } == [Set(local), Set(host)] && self.hasReadFolders(app)
        }
    }

    private func hasReadFolders(_ app: AppHarness) -> Bool { !app.store.paletteMachines.contains(where: \.isReadingFolders) }

    /// Opens Go to… with `query`, and waits until every machine has read its folders again.
    private func openGoTo(_ app: AppHarness, _ query: String) async {
        openGoTo(app)
        app.palette.type(query)
        await app.until("the looks did not end") { self.hasReadFolders(app) }
    }

    private func live(_ app: AppHarness) -> Set<String>? { app.store.palette.machineButtons?.live }
    private func highlighted(_ app: AppHarness) -> String? { app.store.palette.selected(in: app.store.palette.results)?.id }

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
        XCTAssertEqual(machines(app), ["Local", "Hetzner"])
    }

    // MARK: The lock

    func testATopicLocksTheButtonsOnItsMachineAndTheNoteSaysWhy() async throws {
        let (app, _) = try await twoEnvironments()
        for (topic, machine, other) in [("topic-a", "Local", "opt+2"), ("topic-b-on-Hetzner", "Hetzner", "opt+1")] {
            openGoTo(app)
            app.store.palette.selectedID = topic
            XCTAssertEqual(target(app), machine)
            XCTAssertEqual(live(app), [])

            XCTAssertTrue(try press(other, app), "the key must not reach the App Window")
            XCTAssertEqual(target(app), machine)
            XCTAssertEqual(highlighted(app), topic)
            XCTAssertEqual(app.palette.note, "\(topic == "topic-a" ? "a" : "b") is on \(machine). ↩ goes there.")
            app.store.palette.move(1, in: app.store.palette.results)
            XCTAssertNotEqual(app.palette.note?.hasSuffix("↩ goes there."), true, "the note goes with the next move")
            app.palette.close()
        }
    }

    func testASessionAndAWindowLockTheButtonsOnTheirMachine() async throws {
        let (app, _) = try await twoEnvironments()
        openGoTo(app)
        app.store.palette.toggleSource(.windows)
        app.palette.type("a")
        let rows = app.palette.rows.filter { [.session, .topicSession, .window].contains($0.kind) }
        XCTAssertEqual(Set(rows.map(\.kind)), [.topicSession, .window])
        for row in rows {
            app.store.palette.selectedID = row.id
            XCTAssertEqual(target(app), row.id.hasSuffix("-on-Hetzner") ? "Hetzner" : "Local", row.id)
            XCTAssertEqual(live(app), [], row.id)
        }
    }

    func testACommandLocksTheButtonsWithNoMachineAndNoResultFreesThem() async throws {
        let (app, _) = try await twoEnvironments()
        openGoTo(app)
        app.store.palette.toggleSource(.commands)
        app.palette.type("New Topic…")
        XCTAssertEqual(highlighted(app), "command-New Topic…")
        XCTAssertNil(target(app))
        XCTAssertEqual(live(app), [])
        XCTAssertTrue(try press("opt+2", app))
        XCTAssertEqual(app.palette.note, "A Command that needs a machine asks for it in its own step.")

        app.palette.type("zzzzqqqq")
        XCTAssertEqual(app.palette.rowIDs, [])
        XCTAssertEqual(target(app), "Local", "the key on a Command picked nothing")
        XCTAssertEqual(live(app), ["Local", "Hetzner"])
        XCTAssertTrue(try press("opt+2", app))
        XCTAssertEqual(target(app), "Hetzner")
    }

    func testAFolderOfBothMachinesKeepsTheHighlightAndThePickWaitsWhileTheButtonsAreLocked() async throws {
        let root = try ownState()
        let (app, other) = try await twoEnvironments()
        try await giveFolders(local: ["site", "site-docs"], host: ["site", "site-docs"], to: other, app, in: root)
        await openGoTo(app, "")
        let docs = try XCTUnwrap(app.palette.rows.first { $0.title.text == "site-docs" })
        app.store.palette.selectedID = docs.id
        XCTAssertEqual(target(app), "Local")
        XCTAssertEqual(live(app), ["Local", "Hetzner"])

        XCTAssertTrue(try press("opt+2", app))
        XCTAssertEqual(highlighted(app)?.hasSuffix("/host/site-docs-on-Hetzner"), true, "\(String(describing: highlighted(app)))")
        XCTAssertEqual(target(app), "Hetzner")
        XCTAssertEqual(app.palette.note, "↩ starts a Session on Hetzner.")

        app.store.palette.selectedID = "topic-a"
        XCTAssertEqual(target(app), "Local", "a Topic of Local")
        XCTAssertTrue(try press("opt+1", app))
        app.store.palette.selectedID = try XCTUnwrap(app.palette.rows.first { $0.title.text == "site" }).id
        XCTAssertEqual(target(app), "Hetzner", "the pick waited")
    }

    func testAFolderCanGoOnlyWhereItCanStart() async throws {
        let root = try ownState()
        let (app, other) = try await twoEnvironments()
        try await giveFolders(local: ["site"], host: ["site", "logs"], to: other, app, in: root)
        await openGoTo(app, "logs")
        XCTAssertEqual(target(app), "Hetzner")
        XCTAssertEqual(live(app), ["Hetzner"])
        XCTAssertTrue(try press("opt+1", app))
        XCTAssertEqual(target(app), "Hetzner")
        XCTAssertEqual(app.palette.note, "Local has no folder logs.")
        app.palette.close()

        try app.session("site")
        await openGoTo(app, "site")
        await app.until("the folder row did not go to Hetzner: \(app.palette.rowIDs)") { app.palette.rows.map(\.kind) == [.session, .sessionPath] }
        app.store.palette.selectedID = app.palette.rowIDs[1]
        XCTAssertEqual(live(app), ["Hetzner"])
        XCTAssertTrue(try press("opt+1", app))
        XCTAssertEqual(app.palette.note, "site already runs on Local.")
    }

    func testAMachineThatIsNotConnectedKeepsItsButtonOnAFolder() async throws {
        let root = try ownState()
        let (app, other) = try await twoEnvironments()
        try await giveFolders(local: ["site", "only"], host: ["site"], to: other, app, in: root)
        other.link.send(.unreachable(TmuxError.failed(status: 255, stderr: "Permission denied (publickey).")))
        await app.until("Hetzner is still live") { app.store.paletteMachines.last?.environment.state.isLive == false }
        await openGoTo(app, "site")
        XCTAssertEqual(target(app), "Local")
        XCTAssertEqual(live(app), ["Local", "Hetzner"])
        XCTAssertTrue(try press("opt+2", app))
        XCTAssertEqual(target(app), "Hetzner")
        XCTAssertEqual(app.palette.note?.contains("Hetzner"), true, "\(String(describing: app.palette.note))")

        app.palette.type("only")
        XCTAssertEqual(app.palette.note?.contains("Hetzner"), true,
                       "the note says why the row is not on Hetzner: \(String(describing: app.palette.note))")
        XCTAssertEqual(target(app), "Local", "Hetzner has no such folder, and the row does not go away")
        XCTAssertTrue(try press("opt+2", app))
        XCTAssertEqual(highlighted(app)?.hasSuffix("/local/only"), true, "\(String(describing: highlighted(app)))")
    }

    func testTheHighlightStaysOnTheFolderWhenItsMachineChangesLater() async throws {
        let root = try ownState()
        let (app, other) = try await twoEnvironments()
        try await giveFolders(local: ["logs", "site"], host: ["logs"], to: other, app, in: root)
        let gate = AsyncStream<Void>.makeStream()
        other.link.sessionPathAnswer = { roots in
            for await _ in gate.stream { break }
            return SessionPathDiscovery.output(for: roots)
        }
        openGoTo(app)
        app.store.palette.selectedID = try XCTUnwrap(app.palette.rows.first { $0.title.text == "site" }).id
        XCTAssertTrue(try press("opt+2", app))
        XCTAssertEqual(target(app), "Local", "Hetzner did not say yet that it has the folder")
        XCTAssertEqual(app.palette.note, "Reading the folders of Hetzner… ↩ starts a Session on Local.")

        try FileManager.default.createDirectory(at: root.url.appendingPathComponent("host/site"), withIntermediateDirectories: true)
        gate.continuation.finish()
        await app.until("the folder row did not go to Hetzner") { self.target(app) == "Hetzner" }
        XCTAssertEqual(highlighted(app)?.hasSuffix("/host/site-on-Hetzner"), true, "\(String(describing: highlighted(app)))")
    }

    func testAPressOfTheRowTakesTheLockNoteAway() async throws {
        let root = try ownState()
        let (app, other) = try await twoEnvironments()
        try await giveFolders(local: ["site"], host: ["logs"], to: other, app, in: root)
        await openGoTo(app, "logs")
        XCTAssertTrue(try press("opt+1", app))
        XCTAssertEqual(app.palette.note, "Local has no folder logs.")
        other.link.failsRequests = TopicFailure(kind: .tmuxFailed, phase: .nothingChanged, message: "The disk is full.")
        app.palette.press(try XCTUnwrap(app.palette.rowIDs.first))
        XCTAssertEqual(app.palette.note, "Starting the Session…")
        await app.until("the palette does not say why") { app.palette.note == "Could not start the Session. The disk is full." }
    }

    func testAMachineThatStillReadsItsFoldersKeepsItsButtonAlsoWhenTheAppWindowIsThere() async throws {
        let root = try ownState()
        let (app, other) = try await twoEnvironments()
        try await giveFolders(local: ["only"], host: ["site"], to: other, app, in: root)
        let gate = AsyncStream<Void>.makeStream()
        app.link.sessionPathAnswer = { roots in
            for await _ in gate.stream { break }
            return SessionPathDiscovery.output(for: roots)
        }
        openGoTo(app)
        app.palette.type("site")
        XCTAssertEqual(app.store.paletteMachines.first?.isReadingFolders, true)
        XCTAssertEqual(live(app)?.contains("Local"), true, "Local can still say that it has the folder")
        gate.continuation.finish()
        await app.until("Local's button did not lock") { self.live(app) == ["Hetzner"] }
    }
}
