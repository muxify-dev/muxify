import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

final class RememberedSessionsTests: XCTestCase {
    private func snapshot(_ sessions: [String] = ["a", "b"], conversation: String = "conversation-1") -> TmuxSnapshot {
        let windows = sessions.enumerated().map { index, session in
            TmuxWindow.fixture(id: "@\(session)", sessionID: "$\(session)", sessionName: session, index: index, name: "editor",
                               paneTitle: "editor", path: "/work/\(session)/src", command: "codex", paneCount: 2, agent: "codex",
                               storedBrowser: StoredBrowser(tabURLs: ["https://example.com/issue"]), topicID: "topic",
                               sessionPath: "/work/\(session)", activePaneID: "%\(session)", startCommand: "codex")
        }
        let panes = sessions.map { session in
            TmuxPane(id: "%\(session)", windowID: "@\(session)", command: "codex", agent: "codex",
                     agentStatus: "working", unread: false, agentConversation: conversation)
        }
        return TmuxSnapshot(windows: windows, clients: [], panes: panes, lastWindowID: nil, serverRunning: !sessions.isEmpty)
    }

    private func windowFields(_ record: TopicRecord) throws -> JSONValue {
        let session = try XCTUnwrap(record.sessions.first)
        guard case .array(let windows) = session["windows"] else { throw CocoaError(.coderInvalidValue) }
        return try XCTUnwrap(windows.first)
    }

    func testSnapshotRecordsWindowAndConversationChanges() throws {
        let record = TopicRecord(id: "topic")
        let first = try XCTUnwrap(record.remembering(snapshot(), order: .oldestFirst))
        XCTAssertEqual(first.sessions.count, 2)
        let fields = try windowFields(first)
        XCTAssertEqual(fields["directory"], .string("/work/a/src"))
        XCTAssertEqual(fields["name"], .string("editor"))
        XCTAssertEqual(fields["panes"], .array([.object(["index": .integer(0), "directory": .string("/work/a/src"), "active": .bool(false),
                                                         "agent": .string("codex"), "agent_conversation": .string("conversation-1")])]))
        XCTAssertEqual(fields["start_command"], .string("codex"))
        XCTAssertEqual(fields["agent"], .string("codex"))
        XCTAssertEqual(fields["agent_conversation"], .string("conversation-1"))
        XCTAssertEqual(fields["browser_tabs"], .array([.string("https://example.com/issue")]))
        let changed = try XCTUnwrap(first.remembering(snapshot(conversation: "conversation-2"), order: .oldestFirst))
        XCTAssertEqual(try windowFields(changed)["agent_conversation"], .string("conversation-2"))
    }

    func testTheSaveWritesItsSessionsOverAnotherWritersAndNeverBringsBackAForgottenTopic() throws {
        let state = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: state) }
        let paths = MuxifyPaths(environment: ["XDG_STATE_HOME": state.path], home: "/nonexistent")
        let store = TopicStore(paths: paths)
        let remembered = try XCTUnwrap(TopicRecord(id: "topic").remembering(snapshot(), order: .oldestFirst))
        try store.write { try $0.create(TopicRecord(id: "topic")) }
        // Another writer changes the Sessions after the app's snapshot; the save does not compare and writes its own.
        let other = try XCTUnwrap(TopicRecord(id: "topic").remembering(snapshot(["c"]), order: .oldestFirst))
        try store.write { try $0.update("topic") { $0.sessions = other.sessions } }
        XCTAssertTrue(try store.write { try $0.remember(remembered.sessions, of: "topic") })
        XCTAssertEqual(try store.read().records.first?.sessions, remembered.sessions, "the last write wins")
        _ = try store.write { try $0.forget(["topic"]) }
        XCTAssertFalse(try store.write { try $0.remember(remembered.sessions, of: "topic") })
        XCTAssertEqual(try store.read().records, [])
    }

    func testASaveFromARecordReadBeforeAnotherProcessSettledKeepsTheSettledSessions() throws {
        let state = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: state) }
        let store = TopicStore(paths: MuxifyPaths(environment: ["XDG_STATE_HOME": state.path], home: "/nonexistent"))
        let live = snapshot(["a"])
        let open = try XCTUnwrap(TopicRecord(id: "topic").remembering(live, order: .oldestFirst))
        try store.write { try $0.create(open) }
        // The Host Server settles the Topic for the phone: it saves the record, then stops the Session.
        try store.write { try $0.update("topic") { $0.settledAt = "2026-12-06T18:05:57Z" } }
        let stopped = TmuxSnapshot(windows: [], clients: [], panes: [], lastWindowID: nil, serverRunning: true)
        // The app still reads the Topic as open, and sees the Session that it saw before stop.
        let stale = try XCTUnwrap(open.remembering(stopped, order: .oldestFirst, previously: live.windows))
        XCTAssertEqual(stale.sessions, [])
        XCTAssertFalse(try store.write { try $0.remember(stale.sessions, of: "topic") })
        XCTAssertEqual(try store.read().records.first?.sessions, open.sessions, "Reopen finds the Session that Settle remembered")
    }

    func testUnknownSessionFieldsAndWorktreeBranchSurviveSnapshotUpdates() throws {
        let data = Data(#"{"id":"topic","sessions":[{"id":"$a","name":"a","directory":"/work/a","repository_path":"/main","worktree_path":"/work/a","branch":"fix","future_session":42,"windows":[{"window_id":"@a","future_window":{"large":18446744073709551615}}]}]}"#.utf8)
        let original = try JSONDecoder().decode(TopicRecord.self, from: data)
        let updated = try XCTUnwrap(original.remembering(snapshot(["a"]), order: .oldestFirst))
        XCTAssertEqual(updated.sessions[0]["repository_path"], .string("/main"))
        XCTAssertEqual(updated.sessions[0]["worktree_path"], .string("/work/a"))
        XCTAssertEqual(updated.sessions[0]["branch"], .string("fix"))
        XCTAssertEqual(updated.sessions[0]["future_session"], .integer(42))
        XCTAssertEqual(try windowFields(updated)["future_window"]?["large"], .unsignedInteger(UInt64.max))
        XCTAssertNil(updated.remembering(snapshot(["a"]), order: .oldestFirst))
    }

    func testActivePaneOwnsConversationAndShellClearsOldAgentFields() throws {
        var live = snapshot(["a"])
        live.panes.insert(TmuxPane(id: "%other", windowID: "@a", command: "claude", agent: "claude",
                                  agentStatus: "done", unread: true, agentConversation: "wrong-conversation"), at: 0)
        let active = try XCTUnwrap(TopicRecord(id: "topic").remembering(live, order: .oldestFirst))
        XCTAssertEqual(try windowFields(active)["agent_conversation"], .string("conversation-1"))
        live.panes[1] = TmuxPane(id: "%a", windowID: "@a", command: "zsh", agent: "codex",
                                 agentStatus: "done", unread: false, agentConversation: "stale")
        let shell = try XCTUnwrap(active.remembering(live, order: .oldestFirst))
        XCTAssertNil(try windowFields(shell)["agent"])
        XCTAssertNil(try windowFields(shell)["agent_conversation"])
    }
}
