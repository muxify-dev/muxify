import XCTest
@testable import MuxifyCore

/// Mark All as Read, Forget Settled Older Than… and Remove Worktree act on every shown machine (ADR 0153).
@MainActor
final class AllMachinesTests: XCTestCase {
    private let hetzner = RemoteEnvironment(name: "Hetzner", host: "hetzner", username: "user")
    private let diskFull = TopicFailure(kind: .tmuxFailed, phase: .nothingChanged, message: "The disk is full.")

    /// The App Window on this Mac in Topic `a`, with Hetzner and its card `b` shown beside it. Each machine also has
    /// the records of `local` and `remote`.
    private func twoEnvironments(local: [TopicRecord] = [], remote: [TopicRecord] = []) async throws -> (AppHarness, OtherEnvironment) {
        let app = try AppHarness(self, topics: [AppHarness.topic("a", order: 1)] + local)
        try await app.show(app.session("a", topic: "a"))
        let other = try app.environment(hetzner, topics: [AppHarness.topic("b", order: 2)] + remote, onThisMac: false)
        try other.tmux.setOption(other.tmux.newSession("b"), "@muxify_topic", "b")
        app.show(hetzner, link: other.link)
        await app.until("the Board did not list Hetzner's card: \(app.board)") { app.board.contains("b on Hetzner") }
        try await app.recordsRead()
        await app.until("Hetzner's records were not read") {
            app.store.paletteMachines.last?.records.count == 1 + remote.count
        }
        return (app, other)
    }

    private func unread(_ id: String) -> TopicRecord {
        var record = AppHarness.topic(id, order: 10)
        record.isUnread = true
        return record
    }

    /// A Topic that was Settled `days` days before the app's clock.
    private func settled(_ id: String, daysAgo days: Double) -> TopicRecord {
        AppHarness.topic(id, settledAt: ISO8601DateFormatter().string(from: VirtualScheduler().now.addingTimeInterval(-days * 86_400)))
    }

    private func isUnread(_ id: String, _ topics: TopicStore) throws -> Bool {
        try topics.read().records.first { $0.id == id }?.isUnread == true
    }

    private func ids(_ topics: TopicStore) throws -> Set<String> { Set(try topics.read().records.map(\.id)) }

    /// Hetzner stops being live, as a Host with an old Muxify does.
    private func disconnect(_ app: AppHarness, _ other: OtherEnvironment) async {
        other.link.serverCannotRun(.tooOld("muxify 1a2b3c4 1700000000"))
        await app.until("Hetzner is still live") { app.store.paletteMachines.last?.environment.state.isLive == false }
    }

    private func goToHetzner(_ app: AppHarness) async throws {
        let card = try XCTUnwrap(app.store.board.list.lazy.compactMap { item -> BoardModel.EnvironmentCard? in
            if case .environmentCard(let card) = item, card.card == .topic("b") { return card }
            return nil
        }.first)
        app.store.go(to: card)
        await app.until("the App Window did not go to Hetzner") { app.store.activeEnvironment == self.hetzner }
    }

    /// A request that a test holds until it lets it go.
    private final class Gate {
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private var isOpen = false
        var holds: Bool { !waiting.isEmpty }

        func wait() async {
            if !isOpen { await withCheckedContinuation { waiting.append($0) } }
        }

        func open() {
            isOpen = true
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }

    // MARK: Mark All as Read

    /// Runs the Command once the App Window has read its own visit to `a`, which it waits for.
    private func markAllAsRead(_ app: AppHarness) async {
        await app.until("Mark All as Read is not available") { app.store.canMarkAllRead }
        app.palette.run("Mark All as Read")
    }

    func testMarkAllAsReadReadsEveryShownMachine() async throws {
        let (app, other) = try await twoEnvironments(local: [unread("u")], remote: [unread("v")])
        await markAllAsRead(app)
        try await app.until("a machine kept its Unread") { try !self.isUnread("u", app.topics) && !self.isUnread("v", other.topics) }
        XCTAssertNil(app.store.pills.shown)
        XCTAssertEqual(app.alerts, [])
    }

    func testMarkAllAsReadIsOfferedWhileOnlyAHostHasSomethingUnread() async throws {
        let (app, other) = try await twoEnvironments(remote: [unread("v")])
        await markAllAsRead(app)
        try await app.until("Hetzner kept its Unread") { try !self.isUnread("v", other.topics) }
        XCTAssertEqual(app.link.requests, [], "this Mac has nothing to read")
    }

    func testMarkAllAsReadLeavesOutAMachineThatIsNotConnectedAndSaysSo() async throws {
        let (app, other) = try await twoEnvironments(local: [unread("u")], remote: [unread("v")])
        await disconnect(app, other)
        await markAllAsRead(app)
        try await app.until("this Mac kept its Unread") { try !self.isUnread("u", app.topics) }
        XCTAssertEqual(other.link.requests, [])
        XCTAssertEqual(app.store.pills.shown?.title, "Marked Read")
        XCTAssertEqual(app.store.pills.shown?.value.contains("Hetzner"), true, "\(String(describing: app.store.pills.shown))")
    }

    func testAMachineThatFailsMarkAllAsReadStopsNoOtherAndIsNamed() async throws {
        let (app, other) = try await twoEnvironments(local: [unread("u")], remote: [unread("v")])
        other.link.failsRequests = diskFull
        await markAllAsRead(app)
        await app.until("no alert") { !app.alerts.isEmpty }
        try await app.until("this Mac kept its Unread") { try !self.isUnread("u", app.topics) }
        XCTAssertEqual(app.alerts, ["Could not change the Topic: Hetzner: No changes were made. The disk is full."])
    }

    func testMarkAllAsReadIsNotOfferedWhileThisMacChangesSomething() async throws {
        let (app, _) = try await twoEnvironments(local: [unread("u")], remote: [unread("v")])
        await app.until("Mark All as Read is not available") { app.store.canMarkAllRead }
        let gate = Gate()
        app.link.interceptsRequest = { _ in await gate.wait(); return nil }
        app.store.renameTopic("a", to: "A")
        await app.until("the rename did not start") { gate.holds }
        XCTAssertFalse(app.palette.offers("Mark All as Read"))
        gate.open()
        await app.until("the rename did not end") { !app.store.changingTopic }
    }

    func testTheAppWindowCanGoToAHostWhileMarkAllAsReadRuns() async throws {
        let (app, other) = try await twoEnvironments(local: [unread("u")], remote: [unread("v")])
        let gate = Gate()
        app.link.interceptsRequest = { _ in await gate.wait(); return .failed(self.diskFull) }
        await markAllAsRead(app)
        await app.until("this Mac did not get the request") { gate.holds }
        try await goToHetzner(app)
        gate.open()
        await app.until("the Command did not end") { !app.alerts.isEmpty }
        XCTAssertEqual(app.alerts, ["Could not change the Topic: Local: No changes were made. The disk is full."])
        XCTAssertFalse(app.store.changingTopic)
        try await app.until("Hetzner kept its Unread") { try !self.isUnread("v", other.topics) }
    }

    // MARK: Forget Settled Older Than…

    /// Opens Forget Settled and goes on to its confirm step.
    private func reviewForgetSettled(_ app: AppHarness) {
        app.palette.run("Forget Settled Older Than…")
        app.palette.accept()
    }

    private func confirm(_ app: AppHarness) {
        app.store.palette.acceptSelected(commandReturn: true)
    }

    func testForgetSettledListsTheTopicsOfEveryMachineOldestFirstAndForgetsThem() async throws {
        let (app, other) = try await twoEnvironments(local: [settled("mine", daysAgo: 20), settled("new", daysAgo: 0)],
                                                     remote: [settled("theirs", daysAgo: 30)])
        app.palette.run("Forget Settled Older Than…")
        XCTAssertEqual(app.palette.breadcrumb, "Forget Settled Older Than…")
        XCTAssertEqual(app.palette.rows.first?.trailing, "2 Topics")
        app.palette.accept()
        XCTAssertEqual(app.palette.rowIDs, ["forget-settled-theirs-on-Hetzner", "forget-settled-mine"])
        XCTAssertEqual(app.palette.rows.map { $0.detail.text }, ["Hetzner", ""])
        confirm(app)
        await app.until("the palette did not close") { !app.palette.isOpen }
        XCTAssertEqual(try ids(app.topics), ["a", "new"])
        XCTAssertEqual(try ids(other.topics), ["b"])
        guard case .forgetSettled(14, _, let listed?)? = other.link.requests.last?.command else { return XCTFail("\(other.link.requests)") }
        XCTAssertEqual(listed.map(\.id), ["theirs"])
        XCTAssertEqual(app.alerts, [])
    }

    func testForgetSettledIsOfferedWhileOnlyAHostHasASettledTopic() async throws {
        let (app, other) = try await twoEnvironments(remote: [settled("theirs", daysAgo: 30)])
        XCTAssertTrue(app.palette.offers("Forget Settled Older Than…"))
        reviewForgetSettled(app)
        confirm(app)
        await app.until("the palette did not close") { !app.palette.isOpen }
        XCTAssertEqual(try ids(other.topics), ["b"])
        XCTAssertEqual(app.link.requests, [])
    }

    func testForgetSettledNamesAMachineThatIsNotConnectedAndSendsItNothing() async throws {
        let (app, other) = try await twoEnvironments(local: [settled("mine", daysAgo: 20)], remote: [settled("theirs", daysAgo: 30)])
        await disconnect(app, other)
        reviewForgetSettled(app)
        XCTAssertEqual(app.palette.rowIDs, ["forget-settled-mine"])
        XCTAssertEqual(app.palette.note?.contains("Hetzner"), true, "\(String(describing: app.palette.note))")
        XCTAssertEqual(app.palette.note?.hasSuffix("Its Topics stay."), true, "\(String(describing: app.palette.note))")
        confirm(app)
        await app.until("the palette did not close") { !app.palette.isOpen }
        XCTAssertEqual(try ids(app.topics), ["a"])
        XCTAssertEqual(other.link.requests, [])
    }

    func testAMachineThatFailsForgetSettledStopsNoOtherAndIsNamed() async throws {
        let (app, other) = try await twoEnvironments(local: [settled("mine", daysAgo: 20)], remote: [settled("theirs", daysAgo: 30)])
        other.link.failsRequests = diskFull
        reviewForgetSettled(app)
        confirm(app)
        await app.until("the palette did not close") { !app.palette.isOpen }
        XCTAssertEqual(app.alerts, ["Could not change the Topic: Hetzner: No changes were made. The disk is full."])
        XCTAssertEqual(try ids(app.topics), ["a"])
        XCTAssertEqual(try ids(other.topics), ["b", "theirs"])
    }

    func testForgetSettledIsNotOfferedWhileThisMacChangesSomething() async throws {
        let (app, _) = try await twoEnvironments(remote: [settled("theirs", daysAgo: 30)])
        let gate = Gate()
        app.link.interceptsRequest = { _ in await gate.wait(); return nil }
        app.store.renameTopic("a", to: "A")
        await app.until("the rename did not start") { gate.holds }
        XCTAssertFalse(app.palette.offers("Forget Settled Older Than…"))
        app.store.presentForgetSettled()
        XCTAssertFalse(app.palette.isOpen)
        gate.open()
        await app.until("the rename did not end") { !app.store.changingTopic }
    }

    func testTheAppWindowCanGoToAHostWhileForgetSettledRuns() async throws {
        let (app, other) = try await twoEnvironments(local: [settled("mine", daysAgo: 20)], remote: [settled("theirs", daysAgo: 30)])
        let gate = Gate()
        app.link.interceptsRequest = { _ in await gate.wait(); return .failed(self.diskFull) }
        reviewForgetSettled(app)
        confirm(app)
        await app.until("this Mac did not get the request") { gate.holds }
        app.store.palette.close()
        try await goToHetzner(app)
        gate.open()
        await app.until("the Command did not end") { !app.alerts.isEmpty }
        XCTAssertEqual(app.alerts, ["Could not change the Topic: Local: No changes were made. The disk is full."])
        XCTAssertEqual(try ids(other.topics), ["b"])
    }

    func testForgetSettledNamesAMachineThatWasHiddenAfterTheReview() async throws {
        let (app, other) = try await twoEnvironments(local: [settled("mine", daysAgo: 20)], remote: [settled("theirs", daysAgo: 30)])
        reviewForgetSettled(app)
        app.hide(hetzner)
        await app.until("Hetzner is still shown") { app.store.paletteMachines.count == 1 }
        XCTAssertEqual(app.palette.rows.map { $0.detail.text }, ["Hetzner", ""])
        confirm(app)
        await app.until("no alert") { !app.alerts.isEmpty }
        XCTAssertEqual(app.alerts.count, 1)
        XCTAssertEqual(app.alerts.first?.contains("Hetzner: "), true, "\(app.alerts)")
        XCTAssertEqual(try ids(app.topics), ["a"])
        XCTAssertEqual(try ids(other.topics), ["b", "theirs"])
    }

    func testForgetSettledWithOneShownMachineNamesNoMachine() async throws {
        let app = try AppHarness(self, topics: [settled("mine", daysAgo: 20)])
        try await app.recordsRead()
        app.link.failsRequests = diskFull
        reviewForgetSettled(app)
        XCTAssertEqual(app.palette.rowIDs, ["forget-settled-mine"])
        XCTAssertEqual(app.palette.rows.map { $0.detail.text }, [""])
        XCTAssertEqual(app.palette.note, "This removes the Topic for good. It can never be Reopened. Their Worktrees stay.")
        confirm(app)
        await app.until("no alert") { !app.alerts.isEmpty }
        XCTAssertEqual(app.alerts, ["Could not change the Topic: No changes were made. The disk is full."])
        XCTAssertTrue(app.palette.isOpen, "a failed Forget Settled keeps its step, as before")
    }

    // MARK: Remove Worktree

    private func worktree(_ id: String, _ name: String) -> MuxifyWorktreeSummary {
        MuxifyWorktreeSummary(record: MuxifyWorktreeRecord(id: id, repository: "/work/game", name: name, path: "/trees/game/" + name,
                                                           branch: name, base: "abc"), state: .clean, sessions: [], topic: nil)
    }

    /// Each link lists its own Worktree, both with the id `w1`, and takes a removal.
    private func listsWorktrees(_ link: FakeEnvironmentLink, _ name: String) {
        let list = EnvironmentResponse.worktrees([worktree("w1", name)])
        link.interceptsRequest = { request in
            switch request.command {
            case .listWorktrees: list
            case .removeWorktree: .changed(TopicChange(topicID: nil, worktreeID: "w1"))
            default: nil
            }
        }
    }

    private func removals(_ link: FakeEnvironmentLink) -> [EnvironmentCommand] {
        link.requests.map(\.command).filter { if case .removeWorktree = $0 { true } else { false } }
    }

    func testRemoveWorktreeListsEveryMachineAndRemovesOnTheWorktreesOwn() async throws {
        let (app, other) = try await twoEnvironments()
        listsWorktrees(app.link, "mine")
        listsWorktrees(other.link, "theirs")
        app.palette.run("Remove Worktree…")
        await app.until("the list lacks a machine: \(app.palette.rowIDs)") { app.palette.rows.count == 2 }
        XCTAssertEqual(app.palette.breadcrumb, "Remove Worktree")
        XCTAssertEqual(Set(app.palette.rowIDs), ["muxify-worktree-w1", "muxify-worktree-w1-on-Hetzner"])
        let row = try XCTUnwrap(app.palette.rows.first { $0.id == "muxify-worktree-w1-on-Hetzner" })
        XCTAssertEqual(row.detail.text.hasPrefix("Hetzner"), true, row.detail.text)
        app.palette.press(row.id)
        XCTAssertEqual(app.palette.breadcrumb, "Hetzner · theirs › Remove Worktree")
        app.palette.accept()
        await app.until("the palette did not close") { !app.palette.isOpen }
        XCTAssertEqual(removals(other.link), [.removeWorktree("w1", kill: false, force: false)])
        XCTAssertEqual(removals(app.link), [])
    }

    func testASlowMachineDoesNotHoldTheWorktreesOfTheOthers() async throws {
        let (app, other) = try await twoEnvironments()
        listsWorktrees(app.link, "mine")
        let gate = Gate()
        other.link.interceptsRequest = { _ in await gate.wait(); return .worktrees([]) }
        app.palette.run("Remove Worktree…")
        await app.until("this Mac's row did not show") { app.palette.rowIDs == ["muxify-worktree-w1"] }
        XCTAssertEqual(app.palette.note, "Reading the Muxify Worktrees of Hetzner…")
        gate.open()
    }

    func testAMachineThatAnswersDuringTheConfirmStepIsInTheListAfterBackBelowTheOthers() async throws {
        let (app, other) = try await twoEnvironments()
        listsWorktrees(app.link, "mine")
        let gate = Gate()
        other.link.interceptsRequest = { [list = EnvironmentResponse.worktrees([worktree("w1", "a-first-by-name")])] _ in await gate.wait(); return list }
        app.palette.run("Remove Worktree…")
        await app.until("this Mac's row did not show") { app.palette.rowIDs == ["muxify-worktree-w1"] }
        app.palette.press("muxify-worktree-w1")
        gate.open()
        await app.until("Hetzner was not asked") { other.link.requests.count == 1 }
        app.store.palette.back()
        await app.until("Hetzner's answer was lost: \(app.palette.rowIDs)") {
            app.palette.rowIDs == ["muxify-worktree-w1", "muxify-worktree-w1-on-Hetzner"]
        }
        XCTAssertNil(app.palette.note)
    }

    func testAMachineThatConnectsWhileTheListShowsAddsItsWorktrees() async throws {
        let (app, other) = try await twoEnvironments()
        listsWorktrees(app.link, "mine")
        listsWorktrees(other.link, "theirs")
        let gate = Gate()
        other.link.afterRead = { await gate.wait() }
        other.link.send(.unreachable(TmuxError.failed(status: 255, stderr: "Permission denied (publickey).")))
        await app.until("Hetzner is still live") { app.store.paletteMachines.last?.environment.state.isLive == false }
        app.palette.run("Remove Worktree…")
        await app.until("this Mac's row did not show") { app.palette.rowIDs == ["muxify-worktree-w1"] }
        XCTAssertEqual(app.palette.note?.contains("Hetzner"), true, "\(String(describing: app.palette.note))")
        gate.open()
        other.link.send(.changed(read: nil))
        await app.until("Hetzner's row did not show: \(app.palette.rowIDs)") {
            app.palette.rowIDs == ["muxify-worktree-w1", "muxify-worktree-w1-on-Hetzner"]
        }
        XCTAssertNil(app.palette.note)
    }

    func testRemoveWorktreeNamesAMachineThatIsNotConnectedAndAsksItNothing() async throws {
        let (app, other) = try await twoEnvironments()
        listsWorktrees(app.link, "mine")
        await disconnect(app, other)
        app.palette.run("Remove Worktree…")
        await app.until("this Mac's row did not show") { app.palette.rowIDs == ["muxify-worktree-w1"] }
        XCTAssertEqual(app.palette.note?.contains("Hetzner"), true, "\(String(describing: app.palette.note))")
        XCTAssertEqual(other.link.requests, [])
    }

    func testRemoveWorktreeNamesAMachineWhoseListFails() async throws {
        let (app, other) = try await twoEnvironments()
        listsWorktrees(app.link, "mine")
        other.link.failsRequests = diskFull
        app.palette.run("Remove Worktree…")
        await app.until("the note does not name Hetzner: \(String(describing: app.palette.note))") {
            app.palette.note == "Hetzner: The disk is full."
        }
        await app.until("this Mac's row did not show") { app.palette.rowIDs == ["muxify-worktree-w1"] }
    }

    func testAFailedRemovalNamesTheMachine() async throws {
        let (app, other) = try await twoEnvironments()
        listsWorktrees(app.link, "mine")
        other.link.interceptsRequest = { [list = EnvironmentResponse.worktrees([worktree("w2", "theirs")]), diskFull] request in
            if case .listWorktrees = request.command { list } else { .failed(diskFull) }
        }
        app.palette.run("Remove Worktree…")
        await app.until("the list lacks a machine: \(app.palette.rowIDs)") { app.palette.rows.count == 2 }
        app.palette.press("muxify-worktree-w2-on-Hetzner")
        app.palette.accept()
        await app.until("no alert") { !app.alerts.isEmpty }
        XCTAssertEqual(app.alerts, ["Could not change the Topic: Hetzner: No changes were made. The disk is full."])
        XCTAssertTrue(app.palette.isOpen)
    }

    func testTheEmptyNoteShowsWhenEveryMachineAnsweredWithNoWorktree() async throws {
        let (app, other) = try await twoEnvironments()
        app.link.interceptsRequest = { _ in .worktrees([]) }
        let gate = Gate()
        other.link.interceptsRequest = { _ in await gate.wait(); return .worktrees([]) }
        app.palette.run("Remove Worktree…")
        XCTAssertEqual(app.palette.note, "Reading the Muxify Worktrees…")
        await app.until("Hetzner was not asked") { gate.holds }
        XCTAssertNotEqual(app.palette.note, "Muxify made no Worktree here yet.")
        gate.open()
        await app.until("no empty note: \(String(describing: app.palette.note))") {
            app.palette.note == "Muxify made no Worktree here yet."
        }
    }

    func testRemoveWorktreeRemovesAWorktreeThatOnlyAHostHas() async throws {
        let (app, other) = try await twoEnvironments()
        app.link.interceptsRequest = { _ in .worktrees([]) }
        listsWorktrees(other.link, "theirs")
        XCTAssertTrue(app.palette.offers("Remove Worktree…"))
        app.palette.run("Remove Worktree…")
        await app.until("Hetzner's row did not show") { app.palette.rowIDs == ["muxify-worktree-w1-on-Hetzner"] }
        app.palette.press("muxify-worktree-w1-on-Hetzner")
        app.palette.accept()
        await app.until("the palette did not close") { !app.palette.isOpen }
        XCTAssertEqual(removals(other.link), [.removeWorktree("w1", kill: false, force: false)])
        XCTAssertEqual(removals(app.link), [])
    }

    func testRemoveWorktreeIsNotOfferedWhileThisMacChangesSomething() async throws {
        let (app, _) = try await twoEnvironments()
        let gate = Gate()
        app.link.interceptsRequest = { _ in await gate.wait(); return nil }
        app.store.renameTopic("a", to: "A")
        await app.until("the rename did not start") { gate.holds }
        XCTAssertFalse(app.palette.offers("Remove Worktree…"))
        gate.open()
        await app.until("the rename did not end") { !app.store.changingTopic }
    }

    func testTheAppWindowCanGoToAHostWhileRemoveWorktreeRuns() async throws {
        let (app, _) = try await twoEnvironments()
        let gate = Gate()
        app.link.interceptsRequest = { [list = EnvironmentResponse.worktrees([worktree("w1", "mine")]), diskFull] request in
            if case .listWorktrees = request.command { return list }
            await gate.wait()
            return .failed(diskFull)
        }
        app.palette.run("Remove Worktree…")
        await app.until("this Mac's row did not show") { app.palette.rowIDs == ["muxify-worktree-w1"] }
        app.palette.press("muxify-worktree-w1")
        app.palette.accept()
        await app.until("this Mac did not get the request") { gate.holds }
        app.store.palette.close()
        try await goToHetzner(app)
        gate.open()
        await app.until("the Command did not end") { !app.alerts.isEmpty }
        XCTAssertEqual(app.alerts, ["Could not change the Topic: Local: No changes were made. The disk is full."])
        XCTAssertFalse(app.store.changingTopic)
    }
}
