import AppKit
import XCTest
@testable import MuxifyCore

/// Which rows the Chat View makes from the Entries of the feed, and the words on them.
final class ChatRowItemTests: XCTestCase {
    private func entry(_ index: Int, _ role: Entry.Role, _ text: String = "", tool: String? = nil, call: String? = nil,
                       notice: Entry.Notice? = nil, turn: Int = 1) -> ConversationEntry {
        ConversationEntry(entry: Entry(index: index, at: nil, role: role, tool: tool, text: text, call: call, notice: notice, turn: turn))
    }

    @MainActor
    func testTurnLineFollowsTheLastEntryEvenWhenItsToolResultIsJoinedToAnEarlierRow() throws {
        let started = Date(timeIntervalSince1970: 0)
        let finished = TurnSpan(turn: 1, started: started, ended: started.addingTimeInterval(32), end: .done)
        let running = TurnSpan(turn: 2, started: started)
        let entries = [entry(0, .toolCall, tool: "Bash", call: "c"), entry(1, .assistant, "Waiting"),
                       entry(2, .toolResult, "ok", call: "c"), entry(3, .user, "next", turn: 2)]
        let markers = [Marker(before: 3, kind: .compacted)]
        let rows = ChatRowItem.rows(entries: entries, markers: markers, turns: [1: finished, 2: running])
        XCTAssertEqual(rows.map(\.id), ["chat-row-0", "chat-row-1", "chat-turn-1", "chat-marker-3-compacted", "chat-row-3"])
        let item = try XCTUnwrap(rows.first { $0.id == "chat-turn-1" })
        let row = ChatRowView(item: item, isOpen: false, fontSize: 13) { _ in XCTFail("a turn line took a press") }
        XCTAssertEqual(row.accessibilityRole(), .staticText)
        XCTAssertTrue(row.accessibilityLabel()?.hasPrefix("Worked 32 s · ") == true)
    }

    func testACommandItsOutputAndANoticeEachHaveARowAndAnEmptyOutputHasNone() {
        let notice = Entry.Notice(status: "completed", summary: "Agent done", toolUses: 2, durationMs: 90_000)
        let rows = ChatRowItem.rows(entries: [
            entry(0, .command, "/cost"), entry(1, .commandOutput, "Total cost: $1"), entry(2, .commandOutput, ""),
            entry(3, .notice, "result", notice: notice),
        ], markers: [])
        XCTAssertEqual(rows.map(\.id), ["chat-row-0", "chat-row-1", "chat-row-3"])
        XCTAssertEqual(rows.map(\.row), [.command(entry(0, .command, "/cost")), .commandOutput(entry(1, .commandOutput, "Total cost: $1")),
                                         .notice(entry(3, .notice, "result", notice: notice))])
    }

    func testANoticeIconFollowsItsStatusAndItsUsageNamesToolsAndMinutes() {
        XCTAssertEqual(["completed", "failed", "killed", nil].map { NoticeWords.icon(Entry.Notice(status: $0, summary: "")) }, ["✓", "✗", "•", "•"])
        XCTAssertEqual(NoticeWords.usage(Entry.Notice(summary: "", toolUses: 33, durationMs: 555_586)), "33 tools · 9 min")
        XCTAssertEqual(NoticeWords.usage(Entry.Notice(summary: "", toolUses: 1, durationMs: 4_000)), "1 tool · 4 s")
        XCTAssertEqual(NoticeWords.usage(Entry.Notice(summary: "", durationMs: 120_000)), "2 min")
        XCTAssertNil(NoticeWords.usage(Entry.Notice(summary: "done")))
        XCTAssertNil(NoticeWords.usage(nil))
    }

    /// A finished background task is one line with its summary and usage, which a press opens to its result; a
    /// compaction is a Marker line.
    @MainActor
    func testANoticeRowOpensToItsResultAtAPressAndACompactionIsAMarkerLine() throws {
        let notice = Entry.Notice(status: "completed", summary: #"Agent "Find callers" completed"#, toolUses: 33, durationMs: 555_586)
        let summary = ConversationEntry(entry: Entry(index: 2, at: nil, role: .user, text: "what came before", meta: .compactSummary, turn: 1))
        let list = ChatListContainer(chatView: ChatView(windowID: "@1"))
        list.frame = NSRect(x: 0, y: 0, width: 500, height: 400)
        list.show([entry(0, .user, "go"), entry(1, .notice, "Parse is called from 3 files.", notice: notice), summary],
                  [Marker(before: 2, kind: .compacted)], subagents: nil, pending: [], of: "a", fontSize: 13)
        func row(_ id: String) throws -> ChatRowView {
            func rows(_ view: NSView) -> [ChatRowView] { ((view as? ChatRowView).map { [$0] } ?? []) + view.subviews.flatMap(rows) }
            return try XCTUnwrap(rows(list).first { $0.item.id == id }, "no row \(id)")
        }

        let closed = try XCTUnwrap(try row("chat-row-1").accessibilityLabel())
        XCTAssertTrue(closed.contains(#"Agent "Find callers" completed"#), closed)
        XCTAssertTrue(closed.contains("33 tools · 9 min"), closed)
        XCTAssertFalse(closed.contains("Parse is called from 3 files."), "a closed notice shows its result: \(closed)")
        XCTAssertEqual(try row("chat-row-1").accessibilityValue() as? String, "closed")
        XCTAssertTrue(try row("chat-row-1").accessibilityPerformPress(), "the notice takes no press")
        XCTAssertEqual(try row("chat-row-1").accessibilityValue() as? String, "open")
        XCTAssertTrue(try row("chat-row-1").accessibilityLabel()?.contains("Parse is called from 3 files.") == true, "an open notice hides its result")

        let marker = try row("chat-marker-2-compacted").accessibilityLabel() ?? ""
        XCTAssertTrue(marker.hasPrefix("Context compacted"), "the compaction's Marker says \(marker)")
    }

    /// A tool call and its result are one row, closed with the call's summary; a press opens it to the result and closes it again.
    @MainActor
    func testAToolCallAndItsResultAreOneClosedRowThatAPressOpensToTheResult() throws {
        let list = ChatListContainer(chatView: ChatView(windowID: "@1"))
        list.frame = NSRect(x: 0, y: 0, width: 500, height: 400)
        list.show([entry(0, .user, "go"), entry(1, .toolCall, #"{"command":"ls -la"}"#, tool: "Bash", call: "c1"),
                   entry(2, .toolResult, "result-of-ls.txt", tool: "Bash", call: "c1")],
                  [], subagents: nil, pending: [], of: "a", fontSize: 13)
        func rows(_ view: NSView) -> [ChatRowView] { ((view as? ChatRowView).map { [$0] } ?? []) + view.subviews.flatMap(rows) }
        XCTAssertEqual(rows(list).map(\.item.id), ["chat-row-0", "chat-row-1"], "the result has a row of its own, or the call has none")
        func tool() throws -> ChatRowView { try XCTUnwrap(rows(list).first { $0.item.id == "chat-row-1" }) }

        XCTAssertEqual(try tool().accessibilityValue() as? String, "closed")
        let closed = try XCTUnwrap(try tool().accessibilityLabel())
        XCTAssertTrue(closed.contains("ls -la"), "the closed row does not show the call's summary: \(closed)")
        XCTAssertFalse(closed.contains("result-of-ls.txt"), "a closed row shows its result: \(closed)")
        XCTAssertTrue(try tool().accessibilityPerformPress())
        XCTAssertEqual(try tool().accessibilityValue() as? String, "open")
        XCTAssertTrue(try tool().accessibilityLabel()?.contains("result-of-ls.txt") == true, "the open row does not show its result")
        XCTAssertTrue(try tool().accessibilityPerformPress())
        XCTAssertEqual(try tool().accessibilityValue() as? String, "closed")
    }

    func testAClosedOutputKeepsThreeLinesAndOneOfThreeIsNotCut() {
        XCTAssertEqual(OutputLines.shown("a\nb\nc", isOpen: false).isCut, false)
        let cut = OutputLines.shown("a\nb\nc\nd\ne", isOpen: false)
        XCTAssertEqual(cut.text, "a\nb\nc\n…")
        XCTAssertTrue(cut.isCut)
        XCTAssertEqual(OutputLines.shown("a\nb\nc\nd\ne", isOpen: true).text, "a\nb\nc\nd\ne")
    }
}
