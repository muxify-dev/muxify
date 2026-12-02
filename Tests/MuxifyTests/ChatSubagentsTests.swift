import XCTest
@testable import MuxifyCore

/// Which sub-agents of a conversation still run, and the words a thread row and the Status line say about them.
final class ChatSubagentsTests: XCTestCase {
    private func entry(_ index: Int, _ role: Entry.Role, tool: String? = nil, text: String = "", call: String? = nil,
                       thread: ThreadRef? = nil, notice: Entry.Notice? = nil) -> ConversationEntry {
        ConversationEntry(entry: Entry(index: index, at: nil, role: role, tool: tool, text: text, call: call, threads: thread.map { [$0] } ?? [], notice: notice, turn: 1))
    }

    /// The rows of one Agent call that started `id`, and its result when `result` is given.
    private func rows(_ id: String, at index: Int, result: String?, notice: Entry.Notice? = nil, input: String = "{}") -> [ConversationEntry] {
        let ref = ThreadRef(id: id, kind: .claude, title: "Find callers of \(id)")
        var out = [entry(index, .toolCall, tool: "Agent", text: input, call: "call-\(id)", thread: ref)]
        if let result { out.append(entry(index + 1, .toolResult, tool: "Agent", text: result, call: "call-\(id)")) }
        if let notice { out.append(entry(index + 2, .notice, text: "done", notice: notice)) }
        return out
    }

    private func running(_ entries: [ConversationEntry], activity: [ThreadActivity] = []) -> [ChatSubagents.Running] {
        ChatSubagents.running(ChatRowItem.rows(entries: entries, markers: []), activity: Dictionary(uniqueKeysWithValues: activity.map { ($0.thread, $0) }))
    }

    private let launched = "Async agent launched successfully.\nagentId: a1"

    func testACallWithNoResultRunsAndOneWithAnAnswerIsDone() {
        XCTAssertEqual(running(rows("a1", at: 0, result: nil)).map(\.ref.id), ["a1"])
        XCTAssertEqual(running(rows("a1", at: 0, result: "It found 3 callers.")), [])
    }

    func testABackgroundLaunchKeepsRunningUntilANoticeNamesItsThread() {
        XCTAssertEqual(running(rows("a1", at: 0, result: launched)).map(\.ref.id), ["a1"], "the launch result ended the sub-agent")
        let other = Entry.Notice(status: "completed", summary: "Agent done", toolUses: 3, durationMs: 90_000, taskID: "zz")
        XCTAssertEqual(running(rows("a1", at: 0, result: launched, notice: other)).map(\.ref.id), ["a1"], "a notice of another task ended it")
        let notice = Entry.Notice(status: "completed", summary: "Agent done", toolUses: 3, durationMs: 90_000, taskID: "a1")
        XCTAssertEqual(running(rows("a1", at: 0, result: launched, notice: notice)), [])
    }

    func testAnOldFeedWithNoTaskIdKeepsABackgroundLaunchRunning() {
        let old = Entry.Notice(status: "completed", summary: "Agent done", toolUses: 3, durationMs: 90_000)
        XCTAssertEqual(running(rows("a1", at: 0, result: launched, notice: old)).map(\.ref.id), ["a1"])
    }

    func testTheListHasEachRunningSubagentInOrderWithItsNameAndWhatItUses() {
        let entries = rows("a1", at: 0, result: launched, input: #"{"subagent_type":"Explore"}"#) + rows("b2", at: 3, result: nil)
            + rows("c3", at: 5, result: "finished")
        let list = running(entries, activity: [ThreadActivity(thread: "a1", tools: 4, now: .init(tool: "Bash", summary: "make test"))])
        XCTAssertEqual(list.map(\.ref.id), ["a1", "b2"])
        XCTAssertEqual(list.map(\.name), ["Explore", "Claude Code"])
        XCTAssertEqual(list.map(\.nowUsing), ["now using Bash", nil])
    }

    func testACallThatStartedSeveralSubagentsDrawsAThreadRowForEachAndCountsEachAsActive() {
        let refs = ["a1", "b2"].map { ThreadRef(id: $0, kind: .named("membr"), title: $0) }
        let call = ConversationEntry(entry: Entry(index: 0, at: nil, role: .toolCall, tool: "spawn", text: "{}", call: "c", threads: refs, turn: 1))
        let items = ChatRowItem.rows(entries: [call], markers: [])
        XCTAssertEqual(items.map(\.id), ["chat-row-0", "chat-row-0-thread-1"])
        XCTAssertEqual(ChatSubagents.running(items, activity: [:]).map(\.ref.id), ["a1", "b2"])
        let answered = ConversationEntry(entry: Entry(index: 1, at: nil, role: .toolResult, tool: "spawn", text: "ok", call: "c", turn: 1))
        let settled = ChatRowItem.rows(entries: [call, answered], markers: [])
        XCTAssertEqual(ChatSubagents.running(settled, activity: [:]), [], "the one result ends the call's sub-agents")
        XCTAssertEqual(settled.count, 2)
    }

    func testTheStatusWordsCountAndSayNothingWithNone() {
        XCTAssertNil(ChatSubagents.words(count: 0))
        XCTAssertEqual(ChatSubagents.words(count: 1), "1 sub-agent active")
        XCTAssertEqual(ChatSubagents.words(count: 3), "3 sub-agents active")
    }

    func testARunningRowSaysWhatItUsesAsAToolGroupDoesAndAFinishedOneSaysItsToolsAndTime() {
        let notice = Entry.Notice(status: "completed", summary: "done", toolUses: 33, durationMs: 555_586, taskID: "a1")
        XCTAssertEqual(ChatSubagents.words(SubagentState(isRunning: true)), "working")
        XCTAssertEqual(ChatSubagents.words(SubagentState(isRunning: true, activity: ThreadActivity(thread: "a1", tools: 12, now: .init(tool: "Bash", summary: "make test")))),
                       "Used 12 tools, now using Bash · make test")
        XCTAssertEqual(ChatSubagents.words(SubagentState(isRunning: true, activity: ThreadActivity(thread: "a1", tools: 1))), "Used 1 tool")
        XCTAssertEqual(ChatSubagents.words(SubagentState(notice: notice)), "33 tools · 9 min")
        XCTAssertNil(ChatSubagents.words(SubagentState()))
    }

    func testSettledRowsCarryTheStateOfEachThreadRow() {
        let notice = Entry.Notice(status: "completed", summary: "done", toolUses: 2, durationMs: 60_000, taskID: "a1")
        let entries = rows("a1", at: 0, result: launched, notice: notice) + rows("b2", at: 3, result: launched)
        let activity = ["b2": ThreadActivity(thread: "b2", tools: 1)]
        let settled = ChatSubagents.settled(ChatRowItem.rows(entries: entries, markers: []), activity: activity)
        let states = settled.compactMap { item -> SubagentState? in if case .thread(_, _, _, let state) = item.row { state } else { nil } }
        XCTAssertEqual(states, [SubagentState(isRunning: false, activity: nil, notice: notice),
                                SubagentState(isRunning: true, activity: activity["b2"], notice: nil)])
    }
}
