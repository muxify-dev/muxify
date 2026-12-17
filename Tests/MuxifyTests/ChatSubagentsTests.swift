import XCTest
@testable import MuxifyCore

/// How the Chat View draws the Host's list of sub-agents: the count of the Status line, its list, and the words of a thread
/// row. The Host decides which run (ADR 0131); these only read its list.
final class ChatSubagentsTests: XCTestCase {
    private func entry(_ index: Int, _ role: Entry.Role, tool: String? = nil, text: String = "", call: String? = nil,
                       thread: ThreadRef? = nil, notice: Entry.Notice? = nil) -> ConversationEntry {
        ConversationEntry(entry: Entry(index: index, at: nil, role: role, tool: tool, text: text, call: call, threads: thread.map { [$0] } ?? [], notice: notice, turn: 1))
    }

    /// The rows of one Agent call that started `id`, and its result when `result` is given.
    private func rows(_ id: String, at index: Int, result: String?, notice: Entry.Notice? = nil) -> [ConversationEntry] {
        let ref = ThreadRef(id: id, kind: .claude, title: "Find callers of \(id)")
        var out = [entry(index, .toolCall, tool: "Agent", text: "{}", call: "call-\(id)", thread: ref)]
        if let result { out.append(entry(index + 1, .toolResult, tool: "Agent", text: result, call: "call-\(id)")) }
        if let notice { out.append(entry(index + 2, .notice, text: "done", notice: notice)) }
        return out
    }

    private func subagent(_ id: String, parent: String? = nil, running: Bool, tools: Int = 0, now: Subagent.Now? = nil) -> Subagent {
        Subagent(thread: id, parent: parent, title: "Find callers of \(id)", name: "Explore", running: running, tools: tools, now: now)
    }

    private func task(_ id: String, owner: String? = nil, kind: BackgroundTask.Kind, title: String = "work") -> BackgroundTask {
        BackgroundTask(id: id, owner: owner, kind: kind, title: title)
    }

    func testTheCountIsTheRunningSubagentsAtEveryDepthAndNoneWithNoList() {
        let list = [subagent("a1", running: false), subagent("b2", parent: "a1", running: true), subagent("c3", parent: "b2", running: true),
                    subagent("d4", running: true)]
        XCTAssertEqual(ChatSubagents.active(subagents: list, tasks: nil), ChatSubagents.Active(subagents: 3))
        XCTAssertEqual(ChatSubagents.active(subagents: [], tasks: []), .none)
        XCTAssertEqual(ChatSubagents.active(subagents: nil, tasks: nil), .none, "a Host that sends no list has no running sub-agent")
        XCTAssertEqual(ChatSubagents.listed(nil), [])
    }

    func testTheListHasEachRunningSubagentUnderItsParentWithWhatItUses() {
        let list = [subagent("a1", running: false), subagent("d4", running: true, tools: 4, now: .init(tool: "Bash", summary: "make test")),
                    subagent("b2", parent: "a1", running: true), subagent("e5", running: false), subagent("c3", parent: "b2", running: true)]
        let listed = ChatSubagents.listed(list)
        XCTAssertEqual(listed.map(\.subagent.thread), ["a1", "b2", "c3", "d4"], "a nested one is not under its parent, or a done one with none running under it shows")
        XCTAssertEqual(listed.map(\.depth), [0, 1, 2, 0])
        XCTAssertEqual(listed.map(\.subagent.running), [false, true, true, true], "a parent that is done shows for the place of its running one")
        XCTAssertEqual(listed.map(\.nowUsing), [nil, nil, nil, "now using Bash"])
    }

    func testTheStatusWordsCountAndSayNothingWithNone() {
        XCTAssertNil(ChatSubagents.words(.none))
        XCTAssertEqual(ChatSubagents.words(.init(subagents: 1)), "1 sub-agent active")
        XCTAssertEqual(ChatSubagents.words(.init(subagents: 3)), "3 sub-agents active")
        XCTAssertEqual(ChatSubagents.words(.init(shells: 2)), "2 shells active", "a part with a count of 0 shows")
        XCTAssertEqual(ChatSubagents.words(.init(monitors: 1)), "1 monitor active")
        XCTAssertEqual(ChatSubagents.words(.init(subagents: 1, shells: 1, monitors: 1)), "1 sub-agent · 1 shell · 1 monitor active")
        XCTAssertEqual(ChatSubagents.words(.init(subagents: 1, shells: 2, monitors: 3)), "1 sub-agent · 2 shells · 3 monitors active")
        XCTAssertEqual(ChatSubagents.words(.init(subagents: 0, shells: 2, monitors: 1)), "2 shells · 1 monitor active", "the order is sub-agents, shells, monitors")
    }

    func testTasksAreCountedByKindFromTheHostsList() {
        let tasks = [task("s1", kind: .shell), task("m1", kind: .monitor), task("s2", owner: "a1", kind: .shell)]
        XCTAssertEqual(ChatSubagents.active(subagents: [subagent("a1", running: true)], tasks: tasks), .init(subagents: 1, shells: 2, monitors: 1))
        XCTAssertEqual(ChatSubagents.active(subagents: nil, tasks: tasks), .init(shells: 2, monitors: 1), "a Host that sends no sub-agents still sends tasks")
    }

    func testThePopoverHasThePanesTasksFirstAndEachSubagentsTasksOneLevelUnderIt() {
        let list = [subagent("a1", running: true), subagent("b2", parent: "a1", running: true), subagent("d4", running: true)]
        let tasks = [task("s1", owner: "b2", kind: .shell, title: "make test"), task("m1", kind: .monitor, title: "Watch the log"),
                     task("s2", owner: "a1", kind: .shell, title: "npm run dev")]
        let rows = ChatSubagents.rows(subagents: list, tasks: tasks)
        XCTAssertEqual(rows.map(\.id), ["task-m1", "subagent-a1", "task-s2", "subagent-b2", "task-s1", "subagent-d4"])
        XCTAssertEqual(rows.map(\.depth), [0, 0, 1, 1, 2, 0])
        XCTAssertEqual(rows.compactMap(\.taskWords), ["monitor · Watch the log", "shell · npm run dev", "shell · make test"])
    }

    func testASubagentThatDoesNotRunShowsForTheTaskThatRunsUnderIt() {
        let list = [subagent("a1", running: false), subagent("b2", running: false)]
        let rows = ChatSubagents.rows(subagents: list, tasks: [task("s1", owner: "a1", kind: .shell), task("s2", owner: "gone", kind: .shell)])
        XCTAssertEqual(rows.map(\.id), ["task-s2", "subagent-a1", "task-s1"], "a task of an unknown owner shows with the Pane's own, a sub-agent with a task shows dimmed, and one with nothing running does not show")
        XCTAssertEqual(ChatSubagents.rows(subagents: list, tasks: []), [])
        XCTAssertEqual(ChatSubagents.rows(subagents: nil, tasks: nil), [])
    }

    func testARunningRowSaysWhatItUsesAsAToolGroupDoesAndAFinishedOneSaysItsToolsAndTime() {
        let notice = Entry.Notice(status: "completed", summary: "done", toolUses: 33, durationMs: 555_586, taskID: "a1")
        XCTAssertEqual(ChatSubagents.words(SubagentState(subagent: subagent("a1", running: true))), "working")
        XCTAssertEqual(ChatSubagents.words(SubagentState(subagent: subagent("a1", running: true, tools: 12, now: .init(tool: "Bash", summary: "make test")))),
                       "Used 12 tools, now using Bash · make test")
        XCTAssertEqual(ChatSubagents.words(SubagentState(subagent: subagent("a1", running: true, tools: 1))), "Used 1 tool")
        XCTAssertEqual(ChatSubagents.words(SubagentState(subagent: subagent("a1", running: false, tools: 33), notice: notice)), "33 tools · 9 min")
        XCTAssertNil(ChatSubagents.words(SubagentState()))
    }

    func testSettledRowsTakeTheirStateFromTheHostsListAndNotFromTheEntries() {
        let launched = "Async agent launched successfully.\nagentId: a1"
        let notice = Entry.Notice(status: "completed", summary: "done", toolUses: 2, durationMs: 60_000, taskID: "a1")
        let entries = rows("a1", at: 0, result: launched, notice: notice) + rows("b2", at: 3, result: "It found 3 callers.")
        let items = ChatRowItem.rows(entries: entries, markers: [])
        func states(_ list: [Subagent]?) -> [SubagentState] {
            ChatSubagents.settled(items, subagents: list).compactMap { item -> SubagentState? in if case .thread(_, _, _, let state) = item.row { state } else { nil } }
        }
        // The Host says that a1 woke after its Notice, and that b2 does not run.
        let list = [subagent("a1", running: true, tools: 3), subagent("b2", running: false)]
        XCTAssertEqual(states(list), [SubagentState(subagent: list[0], notice: notice), SubagentState(subagent: list[1], notice: nil)])
        XCTAssertEqual(states(list).map(\.isRunning), [true, false])
        XCTAssertEqual(states(nil).map(\.isRunning), [false, false], "with no list from the Host a row ran")
    }
}
