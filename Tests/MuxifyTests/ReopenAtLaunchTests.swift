import AppKit
import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

final class ReopenAtLaunchTests: XCTestCase {
    private func topic(_ id: String, remembers: Bool = true, settled: Bool = false, pinned: Bool = false,
                       order: Double = 0) -> TopicRecord {
        var record = TopicRecord(id: id, title: id)
        record.order = order
        record.isPinned = pinned
        if settled { record.settledAt = "2026-11-01T10:00:00Z" }
        if remembers { record.sessions = [.object(["id": .string("s-" + id), "name": .string(id), "directory": .string("/tmp")])] }
        return record
    }

    /// Pinned, above the Bench line and below it are Dormant; the others are not.
    private var records: [TopicRecord] {
        [topic("pinned", pinned: true), topic("in-play", order: 0), topic("guest", order: 1),
         topic("bench-1", order: 2), topic("bench-2", order: 3),
         topic("settled", settled: true), topic("empty", remembers: false), topic("live", order: 4)]
    }

    /// Two Board Sessions: `scratch` is live, `notes` is Dormant.
    private var contents: TopicContents {
        TopicContents(records: records, boardSessions: [BoardSession(id: "notes", order: 9), BoardSession(id: "scratch", order: 10)])
    }

    private var windows: [TmuxWindow] {
        [.fixture(topicID: "live"), .fixture(id: "@2", sessionID: "$2"), .fixture(id: "@3", sessionID: "$3", savedSessionID: "scratch")]
    }

    private let dormantTopics: [BoardCardID] = [.topic("pinned"), .topic("in-play"), .topic("guest"), .topic("bench-1"), .topic("bench-2")]

    func testTheKeyOffReopensNoTopic() {
        var reopen = ReopenAtLaunch()
        XCTAssertEqual(reopen.cards(in: "Local", enabled: false, contents: contents, windows: []), [])
        XCTAssertEqual(reopen.cards(in: "Local", enabled: false, contents: contents, windows: windows), [])
    }

    func testTheKeyOnReopensEveryDormantOpenTopicAndBoardSessionAndNoSettledEmptyOrLiveOne() {
        var reopen = ReopenAtLaunch()
        XCTAssertEqual(reopen.cards(in: "Local", enabled: true, contents: contents, windows: windows), dormantTopics + [.session("notes")])
    }

    func testAfterARestartEveryOpenTopicThatRemembersASessionAndEveryBoardSessionIsChosen() {
        XCTAssertEqual(ReopenAtLaunch.dormant(contents: contents, windows: []),
                       dormantTopics + [.topic("live"), .session("notes"), .session("scratch")])
    }

    func testEachEnvironmentGetsOneAnswerPerLaunchSoATmuxRestartReopensNothing() {
        var reopen = ReopenAtLaunch()
        XCTAssertEqual(reopen.cards(in: "Local", enabled: true, contents: contents, windows: windows).count, 6)
        // The tmux server restarted while Muxify ran: every open Topic and Board Session is Dormant again.
        XCTAssertEqual(reopen.cards(in: "Local", enabled: true, contents: contents, windows: []), [])
        XCTAssertEqual(reopen.cards(in: "devbox", enabled: true, contents: contents, windows: windows).count, 6)
        XCTAssertEqual(reopen.cards(in: "devbox", enabled: true, contents: contents, windows: windows), [])
    }

    func testTheFirstAnswerCountsEvenWithTheKeyOff() {
        var reopen = ReopenAtLaunch()
        XCTAssertEqual(reopen.cards(in: "Local", enabled: false, contents: contents, windows: []), [])
        // Turning the key on while Muxify runs waits for the next launch.
        XCTAssertEqual(reopen.cards(in: "Local", enabled: true, contents: contents, windows: []), [])
    }

    @MainActor func testLaunchUsesTheFirstVisibleTopicOnlyOnTheBoard() async throws {
        _ = NSApplication.shared
        for mode in [SidebarMode.board, .sessions] {
            let tmux = FakeTmux()
            for id in ["second", "first", "bench"] {
                try tmux.setOption(tmux.newSession(id), "@muxify_topic", id)
            }
            let first = try XCTUnwrap(tmux.windows.first { $0.topicID == "first" })
            let bench = try XCTUnwrap(tmux.windows.first { $0.topicID == "bench" })
            _ = try tmux.run(.setLastWindow(window: bench.id))
            let link = FakeEnvironmentLink.local(tmux: tmux)
            link.initial = [.topics(TopicContents(records: [topic("first", order: 1), topic("second", order: 2), topic("bench", order: 3)],
                                                   benchLine: BenchLinePlace(order: 2.5)))]
            let defaults = isolatedDefaults()
            defaults.set(mode.rawValue, forKey: "sidebarWorkView")
            let terminals = Terminals(theme: { nil }, failure: { nil }, make: { FakeTerminal(launch: $0, tmux: tmux) })
            let store = WorkspaceStore(configStore: ConfigStore(path: "/nonexistent/config.yaml"), defaults: defaults,
                                       visitStore: isolatedVisits(), terminals: terminals, links: AppWindowLinks { _ in link })
            store.startLinkForTesting()
            await eventually("no initial Window") { store.selectedWindowID != nil }
            XCTAssertEqual(store.selectedWindowID, mode == .board ? first.id : bench.id)
            store.select(try XCTUnwrap(store.windows.first { $0.id == bench.id }))
            link.send(.snapshot(try link.snapshotNow()))
            XCTAssertEqual(store.selectedWindowID, bench.id, "a later read must keep an explicit pick")
            await withCheckedContinuation { wait in store.shutdown { wait.resume() } }
        }
    }

    @MainActor func testAHostBoardThatArrivesLateRespectsAnExplicitWindowPick() async throws {
        _ = NSApplication.shared
        for explicit in [false, true] {
            let tmux = FakeTmux()
            for id in ["first", "picked", "latest"] {
                try tmux.setOption(tmux.newSession(id), "@muxify_topic", id)
            }
            let link = FakeEnvironmentLink.host(tmux: tmux)
            link.server = "box"
            link.awaitingHostServer = true
            let terminals = Terminals(theme: { nil }, failure: { nil }, make: { launch in
                let terminal = FakeTerminal(launch: launch, tmux: tmux)
                tmux.markedClientTTY = terminal?.ttyName
                return terminal
            })
            let environment = RemoteEnvironment(name: "box", host: "box", username: "user")
            let store = WorkspaceStore(configStore: ConfigStore(path: "/nonexistent/config.yaml"), environment: environment,
                                       defaults: isolatedDefaults(), visitStore: isolatedVisits(), terminals: terminals,
                                       links: AppWindowLinks { _ in link })
            store.startLinkForTesting()
            link.send(.snapshot(try link.snapshotNow()))
            let picked = try XCTUnwrap(store.windows.first { $0.topicID == "picked" })
            if explicit { store.select(picked) }
            link.awaitingHostServer = false
            link.serve()
            link.send(.topics(TopicContents(records: [topic("first", order: 1), topic("picked", order: 2), topic("latest", order: 3)])))
            link.send(.snapshot(try link.snapshotNow()))
            XCTAssertEqual(store.selectedWindow?.topicID, explicit ? "picked" : "first")
            await withCheckedContinuation { wait in store.shutdown { wait.resume() } }
        }
    }

    /// A launch on a server with none of the user's Sessions offers Start a Session… by itself, but not while Reopen at
    /// launch makes the Sessions of the Dormant Topics: then it attaches to one of them, as at any launch.
    @MainActor func testALaunchThatReopensTopicsOpensNoStartASessionPalette() async throws {
        var dormant = TopicRecord(id: "dormant", title: "Dormant")
        dormant.sessions = [.object(["id": .string("s-dormant"), "name": .string("work/dormant"), "directory": .string("/tmp")])]
        let none = TmuxSnapshot(windows: [], clients: [], panes: [], serverRunning: true, serverID: "test")
        let reopened = TmuxSnapshot(windows: [.fixture(sessionName: "work/dormant", topicID: "dormant")], clients: [], panes: [],
                                    serverRunning: true, serverID: "test")
        for reopens in [false, true] {
            let path = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-reopen-\(UUID().uuidString).yaml").path
            try (reopens ? "topics:\n  reopen_at_launch: true\n" : "").write(toFile: path, atomically: true, encoding: .utf8)
            addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }
            _ = NSApplication.shared
            let tmux = FakeTmux(none)
            let link = FakeEnvironmentLink(tmux: tmux)
            link.initial = [.topics(TopicContents(records: [dormant])), .snapshot(none)]
            link.runsRequests = true
            // The Reopen makes the Topic's Session, which the next read of tmux shows.
            link.requestAnswer = { _ in
                tmux.load(reopened)
                return .changed(TopicChange(topicID: "dormant"))
            }
            // Reopen at launch answers once per Environment name in a process, so each store has a name of its own.
            let environment = RemoteEnvironment(name: "reopen-\(UUID().uuidString)", host: "box", username: "user")
            let store = WorkspaceStore(configStore: ConfigStore(path: path), environment: environment, defaults: isolatedDefaults(),
                                       visitStore: isolatedVisits(), links: AppWindowLinks { _ in link })
            store.startLinkForTesting()
            if reopens {
                await eventually("the launch did not Reopen the Dormant Topic") { !link.requests.isEmpty && !store.changingTopic }
                XCTAssertEqual(link.requests, [EnvironmentRequest(.reopen, target: .topic(.id("dormant")))])
                // absence: no Start a Session… palette opens after the Reopen ends.
                try await Task.sleep(for: .milliseconds(500))
                XCTAssertFalse(store.palette.isOpen, "the Start a Session palette opened while Reopen at launch made the Sessions")
            } else {
                await eventually("a launch with no Session did not offer Start a Session…") { store.palette.isOpen }
                guard case .startSession? = store.palette.flow else { return XCTFail("the palette is not Start a Session…") }
            }
        }
    }

    @MainActor func testAReopenAtLaunchThatNeedsAWorktreeAgainIsRefusedAndSkippedSilently() async throws {
        var dormant = TopicRecord(id: "dormant", title: "Dormant")
        dormant.sessions = [.object(["id": .string("s-dormant"), "name": .string("work/dormant"), "directory": .string("/tmp")])]
        let none = TmuxSnapshot(windows: [], clients: [], panes: [], serverRunning: true, serverID: "test")
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-reopen-\(UUID().uuidString).yaml").path
        try "topics:\n  reopen_at_launch: true\nworktrees:\n  recreate_on_reopen: false\n".write(toFile: path, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }
        _ = NSApplication.shared
        let link = FakeEnvironmentLink(tmux: FakeTmux(none))
        link.initial = [.topics(TopicContents(records: [dormant])), .snapshot(none)]
        link.runsRequests = true
        link.requestAnswer = { _ in
            .failed(TopicFailure(kind: .worktreeRecreationRefused, phase: .nothingChanged, message: "Reopen must make a Worktree again."))
        }
        let environment = RemoteEnvironment(name: "reopen-\(UUID().uuidString)", host: "box", username: "user")
        let store = WorkspaceStore(configStore: ConfigStore(path: path), environment: environment, defaults: isolatedDefaults(),
                                   visitStore: isolatedVisits(), links: AppWindowLinks { _ in link })
        var alerts: [String] = []
        store.showAlert = { _, text in alerts.append(text) }
        store.startLinkForTesting()
        await eventually("the launch did not Reopen the Dormant Topic") { !link.requests.isEmpty && !store.changingTopic }
        XCTAssertEqual(link.requests, [EnvironmentRequest(.reopen, target: .topic(.id("dormant")))], "Reopen at launch sends no consent")
        XCTAssertEqual(alerts, [])
    }

    func testTheReopenPageNamesTheBranchAndFolderOfEachWorktreeItMakesAgain() {
        let spec = TopicPlan.WorktreeSpec(repositoryPath: "/work/app", path: "/work/trees/app/ship", branch: "ship")
        XCTAssertEqual(ReopenChoiceView.warning(for: .init(spec: spec, base: nil, recordID: "r", movedFrom: nil)),
                       "Makes the Worktree again: checks out ship at /work/trees/app/ship")
        let moved = TopicPlan.WorktreeSpec(repositoryPath: "/work/app", path: "/work/trees/app/ship-2", branch: "ship")
        XCTAssertEqual(ReopenChoiceView.warning(for: .init(spec: moved, base: nil, recordID: "r", movedFrom: "/work/trees/app/ship")),
                       "Makes the Worktree again: checks out ship at /work/trees/app/ship-2, because /work/trees/app/ship holds something else")
    }
}
