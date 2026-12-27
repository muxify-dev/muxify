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
        try files.copyItem(at: folder.appendingPathComponent("reports"), to: home.appendingPathComponent(".local/state/muxify/claude"))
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
                    marked ? "claude-personal" : "", "", "", "", "", ""].joined(separator: Tmux.separator) + Tmux.lineEnd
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
        let pane = try panes("attached")[1]
        XCTAssertEqual(pane.agentPhase, .running(.claude, conversation: "84e4790b-e920-459c-86e4-8b2e423e65a5"))
        XCTAssertEqual(pane.agentStatus, "", "the job has had no turn since it moved")
        XCTAssertTrue(pane.agentTranscript.hasSuffix("/84e4790b-e920-459c-86e4-8b2e423e65a5.jsonl"))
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
    }

    func testPanesWithoutClaudeCodeReadNoFiles() throws {
        let row = ["P", "%1", "@1", "vim", "", "", "0", "", "0", "1", "/work", "title", "/dev/ttys001", "", "", "", "", "", "", ""]
            .joined(separator: Tmux.separator) + Tmux.lineEnd
        var reads = 0
        _ = try Tmux.readSnapshot { _ in reads += 1; return row }
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(try shell(Tmux.reportsForInventoryScript, input: row), "")
    }
}
