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

    func testForgetOfADormantOrSettledTopicSaysItRemovesTheTopicForGoodAndCancelKeepsIt() async {
        var settled = TopicRecord(id: "settled", title: "Forget settled")
        settled.settledAt = "2031-01-01T00:00:00Z"
        let link = FakeEnvironmentLink()
        link.initial = [.topics(TopicContents(records: [TopicRecord(id: "dormant", title: "Forget dormant"), settled]))]
        link.forgetAnswer = (sessions: [], worktrees: [])
        let store = store(on: link)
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
        }
    }

    func testRenameTopicStartsAtTheTitleAndItsAcceptSendsTheTypedTitle() async {
        let topic = TopicRecord(id: "alert-rename", title: "Alert rename")
        let link = FakeEnvironmentLink()
        link.initial = [.topics(TopicContents(records: [topic]))]
        let store = store(on: link)
        // The card's Rename Topic… begins the step as the Sidebar's `renameTopic` does.
        store.palette.begin(.text(.renameTopic(topic)), text: topic.title ?? "")
        XCTAssertEqual(store.palette.query, "Alert rename")
        XCTAssertEqual(store.palette.breadcrumb, "Alert rename › Rename")
        store.palette.query = "Alert renamed"
        store.palette.acceptSelected()
        let request = await sent(1, on: link, by: store)
        XCTAssertEqual(request, EnvironmentRequest(.rename(title: "Alert renamed"), target: .topic(.id("alert-rename"))))
    }

    func testForgetSettledOlderThanListsOnlyTheOldSettledTopicsAndConfirmSendsItsDays() async {
        func settled(_ id: String, daysAgo: Double) -> TopicRecord {
            var record = TopicRecord(id: id, title: id)
            record.settledAt = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-daysAgo * 86_400))
            return record
        }
        let link = FakeEnvironmentLink()
        link.initial = [.topics(TopicContents(records: [settled("old-a", daysAgo: 20), settled("old-b", daysAgo: 20), settled("new", daysAgo: 0)]))]
        let store = store(on: link)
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

    func testWithTagsInTheConfigAndNoTagPlacementNoCardShowsTagsAndEditTagsIsStillOffered() throws {
        var topic = TopicRecord(id: "tagged", title: "Tagged")
        topic.tags = [try XCTUnwrap(Tag(name: "work"))]
        let tags = "topics:\n  tags:\n    work: {color: blue}\n    personal: {}\n"
        for placement in ["", "sidebar:\n  tag_placement: corner\n"] {
            let link = FakeEnvironmentLink()
            link.initial = [.topics(TopicContents(records: [topic]))]
            let store = store(on: link, config: tags + placement)
            let row = try XCTUnwrap(store.board.rows.first { $0.id == .topic("tagged") })
            XCTAssertEqual(store.cardTags(row) == nil, placement.isEmpty, "with \(placement.isEmpty ? "no" : "a") tag_placement")
            store.showTopic(.topic("tagged"))
            XCTAssertTrue(store.palette.commands.contains(.editTags), "Edit Tags… is not offered")
        }
    }
}
