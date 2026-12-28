import XCTest
@testable import MuxifyCore

/// The join of a Pane to the background session that it shows. The files are the ones that Claude Code 2.1.358 and the
/// Extension wrote while a real session moved to the background (`Fixtures/claude-2.1.358-jobs`), and the script that
/// reads them is the real one. Only `ps` is a stand-in, which gives the rows of that moment.
final class ClaudeJobsTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("claude jobs " + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: home) }

    private struct Recorded {
        let panes: [(tty: String, command: String, title: String, conversation: String)]
        let rows: String
    }

    private func record(_ name: String) throws -> Recorded {
        let folder = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/claude-2.1.358-jobs"))
        let files = FileManager.default
        try? files.removeItem(at: home)
        try files.createDirectory(at: home.appendingPathComponent(".local/state/muxify"), withIntermediateDirectories: true)
        try files.copyItem(at: folder.appendingPathComponent("config"), to: home.appendingPathComponent(".claude"))
        // A stopped job has no report, and git keeps no empty folder.
        let reports = folder.appendingPathComponent("reports"), copy = home.appendingPathComponent(".local/state/muxify/claude")
        if files.fileExists(atPath: reports.path) { try files.copyItem(at: reports, to: copy) } else { try files.createDirectory(at: copy, withIntermediateDirectories: true) }
        try files.createDirectory(at: home.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try files.copyItem(at: folder.appendingPathComponent("ps"), to: home.appendingPathComponent("rows"))
        // As `ps -p 1,2`: only the asked pids.
        let ps = "#!/bin/sh\nfor last; do :; done\nawk -v pids=\",$last,\" 'index(pids, \",\" $1 \",\")' \"$HOME/rows\"\n"
        try ps.write(to: home.appendingPathComponent("bin/ps"), atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.appendingPathComponent("bin/ps").path)
        let panes = try String(contentsOf: folder.appendingPathComponent("panes"), encoding: .utf8).split(separator: "\n").map { line in
            let fields = line.components(separatedBy: "|")
            return (tty: fields[0], command: fields[1], title: fields[2], conversation: fields[3])
        }
        return Recorded(panes: panes, rows: panes.enumerated().map { index, pane in
            let marked = !pane.conversation.isEmpty
            return ["P", "%\(index + 1)", "@\(index + 1)", pane.command, marked ? "claude" : "", marked ? "working" : "", "0", pane.conversation,
                    "0", "1", "/work", pane.title, pane.tty, marked ? "/no such folder/projects/-work/\(pane.conversation).jsonl" : "",
                    marked ? "claude-personal" : "", "", "", "", "", "", marked ? "1000" : ""].joined(separator: Tmux.separator) + Tmux.lineEnd
        }.joined(separator: "\n"))
    }

    private func shell(_ script: String, input: String? = nil) throws -> String {
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = home.path
        environment["PATH"] = home.path + "/bin:/usr/bin:/bin"
        environment["TMUX"] = nil
        environment["TMUX_PANE"] = nil
        let command = input.map { "printf '%s\\n' " + Tmux.shellQuote($0) + " | /bin/sh -c " + Tmux.shellQuote(script) } ?? script
        return try CommandRunner().run(CommandInvocation(executable: "/bin/sh", arguments: ["-c", command]), environment: environment)
    }

    /// What a Host reads, and what a remote connection reports when it ends. Both must give the same Panes.
    private func panes(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> [TmuxPane] {
        let recorded = try record(name)
        let read = try Tmux.readSnapshot { arguments in
            arguments.first == "run-shell" ? try self.shell(arguments[1]) : recorded.rows
        }.panes
        let last = Tmux.parseSnapshot(recorded.rows + "\n" + (try shell(Tmux.reportsForInventoryScript, input: recorded.rows))).panes
        XCTAssertEqual(last.map(\.agentConversation), read.map(\.agentConversation), "the last inventory", file: file, line: line)
        XCTAssertEqual(last.map(\.agentStatus), read.map(\.agentStatus), "the last inventory", file: file, line: line)
        return read
    }

    func testAPaneThatAttachesToAJobRunsItsConversation() throws {
        let pane = try panes("attached-other")[1]
        XCTAssertEqual(pane.agentPhase, .running(.claude, conversation: pane.agentConversation))
        XCTAssertEqual(pane.agentStatus, "done")
        XCTAssertTrue(pane.agentTranscript.hasSuffix("/9c09b3e1-6838-482e-99d9-beae5cfff608.jsonl"))
    }

    func testUntilItsFirstMessageAMovedJobIsTheConversationThatItWas() throws {
        // Claude Code has written no Transcript for the job, so its own conversation would be an empty chat.
        let attached = try panes("attached")[1]
        XCTAssertEqual(attached.agentPhase, .running(.claude, conversation: "be36e4d6-0ace-4ba9-a914-53ed87d290a6"))
        XCTAssertTrue(attached.agentTranscript.hasSuffix("/be36e4d6-0ace-4ba9-a914-53ed87d290a6.jsonl"))
        XCTAssertEqual(attached.agentStatus, "", "nothing has reported a Status")

        let moved = try panes("moved-list")[0]
        XCTAssertEqual(moved.agentConversation, try record("moved-list").panes[0].conversation)
        XCTAssertTrue(moved.agentTranscript.hasSuffix("/\(moved.agentConversation).jsonl"))
        XCTAssertEqual(moved.agentStatus, "working", "the Pane lost the Status that it had")
        XCTAssertNil(moved.agentStarted, "the record of the move would say that the conversation is lost")
    }

    func testAnAttachedPaneFollowsItsJobThroughClear() throws {
        let pane = try panes("attached-cleared")[1]
        XCTAssertFalse(pane.agentConversation.isEmpty)
        XCTAssertFalse(pane.agentConversation.hasPrefix("84e4790b"), "/clear gave the job another conversation")
        XCTAssertTrue(pane.agentTranscript.hasSuffix("/\(pane.agentConversation).jsonl"))
        XCTAssertEqual(pane.agentStatus, "done")
    }

    func testAJobWithoutAReportStillNamesItsConversation() throws {
        // The installed Extension is older than the job reports.
        let recorded = try record("attached-cleared")
        let reported = try panes("attached-cleared")[1]
        let pane = try Tmux.readSnapshot { arguments in
            guard arguments.first == "run-shell" else { return recorded.rows }
            try? FileManager.default.removeItem(at: self.home.appendingPathComponent(".local/state/muxify/claude"))
            return try self.shell(arguments[1])
        }.panes[1]
        XCTAssertEqual([pane.agentConversation, pane.agentTranscript], [reported.agentConversation, reported.agentTranscript])
        XCTAssertEqual(pane.agentStatus, "")
    }

    /// The conversation of each running job in a capture, by its name: the one that it was, until its first message.
    private func conversations(_ name: String) throws -> [String: String] {
        struct Session: Decodable { let sessionId: String, kind: String, name: String?, spare: Bool? }
        let folder = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/claude-2.1.358-jobs"))
        let files = try FileManager.default.contentsOfDirectory(at: folder.appendingPathComponent("config/sessions"), includingPropertiesForKeys: nil)
        let sessions = try files.map { try JSONDecoder().decode(Session.self, from: Data(contentsOf: $0)) }
        struct State: Decodable { let movedFromSessionId: String? }
        return Dictionary(try sessions.filter { $0.kind == "bg" && $0.spare != true }.map { session in
            let state = folder.appendingPathComponent("config/jobs/\(session.sessionId.prefix(8))/state.json")
            let origin = try (try? Data(contentsOf: state)).map { try JSONDecoder().decode(State.self, from: $0).movedFromSessionId } ?? nil
            return (session.name ?? "", origin ?? session.sessionId)
        }, uniquingKeysWith: { $1 })
    }

    func testAPaneFollowsItsConversationIntoTheBackground() throws {
        for (capture, status) in [("moved", "done"), ("moved-cleared", "done")] {
            let pane = try panes(capture)[0]
            let marked = try record(capture).panes[0].conversation
            XCTAssertEqual(pane.agentConversation, try conversations(capture)["hello one"], capture)
            XCTAssertNotEqual(pane.agentConversation, marked, capture)
            XCTAssertTrue(pane.agentTranscript.hasSuffix("/\(pane.agentConversation).jsonl"), capture)
            XCTAssertEqual(pane.agentStatus, status, capture)
            XCTAssertNil(pane.agentSendOff, capture)
            XCTAssertEqual(pane.agentLauncher, "claude-personal", "the Pane's own Launcher stays")
            XCTAssertNil(pane.agentStarted, "the start mark is about the Pane's own conversation")
        }
    }

    func testThePaneFollowsAnotherSessionThatTheUserOpensFromTheList() throws {
        // The new session has no name yet: its file still names it by its id.
        XCTAssertTrue(try panes("moved-other")[0].agentConversation.hasPrefix("60af3bd8-"))
        XCTAssertTrue(try panes("attached-other")[1].agentConversation.hasPrefix("9c09b3e1-"))
    }

    func testTheListKeepsTheMovedConversationAndTurnsSendOff() throws {
        for capture in ["moved-list", "moved-other-list"] {
            let pane = try panes(capture)[0]
            XCTAssertEqual(pane.agentConversation, try conversations(capture)["hello one"], capture)
            XCTAssertEqual(pane.agentSendOff, .agentList, capture)
        }
    }

    func testAMovedConversationThatStoppedStaysReadableInTheList() throws {
        let pane = try panes("moved-stopped")[0]
        XCTAssertEqual(pane.agentConversation, try panes("moved-other-list")[0].agentConversation)
        XCTAssertTrue(pane.agentTranscript.hasSuffix("/\(pane.agentConversation).jsonl"))
        XCTAssertEqual([pane.agentStatus, "\(pane.agentSendOff == .agentList)"], ["", "true"])
    }

    func testTheListOfAnAttachedPaneHasNoConversation() throws {
        XCTAssertEqual(try panes("attached-list")[1].agentConversation, "")
    }

    func testTwoPanesThatShowTwoSessionsAreToldApartByTheirNames() throws {
        let moved = try conversations("two-moved")
        XCTAssertEqual(try panes("two-moved").map(\.agentConversation), [moved["hello one"], moved["hello two"]])
        // Claude Code gives the second session of one name a longer name.
        let same = try conversations("two-same-name")
        XCTAssertEqual(try panes("two-same-name").map(\.agentConversation), [same["twin"], same["twin-happy-lighthouse"]])
    }

    func testAnOldConversationThatRunsAgainInAnotherPaneIsItsOwn() throws {
        let panes = try panes("resumed-old")
        XCTAssertEqual(panes[0].agentConversation, try conversations("resumed-old")["hello one"])
        XCTAssertEqual(panes[1].agentConversation, try record("resumed-old").panes[1].conversation)
        XCTAssertNil(panes[1].agentSendOff)
        XCTAssertNotNil(panes[1].agentStarted)
    }

    func testPanesWhoseSessionsCannotBeToldApartHaveNoConversationToSendTo() throws {
        let recorded = try record("two-moved")
        let rows = recorded.panes.reduce(recorded.rows) { $0.replacingOccurrences(of: $1.title, with: "one title") }
        let panes = try Tmux.readSnapshot { $0.first == "run-shell" ? try self.shell($0[1]) : rows }.panes
        XCTAssertEqual(panes.map(\.agentSendOff), [.unknownConversation, .unknownConversation])
        XCTAssertEqual(panes.map(\.agentStatus), ["", ""])

        // One title that names its session leaves one session for the other Pane.
        let half = recorded.rows.replacingOccurrences(of: recorded.panes[1].title, with: "one title")
        let read = try Tmux.readSnapshot { $0.first == "run-shell" ? try self.shell($0[1]) : half }.panes
        XCTAssertEqual(read.map(\.agentConversation), try self.panes("two-moved").map(\.agentConversation))
    }

    func testTheWindowOfAnAttachedPaneNamesItsAgentAndTheHostWatchesItsFiles() throws {
        let recorded = try record("attached")
        let window = (["W", "@2", "$1", "work", "0", "name", "title", "/work", "2.1.358", "1", "1", "0", "0", "", "", "", "", "", "", "", "",
                       "%2"] + Array(repeating: "", count: 12)).joined(separator: Tmux.separator) + Tmux.lineEnd
        let snapshot = try Tmux.readSnapshot { arguments in
            arguments.first == "run-shell" ? try self.shell(arguments[1]) : window + "\n" + recorded.rows
        }
        XCTAssertEqual(snapshot.windows.map(\.agent), ["claude"])
        XCTAssertTrue(snapshot.agentFiles.contains { $0.hasSuffix("/.local/state/muxify/claude/84e4790b.json") })
        XCTAssertTrue(snapshot.agentFiles.contains { $0.hasSuffix("/.claude/daemon/attach-journal") })
        XCTAssertTrue(snapshot.agentFiles.contains { $0.hasSuffix("/.claude/jobs/84e4790b/state.json") }, "the first message ends the earlier conversation there")
    }

    func testPanesWithoutClaudeCodeReadNoFiles() throws {
        let row = ["P", "%1", "@1", "vim", "", "", "0", "", "0", "1", "/work", "title", "/dev/ttys001", "", "", "", "", "", "", "", ""]
            .joined(separator: Tmux.separator) + Tmux.lineEnd
        var reads = 0
        _ = try Tmux.readSnapshot { _ in reads += 1; return row }
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(try shell(Tmux.reportsForInventoryScript, input: row), "")
    }
}
