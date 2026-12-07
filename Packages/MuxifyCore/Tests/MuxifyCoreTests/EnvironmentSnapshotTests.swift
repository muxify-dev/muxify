import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

final class EnvironmentSnapshotTests: XCTestCase {
    /// A Window of `session`. A `guest` one points at the Board Session that `boardSession(session, order:)` makes.
    private func window(_ session: String, name: String? = nil, topic: String? = nil, guest: Bool = false, created: Int = 0,
                        activity: Int = 0, index: Int = 0, active: Bool = true) -> TmuxWindow {
        .fixture(id: "@\(UUID().uuidString.prefix(8))", sessionID: session, sessionName: name ?? "s" + session.dropFirst(),
                 index: index, isActive: active, sessionActivity: activity, topicID: topic, savedSessionID: guest ? "board" + session : "",
                 sessionCreated: created)
    }

    private func boardSession(_ session: String, order: Double) -> BoardSession {
        BoardSession(id: "board" + session, order: order, session: .object(["name": .string("s" + session.dropFirst())]))
    }

    private func topic(_ id: String, order: Double, title: String? = nil) -> TopicRecord {
        var record = TopicRecord(id: id, title: title ?? id.capitalized)
        record.order = order
        return record
    }

    /// An Agent in the first Window of `session`.
    private struct AgentPane {
        let session: String
        let status: AgentStatus
        var unread = false
    }

    private func snapshot(_ records: [TopicRecord], benchLine: Double? = nil, boardSessions: [BoardSession] = [], windows: [TmuxWindow],
                          agents: [AgentPane] = [],
                          inPlay: Int = 3, tags: ConfigTags? = nil) -> EnvironmentSnapshot {
        var topics = Config.Topics()
        topics.tags = tags
        // Without a stored line, the line goes after the first `inPlay` cards that are not Pinned.
        let line = BenchLineFixture(records: records, boardSessions: boardSessions, above: inPlay)
        let panes = agents.enumerated().map { index, agent in
            TmuxPane(id: "%\(index)", windowID: windows.first { $0.sessionID == agent.session }!.id, command: "claude", agent: "claude",
                     agentStatus: agent.status.rawValue, unread: agent.unread)
        }
        return EnvironmentSnapshot(contents: TopicContents(records: line.records, benchLine: benchLine ?? line.benchLine,
                                                           boardSessions: line.boardSessions),
                                   tmux: TmuxSnapshot(windows: windows, clients: [], panes: panes, serverRunning: true),
                                   topics: topics, notifications: Config.Notifications())
    }

    func testAWindowListsTheAgentsThatAClientCanFollowOnlyWhenTheHostListsThem() throws {
        let shown = window("$1")
        var starting = TmuxPane(id: "%1", windowID: shown.id, command: "2.1.337", agent: "", agentStatus: "", unread: false)
        starting.agentStart = AgentStart(kind: .claude, since: 1_800_000_000)
        let running = TmuxPane(id: "%2", windowID: shown.id, command: "claude", agent: "claude", agentStatus: "working", unread: false,
                               agentConversation: "c-1")
        let named = TmuxPane(id: "%3", windowID: shown.id, command: "node", agent: "my-agent", agentStatus: "working", unread: false,
                             agentConversation: "x")
        let plain = TmuxPane(id: "%4", windowID: shown.id, command: "zsh", agent: "", agentStatus: "", unread: false)
        let tmux = TmuxSnapshot(windows: [shown], clients: [], panes: [starting, running, named, plain], serverRunning: true)
        func read(listsAgents: Bool) -> EnvironmentSnapshot {
            EnvironmentSnapshot(contents: TopicContents(records: []), tmux: tmux, topics: Config.Topics(), notifications: Config.Notifications(),
                                listsAgents: listsAgents)
        }

        let agents = try XCTUnwrap(read(listsAgents: true).sessions.first?.windows.first?.agents)
        XCTAssertEqual(agents.map(\.pane), ["%1", "%2"], "a named Agent with no Chat Adapter and a plain Pane are no Agents to follow")
        XCTAssertEqual(agents.map(\.phase), [.starting, .running])
        XCTAssertEqual(agents.map(\.since), [1_800_000_000, nil])
        XCTAssertEqual(agents.map(\.conversation), [nil, "c-1"])
        XCTAssertNil(read(listsAgents: false).sessions.first?.windows.first?.agents, "a read that does not list them leaves the key out")

        let json = String(decoding: try JSONEncoder().encode(read(listsAgents: true)), as: UTF8.self)
        XCTAssertTrue(json.contains(#""agents":[{"#), json)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(read(listsAgents: false)), as: UTF8.self).contains(#""agents""#))
        let none = TmuxSnapshot(windows: [shown], clients: [], panes: [plain], serverRunning: true)
        let empty = EnvironmentSnapshot(contents: TopicContents(records: []), tmux: none, topics: Config.Topics(), notifications: Config.Notifications(),
                                        listsAgents: true)
        XCTAssertEqual(empty.sessions.first?.windows.first?.agents, [], "a Window with none says so")
        XCTAssertTrue(String(decoding: try JSONEncoder().encode(empty), as: UTF8.self).contains(#""agents":[]"#))
    }

    /// Each card as one short line: the kind, then the Topic id or the Session id.
    private func names(_ cards: [EnvironmentSnapshot.Card]) -> [String] {
        cards.map { card in
            switch card {
            case .topic(let topic, _, _): return "topic:" + topic.id
            case .session(let session, _): return "session:" + session
            case .dormantSession(let id, _): return "dormant:" + id
            }
        }
    }

    /// The cards above the Bench line and the cards below it.
    private func sections(_ snapshot: EnvironmentSnapshot) -> (places: [String], bench: [String])? {
        switch snapshot.unpinned {
        case .benchLine(let above, let below): return (names(above), names(below))
        }
    }

    /// The Board as a reader without `bench-line` takes it, from the old form's JSON (`LegacySnapshot`).
    private func olderRead(_ snapshot: EnvironmentSnapshot, withoutBoard: Bool = false) throws -> OlderShownRead {
        try JSONDecoder().decode(OlderShownRead.self, from: try JSONEncoder().encode(LegacySnapshot(snapshot, withoutBoard: withoutBoard)))
    }

    private func topicCard(_ id: String, in snapshot: EnvironmentSnapshot) -> (topic: EnvironmentSnapshot.Topic, mark: CardMark?, sessions: [String])? {
        for card in snapshot.cards {
            if case .topic(let topic, let mark, let sessions) = card, topic.id == id { return (topic, mark, sessions) }
        }
        return nil
    }

    func testWindowReadsKeepIndexOrderAndShareNotificationRules() throws {
        let record = topic("a", order: 0)
        let windows = (0..<6).map { window("$1", topic: record.id, index: $0, active: $0 == 2) }
        let panes = [
            TmuxPane(id: "%0", windowID: windows[0].id, command: "claude", agent: "claude", agentStatus: "working", unread: false),
            TmuxPane(id: "%1", windowID: windows[0].id, command: "claude", agent: "claude", agentStatus: "blocked", unread: false),
            TmuxPane(id: "%2", windowID: windows[1].id, command: "claude", agent: "claude", agentStatus: "done", unread: true),
            TmuxPane(id: "%3", windowID: windows[2].id, command: "claude", agent: "claude", agentStatus: "failed", unread: true),
            TmuxPane(id: "%4", windowID: windows[3].id, command: "claude", agent: "claude", agentStatus: "working", unread: false),
            TmuxPane(id: "%5", windowID: windows[4].id, command: "claude", agent: "claude", agentStatus: "done", unread: false)
        ]
        let loose = window("$2")
        let tmux = TmuxSnapshot(windows: Array(windows.reversed()) + [loose], clients: [], panes: panes, serverRunning: true)
        for enabled in [true, false] {
            var notifications = Config.Notifications()
            notifications.doneEnabled = enabled
            notifications.failedEnabled = enabled
            notifications.blockedEnabled = enabled
            let shown = EnvironmentSnapshot(contents: TopicContents(records: [record]),
                                            tmux: tmux, topics: Config.Topics(), notifications: notifications)
            let detail = TopicDetail(record: record, label: "A", snapshot: tmux, sessionPaths: [], topics: Config.Topics(),
                                     notifications: notifications, branches: TopicBranches(records: [record]) { _ in nil })
            let session = try XCTUnwrap(shown.sessions.first { $0.id == "$1" })
            let detailed = try XCTUnwrap(detail.sessions.first)
            let expected: [AgentMark?] = enabled ? [.blocked, .done, .failed, .working, nil, nil]
                                                : [.working, nil, nil, .working, nil, nil]
            XCTAssertEqual(session.windows.map(\.id), windows.map(\.id))
            XCTAssertEqual(session.windows.map(\.index), Array(0..<6))
            XCTAssertEqual(session.windows.map(\.name), windows.map(\.name))
            XCTAssertEqual(session.windows.map(\.active), [false, false, true, false, false, false])
            XCTAssertEqual(session.windows.map(\.mark), expected)
            XCTAssertEqual(detailed.windows.map(\.id), windows.map(\.id))
            XCTAssertEqual(detailed.windows.map(\.mark), expected)
            XCTAssertEqual(shown.sessions.first { $0.id == "$2" }?.windows.map(\.id), [loose.id])
            let data = try JSONEncoder().encode(shown)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let sessions = try XCTUnwrap(json["sessions"] as? [[String: Any]])
            let encoded = try XCTUnwrap(sessions.first { $0["id"] as? String == "$1" }?["windows"] as? [[String: Any]])
            XCTAssertEqual(Set(try XCTUnwrap(encoded.first).keys), ["id", "index", "name", "active", "mark"])
            XCTAssertTrue(encoded[5]["mark"] is NSNull)
            XCTAssertEqual(encoded[0]["mark"] as? String, enabled ? "blocked" : "working")
            XCTAssertEqual(try JSONDecoder().decode(EnvironmentSnapshot.self, from: data), shown)
            let detailData = try JSONEncoder().encode(detail)
            let detailJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: detailData) as? [String: Any])
            let detailSessions = try XCTUnwrap(detailJSON["sessions"] as? [[String: Any]])
            let detailWindows = try XCTUnwrap(detailSessions.first?["windows"] as? [[String: Any]])
            XCTAssertTrue(detailWindows[5]["mark"] is NSNull)
            XCTAssertEqual(try JSONDecoder().decode(TopicDetail.self, from: detailData), detail)
        }
    }

    func testABoardSessionAboveTheLineIsACardOfThePlacesAndNotInNoTopic() {
        let shown = snapshot([topic("a", order: 0), topic("b", order: 2)], boardSessions: [boardSession("$3", order: 1)],
                             windows: [window("$1", topic: "a"), window("$3", guest: true), window("$4")])
        XCTAssertEqual(sections(shown)?.places, ["topic:a", "session:$3", "topic:b"])
        XCTAssertEqual(shown.noTopic, ["$4"], "a Board Session has a card, so it is not in no_topic")
    }

    func testADormantBoardSessionIsADormantSessionCardAtItsPlaceAboveTheLine() throws {
        let shown = snapshot([topic("a", order: 0), topic("g", order: 2)], boardSessions: [boardSession("$3", order: 1), boardSession("$4", order: 3)],
                             windows: [window("$1", topic: "a"), window("$4", guest: true)], inPlay: 4)
        XCTAssertEqual(sections(shown)?.places, ["topic:a", "dormant:board$3", "topic:g", "session:$4"], "a Dormant one keeps its place")
        XCTAssertTrue(shown.placesHave(.dormantSession(id: "board$3", name: "s3")), "the name its Session had")
        XCTAssertEqual(shown.noTopic, [])

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let text = String(decoding: try encoder.encode(shown), as: UTF8.self)
        XCTAssertTrue(text.contains(#"{"id":"board$3","kind":"dormant_session","name":"s3","sessions":[]}"#), text)
        XCTAssertEqual(try JSONDecoder().decode(EnvironmentSnapshot.self, from: Data(text.utf8)), shown)
    }

    func testABoardSessionInAPlaceIsACardOfThePlacesAndAnOlderReaderSeesAnOpenPlaceForADormantOne() throws {
        let shown = snapshot([topic("a", order: 0), topic("b", order: 3)],
                             boardSessions: [boardSession("$2", order: 1), boardSession("$3", order: 2)],
                             windows: [window("$1", topic: "a"), window("$2", guest: true)], inPlay: 3)
        XCTAssertEqual(sections(shown)?.places, ["topic:a", "session:$2", "dormant:board$3"])
        XCTAssertEqual(sections(shown)?.bench, ["topic:b"], "the Bench holds only Topics")
        XCTAssertEqual(try olderRead(shown, withoutBoard: true).places, [.topic("a"), .session("$2"), .openPlace("board$3")],
                       "each place keeps its number for a reader that does not know a Dormant Board Session")
    }

    func testTheStoredLineCutsTheListIntoTheShownCardsAndTheBench() {
        let records = [topic("a", order: 0), topic("b", order: 2), topic("c", order: 3)]
        let shown = snapshot(records, benchLine: 2.5, windows: [])
        XCTAssertEqual(sections(shown)?.places, ["topic:a", "topic:b"])
        XCTAssertEqual(sections(shown)?.bench, ["topic:c"])
        let raised = snapshot(records, benchLine: -1, windows: [])
        XCTAssertEqual(sections(raised)?.places, [])
        XCTAssertEqual(sections(raised)?.bench, ["topic:a", "topic:b", "topic:c"])
    }

    func testAPinnedTopicIsPinnedAndHoldsNoPlace() {
        var pinned = topic("p", order: 5)
        pinned.isPinned = true
        let shown = snapshot([topic("a", order: 0), pinned], windows: [], inPlay: 1)
        XCTAssertEqual(names(shown.pinned), ["topic:p"])
        XCTAssertEqual(sections(shown)?.places, ["topic:a"])
    }

    func testAPinnedBoardSessionIsAmongThePinnedCardsAndAnOlderReaderSeesALiveOneAsANoTopicSession() throws {
        var pinnedTopic = topic("p", order: 0)
        pinnedTopic.isPinned = true
        var live = boardSession("$2", order: 1), dormant = boardSession("$3", order: 2)
        live.isPinned = true
        dormant.isPinned = true
        let shown = snapshot([pinnedTopic, topic("a", order: 0)], boardSessions: [live, dormant],
                             windows: [window("$1", topic: "a"), window("$2", guest: true), window("$4")], inPlay: 2)
        XCTAssertEqual(names(shown.pinned), ["topic:p", "session:$2", "dormant:board$3"], "a Dormant one stays among the Pinned cards")
        XCTAssertEqual(sections(shown)?.places, ["topic:a"])
        XCTAssertEqual(shown.noTopic, ["$4"])

        let older = try olderRead(shown, withoutBoard: true)
        XCTAssertEqual(older.pinned, [.topic("p")], "a reader without board knows only Topics among the Pinned cards")
        XCTAssertEqual(older.noTopic, ["$2", "$4"], "the live one is a No Topic Session, in tmux order")
        XCTAssertFalse(older.cards.contains(.dormant("board$3")), "and the Dormant one is gone")

        let text = String(decoding: try JSONEncoder().encode(shown), as: UTF8.self)
        XCTAssertEqual(try JSONDecoder().decode(EnvironmentSnapshot.self, from: Data(text.utf8)), shown)
    }

    func testABenchedDormantTopicAndABenchedEmptyTopic() {
        var dormant = topic("d", order: 1)
        dormant.sessions = [.object(["id": .string("saved"), "directory": .string("/work")])]
        let shown = snapshot([topic("a", order: 0), dormant, topic("e", order: 2)], windows: [window("$1", topic: "a")], inPlay: 1)
        XCTAssertEqual(sections(shown)?.bench, ["topic:d", "topic:e"])
        XCTAssertEqual(topicCard("a", in: shown)?.topic.state, .live)
        XCTAssertEqual(topicCard("d", in: shown)?.topic.state, .dormant)
        XCTAssertEqual(topicCard("d", in: shown)?.sessions, [])
        XCTAssertEqual(topicCard("e", in: shown)?.topic.state, .empty)
    }

    func testATopicListsItsSessionsInTheOrderTheUserGave() {
        var record = topic("a", order: 0)
        let windows = [window("$8", topic: "a", created: 1), window("$9", topic: "a", created: 2)]
        XCTAssertEqual(topicCard("a", in: snapshot([record], windows: windows))?.sessions, ["$8", "$9"], "oldest first by default")
        record.hasManualSessionOrder = true
        record.sessions = [.object(["id": .string("$9")]), .object(["id": .string("$8")])]
        XCTAssertEqual(topicCard("a", in: snapshot([record], windows: windows))?.sessions, ["$9", "$8"])
    }

    func testTwoUntitledTopicsGetTheirNumbers() {
        var slugged = TopicRecord(id: "u1", slug: "untitled-2")
        slugged.order = 0
        var blank = TopicRecord(id: "u2", title: "  ")
        blank.order = 1
        let shown = snapshot([slugged, blank], windows: [])
        XCTAssertEqual(topicCard("u1", in: shown)?.topic.label, "Untitled 2", "the number of its slug")
        XCTAssertEqual(topicCard("u2", in: shown)?.topic.label, "Untitled 1", "the lowest free number")
    }

    func testTheMarkIsBlockedOrFailedThenUnreadThenTheAgentMark() {
        // The Topic is Unread or not; its Session runs these Agents, as (Status, Agent Unread).
        let cases: [(unread: Bool, agents: [(AgentStatus, Bool)], card: CardMark?, session: AgentMark?)] = [
            (true, [(.blocked, false), (.working, false)], .agent(.blocked), .blocked),
            (true, [(.failed, true)], .agent(.failed), .failed),
            (true, [(.done, true), (.working, false)], .unread, .done),
            (false, [(.done, true), (.working, false)], .agent(.done), .done),
            (true, [(.working, false)], .unread, .working),
            (false, [(.working, false)], .agent(.working), .working),
            (false, [(.done, false)], nil, nil),
            (false, [], nil, nil),
        ]
        for (unread, statuses, card, session) in cases {
            var record = topic("a", order: 0)
            record.isUnread = unread
            let agents = ["$1", "$2"].flatMap { id in statuses.map { AgentPane(session: id, status: $0.0, unread: $0.1) } }
            let shown = snapshot([record], boardSessions: [boardSession("$2", order: 1)], windows: [window("$1", topic: "a"), window("$2", guest: true)],
                                 agents: agents)
            let context = "unread=\(unread) \(statuses)"
            XCTAssertEqual(topicCard("a", in: shown)?.mark, card, context)
            XCTAssertEqual(shown.sessions.first { $0.id == "$1" }?.mark, session.map(CardMark.agent), "a Session shows its Agent mark: " + context)
            guard case .benchLine(let places, _) = shown.unpinned, case .session(_, let mark)? = places.last else { return XCTFail("no Board Session card") }
            XCTAssertEqual(mark, session.map(CardMark.agent), "a Board Session's card has no Unread of its own: " + context)
        }
    }

    func testATopicCardShowsTheStrongestMarkOfItsSessions() {
        let shown = snapshot([topic("a", order: 0)], windows: [window("$1", topic: "a", created: 1), window("$2", topic: "a", created: 2)],
                             agents: [AgentPane(session: "$1", status: .working), AgentPane(session: "$2", status: .blocked)])
        XCTAssertEqual(topicCard("a", in: shown)?.mark, .agent(.blocked))
        XCTAssertEqual(shown.sessions.map(\.mark), [.agent(.working), .agent(.blocked)])
    }

    func testATagThatTheConfigNoLongerDefinesStaysOnTheTopicButNotAtTheTop() throws {
        let backend = try XCTUnwrap(Tag(name: "backend")), ui = try XCTUnwrap(Tag(name: "ui")), old = try XCTUnwrap(Tag(name: "old"))
        let tags = ConfigTags([TagDefinition(tag: backend, color: .single(.system(.orange))),
                               TagDefinition(tag: ui, color: .pair(light: .rgb(red: 0x11, green: 0x22, blue: 0x33), dark: .system(.blue)))])
        var record = topic("a", order: 0)
        record.tags = [old, backend]
        let shown = snapshot([record], windows: [], tags: tags)
        XCTAssertEqual(topicCard("a", in: shown)?.topic.tags, [backend, old], "Config order, then the Tags it no longer defines")
        XCTAssertEqual(shown.tags.map(\.name), ["backend", "ui"])
        XCTAssertEqual(shown.tags.map(\.color), [.init(light: "orange", dark: "orange"), .init(light: "#112233", dark: "blue")],
                       "always a light and dark pair")
    }

    func testSessionsAreEachLiveSessionOnceInTmuxOrder() {
        let windows = [window("$2", name: "game/fix", topic: "a", activity: 20), window("$2", name: "game/fix", topic: "a", activity: 20),
                       window("$1", name: "notes", activity: 10), window("$3", name: "gone", topic: "settled", activity: 30)]
        var settled = topic("settled", order: 1)
        settled.settledAt = "2026-10-01T10:00:00Z"
        let shown = snapshot([topic("a", order: 0), settled], windows: windows)
        XCTAssertEqual(shown.sessions.map(\.id), ["$2", "$1", "$3"])
        XCTAssertEqual(shown.sessions.map(\.name), ["game/fix", "notes", "gone"])
        XCTAssertEqual(shown.sessions.map(\.activity), [20, 10, 30])
        XCTAssertEqual(shown.sessions.map(\.topic), ["a", nil, nil], "a Settled Topic is not open, so its Session is in no Topic")
        XCTAssertEqual(shown.noTopic, ["$1", "$3"])
    }

    func testTheBenchLineFormHasTheCardsAboveAndBelowAndNoOpenPlace() throws {
        let shown = snapshot([topic("a", order: 0), topic("b", order: 1), topic("c", order: 3)], benchLine: 2, boardSessions: [],
                             windows: [])
        guard case .benchLine(let above, let below) = shown.unpinned else { return XCTFail("\(shown.unpinned)") }
        XCTAssertEqual(names(above), ["topic:a", "topic:b"])
        XCTAssertEqual(names(below), ["topic:c"])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let text = String(decoding: try encoder.encode(shown), as: UTF8.self)
        XCTAssertTrue(text.contains(#""unpinned":{"above":["#) && text.contains(#""kind":"bench_line"}"#), text)
        XCTAssertFalse(text.contains("open_place"), text)
        XCTAssertEqual(try JSONDecoder().decode(EnvironmentSnapshot.self, from: Data(text.utf8)), shown)
    }

    func testAReaderWithoutBenchLineGetsInPlayWithTheCardsAboveAsPlacesNoGuestsAndTheCardsBelowAsBench() throws {
        let dormant = boardSession("$3", order: 1)
        let shown = snapshot([topic("a", order: 0), topic("c", order: 3)], benchLine: 2, boardSessions: [dormant], windows: [window("$1", topic: "a")])
        let older = try olderRead(shown)
        XCTAssertEqual(older.limit, 2, "the number of cards above the line")
        XCTAssertEqual(older.places, [.topic("a"), .dormant("board$3")], "a Dormant Board Session stays a dormant_session card for a reader of board")
        XCTAssertEqual(older.guests, [])
        XCTAssertEqual(older.bench, [.topic("c")])

        let plain = try olderRead(shown, withoutBoard: true)
        XCTAssertEqual(plain.places, [.topic("a"), .openPlace("board$3")], "a reader that did not declare board keeps each place")
        XCTAssertEqual(plain.guests, [])
    }

    func testEnvironmentShowJSONKeepsInPlayAndAddsTheBenchLineBoardUnderItsOwnKey() throws {
        let shown = snapshot([topic("a", order: 0), topic("c", order: 3)], benchLine: 2, windows: [])
        let output = LegacyShown(forEnvironmentShow: shown, sidebar: EnvironmentShown.Sidebar(), capabilities: ["bench-line"])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let text = String(decoding: try encoder.encode(output), as: UTF8.self)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let unpinned = try XCTUnwrap(object["unpinned"] as? [String: Any])
        XCTAssertEqual(unpinned["kind"] as? String, "in_play")
        XCTAssertEqual(unpinned["limit"] as? Int, 1)
        XCTAssertEqual((unpinned["guests"] as? [Any])?.count, 0)
        let board = try XCTUnwrap(object["bench_line_board"] as? [String: Any])
        XCTAssertEqual(board["kind"] as? String, "bench_line")
        XCTAssertEqual((board["above"] as? [Any])?.count, 1)
        XCTAssertEqual((board["below"] as? [Any])?.count, 1)
        XCTAssertEqual(try JSONDecoder().decode(OlderShownRead.self, from: Data(text.utf8)).limit, 1, "a reader of the old form reads it")
        // A client's snapshot item has the Bench line form in `unpinned` and no second key.
        let item = String(decoding: try encoder.encode(EnvironmentShown(snapshot: shown, sidebar: EnvironmentShown.Sidebar())), as: UTF8.self)
        XCTAssertFalse(item.contains("bench_line_board"), item)
        XCTAssertTrue(item.contains(#""kind":"bench_line""#), item)
    }

    func testTheJSONHasEveryKeyWithNullForAMissingValue() throws {
        let shown = snapshot([topic("a", order: 0)], boardSessions: [boardSession("$2", order: 2)],
                             windows: [window("$1", topic: "a"), window("$2", guest: true)], agents: [AgentPane(session: "$1", status: .blocked)],
                             inPlay: 2)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let text = String(decoding: try encoder.encode(shown), as: UTF8.self)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["tags", "sessions", "pinned", "unpinned", "no_topic"])
        XCTAssertTrue(text.contains(#""topic":{"id":"a","label":"A","note":null,"state":"live","tags":[]}"#), text)
        XCTAssertTrue(text.contains(#"{"kind":"session","mark":null,"sessions":["$2"]}"#), text)
        XCTAssertTrue(text.contains(#""unpinned":{"above":"#) && text.contains(#""kind":"bench_line""#), text)
        XCTAssertTrue(text.contains(#""topic":null"#), "a Session in no Topic: \(text)")
        XCTAssertTrue(text.contains(#"{"kind":"topic","mark":"blocked","sessions":["$1"]"#), "a mark is its name: \(text)")
        XCTAssertEqual(try JSONDecoder().decode(EnvironmentSnapshot.self, from: Data(text.utf8)), shown)
        XCTAssertEqual(try JSONDecoder().decode(EnvironmentResponse.self, from: try encoder.encode(EnvironmentResponse.snapshot(shown))),
                       .snapshot(shown))
    }
}

private extension EnvironmentSnapshot {
    func placesHave(_ card: Card) -> Bool {
        guard case .benchLine(let above, _) = unpinned else { return false }
        return above.contains(card)
    }
}
