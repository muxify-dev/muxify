import AppKit
import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

final class TopicsTests: XCTestCase {
    private func window(_ id: String, session: String, topic: String? = nil, path: String = "/work/app") -> TmuxWindow {
        .fixture(id: id, sessionID: session, sessionName: "renamed-by-hand", name: "editor", paneTitle: "editor",
                 path: "/different/active/pane", hasBell: true, topicID: topic, sessionPath: path)
    }

    func testASessionKeepsItsTmuxNameATopicWithNoLiveSessionIsDormantAndTheRestAreNoTopic() {
        var topic = TopicRecord(id: "a", title: "Fix reward")
        topic.sessions = [.object(["repository_path": .string("/work/app"), "worktree_path": .string("/trees/fix")]),
                          .object(["repository_path": .string("/work/app/tools")])]
        var dormant = TopicRecord(id: "b", slug: "untitled-3")
        dormant.sessions = [.object(["id": .string("saved"), "name": .string("debug/untitled-3"), "base_name": .string("debug"), "directory": .string("/work/app")])]
        var settled = TopicRecord(id: "settled", title: "Done")
        settled.settledAt = "2026-10-06T20:00:00Z"
        let windows = [window("@1", session: "$1", topic: "a", path: "/trees/fix/src"),
                       window("@2", session: "$1", topic: "a", path: "/trees/fix/src"),
                       window("@3", session: "$2", topic: "a", path: "/work/app/tools/bin"),
                       window("@4", session: "$3", topic: "a", path: "/work/application"),
                       window("@5", session: "$4"), window("@6", session: "$5", topic: "missing"),
                       window("@7", session: "$6", topic: "settled")]
        let model = BoardModel(records: [topic, dormant, settled], windows: windows, config: Config(), selection: TopicSelection())
        XCTAssertEqual(model.rows.map(\.title), ["Fix reward", "Untitled 3"])
        XCTAssertEqual(model.rows[0].sessions.map(\.baseName), ["renamed-by-hand", "renamed-by-hand", "renamed-by-hand"])
        XCTAssertEqual(model.rows[0].sessions[0].windows.count, 2)
        XCTAssertNotEqual(model.rows[0].state, .dormant)
        XCTAssertEqual(model.rows[1].state, .dormant)
        XCTAssertEqual(model.rows[1].idleLabel, "Dormant")
        XCTAssertEqual(model.noTopicSessions.count, 3)
    }

    func testANewActiveTopicOpensAloneAndTheUserCanCloseIt() {
        let records = [TopicRecord(id: "a"), TopicRecord(id: "b"), TopicRecord(id: "no-topic")]
        let windows = [window("@1", session: "$1", topic: "a"), window("@2", session: "$1", topic: "a"),
                       window("@3", session: "$2", topic: "b"), window("@4", session: "$3")]
        var selection = TopicSelection()
        func open() -> Set<TopicGroupID> {
            Set(BoardModel(records: records, windows: windows, config: Config(), selection: selection,
                            location: selection.windowLocation).rows.filter(\.isExpanded).map(\.id))
        }
        selection.select(windowID: "@1", activeTopic: .topic("a"))
        XCTAssertEqual(open(), [.topic("a")], "only the Active Topic is open at start")
        selection.setTopic(.topic("b"), open: true)
        selection.setTopic(.topic("b"), open: true)
        XCTAssertEqual(open(), [.topic("a"), .topic("b")], "opening an open Topic keeps it open")
        selection.setTopic(.topic("a"), open: false)
        XCTAssertEqual(open(), [.topic("b")], "the Active Topic closes like any other")
        selection.select(windowID: "@2", activeTopic: .topic("a"))
        XCTAssertEqual(open(), [.topic("b")], "another Window of the same Topic keeps what the user opened and closed")
        selection.select(windowID: "@3", activeTopic: .topic("b"))
        XCTAssertEqual(open(), [.topic("b")], "a new Active Topic opens alone")
        selection.select(windowID: "@4", activeTopic: .noTopic)
        XCTAssertEqual(selection.openTopics(for: .noTopic), [], "No Topic has no card to open")
        XCTAssertNotEqual(TopicGroupID.noTopic, .topic("no-topic"))
    }

    func testTheCardOfAnEmptyTopicStaysOpenWhenASessionOfItBecomesTheLocation() {
        let records = [TopicRecord(id: "a"), TopicRecord(id: "work")]
        var windows = [window("@1", session: "$1", topic: "a")]
        var selection = TopicSelection()
        func model(_ location: Location) -> BoardModel {
            BoardModel(records: records, windows: windows, config: Config(), selection: selection, location: location)
        }
        func isOpen(_ location: Location) -> Bool { model(location).rows.first { $0.id == .topic("work") }?.isExpanded == true }
        let first = Location.window(WindowID(rawValue: "@1")!)
        selection.select(windowID: "@1", activeTopic: model(first).activeTopic)
        // A press on the card of the Topic with no Session: the card opens and the Location goes to its Empty Topic.
        selection.setTopic(.topic("work"), open: true)
        let page = Location.emptyTopic(.topic("work"))
        selection.select(windowID: nil, activeTopic: model(page).activeTopic)
        XCTAssertNotNil(model(page).emptyTopic, "the Topic with no Session shows its Empty Topic")
        XCTAssertTrue(isOpen(page))

        windows.append(window("@2", session: "$2", topic: "work"))
        let arrived = Location.window(WindowID(rawValue: "@2")!)
        selection.select(windowID: "@2", activeTopic: model(arrived).activeTopic)
        XCTAssertNil(model(arrived).emptyTopic, "the Empty Topic stayed after its Session arrived")
        XCTAssertTrue(isOpen(arrived), "the card closed when its Session became the Location")
    }

    func testSessionCardsOneKeepsOnlyTheLocationsCardOpenUntilTheNextMove() {
        var cards: Set<String> = ["old"]
        var location: String?
        func move(to session: String?, rule: Config.Sidebar.SessionCards) {
            cards = SessionCardSelection.open(cards, from: location, to: session, rule: rule)
            location = session
        }
        move(to: "a", rule: .one)
        XCTAssertEqual(cards, ["a"], "moving to a Session leaves only its card open")
        cards.insert("b")
        move(to: "a", rule: .one)
        XCTAssertEqual(cards, ["a", "b"], "a card opened by hand stays open while the Location stays in the Session")
        cards.remove("a")
        move(to: "a", rule: .one)
        XCTAssertEqual(cards, ["b"], "the Location's card closed by hand stays closed while the Location stays")
        move(to: "c", rule: .one)
        XCTAssertEqual(cards, ["c"], "the next move closes the cards opened by hand")
        move(to: nil, rule: .one)
        XCTAssertEqual(cards, ["c"], "no Location closes nothing")
    }

    func testSessionCardsAnyOpensTheLocationsCardAndKeepsTheOthers() {
        XCTAssertEqual(SessionCardSelection.open(["a", "b"], from: "a", to: "c", rule: .any), ["a", "b", "c"])
        XCTAssertEqual(SessionCardSelection.open(["b"], from: "a", to: "b", rule: .any), ["b"])
        XCTAssertEqual(SessionCardSelection.open([], from: "a", to: "a", rule: .any), [], "no move opens nothing")
        XCTAssertEqual(SessionCardSelection.open([], from: nil, to: "a", rule: .any), ["a"])
    }

    func testTheModelOpensTheNewActiveTopicBeforeTheSelectionCatchesUp() {
        let records = [TopicRecord(id: "a"), TopicRecord(id: "b")]
        let windows = [window("@1", session: "$1", topic: "a"), window("@2", session: "$2", topic: "b")]
        var selection = TopicSelection()
        selection.select(windowID: "@1", activeTopic: .topic("a"))
        selection.setTopic(.topic("a"), open: false)
        selection.windowID = "@2"
        let rows = BoardModel(records: records, windows: windows, config: Config(), selection: selection,
                        location: selection.windowLocation).rows
        XCTAssertEqual(rows.filter(\.isExpanded).map(\.id), [.topic("b")])
    }

    func testUntitledNumbersRemainStableWhenManualOrderChanges() {
        var first = TopicRecord(id: "a")
        var second = TopicRecord(id: "b", slug: "untitled-1")
        let third = TopicRecord(id: "c")
        func titles() -> [TopicGroupID: String] {
            let model = BoardModel(records: [third, second, first], windows: [], config: Config(), selection: TopicSelection())
            return Dictionary(uniqueKeysWithValues: model.rows.map { ($0.id, $0.title) })
        }
        let before = titles()
        first.order = 20
        second.order = -10
        XCTAssertEqual(titles(), before)
        XCTAssertEqual(Set(before.values), ["Untitled 1", "Untitled 2", "Untitled 3"])
    }

    /// tmux tells the app that a Session left its Topic by the unset `@muxify_topic`: the next model has the Session in
    /// No Topic, and its Topic is Dormant when it remembers the Session, else Empty.
    func testASessionWhoseTopicOptionIsUnsetGoesBackToNoTopicAndLeavesItsTopicDormantOrEmpty() {
        var remembers = TopicRecord(id: "leaves", title: "Leaves")
        remembers.sessions = [.object(["id": .string("saved"), "name": .string("beta/leaves"), "directory": .string("/work/app")])]
        for (record, idle) in [(remembers, "Dormant"), (TopicRecord(id: "never", title: "Never"), "Empty")] {
            func model(topic: String?) -> BoardModel {
                BoardModel(records: [record], windows: [window("@1", session: "$1", topic: topic)], config: Config(), selection: TopicSelection())
            }
            let joined = model(topic: record.id)
            XCTAssertNil(joined.rows.first?.idleLabel, "\(record.id) is not live with its Session")
            XCTAssertEqual(joined.noTopicSessions.map(\.id.session), [])
            let left = model(topic: nil)
            XCTAssertEqual(left.rows.first?.idleLabel, idle, record.id)
            XCTAssertEqual(left.noTopicSessions.map(\.id.session), ["$1"], "the Session did not go back to No Topic")
        }
    }

    @MainActor func testTheConfigsSessionOrderOrdersACardsSessionsByCreationAndAReloadOrdersThemAgain() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-order-\(UUID().uuidString).yaml").path
        try "".write(toFile: path, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }
        // tmux lists Sessions by name, so the newer one comes first.
        let windows: [TmuxWindow] = [.fixture(id: "@2", sessionID: "$2", sessionName: "alpha/order", topicID: "order", sessionCreated: 200),
                                     .fixture(id: "@1", sessionID: "$1", sessionName: "beta/order", topicID: "order", sessionCreated: 100)]
        let link = FakeEnvironmentLink()
        link.initial = [.topics(TopicContents(records: [TopicRecord(id: "order", title: "Order")])),
                        .snapshot(TmuxSnapshot(windows: windows, clients: [], panes: [], serverRunning: true, serverID: "test"))]
        let configStore = ConfigStore(path: path)
        let store = WorkspaceStore(configStore: configStore, defaults: isolatedDefaults(), visitStore: isolatedVisits(), links: AppWindowLinks { _ in link })
        store.startLinkForTesting()
        func order() -> [String] { store.board.rows.first { $0.id == .topic("order") }?.sessions.map(\.id.session) ?? [] }
        XCTAssertEqual(order(), ["$1", "$2"], "the Sessions are not oldest first by default")
        try "topics:\n  session_order: newest_first\n".write(toFile: path, atomically: true, encoding: .utf8)
        configStore.reload()
        XCTAssertEqual(order(), ["$2", "$1"], "topics.session_order: newest_first did not put the newest Session first")
    }

    @MainActor func testMoveUpAndSortSessionsByCreationSendTheirRequests() async {
        let link = FakeEnvironmentLink()
        link.initial = [.topics(TopicContents(records: [TopicRecord(id: "order", title: "Order")]))]
        let store = store(on: link)
        store.moveSession("$2", to: .up)
        await eventually("Move Up sent nothing") { link.requests.count == 1 && !store.changingTopic }
        store.sortSessionsByCreation(ofTopic: "order")
        await eventually("Sort Sessions by Creation sent nothing") { link.requests.count == 2 && !store.changingTopic }
        XCTAssertEqual(link.requests, [EnvironmentRequest(.moveSession(to: .up), target: .session(SessionID(rawValue: "$2")!)),
                                       EnvironmentRequest(.sortSessions, target: .topic(.id("order")))])
    }

    /// `muxify://select?topic=` waits for a read of tmux that can show the Topic, then goes there: to its Empty Topic
    /// page for a Topic with no Session.
    @MainActor func testASelectTopicURLShowsThatTopic() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-select-\(UUID().uuidString).yaml").path
        try "".write(toFile: path, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }
        _ = NSApplication.shared
        let snapshot = TmuxSnapshot(windows: [window("@1", session: "$1", topic: "here")], clients: [], panes: [], serverRunning: true, serverID: "test")
        let link = FakeEnvironmentLink(tmux: FakeTmux(snapshot))
        link.initial = [.topics(TopicContents(records: [TopicRecord(id: "here", title: "Here"), TopicRecord(id: "there", title: "There")])),
                        .snapshot(snapshot)]
        let store = WorkspaceStore(configStore: ConfigStore(path: path), defaults: isolatedDefaults(), visitStore: isolatedVisits(), links: AppWindowLinks { _ in link })
        store.handle(try XCTUnwrap(URL(string: "muxify://select?topic=there")))
        store.startLinkForTesting()
        await eventually("the URL did not show the Topic there") { store.location == .emptyTopic(.topic("there")) }
    }

    /// A Host can need a second SSH connection, and longer than a request waits on this Mac. What the URL named shows when
    /// the Host answers, also a Topic, whose record comes after the first read.
    @MainActor func testASelectURLWaitsForItsHostToAnswer() async throws {
        _ = NSApplication.shared
        let home = RemoteEnvironment(name: "Home", host: "home.example", username: "test")
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-select-\(UUID().uuidString).yaml").path
        addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }
        try "".write(toFile: path, atomically: true, encoding: .utf8)
        for (url, shown) in [("muxify://select?host=home&topic=there", Location.emptyTopic(.topic("there"))),
                             ("muxify://select?host=home&window=@1", .window(WindowID(rawValue: "@1")!))] {
            let clock = VirtualScheduler()
            let servers = FakeServers()
            var links: [FakeEnvironmentLink] = []
            let store = WorkspaceStore(configStore: ConfigStore(path: path), environment: home, defaults: isolatedDefaults(),
                                       visitStore: isolatedVisits(), scheduler: clock,
                                       terminals: Terminals(theme: { nil }, failure: { nil }, make: { servers.terminal($0, otherwise: FakeTmux()) }),
                                       links: AppWindowLinks { _ in
                let tmux = FakeTmux(TmuxSnapshot(windows: [self.window("@1", session: "$1", topic: "here"), self.window("@2", session: "$2", topic: "")],
                                                 clients: [], panes: [], serverRunning: true, serverID: "test"))
                tmux.failReads(with: .notReady)
                let link = FakeEnvironmentLink.host(tmux: tmux)
                link.server = "link-\(links.count)"
                link.attachmentEnd = AttachmentEnd(exitStatus: 255, failureMessage: "Operation timed out", shouldReconnect: true, closedSnapshot: nil)
                servers.tmux[link.server!] = tmux
                servers.links[link.server!] = link
                links.append(link)
                return link
            })
            store.handle(try XCTUnwrap(URL(string: url)))
            store.startLinkForTesting()
            let first = try XCTUnwrap(store.terminal as? FakeTerminal, "the store attached no Terminal to the Host")
            clock.advance(by: .seconds(20))
            first.exit()
            store.terminalClosed(first)
            clock.advance(by: .seconds(1))
            await eventually("the store did not connect again") { links.count == 2 && store.terminal != nil }
            clock.advance(by: .seconds(20))
            let link = links[1]
            link.tmux?.answerReads()
            store.refresh()
            await eventually("the store did not read the Host: \(store.environmentStatus)") { store.isConnected && !store.windows.isEmpty }
            link.send(.topics(TopicContents(records: [TopicRecord(id: "here", title: "Here"), TopicRecord(id: "there", title: "There")])))
            store.refresh()
            await eventually("\(url) shows \(String(describing: store.location))") { store.location == shown }
            let closed = expectation(description: "the store closed its links")
            store.shutdown { closed.fulfill() }
            await fulfillment(of: [closed], timeout: 3)
        }
    }
}
