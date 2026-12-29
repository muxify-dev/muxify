import XCTest
@testable import MuxifyCore

/// Go to… lists every shown machine's Topics and Sessions, and one row for each folder name (ADR 0151).
final class GoToMachinesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1000)

    private func machine(_ name: String, records: [TopicRecord] = [], sessions: [(name: String, topic: String?)] = [], folders: [String] = [],
                         visits: [VisitKey: TimeInterval] = [:], canStart: Bool = true) -> GoToMachines.Part {
        let windows = sessions.enumerated().map { index, session in
            TmuxWindow.fixture(id: "@\(index)", sessionID: "$\(index)", sessionName: session.name, path: "/work/" + session.name, sessionActivity: 0,
                               topicID: session.topic, sessionPath: "/work/" + session.name)
        }
        let marks = AgentMarks([], notifications: Config.Notifications())
        let board = Board(records: records, benchLine: nil, windows: windows, marks: marks, topics: Config.Topics())
        let input = GoToInput(board: board, records: records, windows: windows,
                              sessionPaths: folders.map { SessionPath(path: $0, name: ($0 as NSString).lastPathComponent) }, sessionMarks: [:],
                              visits: visits.mapValues(Date.init(timeIntervalSince1970:)), current: nil, home: "/home", now: now)
        return GoToMachines.Part(machine: name, shownName: name == "Local" ? nil : name, canStart: canStart, input: input)
    }

    private func settled(_ id: String, at: String) -> TopicRecord {
        var record = TopicRecord(id: id, title: id)
        record.settledAt = at
        return record
    }

    /// Each row as `title @ machine`.
    private func rows(_ parts: [GoToMachines.Part], target: String = "Local", active: String = "Local", query: String = "") -> [String] {
        list(parts, target: target, active: active, query: query).rows.map { "\($0.title.text) @ \($0.pick.payload?.machine ?? "-")" }
    }

    private func list(_ parts: [GoToMachines.Part], target: String = "Local", active: String = "Local", query: String = "") -> PickList<MachineTarget> {
        GoToMachines(parts: parts, target: target, active: active)
            .list([.topics, .sessions], query: query, rules: .standard, order: .grouped, payload: { $0 })
    }

    func testTopicsAndSessionsOfEveryMachineShowInOneSectionByVisit() {
        let parts = [
            machine("Local", records: [TopicRecord(id: "a", title: "Alpha")], sessions: [("one", "a")], visits: [.topic(.topic("a")): 100]),
            machine("M5", records: [TopicRecord(id: "b", title: "Beta")], sessions: [("two", "b")], visits: [.topic(.topic("b")): 200]),
        ]
        let list = list(parts)
        XCTAssertEqual(list.sections.map(\.id), ["topics", "sessions"])
        XCTAssertEqual(list.sections[0].rows.map(\.title.text), ["Beta", "Alpha"])
        XCTAssertEqual(list.sections[1].rows.map(\.title.text), ["one", "two"])
        XCTAssertEqual(list.sections[0].rows.map(\.id), ["topic-b-on-M5", "topic-a"], "two machines can have the same id")
    }

    func testARowNamesItsHostAndTheNameIsSearchable() {
        let parts = [machine("Local", sessions: [("game", nil)]), machine("M5", sessions: [("game", nil)])]
        let sessions = list(parts).sections[0].rows
        XCTAssertEqual(sessions.map(\.machine), [nil, .plain("M5")])
        XCTAssertFalse(sessions.contains { $0.detail.text.contains("M5") }, "the details repeat the name")
        let found = list(parts, query: "game m5").rows
        XCTAssertEqual(found.map(\.machine), [Highlighted(text: "M5", marks: [0, 1])])
        XCTAssertEqual(found.map(\.title.marks), [[0, 1, 2, 3]])
    }

    func testOneMachineShowsNoName() {
        let row = list([machine("M5", sessions: [("game", nil)])], target: "M5", active: "M5").rows[0]
        XCTAssertNil(row.machine)
        XCTAssertFalse(row.detail.text.contains("M5"), row.detail.text)
        XCTAssertEqual(row.id, "session:$0")
    }

    func testAFolderNameShowsOnceOnTheTargetElseOnTheFirstMachineThatCanStartASession() {
        func parts(m5: Bool) -> [GoToMachines.Part] {
            [machine("Local", folders: ["/l/game"]), machine("M5", folders: ["/m/game", "/m/site"], canStart: m5),
             machine("Hetzner", folders: ["/h/site", "/h/logs"])]
        }
        let cases: [(target: String, m5: Bool, expected: Set<String>, String)] = [
            ("Local", true, ["game @ Local", "site @ M5", "logs @ Hetzner"], "the first machine of the menu has a folder that Local lacks"),
            ("M5", true, ["game @ M5", "site @ M5", "logs @ Hetzner"], "the Target wins"),
            ("Hetzner", true, ["game @ Local", "site @ Hetzner", "logs @ Hetzner"], "the Target wins over the menu order"),
            ("Local", false, ["game @ Local", "site @ Hetzner", "logs @ Hetzner"], "a machine that is not live is skipped"),
            ("M5", false, ["game @ M5", "site @ M5", "logs @ Hetzner"], "no other machine takes the place of the Target"),
        ]
        for (target, m5, expected, reason) in cases { XCTAssertEqual(Set(rows(parts(m5: m5), target: target)), expected, reason) }
    }

    func testARunningSessionHidesOnlyTheFolderOfItsOwnMachine() {
        let local = machine("Local", sessions: [("game", nil)], folders: ["/l/game"])
        let m5 = machine("M5", folders: ["/m/game"])
        XCTAssertEqual(rows([local, m5]), ["game @ Local", "game @ M5"], "Local runs it, so the folder row is of M5")
        XCTAssertEqual(rows([local, m5], target: "M5"), ["game @ Local", "game @ M5"], "M5 has none yet")
        let asleep = machine("M5", folders: ["/m/game"], canStart: false)
        XCTAssertEqual(rows([local, asleep]), ["game @ Local"], "M5 can start none")
        let both = machine("M5", sessions: [("game", nil)], folders: ["/m/game"])
        XCTAssertEqual(rows([local, both]), ["game @ Local", "game @ M5"], "each machine runs it")
        XCTAssertEqual(list([local, both]).rows.map(\.kind), [.session, .session])
        let third = machine("Hetzner", folders: ["/h/game"])
        XCTAssertEqual(rows([local, m5, third]), ["game @ Local", "game @ M5"], "one folder row for each name")
    }

    func testAFolderIsFreeOnEachMachineThatListsNoSessionForIt() {
        let parts = [machine("Local", sessions: [("game", nil)], folders: ["/l/game"]), machine("M5", folders: ["/m/game", "/m/site"])]
        let goTo = GoToMachines(parts: parts, target: "Local", active: "Local")
        XCTAssertEqual(goTo.machines(withFolder: "game", rules: .standard), ["M5"])
        XCTAssertEqual(goTo.machines(withFolder: "none", rules: .standard), [])

        let noSessions = PickRules(show: RowKind.all.subtracting([.session]))
        XCTAssertEqual(goTo.machines(withFolder: "game", rules: noSessions), ["Local", "M5"], "the list does not show the Session")
        let list = goTo.list([.sessions], query: "game", rules: noSessions, order: .grouped, payload: { $0 })
        XCTAssertEqual(list.rows.map(\.pick.payload?.machine), ["Local"], "so the Target keeps the row")
    }

    func testTheLastSettledTopicOfAnyMachineIsFirst() {
        let parts = [
            machine("Local", records: [settled("old", at: "2026-01-01T00:00:00Z"), settled("new", at: "2026-01-03T00:00:00Z")]),
            machine("M5", records: [settled("middle", at: "2026-01-02T00:00:00Z")]),
        ]
        XCTAssertEqual(rows(parts), ["new @ Local", "middle @ M5", "old @ Local"])
    }
}
