import XCTest
@testable import MuxifyCore

final class TopicWireTests: XCTestCase {
    private func json<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    func testRequestsRoundTripAndUseOnlyNewPublicTerms() throws {
        let session = SessionID(rawValue: "$1")!
        let commands: [EnvironmentCommand] = [.list, .show, .create(title: "Fix"),
            .addSession(sessionPath: "/work", workingCopy: .directory, name: "debug"),
            .addSession(sessionPath: "/work", workingCopy: .newWorktree(from: "/work", start: .ref("main"))),
            .addSession(sessionPath: "/work", workingCopy: .newWorktree(from: "/work", start: .branch("fix"))),
            .addSession(sessionPath: "/work", workingCopy: .newWorktree(from: "/work")), .addSession(sessionPath: "/work", workingCopy: .worktree(path: "/w")),
            .move(to: .session(session)), .move(to: .newSession(topic: .id("fix"))),
            .move(to: .newSession(topic: nil)), .move(to: .newTopic(title: "Fix")),
            .settle(choices: []), .forget(choices: [], worktrees: []),
            .removeFromTopic, .removeAndKill(worktrees: []), .rename(title: "Next"), .reopen, .startFresh,
            .moveSession(to: .before(session)), .moveSession(to: .up), .moveSession(to: .down), .sortSessions,
            .note("Bisect"), .note(nil),
            .newWindow(command: ["make", "test"]), .newWindow(command: nil, directory: "/work"), .newSession(sessionPath: "/work", name: "notes"), .renameSession(name: "n"),
            .newSession(sessionPath: "/work", name: nil, command: ["claude", "Read x.md"]),
            .addSession(sessionPath: "/work", workingCopy: .directory, chosenName: "agent", command: ["claude", "Read x.md"]),
            .renameWindow(name: "w"), .zoomPane, .killPane(ifIdle: true), .editTabs([.close([UUID()], entry: UUID()), .open([WindowTab(id: UUID(), url: "https://a.test", title: "A")], at: 1)]), .killWindow, .killSession, .pin, .unpin(), .unpin(after: SortKey("5")), .unbenchTopic(after: SortKey("5")), .create(title: "T", after: SortKey("5")), .moveCard(.up), .moveCard(.down),
            .moveCard(.before(.topic(.id("fix")))), .moveCard(.after(.liveSession(session))), .replaceFromBench(with: .liveSession(session)),
            .chooseInPlay([.liveSession(session), .topic(.named("Fix"))]),
            .forgetSettled(olderThan: 14, asOf: nil), .forgetSettled(olderThan: 14, asOf: Date(timeIntervalSinceReferenceDate: 815_000_000)),
            .moveWindow(to: .before(WindowID(rawValue: "@3")!)), .moveWindow(to: .after(WindowID(rawValue: "@3")!))]
        for command in commands {
            let request = EnvironmentRequest(command, target: .session(session))
            let text = try json(request)
            XCTAssertEqual(try JSONDecoder().decode(EnvironmentRequest.self, from: Data(text.utf8)), request)
            XCTAssertFalse(text.contains("project"), text)
            XCTAssertTrue(text.contains(#""version":2"#), text)
        }
        XCTAssertEqual(try json(EnvironmentCommand.create(title: "Fix")), #"{"create":{"title":"Fix"}}"#)
        XCTAssertEqual(try json(EnvironmentCommand.newSession(sessionPath: "/work", name: nil, command: ["claude", "Read x.md"])),
                       #"{"new_session":{"command":["claude","Read x.md"],"directory":"/work"}}"#)
        // Muxify Mobile sends Add a Session and New Session with no command.
        XCTAssertEqual(try JSONDecoder().decode(EnvironmentCommand.self, from: Data(#"{"new_session":{"directory":"/work","name":"web"}}"#.utf8)),
                       .newSession(sessionPath: "/work", name: "web"))
        XCTAssertEqual(try JSONDecoder().decode(EnvironmentCommand.self,
                                                from: Data(#"{"add_session":{"directory":"/work","working_copy":{"directory":{}},"chosen_name":"api"}}"#.utf8)),
                       .addSession(sessionPath: "/work", workingCopy: .directory, chosenName: "api"))
        XCTAssertEqual(try json(EnvironmentCommand.moveSession(to: .up)), #"{"move_session":{"to":{"up":{}}}}"#)
        XCTAssertEqual(try json(TopicWorkingCopyChoice.newWorktree(from: "/work", start: .branch("fix"))), #"{"new_worktree":{"branch":"fix","from":"/work"}}"#)
        XCTAssertEqual(try json(TopicWorkingCopyChoice.newWorktree(from: "/work", start: .ref("main"))), #"{"new_worktree":{"base":"main","from":"/work"}}"#)
        XCTAssertEqual(try json(TopicWorkingCopyChoice.worktree(path: "/w")), #"{"worktree":{"path":"/w"}}"#)
        XCTAssertThrowsError(try JSONDecoder().decode(TopicWorkingCopyChoice.self, from: Data(#"{"new_worktree":{"from":"/w","base":"a","branch":"b"}}"#.utf8)),
                             "base and branch at once do not decode")
        XCTAssertEqual(try json(EnvironmentCommand.addSession(sessionPath: "/work", workingCopy: .directory)),
            #"{"add_session":{"directory":"/work","working_copy":{"directory":{}}}}"#)
        XCTAssertEqual(try json(EnvironmentCommand.moveCard(.up)), #"{"move_card":{"move":{"up":{}}}}"#)
        XCTAssertEqual(try json(EnvironmentCommand.moveCard(.after(.liveSession(session)))), #"{"move_card":{"move":{"after":{"card":{"lock":{"session":"$1"}}}}}}"#)
        XCTAssertEqual(try json(EnvironmentCommand.chooseInPlay([.liveSession(session)])), #"{"choose_in_play":{"cards":[{"lock":{"session":"$1"}}]}}"#)
        XCTAssertEqual(try JSONDecoder().decode(BoardCardRef.self, from: Data(#"{"openPlace":{"id":"s1"}}"#.utf8)), .boardSession("s1"),
                       "an older client's Open Place ref names the Board Session that it stands for")
        XCTAssertEqual(try json(EnvironmentCommand.replaceFromBench(with: .topic(.id("fix")))), #"{"replace_from_bench":{"with":{"topic":{"ref":{"id":"fix"}}}}}"#)
        XCTAssertEqual(try json(EnvironmentCommand.moveWindow(to: .before(WindowID(rawValue: "@3")!))), #"{"move_window":{"to":{"before":{"window":"@3"}}}}"#)
        XCTAssertEqual(try json(EnvironmentCommand.moveWindow(to: .after(WindowID(rawValue: "@5")!))), #"{"move_window":{"to":{"after":{"window":"@5"}}}}"#)
        XCTAssertEqual(try json(EnvironmentCommand.zoomPane), #"{"zoom_pane":{}}"#)
        XCTAssertEqual(try json(EnvironmentCommand.markRead(.unread, scope: .session)), #"{"mark_read":{"change":"unread","scope":"session"}}"#)
        XCTAssertEqual(try json(EnvironmentCommand.markAllRead), #"{"mark_all_read":{}}"#)
        XCTAssertEqual(try json(EnvironmentCommand.forgetSettled(olderThan: 14, asOf: nil)), #"{"forget_settled":{"older_than":14}}"#)
        XCTAssertEqual(try json(EnvironmentCommand.forgetSettled(olderThan: 14, asOf: Date(timeIntervalSinceReferenceDate: 815_000_000))),
            #"{"forget_settled":{"as_of":815000000,"older_than":14}}"#)
        let listed = EnvironmentCommand.forgetSettled(olderThan: 14, asOf: nil, topics: [SettledTopic(id: "a", settledAt: "2026-01-02T03:04:05Z")])
        XCTAssertEqual(try json(listed), #"{"forget_settled":{"older_than":14,"topics":[{"id":"a","settled_at":"2026-01-02T03:04:05Z"}]}}"#)
        XCTAssertEqual(try JSONDecoder().decode(EnvironmentCommand.self, from: Data(try json(listed).utf8)), listed)
        XCTAssertEqual(try JSONDecoder().decode(EnvironmentCommand.self, from: Data(#"{"forget_settled":{"older_than":14,"later_key":[1]}}"#.utf8)),
                       .forgetSettled(olderThan: 14, asOf: nil), "a peer ignores a key that it does not know")
        XCTAssertEqual(try json(EnvironmentCommand.note("Bisect")), #"{"note":{"text":"Bisect"}}"#)
        XCTAssertEqual(try json(EnvironmentCommand.note(nil)), #"{"note":{}}"#)
        XCTAssertEqual(try json(EnvironmentResponse.readChanged(TopicReadChange(topicIDs: ["a"], paneIDs: [PaneID(rawValue: "%3")!]))),
            #"{"read_changed":{"pane_ids":["%3"],"topic_ids":["a"]}}"#)
        let read = TopicReadChange(paneIDs: [PaneID(rawValue: "%3")!], agentStatuses: [PaneID(rawValue: "%3")!: "blocked"])
        XCTAssertEqual(try json(EnvironmentResponse.readChanged(read)),
            #"{"read_changed":{"agent_statuses":{"%3":"blocked"},"pane_ids":["%3"],"topic_ids":[]}}"#)
        XCTAssertEqual(try JSONDecoder().decode(EnvironmentResponse.self, from: Data(try json(EnvironmentResponse.readChanged(read)).utf8)),
                       .readChanged(read))
        XCTAssertEqual(try JSONDecoder().decode(EnvironmentResponse.self, from: Data(#"{"read_changed":{"pane_ids":["%3"],"topic_ids":[]}}"#.utf8)),
                       .readChanged(TopicReadChange(paneIDs: [PaneID(rawValue: "%3")!])), "an older Host's answer has no Statuses")
        XCTAssertEqual(try json(TopicSummary(id: "a", label: "Fix", pinned: true)), #"{"id":"a","label":"Fix","pinned":true,"tags":[]}"#)
    }

    /// ADR 0132: no Tags, but a message key is never removed within a protocol (ADR 0086), so `tags` stays and is `[]`.
    func testTheRetiredTagsKeyIsWrittenEmptyAndReadsWhateverAnOlderPeerSentOrNothing() throws {
        let summary = TopicSummary(id: "a", label: "Fix", pinned: true)
        for text in [#"{"id":"a","label":"Fix","pinned":true,"tags":["backend","release"]}"#, #"{"id":"a","label":"Fix","pinned":true}"#,
                     ##"{"id":"a","label":"Fix","pinned":true,"tags":[{"marks":[],"text":"#x"}]}"##] {
            XCTAssertEqual(try JSONDecoder().decode(TopicSummary.self, from: Data(text.utf8)), summary, text)
        }
        XCTAssertEqual(try json(RetiredTags()), "[]")
        XCTAssertEqual(try json(summary), #"{"id":"a","label":"Fix","pinned":true,"tags":[]}"#)
    }

    func testAnOldConfigWithTopicsTagsGivesTheUnknownKeyProblemAndTheRestLoads() throws {
        let config = try Config.load(path: "/c.yaml") { _ in
            "topics:\n  tags:\n    work: {color: blue}\nui:\n  font_size: 14\n"
        }.get()
        XCTAssertEqual(config.problems.map(\.line), [2])
        XCTAssertTrue(config.problems.first?.message.contains("topics.tags") == true, "\(config.problems)")
        XCTAssertNotEqual(config.interfaceFontSize, InterfaceFontSize(), "the rest of the Config loads")
    }

    func testAPaneCarriesTheStartThatReopenLeftAndAnOlderHostsPaneHasNone() throws {
        var pane = TmuxPane(id: "%3", windowID: "@1", command: "zsh", agent: "", agentStatus: "", unread: false)
        pane.pendingStart = "claude --resume 'abc'"
        let text = try json(pane)
        XCTAssertTrue(text.contains(#""pending_start":"claude --resume 'abc'""#), text)
        XCTAssertEqual(try JSONDecoder().decode(TmuxPane.self, from: Data(text.utf8)), pane)
        XCTAssertEqual(try JSONDecoder().decode(TmuxPane.self, from: Data(#"{"id":"%3"}"#.utf8)).pendingStart, "")
    }

    func testSessionDetailUsesNameBaseAndDirectoryRatherThanRepositoryIdentity() throws {
        let detail = TopicDetail(id: "a", label: "Fix", title: "Fix", slug: "fix", createdAt: nil, state: .live,
            sessions: [.init(id: "$2", name: "debug/fix", baseName: "debug", directory: "/work", worktree: nil, windows: [])])
        let response = EnvironmentResponse.topic(detail)
        let text = try json(response)
        XCTAssertFalse(text.contains("project"))
        XCTAssertTrue(text.contains(#""base_name":"debug""#))
        XCTAssertTrue(text.contains(#""directory":"/work""#))
        XCTAssertEqual(try JSONDecoder().decode(EnvironmentResponse.self, from: Data(text.utf8)), response)
    }

    func testOtherRequestVersionsAreRefusedWithoutReadingAnyState() {
        for version in [1, 3] {
            var request = EnvironmentRequest(.create(title: "Later"))
            request.version = version
            let paths = MuxifyPaths(environment: ["XDG_STATE_HOME": "/nonexistent/state"], home: "/nonexistent")
            guard case .failed(let failure) = EnvironmentService(paths: paths).handle(request) else { return XCTFail("expected failure") }
            XCTAssertEqual(failure.kind, .unsupported)
            XCTAssertEqual(failure.phase, .nothingChanged)
        }
    }

    func testIDsAreValidatedAtTheEdge() {
        XCTAssertNil(PaneID(rawValue: "12"))
        XCTAssertNil(WindowID(rawValue: "@x"))
        XCTAssertThrowsError(try JSONDecoder().decode(EnvironmentTarget.self, from: Data(#"{"pane":"@3"}"#.utf8)))
    }
}
