import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

final class TopicLifecycleTests: XCTestCase {
    private var topic: TopicRecord { TopicRecord(id: "topic", title: "Fix", slug: "fix") }
    private func window(_ n: Int = 1, name: String = "debug/fix", id: String? = nil) -> TmuxWindow {
        .fixture(id: id ?? "@\(n)", sessionID: "$\(n)", sessionName: name, path: "/work/game", topicID: "topic",
                 sessionPath: "/work/game")
    }
    private func snapshot(_ windows: [TmuxWindow], running: Bool = true) -> TmuxSnapshot {
        TmuxSnapshot(windows: windows, clients: [], panes: [], serverRunning: running)
    }
    private func remembered() throws -> TopicRecord {
        try XCTUnwrap(topic.remembering(snapshot([window(), window(2, name: "debug+2/fix")]), order: .oldestFirst))
    }

    func testSettleDefaultsEverySessionToKillAndAKeptSessionRestoresItsBaseName() throws {
        let live = snapshot([window(), window(2, name: "debug+2/fix")])
        let choices = TopicSettleSession.choices(topic: topic, snapshot: live, sessionPaths: [])
        XCTAssertEqual(choices.map(\.disposition), [.kill, .kill])
        XCTAssertTrue(choices.allSatisfy { !$0.removeWorktree })
        let edit = TopicSettlePlan(topic: topic, snapshot: live, sessionPaths: [], choices: []).edit
        XCTAssertNotNil(edit.record?.settledAt)
        XCTAssertEqual(edit.record?.sessions.count, 2)
        XCTAssertTrue(edit.commands.contains(.tmux(["rename-session", "-t", "$1", "debug"])))
        XCTAssertFalse(edit.commands.contains { if case .tmux(let args) = $0 { return args.first == "kill-session" }; return false })
    }

    func testExplicitKillSavesLayoutBeforeStoppingSessions() throws {
        let live = snapshot([window()])
        var choices = TopicSettleSession.choices(topic: topic, snapshot: live, sessionPaths: [])
        choices[0].disposition = .kill
        let edit = TopicSettlePlan(topic: topic, snapshot: live, sessionPaths: [], choices: choices).edit
        XCTAssertEqual(edit.commands, [.tmux(["kill-session", "-t", "$1"])])
        XCTAssertEqual(edit.record?.sessions.first?["name"], .string("debug/fix"))
    }

    func testConfirmedClosureRemovesOnlyObservedSessionAndFinalClosureMakesEmpty() throws {
        let saved = try remembered()
        let updated = try XCTUnwrap(saved.remembering(snapshot([window(2, name: "debug+2/fix")]), order: .oldestFirst,
            previously: [window(), window(2, name: "debug+2/fix")]))
        XCTAssertEqual(updated.sessions.count, 1)
        XCTAssertEqual(updated.sessions.first?["id"], .string("$2"))
        let empty = try XCTUnwrap(updated.remembering(snapshot([]), order: .oldestFirst, previously: [window(2, name: "debug+2/fix")]))
        XCTAssertTrue(empty.sessions.isEmpty)
        let reopened = try TopicReopenPlan(topic: empty, records: [empty], windows: [], sessionPaths: [], folders: .empty, remakesWorktrees: true).edit
        XCTAssertTrue(reopened.commands.isEmpty)
        XCTAssertEqual(reopened.selection, .emptyTopic("topic"))
    }

    func testUnavailableServerAndInitialInventoryPreserveMissingLayouts() throws {
        let saved = try remembered()
        XCTAssertNil(saved.remembering(snapshot([], running: false), order: .oldestFirst, previously: [window()]))
        XCTAssertNil(saved.remembering(snapshot([]), order: .oldestFirst))
        let partial = saved.remembering(snapshot([window()]), order: .oldestFirst) ?? saved
        XCTAssertEqual(partial.sessions.count, 2)
        XCTAssertNil(partial.remembering(snapshot([window()]), order: .oldestFirst, previously: [window()]),
            "a later complete read must not silently erase a Session never seen on this connection")
    }

    func testReopenAfterARestartRemembersOnlyTheWindowsItMade() throws {
        func session(_ ids: [Int]) -> [TmuxWindow] { ids.map { window(id: "@\($0)") } }
        let beforeRestart = try XCTUnwrap(topic.remembering(snapshot(session([12, 14, 4, 5])), order: .oldestFirst))
        let reopened = try XCTUnwrap(beforeRestart.remembering(snapshot(session([10, 11, 12, 13])), order: .oldestFirst))
        let windows = reopened.sessions.first?["windows"]?.array?.compactMap { $0["window_id"]?.string }
        XCTAssertEqual(windows, ["@10", "@11", "@12", "@13"], "a Window from the earlier server must not come back as a copy")
        XCTAssertEqual(reopened.sessions.count, 1)
    }

    func testReopenPreservesNamesAndDisambiguatesOnlyOccupiedSessionWithoutAdoption() throws {
        let saved = try remembered()
        var other = window(9)
        other.topicID = nil
        let edit = try TopicReopenPlan(topic: saved, records: [saved], windows: [other], sessionPaths: [], folders: .empty, remakesWorktrees: true).edit
        let names = edit.commands.compactMap { command -> String? in
            if case .reopenSession(let name, _, _) = command { return name }; return nil
        }
        XCTAssertEqual(names, ["debug+3/fix", "debug+2/fix"])
        XCTAssertEqual(edit.savedCompletionRecord?.slug, "fix")
        XCTAssertEqual(edit.savedCompletionRecord?.sessions.compactMap { $0["id"]?.string }, saved.sessions.compactMap { $0["id"]?.string })
        XCTAssertTrue(edit.commands.contains(.tmux(["set-option", "-t", "=debug+3/fix:", "@muxify_session_id", "$1"])))
    }

    func testExternalRenameRemainsAuthoritativeAndIdentityKeepsProvenance() throws {
        var saved = try remembered()
        var fields = try XCTUnwrap(saved.sessions[0].object)
        fields["worktree_created"] = .bool(true)
        fields["base"] = .string("abc")
        saved.sessions[0] = .object(fields)
        let next = try XCTUnwrap(saved.remembering(snapshot([window(name: "custom")]), order: .oldestFirst))
        XCTAssertEqual(next.sessions.first?["name"], .string("custom"))
        XCTAssertEqual(next.sessions.first?["base_name"], .string("custom"))
        XCTAssertEqual(next.sessions.first?["base"], .string("abc"))
    }

    func testConfirmedKillDoesNotEraseAnotherSessionNeverSeenOnThisConnection() throws {
        let saved = try remembered()
        let remaining = try XCTUnwrap(saved.remembering(snapshot([]), order: .oldestFirst, previously: [window()]))
        XCTAssertEqual(remaining.sessions.compactMap { $0["name"]?.string }, ["debug+2/fix"])
    }

    func testReopenAfterKeepCreatesNewIdentityInsteadOfAliasingTheStillRunningOriginal() throws {
        let live = snapshot([window()])
        let settled = try XCTUnwrap(TopicSettlePlan(topic: topic, snapshot: live, sessionPaths: [], choices: []).edit.record)
        var kept = window(name: "debug")
        kept.topicID = nil
        let edit = try TopicReopenPlan(topic: settled, records: [settled], windows: [kept], sessionPaths: [], folders: .empty, remakesWorktrees: true).edit
        let saved = try XCTUnwrap(edit.savedCompletionRecord?.sessions.first)
        XCTAssertNotEqual(saved["id"], .string(kept.sessionRecordID))
        XCTAssertEqual(saved["name"], .string("debug/fix"))
        XCTAssertTrue(edit.commands.contains(.tmux(["set-option", "-t", "=debug/fix:", "@muxify_session_id", try XCTUnwrap(saved["id"]?.string)])))
    }

    func testSplitWindowRestoresLayoutAgentBrowserAndTypesProgramWithoutExecuting() throws {
        var source = window()
        source.activePaneID = "%3"
        source.layout = "5e2c,160x40,0,0{80x40,0,0,1,79x40,81,0[79x20,81,0,2,79x19,81,21,3]}"
        source.storedBrowser = StoredBrowser(tabURLs: ["https://example.com"], layout: PanelLayout(shown: .browser))
        var live = snapshot([source])
        live.panes = [TmuxPane(id: "%1", windowID: "@1", index: 0, path: "/work/game", command: "claude", agent: "claude", agentStatus: "done", unread: false, agentConversation: "abc"),
            TmuxPane(id: "%2", windowID: "@1", index: 1, path: "/work/game/web", command: "node", agent: "", agentStatus: "", unread: false, tty: "/dev/ttys011"),
            TmuxPane(id: "%3", windowID: "@1", index: 2, isActive: true, path: "/work/game", command: "zsh", agent: "", agentStatus: "", unread: false)]
        live.commandLines = PaneCommandLines().updating(for: live) { "710 710 710 ttys011 node server.js\n" }
        let saved = try XCTUnwrap(topic.remembering(live, order: .oldestFirst))
        let edit = try TopicReopenPlan(topic: saved, records: [saved], windows: [], sessionPaths: [], folders: .empty, remakesWorktrees: true).edit
        XCTAssertTrue(edit.commands.contains(.tmux(["select-layout", "-t", "=debug/fix:$", source.layout])))
        XCTAssertTrue(edit.commands.contains(.tmux(["set-option", "-p", "-t", "=debug/fix:$.+1", Tmux.pendingStartOption, "claude claude --resume 'abc'"])))
        XCTAssertTrue(edit.commands.contains(.sendKeys(target: "=debug/fix:$.+2", keys: ["node server.js"], literal: true)))
        XCTAssertFalse(edit.commands.contains(.sendKeys(target: "=debug/fix:$.+2", keys: ["Enter"], literal: false)))
        XCTAssertTrue(edit.commands.contains(.tmux(source.storedBrowser.setOptionArgs(windowID: "=debug/fix:$"))))
        let fresh = try TopicReopenPlan(topic: saved, records: [saved], windows: [], sessionPaths: [], folders: .empty, remakesWorktrees: true, choice: .startFresh).edit
        XCTAssertFalse(fresh.commands.contains { command in
            switch command {
            case .sendKeys: return true
            case .tmux(let arguments): return arguments.contains(Tmux.pendingStartOption)
            default: return false
            }
        }, "Start Fresh types and leaves nothing")
    }

    func testReopenStartsEachProgramTheWayItsPaneSaid() throws {
        var source = window()
        source.activePaneID = "%1"
        source.layout = "5e2c,160x40,0,0{80x40,0,0,1,79x40,81,0[79x20,81,0,2,79x19,81,21,3]}"
        var live = snapshot([source])
        live.panes = [
            TmuxPane(id: "%1", windowID: "@1", index: 0, isActive: true, path: "/work/game", command: "2.1.289", agent: "claude",
                     agentStatus: "done", unread: false, agentConversation: "abc", tty: "/dev/ttys010", agentLauncher: "claude-personal"),
            TmuxPane(id: "%2", windowID: "@1", index: 1, path: "/work/game", command: "bun", agent: "claude", agentStatus: "done",
                     unread: false, tty: "/dev/ttys011", resumeCommand: "membr default", resumePID: "711"),
            TmuxPane(id: "%3", windowID: "@1", index: 2, path: "/work/game", command: "bun", agent: "claude", agentStatus: "done",
                     unread: false, tty: "/dev/ttys012"),
        ]
        live.commandLines = PaneCommandLines().updating(for: live) {
            "710 710 710 ttys010 vakhter run -- claude\n711 711 711 ttys011 bun /home/me/.local/bin/membr\n712 712 712 ttys012 bun /home/me/.local/bin/membr\n"
        }
        let saved = try XCTUnwrap(topic.remembering(live, order: .oldestFirst))
        let edit = try TopicReopenPlan(topic: saved, records: [saved], windows: [], sessionPaths: [], folders: .empty, remakesWorktrees: true).edit
        let started = edit.commands.compactMap { command -> String? in
            switch command {
            case .sendKeys(let target, let keys, _): return "typed " + target + " " + keys.joined(separator: " ")
            case .tmux(let arguments) where arguments.contains(Tmux.pendingStartOption):
                return "waits " + arguments[3] + " " + arguments[5]
            default: return nil
            }
        }
        XCTAssertEqual(started, [
            "waits =debug/fix:$.+1 claude claude-personal --resume 'abc'",
            "waits =debug/fix:$.+2 - membr default",
            "typed =debug/fix:$ bun /home/me/.local/bin/membr",
        ], "the Launcher resumes the Agent and the Resume Command runs once the Terminal shows the Window; a Claude mark with no conversation is typed by its command line")
    }

    func testReopenLeavesEachAgentsKindWithItsStartAndRecordsNoStartBeforeTheTerminalTypesIt() throws {
        var source = window()
        source.activePaneID = "%1"
        source.layout = "5e2c,160x40,0,0{80x40,0,0,1,79x40,81,0[79x20,81,0,2,79x19,81,21,3]}"
        var live = snapshot([source])
        live.panes = [
            TmuxPane(id: "%1", windowID: "@1", index: 0, isActive: true, path: "/work/game", command: "2.1.289", agent: "claude",
                     agentStatus: "done", unread: false, agentConversation: "abc", tty: "/dev/ttys010", agentLauncher: "claude-personal"),
            TmuxPane(id: "%2", windowID: "@1", index: 1, path: "/work/game", command: "bun", agent: "claude", agentStatus: "done",
                     unread: false, tty: "/dev/ttys011", resumeCommand: "claude --resume 0d3a1c1e-7b1d-4c6e-9a55-3f2f2f1b9a10", resumePID: "711"),
            TmuxPane(id: "%3", windowID: "@1", index: 2, path: "/work/game", command: "node", agent: "", agentStatus: "", unread: false, tty: "/dev/ttys012"),
        ]
        live.commandLines = PaneCommandLines().updating(for: live) {
            "710 710 710 ttys010 claude --resume abc\n711 711 711 ttys011 bun /home/me/.local/bin/membr\n712 712 712 ttys012 node server.js\n"
        }
        let saved = try XCTUnwrap(topic.remembering(live, order: .oldestFirst))
        let edit = try TopicReopenPlan(topic: saved, records: [saved], windows: [], sessionPaths: [], folders: .empty, remakesWorktrees: true).edit
        let waiting = edit.commands.compactMap { command -> String? in
            guard case .tmux(let words) = command, words.contains(Tmux.pendingStartOption) else { return nil }
            return words[3] + " " + words[5]
        }
        XCTAssertEqual(waiting, [
            "=debug/fix:$.+1 claude claude-personal --resume 'abc'",
            "=debug/fix:$.+2 claude claude --resume 0d3a1c1e-7b1d-4c6e-9a55-3f2f2f1b9a10",
        ], "an Agent through its Launcher and a Resume Command that starts an Agent each wait with the Agent's kind")
        XCTAssertFalse(edit.commands.contains { command in
            guard case .tmux(let words) = command else { return false }
            return words.contains(Tmux.agentStartingOption)
        }, "a start recorded now would end before the Terminal types the command")
        let parsed = waiting.map { AgentStart.pending(option: String($0.drop { $0 != " " }.dropFirst())) }
        XCTAssertEqual(parsed.map { $0?.kind }, [.claude, .claude])
        XCTAssertEqual(parsed.map { $0?.command }, ["claude-personal --resume 'abc'", "claude --resume 0d3a1c1e-7b1d-4c6e-9a55-3f2f2f1b9a10"])
        XCTAssertEqual(AgentStart.pending(option: "- membr default")?.command, "membr default")
        XCTAssertNil(AgentStart.pending(option: "- membr default")?.kind)
        XCTAssertNil(AgentStart.pending(option: "membr"), "a value with no command is no start")
        XCTAssertNil(AgentStart.pending(option: ""))
    }

    private func worktreeSession(_ name: String, path: String, directory: String, created: Bool, recordID: String? = nil) -> JSONValue {
        var fields: [String: JSONValue] = [
            "id": .string("id-" + name), "name": .string(name), "directory": .string(directory), "repository_path": .string("/work/game"),
            "branch": .string("ship"), "worktree_path": .string(path), "worktree_created": .bool(created),
            "windows": .array([.object(["name": .string("shell"), "directory": .string(directory),
                                        "panes": .array([.object(["directory": .string(directory), "active": .bool(true)])])])]),
        ]
        fields["worktree_id"] = recordID.map(JSONValue.string)
        return .object(fields)
    }

    func testReopenMakesAWorktreeAgainAtTheNextFreeFolderOnlyWhereMuxifyMadeIt() throws {
        var saved = topic
        saved.sessions = [
            worktreeSession("debug/fix", path: "/w/ship", directory: "/w/ship/web", created: true, recordID: "record"),
            worktreeSession("debug+2/fix", path: "/w/ship", directory: "/w/ship", created: true),
            worktreeSession("own/fix", path: "/w/own", directory: "/w/own", created: false),
            worktreeSession("gone/fix", path: "/w/gone", directory: "/w/gone", created: true),
            worktreeSession("here/fix", path: "/w/here", directory: "/w/here", created: true),
        ]
        let folders = WorktreeFolders { path in
            switch path {
            case "/w/ship": .checkout(branch: "other")
            case "/w/ship-2": .other
            case "/w/own": .checkout(branch: "else")
            case "/w/here": .checkout(branch: "ship")
            default: .missing
            }
        }
        let reopening = try TopicReopening(topic: saved, records: [saved], windows: [], sessionPaths: [], folders: folders, choice: .reopen)
        let moved = try XCTUnwrap(reopening.sessions[0].remade)
        XCTAssertEqual(moved.spec, .init(repositoryPath: "/work/game", path: "/w/ship-3", branch: "ship"))
        XCTAssertEqual(moved.movedFrom, "/w/ship", "another checkout has the folder, and /w/ship-2 is taken too")
        XCTAssertEqual(moved.recordID, "record", "the Session keeps its record's id")
        XCTAssertEqual(reopening.sessions[1].remade, moved, "Sessions of one Worktree share it")
        XCTAssertEqual(reopening.sessions.map(\.directory), ["/w/ship-3/web", "/w/ship-3", "/w/own", "/w/gone", "/w/here"])
        XCTAssertNil(reopening.sessions[2].remade, "the user's own checkout stays where it is")
        XCTAssertNil(reopening.sessions[4].remade, "a checkout of the branch is the Worktree")
        let gone = try XCTUnwrap(reopening.sessions[3].remade)
        XCTAssertEqual(gone.spec.path, "/w/gone")
        XCTAssertNil(gone.movedFrom)
        XCTAssertFalse(gone.recordID.isEmpty)

        let edit = try TopicReopenPlan(topic: saved, records: [saved], windows: [], sessionPaths: [], folders: folders, remakesWorktrees: true).edit
        let planned = edit.commands.compactMap { command -> TopicPlan.RemadeWorktree? in
            if case .restoreWorktree(let worktree) = command { return worktree }; return nil
        }
        XCTAssertEqual(planned.map(\.spec), [moved.spec, gone.spec], "each Worktree is made once")
        let record = try XCTUnwrap(edit.savedCompletionRecord)
        let first = record.sessions[0]
        XCTAssertEqual(first["worktree_path"], .string("/w/ship-3"))
        XCTAssertEqual(first["directory"], .string("/w/ship-3/web"))
        XCTAssertEqual(first["worktree_id"], .string("record"))
        XCTAssertEqual(first["windows"]?.array?.first?["directory"], .string("/w/ship-3/web"))
        XCTAssertEqual(first["windows"]?.array?.first?["panes"]?.array?.first?["directory"], .string("/w/ship-3/web"))
        XCTAssertEqual(record.sessions[1]["worktree_id"], .string("record"))
        XCTAssertEqual(record.sessions[2]["worktree_path"], .string("/w/own"))
        XCTAssertNil(record.sessions[2]["worktree_id"], "a Session that needs no Worktree gets no record")
        XCTAssertEqual(record.sessions[3]["worktree_id"], .string(planned[1].recordID))
        XCTAssertTrue(edit.commands.contains(.reopenSession(name: "debug/fix", directory: "/w/ship-3/web", windowName: "shell")))

        for choice in [TopicReopening.Choice.reopen, .startFresh] {
            XCTAssertThrowsError(try TopicReopenPlan(topic: saved, records: [saved], windows: [], sessionPaths: [], folders: folders,
                                                     remakesWorktrees: false, choice: choice)) { error in
                guard case TopicRequestError.worktreesNotRemade(let refused) = error else { return XCTFail("\(error)") }
                XCTAssertEqual(refused.map(\.spec), [moved.spec, gone.spec])
                
                XCTAssertEqual("\(error)", "Reopen must make a Worktree again, and the Config does not allow it: the branch ship at /w/ship-3 "
                               + "(/w/ship holds something else); the branch ship at /w/gone. Allow it for this request with --recreate-worktrees, "
                               + "or for all requests with worktrees.recreate_on_reopen: true in the Config.")
            }
        }
        var plain = topic
        plain.sessions = [worktreeSession("here/fix", path: "/w/here", directory: "/w/here", created: true)]
        XCTAssertNoThrow(try TopicReopenPlan(topic: plain, records: [plain], windows: [], sessionPaths: [], folders: folders, remakesWorktrees: false),
                         "a Topic that needs no Worktree needs no consent")
    }

    func testALauncherThatIsNotAPlainNameIsQuoted() {
        XCTAssertEqual(AgentKind.claude.resumeCommand(conversation: "abc", launcher: "~/bin/claude-personal"), "~/bin/claude-personal --resume 'abc'")
        XCTAssertEqual(AgentKind.codex.resumeCommand(conversation: "abc", launcher: "my codex; rm x"), "'my codex; rm x' resume 'abc'")
        XCTAssertEqual(AgentKind.pi.resumeCommand(conversation: "abc"), "pi --session 'abc'")
    }
}

extension TopicEdit {
    var savedCompletionRecord: TopicRecord? {
        if case .save(let record) = completion { return record }; return nil
    }
}
