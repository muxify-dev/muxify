import AppKit
import MuxifyTestSupport
import XCTest
@testable import MuxifyCore

/// The store reaches its Active Environment only through its `EnvironmentLink` (ADR 0089).
@MainActor
final class EnvironmentLinkStoreTests: XCTestCase {
    override func setUp() {
        super.setUp()
        // A read the store applies asks whether the app is active.
        _ = NSApplication.shared
    }

    private func configStore() -> ConfigStore {
        ConfigStore(path: FileManager.default.temporaryDirectory
            .appendingPathComponent("muxify-link-\(UUID().uuidString).yaml").path)
    }

    private func window(_ id: String, session: String = "$1") -> TmuxWindow {
        TmuxWindow(id: id, sessionID: session, sessionName: "app", index: 1, name: "shell", paneTitle: "",
                   path: "/work/app", command: "zsh", isActive: true, paneCount: 1,
                   hasBell: false, sessionActivity: 0, agent: "", storedBrowser: .init(), openRequests: [],
                   sessionPath: "/work/app")
    }

    private func snapshot(_ windows: [TmuxWindow]) -> TmuxSnapshot {
        TmuxSnapshot(windows: windows, clients: [], panes: [], serverRunning: true, serverID: "test")
    }

    /// Runs the main run loop until `condition` holds, for a store whose link changes after a background cleanup.

    func testWithTwoAppWindowsOnlyTheKeyOneAsksItsPublisherToWriteColourReports() throws {
        let links = [FakeEnvironmentLink(), FakeEnvironmentLink()]
        let stores = links.map { link in
            WorkspaceStore(configStore: configStore(), defaults: isolatedDefaults(), visitStore: isolatedVisits(), links: AppWindowLinks { _ in link })
        }
        let light = TerminalTheme(background: NSColor(srgbRed: 0xfb / 255, green: 0xf1 / 255, blue: 0xc7 / 255, alpha: 1),
                                  foreground: NSColor(srgbRed: 0x3c / 255, green: 0x38 / 255, blue: 0x36 / 255, alpha: 1))
        let colours = try XCTUnwrap(light.colours)

        stores[0].setWritesColourReports(true)
        stores[1].setWritesColourReports(false)
        for store in stores { store.ghosttyThemeChanged(light) }
        XCTAssertEqual(links[0].reportedColours.last, colours, "the key App Window did not write its colours")
        XCTAssertFalse(links[1].reportedColours.contains { $0 != nil }, "an App Window that is not key wrote colours")

        // The other App Window becomes key.
        stores[0].setWritesColourReports(false)
        stores[1].setWritesColourReports(true)
        XCTAssertEqual(links[0].reportedColours.last, .some(nil), "the App Window that resigned key kept writing")
        XCTAssertEqual(links[1].reportedColours.last, colours, "the App Window that became key did not write")
    }

    /// tmux does not say whose screen changed the focus, so the store decides: its Terminal's input within half a
    /// second makes the change this Mac's, which writes the Window; without one another screen took the Window, and
    /// the Terminal's next key or click takes its colours back, once.
    func testTheStoreWritesAWindowForItsOwnFocusChangeAndTakesATakenWindowBackOnTheNextInput() {
        let link = FakeEnvironmentLink()
        let clock = VirtualScheduler(now: Date(timeIntervalSinceReferenceDate: 1000))
        let store = WorkspaceStore(configStore: configStore(), defaults: isolatedDefaults(), visitStore: isolatedVisits(),
                                   scheduler: clock, links: AppWindowLinks { _ in link })
        store.startLinkForTesting()
        store.setWritesColourReports(true)

        store.ghosttyTerminalInput()
        clock.advance(by: .milliseconds(400))
        link.send(.focusChanged(window: "@1"))
        XCTAssertEqual(link.reportedWindows, ["@1"], "a focus change 0.4 s after the Terminal's input did not write its Window")

        clock.advance(by: .seconds(5))
        link.send(.focusChanged(window: "@2"))
        XCTAssertEqual(link.reportedWindows, ["@1"], "a focus change with no recent input wrote: another screen made it")

        clock.advance(by: .seconds(1))
        store.ghosttyTerminalInput()
        XCTAssertEqual(link.reportedWindows, ["@1", "@2"], "the next input did not take the Window's colours back")
        clock.advance(by: .seconds(1))
        store.ghosttyTerminalInput()
        XCTAssertEqual(link.reportedWindows, ["@1", "@2"], "a second input wrote again")

        clock.advance(by: .seconds(5))
        link.send(.windowTaken(window: "@3"))
        XCTAssertEqual(link.reportedWindows, ["@1", "@2"], "a taken Window was written before any input")
        clock.advance(by: .seconds(5))
        store.ghosttyTerminalInput()
        XCTAssertEqual(link.reportedWindows, ["@1", "@2", "@3"], "the input after another Client took the Window did not write it")
    }

    func testTerminalInputWithNoTakenWindowWritesNothing() {
        let link = FakeEnvironmentLink()
        let clock = VirtualScheduler(now: Date(timeIntervalSinceReferenceDate: 1000))
        let store = WorkspaceStore(configStore: configStore(), defaults: isolatedDefaults(), visitStore: isolatedVisits(),
                                   scheduler: clock, links: AppWindowLinks { _ in link })
        store.startLinkForTesting()
        store.setWritesColourReports(true)

        for _ in 0..<3 {
            clock.advance(by: .seconds(2))
            store.ghosttyTerminalInput()
        }

        XCTAssertEqual(link.reportedWindows, [], "input with no taken Window wrote")
    }

    func testAnAppWindowThatIsNotKeyNeverWritesAWindow() {
        let link = FakeEnvironmentLink()
        let clock = VirtualScheduler(now: Date(timeIntervalSinceReferenceDate: 1000))
        let store = WorkspaceStore(configStore: configStore(), defaults: isolatedDefaults(), visitStore: isolatedVisits(),
                                   scheduler: clock, links: AppWindowLinks { _ in link })
        store.startLinkForTesting()
        store.setWritesColourReports(false)

        store.ghosttyTerminalInput()
        clock.advance(by: .milliseconds(100))
        link.send(.focusChanged(window: "@1"))
        clock.advance(by: .seconds(5))
        link.send(.focusChanged(window: "@2"))
        link.send(.windowTaken(window: "@2"))
        clock.advance(by: .seconds(1))
        store.ghosttyTerminalInput()

        XCTAssertEqual(link.reportedWindows, [], "an App Window that is not key wrote a Window")
    }

    func testAnActionWhoseFeatureTheLinkLacksIsHiddenFromTheCommandPalette() {
        let link = FakeEnvironmentLink(features: .all)
        let store = WorkspaceStore(configStore: configStore(), defaults: isolatedDefaults(), visitStore: isolatedVisits(), links: AppWindowLinks { _ in link })
        XCTAssertTrue(store.palette.commands.contains(.newTopic))
        XCTAssertTrue(store.palette.commands.contains(.installExtensions))

        link.features = [.git]
        XCTAssertFalse(store.palette.commands.contains(.newTopic), "New Topic needs .topics")
        XCTAssertTrue(store.palette.commands.contains(.installExtensions), "Install Extensions asks only whether it is this Mac")

        let remote = FakeEnvironmentLink(isOnThisMac: false, features: .all)
        let remoteStore = WorkspaceStore(configStore: configStore(), defaults: isolatedDefaults(), visitStore: isolatedVisits(), links: AppWindowLinks { _ in remote })
        XCTAssertTrue(remoteStore.palette.commands.contains(.newTopic), "an Environment that serves Topics offers them")
        XCTAssertFalse(remoteStore.palette.commands.contains(.installExtensions))
    }

    func testAHostWithoutBenchLineGetsNoRaiseLowerLineDragOrChooseUnbenched() {
        let link = FakeEnvironmentLink(isOnThisMac: false, features: [.topics, .git, .worktrees])
        let store = WorkspaceStore(configStore: configStore(), defaults: isolatedDefaults(), visitStore: isolatedVisits(), links: AppWindowLinks { _ in link })
        store.startLinkForTesting()
        var first = TopicRecord(id: "a", title: "A"), second = TopicRecord(id: "b", title: "B")
        (first.order, second.order) = (0, 1)
        link.send(.topics(TopicContents(records: [first, second], benchLine: BenchLinePlace(order: 0.5))))
        XCTAssertFalse(store.canMoveBenchLine(.up), "Raise needs the Host's bench-line")
        XCTAssertFalse(store.canMoveBenchLine(.down))
        XCTAssertFalse(store.canChooseUnbenched)
        XCTAssertNil(store.boardPresence(of: .topic("b")), "Unbench does not apply to a Benched Topic, which that Host cannot unbench")

        link.features = .all
        XCTAssertTrue(store.canMoveBenchLine(.up))
        XCTAssertTrue(store.canChooseUnbenched)
        XCTAssertEqual(store.boardPresence(of: .topic("b")), false)
    }

    func testChangingTheActiveEnvironmentRetiresTheOldLinkAndDropsItsLateEvents() {
        var links: [FakeEnvironmentLink] = []
        let box = RemoteEnvironment(name: "box", host: "box", username: "user")
        // The Config names no Remote Environment, so reconciling moves the App Window to Local.
        let store = WorkspaceStore(configStore: configStore(), environment: box, defaults: isolatedDefaults(), visitStore: isolatedVisits(), links: AppWindowLinks { environment in
            let link = FakeEnvironmentLink(isOnThisMac: environment == nil, features: environment == nil ? .all : [.git])
            links.append(link)
            return link
        })
        store.startLinkForTesting()
        XCTAssertEqual(links.count, 1)
        XCTAssertTrue(links[0].isConnected)

        store.reconcileEnvironments()
        eventually("the new Environment got no connected link") { links.count == 2 && links[1].isConnected }
        XCTAssertEqual(links.count, 2, "a link never changes target: the new Environment gets a new one")
        XCTAssertTrue(links[1].isConnected)
        XCTAssertTrue(links[0].isRetired)
        XCTAssertTrue(store.link === links[1])
        XCTAssertTrue(store.link.isOnThisMac)

        links[0].send(.snapshot(snapshot([window("@1")])))
        links[0].send(.topics(TopicContents(records: [TopicRecord(id: "late", title: "Late")], benchLine: BenchLinePlace(order: 1))))
        XCTAssertEqual(store.windows, [], "a retired link's late events are dropped")
        XCTAssertEqual(store.records, [])
        XCTAssertNil(store.benchLine)

        links[1].send(.snapshot(snapshot([window("@2")])))
        XCTAssertEqual(store.windows.map(\.id), ["@2"])
    }

    func testALinksFirstEventsFillWindowsRecordsAndTheBenchLineWhole() {
        let link = FakeEnvironmentLink()
        let first = [TopicRecord(id: "a", title: "A"), TopicRecord(id: "b", title: "B")]
        link.initial = [.topics(TopicContents(records: first, benchLine: BenchLinePlace(order: 1)))]
        let store = WorkspaceStore(configStore: configStore(), defaults: isolatedDefaults(), visitStore: isolatedVisits(), links: AppWindowLinks { _ in link })
        XCTAssertEqual(store.records, [], "nothing shows before the store subscribes")

        store.startLinkForTesting()
        XCTAssertEqual(store.records, first)
        XCTAssertEqual(store.benchLine?.place, SortKey(legacyOrder: 1))
        link.send(.snapshot(snapshot([window("@1"), window("@2", session: "$2")])))
        XCTAssertEqual(store.windows.map(\.id), ["@1", "@2"])

        // Each event replaces what its key names whole: nothing of the last one is kept.
        let next = [TopicRecord(id: "c", title: "C")]
        link.send(.topics(TopicContents(records: next)))
        XCTAssertEqual(store.records, next)
        XCTAssertNil(store.benchLine)
        link.send(.snapshot(snapshot([window("@3")])))
        XCTAssertEqual(store.windows.map(\.id), ["@3"])
    }

    /// The store takes the read that came with a `changed` as its own: the fake link cannot read, so only the carried
    /// read can show the new Window.
    func testAChangedWithItsReadShowsTheReadAndReadsTheServerNoMore() {
        let link = FakeEnvironmentLink()
        let store = WorkspaceStore(configStore: configStore(), defaults: isolatedDefaults(), visitStore: isolatedVisits(), links: AppWindowLinks { _ in link })
        store.startLinkForTesting()
        link.send(.snapshot(snapshot([window("@1")])))

        link.send(.changed(read: EnvironmentPublisher.SessionsRead(snapshot: snapshot([window("@1"), window("@2", session: "$2")]),
                                                                    started: .now)))
        eventually("the store did not show the read of the changed: \(store.windows.map(\.id))") {
            store.windows.map(\.id) == ["@1", "@2"]
        }
    }

    /// A read of the link's that started before the store's last write may not show it: the store reads itself.
    func testAChangedWhoseReadStartedBeforeTheStoresLastWriteMakesTheStoreReadItself() {
        let tmux = FakeTmux()
        _ = tmux.newSession("app")
        let link = FakeEnvironmentLink.local(tmux: tmux)
        link.runsRequests = true
        let store = WorkspaceStore(configStore: configStore(), defaults: isolatedDefaults(), visitStore: isolatedVisits(), links: AppWindowLinks { _ in link })
        store.startLinkForTesting()
        eventually("the store does not show the Session") { store.windows.count == 1 }
        let shown = store.windows
        let early = EnvironmentPublisher.SessionsRead(snapshot: snapshot(shown + [window("@9", session: "$9")]), started: .now)
        // A write that no read of the store's follows: `early` is then the newest read, and only the write refuses it.
        store.stopReadingTerminal()
        final class Reads { var count = 0 }
        let reads = Reads()
        link.afterRead = { reads.count += 1 }

        link.send(.changed(read: early))
        eventually("the store took the read that started before its write") { reads.count > 0 }
        XCTAssertFalse(store.windows.contains { $0.id == "@9" }, "the store shows the read that started before its write")
    }

    /// A read of the link's that started before the store's own read shows the server as it was before. When it comes
    /// after that read, as one that came while it ran does, the store drops it and keeps what its own read showed.
    func testAChangedWhoseReadStartedBeforeTheStoresOwnReadDoesNotUndoThatRead() {
        let tmux = FakeTmux()
        _ = tmux.newSession("app")
        let link = FakeEnvironmentLink.local(tmux: tmux)
        let store = WorkspaceStore(configStore: configStore(), defaults: isolatedDefaults(), visitStore: isolatedVisits(), links: AppWindowLinks { _ in link })
        store.startLinkForTesting()
        eventually("the store does not show the Session") { store.windows.count == 1 }
        let early = EnvironmentPublisher.SessionsRead(snapshot: snapshot(store.windows), started: .now)
        link.publishesChanges = false
        _ = tmux.newSession("two")
        store.refresh()
        eventually("the store's own read did not show the new Session") { store.windows.count == 2 }
        final class Shown { var atNextRead: Int? }
        let shown = Shown()
        link.afterRead = { shown.atNextRead = store.windows.count }

        link.send(.changed(read: early))
        // The next read waits for the one of `early`, if the store takes it.
        store.refresh()
        eventually("the store did not read again") { shown.atNextRead != nil || store.windows.count != 2 }
        XCTAssertEqual(store.windows.count, 2, "the store took the read that started before its own read")
        XCTAssertEqual(shown.atNextRead, 2, "the store took the read that started before its own read")
    }

    /// A shown Environment drops a read of the link's that started before its own last read, as the store does.
    func testAShownEnvironmentDropsAChangedWhoseReadStartedBeforeItsOwnRead() {
        let tmux = FakeTmux()
        _ = tmux.newSession("app")
        let link = FakeEnvironmentLink(isOnThisMac: false, tmux: tmux)
        let shown = ShownEnvironment(environment: box, link: link, scheduler: VirtualScheduler(),
                                     configStore: ConfigStore(path: "/nonexistent/config.yaml"))
        shown.start()
        defer { shown.stop() }
        eventually("the shown Environment does not show the Session") { shown.windows.count == 1 }
        let early = EnvironmentPublisher.SessionsRead(snapshot: snapshot(shown.windows), started: .now)
        _ = tmux.newSession("two")
        link.send(.changed(read: nil))
        eventually("its own read did not show the new Session") { shown.windows.count == 2 }

        link.send(.changed(read: early))
        XCTAssertEqual(shown.windows.count, 2, "it took the read that started before its own read")
    }

    // MARK: - The Host Server's fallback

    private let box = RemoteEnvironment(name: "box", host: "box", username: "user")

    /// A store on a Host link that serves Topics, whose Sessions-only link takes over when its server cannot run.
    private func hostStore(scheduler: any Scheduler = SystemScheduler.shared)
        -> (WorkspaceStore, host: FakeEnvironmentLink, sessionsOnly: FakeEnvironmentLink) {
        let host = FakeEnvironmentLink(isOnThisMac: false, features: [.topics, .git])
        let sessionsOnly = FakeEnvironmentLink(isOnThisMac: false, features: [])
        host.fallback = sessionsOnly
        let store = WorkspaceStore(configStore: configStore(), environment: box, defaults: isolatedDefaults(), visitStore: isolatedVisits(),
                                   scheduler: scheduler, links: AppWindowLinks { _ in host })
        store.startLinkForTesting()
        host.send(.topics(TopicContents(records: [TopicRecord(id: "a", title: "A")])))
        return (store, host, sessionsOnly)
    }

    func testThreeFailedStartsWithinAMinuteSwapInTheSessionsOnlyLinkWithoutRetireAndBumpGeneration() {
        let clock = VirtualScheduler()
        let (store, host, sessionsOnly) = hostStore(scheduler: clock)
        XCTAssertEqual(store.records.map(\.id), ["a"])

        host.send(.serverStopped(lastLine: "first"))
        clock.advance(by: .seconds(30))
        host.send(.serverStopped(lastLine: "second"))
        XCTAssertEqual(host.restarts, 2, "a server that stopped starts again on a new channel")
        XCTAssertTrue(store.link === host)
        XCTAssertNil(store.topicsUnavailableNote)

        clock.advance(by: .seconds(29))
        host.send(.serverStopped(lastLine: "panic: third"))
        XCTAssertTrue(store.link === sessionsOnly, "the third stop within 60 s swaps in the Sessions-only link")
        XCTAssertEqual(host.restarts, 2, "nothing starts the server again")
        XCTAssertFalse(host.isRetired, "the swap keeps the master and the attach: no retire")
        XCTAssertEqual(store.records, [], "the Mac keeps no copy of the Host's Topics")
        XCTAssertEqual(store.topicsUnavailableNote,
                       "Topics are unavailable on box: the Host Server stopped 3 times in a minute (panic: third).")
        XCTAssertEqual(store.sidebarModeSwitchRefusal, store.topicsUnavailableNote)
        XCTAssertEqual(store.shownSidebarMode, .sessions)
        XCTAssertEqual(store.board.mode, .sessions)
        XCTAssertFalse(store.palette.commands.contains(.newTopic))

        // `generation` moved on: what the Host link still sends is dropped, the Sessions-only link's arrives.
        host.send(.topics(TopicContents(records: [TopicRecord(id: "late", title: "Late")])))
        host.send(.snapshot(snapshot([window("@9")])))
        XCTAssertEqual(store.records, [])
        XCTAssertEqual(store.windows, [])
        sessionsOnly.send(.snapshot(snapshot([window("@1")])))
        XCTAssertEqual(store.windows.map(\.id), ["@1"])
    }

    /// A Pane id names a Pane of one tmux server: `%5` of the Sessions-only link's server is another Pane.
    func testAChatSendThatStartedOnALinkNeverReachesTheLinkThatReplacedIt() async {
        let (store, host, sessionsOnly) = hostStore()
        let runner = store.chatRunner()
        _ = try? await runner(.paste(pane: "%5", text: "hi"))
        host.send(.serverUnavailable(.tooOld("muxify 1a2b3c4 1700000000")))
        XCTAssertTrue(store.link === sessionsOnly)

        do {
            _ = try await runner(.sendKeys(target: "%5", keys: ["Enter"], literal: false, client: nil))
            XCTFail("the Enter of a send from the old link went")
        } catch {
            XCTAssertEqual(error as? ChatSendStop, .linkChanged)
        }
        XCTAssertEqual(host.commands, [.paste(pane: "%5", text: "hi")])
        XCTAssertEqual(sessionsOnly.commands, [], "the new link got a command of a send that began on the old one")
    }

    func testStopsMoreThanAMinuteApartStartTheServerAgainEachTime() {
        let clock = VirtualScheduler()
        let (store, host, _) = hostStore(scheduler: clock)
        for line in ["first", "second", "third", "fourth"] {
            host.send(.serverStopped(lastLine: line))
            clock.advance(by: .seconds(31))
        }
        XCTAssertEqual(host.restarts, 4)
        XCTAssertTrue(store.link === host)
        XCTAssertNil(store.topicsUnavailableNote)
        XCTAssertEqual(store.records.map(\.id), ["a"])
    }

    func testAHostServerThatCannotRunFallsBackAtOnceWithTheSpecsReason() {
        let cases: [(String, HostServerUnavailable, String)] = [
            ("no server mode", .tooOld("muxify 1a2b3c4 1700000000"), "the Host's muxify is too old (muxify 1a2b3c4 1700000000)"),
            ("no shared protocol", .tooOld("muxify 9f8e7d6 1900000000"), "the Host's muxify is too old (muxify 9f8e7d6 1900000000)"),
            ("hello timeout", .noAnswer, "the Host Server did not answer"),
            ("no Host CLI", .notInstalled("failed: no Host CLI for sunos i86pc"),
             "the Host CLI could not be installed (failed: no Host CLI for sunos i86pc)"),
        ]
        for (name, unavailable, reason) in cases {
            let (store, host, sessionsOnly) = hostStore()
            host.send(.serverUnavailable(unavailable))
            XCTAssertTrue(store.link === sessionsOnly, name)
            XCTAssertEqual(host.restarts, 0, name)
            XCTAssertFalse(host.isRetired, name)
            XCTAssertEqual(store.topicsUnavailableNote, "Topics are unavailable on box: \(reason).", name)
        }
    }

    func testTheGitViewOfASessionsOnlyWindowSaysWhyItIsUnavailable() {
        let (store, host, sessionsOnly) = hostStore()
        host.gitAnswer = { _ in .snapshot(GitSnapshot(root: "/work/app", repositoryName: "app", head: "main")) }
        XCTAssertNil(store.gitViewUnavailableMessage, "a Host Server that serves reads the repository")

        host.send(.serverUnavailable(.tooOld("muxify 1a2b3c4 1700000000")))
        XCTAssertTrue(store.link === sessionsOnly)
        let message = "The Git View is unavailable on box: the Host's muxify is too old (muxify 1a2b3c4 1700000000)."
        XCTAssertEqual(store.gitViewUnavailableMessage, message)
        // The Git View's read fails with it, and the Git View shows it where it shows a read that failed.
        var shown: String?
        store.readGit(.status(folder: "/work/app"), \.snapshot) { result in
            if case .failure(let error) = result { shown = GitView.message(for: error) }
        }
        XCTAssertEqual(shown, message)
        let subscription = store.watchRepository("/work/app") { _ in XCTFail("a Sessions-only link sent a repository event") }
        subscription.cancel()
    }

    func testASessionsOnlyWindowRefusesTheWorktreeActionsWithTheFallbacksReason() async {
        let (store, host, sessionsOnly) = hostStore()
        host.features = .all
        XCTAssertNil(store.worktreesRefusal, "a Host Server keeps the Host's Muxify Worktrees")
        host.features = [.topics, .git]
        XCTAssertEqual(store.worktreesRefusal, "Muxify Worktrees are unavailable on box: its Host Server has not answered yet.")

        host.send(.serverUnavailable(.tooOld("muxify 1a2b3c4 1700000000")))
        XCTAssertTrue(store.link === sessionsOnly)
        let expected = "Muxify Worktrees are unavailable on box: the Host's muxify is too old (muxify 1a2b3c4 1700000000)."
        XCTAssertEqual(store.worktreesRefusal, expected)
        var alerts: [String] = []
        store.showAlert = { _, text in alerts.append(text) }
        XCTAssertFalse(store.perform(EnvironmentRequest(.createWorktree(name: "fix", from: "/home/me/app", start: .head, open: true))),
                       "Create Worktree does not start")
        XCTAssertFalse(store.perform(EnvironmentRequest(.removeWorktree("w1", kill: false, force: false))), "Remove Worktree does not start")
        XCTAssertEqual(alerts.count, 2)
        XCTAssertTrue(alerts.allSatisfy { $0.hasSuffix(expected) }, "\(alerts)")
        guard case .failure(let list) = await store.listWorktrees() else { return XCTFail("the Muxify Worktree list was not refused") }
        XCTAssertEqual(list.message, expected)
        guard case .failure(let starts) = await store.newWorktreeStarts(from: "/home/me/app") else { return XCTFail("the start step was not refused") }
        XCTAssertEqual(starts.message, expected)
        XCTAssertEqual(sessionsOnly.commands, [], "nothing reached the Host")
    }

    // MARK: - The Config

    private func configStore(text: String) throws -> ConfigStore {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-link-\(UUID().uuidString).yaml")
        try text.write(to: file, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        return ConfigStore(path: file.path)
    }

    /// A store on a Remote Environment's link, connected by the link's first read.
    private func connectedRemoteStore(_ link: FakeEnvironmentLink, local: String = "") throws -> WorkspaceStore {
        let store = WorkspaceStore(configStore: try configStore(text: local), environment: box, defaults: isolatedDefaults(), visitStore: isolatedVisits(), links: AppWindowLinks { _ in link })
        store.startLinkForTesting()
        link.send(.snapshot(snapshot([window("@1")])))
        return store
    }

    func testAHostConfigWithItsOverridesReplacesTheLocalOneAndAHostWithNoneFallsBackToTheLocalConfig() throws {
        let link = FakeEnvironmentLink(isOnThisMac: false, features: [.topics, .git])
        let store = try connectedRemoteStore(link, local: "ui:\n  status_line:\n    enabled: false\n")
        XCTAssertFalse(store.config.statusLine.enabled, "before the Host's Config comes, the window runs with the local one")

        link.send(.config(.host(HostConfig(path: "/home/u/.config/muxify/config.yaml", home: "/home/u",
                                           text: "override: ~/machine.yaml\nui:\n  status_line:\n    enabled: false\n",
                                           overrides: [.init(path: "~/machine.yaml", text: "ui:\n  status_line:\n    enabled: true\n")]))))
        XCTAssertTrue(store.config.statusLine.enabled, "the Host's Override applies on top of the Host's Config")
        XCTAssertNotNil(store.remoteConfig)

        link.send(.config(.host(HostConfig(path: "/home/u/.config/muxify/config.yaml", home: "/home/u", text: nil))))
        XCTAssertNil(store.remoteConfig, "a Host with no Config has no remote Config")
        XCTAssertFalse(store.config.statusLine.enabled, "a Host with no Config runs with the local Config (ADR 0010)")

        link.send(.config(.host(HostConfig(path: "/home/u/.config/muxify/config.yaml", home: "/home/u",
                                           text: "ui:\n  status_line:\n    enabled: true\n"))))
        XCTAssertTrue(store.config.statusLine.enabled)
        link.send(.config(.host(HostConfig(path: "/home/u/.config/muxify/config.yaml", home: "/home/u", text: "ui: [\n"))))
        XCTAssertTrue(store.config.statusLine.enabled, "a syntax error keeps the last good Host Config")
        XCTAssertFalse(store.remoteConfig?.problems.isEmpty ?? true)
    }

    func testReloadConfigAndConnectingAskTheLinkForItsConfigAgain() throws {
        let link = FakeEnvironmentLink(isOnThisMac: false, features: [.git])
        let store = try connectedRemoteStore(link)
        XCTAssertEqual(link.configReloads, 1, "connecting reads the Config")
        store.reloadConfig()
        XCTAssertEqual(link.configReloads, 2, "Reload Config reads the Config again")

        let local = FakeEnvironmentLink()
        let localStore = WorkspaceStore(configStore: configStore(), defaults: isolatedDefaults(), visitStore: isolatedVisits(), links: AppWindowLinks { _ in local })
        localStore.startLinkForTesting()
        localStore.reloadConfig()
        XCTAssertEqual(local.configReloads, 0, "this Mac's Config is the ConfigStore's, which reloads itself")
    }

    func testTheSessionsOnlyLinkReadsTheHostsConfigAgainOnEachReload() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mxc-" + UUID().uuidString, isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let folder = home.appendingPathComponent(".config/muxify", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // The fixture's ssh runs the remote command here, with the Host's home.
        let ssh = root.appendingPathComponent("ssh")
        try """
        #!/bin/bash
        unset TMUX TMUX_PANE XDG_CONFIG_HOME
        export HOME=\(Tmux.shellQuote(home.path))
        for arg do command=$arg; done
        exec /bin/sh -c "$command"

        """.write(to: ssh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh.path)
        let file = folder.appendingPathComponent("config.yaml")
        try "override: ~/machine.yaml\nui:\n  header_height: 30\n".write(to: file, atomically: true, encoding: .utf8)
        try "ui:\n  header_height: 40\n".write(to: home.appendingPathComponent("machine.yaml"), atomically: true, encoding: .utf8)

        let link = SessionsOnlyEnvironmentLink(environment: box, sshExecutable: ssh.path)
        try link.connect()
        defer { link.retire(flushing: [], edits: []); link.cleanup() }
        var configs: [HostConfig] = []
        let subscription = link.subscribe { event in
            if case .config(.host(let config)) = event { configs.append(config) }
        }
        defer { subscription.cancel() }

        link.reloadConfig()
        await eventually("the Sessions-only link read no Config") { configs.count == 1 }
        XCTAssertEqual(configs.first?.path, file.path)
        XCTAssertEqual(configs.first?.shownPath, "~/.config/muxify/config.yaml")
        XCTAssertEqual(configs.first?.text, "override: ~/machine.yaml\nui:\n  header_height: 30\n")
        XCTAssertEqual(configs.first?.overrides, [.init(path: "~/machine.yaml", text: "ui:\n  header_height: 40\n")])

        try "ui:\n  header_height: 50\n".write(to: file, atomically: true, encoding: .utf8)
        // absence: a Sessions-only link does not watch the Config, so the write sends nothing.
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(configs.count, 1, "a Sessions-only link does not watch the Config")
        link.reloadConfig()
        await eventually("Reload Config did not read the Config again") { configs.count == 2 }
        XCTAssertEqual(configs.last?.text, "ui:\n  header_height: 50\n")

        try FileManager.default.removeItem(at: file)
        link.reloadConfig()
        await eventually("a removed Config was not read as missing") { configs.count == 3 }
        XCTAssertEqual(configs.last?.isMissing, true)
    }

    /// A Host with no Host Server: the Sessions-only link's Listener sits in the Session of its own Terminal's Client,
    /// which the bootstrap's marker names, and follows that Client to another Session. It makes no Session.
    func testTheSessionsOnlyListenerSitsInItsTerminalsSessionAndFollowsItsClient() async throws {
        let host = try TestRemoteHost()
        defer { withExtendedLifetime(host) {} }
        // The fixture's ssh runs the remote command here, on the host's tmux server and with its home.
        let ssh = host.root.url.appendingPathComponent("ssh")
        try """
        #!/bin/bash
        unset TMUX TMUX_PANE XDG_CONFIG_HOME XDG_STATE_HOME
        export TMUX_TMPDIR=\(Tmux.shellQuote(host.root.url.path)) HOME=\(Tmux.shellQuote(host.home.path))
        export PATH=\(Tmux.shellQuote(host.bin.path)):/usr/bin:/bin:/usr/sbin:/sbin TERM=xterm-256color LC_ALL=C
        for arg do
            if [ "$arg" = -O ]; then exit 0; fi
            if [ "$arg" = -tt ]; then exec 2>&1; fi
            command=$arg
        done
        exec /bin/sh -c "$command"

        """.write(to: ssh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh.path)
        _ = try host.raw(["new-session", "-d", "-s", "start", "/bin/sh"])

        let link = SessionsOnlyEnvironmentLink(environment: box, sshExecutable: ssh.path)
        try link.connect()
        defer { link.retire(flushing: [], edits: []); link.cleanup() }
        let terminal = Process()
        terminal.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        terminal.arguments = ["-q", "/dev/null", "/bin/sh", "-c",
                              try link.terminalCommand([], target: nil, picksLatestSession: true, newSession: nil, hidesStatusLine: false)]
        terminal.environment = host.environment
        let input = Pipe()
        terminal.standardInput = input
        terminal.standardOutput = FileHandle.nullDevice
        terminal.standardError = FileHandle.nullDevice
        try terminal.run()
        defer { host.stop(terminal); try? input.fileHandleForWriting.close() }

        /// The Terminal's Client as a read of the link names it, and the Sessions of the control Clients.
        func placement() -> (tty: String?, session: String?, listeners: [String]) {
            let snapshot = try? link.snapshotNow()
            let tty = snapshot?.ownClientTTY
            let session = snapshot?.clients.first { $0.tty == tty && !$0.isControl }?.sessionID
            let listeners = ((try? host.raw(["list-clients", "-F", "#{client_control_mode} #{session_id}"])) ?? "")
                .split(separator: "\n").filter { $0.hasPrefix("1 ") }.map { String($0.dropFirst(2)) }
            return (tty, session, listeners)
        }
        await eventually("the Terminal's Client is not attached") { placement().tty != nil }
        link.startListening()
        let sessions = try host.raw(["list-sessions", "-F", "#{session_id}"])
        await eventually("the Listener is not in the Terminal's Session") {
            let now = placement()
            return now.session != nil && now.listeners == [now.session!]
        }
        XCTAssertEqual(try host.raw(["list-sessions", "-F", "#{session_id}"]), sessions, "the Listener made a Session")

        let other = try host.raw(["new-session", "-d", "-P", "-F", "#{session_id}", "-s", "listener-follows", "/bin/sh"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try host.raw(["switch-client", "-c", try XCTUnwrap(placement().tty), "-t", other])
        await eventually("the Listener did not follow the Terminal's Client") {
            let now = placement()
            return now.session == other && now.listeners == [other]
        }
    }

    func testTheSessionsOnlyLinkRefusesARequestThatNeedsATopicRecordAndRunsTheOthers() async throws {
        let link = SessionsOnlyEnvironmentLink(environment: RemoteEnvironment(name: "box", host: "unused", username: "unused"))
        let list = await link.run(EnvironmentRequest(.list), client: nil, local: nil)
        XCTAssertEqual(list, .failed(EnvironmentLinkError.topicsRefused))
        let topic = await link.run(EnvironmentRequest(.newWindow(command: nil), target: .topic(.id("t"))), client: nil, local: nil)
        XCTAssertEqual(topic, .failed(EnvironmentLinkError.topicsRefused), "a Topic target is found through the records")
        let worktree = await link.run(EnvironmentRequest(.listWorktrees(all: true, from: nil)), client: nil, local: nil)
        XCTAssertEqual(worktree, .failed(EnvironmentLinkError.worktreesRefused))
        let window = await link.run(EnvironmentRequest(.newWindow(command: nil)), client: nil, local: nil)
        XCTAssertNil(window, "a Session request goes to the service, which a link that is not connected has not")
        XCTAssertFalse(SessionsOnlyEnvironmentLink.noRecords.state.path.hasPrefix(MuxifyPaths().state.path),
                       "a Sessions-only service never reads this Mac's Topic records")
    }

    func testARetiredLinkEndsItsRequestsCancelled() async throws {
        let state = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: state) }
        let link = LocalEnvironmentLink(topics: TopicStore(paths: MuxifyPaths(environment: ["XDG_STATE_HOME": state.path],
                                                                               home: "/nonexistent")))
        try link.connect()
        // Retiring flushes nothing and runs no tmux here: there are no commands and no Client marker.
        link.retire(flushing: [], edits: [])
        do {
            _ = try await link.view(.activePane(window: "@1"))
            XCTFail("a retired link ran a request")
        } catch {
            XCTAssertEqual(error as? TmuxError, .cancelled)
        }
    }
}
