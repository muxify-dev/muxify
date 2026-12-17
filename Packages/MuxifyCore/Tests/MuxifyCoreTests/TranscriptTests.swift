import Foundation
import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

final class TranscriptTests: XCTestCase {
    private struct Row: Equatable, CustomStringConvertible {
        let index: Int
        let role: Entry.Role
        let tool: String?
        let text: String

        init(_ index: Int, _ role: Entry.Role, _ text: String) { self.init(index, role, nil, text) }

        init(_ index: Int, _ role: Entry.Role, _ tool: String?, _ text: String) {
            self.index = index
            self.role = role
            self.tool = tool
            self.text = text
        }

        init(_ entry: Entry) { self.init(entry.index, entry.role, entry.tool, entry.text) }

        var description: String { "[\(index)] \(role.rawValue) \(tool ?? "-") \(text)" }
    }

    private func fixture(_ name: String) throws -> URL {
        try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"), name)
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testClaudeGivesEachTextToolCallAndToolResultAndSkipsThinkingMetaAndOtherRecords() throws {
        let entries = try TranscriptReader.conversation(inFile: fixture("claude-2.1.296.jsonl"), kind: .claude).entries
        XCTAssertEqual(entries.map(Row.init), [
            Row(0, .user, "scrubbed 21"),
            Row(1, .toolCall, "Bash", #"{"command":"scrubbed 48","description":"scrubbed 49"}"#),
            Row(2, .toolResult, "Bash", "scrubbed 67"),
            Row(3, .assistant, "scrubbed 79"),
        ])
        XCTAssertEqual(entries.first?.at, try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-10-12T09:03:55.038Z"))
    }

    func testCodexReadsMessagesFromEventsAndToolsFromResponseItemsOnce() throws {
        let entries = try TranscriptReader.conversation(inFile: fixture("codex-0.162.1.jsonl"), kind: .codex).entries
        XCTAssertEqual(entries.map(Row.init), [
            Row(0, .user, "scrubbed 157"),
            Row(1, .assistant, "scrubbed 160"),
            Row(2, .toolCall, "exec", "scrubbed 167"),
            Row(3, .toolResult, "exec", "scrubbed 183\nscrubbed 184"),
            Row(4, .toolCall, "spawn_agent", #"{"message":"scrubbed 190","task_name":"scrubbed 189"}"#),
            Row(5, .toolResult, "spawn_agent", "scrubbed 198"),
        ])
    }

    func testCodexReadsTheOlderUserAndAgentMessageEvents() {
        let lines = """
        {"type":"event_msg","timestamp":"2026-01-01T10:00:00Z","payload":{"type":"user_message","message":"older user"}}
        {"type":"event_msg","payload":{"type":"agent_message","message":"older agent"}}
        """
        XCTAssertEqual(TranscriptReader.conversation(in: Data(lines.utf8), kind: .codex).entries.map(Row.init),
                       [Row(0, .user, "older user"), Row(1, .assistant, "older agent")])
    }

    func testPiGivesTheToolCallAndItsResultAndSkipsThinking() throws {
        let entries = try TranscriptReader.conversation(inFile: fixture("pi-v3.jsonl"), kind: .pi).entries
        XCTAssertEqual(entries.map(Row.init), [
            Row(0, .user, "scrubbed 5"),
            Row(1, .toolCall, "read", #"{"path":"scrubbed 8"}"#),
            Row(2, .toolResult, "read", "scrubbed 15"),
            Row(3, .assistant, "scrubbed 18"),
        ])
    }

    func testOpenCodeExportGivesTwoEntriesForAToolPartAndSkipsSteps() throws {
        let entries = try TranscriptReader.conversation(in: Data(contentsOf: fixture("opencode-1.19.0-export.json")), kind: .opencode).entries
        XCTAssertEqual(entries.map(Row.init), [
            Row(0, .user, "scrubbed 18"),
            Row(1, .assistant, "scrubbed 32"),
            Row(2, .toolCall, "read", #"{"filePath":"scrubbed 36"}"#),
            Row(3, .toolResult, "read", "scrubbed 37"),
            Row(4, .assistant, "scrubbed 56"),
        ])
        XCTAssertEqual(entries.first?.at, Date(timeIntervalSince1970: 1_780_489_374.187))
    }

    func testAHalfWrittenLastLineGivesNoEntryAndACompleteOneWithoutNewlineDoes() throws {
        let file = try temporaryFolder().appendingPathComponent("t.jsonl")
        let first = #"{"type":"message","message":{"role":"user","content":[{"type":"text","text":"first"}]}}"#
        let last = #"{"type":"message","message":{"role":"assistant","content":[{"type":"text","text":"last"}]}}"#
        try Data((first + "\n" + last.dropLast(10)).utf8).write(to: file)
        XCTAssertEqual(try TranscriptReader.conversation(inFile: file, kind: .pi).entries.map(Row.init), [Row(0, .user, "first")])
        try Data((first + "\n" + last).utf8).write(to: file)
        XCTAssertEqual(try TranscriptReader.conversation(inFile: file, kind: .pi).entries.map(Row.init),
                       [Row(0, .user, "first"), Row(1, .assistant, "last")])
    }

    // MARK: Entry fields, Markers and sub-agent threads

    private func jsonLines(_ records: [String]) -> Data { Data(records.joined(separator: "\n").utf8) }

    func testClaudeFixtureLinksCallsStartsTheSubagentThreadAndMarksCompactInterruptAndErrors() throws {
        let read = try TranscriptReader.conversation(inFile: fixture("claude-2.1.332.jsonl"), kind: .claude)
        let entries = read.entries
        for result in entries where result.role == .toolResult {
            XCTAssertTrue(entries.contains { $0.role == .toolCall && $0.call == result.call && $0.index < result.index }, "\(result)")
        }
        XCTAssertEqual(entries.flatMap(\.threads).map(\.id), ["aa8f5f551c7c33783"])
        let agentCall = try XCTUnwrap(entries.first { !$0.threads.isEmpty })
        XCTAssertEqual(agentCall.tool, "Agent")
        XCTAssertEqual(agentCall.threads, [ThreadRef(id: "aa8f5f551c7c33783", kind: .claude, title: "scrubbed 767")])
        XCTAssertEqual(entries.filter { $0.meta != nil }.map { [$0.index: $0.meta!] }, [[6: .compactSummary], [7: .interrupt]])
        XCTAssertEqual(read.markers, [
            Marker(before: 6, kind: .compacted, at: try date("2026-11-28T15:22:43.028Z")),
            Marker(before: 7, kind: .aborted, at: try date("2026-11-28T16:55:57.959Z")),
            Marker(before: 8, kind: .apiError, at: try date("2026-11-27T09:18:11.524Z")),
            Marker(before: 9, kind: .apiError, at: try date("2026-11-23T09:00:45.969Z")),
        ])
        XCTAssertEqual(Set(entries.map(\.turn)), [1], "the one prompt of the fixture opens turn 1")
    }

    func testCodexFixtureLinksCallsAndSpawnAgentStartsItsChildFromTheRolloutFolders() throws {
        let sessions = try temporaryFolder()
        let parent = sessions.appendingPathComponent("2026/11/25/rollout-2026-11-25T10-51-26-01a21254-f04b-76e3-9ccf-4dce1499c4e0.jsonl")
        let child = sessions.appendingPathComponent("2026/11/26/rollout-2026-11-26T09-00-00-01a21270-538d-7292-8024-3510ad730e3d.jsonl")
        let stranger = sessions.appendingPathComponent("2026/11/25/rollout-2026-11-25T12-00-00-other.jsonl")
        for (file, name) in [(parent, "codex-0.170.0.jsonl"), (child, "codex-0.170.0.child.jsonl")] {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: fixture(name), to: file)
        }
        // A rollout with the same agent path under another parent is not this parent's child.
        let line = #"{"type":"session_meta","payload":{"id":"other-child","parent_thread_id":"another-parent","agent_path":"/root/facts"}}"#
        try Data(line.utf8).write(to: stranger)

        let read = try TranscriptReader.conversation(inFile: parent, kind: .codex)
        for result in read.entries where result.role == .toolResult && result.tool != nil {
            XCTAssertTrue(read.entries.contains { $0.role == .toolCall && $0.call == result.call && $0.index < result.index }, "\(result)")
        }
        XCTAssertEqual(read.entries.filter { !$0.threads.isEmpty }.map(\.index), [4])
        XCTAssertEqual(read.entries[4].tool, "spawn_agent")
        XCTAssertEqual(read.entries[4].threads, [ThreadRef(id: "01a21270-538d-7292-8024-3510ad730e3d", kind: .codex, title: "facts")])
        XCTAssertEqual(read.markers.map(\.kind), [.aborted, .compacted, .aborted])
        XCTAssertEqual(try TranscriptReader.conversation(inFile: child, kind: .codex).entries.map(\.role), [.assistant])
        XCTAssertTrue(TranscriptReader.conversation(in: try Data(contentsOf: parent), kind: .codex).entries.allSatisfy { $0.threads.isEmpty },
                      "Data has no folder to look in")
    }

    func testAClaudeSubagentIsFoundWhileItRunsFromItsMetaFileAlone() throws {
        let folder = try temporaryFolder()
        let file = folder.appendingPathComponent("s1.jsonl")
        try jsonLines([
            #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Agent","input":{}},{"type":"tool_use","id":"t2","name":"Bash","input":{}}]}}"#,
        ]).write(to: file)
        let subagents = folder.appendingPathComponent("s1/subagents")
        try FileManager.default.createDirectory(at: subagents, withIntermediateDirectories: true)
        try Data(#"{"toolUseId":"t1","description":"Check the logs"}"#.utf8).write(to: subagents.appendingPathComponent("agent-abc.meta.json"))
        try Data("{}".utf8).write(to: subagents.appendingPathComponent("agent-broken.meta.json"))
        let entries = try TranscriptReader.conversation(inFile: file, kind: .claude).entries
        XCTAssertEqual(entries.map(\.threads), [[ThreadRef(id: "abc", kind: .claude, title: "Check the logs")], []])
    }

    func testClaudeTurnsGrowAtUserPromptsOnly() {
        let read = TranscriptReader.conversation(in: jsonLines([
            #"{"type":"assistant","message":{"role":"assistant","content":"before any prompt"}}"#,
            #"{"type":"user","message":{"role":"user","content":"first"}}"#,
            #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t","name":"Bash","input":{}}]}}"#,
            #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","content":"ok"}]}}"#,
            #"{"type":"user","isMeta":true,"message":{"role":"user","content":"meta"}}"#,
            #"{"type":"user","isCompactSummary":true,"message":{"role":"user","content":"summary"}}"#,
            #"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user]"}]}}"#,
            #"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"second"}]}}"#,
            #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"done"}]}}"#,
            #"{"type":"user","origin":{"kind":"task-notification"},"message":{"role":"user","content":"<task-notification>"}}"#,
            #"{"type":"user","origin":{"kind":"auto-continuation"},"message":{"role":"user","content":"continue"}}"#,
            #"{"type":"user","origin":{"kind":"human"},"message":{"role":"user","content":"third"}}"#,
        ]), kind: .claude)
        XCTAssertEqual(read.entries.map(\.role), [.assistant, .user, .toolCall, .toolResult, .user, .user, .user, .assistant, .notice, .user, .user])
        XCTAssertEqual(read.entries.map(\.turn), [0, 1, 1, 1, 1, 1, 2, 2, 2, 2, 3])
        XCTAssertEqual(read.entries.map(\.meta), [nil, nil, nil, nil, .compactSummary, .interrupt, nil, nil, nil, nil, nil])
        XCTAssertEqual(read.entries[3].call, "t")
        XCTAssertEqual(read.markers, [Marker(before: 5, kind: .aborted)])
    }

    /// Real-shaped records, scrubbed: a task notification, a built-in command with its output, a skill command, and `!`.
    private let harnessRecords = [
        #"{"type":"user","message":{"role":"user","content":"Run it"}}"#,
        #"{"type":"user","origin":{"kind":"task-notification"},"timestamp":"2026-12-01T10:00:00.000Z","message":{"role":"user","content":"<task-notification>\n<task-id>af742d5c</task-id>\n<tool-use-id>toolu_01Y3X</tool-use-id>\n<output-file>/private/tmp/x.output</output-file>\n<status>completed</status>\n<summary>Background command \"make verify &gt; /tmp/v.log 2&gt;&amp;1\" completed (exit code 0)</summary>\n<result>All 12 suites passed</result>\n<usage><subagent_tokens>100674</subagent_tokens><tool_uses>33</tool_uses><duration_ms>555586</duration_ms></usage>\n</task-notification>"}}"#,
        #"{"type":"user","isMeta":true,"message":{"role":"user","content":"<local-command-caveat>Caveat</local-command-caveat>"}}"#,
        #"{"type":"user","message":{"role":"user","content":"<command-name>/usage-credits</command-name>\n            <command-message>usage-credits</command-message>\n            <command-args></command-args>"}}"#,
        #"{"type":"user","message":{"role":"user","content":"<local-command-stdout>\u001b[1mOpened\u001b[22m https://claude.ai/admin-settings/usage</local-command-stdout>"}}"#,
        #"{"type":"user","origin":{"kind":"human"},"message":{"role":"user","content":"<command-message>deploy-to-harmony</command-message>\n<command-name>/deploy-to-harmony</command-name>\n<command-args> dist/ </command-args>"}}"#,
        #"{"type":"user","message":{"role":"user","content":"<bash-input>git status -sb</bash-input>"}}"#,
        #"{"type":"user","message":{"role":"user","content":"<bash-stdout>## master...origin/master</bash-stdout><bash-stderr>warning: x\n</bash-stderr>"}}"#,
        #"{"type":"user","message":{"role":"user","content":"<bash-stdout></bash-stdout><bash-stderr></bash-stderr>"}}"#,
        #"{"type":"user","message":{"role":"user","content":"Why does <command-name> show up here?"}}"#,
    ]

    func testClaudeHarnessRecordsGiveCommandOutputAndNoticeEntries() {
        let read = TranscriptReader.conversation(in: jsonLines(harnessRecords), kind: .claude)
        XCTAssertEqual(read.entries.map(Row.init), [
            Row(0, .user, "Run it"),
            Row(1, .notice, "All 12 suites passed"),
            Row(2, .command, "/usage-credits"),
            Row(3, .commandOutput, "Opened https://claude.ai/admin-settings/usage"),
            Row(4, .command, "/deploy-to-harmony dist/"),
            Row(5, .command, "! git status -sb"),
            Row(6, .commandOutput, "## master...origin/master\nwarning: x"),
            Row(7, .commandOutput, ""),
            Row(8, .user, "Why does <command-name> show up here?"),
        ])
        XCTAssertEqual(read.entries[1].notice, Entry.Notice(status: "completed", summary: #"Background command "make verify > /tmp/v.log 2>&1" completed (exit code 0)"#,
                                                            toolUses: 33, durationMs: 555586, taskID: "af742d5c"))
        XCTAssertTrue(read.entries.enumerated().allSatisfy { $0.offset == 1 || $0.element.notice == nil })
    }

    func testOnlyACommandAndAPromptOpenATurnSoACommandsOutputCannotTakeAPendingMessage() {
        let read = TranscriptReader.conversation(in: jsonLines(harnessRecords), kind: .claude)
        XCTAssertEqual(read.entries.map(\.turn), [1, 1, 2, 2, 3, 4, 4, 4, 5])
        let cost = TranscriptReader.conversation(in: jsonLines([
            #"{"type":"user","message":{"role":"user","content":"<command-name>/cost</command-name><command-message>cost</command-message><command-args></command-args>"}}"#,
            #"{"type":"user","message":{"role":"user","content":"<local-command-stdout>Total cost: $1.20</local-command-stdout>"}}"#,
            #"{"type":"user","message":{"role":"user","content":"and then this"}}"#,
        ]), kind: .claude)
        XCTAssertEqual(cost.entries.filter { $0.role == .user || $0.role == .command }.map(\.turn), [1, 2], "only the command and the prompt open a turn")
        XCTAssertEqual(cost.entries.map(\.turn), [1, 1, 2])
    }

    func testATaskNotificationWithNoOriginIsANoticeAndOneWithAnotherOriginStaysAPrompt() {
        let read = TranscriptReader.conversation(in: jsonLines([
            #"{"type":"user","message":{"role":"user","content":"<task-notification><status>failed</status><summary>Agent &quot;x&quot; &amp;lt; died</summary></task-notification>"}}"#,
            #"{"type":"user","origin":{"kind":"human"},"message":{"role":"user","content":"<task-notification>typed"}}"#,
        ]), kind: .claude)
        XCTAssertEqual(read.entries.map(\.role), [.notice, .user])
        XCTAssertEqual(read.entries[0].notice, Entry.Notice(status: "failed", summary: #"Agent "x" &lt; died"#))
        XCTAssertEqual(read.entries[0].text, "")
        XCTAssertEqual(read.entries.map(\.turn), [0, 1])
    }

    /// Real-shaped records, scrubbed: Claude Code 2.1.316 and later write the text that a person pasted, or that a Chat
    /// View sent as a paste, inside a tag whose closing line repeats the id.
    func testAClaudePromptShowsThePastedTextWithNoPastedContentTag() {
        let read = TranscriptReader.conversation(in: jsonLines([
            #"{"type":"user","origin":{"kind":"human"},"message":{"role":"user","content":"\n\n<pasted_content id=\"b5d6\">\nCheck the pane next to you\nand tell me\n</pasted_content id=\"b5d6\">\n"}}"#,
            #"{"type":"user","origin":{"kind":"human"},"message":{"role":"user","content":"why? \n\n<pasted_content id=\"9237\">\nerror: the secret did not resolve\n</pasted_content id=\"9237\">\n\nand this\n\n<pasted_content id=\"82b9\">\nserver v1.12.0 starting\n</pasted_content id=\"82b9\">\n"}}"#,
            #"{"type":"user","origin":{"kind":"human"},"message":{"role":"user","content":"What is <pasted_content id=\"1\"> for?"}}"#,
            #"{"type":"attachment","attachment":{"type":"queued_command","prompt":"\n\n<pasted_content id=\"f2fe\">\n15 rows in set\n</pasted_content id=\"f2fe\">\n","commandMode":"prompt","origin":{"kind":"human"}}}"#,
        ]), kind: .claude)
        XCTAssertEqual(read.entries.map(Row.init), [
            Row(0, .user, "Check the pane next to you\nand tell me"),
            Row(1, .user, "why? \n\nerror: the secret did not resolve\n\nand this\n\nserver v1.12.0 starting"),
            Row(2, .user, #"What is <pasted_content id="1"> for?"#),
            Row(3, .user, "15 rows in set"),
        ])
        XCTAssertEqual(read.entries.map(\.turn), [1, 2, 3, 4])
    }

    func testAClaudePromptQueuedWhileTheAgentWorksOpensATurnAndAQueuedNotificationIsANotice() {
        let read = TranscriptReader.conversation(in: jsonLines([
            #"{"type":"user","message":{"role":"user","content":"first"}}"#,
            #"{"type":"queue-operation","operation":"enqueue","content":"also this"}"#,
            #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t","name":"Bash","input":{}}]}}"#,
            #"{"type":"attachment","timestamp":"2026-12-01T10:00:00.000Z","attachment":{"type":"queued_command","prompt":"also this","commandMode":"prompt","origin":{"kind":"human"}}}"#,
            #"{"type":"attachment","attachment":{"type":"queued_command","prompt":"older Claude Code","commandMode":"prompt"}}"#,
            #"{"type":"attachment","attachment":{"type":"queued_command","prompt":"<task-notification>","commandMode":"task-notification","origin":{"kind":"task-notification"}}}"#,
            #"{"type":"attachment","attachment":{"type":"queued_command","prompt":"hand-back","commandMode":"prompt","origin":{"kind":"peer"}}}"#,
            #"{"type":"attachment","attachment":{"type":"queued_command","prompt":"/compact","commandMode":"bash"}}"#,
            #"{"type":"attachment","attachment":{"type":"queued_command","prompt":"   ","commandMode":"prompt"}}"#,
        ]), kind: .claude)
        XCTAssertEqual(read.entries.map(Row.init), [
            Row(0, .user, "first"),
            Row(1, .toolCall, "Bash", "{}"),
            Row(2, .user, "also this"),
            Row(3, .user, "older Claude Code"),
            Row(4, .notice, ""),
        ])
        XCTAssertEqual(read.entries.map(\.turn), [1, 1, 2, 3, 3])
        XCTAssertEqual(read.entries[2].at, try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-12-01T10:00:00.000Z"))
    }

    /// Real-shaped records, scrubbed: a background sub-agent that finished while the Agent was in a turn. Claude Code wrote
    /// its task notification only as a queued attachment, and no user record.
    private let queuedNoticeRecords = [
        #"{"type":"user","message":{"role":"user","content":"Check the page"}}"#,
        #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_012h","name":"Agent","input":{"description":"Fact-check proposal page","run_in_background":true}}]}}"#,
        #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_012h","content":[{"type":"text","text":"Async agent launched successfully.\nagentId: a3880450736da05d0"}]}]}}"#,
        #"{"type":"attachment","timestamp":"2026-12-01T19:44:05.128Z","attachment":{"type":"queued_command","prompt":"<task-notification>\n<task-id>a3880450736da05d0</task-id>\n<tool-use-id>toolu_012h</tool-use-id>\n<output-file>/private/tmp/x.output</output-file>\n<status>completed</status>\n<summary>Agent \"Fact-check proposal page\" finished</summary>\n<note>The same task-id may notify more than once.</note>\n<result>Every claim holds.\n</result>\n<usage><subagent_tokens>70490</subagent_tokens><tool_uses>18</tool_uses><duration_ms>97938</duration_ms></usage>\n</task-notification>","commandMode":"task-notification","origin":{"kind":"task-notification","producer":"session-task"},"usage":{"totalTokens":70490,"toolUses":18,"durationMs":97938}}}"#,
    ]

    func testAClaudeTaskNotificationQueuedDuringATurnIsANoticeInThatTurn() {
        let read = TranscriptReader.conversation(in: jsonLines(queuedNoticeRecords), kind: .claude)
        XCTAssertEqual(read.entries.map(\.role), [.user, .toolCall, .toolResult, .notice])
        XCTAssertEqual(read.entries.map(\.turn), [1, 1, 1, 1])
        XCTAssertEqual(read.entries[3].text, "Every claim holds.")
        XCTAssertEqual(read.entries[3].notice, Entry.Notice(status: "completed", summary: #"Agent "Fact-check proposal page" finished"#,
                                                            toolUses: 18, durationMs: 97938, taskID: "a3880450736da05d0"))
    }

    func testAQueuedTaskNotificationEndsTheBackgroundSubagentItNames() {
        let thread = ThreadRef(id: "a3880450736da05d0", kind: .claude, title: "Fact-check proposal page")
        var decoder = TranscriptDecoder(kind: .claude)
        decoder.append(jsonLines(Array(queuedNoticeRecords.prefix(3))) + Data("\n".utf8))
        decoder.attach([thread], toEntryAt: 1)
        func runs() -> Bool {
            var facts = TranscriptFacts()
            decoder.entries.forEach { facts.add($0) }
            return SubagentRun.isRunning(call: facts.calls["toolu_012h"]!, lastNotice: facts.notified[thread.id], stopped: facts.stopped[thread.id],
                                         lastOwn: nil, waits: false)
        }
        XCTAssertTrue(runs(), "a background launch runs until its notice")
        decoder.append(Data((queuedNoticeRecords[3] + "\n").utf8))
        XCTAssertFalse(runs())
    }

    func testASubagentsNoticeOpensToTheReportItHandedBackInEitherShape() {
        let pointer = #"This agent's report was delivered to you as a message from \"%@\" (its SubagentHandback call). Read it there; it is not repeated here.\n"#
        func notice(_ id: String) -> String {
            #"<task-notification>\n<task-id>\#(id)</task-id>\n<status>completed</status>\n<summary>Agent \"\#(id)\" finished</summary>\n<result>\#(pointer.replacingOccurrences(of: "%@", with: id))</result>\n<usage><tool_uses>2</tool_uses><duration_ms>60000</duration_ms></usage>\n</task-notification>"#
        }
        let read = TranscriptReader.conversation(in: jsonLines([
            #"{"type":"user","message":{"role":"user","content":"go"}}"#,
            // The Agent was in a turn: the hand-back and the notice are both queued attachments.
            #"{"type":"attachment","attachment":{"type":"queued_command","prompt":"<agent-message from=\"a1\">framed</agent-message>","commandMode":"prompt","isMeta":true,"origin":{"kind":"peer","from":"a1","senderTaskId":"a1","handback":true,"handbackReportText":"Q1: a\n\nQ2: b"}}}"#,
            #"{"type":"attachment","attachment":{"type":"queued_command","prompt":"\#(notice("a1"))","commandMode":"task-notification","origin":{"kind":"task-notification"}}}"#,
            // The Agent was idle: the hand-back is a meta user record, the notice a user record.
            #"{"type":"user","isMeta":true,"origin":{"kind":"peer","from":"a2","senderTaskId":"a2","handback":true,"handbackReportText":"Every claim holds."},"message":{"role":"user","content":"Another Claude session sent a message: framed"}}"#,
            #"{"type":"user","origin":{"kind":"task-notification"},"message":{"role":"user","content":"\#(notice("a2"))"}}"#,
            // The same task notifies again with no new hand-back: the report went with the first notice.
            #"{"type":"user","origin":{"kind":"task-notification"},"message":{"role":"user","content":"\#(notice("a2"))"}}"#,
        ]), kind: .claude)
        XCTAssertEqual(read.entries.map(Row.init), [
            Row(0, .user, "go"),
            Row(1, .notice, "Q1: a\n\nQ2: b"),
            Row(2, .notice, "Every claim holds."),
            Row(3, .notice, #"This agent's report was delivered to you as a message from "a2" (its SubagentHandback call). Read it there; it is not repeated here."#),
        ])
        XCTAssertEqual(read.entries.map { $0.notice?.taskID }, [nil, "a1", "a2", "a2"])
        XCTAssertEqual(read.entries.map(\.turn), [1, 1, 1, 1])
    }

    func testAMarkerThatRepeatsTheOneBeforeItWithNoEntryBetweenIsKeptOnce() {
        let read = TranscriptReader.conversation(in: jsonLines([
            #"{"type":"user","message":{"role":"user","content":"go"}}"#,
            #"{"type":"system","subtype":"api_error","retryAttempt":1}"#,
            #"{"type":"system","subtype":"api_error","retryAttempt":2}"#,
            #"{"type":"system","subtype":"compact_boundary"}"#,
            #"{"type":"system","subtype":"api_error","retryAttempt":3}"#,
            #"{"type":"assistant","isApiErrorMessage":true,"message":{"role":"assistant","content":[{"type":"text","text":"API Error"}]}}"#,
            #"{"type":"system","subtype":"turn_duration"}"#,
        ]), kind: .claude)
        XCTAssertEqual(read.entries.count, 2)
        XCTAssertEqual(read.markers, [Marker(before: 1, kind: .apiError), Marker(before: 1, kind: .compacted)])
    }

    func testCodexTurnsStartAtTaskStartedAndTheEventsGiveMarkers() {
        let read = TranscriptReader.conversation(in: jsonLines([
            #"{"type":"event_msg","payload":{"type":"task_started"}}"#,
            #"{"type":"event_msg","payload":{"type":"user_message","message":"one"}}"#,
            #"{"type":"event_msg","payload":{"type":"turn_aborted","reason":"interrupted"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_started"}}"#,
            #"{"type":"compacted","payload":{"message":""}}"#,
            #"{"type":"event_msg","payload":{"type":"user_message","message":"two"}}"#,
            #"{"type":"event_msg","payload":{"type":"error","message":"stream"}}"#,
            #"{"type":"event_msg","payload":{"type":"agent_message","message":"three"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_complete"}}"#,
        ]), kind: .codex)
        XCTAssertEqual(read.entries.map(\.turn), [1, 2, 2])
        XCTAssertTrue(read.entries.allSatisfy { $0.meta == nil })
        XCTAssertEqual(read.markers, [Marker(before: 1, kind: .aborted), Marker(before: 1, kind: .compacted),
                                      Marker(before: 2, kind: .apiError)])
    }

    /// As in a Codex rollout of 3 Dec: the user sent two messages from the Chat View while Codex worked.
    func testCodexMessagesSentWhileATurnRunsEachOpenATurnAndATaggedAnswerOpensNone() {
        func user(_ text: String) -> String {
            #"{"type":"event_msg","payload":{"type":"item_completed","turn_id":"t1","item":{"type":"UserMessage","content":[{"type":"text","text":"\#(text)"}]}}}"#
        }
        let read = TranscriptReader.conversation(in: jsonLines([
            #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"t1"}}"#,
            user("Install this one onto my ipad"),
            #"{"type":"event_msg","payload":{"type":"item_completed","turn_id":"t1","item":{"type":"AgentMessage","content":[{"type":"text","text":"Installed"}]}}}"#,
            user("Createa pr pls and merge it"),
            user("With swuash"),
            user(#"<send_user_message_question_reply> [{\"answer\":\"Keep waiting\"}]"#),
            #"{"type":"event_msg","payload":{"type":"task_complete","turn_id":"t1"}}"#,
            #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"t2"}}"#,
            #"{"type":"event_msg","payload":{"type":"user_message","message":"next"}}"#,
            #"{"type":"event_msg","payload":{"type":"user_message","message":"and this"}}"#,
        ]), kind: .codex)
        XCTAssertEqual(read.entries.map(\.turn), [1, 1, 2, 3, 3, 4, 5])
    }

    func testPiAndOpenCodeUserEntriesEachStartATurnAndKeepTheirCallIds() throws {
        let pi = TranscriptReader.conversation(in: jsonLines([
            #"{"type":"message","message":{"role":"user","content":[{"type":"text","text":"a"}]}}"#,
            #"{"type":"message","message":{"role":"assistant","content":[{"type":"toolCall","id":"c1","name":"read","arguments":{}}]}}"#,
            #"{"type":"message","message":{"role":"toolResult","toolCallId":"c1","toolName":"read","content":"x"}}"#,
            #"{"type":"message","message":{"role":"user","content":"b"}}"#,
        ]), kind: .pi)
        XCTAssertEqual(pi.entries.map(\.turn), [1, 1, 1, 2])
        XCTAssertEqual(pi.entries.map(\.call), [nil, "c1", "c1", nil])

        let opencode = TranscriptReader.conversation(in: try Data(contentsOf: fixture("opencode-1.19.0-export.json")), kind: .opencode)
        XCTAssertEqual(opencode.entries.map(\.turn), [1, 1, 1, 1, 1])
        XCTAssertEqual(opencode.entries[2].call, opencode.entries[3].call)
        XCTAssertNotNil(opencode.entries[2].call)
    }

    private func date(_ iso: String) throws -> Date {
        try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(iso)
    }

    private func turnFixture(_ name: String) throws -> URL {
        try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/TurnSpans"), name)
    }

    func testClaudeSpansUseTheDurationRecordAndKeepAbortAndFailureDistinct() throws {
        let read = try TranscriptReader.conversation(inFile: turnFixture("claude.jsonl"), kind: .claude)
        XCTAssertEqual(read.entries.map(\.turn), [1, 1, 2, 2, 3, 3])
        XCTAssertEqual(read.turns, [
            1: TurnSpan(turn: 1, started: try date("2026-01-01T00:00:00.100Z"),
                        ended: try date("2026-01-01T00:00:08.200Z"), durationMs: 8050, end: .done),
            2: TurnSpan(turn: 2, started: try date("2026-01-01T00:00:11.100Z"),
                        ended: try date("2026-01-01T00:00:12.600Z"), durationMs: 1500, end: .aborted),
            3: TurnSpan(turn: 3, started: try date("2026-01-01T00:00:13.100Z"),
                        ended: try date("2026-01-01T00:00:14.200Z"), durationMs: 1100, end: .failed),
        ])
        XCTAssertEqual(read.markers, [
            Marker(before: 1, kind: .apiError, at: try date("2026-01-01T00:00:05.100Z")),
            Marker(before: 2, kind: .compacted, at: try date("2026-01-01T00:00:10.100Z")),
            Marker(before: 3, kind: .aborted, at: try date("2026-01-01T00:00:12.600Z")),
            Marker(before: 5, kind: .apiError, at: try date("2026-01-01T00:00:14.200Z")),
        ])
    }

    func testATurnUpdatesOnItsOwnRecordsEvenWhenNoEntryArrives() throws {
        let data = try String(contentsOf: turnFixture("claude.jsonl"), encoding: .utf8)
        let lines = data.split(separator: "\n")
        var decoder = TranscriptDecoder(kind: .claude, collectTurnUpdates: true)
        decoder.append(Data((lines.prefix(3).joined(separator: "\n") + "\n").utf8))
        let open = TurnSpan(turn: 1, started: try date("2026-01-01T00:00:00.100Z"))
        XCTAssertEqual(decoder.takeTurnUpdates(), [open])
        XCTAssertEqual(decoder.runningTurn, open, "retry notices leave the turn open")
        decoder.append(Data((String(lines[3]) + "\n").utf8))
        XCTAssertEqual(decoder.takeTurnUpdates(), [
            TurnSpan(turn: 1, started: open.started, ended: try date("2026-01-01T00:00:08.100Z"), durationMs: 8000, end: .done),
        ], "some Transcripts end the turn with only the assistant record")
        XCTAssertEqual(decoder.entries.count, 2)
        decoder.append(Data((String(lines[4]) + "\n").utf8))
        XCTAssertEqual(decoder.takeTurnUpdates(), [
            TurnSpan(turn: 1, started: open.started, ended: try date("2026-01-01T00:00:08.200Z"), durationMs: 8050, end: .done),
        ])
        XCTAssertEqual(decoder.entries.count, 2)
        XCTAssertNil(decoder.runningTurn)
        XCTAssertEqual(decoder.takeTurnUpdates(), [])
    }

    func testCodexSpansUsePayloadTimesAndAnOlderAbortUsesItsRecordTime() throws {
        let read = try TranscriptReader.conversation(inFile: turnFixture("codex.jsonl"), kind: .codex)
        XCTAssertEqual(read.entries.map(\.turn), [1, 1, 2, 3])
        XCTAssertEqual(read.turns, [
            1: TurnSpan(turn: 1, started: try date("2026-01-01T00:00:00.000Z"),
                        ended: try date("2026-01-01T00:00:05.000Z"), durationMs: 5230, end: .done),
            2: TurnSpan(turn: 2, started: try date("2026-01-01T00:00:09.000Z"),
                        ended: try date("2026-01-01T00:00:10.000Z"), durationMs: 1400, end: .aborted),
            3: TurnSpan(turn: 3, started: try date("2026-01-01T00:00:11.000Z"),
                        ended: try date("2026-01-01T00:00:12.400Z"), end: .aborted),
        ])
        XCTAssertEqual(read.markers, [
            Marker(before: 2, kind: .aborted, at: try date("2026-01-01T00:00:07.600Z")),
            Marker(before: 2, kind: .compacted, at: try date("2026-01-01T00:00:08.100Z")),
            Marker(before: 3, kind: .aborted, at: try date("2026-01-01T00:00:10.600Z")),
            Marker(before: 4, kind: .aborted, at: try date("2026-01-01T00:00:12.400Z")),
        ])
    }

    func testPiSpansUseTheRecordTimeAndAnEmptyErrorEndsTheTurn() throws {
        let read = try TranscriptReader.conversation(inFile: turnFixture("pi.jsonl"), kind: .pi)
        XCTAssertEqual(read.entries.map(\.turn), [1, 1, 1, 1, 2])
        XCTAssertEqual(read.turns, [
            1: TurnSpan(turn: 1, started: try date("2026-01-01T00:00:00.100Z"),
                        ended: try date("2026-01-01T00:00:02.300Z"), durationMs: 2200, end: .done),
            2: TurnSpan(turn: 2, started: try date("2026-01-01T00:00:03.100Z"),
                        ended: try date("2026-01-01T00:00:03.400Z"), durationMs: 300, end: .failed),
        ])
        XCTAssertEqual(read.markers, [])
    }

    func testOpenCodeSpansUseTheCompletedTimeOfAnAssistantThatStopped() throws {
        let read = try TranscriptReader.conversation(inFile: turnFixture("opencode.json"), kind: .opencode)
        XCTAssertEqual(read.entries.map(\.turn), [1, 1, 1, 1, 2])
        XCTAssertEqual(read.turns, [
            1: TurnSpan(turn: 1, started: Date(timeIntervalSince1970: 1_767_225_600.100),
                        ended: Date(timeIntervalSince1970: 1_767_225_603.200), durationMs: 3100, end: .done),
            2: TurnSpan(turn: 2, started: Date(timeIntervalSince1970: 1_767_225_604.100)),
        ])
        XCTAssertEqual(read.markers, [])
    }

    /// `Fixtures/master-entry-indexes.jsonl` holds the `(index, role, tool, text)` of each Entry of each fixture, as the
    /// `master` build before this change decoded it: `muxify agent conversation --role all --full --json`.
    func testNoEntryOfAnyFixtureChangedItsIndexRoleToolOrText() throws {
        struct Line: Decodable { let fixture: String, index: Int, role: String, tool: String?, text: String }
        let lines = try String(contentsOf: fixture("master-entry-indexes.jsonl"), encoding: .utf8).split(separator: "\n")
            .map { try JSONDecoder().decode(Line.self, from: Data($0.utf8)) }
        let names = Set(lines.map(\.fixture))
        XCTAssertGreaterThanOrEqual(names.count, 6)
        for name in names.sorted() {
            let kind = try XCTUnwrap(AgentKind(rawValue: String(name.prefix { $0 != "-" })), name)
            let entries = try kind == .opencode
                ? TranscriptReader.conversation(in: Data(contentsOf: fixture(name)), kind: kind).entries
                : TranscriptReader.conversation(inFile: fixture(name), kind: kind).entries
            XCTAssertEqual(entries.map { "\($0.index) \($0.role.rawValue) \($0.tool ?? "-") \($0.text)" },
                           lines.filter { $0.fixture == name }.map { "\($0.index) \($0.role) \($0.tool ?? "-") \($0.text)" }, name)
        }
    }

    func testTheDecoderGivesTheSameConversationWhereverTheBytesAreCut() throws {
        for (name, kind) in [("claude-2.1.332.jsonl", AgentKind.claude), ("codex-0.170.0.jsonl", .codex), ("pi-v3.jsonl", .pi)] {
            let data = try Data(contentsOf: fixture(name))
            let whole = TranscriptReader.conversation(in: data, kind: kind)
            XCTAssertFalse(whole.entries.isEmpty, name)
            for step in [1, 7, 4096] {
                var decoder = TranscriptDecoder(kind: kind)
                var offset = 0
                while offset < data.count {
                    decoder.append(data[offset..<min(offset + step, data.count)])
                    offset += step
                }
                decoder.append(Data(), endOfInput: true)
                XCTAssertEqual(decoder.entries, whole.entries, "\(name) in pieces of \(step) bytes")
                XCTAssertEqual(decoder.markers, whole.markers, "\(name) in pieces of \(step) bytes")
                XCTAssertEqual(decoder.turns, whole.turns, "\(name) in pieces of \(step) bytes")
            }
        }
    }

    func testAnUnknownRecordAndACutLastLineGiveNoEntryAndNoMarker() throws {
        let known = #"{"type":"user","message":{"role":"user","content":"hi"}}"#
        let unknown = [#"{"type":"future-record","subtype":"compact_boundary"}"#, #"{"type":"system","subtype":"something_new"}"#,
                       #"{"payload":{"type":"turn_aborted"}}"#]
        let cut = #"{"type":"system","subtype":"compact_boundary""#
        let file = try temporaryFolder().appendingPathComponent("t.jsonl")
        try Data(([known] + unknown + [cut]).joined(separator: "\n").utf8).write(to: file)
        let read = try TranscriptReader.conversation(inFile: file, kind: .claude)
        XCTAssertEqual(read.entries.map(Row.init), [Row(0, .user, "hi")])
        XCTAssertEqual(read.markers, [])
        XCTAssertEqual(TranscriptReader.conversation(in: Data(unknown.joined(separator: "\n").utf8), kind: .codex).markers, [],
                       "a payload without a type is not a Codex event")
    }

    func testRootsHonorTheVendorFoldersFromTheEnvironmentAndFindEachTranscript() throws {
        let home = try temporaryFolder()
        let claudeHome = home.appendingPathComponent("elsewhere/claude")
        let roots = TranscriptRoots(environment: ["CLAUDE_CONFIG_DIR": claudeHome.path, "CODEX_HOME": ""], home: home)
        XCTAssertEqual(roots.claude.path, claudeHome.appendingPathComponent("projects").path)
        XCTAssertEqual(roots.codex.path, home.appendingPathComponent(".codex/sessions").path)
        XCTAssertNil(roots.folder(for: .opencode))

        let files: [(AgentConversation, URL)] = [
            (AgentConversation(kind: .claude, id: "c-1"), roots.claude.appendingPathComponent("-work/c-1.jsonl")),
            (AgentConversation(kind: .codex, id: "x-1"), roots.codex.appendingPathComponent("2026/10/rollout-2026-10-18T09-00-00-x-1.jsonl")),
            (AgentConversation(kind: .pi, id: "p-1"), roots.pi.appendingPathComponent("--work--/2026-10-18T09-00-00Z_p-1.jsonl")),
        ]
        for (conversation, file) in files {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
        }
        for (conversation, file) in files {
            XCTAssertEqual(roots.transcript(of: conversation, recorded: nil)?.resolvingSymlinksInPath(), file.resolvingSymlinksInPath(), "\(conversation)")
            XCTAssertEqual(roots.kind(ofTranscriptAt: file), conversation.kind)
            XCTAssertEqual(roots.kind(ofTranscriptAt: URL(fileURLWithPath: Folder.local(file.path).real)), conversation.kind,
                           "through the temporary folder's /private symlink")
        }
        XCTAssertNil(roots.transcript(of: AgentConversation(kind: .claude, id: "other"), recorded: nil))
        XCTAssertNil(roots.transcript(of: AgentConversation(kind: .claude, id: "../c-1"), recorded: "/etc/passwd"), "an unsafe id reads nothing")
        XCTAssertNil(roots.kind(ofTranscriptAt: home.appendingPathComponent("notes.jsonl")))
    }

    func testARecordedTranscriptWinsOverTheWalkWhenItNamesTheConversationsFile() throws {
        let home = try temporaryFolder()
        let roots = TranscriptRoots(environment: [:], home: home)
        let walkedFile = roots.claude.appendingPathComponent("-work/c-1.jsonl")
        let outsideFile = home.appendingPathComponent("outside/c-1.jsonl")
        let wrongName = home.appendingPathComponent("outside/c-2.jsonl")
        for file in [walkedFile, outsideFile, wrongName] {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
        }
        let conversation = AgentConversation(kind: .claude, id: "c-1")
        func found(_ conversation: AgentConversation, _ recorded: String) -> URL? {
            roots.transcript(of: conversation, recorded: recorded)?.resolvingSymlinksInPath()
        }
        let walked = walkedFile.resolvingSymlinksInPath(), outside = outsideFile.resolvingSymlinksInPath()
        XCTAssertEqual(found(conversation, outside.path), outside, "the recorded file, though outside the folder")
        XCTAssertEqual(found(conversation, wrongName.path), walked, "a name without the id falls back to the walk")
        XCTAssertEqual(found(conversation, home.appendingPathComponent("gone/c-1.jsonl").path), walked,
                       "a missing file falls back to the walk")
        XCTAssertEqual(found(conversation, outside.deletingLastPathComponent().path), walked, "a folder is not a file")
        XCTAssertEqual(found(conversation, ""), walked)
        let codex = AgentConversation(kind: .codex, id: "x-1")
        let rollout = home.appendingPathComponent("outside/rollout-x-1.jsonl")
        try Data().write(to: rollout)
        XCTAssertEqual(found(codex, rollout.path), rollout.resolvingSymlinksInPath())
        XCTAssertNil(found(codex, outside.path), "a Claude file name is not a Codex rollout name")
    }

    func testATopicGivesTheConversationsOfItsLivePanesThenOfItsRememberedWindowsAndPanesOnce() {
        var topic = TopicRecord(id: "topic")
        topic.sessions = [.object(["windows": .array([
            .object(["agent": .string("claude"), "agent_conversation": .string("live"),
                     "panes": .array([.object(["agent": .string("pi"), "agent_conversation": .string("side")])])]),
            .object(["agent": .string("codex"), "agent_conversation": .string("old")]),
            .object(["agent": .string("nobody"), "agent_conversation": .string("a named agent")]),
            .object(["agent": .string("not a name"), "agent_conversation": .string("unknown kind")]),
        ])])]
        let window = TmuxWindow.fixture(name: "", path: "/", command: "", topicID: "topic", sessionPath: "/", activePaneID: "%1")
        let pane = TmuxPane(id: "%1", windowID: "@1", command: "claude", agent: "claude", agentStatus: "working", unread: false,
                            agentConversation: "live")
        let snapshot = TmuxSnapshot(windows: [window], clients: [], panes: [pane], lastWindowID: nil, serverRunning: true)
        XCTAssertEqual(topic.agentConversations(in: snapshot), [
            AgentConversation(kind: .claude, id: "live"),
            AgentConversation(kind: .pi, id: "side"),
            AgentConversation(kind: .codex, id: "old"),
            AgentConversation(kind: .named("nobody"), id: "a named agent"),
        ])
    }
}
