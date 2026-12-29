import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// The service against a throwaway tmux server and state folder in the test's own run directory. The tests of one class
/// run in order, in one process, so the tests are in one class for each area, and xcodebuild runs the classes side by side.
class TopicServiceTestCase: DescriptorCheckedTestCase {
    fileprivate var root: URL!
    fileprivate var paths: MuxifyPaths!
    fileprivate var server: TmuxServer!
    fileprivate var sessionPath: SessionPath!
    fileprivate var tools: SessionPath!

    override func setUpWithError() throws {
        _ = try requireTmux()
        // A short path: a socket path must fit in 104 bytes.
        root = URL(fileURLWithPath: "/tmp/mxt-" + UUID().uuidString.prefix(8), isDirectory: true)
        let work = root.appendingPathComponent("work/game", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        paths = MuxifyPaths(environment: ["XDG_STATE_HOME": root.appendingPathComponent("state").path], home: "/nonexistent")
        server = TmuxServer(socketPath: root.appendingPathComponent("tmux").path, configPath: "/dev/null")
        try server.run(["new-session", "-d", "-s", "main", "-c", root.path])
        try assertThrowawayServer()
        sessionPath = SessionPath(path: work.path, name: "game")
        let toolsWork = root.appendingPathComponent("work/tools", isDirectory: true)
        try FileManager.default.createDirectory(at: toolsWork, withIntermediateDirectories: true)
        tools = SessionPath(path: toolsWork.path, name: "tools")
    }

    override func tearDownWithError() throws {
        if let server, let socket = try? server.run(["display-message", "-p", "#{socket_path}"]),
           socket.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(root.path + "/") {
            _ = try? server.run(["kill-server"])
        }
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    fileprivate func service() -> EnvironmentService {
        EnvironmentService(paths: paths, server: server, sessionPaths: [sessionPath, tools], topics: Config.Topics())
    }

    fileprivate func records() throws -> [TopicRecord] { try TopicStore(paths: paths).read().records }

    fileprivate func change(_ response: EnvironmentResponse, file: StaticString = #filePath, line: UInt = #line) throws -> TopicChange {
        guard case .changed(let change) = response else { XCTFail("\(response)", file: file, line: line); throw CancellationError() }
        return change
    }

    fileprivate func failure(_ response: EnvironmentResponse, file: StaticString = #filePath, line: UInt = #line) throws -> TopicFailure {
        guard case .failed(let failure) = response else { XCTFail("\(response)", file: file, line: line); throw CancellationError() }
        return failure
    }

    /// A Topic with one Session at `path`, as the palette's New Topic makes it: an Empty Topic, then Add a Session.
    fileprivate func topicWithSession(_ title: String, at path: String, using service: EnvironmentService) throws -> String {
        let id = try XCTUnwrap(change(service.handle(EnvironmentRequest(.create(title: title)))).topicID)
        _ = try change(service.handle(EnvironmentRequest(.addSession(sessionPath: path, workingCopy: .directory), target: .topic(.id(id)))))
        return id
    }

    /// A new Topic, which goes directly above the Bench line, so a list of them keeps the order that they were made in.
    @discardableResult
    fileprivate func regularTopic(_ title: String, using service: EnvironmentService) throws -> String {
        try XCTUnwrap(change(service.handle(EnvironmentRequest(.create(title: title)))).topicID)
    }

    fileprivate func assertThrowawayServer() throws {
        let socket = try server.run(["display-message", "-p", "#{socket_path}"]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard socket.hasPrefix(root.path + "/") else { throw CancellationError() }
    }

    /// The Board as the app orders it: Topic titles and `session:` with the Session name for a Board Session. With
    /// `line`, `|` is the Bench line.
    fileprivate func topicList(line: Bool = false) throws -> [String] {
        let windows = try server.snapshot().windows
        let contents = try TopicStore(paths: paths).read()
        let cut = TopicCards.order(records: contents.records, boardSessions: contents.boardSessions, benchLine: contents.benchLine?.place)
        func names(_ cards: [BoardCard]) -> [String] {
            cards.map { entry in
                switch entry {
                case .topic(let record): return record.title ?? record.id
                case .session(let boardSession):
                    return "session:" + (windows.first { $0.savedSessionID == boardSession.id }?.sessionName ?? boardSession.name)
                }
            }
        }
        return names(cut.pinned + cut.above) + (line ? ["|"] : []) + names(cut.below)
    }

    fileprivate func boardSessions() throws -> [BoardSession] { try TopicStore(paths: paths).read().boardSessions }

    /// The Session `name`'s tmux id.
    fileprivate func sessionID(_ name: String) throws -> SessionID {
        try XCTUnwrap(SessionID(rawValue: try server.snapshot().windows.first { $0.sessionName == name }!.sessionID))
    }

    /// A Topic with a Session in game and one in tools.
    fileprivate func twoSessionPathTopic(_ title: String) throws -> String {
        let id = try topicWithSession(title, at: sessionPath.folder.path, using: service())
        _ = try change(service().handle(EnvironmentRequest(.addSession(sessionPath: tools.folder.path, workingCopy: .directory), target: .topic(.id(id)))))
        return id
    }

    fileprivate func sessions(of topic: String) throws -> [String] {
        Set(try server.snapshot().windows.filter { $0.topicID == topic }.map(\.sessionName)).sorted()
    }

    /// A Topic whose Session the user took out remembers no Session: it is Empty, and Reopen does not make it again.
    fileprivate func assertEmpty(_ id: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let record = try XCTUnwrap(records().first { $0.id == id }, file: file, line: line)
        XCTAssertEqual(record.sessions, [], file: file, line: line)
        XCTAssertNil(record.settledAt, file: file, line: line)
        XCTAssertFalse(try server.snapshot().windows.contains { $0.topicID == id }, file: file, line: line)
    }
}

/// New Topic, Sessions added to it, Tags, Notes, Unread, the list, failures, Settle, Forget and Reopen.
final class TopicServiceTests: TopicServiceTestCase {
    /// Each Window's place and Panes, without its name, which tmux changes by itself once its shell starts.
    private func layout() throws -> [String] {
        try server.snapshot().windows.map { "\($0.id) \($0.sessionID) \($0.sessionName) \($0.topicID ?? "-") \($0.activePaneID) \($0.paneCount)" }
    }

    func testConfirmationRejectsChangedSessionsBeforeAnyEdits() throws {
        for dormant in [false, true] {
            let id = dormant ? try XCTUnwrap(change(service().handle(EnvironmentRequest(.create(title: "Dormant")))).topicID)
                             : try topicWithSession("Live", at: sessionPath.folder.path, using: service())
            var reviewed = try service().settleChoices(for: .topic(.id(id))).get()
            for index in reviewed.indices { reviewed[index].disposition = .keep }
            _ = try change(service().handle(EnvironmentRequest(.addSession(sessionPath: tools.folder.path, workingCopy: .directory), target: .topic(.id(id)))))
            let before = try records()
            let windows = try layout()
            for command in [EnvironmentCommand.settle(choices: reviewed), .forget(choices: reviewed, worktrees: [])] {
                try assertThrowawayServer()
                let failed = try failure(service().handle(EnvironmentRequest(command, target: .topic(.id(id)), expectedSessionIDs: reviewed.map(\.id))))
                XCTAssertEqual(failed.kind, .topicMembershipChanged)
                XCTAssertEqual(failed.phase, .nothingChanged)
                XCTAssertEqual(try records(), before)
                XCTAssertEqual(try layout(), windows)
            }
        }
    }

    func testConfirmationRejectsNewWindowsAndPanesInReviewedSessions() throws {
        for addWindow in [false, true] {
            let id = try topicWithSession("Changed impact", at: sessionPath.folder.path, using: service())
            let choices = try service().settleChoices(for: .topic(.id(id))).get()
            let session = try XCTUnwrap(choices.first)
            let window = try XCTUnwrap(try server.snapshot().windows.first { $0.sessionID == session.id })
            if addWindow {
                _ = try server.run(["new-window", "-d", "-t", session.id + ":"])
            } else {
                _ = try server.run(["split-window", "-d", "-t", window.id])
            }
            let before = try records()
            let windows = try layout()
            for command in [EnvironmentCommand.settle(choices: choices), .forget(choices: choices, worktrees: [])] {
                try assertThrowawayServer()
                let failed = try failure(service().handle(EnvironmentRequest(command, target: .topic(.id(id)), expectedSessionIDs: choices.map(\.id))))
                XCTAssertEqual(failed.kind, .topicMembershipChanged)
                XCTAssertEqual(failed.phase, .nothingChanged)
                XCTAssertEqual(try records(), before)
                XCTAssertEqual(try layout(), windows)
            }
            var refreshed = try service().settleChoices(for: .topic(.id(id))).get()
            for index in refreshed.indices { refreshed[index].disposition = .kill }
            _ = try change(service().handle(EnvironmentRequest(.settle(choices: refreshed),
                                                        target: .topic(.id(id)), expectedSessionIDs: refreshed.map(\.id))))
            XCTAssertFalse(try server.snapshot().windows.contains { $0.sessionID == session.id })
        }
    }

    func testConfirmationAcceptsTheSameSessionSet() throws {
        for forget in [false, true] {
            let id = try topicWithSession(forget ? "Forget reviewed" : "Settle reviewed", at: sessionPath.folder.path, using: service())
            _ = try change(service().handle(EnvironmentRequest(.addSession(sessionPath: tools.folder.path, workingCopy: .directory), target: .topic(.id(id)))))
            var choices = try service().settleChoices(for: .topic(.id(id))).get()
            for index in choices.indices { choices[index].disposition = .keep }
            let command: EnvironmentCommand = forget ? .forget(choices: choices, worktrees: []) : .settle(choices: choices)
            try assertThrowawayServer()
            _ = try change(service().handle(EnvironmentRequest(command, target: .topic(.id(id)), expectedSessionIDs: choices.reversed().map(\.id))))
            let windows = try server.snapshot().windows
            for choice in choices {
                let kept = try XCTUnwrap(windows.first { $0.sessionID == choice.id })
                XCTAssertNil(kept.topicID)
            }
            if forget { XCTAssertFalse(try records().contains { $0.id == id }) }
            else { XCTAssertNotNil(try records().first { $0.id == id }?.settledAt) }
        }
    }

    func testForgetKillsOrKeepsLiveSessionsAndCannotReopenTheTopic() throws {
        let id = try topicWithSession("Forget", at: sessionPath.folder.path, using: service())
        _ = try change(service().handle(EnvironmentRequest(.addSession(sessionPath: tools.folder.path, workingCopy: .directory), target: .topic(.id(id)))))
        var choices = try service().forgetChoices(for: .topic(.id(id))).get().sessions
        XCTAssertEqual(choices.map(\.disposition), [.kill, .kill], "Forget presets each live Session to Kill")
        choices[1].disposition = .keep
        try assertThrowawayServer()
        let forgotten = try change(service().handle(EnvironmentRequest(.forget(choices: choices, worktrees: []), target: .topic(.id(id)))))
        XCTAssertEqual(forgotten.topicID, id)
        XCTAssertFalse(forgotten.created)
        XCTAssertFalse(try records().contains { $0.id == id })
        XCTAssertFalse(try server.snapshot().windows.contains { $0.sessionID == choices[0].id })
        let kept = try XCTUnwrap(try server.snapshot().windows.first { $0.sessionID == choices[1].id })
        XCTAssertNil(kept.topicID)
        XCTAssertEqual(try failure(service().handle(EnvironmentRequest(.reopen, target: .topic(.id(id))))).kind, .topicUnavailable)
    }

    func testForgetWithNoChoicesKeepsEveryLiveSession() throws {
        let id = try topicWithSession("Forget by URL", at: sessionPath.folder.path, using: service())
        let session = try XCTUnwrap(try server.snapshot().windows.first { $0.topicID == id }?.sessionID)
        try assertThrowawayServer()
        _ = try change(service().handle(EnvironmentRequest(.forget(choices: [], worktrees: []), target: .topic(.id(id)))))
        let kept = try XCTUnwrap(try server.snapshot().windows.first { $0.sessionID == session }, "a request without choices stops nothing")
        XCTAssertNil(kept.topicID)
    }

    func testForgetRemovesDormantAndSettledRecords() throws {
        for state in ["dormant", "settled"] {
            var record = TopicRecord(id: state, title: state)
            if state == "settled" { record.settledAt = "2026-10-11T00:00:00Z" }
            try TopicStore(paths: paths).write { try $0.create(record) }
            try assertThrowawayServer()
            _ = try change(service().handle(EnvironmentRequest(.forget(choices: [], worktrees: []), target: .topic(.id(state)))))
            XCTAssertNil(try paths.storedTopicRecord(state))
        }
    }

    func testCreateFromAPaneMakesAnEmptyTopicAndLeavesThePane() throws {
        let pane = try XCTUnwrap(PaneID(rawValue: try server.run(["display-message", "-p", "-t", "=main:", "#{pane_id}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        let windows = try layout()
        let created = try change(service().handle(EnvironmentRequest(.create(title: "Fix reward"), target: .pane(pane), caller: .pane(pane))))
        let record = try XCTUnwrap(records().first)
        XCTAssertEqual(created.topicID, record.id)
        XCTAssertTrue(created.created)
        XCTAssertEqual(record.title, "Fix reward")
        XCTAssertEqual(record.sessions, [])
        XCTAssertEqual(created.shown, .emptyTopic(.topic(record.id)))
        XCTAssertEqual(try layout(), windows, "an Empty Topic starts and moves nothing in tmux")
    }

    func testCreateWithNoSessionPathAndNoTargetMakesATopicWithNoSession() throws {
        let sessions = try server.snapshot().windows.count
        let created = try change(service().handle(EnvironmentRequest(.create(title: "  Plan the week "))))
        let record = try XCTUnwrap(records().first)
        XCTAssertEqual(record.title, "Plan the week")
        XCTAssertEqual(created.shown, .emptyTopic(.topic(record.id)))
        XCTAssertEqual(try server.snapshot().windows.count, sessions)
    }

    /// The state that a run leaves when it ends after its record write: the Topic and a `started` row.
    func testCreateWithARequestGivesTheTopicTheRequestIDAndASecondRunFindsThatTopic() throws {
        let id = try XCTUnwrap(RequestID("3f2b8c1e-7a4d-4e9b-9c0a-5d6e7f8a9b0c"))
        let pending = PendingRequest(id: id, verb: "topic new", words: ["Fix login"], callerPane: nil, workingDirectory: "/")
        let requested = EnvironmentService(paths: paths, server: server, request: pending)
        let first = try change(requested.handle(EnvironmentRequest(.create(title: "Fix login"))))
        XCTAssertEqual(first.topicID, id.rawValue)
        XCTAssertEqual(try RequestLedger(paths: paths).lookup(pending), .resume, "the record write starts the Request")

        let second = try change(EnvironmentService(paths: paths, server: server, request: pending).handle(EnvironmentRequest(.create(title: "Fix login"))))
        XCTAssertEqual(second, first, "the second run gives the answer of the first")
        XCTAssertEqual(try records().map(\.slug), ["fix-login"], "no second Topic and no fix-login-2")

        _ = try change(service().handle(EnvironmentRequest(.create(title: "Fix login"))))
        XCTAssertEqual(try records().compactMap(\.slug).sorted(), ["fix-login", "fix-login-2"], "without a Request, each run makes a Topic")
    }

    func testAddSessionWithAChosenNameFindsTheSessionAndAddsNoSecondOne() throws {
        let id = try XCTUnwrap(change(service().handle(EnvironmentRequest(.create(title: "Ship")))).topicID)
        let add = EnvironmentRequest(.addSession(sessionPath: sessionPath.folder.path, workingCopy: .directory, chosenName: "api"), target: .topic(.id(id)))
        let first = try change(service().handle(add))
        XCTAssertEqual(first.sessionName, "api/ship")
        let entry = try XCTUnwrap(records().first?.sessions.first)

        let again = try change(service().handle(add))
        XCTAssertEqual(again.session, first.session, "the Session is found")
        XCTAssertEqual(again.sessionName, "api/ship")
        XCTAssertEqual(try records().first?.sessions, [entry], "the record gains no second entry")
        XCTAssertEqual(try server.snapshot().windows.filter { $0.topicID == id }.count, 1)

        // A run that ended after its record write and before tmux made the Session.
        try server.run(["kill-session", "-t", "=api/ship"])
        let remade = try change(service().handle(add))
        XCTAssertEqual(remade.sessionName, "api/ship")
        XCTAssertEqual(try records().first?.sessions, [entry])
        let window = try XCTUnwrap(server.snapshot().windows.first { $0.sessionName == "api/ship" })
        XCTAssertEqual(window.topicID, id)
        XCTAssertEqual(window.sessionRecordID, entry["id"]?.string, "the Session that tmux makes is the one that the record has")
    }

    func testAddSessionRefusesAChosenNameThatASessionOutsideTheTopicHas() throws {
        let id = try XCTUnwrap(change(service().handle(EnvironmentRequest(.create(title: "Ship")))).topicID)
        try server.run(["new-session", "-d", "-s", "api/ship", "-c", root.path])
        let refused = try failure(service().handle(EnvironmentRequest(
            .addSession(sessionPath: sessionPath.folder.path, workingCopy: .directory, chosenName: "api"), target: .topic(.id(id)))))
        XCTAssertEqual(refused.kind, .duplicateSession)
        XCTAssertEqual(refused.phase, .nothingChanged)
        XCTAssertEqual(try records().first?.sessions, [])
    }

    func testARenameDuringASettleOfTheSameTopicKeepsBothWrites() throws {
        let id = try topicWithSession("Ship", at: sessionPath.folder.path, using: service())
        let choices = try service().settleChoices(for: .topic(.id(id))).get()
        let renamer = service()
        let renamed = Responses()
        // The Settle has read the records; the rename commits before the Settle plans from that read and writes.
        let settler = EnvironmentService(paths: paths, server: Interleaving(server: server) {
            renamed.append(renamer.handle(EnvironmentRequest(.rename(title: "Renamed"), target: .topic(.id(id)))))
        }, sessionPaths: [sessionPath, tools])
        _ = try change(settler.handle(EnvironmentRequest(.settle(choices: choices), target: .topic(.id(id)))))
        XCTAssertEqual(renamed.all.count, 1, "the rename ran inside the Settle")
        for response in renamed.all { _ = try change(response) }
        let record = try XCTUnwrap(records().first { $0.id == id })
        XCTAssertNotNil(record.settledAt, "the Settle's write landed")
        XCTAssertEqual(record.title, "Renamed", "the rename's write landed")
    }

    func testATopicNoteChangesOnlyTheNoteOfTheTargetsOpenTopicAndASettledTopicRefusesIt() throws {
        let id = try XCTUnwrap(change(service().handle(EnvironmentRequest(.create(title: "Fix")))).topicID)
        func current() throws -> TopicRecord { try XCTUnwrap(records().first { $0.id == id }) }
        let before = try current()
        XCTAssertEqual(try change(service().handle(EnvironmentRequest(.note("  Waiting on Ana's review\n"), target: .topic(.named("Fix"))))).topicID, id)
        var expected = before
        expected.note = "Waiting on Ana's review"
        XCTAssertEqual(try current(), expected, "a Note change changes nothing else in the record")

        _ = try change(service().handle(EnvironmentRequest(.settle(choices: []), target: .topic(.id(id)))))
        let settled = try failure(service().handle(EnvironmentRequest(.note("Later"), target: .topic(.id(id)))))
        XCTAssertEqual(settled.kind, .topicUnavailable)
        XCTAssertEqual(settled.phase, .nothingChanged)
        XCTAssertNil(try current().note)
        XCTAssertEqual(try failure(service().handle(EnvironmentRequest(.note("x")))).kind, .noTarget)
    }

    func testForgetSettledCountsTheDaysFromTheTimeTheUserReviewed() throws {
        let calendar = Calendar.autoupdatingCurrent
        let now = Date()
        let asOf = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: now))
        try TopicStore(paths: paths).write { transaction in
            for (id, days) in [("fifteen", 15), ("sixteen", 16)] {
                var record = TopicRecord(id: id, title: id)
                record.settledAt = ISO8601DateFormatter().string(from: try XCTUnwrap(calendar.date(byAdding: .day, value: -days, to: now)))
                try transaction.create(record)
            }
        }
        let response = service().handle(EnvironmentRequest(.forgetSettled(olderThan: 14, asOf: asOf)))
        guard case .topics(let forgotten) = response else { return XCTFail("\(response)") }
        XCTAssertEqual(forgotten.map(\.id), ["sixteen"], "Settled 15 days before asOf: forgotten")
        XCTAssertEqual(try records().map(\.id), ["fifteen"], "Settled 15 days before now but 14 before asOf: kept")
    }

    func testForgetSettledWithAListForgetsOnlyTheListedTopicsThatAreStillSettledSinceThen() throws {
        let long = "2020-01-01T10:00:00Z", again = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-3600))
        try TopicStore(paths: paths).write { transaction in
            for (id, settledAt) in [("listed", long), ("unlisted", long), ("settled-again", again), ("reopened", nil)] {
                var record = TopicRecord(id: id, title: id)
                record.settledAt = settledAt
                try transaction.create(record)
            }
        }
        let listed = ["listed", "settled-again", "reopened", "gone"].map { SettledTopic(id: $0, settledAt: long) }
        let response = service().handle(EnvironmentRequest(.forgetSettled(olderThan: 14, asOf: Date(), topics: listed)))
        guard case .topics(let forgotten) = response else { return XCTFail("\(response)") }
        XCTAssertEqual(forgotten.map(\.id), ["listed"])
        XCTAssertEqual(Set(try records().map(\.id)), ["unlisted", "settled-again", "reopened"])
    }

    func testAPathThroughASymlinkFindsTheSessionPathThatTheConfigNames() throws {
        // The Config names the SessionPaths through dev, a symlink to work, as ~/Dev can be; the CLI gives the real path.
        let dev = root.appendingPathComponent("dev")
        try FileManager.default.createSymbolicLink(atPath: dev.path, withDestinationPath: "work")
        let game = SessionPath(path: dev.appendingPathComponent("game").path, name: "game")
        let tools = SessionPath(path: dev.appendingPathComponent("tools").path, name: "tools")
        let service = EnvironmentService(paths: paths, server: server, sessionPaths: [game, tools])
        let real = { (sessionPath: SessionPath) in String(cString: realpath(sessionPath.folder.path, nil)) }
        let id = try topicWithSession("Ship", at: real(game), using: service)
        _ = try change(service.handle(EnvironmentRequest(.addSession(sessionPath: real(tools), workingCopy: .directory), target: .topic(.id(id)))))
        let record = try XCTUnwrap(records().first { $0.id == id })
        XCTAssertEqual(record.sessions.first?["directory"]?.string, game.folder.path, "the record keeps the path that the Config wrote")
        XCTAssertEqual(record.sessions.map { $0["directory"]?.string }, [game.folder.path, tools.folder.path])
    }

    func testAFailureSaysHowFarTheRequestGot() throws {
        let elsewhere = try XCTUnwrap(change(service().handle(EnvironmentRequest(.create(title: "Elsewhere")))).topicID)
        let unknown = try failure(service().handle(EnvironmentRequest(.addSession(sessionPath: "/nowhere", workingCopy: .directory),
                                                                      target: .topic(.id(elsewhere)))))
        XCTAssertEqual(unknown.kind, .sessionPathUnavailable)
        XCTAssertEqual(unknown.phase, .nothingChanged)
        XCTAssertEqual(try failure(service().handle(EnvironmentRequest(.rename(title: "Y")))).kind, .noTarget)
        _ = try change(service().handle(EnvironmentRequest(.create(title: "Same"))))
        _ = try change(service().handle(EnvironmentRequest(.create(title: "Same"))))
        XCTAssertEqual(try failure(service().handle(EnvironmentRequest(.rename(title: "Z"), target: .topic(.named("Same"))))).kind, .topicAmbiguous)
        XCTAssertEqual(try failure(service().handle(EnvironmentRequest(.reopen, target: .topic(.id("missing"))))).kind, .topicUnavailable)
        XCTAssertTrue(try records().allSatisfy { $0.title == "Same" || $0.id == elsewhere })
    }

    func testAFailureOfTheStateFolderNamesTheFolderAndAPlainReason() throws {
        try FileManager.default.createDirectory(at: paths.state, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: paths.state.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: paths.state.path) }
        let denied = try failure(service().handle(EnvironmentRequest(.create(title: "X"))))
        XCTAssertEqual(denied.kind, .storeFailed)
        XCTAssertEqual(denied.message, "Muxify could not read or write its state in \(paths.stateDatabase.path). SQLite: unable to open database file.")
        XCTAssertEqual(denied.phase.summary, "No changes were made.")

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: paths.state.path)
        let topic = try XCTUnwrap(change(service().handle(EnvironmentRequest(.create(title: "X")))).topicID)
        XCTAssertEqual(try failure(service().handle(EnvironmentRequest(.addSession(sessionPath: "/nowhere", workingCopy: .directory),
                                                                       target: .topic(.id(topic))))).message,
                       "No launch directory is available at /nowhere.")
        try FileManager.default.removeItem(at: paths.state)
        try Data().write(to: paths.state)
        let notAFolder = try failure(service().handle(EnvironmentRequest(.list)))
        let records = "Muxify could not read or write the Topic records in \(paths.state.path). "
        #if canImport(Darwin)
        XCTAssertEqual(notAFolder.message, records
                       + "The file “muxify” couldn’t be saved in the folder “state” because a file with the same name already exists.")
        #else
        // Foundation on Linux words the same refusal more briefly.
        XCTAssertEqual(notAFolder.message, records + "The operation could not be completed. A file with the same name already exists.")
        #endif
    }

    func testListGivesTheOpenTopicsWithTheirLabelsAndPinsAndASecondPinChangesNothing() throws {
        var fix = TopicRecord(id: "a", title: "Fix")
        fix.isPinned = true
        var done = TopicRecord(id: "d", title: "Done")
        done.settledAt = "2026-10-01T10:00:00Z"
        try paths.seedTopicRecords(fix, TopicRecord(id: "b", slug: "fix-login"), TopicRecord(id: "c", title: ""), done)
        let listed = EnvironmentResponse.topics([
            TopicSummary(id: "a", label: "Fix", pinned: true), TopicSummary(id: "b", label: "Untitled 1"), TopicSummary(id: "c", label: "Untitled 2"),
        ])
        XCTAssertEqual(service().handle(EnvironmentRequest(.list)), listed)
        let observer = TopicStore(paths: paths)
        let token = observer.changeToken()
        _ = try change(service().handle(EnvironmentRequest(.pin, target: .topic(.id("a")))))
        XCTAssertEqual(observer.changeToken(), token, "a second Pin of the same Topic changes nothing")
        XCTAssertEqual(service().handle(EnvironmentRequest(.list)), listed)
    }

    func testTheSettlePreviewOffersEachLiveSessionAndChangesNothing() throws {
        let id = try topicWithSession("Ship", at: sessionPath.folder.path, using: service())
        let before = try paths.storedTopicRows()
        let choices = try service().settleChoices(for: .topic(.id(id))).get()
        XCTAssertEqual(choices.map(\.name), ["game/ship"])
        XCTAssertEqual(try paths.storedTopicRows(), before)
    }

    func testSettleKillsOrKeepsEachSessionAsChosen() throws {
        let id = try twoSessionPathTopic("Ship")
        var choices = try service().settleChoices(for: .topic(.id(id))).get()
        XCTAssertEqual(choices.map(\.disposition), [.kill, .kill])
        let toolsIndex = try XCTUnwrap(choices.firstIndex { $0.name == "tools/ship" })
        choices[toolsIndex].disposition = .keep
        _ = try change(service().handle(EnvironmentRequest(.settle(choices: choices), target: .topic(.id(id)))))
        let record = try XCTUnwrap(records().first { $0.id == id })
        XCTAssertNotNil(record.settledAt)
        XCTAssertEqual(record.sessions.compactMap { $0["directory"]?.string }, [sessionPath.folder.path, tools.folder.path])
        let names = try server.snapshot().windows.map(\.sessionName)
        XCTAssertFalse(names.contains("game/ship"), "the killed Session is gone")
        XCTAssertEqual(try server.snapshot().windows.filter { $0.sessionName == "tools" }.map(\.topicID), [nil],
                       "the kept Session stays with no Topic")
        XCTAssertEqual(service().handle(EnvironmentRequest(.list)), .topics([]))
    }

    func testRenameChangesTheTitleAndRenamesEverySessionOfTheTopic() throws {
        let id = try twoSessionPathTopic("Ship")
        let before = Set(try server.snapshot().windows.filter { $0.topicID == id }.map(\.sessionID))
        _ = try change(service().handle(EnvironmentRequest(.rename(title: " Ship it "), target: .topic(.id(id)))))
        let record = try XCTUnwrap(records().first { $0.id == id })
        XCTAssertEqual(record.title, "Ship it")
        XCTAssertEqual(record.slug, "ship-it")
        XCTAssertEqual(try sessions(of: id), ["game/ship-it", "tools/ship-it"])
        XCTAssertEqual(Set(try server.snapshot().windows.filter { $0.topicID == id }.map(\.sessionID)), before, "the same Sessions, renamed")
    }

    func testReopenCreatesTheRememberedSessionsAndWindowsOfASettledTopic() throws {
        let id = try topicWithSession("Ship", at: sessionPath.folder.path, using: service())
        try server.run(["rename-window", "-t", "=game/ship:", "notes"])
        try server.run(["new-window", "-d", "-t", "=game/ship:", "-n", "logs", "-c", root.path])
        try waitForPath(sessionPath.folder.path, of: "=game/ship:notes")
        try waitForPath(root.path, of: "=game/ship:logs")
        _ = try change(service().handle(EnvironmentRequest(.settle(choices: []), target: .topic(.id(id)))))
        XCTAssertEqual(try sessions(of: id), [])
        let reopened = try change(service().handle(EnvironmentRequest(.reopen, target: .topic(.id(id)))))
        XCTAssertEqual(reopened.topicID, id)
        let record = try XCTUnwrap(records().first { $0.id == id })
        XCTAssertNil(record.settledAt)
        let windows = try server.snapshot().windows.filter { $0.topicID == id }.sorted { $0.index < $1.index }
        XCTAssertEqual(windows.map(\.sessionName), ["game/ship", "game/ship"])
        XCTAssertEqual(windows.map(\.name), ["notes", "logs"])
        // tmux names a Pane's path only once the Pane's shell runs, so a snapshot just after the reopen can hold "".
        try waitForPath(sessionPath.folder.path, of: windows[0].id)
        try waitForPath(root.path, of: windows[1].id)
        XCTAssertEqual(reopened.shown, WindowID(rawValue: windows[0].id).map { .window($0) })
    }

    func testReopenLeavesEachStartForTheTerminalWhichRunsAResumeCommandAndAnAgentsLauncherInARealShell() throws {
        // A plain shell, so that no startup file of the user runs in the throwaway server's Panes.
        try server.run(["set-option", "-g", "default-shell", "/bin/sh"])
        let launcher = root.appendingPathComponent("claude-wrapper")
        let launched = root.appendingPathComponent("launcher-args"), resumed = root.appendingPathComponent("resumed")
        // A stand-in for an Agent's Launcher: it writes the arguments that Reopen gave it.
        try "#!/bin/sh\nprintf '%s\\n' \"$*\" > '\(launched.path)'\n".write(to: launcher, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launcher.path)
        let folder = sessionPath.folder.path
        let panes: JSONValue = .array([
            .object(["index": .integer(0), "directory": .string(folder), "active": .bool(true),
                     "resume_command": .string("echo resumed > '\(resumed.path)'")]),
            .object(["index": .integer(1), "directory": .string(folder), "active": .bool(false), "agent": .string("claude"),
                     "agent_conversation": .string("abc"), "agent_launcher": .string(launcher.path)]),
        ])
        var record = TopicRecord(id: "resume", title: "Resume")
        record.sessions = [.object(["id": .string("saved"), "name": .string("game/resume"), "directory": .string(folder),
                                    "windows": .array([.object(["name": .string("editor"), "directory": .string(folder), "panes": panes])])])]
        try TopicStore(paths: paths).write { try $0.create(record) }
        _ = try change(service().handle(EnvironmentRequest(.reopen, target: .topic(.id("resume")))))
        // No Client shows the Session yet, so nothing runs: each Pane holds its start for the App Window (ADR 0136).
        let waiting = try server.snapshot().panes.filter { !$0.pendingStart.isEmpty }
        XCTAssertEqual(Set(waiting.map(\.pendingStart)), ["- echo resumed > '\(resumed.path)'",
                                                         "claude " + AgentKind.claude.resumeCommand(conversation: "abc", launcher: launcher.path)])
        XCTAssertFalse(FileManager.default.fileExists(atPath: resumed.path), "the Resume Command ran before the Terminal showed its Window")
        // The App Window's Terminal shows the Window and types each start.
        let executor = ViewCommandExecutor(run: { try self.server.run($0) })
        for pane in waiting {
            let start = try XCTUnwrap(AgentStart.pending(option: pane.pendingStart))
            try executor.run(.startPending(pane: pane.id, command: start.command, agent: start.kind))
        }
        try eventually("Reopen did not run the Resume Command and the Launcher in the Panes' shells") {
            FileManager.default.fileExists(atPath: resumed.path) && FileManager.default.fileExists(atPath: launched.path)
        }
        XCTAssertEqual(try String(contentsOf: resumed, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), "resumed")
        XCTAssertEqual(try String(contentsOf: launched, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), "--resume abc",
                       "the Launcher did not get the resume arguments of Claude Code")
    }

    /// No Client shows a Session that Reopen makes, so tmux has no colours to answer a program there with. Each Pane
    /// that Reopen types a command into gets the Colour Report first (ADR 0095). A command that runs waits for the
    /// Terminal instead (ADR 0136), so only a typed command line is typed here.
    func testReopenReportsTheColoursToEachPaneBeforeItTypesThere() throws {
        let folder = sessionPath.folder.path
        let panes: JSONValue = .array([
            .object(["index": .integer(0), "directory": .string(folder), "active": .bool(true), "command": .string("true")]),
            .object(["index": .integer(1), "directory": .string(folder), "active": .bool(false), "command": .string("true")]),
        ])
        var record = TopicRecord(id: "colours", title: "Colours")
        record.sessions = [.object(["id": .string("saved"), "name": .string("game/colours"), "directory": .string(folder),
                                    "windows": .array([.object(["name": .string("editor"), "directory": .string(folder), "panes": panes])])])]
        try TopicStore(paths: paths).write { try $0.create(record) }
        let recording = Recording(server: server)
        _ = try change(EnvironmentService(paths: paths, server: recording, sessionPaths: [sessionPath, tools])
            .handle(EnvironmentRequest(.reopen, target: .topic(.id("colours")))))

        let calls = recording.calls
        let typed = calls.enumerated().compactMap { at, call -> (Int, String)? in
            guard call.first == "send-keys", let flag = call.firstIndex(of: "-t"), flag + 1 < call.count else { return nil }
            return (at, call[flag + 1])
        }
        XCTAssertEqual(Set(typed.map(\.1)).count, 2, "Reopen did not type into each Pane: \(calls)")
        for (at, target) in typed {
            XCTAssertTrue(calls[..<at].contains(["report", target]), "Reopen typed into \(target) before its Colour Report: \(calls)")
        }
    }

    /// The Host reads `@muxify_agent_starting` to open the Chat View before the Agent's process shows (ADR 0129), so the
    /// option is on the Pane from the tmux call that makes it: a client that reads the new Pane at once never sees it
    /// without its start.
    func testAnAddedSessionThatStartsAnAgentHasItsStartFromTheCallThatMakesIt() throws {
        let id = try XCTUnwrap(change(service().handle(EnvironmentRequest(.create(title: "Starts")))).topicID)
        let recording = Recording(server: server)
        let made = try change(EnvironmentService(paths: paths, server: recording, sessionPaths: [sessionPath, tools])
            .handle(EnvironmentRequest(.addSession(sessionPath: sessionPath.folder.path, workingCopy: .directory, command: ["claude"]),
                                       target: .topic(.id(id)))))
        let pane = try XCTUnwrap(made.pane?.rawValue)
        let calls = recording.calls
        let recorded = try XCTUnwrap(calls.firstIndex { $0.contains { $0.contains("@muxify_agent_starting") } }, "\(calls)")
        XCTAssertTrue(calls[recorded].contains("new-session"), "the start is written in the call that makes the Pane: \(calls[recorded])")
        let value = try server.run(["show-options", "-p", "-v", "-t", pane, "@muxify_agent_starting"]).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(value.hasPrefix("claude "), value)
        XCTAssertFalse(try server.run(["show-hooks", "-g"]).contains("@muxify_agent_starting"), "the one-time hook is gone")

        let other = Recording(server: server)
        _ = try change(EnvironmentService(paths: paths, server: other, sessionPaths: [sessionPath, tools])
            .handle(EnvironmentRequest(.addSession(sessionPath: sessionPath.folder.path, workingCopy: .directory, command: ["claude", "-p", "hi"]),
                                       target: .topic(.id(id)))))
        XCTAssertFalse(other.calls.contains { $0.contains { $0.contains("@muxify_agent_starting") } }, "a print run is no Agent session")
    }

    /// A wrapper that an Extension reported as the Launcher of an Agent in a live Pane, such as `claude-personal`, also
    /// starts that Agent when Muxify types it.
    func testAnAddedSessionThatStartsAKnownLauncherHasItsAgentsStart() throws {
        let id = try XCTUnwrap(change(service().handle(EnvironmentRequest(.create(title: "Launcher")))).topicID)
        let live = try server.run(["display", "-p", "-t", "=main:", "#{pane_id}"]).trimmingCharacters(in: .whitespacesAndNewlines)
        try server.run(["set-option", "-p", "-t", live, "@muxify_agent", "claude", ";",
                        "set-option", "-p", "-t", live, "@muxify_agent_launcher", "claude-personal"])
        let made = try change(service().handle(EnvironmentRequest(.addSession(sessionPath: sessionPath.folder.path, workingCopy: .directory,
                                                                               command: ["claude-personal"]), target: .topic(.id(id)))))
        let pane = try XCTUnwrap(made.pane?.rawValue)
        let value = try server.run(["show-options", "-p", "-v", "-t", pane, "@muxify_agent_starting"]).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(value.hasPrefix("claude "), value)
    }

    func testAddSessionAnswersWithTheIdsOfTheSessionWindowAndPaneThatItMade() throws {
        let id = try XCTUnwrap(change(service().handle(EnvironmentRequest(.create(title: "Ids")))).topicID)
        XCTAssertEqual(try records().first { $0.id == id }?.sessions, [], "a new Topic is Empty until its first Session")
        let added = try change(service().handle(EnvironmentRequest(.addSession(sessionPath: sessionPath.folder.path, workingCopy: .directory),
                                                                   target: .topic(.id(id)))))
        let window = try XCTUnwrap(try server.snapshot().windows.first { $0.topicID == id })
        XCTAssertEqual(added.topicID, id)
        XCTAssertEqual(added.session?.rawValue, window.sessionID)
        XCTAssertEqual(added.sessionName, "game/ids")
        XCTAssertEqual(added.window?.rawValue, window.id)
        XCTAssertEqual(added.pane?.rawValue, window.activePaneID)
        // tmux reports /tmp as /private/tmp.
        XCTAssertEqual((window.sessionPath as NSString).resolvingSymlinksInPath, sessionPath.folder.path, "the Session starts in its SessionPath")
        let remembered = try XCTUnwrap(records().first { $0.id == id }?.sessions.first, "the Topic does not remember its first Session")
        XCTAssertEqual(remembered["name"]?.string, "game/ids")
        XCTAssertEqual(remembered["directory"]?.string.map { ($0 as NSString).resolvingSymlinksInPath }, sessionPath.folder.path)
        let text = String(decoding: try JSONEncoder().encode(EnvironmentResponse.changed(TopicChange(topicID: id))), as: UTF8.self)
        XCTAssertFalse(text.contains("window"), "a change that made nothing in tmux names no ids: \(text)")
    }

    func testMarkReadChangesTheTopicUnreadOnlyForATopicAndEachAgentInItsScope() throws {
        let id = try topicWithSession("Read it", at: sessionPath.folder.path, using: service())
        let window = try XCTUnwrap(try server.snapshot().windows.first { $0.topicID == id })
        let main = try XCTUnwrap(try server.snapshot().windows.first { $0.sessionName == "main" })
        func agent(in window: TmuxWindow, status: String, unread: Bool) throws -> PaneID {
            // exec: Linux's sh, dash, would otherwise stay the Pane's command in front of sleep.
            let pane = try server.run(["split-window", "-d", "-P", "-F", "#{pane_id}", "-t", window.id, "exec sleep 600"])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            try server.run(["set-option", "-p", "-t", pane, "@muxify_agent", "claude", ";", "set-option", "-p", "-t", pane, "@muxify_agent_status", status]
                           + (unread ? [";", "set-option", "-p", "-t", pane, "@muxify_agent_unread", "1"] : []))
            try eventually("the Agent's Pane does not run sleep") { try server.snapshot().panes.first(where: { $0.id == pane })?.command == "sleep" }
            return try XCTUnwrap(PaneID(rawValue: pane))
        }
        let done = try agent(in: window, status: "done", unread: false)
        _ = try agent(in: window, status: "working", unread: false)
        let outside = try agent(in: main, status: "failed", unread: true)
        func unreadPanes() throws -> Set<String> { Set(try server.snapshot().panes.filter(\.unread).map(\.id)) }
        func topicUnread() throws -> Bool { try XCTUnwrap(records().first { $0.id == id }).isUnread }
        func statuses() throws -> [String: String] {
            Dictionary(uniqueKeysWithValues: try server.snapshot().panes.filter { $0.windowID == window.id }.map { ($0.id, $0.agentStatus) })
        }
        let before = try statuses()

        XCTAssertEqual(service().handle(EnvironmentRequest(.markRead(.unread, scope: .topic), target: .topic(.id(id)))),
                       .readChanged(TopicReadChange(topicIDs: [id], paneIDs: [done], agentStatuses: [done: "done"])), "a working Agent does not become Unread")
        XCTAssertTrue(try topicUnread())
        XCTAssertEqual(try unreadPanes(), [done.rawValue, outside.rawValue], "the Topic's shell Pane does not become Unread")
        XCTAssertEqual(try statuses(), before, "a Topic mark changes no Agent's Status")

        XCTAssertEqual(service().handle(EnvironmentRequest(.markRead(.read, scope: .session), target: .pane(done))),
                       .readChanged(TopicReadChange(paneIDs: [done], agentStatuses: [done: "done"])), "a Session leaves the Topic Unread as it is")
        XCTAssertTrue(try topicUnread())
        XCTAssertEqual(service().handle(EnvironmentRequest(.markRead(.read, scope: .pane), target: .pane(done))),
                       .readChanged(TopicReadChange()), "nothing to change is a success")

        XCTAssertEqual(service().handle(EnvironmentRequest(.markAllRead)), .readChanged(TopicReadChange(topicIDs: [id], paneIDs: [outside], agentStatuses: [outside: "failed"])))
        XCTAssertFalse(try topicUnread())
        XCTAssertEqual(try unreadPanes(), [])

        try TopicStore(paths: paths).write { try $0.update(id) { $0.settledAt = "2026-10-01T00:00:00Z" } }
        XCTAssertEqual(service().handle(EnvironmentRequest(.markRead(.unread, scope: .topic), target: .topic(.id(id)))),
                       .readChanged(TopicReadChange(topicIDs: [id], paneIDs: [done], agentStatuses: [done: "done"])), "a Settled Topic named by ref shows its Unread mark in the Settled list")
        XCTAssertTrue(try topicUnread())
        XCTAssertEqual(service().handle(EnvironmentRequest(.markRead(.read, scope: .topic), target: .topic(.id(id)))),
                       .readChanged(TopicReadChange(topicIDs: [id], paneIDs: [done], agentStatuses: [done: "done"])))
        XCTAssertFalse(try topicUnread())
    }

    func testADormantAndAnOldSettledTopicTakeTheirMarksAndMarkAllAsReadClearsThem() throws {
        var dormant = TopicRecord(id: "dormant", title: "Dormant")
        dormant.sessions = [.object(["id": .string("saved"), "name": .string("debug/dormant"), "directory": .string(root.path)])]
        var settled = TopicRecord(id: "settled", title: "Settled")
        settled.settledAt = "2026-10-01T10:00:00Z"
        var hidden = TopicRecord(id: "hidden", title: "Hidden")
        hidden.settledAt = "2020-01-01T00:00:00Z"
        hidden.isUnread = true
        try TopicStore(paths: paths).write { transaction in
            for record in [dormant, settled, hidden] { try transaction.create(record) }
        }
        func unread() throws -> Set<String> { Set(try records().filter(\.isUnread).map(\.id)) }
        for id in ["dormant", "settled"] {
            XCTAssertEqual(service().handle(EnvironmentRequest(.markRead(.unread, scope: .topic), target: .topic(.id(id)))),
                           .readChanged(TopicReadChange(topicIDs: [id])), "\(id) did not take Mark Unread")
        }
        XCTAssertEqual(try unread(), ["dormant", "settled", "hidden"])
        _ = service().handle(EnvironmentRequest(.markAllRead))
        XCTAssertEqual(try unread(), [], "Mark All as Read left a Dormant or Settled Topic Unread")
    }

    func testATopicMarkChangesWithoutARunningTmuxServer() throws {
        let id = try regularTopic("Offline", using: service())
        try assertThrowawayServer()
        try server.run(["kill-server"])
        func unread() throws -> Bool { try XCTUnwrap(records().first { $0.id == id }).isUnread }
        XCTAssertEqual(service().handle(EnvironmentRequest(.markRead(.unread, scope: .topic), target: .topic(.id(id)))),
                       .readChanged(TopicReadChange(topicIDs: [id])))
        XCTAssertTrue(try unread())
        XCTAssertEqual(service().handle(EnvironmentRequest(.markRead(.read, scope: .topic), target: .topic(.id(id)))),
                       .readChanged(TopicReadChange(topicIDs: [id])))
        XCTAssertFalse(try unread())
    }

    func testTopicMarkChangesOnlyTheTopicUnreadAndASecondCallChangesNothing() throws {
        let id = try topicWithSession("Mark only", at: sessionPath.folder.path, using: service())
        let window = try XCTUnwrap(try server.snapshot().windows.first { $0.topicID == id })
        let pane = try server.run(["split-window", "-d", "-P", "-F", "#{pane_id}", "-t", window.id, "exec sleep 600"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try server.run(["set-option", "-p", "-t", pane, "@muxify_agent", "claude", ";", "set-option", "-p", "-t", pane, "@muxify_agent_status", "done",
                        ";", "set-option", "-p", "-t", pane, "@muxify_agent_unread", "1"])
        try TopicStore(paths: paths).write { try $0.update(id) { $0.isUnread = true } }
        func unreadPanes() throws -> Set<String> { Set(try server.snapshot().panes.filter(\.unread).map(\.id)) }
        func topicUnread() throws -> Bool { try XCTUnwrap(records().first { $0.id == id }).isUnread }
        let read = EnvironmentRequest(.markRead(.read, scope: .topicMark), target: .topic(.id(id)))

        XCTAssertEqual(service().handle(read), .readChanged(TopicReadChange(topicIDs: [id])))
        XCTAssertFalse(try topicUnread())
        XCTAssertEqual(try unreadPanes(), [pane], "the Agent keeps its Unread")
        XCTAssertEqual(service().handle(read), .readChanged(TopicReadChange()), "a second call changes nothing and succeeds")

        XCTAssertEqual(service().handle(EnvironmentRequest(.markRead(.unread, scope: .topicMark), target: .topic(.id(id)))),
                       .readChanged(TopicReadChange(topicIDs: [id])))
        XCTAssertTrue(try topicUnread())
    }

    func testKillRunsOnlyWhileThePanesAreTheReviewedOnesAndTheLastSessionLeavesTheTopicEmpty() throws {
        let id = try topicWithSession("Stop it", at: sessionPath.folder.path, using: service())
        let window = try XCTUnwrap(try server.snapshot().windows.first { $0.topicID == id })
        let reviewed = Set(try server.snapshot().panes.filter { $0.windowID == window.id }.compactMap { PaneID(rawValue: $0.id) })
        let agent = try server.run(["split-window", "-d", "-P", "-F", "#{pane_id}", "-t", window.id, "exec sleep 600"]).trimmingCharacters(in: .whitespacesAndNewlines)
        try server.run(["set-option", "-p", "-t", agent, "@muxify_agent", "claude"])
        let session = try XCTUnwrap(SessionID(rawValue: window.sessionID))
        let changed = try failure(service().handle(EnvironmentRequest(.killSession, target: .session(session), expectedPaneIDs: reviewed)))
        XCTAssertEqual(changed.kind, .panesChanged)
        XCTAssertEqual(changed.phase, .nothingChanged)
        XCTAssertTrue(try server.snapshot().windows.contains { $0.sessionID == window.sessionID }, "a changed review killed nothing")

        let all = reviewed.union([PaneID(rawValue: agent)!])
        let killed = try change(service().handle(EnvironmentRequest(.killSession, target: .session(session), expectedPaneIDs: all)))
        XCTAssertEqual(killed.topicID, id)
        XCTAssertEqual(killed.stopped, [PaneID(rawValue: agent)!])
        XCTAssertFalse(try server.snapshot().windows.contains { $0.sessionID == window.sessionID })
        let record = try XCTUnwrap(records().first { $0.id == id })
        XCTAssertNil(record.settledAt, "the Topic stays open")
        XCTAssertEqual(record.sessions, [], "the user stopped its last Session, so the Topic is Empty")
    }

    func testCloseOfAnIdlePaneOnlySparesAScriptAndABackgroundJob() throws {
        let id = try topicWithSession("Close idle", at: sessionPath.folder.path, using: service())
        let window = try XCTUnwrap(try server.snapshot().windows.first { $0.topicID == id })
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("busy-\(UUID().uuidString).sh")
        try "sleep 600; true\n".write(to: script, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: script) }
        let split = { (command: String) in
            try XCTUnwrap(PaneID(rawValue: self.server.run(["split-window", "-d", "-P", "-F", "#{pane_id}", "-t", window.id, command])
                .trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        let idle = try split("exec /bin/bash --norc"), busy = try split("exec /bin/bash \(script.path)")
        let job = try split("exec /bin/bash --norc")
        let panes = { Set(try self.server.snapshot().panes.filter { $0.windowID == window.id }.map(\.id)) }
        let work = { (pane: PaneID) -> PaneCommandLines.Work? in
            let tty = try? self.server.snapshot().panes.first { $0.id == pane.rawValue }?.tty
            return tty.map { PaneCommandLines.work(on: $0, in: PaneProcesses.rows(on: [$0]) ?? "") }
        }
        try assertThrowawayServer()
        eventually("no idle shells") { work(idle) == .idle && work(job) == .idle }
        try server.run(["send-keys", "-t", job.rawValue, "sleep 599 &", "Enter"])
        eventually("no script and no job: \(String(describing: work(busy))), \(String(describing: work(job)))") {
            work(busy) == .program("/bin/bash \(script.path)") && work(job) == .program("sleep 599")
        }
        XCTAssertEqual(Set(try server.snapshot().panes.filter { [busy.rawValue, job.rawValue].contains($0.id) }.map(\.command)), ["bash"],
                       "tmux tells of the script or the job, so the look at the processes is not needed")

        for (pane, line) in [(busy, "/bin/bash \(script.path)"), (job, "sleep 599")] {
            let refused = try failure(service().handle(EnvironmentRequest(.killPane(ifIdle: true), target: .pane(pane))))
            XCTAssertEqual(refused.kind, .paneBusy)
            XCTAssertEqual(refused.phase, .nothingChanged)
            XCTAssertEqual(refused.message, "\(line) runs in the Pane.")
        }

        _ = try change(service().handle(EnvironmentRequest(.killPane(ifIdle: true), target: .pane(idle))))
        XCTAssertFalse(try panes().contains(idle.rawValue))
        XCTAssertTrue(try panes().isSuperset(of: [busy.rawValue, job.rawValue]))
    }

    func testClosePaneStopsThatPaneAloneAndRefusesAChangedOrGonePane() throws {
        let id = try topicWithSession("Close one", at: sessionPath.folder.path, using: service())
        let window = try XCTUnwrap(try server.snapshot().windows.first { $0.topicID == id })
        let first = try XCTUnwrap(try server.snapshot().panes.first { $0.windowID == window.id }?.id)
        let second = try server.run(["split-window", "-d", "-P", "-F", "#{pane_id}", "-t", window.id, "exec sleep 600"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let panes = { try self.server.snapshot().panes.filter { $0.windowID == window.id }.map(\.id) }
        let pane = try XCTUnwrap(PaneID(rawValue: second)), reviewed = Set([first, second].compactMap(PaneID.init(rawValue:)))
        try assertThrowawayServer()

        let changed = try failure(service().handle(EnvironmentRequest(.killPane(ifIdle: false), target: .pane(pane), expectedPaneIDs: [pane])))
        XCTAssertEqual(changed.kind, .panesChanged)
        XCTAssertEqual(try panes(), [first, second], "a changed review killed nothing")

        _ = try change(service().handle(EnvironmentRequest(.killPane(ifIdle: false), target: .pane(pane), expectedPaneIDs: reviewed)))
        XCTAssertEqual(try panes(), [first])

        let gone = try failure(service().handle(EnvironmentRequest(.killPane(ifIdle: false), target: .pane(pane), expectedPaneIDs: reviewed)))
        XCTAssertEqual(gone.phase, .nothingChanged)
        XCTAssertEqual(gone.message, "The source Pane or Window is no longer available.")
        XCTAssertEqual(try panes(), [first])
    }

    /// Settle remembers each Window's current path. Until a new shell has started, tmux reports its own folder.
    private func waitForPath(_ path: String, of window: String, file: StaticString = #filePath, line: UInt = #line) throws {
        try eventually("\(window) is not in \(path)", file: file, line: line) {
            let current = try server.run(["display-message", "-p", "-t", window, "#{pane_current_path}"])
            return (current.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).resolvingSymlinksInPath == path
        }
    }
}

/// The Worktrees that Add a Session makes, and what Settle, Forget, Remove and Kill and Reopen do with them.
final class TopicServiceWorktreeTests: TopicServiceTestCase {
    func testForgetRemovesAnUnmergedCleanWorktreeAndKeepsItsBranch() throws {
        let app = try repository()
        _ = try addNewWorktree(of: app, start: .head, title: "Forget clean")
        let id = try XCTUnwrap(records().first?.id)
        let path = paths.worktrees.appendingPathComponent("app/forget-clean").path
        try git(["commit", "-q", "--allow-empty", "-m", "unmerged"], in: path)
        let service = EnvironmentService(paths: paths, server: server, sessionPaths: [app])
        XCTAssertTrue(try service.settleChoices(for: .topic(.id(id))).get().allSatisfy { $0.worktree == nil })
        XCTAssertEqual(try service.forgetChoices(for: .topic(.id(id))).get().worktrees.filter(\.isClean).map(\.id), [path])
        try assertThrowawayServer()
        var killed = try service.forgetChoices(for: .topic(.id(id))).get().sessions
        for index in killed.indices { killed[index].disposition = .kill }
        _ = try change(service.handle(EnvironmentRequest(.forget(choices: killed, worktrees: [path]), target: .topic(.id(id)))))
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertFalse(try git(["branch", "--list", "forget-clean"], in: app.folder.path).isEmpty)
    }

    func testForgetOfASettledTopicRemovesItsRememberedWorktree() throws {
        let app = try repository()
        _ = try addNewWorktree(of: app, start: .head, title: "Remembered")
        let id = try XCTUnwrap(records().first?.id)
        let path = paths.worktrees.appendingPathComponent("app/remembered").path
        let service = EnvironmentService(paths: paths, server: server, sessionPaths: [app])
        try assertThrowawayServer()
        var killed = try service.settleChoices(for: .topic(.id(id))).get()
        for index in killed.indices { killed[index].disposition = .kill }
        _ = try change(service.handle(EnvironmentRequest(.settle(choices: killed), target: .topic(.id(id)))))
        let choices = try service.forgetChoices(for: .topic(.id(id))).get()
        XCTAssertTrue(choices.sessions.isEmpty)
        XCTAssertEqual(choices.worktrees.map(\.id), [path])
        try assertThrowawayServer()
        _ = try change(service.handle(EnvironmentRequest(.forget(choices: [], worktrees: [path]), target: .topic(.id(id)))))
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertTrue(try records().isEmpty)
    }

    func testForgetKeepsDirtyWorktreesAndWorktreesUsedByKeptSessions() throws {
        let app = try repository()
        for dirty in [false, true] {
            let title = dirty ? "Dirty" : "Kept"
            _ = try addNewWorktree(of: app, start: .head, title: title)
            let id = try XCTUnwrap(records().first { $0.title == title }?.id)
            let path = paths.worktrees.appendingPathComponent("app/" + title.lowercased()).path
            if dirty { try "draft".write(toFile: path + "/draft", atomically: true, encoding: .utf8) }
            let service = EnvironmentService(paths: paths, server: server, sessionPaths: [app])
            var choices = try service.forgetChoices(for: .topic(.id(id))).get()
            XCTAssertEqual(choices.worktrees.first?.isClean, !dirty)
            if !dirty { choices.sessions[0].disposition = .keep }
            try assertThrowawayServer()
            _ = try change(service.handle(EnvironmentRequest(.forget(choices: choices.sessions, worktrees: [path]), target: .topic(.id(id)))))
            XCTAssertTrue(FileManager.default.fileExists(atPath: path))
            XCTAssertFalse(try records().contains { $0.id == id })
        }
    }

    func testRemoveAndKillRemovesTheCleanWorktreeOnlyWhenTheRequestNamesIt() throws {
        let app = try repository()
        let service = EnvironmentService(paths: paths, server: server, sessionPaths: [sessionPath, app])
        for remove in [false, true] {
            let title = remove ? "Remove tree" : "Keep tree"
            let session = try addNewWorktree(of: app, start: .head, title: title)
            let id = try XCTUnwrap(records().first { $0.title == title }?.id)
            let worktree = try XCTUnwrap(session["worktree_path"]?.string)
            let live = try XCTUnwrap(try server.snapshot().windows.first { $0.topicID == id })
            try assertThrowawayServer()
            _ = try change(service.handle(EnvironmentRequest(.removeAndKill(worktrees: remove ? [worktree] : []),
                                                       target: .session(try XCTUnwrap(SessionID(rawValue: live.sessionID))))))
            try assertEmpty(id)
            XCTAssertEqual(FileManager.default.fileExists(atPath: worktree), !remove)
            XCTAssertNoThrow(try git(["rev-parse", "--verify", "refs/heads/" + (session["branch"]?.string ?? "")], in: app.folder.path))
        }
    }

    func testRemovingAWorktreeKeepsTheSessionsOfItsTopicsWithoutTheRecordsId() throws {
        let app = try repository()
        let session = try addNewWorktree(of: app, start: .head, title: "Ship")
        let id = try XCTUnwrap(records().first?.id)
        let worktree = try XCTUnwrap(session["worktree_path"]?.string)
        let recordID = try XCTUnwrap(session["worktree_id"]?.string)
        let service = EnvironmentService(paths: paths, server: server, sessionPaths: [sessionPath, app])
        var choices = try service.settleChoices(for: .topic(.id(id))).get()
        for index in choices.indices { choices[index].disposition = .kill }
        _ = try change(service.handle(EnvironmentRequest(.settle(choices: choices), target: .topic(.id(id)))))
        try assertThrowawayServer()
        let settled = try XCTUnwrap(records().first { $0.id == id }?.sessions.first)

        let removed = try change(service.handle(EnvironmentRequest(.removeWorktree(worktree, kill: false, force: false))))
        XCTAssertEqual(removed.worktreeID, recordID)
        XCTAssertFalse(FileManager.default.fileExists(atPath: worktree))
        XCTAssertEqual(try service.worktreeRecords(), [], "the record goes with the Worktree")
        let kept = try XCTUnwrap(records().first { $0.id == id })
        XCTAssertNotNil(kept.settledAt, "the Topic stays Settled")
        var expected = try XCTUnwrap(settled.object)
        expected["worktree_id"] = nil
        XCTAssertEqual(kept.sessions, [.object(expected)], "the Session keeps its folder, branch and base and loses only the record's id")
    }

    @discardableResult
    private func git(_ arguments: [String], in directory: String) throws -> String {
        try Shell.run("/usr/bin/git", ["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgSign=false"] + arguments, directory: directory)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A plain repository `work/app` whose main branch has the commits `first`, tagged `v1`, and `second`.
    private func repository() throws -> SessionPath {
        let path = root.appendingPathComponent("work/app").path
        try git(["init", "-q", "-b", "main", path], in: root.path)
        try git(["commit", "-q", "--allow-empty", "-m", "first"], in: path)
        try git(["-c", "tag.gpgSign=false", "tag", "-a", "-m", "v1", "v1"], in: path)
        try git(["commit", "-q", "--allow-empty", "-m", "second"], in: path)
        return SessionPath(path: path, name: "app", layout: RepositoryLayout.detect(at: path))
    }

    /// Adds `app` to a new Topic `title` with a new Worktree from the main checkout. Returns the remembered Session.
    private func addNewWorktree(of app: SessionPath, start: WorktreeStart, title: String) throws -> JSONValue {
        let service = EnvironmentService(paths: paths, server: server, sessionPaths: [sessionPath, app])
        let id = try XCTUnwrap(change(service.handle(EnvironmentRequest(.create(title: title)))).topicID)
        _ = try change(service.handle(EnvironmentRequest(.addSession(sessionPath: app.folder.path, workingCopy: .newWorktree(from: app.folder.path, start: start)),
                                                   target: .topic(.id(id)))))
        return try XCTUnwrap(records().first { $0.id == id }?.sessions.first)
    }

    func testANewWorktreeStartsAtTheBaseHeadOrTheCommitThatARefNamesAndTheRecordKeepsThatCommit() throws {
        let app = try repository()
        let session = try addNewWorktree(of: app, start: .head, title: "Ship")
        let head = try git(["rev-parse", "HEAD"], in: app.folder.path)
        let worktree = paths.worktrees.appendingPathComponent("app/ship").path
        XCTAssertEqual(session["base"], .string(head))
        XCTAssertEqual(session["worktree_path"], .string(worktree))
        XCTAssertEqual(session["branch"], .string("ship"))
        XCTAssertEqual(session["worktree_created"], .bool(true))
        XCTAssertEqual(try git(["rev-parse", "HEAD"], in: worktree), head)
        XCTAssertEqual(try git(["symbolic-ref", "--short", "HEAD"], in: worktree), "ship")

        let hotfix = try addNewWorktree(of: app, start: .ref("v1"), title: "Hotfix")
        let tagged = try git(["rev-parse", "v1^{commit}"], in: app.folder.path)
        XCTAssertNotEqual(tagged, head)
        XCTAssertEqual(hotfix["base"], .string(tagged))
        XCTAssertEqual(try git(["rev-parse", "HEAD"], in: paths.worktrees.appendingPathComponent("app/hotfix").path), tagged)
    }

    /// A bare repository `work/game`, cloned from `repository()`, with a Worktree folder for each branch: `main`, and
    /// `base` on the branch base-line, which has one commit more.
    private func bareRepository() throws -> (sessionPath: SessionPath, base: String) {
        let app = try repository()
        let path = root.appendingPathComponent("work/game-bare").path
        try git(["clone", "-q", "--bare", app.folder.path, path], in: root.path)
        try git(["worktree", "add", "-q", path + "/main", "main"], in: path)
        try git(["worktree", "add", "-q", path + "/base", "-b", "base-line"], in: path)
        try git(["commit", "-q", "--allow-empty", "-m", "base only"], in: path + "/base")
        return (SessionPath(path: path, name: "game", layout: RepositoryLayout.detect(at: path)), path + "/base")
    }

    func testANewWorktreeFromAWorktreeOfABareRepositoryStartsAtItsHeadInMuxifysFolderOnTheSlugBranch() throws {
        let (game, base) = try bareRepository()
        let service = EnvironmentService(paths: paths, server: server, sessionPaths: [sessionPath, game])
        // Add a Session to a Topic that already has one.
        let id = try topicWithSession("Base proof", at: sessionPath.folder.path, using: service)
        _ = try change(service.handle(EnvironmentRequest(.addSession(sessionPath: game.folder.path, workingCopy: .newWorktree(from: base, start: .head),
                                                                     name: "game/base"), target: .topic(.id(id)))))
        let worktree = paths.worktrees.appendingPathComponent("game/base-proof").path
        let session = try XCTUnwrap(records().first { $0.id == id }?.sessions.last)
        XCTAssertEqual(session["worktree_path"], .string(worktree), "the new Worktree is not in Muxify's Worktrees folder")
        XCTAssertEqual(session["worktree_created"], .bool(true))
        XCTAssertEqual(try git(["rev-parse", "HEAD"], in: worktree), try git(["rev-parse", "HEAD"], in: base), "the new Worktree does not start at the base HEAD")
        XCTAssertEqual(try git(["symbolic-ref", "--short", "HEAD"], in: worktree), "base-proof", "the new Worktree is not on the slug branch")
        let window = try XCTUnwrap(server.snapshot().windows.first { $0.sessionName == "game/base/base-proof" }, "no Session named after the base")
        XCTAssertEqual(Folder.local(window.sessionPath).real, Folder.local(worktree).real, "the Session does not open in the new Worktree")
    }

    func testANewSessionInAWorktreeThatAnotherOpenTopicUsesLeavesThatTopicItsSession() throws {
        let (game, _) = try bareRepository()
        let main = game.folder.path + "/main"
        let service = EnvironmentService(paths: paths, server: server, sessionPaths: [sessionPath, game])
        var ids: [String] = []
        for title in ["Shared owner", "Shared picker"] {
            let id = try XCTUnwrap(change(service.handle(EnvironmentRequest(.create(title: title)))).topicID)
            _ = try change(service.handle(EnvironmentRequest(.addSession(sessionPath: game.folder.path, workingCopy: .worktree(path: main), name: "game/main"),
                                                             target: .topic(.id(id)))))
            ids.append(id)
        }
        XCTAssertEqual(try sessions(of: ids[0]), ["game/main/shared-owner"], "the other Topic lost its Session in the shared Worktree")
        XCTAssertEqual(try sessions(of: ids[1]), ["game/main/shared-picker"])
        let picked = try XCTUnwrap(records().first { $0.id == ids[1] }?.sessions)
        XCTAssertEqual(picked.map { [$0["worktree_path"], $0["worktree_created"]] }, [[.string(main), .bool(false)]])
    }

    func testANewWorktreeOnABranchChecksItOutAndSettleRemovesTheWorktreeAndKeepsTheBranch() throws {
        let app = try repository()
        try git(["branch", "feature/hover"], in: app.folder.path)
        let commit = try git(["rev-parse", "feature/hover"], in: app.folder.path)
        let session = try addNewWorktree(of: app, start: .branch("feature/hover"), title: "Hover")
        let worktree = paths.worktrees.appendingPathComponent("app/feature-hover").path
        XCTAssertEqual(session["worktree_path"], .string(worktree))
        XCTAssertEqual(session["branch"], .string("feature/hover"))
        XCTAssertEqual(session["worktree_created"], .bool(true), "Muxify made the Worktree, so Settle may remove it")
        XCTAssertEqual(session["base"], .string(commit))
        XCTAssertEqual(try git(["symbolic-ref", "--short", "HEAD"], in: worktree), "feature/hover")

        let service = EnvironmentService(paths: paths, server: server, sessionPaths: [sessionPath, app])
        let id = try XCTUnwrap(records().first { $0.title == "Hover" }?.id)
        var choices = try service.settleChoices(for: .topic(.id(id))).get()
        for index in choices.indices { choices[index].disposition = .kill; choices[index].removeWorktree = true }
        try git(["update-ref", "refs/heads/main", commit], in: app.folder.path)
        _ = try change(service.handle(EnvironmentRequest(.settle(choices: choices), target: .topic(.id(id)))))
        XCTAssertFalse(FileManager.default.fileExists(atPath: worktree), "Settle kept the merged Worktree that Muxify made")
        XCTAssertEqual(try git(["rev-parse", "feature/hover"], in: app.folder.path), commit, "the branch stays")
    }

    func testAStartThatNamesNoBranchACheckedOutBranchOrNoCommitFailsAndMakesNoWorktree() throws {
        let app = try repository()
        let service = EnvironmentService(paths: paths, server: server, sessionPaths: [sessionPath, app])
        let id = try XCTUnwrap(change(service.handle(EnvironmentRequest(.create(title: "Ship")))).topicID)
        let cases: [(start: WorktreeStart, kind: TopicFailure.Kind, message: String)] = [
            (.branch("nope"), .branchUnavailable, "No local branch nope is in the repository of \(app.folder.path)."),
            (.branch("main"), .branchCheckedOut, "checked out in the Worktree"),
            (.ref("nope"), .gitFailed, "No commit matches nope in \(app.folder.path)."),
        ]
        for (start, kind, message) in cases {
            let failed = try failure(service.handle(EnvironmentRequest(.addSession(sessionPath: app.folder.path,
                                                                                   workingCopy: .newWorktree(from: app.folder.path, start: start)),
                                                                      target: .topic(.id(id)))))
            XCTAssertEqual(failed.kind, kind, "\(start)")
            XCTAssertEqual(failed.phase, .nothingChanged, "\(start)")
            XCTAssertTrue(failed.message.contains(message), "\(start): \(failed.message)")
        }
        XCTAssertEqual(try records().first { $0.id == id }?.sessions, [])
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: paths.worktrees.appendingPathComponent("app").path)) ?? [], [])
        XCTAssertEqual(try service.worktreeStarts(from: app.folder.path).get().first { $0.branch == "main" }?.checkedOutAt.map(Folder.local),
                       app.folder, "the start step shows where main is checked out")
    }

    /// A Settled Topic whose new Worktree `app/ship` and branch `ship` are both gone, and whose SessionPath HEAD moved on.
    private func settledWithGoneWorktree(of app: SessionPath) throws -> (id: String, base: String) {
        let session = try addNewWorktree(of: app, start: .head, title: "Ship")
        let id = try XCTUnwrap(records().first?.id)
        let base = try XCTUnwrap(session["base"]?.string)
        let service = EnvironmentService(paths: paths, server: server, sessionPaths: [sessionPath, app])
        _ = try change(service.handle(EnvironmentRequest(.settle(choices: []), target: .topic(.id(id)))))
        try git(["worktree", "remove", "--force", paths.worktrees.appendingPathComponent("app/ship").path], in: app.folder.path)
        try git(["branch", "-D", "ship"], in: app.folder.path)
        try git(["commit", "-q", "--allow-empty", "-m", "third"], in: app.folder.path)
        XCTAssertNotEqual(try git(["rev-parse", "HEAD"], in: app.folder.path), base)
        return (id, base)
    }

    func testReopenStartsAGoneBranchAgainAtTheRecordedBase() throws {
        let app = try repository()
        let (id, base) = try settledWithGoneWorktree(of: app)
        let service = EnvironmentService(paths: paths, server: server, sessionPaths: [sessionPath, app])
        _ = try change(service.handle(EnvironmentRequest(.reopen, target: .topic(.id(id)))))
        let worktree = paths.worktrees.appendingPathComponent("app/ship").path
        XCTAssertEqual(try git(["rev-parse", "ship"], in: app.folder.path), base, "the new branch starts at the recorded base, not at HEAD")
        XCTAssertEqual(try git(["symbolic-ref", "--short", "HEAD"], in: worktree), "ship")
        let record = try XCTUnwrap(records().first { $0.id == id })
        XCTAssertNil(record.settledAt)
        XCTAssertEqual(record.sessions.first?["base"], .string(base))
    }

    func testReopenFailsAndChangesNothingWhenTheRecordedBaseIsGone() throws {
        let app = try repository()
        let (id, base) = try settledWithGoneWorktree(of: app)
        let missing = String(repeating: "0", count: 40)
        try paths.withStateDatabase { try $0.execute("UPDATE topics SET sessions = replace(sessions, ?, ?)", base, missing) }
        let before = try records()
        let service = EnvironmentService(paths: paths, server: server, sessionPaths: [sessionPath, app])
        let worktree = paths.worktrees.appendingPathComponent("app/ship").path
        let failed = try failure(service.handle(EnvironmentRequest(.reopen, target: .topic(.id(id)))))
        XCTAssertEqual(failed, TopicFailure(kind: .gitFailed, phase: .nothingChanged, message: "The Worktree \(worktree) and its branch are gone, "
                       + "and the repository does not have their base commit \(missing). Muxify did not make the Worktree again."))
        XCTAssertEqual(try records(), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: worktree))
        XCTAssertEqual(try git(["branch", "--list", "ship"], in: app.folder.path), "")
        XCTAssertEqual(try sessions(of: id), [])
    }

    private func settledWithRemovedWorktree(of app: SessionPath) throws -> (id: String, worktree: String, base: String) {
        let session = try addNewWorktree(of: app, start: .head, title: "Ship")
        let id = try XCTUnwrap(records().first?.id)
        let worktree = try XCTUnwrap(session["worktree_path"]?.string)
        let service = EnvironmentService(paths: paths, server: server, sessionPaths: [sessionPath, app])
        var choices = try service.settleChoices(for: .topic(.id(id))).get()
        for index in choices.indices { choices[index].disposition = .kill }
        _ = try change(service.handle(EnvironmentRequest(.settle(choices: choices), target: .topic(.id(id)))))
        _ = try change(service.handle(EnvironmentRequest(.removeWorktree(worktree, kill: false, force: false))))
        XCTAssertEqual(try service.worktreeRecords(), [])
        return (id, worktree, try XCTUnwrap(session["base"]?.string))
    }

    func testReopenMakesTheWorktreeAgainForASessionBelowItAndWritesAndLinksANewRecord() throws {
        let app = try repository()
        try FileManager.default.createDirectory(atPath: app.folder.path + "/web", withIntermediateDirectories: true)
        try "page".write(toFile: app.folder.path + "/web/index.txt", atomically: true, encoding: .utf8)
        try git(["add", "web"], in: app.folder.path)
        try git(["commit", "-q", "-m", "web"], in: app.folder.path)
        let (id, worktree, base) = try settledWithRemovedWorktree(of: app)
        try TopicStore(paths: paths).write { try $0.update(id) { topic in
            var fields = topic.sessions[0].object ?? [:]
            fields["directory"] = .string(worktree + "/web")
            topic.sessions[0] = .object(fields)
        } }
        let service = EnvironmentService(paths: paths, server: server, sessionPaths: [sessionPath, app])
        _ = try change(service.handle(EnvironmentRequest(.reopen, target: .topic(.id(id)))))
        try assertThrowawayServer()
        XCTAssertEqual(try git(["symbolic-ref", "--short", "HEAD"], in: worktree), "ship")
        let session = try XCTUnwrap(records().first { $0.id == id }?.sessions.first)
        XCTAssertEqual(session["worktree_path"], .string(worktree))
        XCTAssertEqual(session["directory"], .string(worktree + "/web"))
        let record = try XCTUnwrap(service.worktreeRecords().first)
        XCTAssertEqual(session["worktree_id"], .string(record.id), "the Session is linked to the record that Reopen wrote")
        XCTAssertEqual([record.path, record.branch, record.base], [worktree, "ship", base])
        XCTAssertEqual(Folder.local(record.repository), app.folder)
        let live = try XCTUnwrap(server.snapshot().windows.first { $0.topicID == id })
        XCTAssertEqual(Folder.local(live.sessionPath), Folder.local(worktree + "/web"), "the Session starts in its own folder below the Worktree")
    }

    func testReopenMakesTheWorktreeAtTheNextFreeFolderWhenAnotherCheckoutTookItsFolder() throws {
        let app = try repository()
        let (id, worktree, _) = try settledWithRemovedWorktree(of: app)
        try git(["worktree", "add", "-q", "-b", "other", worktree], in: app.folder.path)
        try FileManager.default.createDirectory(atPath: worktree + "-2", withIntermediateDirectories: true)
        try "mine".write(toFile: worktree + "-2/notes.txt", atomically: true, encoding: .utf8)
        let service = EnvironmentService(paths: paths, server: server, sessionPaths: [sessionPath, app])
        _ = try change(service.handle(EnvironmentRequest(.reopen, target: .topic(.id(id)))))
        try assertThrowawayServer()
        let moved = worktree + "-3"
        XCTAssertEqual(try git(["symbolic-ref", "--short", "HEAD"], in: moved), "ship")
        XCTAssertEqual(try git(["symbolic-ref", "--short", "HEAD"], in: worktree), "other", "the other checkout stays")
        XCTAssertEqual(try String(contentsOfFile: worktree + "-2/notes.txt", encoding: .utf8), "mine")
        let session = try XCTUnwrap(records().first { $0.id == id }?.sessions.first)
        XCTAssertEqual(session["worktree_path"], .string(moved))
        XCTAssertEqual(session["directory"], .string(moved))
        XCTAssertEqual(session["windows"]?.array?.first?["directory"], .string(moved))
        XCTAssertEqual(try service.worktreeRecords().map(\.path), [moved])
        XCTAssertEqual(session["worktree_id"], .string(try XCTUnwrap(service.worktreeRecords().first?.id)))
    }

    func testReopenMakesAWorktreeAgainOnlyWithTheRequestsOrTheConfigsConsent() throws {
        let app = try repository()
        let (id, worktree, _) = try settledWithRemovedWorktree(of: app)
        var topics = Config.Topics()
        topics.recreateWorktreesOnReopen = false
        let service = EnvironmentService(paths: paths, server: server, sessionPaths: [sessionPath, app], topics: topics)
        let before = try records()
        for command in [EnvironmentCommand.reopen, .startFresh] {
            let failed = try failure(service.handle(EnvironmentRequest(command, target: .topic(.id(id)))))
            XCTAssertEqual(failed.kind, .worktreeRecreationRefused, "\(command)")
            XCTAssertEqual(failed.phase, .nothingChanged, "\(command)")
            for part in ["the branch ship at " + worktree, "--recreate-worktrees", "worktrees.recreate_on_reopen"] {
                XCTAssertTrue(failed.message.contains(part), "\(command): \(failed.message)")
            }
            XCTAssertEqual(try records(), before, "\(command)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: worktree), "\(command)")
        }
        let reopened = try change(service.handle(EnvironmentRequest(.reopen, target: .topic(.id(id)), recreateWorktrees: true)))
        XCTAssertEqual(reopened.madeWorktrees, [MadeWorktree(path: worktree, branch: "ship")], "the answer names the Worktree that Reopen made")
        XCTAssertEqual(try git(["symbolic-ref", "--short", "HEAD"], in: worktree), "ship")
    }

    func testStartFreshMakesAWorktreeAgainWhenTheConfigAllowsItAndAReopenThatMakesNoneReportsNone() throws {
        let app = try repository()
        let (id, worktree, _) = try settledWithRemovedWorktree(of: app)
        let service = EnvironmentService(paths: paths, server: server, sessionPaths: [sessionPath, app])
        let fresh = try change(service.handle(EnvironmentRequest(.startFresh, target: .topic(.id(id)))))
        XCTAssertEqual(fresh.madeWorktrees, [MadeWorktree(path: worktree, branch: "ship")], "the Config's default allows it")
        XCTAssertTrue(FileManager.default.fileExists(atPath: worktree))
        let plain = try change(service.handle(EnvironmentRequest(.create(title: "Plain"))))
        XCTAssertNil(plain.madeWorktrees)
    }

    func testReopenRefusesAndChangesNothingWhenTheBranchIsCheckedOutInAnotherFolder() throws {
        let app = try repository()
        let (id, worktree, _) = try settledWithRemovedWorktree(of: app)
        let elsewhere = root.appendingPathComponent("elsewhere").path
        try git(["worktree", "add", "-q", elsewhere, "ship"], in: app.folder.path)
        let before = try records()
        let service = EnvironmentService(paths: paths, server: server, sessionPaths: [sessionPath, app])
        let failed = try failure(service.handle(EnvironmentRequest(.reopen, target: .topic(.id(id)))))
        XCTAssertEqual(failed.kind, .branchCheckedOut)
        XCTAssertEqual(failed.phase, .nothingChanged)
        XCTAssertTrue(failed.message.contains("ship") && failed.message.contains(elsewhere), failed.message)
        XCTAssertEqual(try records(), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: worktree))
        XCTAssertEqual(try service.worktreeRecords(), [])
        XCTAssertEqual(try sessions(of: id), [])
    }

    func testSettleRefusesToRemoveAWorktreeWithUncommittedWorkAndChangesNothing() throws {
        let app = try repository()
        _ = try addNewWorktree(of: app, start: .head, title: "Ship")
        let id = try XCTUnwrap(records().first?.id)
        let worktree = paths.worktrees.appendingPathComponent("app/ship").path
        try "draft".write(toFile: worktree + "/notes.txt", atomically: true, encoding: .utf8)
        let service = EnvironmentService(paths: paths, server: server, sessionPaths: [sessionPath, app])
        var choices = try service.settleChoices(for: .topic(.id(id))).get()
        XCTAssertEqual(choices.map(\.worktree?.path), [worktree], "Settle offers to remove the merged Worktree")
        choices[0].removeWorktree = true
        choices[0].disposition = .kill
        let before = try records()
        let failed = try failure(service.handle(EnvironmentRequest(.settle(choices: choices), target: .topic(.id(id)))))
        XCTAssertEqual(failed, TopicFailure(kind: .gitFailed, phase: .nothingChanged,
                                            message: "The Worktree \(worktree) has uncommitted changes. Commit or remove them, or keep the Worktree."))
        XCTAssertEqual(try records(), before, "the Topic is not Settled")
        XCTAssertEqual(try sessions(of: id), ["app/ship"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: worktree + "/notes.txt"))
    }
}

/// The cards of the Board: the Bench line, Board Sessions and Pins.
final class TopicServiceCardTests: TopicServiceTestCase {
    func testUnbenchPutsANoTopicSessionDirectlyAboveTheLineAndBenchEndsIt() throws {
        try server.run(["new-session", "-d", "-s", "notes", "-c", sessionPath.folder.path])
        try regularTopic("First", using: service())
        let second = try topicWithSession("Second", at: sessionPath.folder.path, using: service())
        _ = try change(service().handle(EnvironmentRequest(.benchTopic, target: .topic(.id(second)))))
        XCTAssertEqual(try topicList(line: true), ["First", "|", "Second"])
        let added = try change(service().handle(EnvironmentRequest(.unbenchTopic(), target: .sessionName("notes"))))
        XCTAssertNil(added.topicID)
        XCTAssertEqual(try topicList(line: true), ["First", "session:notes", "|", "Second"])
        _ = try change(service().handle(EnvironmentRequest(.create(title: "Third"))))
        _ = try change(service().handle(EnvironmentRequest(.unbenchTopic(), target: .sessionName("notes"))))
        XCTAssertEqual(try topicList(line: true), ["First", "session:notes", "Third", "|", "Second"],
                       "a new Topic goes directly above the line, and a Board Session keeps its place")

        _ = try change(service().handle(EnvironmentRequest(.unbenchTopic(), target: .sessionName("game/second"))))
        XCTAssertEqual(try topicList(line: true), ["First", "session:notes", "Third", "Second", "|"],
                       "a Session in a Topic names the Topic's card, and Unbench puts it last above the line")
        let before = TopicStore(paths: paths).changeToken()
        _ = try change(service().handle(EnvironmentRequest(.unbenchTopic(), target: .topic(.id(second)))))
        XCTAssertEqual(TopicStore(paths: paths).changeToken(), before, "a card above the line is unbenched already")
        XCTAssertEqual(try failure(service().handle(EnvironmentRequest(.unbenchTopic(), target: .sessionName("missing")))).kind, .sourceUnavailable)

        _ = try change(service().handle(EnvironmentRequest(.benchTopic, target: .sessionName("notes"))))
        XCTAssertEqual(try topicList(line: true), ["First", "Third", "Second", "|"])
        XCTAssertEqual(try boardSessions(), [], "Bench takes the Board Session off the Board")
        let notes = try XCTUnwrap(server.snapshot().windows.first { $0.sessionName == "notes" }, "Bench ended the Session")
        XCTAssertNil(notes.topicID, "the Session goes back to No Topic")
    }

    func testABoardSessionThatGoesIntoATopicLeavesTheBoard() throws {
        try server.run(["new-session", "-d", "-s", "notes", "-c", sessionPath.folder.path])
        try server.run(["new-session", "-d", "-s", "chores", "-c", tools.folder.path])
        try regularTopic("First", using: service())
        try regularTopic("Second", using: service())
        _ = try change(service().handle(EnvironmentRequest(.unbenchTopic(), target: .sessionName("notes"))))
        _ = try change(service().handle(EnvironmentRequest(.unbenchTopic(), target: .sessionName("chores"))))
        XCTAssertEqual(try topicList(), ["First", "Second", "session:notes", "session:chores"])

        let notes = try XCTUnwrap(SessionID(rawValue: try server.snapshot().windows.first { $0.sessionName == "notes" }!.sessionID))
        let created = try change(service().handle(EnvironmentRequest(.move(to: .newTopic(title: "Notes work")), target: .session(notes))))
        XCTAssertTrue(created.created)
        XCTAssertEqual(try topicList(), ["First", "Second", "Notes work", "session:chores"], "the new Topic takes the Board Session's place")

        let chores = try XCTUnwrap(SessionID(rawValue: try server.snapshot().windows.first { $0.sessionName == "chores" }!.sessionID))
        _ = try change(service().handle(EnvironmentRequest(.move(to: .topic(.named("Second"))), target: .session(chores))))
        XCTAssertEqual(try topicList(), ["First", "Second", "Notes work"], "the Topic that the Session moves to keeps its place")
        XCTAssertEqual(try boardSessions(), [], "each Board Session leaves the Board")
    }

    func testKillingABoardSessionOrItsOnlyWindowTakesItOffTheBoard() throws {
        for name in ["notes", "chores"] { try server.run(["new-session", "-d", "-s", name, "-c", sessionPath.folder.path]) }
        for name in ["notes", "chores"] { _ = try change(service().handle(EnvironmentRequest(.unbenchTopic(), target: .sessionName(name)))) }
        XCTAssertEqual(try boardSessions().count, 2)
        _ = try change(service().handle(EnvironmentRequest(.killSession, target: .sessionName("notes"))))
        XCTAssertEqual(try boardSessions().map(\.name), ["chores"], "Kill Session takes the Board Session off the Board")
        let window = try XCTUnwrap(WindowID(rawValue: try server.snapshot().windows.first { $0.sessionName == "chores" }!.id))
        _ = try change(service().handle(EnvironmentRequest(.killWindow, target: .window(window))))
        XCTAssertEqual(try boardSessions(), [], "a kill of the only Window ends the Session, and its Board Session")
    }

    func testABoardSessionCardMoveWritesItsOrder() throws {
        try regularTopic("First", using: service())
        for name in ["notes", "chores"] {
            try server.run(["new-session", "-d", "-s", name, "-c", sessionPath.folder.path])
            _ = try change(service().handle(EnvironmentRequest(.unbenchTopic(), target: .sessionName(name))))
        }
        XCTAssertEqual(try topicList(), ["First", "session:notes", "session:chores"])
        _ = try change(service().handle(EnvironmentRequest(.moveSession(to: .up), target: .sessionName("chores"))))
        XCTAssertEqual(try topicList(), ["First", "session:chores", "session:notes"], "the order is in the Board Sessions, so it survives a restart")
    }

    func testACardThatAnOlderMuxifyKeptInTmuxIsImportedByARequest() throws {
        try regularTopic("First", using: service())
        try server.run(["new-session", "-d", "-s", "notes", "-c", sessionPath.folder.path])
        try server.run(["set-option", "-t", "notes", BoardSession.legacyOption, "5"])
        guard case .snapshot(let shown) = service().handle(EnvironmentRequest(.environmentShow)) else { return XCTFail("no snapshot") }
        let notes = try XCTUnwrap(try server.snapshot().windows.first { $0.sessionName == "notes" })
        XCTAssertEqual(shown.cards.last, .session(notes.sessionID, mark: nil), "the Board Session keeps its card")
        XCTAssertEqual(try boardSessions().count, 1)
        XCTAssertEqual(try boardSessions().first?.id, notes.savedSessionID, "the Session points at its new Board Session")
        XCTAssertEqual(try server.run(["show-options", "-qv", "-t", "notes", BoardSession.legacyOption]).trimmingCharacters(in: .whitespacesAndNewlines), "")
    }

    func testTheImportBeforeARequestIsNotTheRequestsWrite() throws {
        try server.run(["new-session", "-d", "-s", "notes", "-c", sessionPath.folder.path])
        try server.run(["set-option", "-t", "notes", BoardSession.legacyOption, "5"])
        let id = try XCTUnwrap(RequestID("5c1d9e2f-3a4b-4c5d-8e6f-7a8b9c0d1e2f"))
        let pending = PendingRequest(id: id, verb: "topic pin", words: [], callerPane: nil, workingDirectory: "/")
        let requested = EnvironmentService(paths: paths, server: server, request: pending)
        _ = try failure(requested.handle(EnvironmentRequest(.pin, target: .topic(.id("gone")))))
        XCTAssertEqual(try boardSessions().count, 1, "the request imports the Board Session")
        XCTAssertEqual(try RequestLedger(paths: paths).lookup(pending), .new, "a Request that changed nothing is not started")
    }

    func testACommandOnABoardSessionByItsIdTakesItsLiveSessionAndNamesWhyThereIsNone() throws {
        let topic = try regularTopic("First", using: service())
        try server.run(["new-session", "-d", "-s", "notes", "-c", sessionPath.folder.path])
        _ = try change(service().handle(EnvironmentRequest(.unbenchTopic(), target: .sessionName("notes"))))
        let boardSession = try XCTUnwrap(boardSessions().first)
        _ = try change(service().handle(EnvironmentRequest(.renameSession(name: "jots"), target: .boardSession(boardSession.id))))
        XCTAssertEqual(try server.snapshot().windows.first { $0.savedSessionID == boardSession.id }?.sessionName, "jots")

        try server.run(["kill-session", "-t", "=jots"])
        // A Session in an open Topic is never a Board Session, whatever its `@muxify_session_id` says.
        try server.run(["new-session", "-d", "-s", "other", "-c", sessionPath.folder.path])
        try server.run(["set-option", "-t", "=other:", "@muxify_topic", topic])
        try server.run(["set-option", "-t", "=other:", "@muxify_session_id", boardSession.id])
        let dormant = try failure(service().handle(EnvironmentRequest(.renameSession(name: "x"), target: .boardSession(boardSession.id))))
        XCTAssertEqual(dormant.message, TopicRequestError.boardSessionDormant(boardSession.id).description)
        XCTAssertNotNil(try server.snapshot().windows.first { $0.sessionName == "other" }, "the Topic's Session keeps its name")

        _ = try change(service().handle(EnvironmentRequest(.benchTopic, target: .boardSession(boardSession.id))))
        let gone = try failure(service().handle(EnvironmentRequest(.renameSession(name: "x"), target: .boardSession(boardSession.id))))
        XCTAssertEqual(gone.message, "No Board Session has the id \(boardSession.id).")
    }

    func testADormantBoardSessionReopensWithItsWindowsAtItsPlaceAndBenchEndsIt() throws {
        try regularTopic("First", using: service())
        for name in ["notes", "chores"] { try server.run(["new-session", "-d", "-s", name, "-c", sessionPath.folder.path]) }
        try server.run(["new-window", "-d", "-t", "notes:", "-n", "logs", "-c", tools.folder.path])
        for name in ["notes", "chores"] { _ = try change(service().handle(EnvironmentRequest(.unbenchTopic(), target: .sessionName(name)))) }
        let boardSession = try XCTUnwrap(try boardSessions().first { $0.name == "notes" })
        // The Session ends with no Muxify to see it, as when tmux stops: its Board Session stays, Dormant.
        try server.run(["kill-session", "-t", "notes"])
        guard case .snapshot(let dormant) = service().handle(EnvironmentRequest(.environmentShow)) else { return XCTFail("no snapshot") }
        let chores = try XCTUnwrap(try server.snapshot().windows.first { $0.sessionName == "chores" }?.sessionID)
        guard case .benchLine(let places, _) = dormant.unpinned else { return XCTFail("no Bench line form") }
        XCTAssertEqual(Array(places.suffix(2)), [.dormantSession(id: boardSession.id, name: "notes"), .session(chores, mark: nil)],
                       "the Dormant card keeps its place")

        let reopened = try change(service().handle(EnvironmentRequest(.reopen, target: .boardSession(boardSession.id))))
        let session = try XCTUnwrap(reopened.session?.rawValue)
        let windows = try server.snapshot().windows.filter { $0.sessionID == session }
        XCTAssertEqual(windows.map(\.name), [windows.first?.name ?? "", "logs"], "Reopen creates its Windows")
        XCTAssertEqual(windows.first?.sessionName, "notes")
        XCTAssertEqual(windows.first?.savedSessionID, boardSession.id, "the new Session points at the same Board Session")
        XCTAssertEqual(try topicList(), ["First", "session:notes", "session:chores"], "the card is live again, at its place")

        try server.run(["kill-session", "-t", session])
        _ = try change(service().handle(EnvironmentRequest(.moveSession(to: .down), target: .boardSession(boardSession.id))))
        XCTAssertEqual(try topicList(), ["First", "session:chores", "session:notes"], "a Dormant card moves too")
        _ = try change(service().handle(EnvironmentRequest(.benchTopic, target: .boardSession(boardSession.id))))
        XCTAssertEqual(try topicList(), ["First", "session:chores"], "Bench takes a Dormant Board Session off the Board")
        XCTAssertEqual(try failure(service().handle(EnvironmentRequest(.reopen, target: .boardSession(boardSession.id)))).kind, .sourceUnavailable)
    }

    func testADormantBoardSessionStartsFreshWithOneWindowAtItsPlaceAndALiveOneDoesNotChange() throws {
        try regularTopic("First", using: service())
        for name in ["notes", "chores"] { try server.run(["new-session", "-d", "-s", name, "-c", sessionPath.folder.path]) }
        try server.run(["new-window", "-d", "-t", "notes:", "-n", "logs", "-c", tools.folder.path])
        for name in ["notes", "chores"] { _ = try change(service().handle(EnvironmentRequest(.unbenchTopic(), target: .sessionName(name)))) }
        let boardSession = try XCTUnwrap(try boardSessions().first { $0.name == "notes" })
        try server.run(["kill-session", "-t", "notes"])

        // The Reopen choice page of the Dormant Board Session shows a column for each choice, and creates nothing.
        let dormant = try XCTUnwrap(try boardSessions().first { $0.id == boardSession.id })
        let left = try server.snapshot().windows
        XCTAssertTrue(try TopicReopening.Session(boardSession: dormant, windows: left, choice: .reopen).windows.map(\.name).contains("logs"),
                      "the Reopen column does not list the remembered Windows")
        XCTAssertEqual(try TopicReopening.Session(boardSession: dormant, windows: left, choice: .startFresh).windows.map(\.name), ["shell"],
                       "the Start Fresh column lists other Windows than its one shell Window")
        XCTAssertFalse(try server.snapshot().windows.contains { $0.sessionName == "notes" }, "showing the choice created the Session")

        let fresh = try change(service().handle(EnvironmentRequest(.startFresh, target: .boardSession(boardSession.id))))
        let session = try XCTUnwrap(fresh.session?.rawValue)
        let windows = try server.snapshot().windows.filter { $0.sessionID == session }
        XCTAssertEqual(windows.count, 1, "Start Fresh creates one shell Window, not the remembered logs Window")
        XCTAssertEqual(windows.first?.sessionName, "notes")
        XCTAssertEqual(windows.first?.sessionPath, sessionPath.folder.path, "in the folder that the Board Session remembers")
        XCTAssertEqual(windows.first?.savedSessionID, boardSession.id, "the new Session points at the same Board Session")
        XCTAssertEqual(try topicList(), ["First", "session:notes", "session:chores"], "the card is live again, at its place")

        let live = try failure(service().handle(EnvironmentRequest(.startFresh, target: .boardSession(boardSession.id))))
        XCTAssertEqual(live.message, TopicRequestError.boardSessionLive(boardSession.id).description)
        XCTAssertEqual(live.kind, .topicUnavailable, "as Start Fresh of a live Topic fails")
        XCTAssertEqual(try server.snapshot().windows.filter { $0.savedSessionID == boardSession.id }.map(\.sessionID), [session],
                       "the live Board Session does not change")
    }

    func testANewTopicFromTheLastWindowOrPaneOfABoardSessionTakesItsPlace() throws {
        for name in ["notes", "chores", "misc"] { try server.run(["new-session", "-d", "-s", name, "-c", sessionPath.folder.path]) }
        try regularTopic("First", using: service())
        for name in ["notes", "chores", "misc"] { _ = try change(service().handle(EnvironmentRequest(.unbenchTopic(), target: .sessionName(name)))) }
        XCTAssertEqual(try topicList(), ["First", "session:notes", "session:chores", "session:misc"])

        let window = try XCTUnwrap(WindowID(rawValue: try server.snapshot().windows.first { $0.sessionName == "chores" }!.id))
        _ = try change(service().handle(EnvironmentRequest(.move(to: .newTopic(title: "Window")), target: .window(window))))
        XCTAssertEqual(try topicList(), ["First", "session:notes", "Window", "session:misc"], "the new Topic takes the place of the ended Board Session")

        let pane = try XCTUnwrap(PaneID(rawValue: try server.run(["display", "-p", "-t", "notes", "#{pane_id}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        _ = try change(service().handle(EnvironmentRequest(.move(to: .newTopic(title: "Pane")), target: .pane(pane))))
        XCTAssertEqual(try topicList(), ["First", "Pane", "Window", "session:misc"], "the last Pane takes the place too")

        let misc = try sessionID("misc")
        let session = try XCTUnwrap(change(service().handle(EnvironmentRequest(.move(to: .newTopic(title: "Session")),
                                                                                 target: .session(misc)))).topicID)
        XCTAssertEqual(try topicList(), ["First", "Pane", "Window", "Session"], "a whole Session takes the place too")
        XCTAssertEqual(try boardSessions(), [], "each new Topic ended its Board Session")
        XCTAssertEqual(try server.snapshot().windows.filter { $0.topicID == session }.map(\.sessionID), [misc.rawValue],
                       "the Session is in the new Topic")
    }

    func testANewTopicFromOneOfTwoWindowsOfABoardSessionGoesDirectlyAboveTheLine() throws {
        for name in ["notes", "chores", "misc"] { try server.run(["new-session", "-d", "-s", name, "-c", sessionPath.folder.path]) }
        try server.run(["new-window", "-d", "-t", "chores:"])
        try regularTopic("First", using: service())
        for name in ["notes", "chores", "misc"] { _ = try change(service().handle(EnvironmentRequest(.unbenchTopic(), target: .sessionName(name)))) }

        let window = try XCTUnwrap(WindowID(rawValue: try server.snapshot().windows.first { $0.sessionName == "chores" }!.id))
        _ = try change(service().handle(EnvironmentRequest(.move(to: .newTopic(title: "Window")), target: .window(window))))
        XCTAssertEqual(try topicList(line: true), ["First", "session:notes", "session:chores", "session:misc", "Window", "|"],
                       "the Board Session stays, so it keeps its place")
    }

    func testAReturningTopicComesBackFirstBelowTheLineAndSavesNormalizedBoardSessionRanks() throws {
        let service = service()
        try regularTopic("First", using: service)
        let returning = try regularTopic("Returning", using: service)
        XCTAssertEqual(try topicList(line: true), ["First", "Returning", "|"])
        try server.run(["new-session", "-d", "-s", "notes", "-c", sessionPath.folder.path])
        _ = try change(service.handle(EnvironmentRequest(.unbenchTopic(), target: .sessionName("notes"))))
        try TopicStore(paths: paths).write { try $0.update(returning) { $0.settledAt = "2026-10-01T00:00:00Z" } }
        _ = try change(service.handle(EnvironmentRequest(.reopen, target: .topic(.id(returning)))))
        XCTAssertEqual(try topicList(line: true), ["First", "session:notes", "|", "Returning"])
        let notes = try XCTUnwrap(boardSessions().first).id
        _ = try change(service.handle(EnvironmentRequest(.moveCard(.after(.boardSession(notes))), target: .topic(.named("First")))))
        XCTAssertEqual(try topicList(line: true), ["session:notes", "First", "|", "Returning"])
        try TopicStore(paths: paths).write { try $0.update(returning) { $0.settledAt = "2026-10-01T00:00:00Z" } }
        _ = try change(service.handle(EnvironmentRequest(.startFresh, target: .topic(.id(returning)))))
        XCTAssertEqual(try topicList(line: true), ["session:notes", "First", "|", "Returning"])
    }

    func testANewTopicGoesDirectlyAboveTheLineAndAReturningTopicGoesToTheTopOfTheBench() throws {
        let service = service()
        func settle(_ title: String) throws -> String {
            let id = try XCTUnwrap(records().first { $0.title == title }).id
            try TopicStore(paths: paths).write { try $0.update(id) { $0.settledAt = "2026-10-01T00:00:00Z" } }
            return id
        }
        for title in ["First", "Second", "Third", "Fourth"] { try regularTopic(title, using: service) }
        _ = try change(service.handle(EnvironmentRequest(.chooseUnbenched([.topic(.named("First")), .topic(.named("Second"))]))))
        XCTAssertEqual(try topicList(line: true), ["First", "Second", "|", "Third", "Fourth"])
        _ = try change(service.handle(EnvironmentRequest(.reopen, target: .topic(.id(settle("Second"))))))
        XCTAssertEqual(try topicList(line: true), ["First", "|", "Second", "Third", "Fourth"], "Reopen")
        _ = try change(service.handle(EnvironmentRequest(.startFresh, target: .topic(.id(settle("Third"))))))
        XCTAssertEqual(try topicList(line: true), ["First", "|", "Third", "Second", "Fourth"], "Start Fresh")

        _ = try change(service.handle(EnvironmentRequest(.create(title: "Fifth"))))
        _ = try change(service.handle(EnvironmentRequest(.create(title: "Sixth"))))
        XCTAssertEqual(try topicList(line: true), ["First", "Fifth", "Sixth", "|", "Third", "Second", "Fourth"],
                       "a new Topic goes directly above the line")
    }

    func testChooseUnbenchedPutsTheChosenCardsAboveTheLineInThatOrder() throws {
        let service = service()
        for title in ["A", "B", "C", "D", "Pinned"] { try regularTopic(title, using: service) }
        _ = try change(service.handle(EnvironmentRequest(.pin, target: .topic(.named("Pinned")))))
        try server.run(["new-session", "-d", "-s", "notes", "-c", sessionPath.folder.path])
        _ = try change(service.handle(EnvironmentRequest(.unbenchTopic(), target: .sessionName("notes"))))
        let notes = try sessionID("notes")
        XCTAssertEqual(try topicList(line: true), ["Pinned", "A", "B", "C", "D", "session:notes", "|"])

        _ = try change(service.handle(EnvironmentRequest(.chooseUnbenched([.topic(.named("C")), .topic(.named("A"))]))))
        XCTAssertEqual(try topicList(line: true), ["Pinned", "C", "A", "|", "B", "D"], "a Board Session that is not chosen leaves the Board")
        XCTAssertEqual(try boardSessions(), [])
        XCTAssertTrue(try server.snapshot().windows.contains { $0.sessionName == "notes" }, "its Session stays, in No Topic")

        let refused: [([BoardCardRef], TopicFailure.Kind)] = [
            ([.topic(.named("A")), .topic(.named("Pinned"))], .cardPinned),
            ([.topic(.named("A")), .topic(.named("A"))], .unsupported),
            ([.topic(.named("Missing"))], .topicUnavailable),
            ([], .unsupported),
        ]
        for (cards, kind) in refused {
            let refusal = try failure(service.handle(EnvironmentRequest(.chooseUnbenched(cards))))
            XCTAssertEqual(refusal.kind, kind, "\(cards)")
            XCTAssertEqual(refusal.phase, .nothingChanged)
        }
        XCTAssertEqual(try topicList(line: true), ["Pinned", "C", "A", "|", "B", "D"])

        _ = try change(service.handle(EnvironmentRequest(.unbenchTopic(), target: .sessionName("notes"))))
        _ = try change(service.handle(EnvironmentRequest(.chooseUnbenched([.liveSession(notes), .topic(.named("B"))]))))
        XCTAssertEqual(try topicList(line: true), ["Pinned", "session:notes", "B", "|", "C", "A", "D"])
    }

    func testReplaceFromBenchPutsTheBenchedCardInThePlaceAndTheReplacedOneAtTheEndOfTheList() throws {
        let service = service()
        for title in ["A", "B", "C", "D"] { try regularTopic(title, using: service) }
        _ = try change(service.handle(EnvironmentRequest(.chooseUnbenched([.topic(.named("A")), .topic(.named("B"))]))))
        try server.run(["new-session", "-d", "-s", "notes", "-c", sessionPath.folder.path])
        _ = try change(service.handle(EnvironmentRequest(.unbenchTopic(), target: .sessionName("notes"))))
        XCTAssertEqual(try topicList(line: true), ["A", "B", "session:notes", "|", "C", "D"])

        let came = try change(service.handle(EnvironmentRequest(.replaceFromBench(with: .topic(.named("C"))), target: .sessionName("notes"))))
        XCTAssertEqual(came.topicID, try records().first { $0.title == "C" }?.id)
        XCTAssertEqual(try topicList(line: true), ["A", "B", "C", "|", "D"], "the Board Session leaves the Board, at the end of the list")
        XCTAssertEqual(try boardSessions(), [])

        _ = try change(service.handle(EnvironmentRequest(.replaceFromBench(with: .topic(.named("D"))), target: .topic(.named("A")))))
        XCTAssertEqual(try topicList(line: true), ["D", "B", "C", "|", "A"])

        let refused: [(EnvironmentTarget, BoardCardRef, TopicFailure.Kind)] = [
            (.topic(.named("A")), .topic(.named("B")), .cardNotAboveLine),
            (.topic(.named("D")), .topic(.named("B")), .cardNotBelowLine),
        ]
        for (target, benched, kind) in refused {
            let refusal = try failure(service.handle(EnvironmentRequest(.replaceFromBench(with: benched), target: target)))
            XCTAssertEqual(refusal.kind, kind, "\(target) with \(benched)")
            XCTAssertEqual(refusal.phase, .nothingChanged)
        }
        XCTAssertEqual(try topicList(line: true), ["D", "B", "C", "|", "A"])
    }

    func testAMoveNextToACardAcrossTheLinePutsTheCardThereAndTheLineStays() throws {
        let service = service()
        for title in ["A", "B", "C", "D", "E", "F", "Pinned"] { try regularTopic(title, using: service) }
        _ = try change(service.handle(EnvironmentRequest(.pin, target: .topic(.named("Pinned")))))
        _ = try change(service.handle(EnvironmentRequest(.chooseUnbenched([.topic(.named("A")), .topic(.named("B"))]))))
        try server.run(["new-session", "-d", "-s", "notes", "-c", sessionPath.folder.path])
        _ = try change(service.handle(EnvironmentRequest(.unbenchTopic(), target: .sessionName("notes"))))
        let notes = try sessionID("notes")
        XCTAssertEqual(try topicList(line: true), ["Pinned", "A", "B", "session:notes", "|", "C", "D", "E", "F"])

        _ = try change(service.handle(EnvironmentRequest(.moveCard(.before(.topic(.named("A")))), target: .topic(.named("E")))))
        XCTAssertEqual(try topicList(line: true), ["Pinned", "E", "A", "B", "session:notes", "|", "C", "D", "F"],
                       "a card deep in the Bench goes before a shown card, and one more card shows")

        let moved = try change(service.handle(EnvironmentRequest(.moveCard(.after(.topic(.named("D")))), target: .sessionName("notes"))))
        XCTAssertEqual(moved.session, notes)
        XCTAssertEqual(try topicList(line: true), ["Pinned", "E", "A", "B", "|", "C", "D", "F"],
                       "a Board Session that goes below the line leaves the Board")
        _ = try change(service.handle(EnvironmentRequest(.unbenchTopic(), target: .sessionName("notes"))))

        _ = try change(service.handle(EnvironmentRequest(.moveCard(.after(.topic(.named("C")))), target: .topic(.named("A")))))
        XCTAssertEqual(try topicList(line: true), ["Pinned", "E", "B", "session:notes", "|", "C", "A", "D", "F"],
                       "a shown card goes after a Benched card, and one card fewer shows")

        let refusal = try failure(service.handle(EnvironmentRequest(.moveCard(.after(.topic(.named("Missing")))), target: .topic(.named("E")))))
        XCTAssertEqual(refusal.kind, .topicUnavailable)
        XCTAssertEqual(refusal.phase, .nothingChanged)
        XCTAssertEqual(try topicList(line: true), ["Pinned", "E", "B", "session:notes", "|", "C", "A", "D", "F"])
    }

    func testUnbenchPutsABenchedTopicLastAboveTheLineAndBenchTopicPutsItFirstBelowIt() throws {
        let service = service()
        for title in ["A", "B", "C", "D"] { try regularTopic(title, using: service) }
        _ = try change(service.handle(EnvironmentRequest(.chooseUnbenched([.topic(.named("A")), .topic(.named("B"))]))))
        XCTAssertEqual(try topicList(line: true), ["A", "B", "|", "C", "D"])

        let made = try change(service.handle(EnvironmentRequest(.unbenchTopic(), target: .topic(.named("D")))))
        XCTAssertEqual(made.topicID, try records().first { $0.title == "D" }?.id)
        XCTAssertEqual(try topicList(line: true), ["A", "B", "D", "|", "C"], "no other card moves")
        let observer = TopicStore(paths: paths)
        let token = observer.changeToken()
        _ = try change(service.handle(EnvironmentRequest(.unbenchTopic(), target: .topic(.named("D")))))
        XCTAssertEqual(observer.changeToken(), token, "a card above the line that is unbenched again does not change")

        _ = try change(service.handle(EnvironmentRequest(.benchTopic, target: .topic(.named("A")))))
        XCTAssertEqual(try topicList(line: true), ["B", "D", "|", "A", "C"], "Bench puts the card first below the line")

        let refusal = try failure(service.handle(EnvironmentRequest(.benchTopic, target: .topic(.named("C")))))
        XCTAssertEqual(refusal.kind, .cardNotAboveLine)
        XCTAssertEqual(refusal.phase, .nothingChanged)
    }

    func testCreateUnbenchAndUnpinGoAfterTheKeyThatTheRequestGives() throws {
        let service = service()
        for title in ["A", "B", "C"] { try regularTopic(title, using: service) }
        _ = try change(service.handle(EnvironmentRequest(.chooseUnbenched([.topic(.named("A"))]))))
        XCTAssertEqual(try topicList(line: true), ["A", "|", "B", "C"])
        func key(_ title: String) throws -> SortKey { try XCTUnwrap(records().first { $0.title == title }?.sortKey) }

        let shared = try XCTUnwrap(SortKey("zz"))
        _ = try change(service.handle(EnvironmentRequest(.create(title: "New", after: shared))))
        XCTAssertEqual(try topicList(line: true), ["A", "New", "|", "B", "C"])
        XCTAssertTrue(shared < (try key("New")))

        let later = try XCTUnwrap(SortKey("zzz"))
        _ = try change(service.handle(EnvironmentRequest(.unbenchTopic(after: later), target: .topic(.named("C")))))
        XCTAssertEqual(try topicList(line: true), ["A", "New", "C", "|", "B"])
        XCTAssertTrue(later < (try key("C")))

        let last = try XCTUnwrap(SortKey("zzzz"))
        _ = try change(service.handle(EnvironmentRequest(.pin, target: .topic(.named("A")))))
        _ = try change(service.handle(EnvironmentRequest(.unpin(after: last), target: .topic(.named("A")))))
        XCTAssertEqual(try topicList(line: true), ["New", "C", "A", "|", "B"])
        XCTAssertTrue(last < (try key("A")))
    }

    private func move(_ direction: CardMove, _ title: String, using service: EnvironmentService) -> EnvironmentResponse {
        service.handle(EnvironmentRequest(.moveCard(direction), target: .topic(.named(title))))
    }

    func testMoveAppliesTheStepOfTheCardAndARefusedStepChangesNothing() throws {
        let service = service()
        for title in ["A", "B", "C"] { try regularTopic(title, using: service) }
        _ = try change(service.handle(EnvironmentRequest(.chooseUnbenched([.topic(.named("A")), .topic(.named("B"))]))))
        try server.run(["new-session", "-d", "-s", "notes", "-c", sessionPath.folder.path])
        _ = try change(service.handle(EnvironmentRequest(.unbenchTopic(), target: .sessionName("notes"))))
        XCTAssertEqual(try topicList(line: true), ["A", "B", "session:notes", "|", "C"])

        let refused: [(CardMove, EnvironmentTarget, TopicFailure.Kind)] = [
            (.up, .topic(.named("A")), .cardAtEnd),
            (.down, .topic(.named("C")), .cardAtEnd),
        ]
        for (direction, target, kind) in refused {
            let refusal = try failure(service.handle(EnvironmentRequest(.moveCard(direction), target: target)))
            XCTAssertEqual(refusal.kind, kind, "\(direction) \(target)")
            XCTAssertEqual(refusal.phase, .nothingChanged)
        }
        XCTAssertEqual(try topicList(line: true), ["A", "B", "session:notes", "|", "C"], "a refused step changes nothing")

        _ = try change(move(.up, "C", using: service))
        XCTAssertEqual(try topicList(line: true), ["A", "B", "session:notes", "C", "|"], "Up from the first card below the line moves it across")
        _ = try change(move(.down, "C", using: service))
        XCTAssertEqual(try topicList(line: true), ["A", "B", "session:notes", "|", "C"], "Down from the last card above the line moves it across")
        _ = try change(move(.down, "B", using: service))
        XCTAssertEqual(try topicList(line: true), ["A", "session:notes", "B", "|", "C"])

        _ = try change(service.handle(EnvironmentRequest(.moveCard(.down), target: .sessionName("notes"))))
        XCTAssertEqual(try topicList(line: true), ["A", "B", "session:notes", "|", "C"])
        _ = try change(service.handle(EnvironmentRequest(.moveCard(.down), target: .sessionName("notes"))))
        XCTAssertEqual(try topicList(line: true), ["A", "B", "|", "C"], "Down from the last card above the line takes a Board Session off the Board")
        XCTAssertEqual(try boardSessions(), [])
        XCTAssertTrue(try server.snapshot().windows.contains { $0.sessionName == "notes" }, "its Session stays, in No Topic")
    }

    func testMoveUpOnASessionWithNoCardAddsItDirectlyAboveTheLineAndDownRefuses() throws {
        let service = service()
        for title in ["A", "B", "C"] { try regularTopic(title, using: service) }
        try server.run(["new-session", "-d", "-s", "notes", "-c", sessionPath.folder.path])
        let notes = EnvironmentRequest(.moveCard(.down), target: .sessionName("notes"))
        let down = try failure(service.handle(notes))
        XCTAssertEqual(down.kind, .cardHidden)
        XCTAssertTrue(down.message.contains("Add it to the Board first: muxify topic unbench --session"), down.message)

        XCTAssertEqual(try boardSessions(), [])
        _ = try change(service.handle(EnvironmentRequest(.moveSession(to: .up), target: .sessionName("notes"))))
        XCTAssertEqual(try topicList(line: true), ["A", "B", "C", "session:notes", "|"])
        XCTAssertEqual(try boardSessions().count, 1)
    }

    func testPinTakesACardAboveEverythingAndUnpinPutsItLastAboveTheLine() throws {
        let service = service()
        for title in ["A", "B", "C", "D"] { try regularTopic(title, using: service) }
        _ = try change(service.handle(EnvironmentRequest(.chooseUnbenched([.topic(.named("A")), .topic(.named("B"))]))))
        XCTAssertEqual(try topicList(line: true), ["A", "B", "|", "C", "D"])

        _ = try change(service.handle(EnvironmentRequest(.pin, target: .topic(.named("A")))))
        XCTAssertEqual(try topicList(line: true), ["A", "B", "|", "C", "D"], "the Pinned card is the first of the list")
        _ = try change(service.handle(EnvironmentRequest(.pin, target: .topic(.named("D")))))
        XCTAssertEqual(try topicList(line: true), ["A", "D", "B", "|", "C"], "Pin takes a card from below the line too")
        XCTAssertEqual(Set(try records().filter(\.isPinned).compactMap(\.title)), ["A", "D"], "the record saves the Pin")
        _ = try change(service.handle(EnvironmentRequest(.unpin(), target: .topic(.named("A")))))
        XCTAssertEqual(try topicList(line: true), ["D", "B", "A", "|", "C"], "Unpin puts the Topic last above the line")
    }

    func testPinAndUnpinOfABoardSessionByItsIdAndByItsSession() throws {
        let service = service()
        try regularTopic("First", using: service)
        for name in ["notes", "scratch"] {
            try server.run(["new-session", "-d", "-s", name, "-c", sessionPath.folder.path])
            _ = try change(service.handle(EnvironmentRequest(.unbenchTopic(), target: .sessionName(name))))
        }
        XCTAssertEqual(try topicList(line: true), ["First", "session:notes", "session:scratch", "|"])
        let notes = try XCTUnwrap(TopicStore(paths: paths).read().boardSessions.first { $0.name == "notes" }).id

        _ = try change(service.handle(EnvironmentRequest(.pin, target: .boardSession(notes))))
        XCTAssertEqual(try topicList(line: true), ["session:notes", "First", "session:scratch", "|"])
        _ = try change(service.handle(EnvironmentRequest(.pin, target: .sessionName("scratch"))))
        XCTAssertEqual(try topicList(line: true), ["session:notes", "session:scratch", "First", "|"], "Pin goes last among the Pinned cards")
        XCTAssertEqual(try TopicStore(paths: paths).read().boardSessions.filter(\.isPinned).count, 2)
        XCTAssertEqual(try failure(service.handle(EnvironmentRequest(.benchTopic, target: .boardSession(notes)))).phase, .nothingChanged,
                       "a Pinned card is neither above nor below the line, so Bench does not take it")

        _ = try change(service.handle(EnvironmentRequest(.unpin(), target: .boardSession(notes))))
        XCTAssertEqual(try topicList(line: true), ["session:scratch", "First", "session:notes", "|"], "Unpin puts the card last above the line")
        let observer = TopicStore(paths: paths)
        let token = observer.changeToken()
        _ = try change(service.handle(EnvironmentRequest(.unpin(), target: .boardSession(notes))))
        XCTAssertEqual(observer.changeToken(), token, "a second Unpin changes nothing")
    }

    func testUnpinOfADormantBoardSessionPutsItLastAboveTheLine() throws {
        let service = service()
        try regularTopic("First", using: service)
        for name in ["notes", "later"] {
            try server.run(["new-session", "-d", "-s", name, "-c", sessionPath.folder.path])
            _ = try change(service.handle(EnvironmentRequest(.unbenchTopic(), target: .sessionName(name))))
        }
        let notes = try XCTUnwrap(boardSessions().first { $0.name == "notes" }).id
        _ = try change(service.handle(EnvironmentRequest(.pin, target: .boardSession(notes))))
        try server.run(["kill-session", "-t", "=notes"])
        XCTAssertEqual(try topicList(line: true), ["session:notes", "First", "session:later", "|"], "the Dormant card stays among the Pinned cards")

        _ = try change(service.handle(EnvironmentRequest(.unpin(), target: .boardSession(notes))))
        XCTAssertEqual(try topicList(line: true), ["First", "session:later", "session:notes", "|"], "Unpin puts the Dormant card last above the line")
        XCTAssertEqual(try boardSessions().first { $0.id == notes }?.isPinned, false, "Unpin did not clear the Pin")
    }
}

/// Sessions, Windows and Panes moved into, out of and among Topics.
final class TopicServiceSessionTests: TopicServiceTestCase {
    func testMoveTakesAWholeSessionIntoTheTopicThatARefNames() throws {
        try server.run(["new-session", "-d", "-s", "loose", "-c", sessionPath.folder.path])
        let topic = try XCTUnwrap(change(service().handle(EnvironmentRequest(.create(title: "Release")))).topicID)
        let loose = try XCTUnwrap(try server.snapshot().windows.first { $0.sessionName == "loose" })
        let moved = try change(service().handle(EnvironmentRequest(.move(to: .topic(.named("Release"))),
                                                             target: .session(SessionID(rawValue: loose.sessionID)!))))
        XCTAssertEqual(moved.shown, .window(WindowID(rawValue: loose.id)!))
        let window = try XCTUnwrap(try server.snapshot().windows.first { $0.id == loose.id })
        XCTAssertEqual(window.topicID, topic)
        XCTAssertEqual(window.sessionName, "loose/release")
        let again = try change(service().handle(EnvironmentRequest(.move(to: .topic(.id(topic))), target: .session(SessionID(rawValue: loose.sessionID)!))))
        XCTAssertNil(again.topicID, "a second move changes nothing")
    }

    func testMovingASessionKeepsTheTopicsSessionsInThatOrderAndSortingByCreationLetsThemGo() throws {
        let id = try twoSessionPathTopic("Order")
        let live = try server.snapshot().windows.filter { $0.topicID == id }
        let game = try XCTUnwrap(live.first { $0.sessionName == "game/order" }), tools = try XCTUnwrap(live.first { $0.sessionName == "tools/order" })
        let paths = { try XCTUnwrap(self.records().first { $0.id == id }).sessions.compactMap { $0["directory"]?.string }.map(Folder.local) }
        // The Session line offers Sort Sessions by Creation only while the record keeps a manual order.
        XCTAssertEqual(try records().first { $0.id == id }?.hasManualSessionOrder, false, "a new Topic is in creation order")
        _ = try change(service().handle(EnvironmentRequest(.moveSession(to: .before(SessionID(rawValue: game.sessionID)!)),
                                                     target: .session(SessionID(rawValue: tools.sessionID)!))))
        XCTAssertEqual(try paths(), [tools.sessionPath, game.sessionPath].map(Folder.local))
        XCTAssertEqual(try records().first { $0.id == id }?.hasManualSessionOrder, true)

        _ = try change(service().handle(EnvironmentRequest(.sortSessions, target: .topic(.id(id)))))
        XCTAssertEqual(try records().first { $0.id == id }?.hasManualSessionOrder, false)
        let missing = try failure(service().handle(EnvironmentRequest(.moveSession(to: .after(SessionID(rawValue: "$999")!)),
                                                                target: .session(SessionID(rawValue: tools.sessionID)!))))
        XCTAssertEqual(missing.kind, .sourceUnavailable)
        XCTAssertEqual(missing.phase, .nothingChanged)
    }

    func testSessionMoveUpAndDownStepsAmongTheTopicsSessionsAndMovesABoardSessionsCard() throws {
        let id = try twoSessionPathTopic("Steps")
        let live = try server.snapshot().windows.filter { $0.topicID == id }
        let game = try XCTUnwrap(live.first { $0.sessionName == "game/steps" }), tools = try XCTUnwrap(live.first { $0.sessionName == "tools/steps" })
        let paths = { try XCTUnwrap(self.records().first { $0.id == id }).sessions.compactMap { $0["directory"]?.string }.map(Folder.local) }
        func step(_ placement: TopicSessionPlacement, _ target: EnvironmentTarget) -> EnvironmentResponse {
            service().handle(EnvironmentRequest(.moveSession(to: placement), target: target))
        }
        XCTAssertEqual(try paths(), [game.sessionPath, tools.sessionPath].map(Folder.local))

        _ = try change(step(.up, .sessionName("tools/steps")))
        XCTAssertEqual(try paths(), [tools.sessionPath, game.sessionPath].map(Folder.local))
        XCTAssertEqual(try records().first { $0.id == id }?.hasManualSessionOrder, true)
        for (placement, name) in [(TopicSessionPlacement.up, "tools/steps"), (.down, "game/steps")] {
            let atEnd = try failure(step(placement, .sessionName(name)))
            XCTAssertEqual(atEnd.kind, .sessionAtEnd, name)
            XCTAssertEqual(atEnd.phase, .nothingChanged)
            XCTAssertTrue(atEnd.message.hasPrefix("The Session \(name) is the \(placement == .up ? "first" : "last") Session of the Topic Steps."), atEnd.message)
        }
        XCTAssertEqual(try paths(), [tools.sessionPath, game.sessionPath].map(Folder.local), "a failed step changes nothing")

        try server.run(["new-session", "-d", "-s", "notes", "-c", sessionPath.folder.path])
        _ = try change(service().handle(EnvironmentRequest(.unbenchTopic(), target: .sessionName("notes"))))
        try server.run(["new-session", "-d", "-s", "chores", "-c", sessionPath.folder.path])
        _ = try change(service().handle(EnvironmentRequest(.unbenchTopic(), target: .sessionName("chores"))))
        XCTAssertEqual(try topicList(), ["Steps", "session:notes", "session:chores"])
        let chores = try XCTUnwrap(try server.snapshot().windows.first { $0.sessionName == "chores" }?.sessionID)
        XCTAssertEqual(try change(step(.up, .sessionName("chores"))).session, SessionID(rawValue: chores))
        XCTAssertEqual(try topicList(), ["Steps", "session:chores", "session:notes"], "a Board Session's card steps among the cards")
        _ = try change(step(.up, .sessionName("chores")))
        XCTAssertEqual(try topicList(), ["session:chores", "Steps", "session:notes"], "and past a Topic")
    }

    func testNewTopicFromPaneMovesThePanesWindowIntoANewUntitledTopic() throws {
        try server.run(["new-session", "-d", "-s", "loose", "-c", sessionPath.folder.path])
        let windowID = try server.run(["new-window", "-d", "-P", "-F", "#{window_id}", "-t", "=loose:", "-c", sessionPath.folder.path])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let paneID = try server.run(["display-message", "-p", "-t", windowID, "#{pane_id}"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let moved = try change(service().handle(EnvironmentRequest(.move(to: .newTopic(title: "")), target: .pane(try XCTUnwrap(PaneID(rawValue: paneID))))))
        let record = try XCTUnwrap(records().first)
        XCTAssertEqual(moved.topicID, record.id)
        XCTAssertTrue(moved.created)
        XCTAssertNil(record.title)
        XCTAssertEqual(record.sessions.first?["directory"]?.string.map(Folder.local), sessionPath.folder)
        XCTAssertEqual(moved.shown, WindowID(rawValue: windowID).map { .window($0) })
        let topicWindows = try server.snapshot().windows.filter { $0.topicID == record.id }
        XCTAssertEqual(topicWindows.map(\.id), [windowID], "the new Session holds only the moved Window")
        XCTAssertEqual(topicWindows.first?.sessionName, "loose/" + (record.slug ?? ""))
        XCTAssertEqual(try server.snapshot().windows.filter { $0.sessionName == "loose" }.count, 1, "the other Window stays")
    }

    func testMovePaneToExistingOrNewTopicKeepsItsProcessAndOtherPanes() throws {
        for existing in [false, true] {
            for split in [false, true] {
                let suffix = "\(existing)-\(split)"
                try server.run(["new-session", "-d", "-s", "source-" + suffix, "-c", sessionPath.folder.path])
                let source = try XCTUnwrap(try server.snapshot().windows.first { $0.sessionName == "source-" + suffix })
                let pane: String
                if split {
                    pane = try server.run(["split-window", "-d", "-P", "-F", "#{pane_id}", "-t", source.id])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    pane = try server.run(["display-message", "-p", "-t", source.id, "#{pane_id}"])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
                let process = try server.run(["display-message", "-p", "-t", pane, "#{pane_pid}"])
                let destination: TopicDestination
                var expectedTopic: String?
                var previousWindow: String?
                if existing {
                    expectedTopic = try topicWithSession(suffix, at: sessionPath.folder.path, using: service())
                    previousWindow = try server.snapshot().windows.first { $0.topicID == expectedTopic }?.id
                    destination = .topic(.id(expectedTopic!))
                } else {
                    destination = .newTopic(title: suffix)
                }
                try assertThrowawayServer()
                let moved = try change(service().handle(EnvironmentRequest(.move(to: destination), target: .pane(try XCTUnwrap(PaneID(rawValue: pane))))))
                let result = try server.snapshot()
                let movedPane = try XCTUnwrap(result.panes.first { $0.id == pane })
                let movedWindow = try XCTUnwrap(result.windows.first { $0.id == movedPane.windowID })
                XCTAssertEqual(moved.shown, .window(try XCTUnwrap(WindowID(rawValue: movedWindow.id))))
                XCTAssertEqual(movedWindow.topicID, expectedTopic ?? moved.topicID)
                XCTAssertEqual(movedWindow.paneCount, 1)
                XCTAssertEqual(try server.run(["display-message", "-p", "-t", pane, "#{pane_pid}"]), process)
                if split {
                    XCTAssertNotEqual(movedWindow.id, source.id)
                    XCTAssertEqual(result.windows.first { $0.id == source.id }?.paneCount, 1)
                } else {
                    XCTAssertEqual(movedWindow.id, source.id)
                }
                if let previousWindow {
                    XCTAssertTrue(result.windows.contains { $0.id == previousWindow })
                    XCTAssertEqual(result.windows.filter { $0.topicID == expectedTopic }.count, 2)
                }
            }
        }
    }

    func testMoveToANewTopicAcceptsATitleAndKeepsThePane() throws {
        let pane = try server.run(["display-message", "-p", "-t", "=main:", "#{pane_id}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try assertThrowawayServer()
        let moved = try change(service().handle(EnvironmentRequest(.move(to: .newTopic(title: " Named work ")),
                                                                 target: .pane(try XCTUnwrap(PaneID(rawValue: pane))))))
        XCTAssertEqual(try records().first { $0.id == moved.topicID }?.title, "Named work")
        XCTAssertTrue(try server.snapshot().panes.contains { $0.id == pane })
    }

    func testMovePaneToNewWindowStaysInItsSessionAndSetsTheTitle() throws {
        let source = try XCTUnwrap(try server.snapshot().windows.first { $0.sessionName == "main" })
        let pane = try server.run(["split-window", "-d", "-P", "-F", "#{pane_id}", "-t", source.id])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let target = EnvironmentTarget.pane(try XCTUnwrap(PaneID(rawValue: pane)))
        let moved = try change(service().handle(EnvironmentRequest(.move(to: .newWindow(title: " Notes ")), target: target)))
        let result = try server.snapshot()
        let movedPane = try XCTUnwrap(result.panes.first { $0.id == pane })
        let window = try XCTUnwrap(result.windows.first { $0.id == movedPane.windowID })
        XCTAssertEqual(window.sessionID, source.sessionID)
        XCTAssertEqual(window.name, "Notes")
        XCTAssertNotEqual(window.id, source.id)
        XCTAssertEqual(result.windows.first { $0.id == source.id }?.paneCount, 1)
        XCTAssertEqual(moved.shown, .window(try XCTUnwrap(WindowID(rawValue: window.id))))
        XCTAssertTrue(try records().isEmpty)
        let again = try change(service().handle(EnvironmentRequest(.move(to: .newWindow(title: "Renamed")), target: target)))
        XCTAssertEqual(again.shown, moved.shown)
        XCTAssertEqual(try server.snapshot().windows.count, result.windows.count)
        XCTAssertEqual(try server.snapshot().windows.first { $0.id == window.id }?.name, "Renamed")
    }

    func testRemoveWindowFromTopicKeepsItsPanesAndSiblingWindowInTheTopic() throws {
        for existing in [false, true] {
            let id = try topicWithSession("Remove-\(existing)", at: sessionPath.folder.path, using: service())
            let source = try XCTUnwrap(try server.snapshot().windows.first { $0.topicID == id })
            let sibling = try server.run(["new-window", "-d", "-P", "-F", "#{window_id}", "-t", source.sessionID + ":", "-c", sessionPath.folder.path])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let pane = try server.run(["split-window", "-d", "-P", "-F", "#{pane_id}", "-t", source.id])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let before = try server.snapshot()
            let destination = before.windows.first { $0.topicID == nil && $0.sessionName == sessionPath.name }
            XCTAssertEqual(destination != nil, existing)
            let record = try XCTUnwrap(records().first { $0.id == id })
            try assertThrowawayServer()
            let target = EnvironmentTarget.window(try XCTUnwrap(WindowID(rawValue: source.id)))
            let to: TopicDestination = destination.map { .session(SessionID(rawValue: $0.sessionID)!) } ?? .newSession(topic: nil)
            let removed = try change(service().handle(EnvironmentRequest(.move(to: to), target: target)))
            let result = try server.snapshot()
            let moved = try XCTUnwrap(result.windows.first { $0.id == source.id })
            XCTAssertNil(moved.topicID)
            XCTAssertEqual(moved.sessionName, sessionPath.name)
            XCTAssertNotEqual(moved.sessionID, source.sessionID)
            if let destination { XCTAssertEqual(moved.sessionID, destination.sessionID) }
            XCTAssertEqual(moved.paneCount, 2)
            XCTAssertEqual(result.panes.first { $0.id == pane }?.windowID, source.id)
            XCTAssertEqual(result.windows.first { $0.id == sibling }?.topicID, id)
            XCTAssertEqual(result.windows.first { $0.id == sibling }?.sessionID, source.sessionID)
            XCTAssertEqual(result.windows.count, before.windows.count)
            XCTAssertEqual(removed.shown, .window(try XCTUnwrap(WindowID(rawValue: source.id))))
            XCTAssertEqual(try records().first { $0.id == id }, record)
        }
    }

    func testRemovingTheOnlySessionLeavesTheTopicEmptyAndTheSessionLive() throws {
        let id = try topicWithSession("Only", at: sessionPath.folder.path, using: service())
        let session = try XCTUnwrap(try server.snapshot().windows.first { $0.topicID == id })
        try assertThrowawayServer()
        _ = try change(service().handle(EnvironmentRequest(.removeFromTopic, target: .session(try XCTUnwrap(SessionID(rawValue: session.sessionID))))))
        try assertEmpty(id)
        XCTAssertEqual(try records().first { $0.id == id }?.title, "Only")
        XCTAssertTrue(try server.snapshot().windows.contains { $0.sessionID == session.sessionID && $0.topicID == nil })
    }

    func testRemovingTheLastWindowLeavesTheTopicEmpty() throws {
        let id = try topicWithSession("Last window", at: sessionPath.folder.path, using: service())
        let window = try XCTUnwrap(try server.snapshot().windows.first { $0.topicID == id })
        try assertThrowawayServer()
        _ = try change(service().handle(EnvironmentRequest(.move(to: .newSession(topic: nil)), target: .window(try XCTUnwrap(WindowID(rawValue: window.id))))))
        try assertEmpty(id)
        XCTAssertNil(try server.snapshot().windows.first { $0.id == window.id }?.topicID)
    }

    func testMovingTheOnlySessionLeavesTheSourceEmptyAndTheDestinationRemembersIt() throws {
        let source = try topicWithSession("From", at: sessionPath.folder.path, using: service())
        let destination = try XCTUnwrap(change(service().handle(EnvironmentRequest(.create(title: "To")))).topicID)
        let session = try XCTUnwrap(try server.snapshot().windows.first { $0.topicID == source })
        try assertThrowawayServer()
        _ = try change(service().handle(EnvironmentRequest(.move(to: .topic(.id(destination))),
                                                     target: .session(try XCTUnwrap(SessionID(rawValue: session.sessionID))))))
        try assertEmpty(source)
        XCTAssertEqual(try records().first { $0.id == destination }?.sessions.compactMap { $0["directory"]?.string }, [sessionPath.folder.path])
        XCTAssertEqual(try server.snapshot().windows.first { $0.sessionID == session.sessionID }?.topicID, destination)
    }

    func testRemovingOneOfTwoSessionsForgetsItInTheSameEdit() throws {
        let id = try topicWithSession("Two", at: sessionPath.folder.path, using: service())
        _ = try change(service().handle(EnvironmentRequest(.addSession(sessionPath: tools.folder.path, workingCopy: .directory), target: .topic(.id(id)))))
        let session = try XCTUnwrap(try server.snapshot().windows.first { $0.topicID == id && $0.sessionName.hasPrefix(tools.name + "/") })
        try assertThrowawayServer()
        _ = try change(service().handle(EnvironmentRequest(.removeFromTopic, target: .session(try XCTUnwrap(SessionID(rawValue: session.sessionID))))))
        XCTAssertEqual(try records().first { $0.id == id }?.sessions.compactMap { $0["directory"]?.string }, [sessionPath.folder.path])
    }

    func testRemoveAndKillStopsTheOnlySessionAndShowsTheEmptyTopic() throws {
        let id = try topicWithSession("Stop", at: sessionPath.folder.path, using: service())
        let session = try XCTUnwrap(try server.snapshot().windows.first { $0.topicID == id })
        try assertThrowawayServer()
        let removed = try change(service().handle(EnvironmentRequest(.removeAndKill(worktrees: []),
                                                               target: .session(try XCTUnwrap(SessionID(rawValue: session.sessionID))))))
        try assertEmpty(id)
        XCTAssertFalse(try server.snapshot().windows.contains { $0.sessionID == session.sessionID })
        XCTAssertEqual(removed.shown, .emptyTopic(.topic(id)))
    }

    func testRemoveAndKillOfOneOfTwoSessionsShowsTheOtherSession() throws {
        let id = try topicWithSession("Stop one", at: sessionPath.folder.path, using: service())
        _ = try change(service().handle(EnvironmentRequest(.addSession(sessionPath: tools.folder.path, workingCopy: .directory), target: .topic(.id(id)))))
        let windows = try server.snapshot().windows.filter { $0.topicID == id }
        let killed = try XCTUnwrap(windows.first { $0.sessionName.hasPrefix(tools.name + "/") })
        let other = try XCTUnwrap(windows.first { $0.sessionID != killed.sessionID })
        try assertThrowawayServer()
        let removed = try change(service().handle(EnvironmentRequest(.removeAndKill(worktrees: []),
                                                               target: .session(try XCTUnwrap(SessionID(rawValue: killed.sessionID))))))
        XCTAssertFalse(try server.snapshot().windows.contains { $0.sessionID == killed.sessionID })
        XCTAssertEqual(try records().first { $0.id == id }?.sessions.compactMap { $0["directory"]?.string }, [sessionPath.folder.path])
        XCTAssertEqual(removed.shown, .window(try XCTUnwrap(WindowID(rawValue: other.id))))
    }

    func testNewWindowGoesToTheTargetsSessionAndAnswersWithItsIds() throws {
        let id = try topicWithSession("Windows", at: sessionPath.folder.path, using: service())
        let before = try XCTUnwrap(try server.snapshot().windows.first { $0.topicID == id })
        let made = try change(service().handle(EnvironmentRequest(.newWindow(command: ["sh", "-c", "echo made > made.txt; sleep 600"]),
                                                                  target: .topic(.id(id)))))
        let window = try XCTUnwrap(try server.snapshot().windows.first { $0.id == made.window?.rawValue })
        XCTAssertEqual(window.sessionID, before.sessionID, "the Window is in the Topic's only Session")
        XCTAssertEqual(made.session?.rawValue, before.sessionID)
        XCTAssertNil(made.topicID, "a new Window writes no Topic record")
        let file = (sessionPath.folder.path as NSString).appendingPathComponent("made.txt")
        eventually("the command did not run in the folder of the Session's Window") {
            (try? String(contentsOfFile: file, encoding: .utf8)) == "made\n"
        }

        let beside = try change(service().handle(EnvironmentRequest(.newWindow(command: nil), target: .window(WindowID(rawValue: window.id)!))))
        XCTAssertEqual(beside.session?.rawValue, before.sessionID)
    }

    /// tmux has no current path for a pane whose program is not running: just after tmux starts it, under load, and
    /// after it ends. An ended pane has none every time, so it stands for the start of a Session on a busy Mac.
    func testNewWindowBesideAPaneWithNoRunningProgramStartsInTheFolderThatPaneStartedIn() throws {
        let id = try topicWithSession("Ended", at: sessionPath.folder.path, using: service())
        let before = try XCTUnwrap(try server.snapshot().windows.first { $0.topicID == id })
        try server.run(["set-option", "-g", "remain-on-exit", "on"])
        let shell = try XCTUnwrap(pid_t(try server.run(["display-message", "-p", "-t", before.id, "#{pane_pid}"])
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        kill(shell, SIGKILL)
        eventually("the pane's program did not end") {
            (try? server.run(["display-message", "-p", "-t", before.id, "#{pane_dead}"]))?.hasPrefix("1") == true
        }
        XCTAssertEqual(Folder.local(try XCTUnwrap(try server.snapshot().windows.first { $0.id == before.id }).path),
                       sessionPath.folder, "the Window's folder is not the one its pane started in")

        _ = try change(service().handle(EnvironmentRequest(.newWindow(command: ["sh", "-c", "pwd -P > ended.txt; sleep 600"]),
                                                           target: .topic(.id(id)))))
        let file = (sessionPath.folder.path as NSString).appendingPathComponent("ended.txt")
        eventually("the new Window did not start in the Session's folder") {
            (try? String(contentsOfFile: file, encoding: .utf8)) == sessionPath.folder.real + "\n"
        }
    }

    func testNewWindowInATopicWithNoneOrSeveralLiveSessionsFailsAndChangesNothing() throws {
        let empty = try XCTUnwrap(change(service().handle(EnvironmentRequest(.create(title: "Nothing yet")))).topicID)
        let windows = try server.snapshot().windows.count
        let none = try failure(service().handle(EnvironmentRequest(.newWindow(command: nil), target: .topic(.id(empty)))))
        XCTAssertEqual(none.kind, .topicEmpty)
        XCTAssertEqual(none.message, "The Topic Nothing yet has no Session. Add one first: muxify topic add-session <dir> --topic \(empty).")
        let two = try topicWithSession("Two places", at: sessionPath.folder.path, using: service())
        _ = try change(service().handle(EnvironmentRequest(.addSession(sessionPath: tools.folder.path, workingCopy: .directory), target: .topic(.id(two)))))
        let several = try failure(service().handle(EnvironmentRequest(.newWindow(command: nil), target: .topic(.id(two)))))
        XCTAssertEqual(several.kind, .chooseSession)
        XCTAssertTrue(several.message.contains("game/two-places ($") && several.message.contains("tools/two-places ($"), several.message)
        XCTAssertEqual(several.phase, .nothingChanged)
        XCTAssertEqual(try server.snapshot().windows.count, windows + 2, "only the two Sessions of the second Topic were made")
    }

    func testNewWindowWithADirectoryJoinsTheTopicsSessionForThatFolderOrAddsOne() throws {
        let id = try topicWithSession("Two folders", at: sessionPath.folder.path, using: service())
        let game = try XCTUnwrap(try server.snapshot().windows.first { $0.topicID == id })
        let sessions = { try Set(self.server.snapshot().windows.filter { $0.topicID == id }.map(\.sessionID)) }

        let added = try change(service().handle(EnvironmentRequest(.newWindow(command: nil, directory: tools.folder.path), target: .topic(.id(id)))))
        let toolsWindow = try XCTUnwrap(try server.snapshot().windows.first { $0.id == added.window?.rawValue })
        XCTAssertEqual(try sessions().count, 2, "the Topic had no Session in tools, so one was added")
        XCTAssertEqual(try server.snapshot().windows.filter { $0.sessionID == toolsWindow.sessionID }.count, 1, "its first Window is the result")
        XCTAssertEqual(toolsWindow.topicID, id)
        XCTAssertEqual(try records().first { $0.id == id }?.sessions.compactMap { $0["directory"]?.string },
                       [sessionPath.folder.path, tools.folder.path])

        // A Topic with two Sessions no longer fails: the Window joins the Session of the folder.
        let joined = try change(service().handle(EnvironmentRequest(.newWindow(command: nil, directory: tools.folder.path), target: .topic(.id(id)))))
        XCTAssertEqual(joined.session?.rawValue, toolsWindow.sessionID)
        XCTAssertEqual(try sessions().count, 2)
        let gameAgain = try change(service().handle(EnvironmentRequest(.newWindow(command: nil, directory: sessionPath.folder.path), target: .topic(.id(id)))))
        XCTAssertEqual(gameAgain.session?.rawValue, game.sessionID)
        let started = try XCTUnwrap(try server.snapshot().windows.first { $0.id == gameAgain.window?.rawValue })
        XCTAssertEqual(Folder.local(started.path), sessionPath.folder, "the Window starts in the chosen folder")
    }

    func testNewWindowWithADirectoryPrefersTheSessionOfTheCallersWindowThenTheOneAddedFirst() throws {
        let id = try topicWithSession("Same folder", at: sessionPath.folder.path, using: service())
        let first = try change(service().handle(EnvironmentRequest(.addSession(sessionPath: tools.folder.path, workingCopy: .directory), target: .topic(.id(id)))))
        let second = try change(service().handle(EnvironmentRequest(.addSession(sessionPath: tools.folder.path, workingCopy: .directory), target: .topic(.id(id)))))
        XCTAssertNotEqual(first.session, second.session)
        let byDefault = try change(service().handle(EnvironmentRequest(.newWindow(command: nil, directory: tools.folder.path), target: .topic(.id(id)))))
        XCTAssertEqual(byDefault.session?.rawValue, try server.snapshot().windows.first { $0.id == first.window?.rawValue }?.sessionID)
        let fromSecond = try change(service().handle(EnvironmentRequest(.newWindow(command: nil, directory: tools.folder.path),
                                                                         target: .window(try XCTUnwrap(second.window)))))
        XCTAssertEqual(fromSecond.session?.rawValue, try server.snapshot().windows.first { $0.id == second.window?.rawValue }?.sessionID)
    }

    func testNewSessionStartsANoTopicSessionNamedForItsSessionPathWithAFreeName() throws {
        let first = try change(service().handle(EnvironmentRequest(.newSession(sessionPath: sessionPath.folder.path, name: nil))))
        let second = try change(service().handle(EnvironmentRequest(.newSession(sessionPath: sessionPath.folder.path, name: nil))))
        let named = try change(service().handle(EnvironmentRequest(.newSession(sessionPath: tools.folder.path, name: "debug"))))
        XCTAssertEqual([first.sessionName, second.sessionName, named.sessionName], ["game", "game+2", "debug"])
        XCTAssertNil(first.topicID)
        let window = try XCTUnwrap(try server.snapshot().windows.first { $0.sessionID == named.session?.rawValue })
        XCTAssertEqual(window.id, named.window?.rawValue)
        XCTAssertNil(window.topicID)
        XCTAssertEqual(window.sessionPath, tools.folder.path)
        let invalid = try failure(service().handle(EnvironmentRequest(.newSession(sessionPath: tools.folder.path, name: "a.b"))))
        XCTAssertEqual(invalid.kind, .sessionNameInvalid)
        XCTAssertEqual(invalid.phase, .nothingChanged)
        XCTAssertEqual(try failure(service().handle(EnvironmentRequest(.newSession(sessionPath: "/nowhere", name: nil)))).kind, .sessionPathUnavailable)
    }

    func testRenameSessionKeepsTheTopicSlugAndAFreeNameAndRenameWindowRenamesIt() throws {
        let id = try topicWithSession("Slugged", at: sessionPath.folder.path, using: service())
        let window = try XCTUnwrap(try server.snapshot().windows.first { $0.topicID == id })
        let session = try XCTUnwrap(SessionID(rawValue: window.sessionID))
        try server.run(["new-session", "-d", "-s", "taken/slugged", "-c", root.path])
        let renamed = try change(service().handle(EnvironmentRequest(.renameSession(name: "taken"), target: .session(session))))
        XCTAssertEqual(renamed.sessionName, "taken+2/slugged")
        XCTAssertEqual(renamed.session, session)
        XCTAssertEqual(try server.snapshot().windows.first { $0.sessionID == window.sessionID }?.sessionName, "taken+2/slugged")
        let invalid = try failure(service().handle(EnvironmentRequest(.renameSession(name: "a:b"), target: .session(session))))
        XCTAssertEqual(invalid.kind, .sessionNameInvalid)

        let windowID = try XCTUnwrap(WindowID(rawValue: window.id))
        let logs = try change(service().handle(EnvironmentRequest(.renameWindow(name: "logs"), target: .window(windowID))))
        XCTAssertEqual(logs.window, windowID)
        XCTAssertEqual(try server.snapshot().windows.first { $0.id == window.id }?.name, "logs")
    }

    func testZoomPaneZoomsThePaneAndASecondZoomEndsIt() throws {
        try server.run(["new-session", "-d", "-s", "zoom", "-c", sessionPath.folder.path, ";", "split-window", "-d", "-t", "zoom:"])
        let second = try server.run(["list-panes", "-t", "zoom:", "-F", "#{pane_id}"]).split(separator: "\n").map(String.init)[1]
        func state() throws -> String {
            try server.run(["display-message", "-p", "-t", "zoom:", "#{window_id} #{window_zoomed_flag} #{pane_id}"])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let window = try state().split(separator: " ")[0]
        func zoom() throws -> TopicChange {
            try change(service().handle(EnvironmentRequest(.zoomPane, target: .pane(PaneID(rawValue: second)!))))
        }

        XCTAssertEqual(try zoom().window?.rawValue, String(window))
        XCTAssertEqual(try state(), "\(window) 1 \(second)", "the target Pane fills its Window")
        _ = try zoom()
        XCTAssertEqual(try state(), "\(window) 0 \(second)", "a second Zoom ends it")
    }

    func testMoveWindowPutsAWindowBeforeOrAfterAnotherWindowOfItsSessionAndKeepsTheCurrentWindow() throws {
        func ids(_ session: String) throws -> [String] {
            try server.run(["list-windows", "-t", session, "-F", "#{window_id}"]).split(separator: "\n").map(String.init)
        }
        try server.run(["new-session", "-d", "-s", "order", "-c", sessionPath.folder.path])
        try server.run(["new-window", "-d", "-t", "order:", ";", "new-window", "-d", "-t", "order:"])
        try server.run(["new-session", "-d", "-s", "other", "-c", sessionPath.folder.path])
        let original = try ids("order"), other = try ids("other")[0]
        let (a, b, c) = (original[0], original[1], original[2])
        let current = try server.run(["display-message", "-p", "-t", "order:", "#{window_id}"]).trimmingCharacters(in: .whitespacesAndNewlines)
        func move(_ window: String, _ placement: WindowPlacement) -> EnvironmentResponse {
            service().handle(EnvironmentRequest(.moveWindow(to: placement), target: .window(WindowID(rawValue: window)!)))
        }

        XCTAssertEqual(try change(move(c, .before(WindowID(rawValue: a)!))).window, WindowID(rawValue: c))
        XCTAssertEqual(try ids("order"), [c, a, b])
        _ = try change(move(c, .after(WindowID(rawValue: b)!)))
        XCTAssertEqual(try ids("order"), [a, b, c])
        _ = try change(move(a, .after(WindowID(rawValue: a)!)))
        XCTAssertEqual(try ids("order"), [a, b, c], "a Window next to itself stays")

        let elsewhere = try failure(move(a, .before(WindowID(rawValue: other)!)))
        XCTAssertEqual(elsewhere.kind, .windowNotInSession)
        XCTAssertEqual(elsewhere.phase, .nothingChanged)
        XCTAssertTrue(elsewhere.message.hasPrefix("The Window \(other) is not in the Session of the Window \(a)."), elsewhere.message)
        XCTAssertEqual(try failure(move(a, .before(WindowID(rawValue: "@999")!))).kind, .windowNotInSession)
        XCTAssertEqual(try ids("order"), [a, b, c], "a failed move changes nothing")
        XCTAssertEqual(try ids("other"), [other])
        XCTAssertEqual(try server.run(["display-message", "-p", "-t", "order:", "#{window_id}"]).trimmingCharacters(in: .whitespacesAndNewlines), current,
                       "the Session keeps its current Window")
    }
}

/// The test's tmux server, which runs `during` once, when a request first reads tmux: after it read the records, before
/// it plans and writes.
private final class Interleaving: TmuxRunning, @unchecked Sendable {
    private let server: TmuxServer
    private let lock = NSLock()
    private var during: (() -> Void)?

    init(server: TmuxServer, during: @escaping () -> Void) {
        self.server = server
        self.during = during
    }

    func run(_ arguments: [String]) throws -> String { try server.run(arguments) }

    func snapshot() throws -> TmuxSnapshot {
        lock.lock()
        let once = during
        during = nil
        lock.unlock()
        once?()
        return try server.snapshot()
    }
}

/// The test's tmux server, which keeps each command and each Colour Report before typing, in the order they came.
private final class Recording: TmuxRunning, @unchecked Sendable {
    private let server: TmuxServer
    private let lock = NSLock()
    private var stored: [[String]] = []
    var calls: [[String]] { lock.lock(); defer { lock.unlock() }; return stored }

    init(server: TmuxServer) { self.server = server }

    private func keep(_ call: [String]) { lock.lock(); stored.append(call); lock.unlock() }

    func run(_ arguments: [String]) throws -> String {
        keep(arguments)
        return try server.run(arguments)
    }

    func snapshot() throws -> TmuxSnapshot { try server.snapshot() }

    func reportColours(beforeTypingInto target: String) { keep(["report", target]) }
}

private final class Responses: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [EnvironmentResponse] = []
    var all: [EnvironmentResponse] { lock.lock(); defer { lock.unlock() }; return values }
    func append(_ response: EnvironmentResponse) { lock.lock(); values.append(response); lock.unlock() }
}
