import XCTest
@testable import MuxifyCore

/// Which rows the Chat View makes from the Entries of the feed, and the words on them.
final class ChatRowItemTests: XCTestCase {
    private func entry(_ index: Int, _ role: Entry.Role, _ text: String = "", tool: String? = nil, call: String? = nil,
                       notice: Entry.Notice? = nil) -> ConversationEntry {
        ConversationEntry(entry: Entry(index: index, at: nil, role: role, tool: tool, text: text, call: call, notice: notice, turn: 1))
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

    func testAClosedOutputKeepsThreeLinesAndOneOfThreeIsNotCut() {
        XCTAssertEqual(OutputLines.shown("a\nb\nc", isOpen: false).isCut, false)
        let cut = OutputLines.shown("a\nb\nc\nd\ne", isOpen: false)
        XCTAssertEqual(cut.text, "a\nb\nc\n…")
        XCTAssertTrue(cut.isCut)
        XCTAssertEqual(OutputLines.shown("a\nb\nc\nd\ne", isOpen: true).text, "a\nb\nc\nd\ne")
    }
}
