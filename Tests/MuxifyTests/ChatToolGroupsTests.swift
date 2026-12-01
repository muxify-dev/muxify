import XCTest
@testable import MuxifyCore

/// How a run of tool rows folds into one Tool group row, and how a group opens into the rows that the list draws.
final class ChatToolGroupsTests: XCTestCase {
    private func entry(_ index: Int, _ role: Entry.Role, tool: String? = nil, text: String = "{}", call: String? = nil) -> ConversationEntry {
        ConversationEntry(entry: Entry(index: index, at: nil, role: role, tool: tool, text: text, call: call, turn: 1))
    }

    /// A tool row of the call at `index`, with its result unless `running`.
    private func tool(_ index: Int, _ name: String, input: String = "{}", running: Bool = false) -> ChatRowItem {
        let call = entry(index, .toolCall, tool: name, text: input, call: "c\(index)")
        let result = running ? nil : entry(index + 1, .toolResult, tool: name, text: "ok", call: "c\(index)")
        return ChatRowItem(id: "chat-row-\(index)", index: index, row: .tool(call: call, result: result))
    }

    private func text(_ index: Int) -> ChatRowItem {
        ChatRowItem(id: "chat-row-\(index)", index: index, row: .assistant(entry(index, .assistant, text: "words")))
    }

    private func thread(_ index: Int) -> ChatRowItem {
        let ref = ThreadRef(id: "t\(index)", kind: .claude, title: "Find")
        return ChatRowItem(id: "chat-row-\(index)", index: index, row: .thread(ref, call: entry(index, .toolCall, tool: "Agent", call: "c\(index)"), result: nil))
    }

    private func shape(_ rows: [ChatRowItem]) -> [String] {
        rows.map { item in
            if case .toolGroup(let key, let members) = item.row { return "\(key)[\(members.map(\.id).joined(separator: ","))]" }
            return item.id + (item.isIndented ? " (in)" : "")
        }
    }

    func testARunOfTwoOrMoreToolRowsBecomesOneGroupKeyedByItsFirstEntryAndOneToolRowStaysOne() {
        let rows = [text(0), tool(1, "Read"), tool(3, "Grep"), tool(5, "Edit"), text(7), tool(8, "Bash"), text(10)]
        XCTAssertEqual(shape(ChatToolGroups.grouped(rows)), ["chat-row-0", "group 1[chat-row-1,chat-row-3,chat-row-5]", "chat-row-7", "chat-row-8", "chat-row-10"])
        XCTAssertEqual(ChatToolGroups.grouped(rows).map(\.id), ["chat-row-0", "chat-group-1", "chat-row-7", "chat-row-8", "chat-row-10"])
        XCTAssertEqual(ChatToolGroups.grouped(rows)[1].index, 1)
    }

    func testAThreadRowAMarkerAndAPendingRowEachEndARun() {
        let marker = ChatRowItem(id: "chat-marker-5-compacted", index: 5, row: .marker(.compacted, entry: nil))
        let pending = ChatRowItem(id: "pending-1", index: 9, row: .pending(text: "hi", status: "sending"))
        let rows = [tool(1, "Read"), thread(3), tool(4, "Read"), tool(6, "Grep"), marker, tool(7, "Edit"), pending]
        XCTAssertEqual(shape(ChatToolGroups.grouped(rows)), ["chat-row-1", "chat-row-3", "group 4[chat-row-4,chat-row-6]", "chat-marker-5-compacted", "chat-row-7", "pending-1"])
    }

    func testAGroupKeepsItsKeyAsTheRunGrows() {
        let before = ChatToolGroups.grouped([tool(1, "Read"), tool(3, "Grep")])
        let after = ChatToolGroups.grouped([tool(1, "Read"), tool(3, "Grep"), tool(5, "Edit")])
        XCTAssertEqual(before.map(\.id), after.map(\.id))
        guard case .toolGroup(let key, _) = after[0].row else { return XCTFail("no group") }
        XCTAssertEqual(key, "group 1")
    }

    func testFlattenGivesAGroupsHeaderAndOnlyWhileItIsOpenItsIndentedMembers() {
        let grouped = ChatToolGroups.grouped([text(0), tool(1, "Read"), tool(3, "Grep"), text(5)])
        XCTAssertEqual(shape(ChatToolGroups.flatten(grouped, open: [])), ["chat-row-0", "group 1[chat-row-1,chat-row-3]", "chat-row-5"])
        XCTAssertEqual(shape(ChatToolGroups.flatten(grouped, open: ["group 1"])),
                       ["chat-row-0", "group 1[chat-row-1,chat-row-3]", "chat-row-1 (in)", "chat-row-3 (in)", "chat-row-5"])
        XCTAssertEqual(shape(ChatToolGroups.flatten(grouped, open: ["group 9"])), shape(ChatToolGroups.flatten(grouped, open: [])))
    }

    func testTheClosedLabelCountsTheToolsAndNamesEachOnceWithItsCountInTheOrderTheyCame() {
        let members = [tool(1, "Read"), tool(3, "Grep"), tool(5, "Read"), tool(7, "Edit"), tool(9, "Read")]
        let words = ChatToolGroups.words(members)
        XCTAssertEqual(words.title, "Used 5 tools")
        XCTAssertEqual(words.detail, "Read ×3 · Grep · Edit")
    }

    func testTheLabelNamesTheRunningToolAndItsSummaryAndDoesNotCountIt() {
        let words = ChatToolGroups.words([tool(1, "Read"), tool(3, "Grep"), tool(5, "Bash", input: #"{"command":"make test"}"#, running: true)])
        XCTAssertEqual(words.title, "Used 2 tools, now using Bash")
        XCTAssertEqual(words.detail, "make test")
        XCTAssertEqual(ChatToolGroups.words([tool(1, "Read"), tool(3, "Bash", running: true)]).title, "Used 1 tool, now using Bash")
    }

    func testAToolRowWithNoCallNamesItsToolFromTheResult() {
        let orphan = ChatRowItem(id: "chat-row-2", index: 2, row: .tool(call: nil, result: entry(2, .toolResult, tool: "Read", text: "x", call: "c0")))
        XCTAssertEqual(ChatToolGroups.words([orphan, tool(3, "Read")]).detail, "Read ×2")
    }
}
