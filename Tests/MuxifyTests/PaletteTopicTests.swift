import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// The Topic Actions of a card's menu in the palette's view (ADR 0014): each step and the request that its accept sends.
@MainActor
final class PaletteTopicTests: XCTestCase {
    /// Waits until the store sent `count` requests and has their answers, and returns the last one.
    private func sent(_ count: Int, on link: FakeEnvironmentLink, by store: WorkspaceStore) async -> EnvironmentRequest? {
        await eventually("the store did not send request \(count)") { link.requests.count >= count && !store.changingTopic }
        return link.requests.last
    }

    func testForgetOfADormantOrSettledTopicSaysItRemovesTheTopicForGoodAndCancelKeepsIt() async throws {
        let app = try AppHarness(self, topics: [AppHarness.topic("dormant"), AppHarness.topic("settled", settledAt: "2031-01-01T00:00:00Z")])
        try await app.recordsRead()
        let (store, link) = (app.store, app.link)
        for (count, id) in ["dormant", "settled"].enumerated() {
            store.presentForgetTopic(id)
            XCTAssertTrue(store.palette.isOpen, "Forget of the \(id) Topic did not open")
            store.palette.close()
            XCTAssertEqual(link.requests.count, count, "Cancel sent a request for the \(id) Topic")

            store.presentForgetTopic(id)
            await eventually("Forget did not finish checking Sessions and Worktrees") { store.palette.canAccept }
            XCTAssertEqual(store.palette.stepNote, "This removes the Topic for good. It cannot be Reopened.")
            // The Accept button asks for ⌘↩ when the step needs it.
            store.palette.acceptSelected(commandReturn: store.palette.requiresCommandReturn)
            let request = await sent(count + 1, on: link, by: store)
            XCTAssertEqual(request, EnvironmentRequest(.forget(choices: [], worktrees: []), target: .topic(.id(id)), expectedSessionIDs: []))
            XCTAssertNil(try app.record(id), "Forget did not remove the \(id) Topic")
        }
    }

    func testRenameTopicStartsAtTheTitleAndItsAcceptSendsTheTypedTitle() async throws {
        var topic = AppHarness.topic("alert-rename")
        topic.title = "Alert rename"
        let app = try AppHarness(self, topics: [topic])
        try await app.recordsRead()
        let (store, link) = (app.store, app.link)
        // The card's Rename Topic… begins the step as the Sidebar's `renameTopic` does.
        store.palette.begin(.text(.renameTopic(topic)), text: topic.title ?? "")
        XCTAssertEqual(store.palette.query, "Alert rename")
        XCTAssertEqual(store.palette.breadcrumb, "Alert rename › Rename")
        store.palette.query = "Alert renamed"
        store.palette.acceptSelected()
        let request = await sent(1, on: link, by: store)
        XCTAssertEqual(request, EnvironmentRequest(.rename(title: "Alert renamed"), target: .topic(.id("alert-rename"))))
        XCTAssertEqual(try app.record("alert-rename")?.title, "Alert renamed")
    }

    func testForgetSettledOlderThanListsOnlyTheOldSettledTopicsAndConfirmSendsItsDays() async throws {
        // The days count back from the app's virtual clock.
        func settled(_ id: String, daysAgo: Double) -> TopicRecord {
            AppHarness.topic(id, settledAt: ISO8601DateFormatter().string(from: VirtualScheduler().now.addingTimeInterval(-daysAgo * 86_400)))
        }
        let app = try AppHarness(self, topics: [settled("old-a", daysAgo: 20), settled("old-b", daysAgo: 20), settled("new", daysAgo: 0)])
        try await app.recordsRead()
        let (store, link) = (app.store, app.link)
        store.presentForgetSettled()
        XCTAssertEqual(store.palette.query, "14")
        let row = store.palette.flowResults(store.palette.flow!).rows.first
        XCTAssertEqual(row?.id, "forget-settled")
        XCTAssertEqual(row?.trailing, "2 Topics", "the live row of 14 days")

        store.palette.acceptSelected()
        XCTAssertEqual(store.palette.flowResults(store.palette.flow!).rows.map(\.id), ["forget-settled-old-a", "forget-settled-old-b"],
                       "the confirm step lists other Topics than the two old ones")
        store.palette.acceptSelected(commandReturn: store.palette.requiresCommandReturn)
        let request = await sent(1, on: link, by: store)
        guard case .forgetSettled(olderThan: 14, _)? = request?.command else { return XCTFail("\(String(describing: request))") }
        XCTAssertEqual(try app.topics.read().records.map(\.id), ["new"], "Forget Settled did not remove only the two old Topics")
    }

    func testForgetShowsTheLiveSessionPresetToKillAndRemovesOnlyTheCleanWorktreeThatTheUserPicks() async {
        let link = FakeEnvironmentLink()
        link.initial = [.topics(TopicContents(records: [TopicRecord(id: "trees", title: "Trees")]))]
        let clean = TopicPlan.WorktreeSpec(repositoryPath: "/work/alpha", path: "/trees/alpha/trees", branch: "trees")
        let dirty = TopicPlan.WorktreeSpec(repositoryPath: "/work/alpha", path: "/trees/alpha/trees-dirty", branch: "trees-dirty")
        let live = TopicSettleSession(id: "$5", name: "alpha/trees", disposition: .kill, worktree: clean)
        link.forgetAnswer = (sessions: [live], worktrees: [TopicForgetChoices.Worktree(spec: clean, isClean: true, sessionIDs: ["$5"]),
                                                           TopicForgetChoices.Worktree(spec: dirty, isClean: false, sessionIDs: [])])
        let store = store(on: link)
        store.presentForgetTopic("trees")
        await eventually("Forget did not finish checking Sessions and Worktrees") { store.palette.canAccept }
        func row(_ id: String) -> PickRow<PaletteItem>? { store.palette.flowResults(store.palette.flow!).rows.first { $0.id == id } }
        XCTAssertEqual(row("session-$5")?.trailing, "Kill", "Forget does not show the live Session preset to Kill")
        XCTAssertEqual(row("worktree-" + clean.path)?.trailing, "Keep")
        XCTAssertNil(row("worktree-" + dirty.path)?.pick.payload, "a Worktree with changes can be picked for removal")

        store.palette.accept(.worktree(clean.path))
        XCTAssertEqual(row("worktree-" + clean.path)?.trailing, "Remove", "the press did not pick the clean Worktree for removal")
        store.palette.acceptSelected(commandReturn: store.palette.requiresCommandReturn)
        let request = await sent(1, on: link, by: store)
        XCTAssertEqual(request, EnvironmentRequest(.forget(choices: [live], worktrees: [clean.path]), target: .topic(.id("trees")),
                                                   expectedSessionIDs: ["$5"]))
    }

    func testTheStartStepOfANewWorktreeSelectsHEADFirstAndABranchRowChecksThatBranchOut() async {
        let alpha = SessionPath(path: "/work/alpha", name: "alpha", layout: .plainRepository([Worktree(path: "/work/alpha", branch: "main")]))
        let choice = SessionChoice(sessionPath: alpha, worktree: alpha.layout.worktrees[0])
        let topic = TopicRecord(id: "t", title: "Branch start", slug: "branch-start")
        let link = FakeEnvironmentLink()
        link.initial = [.topics(TopicContents(records: [topic]))]
        let store = store(on: link)
        store.palette.begin(.addSession(topic))
        store.palette.newWorktree = true
        store.palette.accept(.sessionPath(choice))
        guard case .worktreeStart(let draft)? = store.palette.flow else { return XCTFail("New Worktree did not go on to the start step") }
        // The step reads the branches with git; this link has no service, so the test gives them.
        draft.starts = .ready([WorktreeStartChoice(branch: "main", checkedOutAt: "/work/alpha"),
                               WorktreeStartChoice(branch: "palette-branch", checkedOutAt: nil)])
        let rows = store.palette.flowResults(.worktreeStart(draft))
        XCTAssertEqual(rows.rows.map(\.id), ["head", "branch-main", "branch-palette-branch"])
        XCTAssertEqual(store.palette.selected(in: rows)?.id, "head", "HEAD is not the first choice")

        store.palette.accept(.worktreeStart(.branch("palette-branch")))
        let request = await sent(1, on: link, by: store)
        XCTAssertEqual(request, EnvironmentRequest(.addSession(sessionPath: "/work/alpha",
                                                               workingCopy: choice.workingCopy(newWorktree: true, start: .branch("palette-branch")),
                                                               name: "alpha"), target: .topic(.id("t"))))
        XCTAssertFalse(store.palette.isOpen, "the start step did not close once the Session was added")
    }

    func testWithTagsInTheConfigAndNoTagPlacementNoCardShowsTagsAndEditTagsIsStillOffered() async throws {
        let tags = "topics:\n  tags:\n    work: {color: blue}\n    personal: {}\n"
        for placement in ["", "sidebar:\n  tag_placement: corner\n"] {
            let app = try AppHarness(self, config: tags + placement, topics: [AppHarness.topic("tagged", tags: ["work"])])
            try await app.recordsRead()
            let store = app.store
            let row = try XCTUnwrap(store.board.rows.first { $0.id == .topic("tagged") })
            XCTAssertEqual(store.cardTags(row) == nil, placement.isEmpty, "with \(placement.isEmpty ? "no" : "a") tag_placement")
            store.showTopic(.topic("tagged"))
            XCTAssertTrue(store.palette.commands.contains(.editTags), "Edit Tags… is not offered")
        }
    }

    // MARK: Commands on the Active Topic

    func testTheTopicStepsOfCommandsGoBackToTheSearchAndWriteNothing() async throws {
        let app = try AppHarness(self)
        try await app.showTopic("current-commands")
        let before = try app.record("current-commands")
        for (title, step) in [("Add a Session", "Add a Session"), ("Settle Topic", "Settle"), ("Forget Topic", "Forget"), ("Rename Topic", "Rename")] {
            app.palette.run(title)
            XCTAssertEqual(app.palette.breadcrumb?.contains(step), true, "\(title) did not open its step: \(app.palette.breadcrumb ?? "none")")
            // Rename starts with the title in the field, and Back works only in an empty field.
            if title == "Rename Topic" { app.palette.type("") }
            app.palette.back()
            XCTAssertEqual(app.palette.query, title, "Back from \(title) did not go back to the search")
            XCTAssertNil(app.palette.breadcrumb)
            app.palette.close()
        }
        XCTAssertTrue(app.sentNothing, "a step that the user left sent a request")
        let after = try app.record("current-commands")
        XCTAssertEqual(after?.title, before?.title)
        XCTAssertEqual(after?.settledAt, before?.settledAt)
    }

    func testSetTopicNoteStartsWithTheNoteKeepsBackAndAnEmptyFieldClearsIt() async throws {
        let note = "Waiting on Ana's review"
        let app = try AppHarness(self)
        try await app.showTopic("note-set")
        app.palette.run("Set Topic Note")
        XCTAssertEqual(app.palette.breadcrumb?.contains("Topic Note"), true)
        XCTAssertEqual(app.palette.query, "", "Set Topic Note did not start empty for a Topic with no Note")
        app.palette.type(note)
        app.palette.accept()
        await app.sent(1)
        XCTAssertEqual(try app.record("note-set")?.note, note)
        XCTAssertFalse(app.palette.isOpen, "Set Topic Note did not close the palette")

        await app.until("the store did not read the Note") { app.store.records.first { $0.id == "note-set" }?.note == note }
        app.palette.run("Set Topic Note")
        XCTAssertEqual(app.palette.query, note, "Set Topic Note did not start with the Note")
        app.palette.type("")
        app.palette.back()
        XCTAssertEqual(app.palette.query, "Set Topic Note")
        app.palette.close()
        XCTAssertEqual(try app.record("note-set")?.note, note, "Back changed the Note")

        app.palette.run("Set Topic Note")
        app.palette.type("")
        app.palette.accept()
        await app.sent(2)
        XCTAssertNil(try app.record("note-set")?.note, "↩ in the empty field did not clear the Note")
    }

    func testClearTopicNoteClearsTheNoteAtOnceAndIsOfferedOnlyWhileTheTopicHasOne() async throws {
        let app = try AppHarness(self)
        try await app.showTopic("note-clear", note: "Bisect from v2")
        app.palette.run("Clear Topic Note")
        await app.sent(1)
        XCTAssertNil(try app.record("note-clear")?.note, "Clear Topic Note did not clear the Note")
        XCTAssertEqual(try app.record("note-clear")?.title, "note-clear", "Clear Topic Note changed the title")
        await app.until("the store did not read the cleared Note") { app.store.records.first { $0.id == "note-clear" }?.note == nil }
        XCTAssertFalse(app.palette.offers("Clear Topic Note"), "Clear Topic Note is offered for a Topic with no Note")
    }

    func testATopicRowShowsItsNoteWhichNoSearchMatchesAndItsActionsClearAndSetIt() async throws {
        let app = try AppHarness(self, config: "command_palettes:\n  - {name: Go to…, keybinding: cmd+p, sources: [topics, sessions]}\n",
                                 topics: [AppHarness.topic("note-row", note: "Repro with seed 4411"),
                                          AppHarness.topic("note-row-settled", note: "Wait for the release", settledAt: "2026-01-01T00:00:00Z")])
        await app.until("the store did not read the Topics") { app.store.records.count == 2 }
        app.palette.open(.goTo, query: "note-row")
        XCTAssertEqual(app.palette.text(of: "topic-note-row")?.contains("Repro with seed 4411"), true, "a Topic row does not show its Note")
        XCTAssertEqual(app.palette.text(of: "topic-note-row-settled")?.contains("Wait for the release · "), true,
                       "a Settled row does not show its Note before its Settle date: \(app.palette.text(of: "topic-note-row-settled") ?? "no row")")
        app.palette.type("seed 4411")
        XCTAssertNil(app.palette.row("topic-note-row"), "a search matches the text of a Note")

        app.palette.type("note-row")
        app.palette.act("Clear Topic Note", on: "topic-note-row")
        await app.sent(1)
        XCTAssertNil(try app.record("note-row")?.note, "the row's Clear Topic Note did not clear the Note")

        app.palette.open(.goTo, query: "note-row")
        app.palette.act("Set Topic Note", on: "topic-note-row")
        XCTAssertEqual(app.palette.breadcrumb?.contains("Topic Note"), true, "the row's Set Topic Note did not open its step")
        app.palette.type("Ship it\nafter review")
        app.palette.accept()
        await app.sent(2)
        XCTAssertEqual(try app.record("note-row")?.note, "Ship it after review", "a pasted line break did not become a space")
    }

    func testRemoveSessionFromTopicLeavesTheTopicEmptyAndTheSessionLive() async throws {
        let app = try AppHarness(self)
        try await app.showTopic("remove-empty")
        // The store writes what a Topic remembers a short time after a read.
        app.clock.advance(by: .milliseconds(300))
        try await app.until("the Topic did not remember its Session") { try app.record("remove-empty")?.sessions.isEmpty == false }
        app.palette.run("Remove Session from Topic")
        XCTAssertFalse(app.palette.isOpen, "Remove Session from Topic did not close Commands")
        await app.sent(1)
        try await assertEmptyTopic("remove-empty", sessions: ["remove-empty"], in: app)
    }

    func testCommandReturnOnRemoveSessionFromTopicKillsTheSessionAfterAConfirmStep() async throws {
        let app = try AppHarness(self)
        try app.session("base")
        try await app.showTopic("remove-kill")
        // The store writes what a Topic remembers a short time after a read.
        app.clock.advance(by: .milliseconds(300))
        try await app.until("the Topic did not remember its Session") { try app.record("remove-kill")?.sessions.isEmpty == false }
        app.palette.open(.commands, query: "Remove Session from Topic")
        XCTAssertEqual(app.palette.note?.contains("Remove and Kill"), true, "the note does not name the ⌘↩ form: \(app.palette.note ?? "none")")
        app.palette.confirm()
        XCTAssertEqual(app.palette.breadcrumb?.contains("Remove from Topic and Kill"), true, "⌘↩ did not open the Kill confirm step")
        await app.until("the confirm step did not list the Session: \(app.palette.rowIDs)") { app.palette.row("kill-session") != nil }
        XCTAssertTrue(app.sentNothing, "the confirm step killed the Session")
        app.palette.confirm()
        await app.sent(1)
        XCTAssertFalse(app.tmux.windows.contains { $0.sessionName == "remove-kill" }, "Remove and Kill did not kill the Session")
        try await assertEmptyTopic("remove-kill", sessions: ["base"], in: app)
    }

    /// The Topic remembers no Session, its card says Empty and not Dormant, and going to it opens its Empty Topic page,
    /// which offers Add a Session, and makes no Session: tmux has only `sessions`.
    private func assertEmptyTopic(_ id: String, sessions: [String], in app: AppHarness, file: StaticString = #filePath,
                                  line: UInt = #line) async throws {
        XCTAssertEqual(try app.record(id)?.sessions, [], "the Topic still remembers the Session", file: file, line: line)
        XCTAssertFalse(app.tmux.windows.contains { $0.topicID == id }, "a Session is still in the Topic", file: file, line: line)
        await app.until("the card does not say Empty", file: file, line: line) {
            app.store.board.rows.first { $0.id == .topic(id) }?.idleLabel == "Empty"
        }
        app.store.goToTopic(.topic(id))
        await app.until("going to the Topic did not open its Empty Topic page", file: file, line: line) {
            app.store.location == .emptyTopic(.topic(id))
        }
        XCTAssertEqual(Set(app.tmux.windows.map(\.sessionName)), Set(sessions), "going to the Topic made a Session", file: file, line: line)
    }
}
