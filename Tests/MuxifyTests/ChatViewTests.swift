import AppKit
import SwiftUI
import XCTest
import MuxifyTestSupport
@testable import MuxifyCore

/// The Chat View's rules (ADR 0111): which Panes open in it, that the switch stays with the Pane, what the view shows of
/// the feed, and where Focus goes.
@MainActor
final class ChatViewTests: XCTestCase {
    private func pane(_ id: String, agent: String = "", command: String? = nil, conversation: String? = nil, active: Bool = false,
                      start: AgentStart? = nil) -> TmuxPane {
        var pane = TmuxPane(id: id, windowID: "@1", index: 0, isActive: active, title: "", path: "/work/app",
                            command: command ?? (agent.isEmpty && start == nil ? "zsh" : "2.1.289"), agent: agent,
                            agentStatus: agent.isEmpty ? "" : "working", unread: false,
                            agentConversation: conversation ?? (agent.isEmpty ? "" : "conversation-" + id))
        pane.agentStart = start
        return pane
    }

    private func entry(_ index: Int, _ role: Entry.Role = .assistant, _ text: String = "text", turn: Int = 1) -> ConversationItem {
        .entry(ConversationEntry(entry: Entry(index: index, at: nil, role: role, text: text, turn: turn)))
    }

    private func head(_ id: String?, count: Int, agent: AgentKind? = .claude, status: AgentStatus? = .working) -> ConversationItem {
        .head(ConversationHead(agent: agent, id: id, count: count, status: status))
    }

    // MARK: The default and the switch

    func testOnlyAPaneWhereAnAgentRunsAndTheLinkCanReadOffersTheChatView() {
        let views = PaneViews()
        let features = EnvironmentFeatures.all
        XCTAssertEqual(views.view(of: pane("%1", agent: "claude"), features: features, opening: .chat), .chat)
        XCTAssertEqual(views.view(of: pane("%2", agent: "codex"), features: features, opening: .chat), .chat)
        XCTAssertEqual(views.view(of: pane("%3"), features: features, opening: .chat), .terminal, "a shell Pane has only its Terminal View")
        XCTAssertEqual(views.view(of: pane("%4", agent: "pi"), features: features, opening: .chat), .chat, "Pi offers the Chat View too")
        XCTAssertEqual(views.view(of: pane("%5", agent: "opencode"), features: features, opening: .chat), .chat, "OpenCode offers the Chat View too")
        XCTAssertEqual(views.view(of: pane("%6", agent: "not-an-agent"), features: features, opening: .chat), .terminal, "an Agent of an unknown kind")
        XCTAssertEqual(views.view(of: pane("%7", agent: "claude", command: "zsh"), features: features, opening: .chat), .terminal,
                       "an Agent that ended and left its options in a shell")
        XCTAssertEqual(views.view(of: pane("%8", agent: "claude", command: "bun", conversation: ""), features: features, opening: .chat), .terminal,
                       "a chat client that marks itself as Claude names no conversation, so it has nothing to show")
        XCTAssertEqual(views.view(of: pane("%1", agent: "claude"), features: [.topics, .git, .worktrees], opening: .chat), .terminal,
                       "a Host Server without the conversation capability")
        XCTAssertEqual(views.view(of: pane("%1", agent: "claude"), features: [], opening: .chat), .terminal, "a Sessions-only link")
    }

    func testAPaneWhoseAgentStartsOffersTheChatViewBeforeTheAgentNamesAConversation() {
        let views = PaneViews()
        let start = AgentStart(kind: .claude, since: 100)
        XCTAssertEqual(views.view(of: pane("%1", start: start), features: .all, opening: .chat), .chat, "a program that starts, with no Extension report yet")
        XCTAssertEqual(views.view(of: pane("%1", agent: "claude", conversation: "", start: start), features: .all, opening: .chat), .chat)
        XCTAssertEqual(views.view(of: pane("%1", command: "zsh", start: start), features: .all, opening: .chat), .chat,
                       "Muxify typed the command, and the shell has not started it")
        XCTAssertEqual(views.view(of: pane("%1", start: start), features: [.topics, .git], opening: .chat), .terminal,
                       "a Host Server without the conversation capability")
        XCTAssertEqual(PaneViews.offer(for: pane("%1", start: start), features: .all), .starting(start))
        XCTAssertEqual(PaneViews.offer(for: pane("%1", agent: "claude"), features: .all), .running(.claude, conversation: "conversation-%1"))
        XCTAssertEqual(PaneViews.offer(for: pane("%2"), features: .all), .none)
    }

    func testTheOpeningViewIsTheDefaultOfAnOfferingPaneAndTheSwitchWinsOverIt() {
        var views = PaneViews()
        let agent = pane("%1", agent: "claude"), shell = pane("%2")
        XCTAssertEqual(views.view(of: agent, features: .all, opening: .terminal), .terminal)
        XCTAssertEqual(views.view(of: shell, features: .all, opening: .chat), .terminal, "a shell Pane has only its Terminal View")
        views.switchView(of: agent, to: .chat)
        XCTAssertEqual(views.view(of: agent, features: .all, opening: .terminal), .chat)
        views.switchView(of: agent, to: .terminal)
        XCTAssertEqual(views.view(of: agent, features: .all, opening: .chat), .terminal)
    }

    func testTheSwitchStaysWithItsPaneAcrossAChangeOfTheActivePane() {
        var views = PaneViews()
        let features = EnvironmentFeatures.all
        let first = pane("%1", agent: "claude"), second = pane("%2", agent: "codex")
        views.switchView(of: first, to: .terminal)
        XCTAssertEqual(views.view(of: second, features: features, opening: .chat), .chat, "another Pane did not keep its default")
        views.switchView(of: second, to: .terminal)
        views.switchView(of: second, to: .chat)
        XCTAssertEqual(views.view(of: first, features: features, opening: .chat), .terminal, "the first Pane lost its switch while the second was active")
        XCTAssertEqual(views.view(of: second, features: features, opening: .chat), .chat)
    }

    func testAPaneThatLostItsChoiceStartsInTheDefaultAgain() {
        var views = PaneViews()
        let first = pane("%1", agent: "claude")
        views.switchView(of: first, to: .terminal)
        views.keep(only: ["%2"])
        XCTAssertEqual(views.view(of: first, features: .all, opening: .chat), .chat, "a new Pane with a used id kept the old Pane's switch")
    }

    // MARK: What the view shows

    func testTheChatViewFollowsItsPaneAndStopsWhenTold() {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        chat.follow()
        XCTAssertEqual(link.watchedConversations.map(\.target), [.pane("%1")])
        chat.follow()
        XCTAssertEqual(link.watchedConversations.count, 1, "following again subscribed again")

        link.sendConversation([head("a", count: 1), entry(0, .user, "hello")])
        XCTAssertEqual(chat.entries.map(\.entry.text), ["hello"])

        chat.unfollow()
        XCTAssertEqual(link.cancelledConversations, 1, "the subscription kept running")
        XCTAssertFalse(chat.following)
        XCTAssertEqual(chat.entries.map(\.entry.text), ["hello"], "it lost what it held when it stopped following")
    }

    func testALateItemOfAnOldSubscriptionIsDropped() {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        chat.follow()
        chat.unfollow()
        chat.follow()
        link.sendConversation([head("new", count: 1), entry(0, .user, "new")])
        link.sendConversation([head("old", count: 1), entry(0, .user, "old")], subscription: 0)
        XCTAssertEqual(chat.entries.map(\.entry.text), ["new"])
    }

    func testANewConversationIdStartsTheListAgainAndAShorterTranscriptDropsTheEntriesPastIt() {
        let chat = ChatView(paneID: "%1")
        chat.receive([head("a", count: 3), entry(0, .user, "one"), entry(1, .assistant, "two"), entry(2, .toolCall, "{}")])
        XCTAssertEqual(chat.entries.count, 3)

        chat.receive([entry(1, .assistant, "two, rewritten")])
        XCTAssertEqual(chat.entries.map(\.entry.text), ["one", "two, rewritten", "{}"], "an Entry sent again did not replace the one held")

        chat.receive([head("a", count: 1)])
        XCTAssertEqual(chat.entries.map(\.entry.text), ["one"], "a head with a smaller count kept the Entries past it")

        chat.receive([head("b", count: 0)])
        XCTAssertEqual(chat.entries, [], "a new conversation id kept the old Entries")
        XCTAssertEqual(chat.emptyState, "No turn yet")
    }

    func testTheEmptyStatesAndTheStatusLine() {
        let chat = ChatView(paneID: "%1")
        XCTAssertNil(chat.emptyState, "before the first head the view says nothing")
        chat.receive([head(nil, count: 0, agent: .claude, status: .working)])
        XCTAssertEqual(chat.emptyState, "No turn yet")
        XCTAssertEqual(chat.statusLine(at: .now, active: .none), "Claude Code · working · just now")
        chat.receive([head(nil, count: 0, agent: nil, status: nil)])
        XCTAssertEqual(chat.emptyState, "Agent ended")
        XCTAssertNil(chat.statusLine(at: .now, active: .none))
        chat.receive([head("a", count: 1, agent: .codex, status: .blocked), entry(0, .user, "hi")])
        XCTAssertNil(chat.emptyState, "a list with rows has no empty state")
        XCTAssertEqual(chat.statusLine(at: .now, active: .none), "Codex · blocked · just now")
    }

    func testStatusTimeUsesTheHostClockAndChangesWhenHeldActivityChanges() {
        let chat = ChatView(paneID: "%1")
        let now = Date(timeIntervalSince1970: 10_000)
        let hostNow = now.addingTimeInterval(-3600)
        let started = hostNow.addingTimeInterval(-420)
        let prompt = ConversationEntry(entry: Entry(index: 0, at: started.addingTimeInterval(60), role: .user, text: "go", turn: 1))
        chat.receive([.head(ConversationHead(agent: .claude, id: "a", count: 1, status: .working, now: hostNow)),
                      .entry(prompt), .turn(TurnSpan(turn: 1, started: started))], at: now)
        XCTAssertEqual(chat.statusLine(at: now, active: .none), "Claude Code · working · 7 min ago")
        XCTAssertEqual(chat.statusLine(at: now.addingTimeInterval(60), active: .none), "Claude Code · working · 8 min ago")

        let done = ConversationHead(agent: .claude, id: "a", count: 1, status: .done, now: hostNow)
        chat.receive([.head(done)], at: now)
        XCTAssertEqual(chat.statusLine(at: now, active: .none), "Claude Code · done · 6 min ago")
        chat.receive([.marker(Marker(before: 1, kind: .aborted, at: hostNow.addingTimeInterval(-120)))], at: now)
        XCTAssertEqual(chat.statusLine(at: now, active: .none), "Claude Code · done · 2 min ago")

        chat.receive([.head(ConversationHead(agent: .named("membr"), id: "b", count: 0, status: .working, now: hostNow))], at: now)
        XCTAssertTrue(chat.turns.isEmpty)
        XCTAssertEqual(chat.statusLine(at: now.addingTimeInterval(60), active: .none), "membr · working · 1 min ago")
    }

    func testTheStatusLineCountsTheSubagentsThatTheHostsListSaysRunAndTheLatestListWins() {
        let chat = ChatView(paneID: "%1")
        let first = ThreadRef(id: "a1", kind: .claude, title: "one"), second = ThreadRef(id: "b2", kind: .claude, title: "two")
        chat.receive([head("p", count: 5), entry(0, .user, "go"),
                      .entry(made(1, .toolCall, "{}", tool: "Agent", call: "c1", thread: first)),
                      .entry(made(2, .toolResult, "Async agent launched successfully.", tool: "Agent", call: "c1")),
                      .entry(made(3, .toolCall, "{}", tool: "Agent", call: "c2", thread: second)),
                      .entry(made(4, .toolResult, "Async agent launched successfully.", tool: "Agent", call: "c2"))])
        XCTAssertEqual(chat.statusLine(at: .now, active: chat.active), "Claude Code · working · just now",
                       "the app counted sub-agents that a Host with no list did not send")

        func list(a1: Bool, b2: Bool, nested: Bool) -> [Subagent] {
            [Subagent(thread: "a1", title: "one", name: "Explore", running: a1), Subagent(thread: "b2", title: "two", name: "Explore", running: b2),
             Subagent(thread: "c3", parent: "a1", title: "three", name: "Explore", running: nested)]
        }
        chat.receive([.subagents(list(a1: true, b2: false, nested: false)), .subagents(list(a1: true, b2: true, nested: true))])
        XCTAssertEqual(chat.statusLine(at: .now, active: chat.active), "Claude Code · working · just now · 3 sub-agents active",
                       "an older list won, or a nested sub-agent was not counted")
        XCTAssertEqual(chat.statusRows.compactMap { if case .subagent(let listed) = $0 { listed.subagent.thread } else { nil } }, ["a1", "c3", "b2"])

        chat.receive([.subagents(list(a1: false, b2: true, nested: false))])
        XCTAssertEqual(chat.statusLine(at: .now, active: chat.active), "Claude Code · working · just now · 1 sub-agent active")

        chat.receive([head("q", count: 0)])
        XCTAssertEqual(chat.statusLine(at: .now, active: chat.active), "Claude Code · working · just now",
                       "a new conversation kept the sub-agents of the old one")
        XCTAssertNil(chat.subagents)
    }

    func testTheStatusLineCountsShellsAndMonitorsApartFromSubagentsAndTheLatestTasksListWins() {
        let chat = ChatView(paneID: "%1")
        chat.receive([head("p", count: 1), entry(0, .user, "go")])
        let shell = BackgroundTask(id: "s1", kind: .shell, title: "make test")
        let monitor = BackgroundTask(id: "m1", owner: "a1", kind: .monitor, title: "Watch the log")
        chat.receive([.tasks([shell]), .tasks([shell, BackgroundTask(id: "s2", kind: .shell, title: "npm run dev"), monitor])])
        XCTAssertEqual(chat.statusLine(at: .now, active: chat.active), "Claude Code · working · just now · 2 shells · 1 monitor active")
        XCTAssertEqual(chat.statusRows.map(\.id), ["task-s1", "task-s2", "task-m1"], "a task whose owner is not in the sub-agents' list shows with the Pane's own")

        chat.receive([.subagents([Subagent(thread: "a1", title: "one", name: "Explore", running: true)])])
        XCTAssertEqual(chat.statusLine(at: .now, active: chat.active), "Claude Code · working · just now · 1 sub-agent · 2 shells · 1 monitor active")
        XCTAssertEqual(chat.statusRows.map(\.id), ["task-s1", "task-s2", "subagent-a1", "task-m1"])

        chat.receive([.tasks([])])
        XCTAssertEqual(chat.statusLine(at: .now, active: chat.active), "Claude Code · working · just now · 1 sub-agent active")
        chat.receive([.subagents([])])
        XCTAssertEqual(chat.statusLine(at: .now, active: chat.active), "Claude Code · working · just now")
        XCTAssertEqual(chat.statusRows, [], "the popover has nothing to list, so it closes")

        chat.receive([.tasks([shell])])
        chat.receive([head("q", count: 0)])
        XCTAssertNil(chat.tasks, "a new conversation kept the tasks of the old one")
        XCTAssertEqual(chat.statusLine(at: .now, active: chat.active), "Claude Code · working · just now")
    }

    func testANewLinkAsksOnlyForTheEntriesAfterTheLastOneHeld() {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        chat.follow()
        link.sendConversation([head("a", count: 2), entry(0, .user, "one"), entry(1, .assistant, "two")])
        chat.linkChanged()
        XCTAssertEqual(link.cancelledConversations, 1)
        XCTAssertEqual(link.watchedConversations.count, 2)
        XCTAssertEqual(link.watchedConversations.last?.after, 1)
        XCTAssertEqual(link.watchedConversations.last?.have, "a")
        link.sendConversation([head("a", count: 3), entry(2, .assistant, "three")])
        XCTAssertEqual(chat.entries.map(\.entry.text), ["one", "two", "three"])
    }

    // MARK: Rows

    private func made(_ index: Int, _ role: Entry.Role, _ text: String = "text", tool: String? = nil, call: String? = nil,
                      thread: ThreadRef? = nil, meta: Entry.Meta? = nil, turn: Int = 1) -> ConversationEntry {
        ConversationEntry(entry: Entry(index: index, at: nil, role: role, tool: tool, text: text, call: call, threads: thread.map { [$0] } ?? [], meta: meta, turn: turn))
    }

    func testACallAndItsResultMakeOneRowAResultWithNoCallItsOwnAndAMarkerSitsBeforeTheEntryItNames() {
        let thread = ThreadRef(id: "a1", kind: .claude, title: "look around")
        let entries = [
            made(4, .toolResult, "an answer to a call before the first Entry", tool: "Read", call: "early"),
            made(5, .user, "go"),
            made(6, .toolCall, #"{"command":"ls"}"#, tool: "Bash", call: "c1"),
            made(7, .toolCall, #"{"prompt":"look"}"#, tool: "Agent", call: "c2", thread: thread),
            made(8, .toolResult, "a.txt", tool: "Bash", call: "c1"),
            made(9, .user, "summary of what came before", meta: .compactSummary),
            made(10, .assistant, "done"),
            made(11, .user, "[Request interrupted by user]", meta: .interrupt),
        ]
        let markers = [Marker(before: 2, kind: .resumed), Marker(before: 9, kind: .compacted), Marker(before: 10, kind: .apiError),
                       Marker(before: 12, kind: .aborted)]
        let rows = ChatRowItem.rows(entries: entries, markers: markers)
        XCTAssertEqual(rows.map(\.id), ["chat-row-4", "chat-row-5", "chat-row-6", "chat-row-7", "chat-marker-9-compacted",
                                        "chat-marker-10-api_error", "chat-row-10", "chat-marker-11-aborted", "chat-marker-12-aborted"],
                       "a Marker before an Entry that is not held shows; one outside does not")
        XCTAssertEqual(rows[0].row, .tool(call: nil, result: entries[0]))
        XCTAssertEqual(rows[2].row, .tool(call: entries[2], result: entries[4]), "a call and its result are not one row")
        XCTAssertEqual(rows[3].row, .thread(thread, call: entries[3], result: nil))
        XCTAssertEqual(rows[4].row, .marker(.compacted, entry: entries[5]), "the compaction's summary is not the Marker's")
        XCTAssertEqual(rows[7].row, .marker(.aborted, entry: entries[7]), "an interrupt with no Marker is not drawn as one")
        XCTAssertEqual(rows[8].row, .marker(.aborted, entry: nil))
    }

    func testAnAssistantsInlineMarkdownIsDrawnAndItsLinesStay() {
        let text = ChatRowView.markdown("**bold** and `code`\nnext line", size: 13)
        XCTAssertEqual(text.string, "bold and code\nnext line")
        let bold = text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        XCTAssertTrue(bold?.fontDescriptor.symbolicTraits.contains(.bold) == true)
        let code = text.attribute(.font, at: (text.string as NSString).range(of: "code").location, effectiveRange: nil) as? NSFont
        XCTAssertTrue(code?.isFixedPitch == true)
    }

    // MARK: Paging

    private func entries(_ range: ClosedRange<Int>, turn: Int = 1) -> [ConversationEntry] {
        range.map { made($0, $0.isMultiple(of: 2) ? .user : .assistant, "Entry \($0)", turn: turn) }
    }

    private func settle(until done: () -> Bool) async {
        for _ in 0..<200 where !done() { await Task.yield() }
    }

    func testAScrollNearTheTopAsksForTheEntriesBeforeTheFirstOnceAndKeepsTheRowInViewInPlace() async throws {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        chat.follow()
        link.sendConversation([head("a", count: 400)] + entries(200...399, turn: 2).map(ConversationItem.entry))
        let list = ChatListContainer(chatView: chat)
        list.frame = NSRect(x: 0, y: 0, width: 500, height: 400)
        list.show(chat.entries, chat.markers, subagents: chat.subagents, pending: [], of: chat.anchorKey, fontSize: 13)
        let scrollView = try XCTUnwrap(list.subviews.compactMap { $0 as? NSScrollView }.first)
        let clip = scrollView.contentView
        XCTAssertGreaterThan(clip.bounds.origin.y, 1000, "the list did not open at its end")

        clip.scroll(to: NSPoint(x: 0, y: 40))
        clip.scroll(to: NSPoint(x: 0, y: 20))
        await settle { !link.conversationRequests.isEmpty }
        XCTAssertEqual(link.conversationRequests, [ConversationEntriesRequest(conversation: "a", .range(from: 0, to: 199))])
        let firstInView = try XCTUnwrap(scrollView.documentView?.subviews.compactMap { $0 as? ChatRowView }
            .first { $0.frame.maxY > clip.bounds.origin.y })
        let distance = firstInView.frame.minY - clip.bounds.origin.y

        let started = Date(timeIntervalSince1970: 100)
        let ended = started.addingTimeInterval(32)
        let older = TurnSpan(turn: 1, started: started, ended: ended, end: .done)
        let live = TurnSpan(turn: 2, started: started, ended: ended, end: .aborted)
        link.sendConversation([.turn(live)])
        let page = ConversationEntries(entries: entries(0...198) + entries(199...199, turn: 2), turns: [older, TurnSpan(turn: 2, started: started)])
        link.answerConversationRequest(.success(page))
        await settle { chat.entries.count == 400 }
        XCTAssertEqual(chat.entries.first?.entry.index, 0)
        XCTAssertEqual(chat.turns, [1: older, 2: live])
        list.show(chat.entries, chat.markers, subagents: chat.subagents, pending: [], of: chat.anchorKey, fontSize: 13)
        let moved = try XCTUnwrap(scrollView.documentView?.subviews.compactMap { $0 as? ChatRowView }
            .first { $0.item.id == firstInView.item.id })
        XCTAssertEqual(moved.frame.minY - clip.bounds.origin.y, distance, accuracy: 0.5, "the row in view moved when older rows came in")
        XCTAssertGreaterThan(clip.bounds.origin.y, 1000)
        XCTAssertEqual(link.conversationRequests.count, 1, "the scroll back to the row asked again")
    }

    // MARK: Threads

    func testAThreadOpensOverItsParentGoesBackAndANewConversationOfThePaneClosesIt() {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        let thread = ThreadRef(id: "a1", kind: .claude, title: "look around")
        chat.follow()
        link.sendConversation([head("p", count: 2), entry(0, .user, "go"),
                               .entry(made(1, .toolCall, "{}", tool: "Agent", call: "c1", thread: thread))])

        chat.open(thread)
        XCTAssertEqual(link.watchedConversations.last?.target, .thread(id: "a1", kind: .claude, parent: "p"))
        XCTAssertEqual(chat.thread, thread)
        XCTAssertEqual(chat.anchorKey, "%1/a1")
        link.sendConversation([head("a1", count: 1, status: nil), entry(0, .user, "look")])
        XCTAssertEqual(chat.entries.map(\.entry.text), ["look"])

        link.sendConversation([head("p", count: 3, status: .blocked), entry(2, .assistant, "while it looks")], subscription: 0)
        XCTAssertEqual(chat.thread, thread, "a head of the same conversation closed the thread")
        link.sendConversation([.subagents([Subagent(thread: "a1", title: "look around", name: "Explore", running: true)])], subscription: 0)
        XCTAssertEqual(chat.statusLine(at: .now, active: chat.active), "Claude Code · blocked · just now · 1 sub-agent active",
                       "the Status line does not follow the Pane while a thread shows")

        // A sub-agent that the shown one started: its parent is the Pane's conversation, where the Host finds every sub-agent.
        let nested = ThreadRef(id: "b2", kind: .claude, title: "dig")
        chat.open(nested)
        XCTAssertEqual(link.watchedConversations.last?.target, .thread(id: "b2", kind: .claude, parent: "p"))
        chat.back()
        XCTAssertEqual(chat.thread, thread)

        chat.back()
        XCTAssertNil(chat.thread)
        XCTAssertEqual(link.cancelledConversations, 2, "going back left the thread's subscription")
        XCTAssertEqual(chat.entries.map(\.entry.text), ["go", "{}", "while it looks"], "the parent missed what came while the thread showed")

        chat.open(thread)
        link.sendConversation([head("q", count: 0)], subscription: 0)
        XCTAssertNil(chat.thread, "the thread of the old conversation stayed open over the new one")
        XCTAssertEqual(link.cancelledConversations, 3)
    }

    func testAPaneComesBackWithItsEntriesAtOnceAndAsksOnlyForTheEntriesAfterThem() {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        chat.follow()
        link.sendConversation([head("a", count: 2), entry(0, .user, "one"), entry(1, .assistant, "two")])
        chat.unfollow()
        chat.follow()
        XCTAssertEqual(chat.entries.map(\.entry.text), ["one", "two"], "the Pane came back empty until the feed read its Transcript")
        XCTAssertEqual(chat.head?.id, "a")
        XCTAssertEqual(link.watchedConversations.last?.after, 1)
        XCTAssertEqual(link.watchedConversations.last?.have, "a")
        XCTAssertEqual(chat.sendBlock, .waiting, "Send trusted a head from before, which cannot tell of an Approval opened since")
        link.sendConversation([head("a", count: 3), entry(2, .assistant, "three")])
        XCTAssertEqual(chat.entries.map(\.entry.text), ["one", "two", "three"])
        XCTAssertNil(chat.sendBlock)
    }

    func testAPaneComesBackWithTheThreadThatWasOpen() {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        let thread = ThreadRef(id: "a1", kind: .claude, title: "look around")
        chat.follow()
        link.sendConversation([head("p", count: 0)])
        chat.open(thread)
        chat.unfollow()
        chat.follow()
        XCTAssertEqual(link.watchedConversations.suffix(2).map(\.target), [.pane("%1"), .thread(id: "a1", kind: .claude, parent: "p")])
        XCTAssertEqual(chat.thread, thread)
    }

    func testEachConversationKeepsItsScrollAnchor() {
        let chat = ChatView(paneID: "%1")
        XCTAssertEqual(chat.anchor(for: "%1"), .end, "a Pane opens at the last row")
        chat.setAnchor(.offset(120), for: "%1")
        chat.setAnchor(.end, for: "%2")
        XCTAssertEqual(chat.anchor(for: "%1"), .offset(120))
        XCTAssertEqual(chat.anchor(for: "%2"), .end)
    }

    // MARK: Approvals

    private func approval(_ id: String) -> Approval {
        Approval(id: id, kind: .tool, title: "Allow Bash: touch x?", body: "", terminal: .live, options: [
            Approval.Option(id: "allow", label: "Allow once", style: .primary),
            Approval.Option(id: "deny", label: "Deny…", style: .destructive, takesText: true),
            Approval.Option(id: "terminal", label: "Answer in Terminal", toTerminal: true),
        ])
    }

    private func head(_ id: String, count: Int, approvals: [String]) -> ConversationItem {
        .head(ConversationHead(agent: .claude, id: id, count: count, status: .working, approvals: approvals))
    }

    func testAnApprovalShowsAsACardUntilItClosesAndSendStaysOffWhileItIsOpen() {
        let chat = ChatView(paneID: "%1")
        chat.receive([head("a", count: 1, approvals: []), entry(0, .user, "hi")])
        chat.edit("go on")
        XCTAssertTrue(chat.canSend)

        chat.receive([.approval(approval("p1")), head("a", count: 1, approvals: ["p1"])])
        XCTAssertEqual(chat.approvals.map(\.id), ["p1"])
        XCTAssertEqual(chat.sendBlock, .approval, "Send was on while a card was open")
        XCTAssertFalse(chat.canSend)

        chat.receive([.approvalClosed(ApprovalClosed(id: "p1", by: .terminal)), head("a", count: 1, approvals: [])])
        XCTAssertEqual(chat.approvals, [], "the card stayed after its Approval closed")
        XCTAssertNil(chat.sendBlock)

        chat.receive([.approval(approval("p2")), head("a", count: 1, approvals: ["p2"])])
        chat.receive([head("a", count: 1, approvals: [])])
        XCTAssertEqual(chat.approvals, [], "a card stayed that the head no longer names")
        chat.receive([.approval(approval("p3")), head("a", count: 1, approvals: ["p3"]), head("b", count: 0, approvals: [])])
        XCTAssertEqual(chat.approvals, [], "a new conversation kept the old one's card")
    }

    func testOnlyAChatViewInTheTerminalsPlaceHoldsTheHooksAndTheOldHoldEndsAfterTheNewOneStarts() {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        chat.follow()
        XCTAssertEqual(link.watchedConversations.map(\.watch), [false], "a Pane in its Terminal View held the hooks")
        link.sendConversation([head("a", count: 1, approvals: []), entry(0, .user, "hi")])

        chat.follow(watching: true)
        XCTAssertEqual(link.watchedConversations.map(\.watch), [false, true])
        XCTAssertEqual(link.watchedConversations.last?.after, 0, "holding the hooks asked for the Entries again")
        XCTAssertEqual(link.cancelledConversations, 1)
        chat.follow(watching: true)
        XCTAssertEqual(link.watchedConversations.count, 2, "the same hold subscribed again")

        chat.open(ThreadRef(id: "a1", kind: .claude, title: "helper"))
        XCTAssertEqual(link.watchedConversations.last?.watch, false, "a sub-agent's subscription held the hooks: its Approvals come on the Pane's")

        chat.back()
        chat.follow(watching: false)
        XCTAssertEqual(link.watchedConversations.last?.watch, false, "the Terminal View kept the hooks")
        XCTAssertEqual(link.watchedConversations.last?.target, .pane("%1"))
        chat.follow(watching: true)
        chat.unfollow()
        XCTAssertFalse(chat.watching, "a view that follows nothing holds hooks")
    }

    func testAnAnswerGoesWithItsTextAndARefusalTakesTheCardAway() async {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        var terminal = 0
        chat.showTerminal = { terminal += 1 }
        chat.follow(watching: true)
        link.sendConversation([.approval(approval("p1")), head("a", count: 0, approvals: ["p1"])])

        let card = chat.approvals[0]
        chat.approvalTexts["p1"] = "not now"
        chat.answer(card, .option(card.options[1], text: "not now"))
        chat.answer(card, .option(card.options[0], text: nil))
        await eventually("the answer did not come back") { chat.approvalTexts["p1"] == nil }
        XCTAssertEqual(link.approvalAnswers.count, 1, "a second tap sent a second answer while the first was on its way")
        XCTAssertEqual(link.approvalAnswers.first?.option, "deny")
        XCTAssertEqual(link.approvalAnswers.first?.text, "not now")
        XCTAssertNotNil(link.approvalAnswers.first?.request, "the answer had no Request id, so a resend could apply twice")
        XCTAssertEqual(chat.approvals.map(\.id), ["p1"], "a won answer took the card before the Approval closed")

        link.approvalAnswerResult = .success(ApprovalAnswerResult(refusal: .answered))
        link.sendConversation([.approval(approval("p3")), head("a", count: 0, approvals: ["p1", "p3"])])
        chat.answer(chat.approvals[1], .option(chat.approvals[1].options[0], text: "dropped"))
        await eventually("the refusal did not take the card") { chat.approvals.map(\.id) == ["p1"] }
        XCTAssertNil(link.approvalAnswers.last?.text, "an option without a field sent text")
        XCTAssertFalse(chat.answering.contains("p3"), "a refused card stayed off")
        XCTAssertEqual(terminal, 0)
        link.sendConversation([.approvalClosed(ApprovalClosed(id: "p1", by: .chat)), head("a", count: 0, approvals: [])])

        link.sendConversation([.approval(approval("p2")), head("a", count: 0, approvals: ["p2"])])
        link.approvalAnswerResult = .failure(EnvironmentLinkError.unsupported("Approvals"))
        chat.answer(chat.approvals[0], .option(chat.approvals[0].options[2], text: nil))
        await eventually("the failure did not show") { chat.answerFailures["p2"] != nil }
        XCTAssertEqual(chat.approvals.map(\.id), ["p2"], "a failed answer took the card")
        XCTAssertEqual(terminal, 1, "\"Answer in Terminal\" did not switch the Pane to its Terminal View")
    }

    /// A Codex Approval that a Chat View holds blocks the Pane's terminal. A Terminal View of the Pane learns of it from its
    /// listing subscription, and "Answer here" gives the Approval back to the terminal.
    func testAHeldCodexApprovalOffersAnswerHereOnlyOnATerminalView() async {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        var blocked = approval("c1")
        blocked.terminal = .blocked
        let codexHead = ConversationItem.head(ConversationHead(agent: .codex, id: "a", count: 0, status: .blocked, approvals: ["c1"]))
        chat.follow()
        link.sendConversation([.approval(approval("p1")), head("a", count: 0, approvals: ["p1"])])
        XCTAssertNil(chat.heldApproval, "an Approval that leaves the terminal live offered Answer here")

        link.sendConversation([.approvalClosed(ApprovalClosed(id: "p1", by: .terminal)), .approval(blocked), codexHead])
        XCTAssertEqual(chat.heldApproval?.id, "c1", "the Terminal View did not learn of the held Approval")
        chat.answerHere()
        await eventually("Answer here sent nothing") { !link.approvalAnswers.isEmpty }
        XCTAssertEqual(link.approvalAnswers.map(\.option), ["terminal"])
        XCTAssertNil(link.approvalAnswers.first?.text)
        chat.answerHere()
        XCTAssertEqual(link.approvalAnswers.count, 1, "a second press answered again while the first answer waited for its close")

        chat.follow(watching: true)
        link.sendConversation([.approval(blocked), codexHead])
        XCTAssertNil(chat.heldApproval, "the Chat View that holds the Approval offered Answer here: it shows the card")
        chat.follow()
        link.sendConversation([.approvalClosed(ApprovalClosed(id: "c1", by: .terminal)), head("a", count: 0, approvals: [])])
        XCTAssertNil(chat.heldApproval, "the bar stayed after the Approval closed")
    }

    /// The answer wins before its `approval_closed` comes. Until then the card stays off, so a fast second tap sends nothing.
    func testAWonAnswerKeepsTheCardOffUntilItsApprovalCloses() async {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        chat.follow(watching: true)
        link.sendConversation([.approval(approval("p1")), head("a", count: 0, approvals: ["p1"])])
        let card = chat.approvals[0]
        chat.approvalTexts["p1"] = "x"
        chat.answer(card, .option(card.options[0], text: nil))
        await eventually("the answer did not come back") { chat.approvalTexts["p1"] == nil }
        XCTAssertTrue(chat.answering.contains("p1"), "the card was live again after its answer won")
        chat.answer(card, .option(card.options[1], text: "no"))
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(link.approvalAnswers.map(\.option), ["allow"], "a second tap after the won answer sent a second answer")

        link.sendConversation([.approvalClosed(ApprovalClosed(id: "p1", by: .chat)), head("a", count: 0, approvals: [])])
        XCTAssertEqual(chat.approvals, [])
        XCTAssertFalse(chat.answering.contains("p1"), "the closed Approval stayed in the answers on their way")
    }

    /// A long plan's box takes at most a part of the Pane's height and scrolls inside, and the cards together take at most a
    /// part of the space between the Status line and the input, so in a short Pane a long plan and a second card leave the
    /// list its place.
    func testALongPlanAndASecondCardInAShortPaneLeaveTheListItsPlace() async throws {
        let link = FakeEnvironmentLink()
        let (chat, window) = drawn(on: link, height: 300)
        defer { window.contentView = nil }
        chat.follow()
        let plan = Approval(id: "plan", kind: .plan, title: "Claude Code has a plan",
                            body: (1...2000).map { "- Step \($0): change the parser and test it" }.joined(separator: "\n"), terminal: .live,
                            options: [Approval.Option(id: "change", label: "Change the plan…", takesText: true),
                                      Approval.Option(id: "terminal", label: "Approve in Terminal", style: .primary, toTerminal: true)])
        link.sendConversation([.approval(plan), .approval(approval("p1")), head("a", count: 0, approvals: ["plan", "p1"])])
        await eventually("the two cards did not come") { chat.approvals.count == 2 }
        let list = try XCTUnwrap(chat.keyView)
        await eventually("the list has no height under a long plan and a second card in a short Pane") {
            list.window?.contentView?.layoutSubtreeIfNeeded()
            return list.frame.height >= 60
        }
        // The plan's box is the scroll view inside the scroll view of the cards.
        func scrollViews(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews) }
        let cards = try XCTUnwrap(scrollViews(try XCTUnwrap(window.contentView)).first { !$0.isDescendant(of: list) && $0.superview?.enclosingScrollView == nil },
                                  "the cards have no scroll view")
        let box = try XCTUnwrap(scrollViews(cards).dropFirst().first, "the plan has no box of its own")
        XCTAssertGreaterThan(box.frame.height, 60, "the scroll view found is not the plan's box")
        XCTAssertLessThanOrEqual(box.frame.height, 300 * 0.4 + 1, "the plan's box is taller than 40% of the Pane")
    }

    /// An Entry that the Agent writes while the Chat View shows draws its row at once, with no switch of the view.
    func testAnEntryThatTheAgentWritesWhileTheChatViewShowsDrawsItsRow() async throws {
        let link = FakeEnvironmentLink()
        let (chat, window) = drawn(on: link)
        defer { window.contentView = nil }
        chat.follow()
        link.sendConversation([head("a", count: 1), entry(0, .user, "first")])
        let list = try XCTUnwrap(chat.keyView)
        func label(of id: String) -> String? {
            window.contentView?.layoutSubtreeIfNeeded()
            func rows(_ view: NSView) -> [ChatRowView] { ((view as? ChatRowView).map { [$0] } ?? []) + view.subviews.flatMap(rows) }
            return rows(list).first { $0.item.id == id }?.accessibilityLabel()
        }
        await eventually("the first Entry did not draw") { label(of: "chat-row-0") == "first" }

        link.sendConversation([head("a", count: 2), entry(1, .user, "appended by the Agent")])
        await eventually("the appended Entry did not draw") { label(of: "chat-row-1") == "appended by the Agent" }
    }

    func testAQuestionsPicksAndTypedAnswersGoAsAnswersWithNoOptionAndKeepThePaneInTheChatView() async {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        var terminal = 0
        chat.showTerminal = { terminal += 1 }
        chat.follow(watching: true)
        let question = Approval(id: "q1", kind: .question, title: "Claude Code asks", body: "", terminal: .live,
                                options: [Approval.Option(id: "terminal", label: "Answer in Terminal", toTerminal: true)],
                                questions: [Approval.Question(id: "0", text: "Which colour?", options: [Approval.Option(id: "0", label: "Red")],
                                                              multi: false, other: false)])
        link.sendConversation([.approval(question), head("a", count: 0, approvals: ["q1"])])
        chat.answer(chat.approvals[0], .answers(.init(picks: ["0": ["0"]], other: [:])))
        await eventually("the answer did not go") { !link.approvalAnswers.isEmpty }
        XCTAssertEqual(link.approvalAnswers.first?.answers, ["0": ["0"]])
        XCTAssertNil(link.approvalAnswers.first?.other, "an answer with no typed text sent other")
        XCTAssertNil(link.approvalAnswers.first?.option)
        XCTAssertNotNil(link.approvalAnswers.first?.request)
        XCTAssertEqual(terminal, 0, "a question's answer switched the Pane to its Terminal View")

        link.approvalAnswerResult = .success(ApprovalAnswerResult(refusal: .answered))
        link.sendConversation([.approval(Approval(id: "q2", kind: .question, title: "", body: "", terminal: .live, options: [],
                                                  questions: question.questions)), head("a", count: 0, approvals: ["q1", "q2"])])
        chat.answer(chat.approvals[1], .answers(.init(picks: [:], other: ["0": "Purple"])))
        await eventually("the typed answer did not go") { link.approvalAnswers.count == 2 }
        XCTAssertEqual(link.approvalAnswers.last?.other, ["0": "Purple"])
        XCTAssertEqual(link.approvalAnswers.last?.answers, [:])
    }

    private func chatView(on link: FakeEnvironmentLink) -> ChatView {
        // A Chat View runs on the store's link, which the store connected before.
        try? link.connect()
        let chat = ChatView(paneID: "%1")
        chat.watcher = { target, after, have, watch, onItems in link.watchConversation(target, after: after, have: have, watch: watch, onItems) }
        chat.reader = { request in try await link.conversationEntries(request) }
        chat.answerer = { answer in try await link.answer(answer) }
        return chat
    }

    // MARK: Keys

    private func key(_ characters: String, _ modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
                         characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0)!
    }

    func testAKeyThatTypesTextGoesToTheInputAndAnyOtherKeyDoesNothing() {
        for typed in ["a", "A", " ", "/", "1", "é", "\r"] {
            XCTAssertTrue(ChatListContainer.typesText(key(typed)), "\(typed.debugDescription) should go to the input")
        }
        XCTAssertTrue(ChatListContainer.typesText(key("A", .shift)))
        let arrow = String(UnicodeScalar(NSUpArrowFunctionKey)!)
        for other in [arrow, "\u{1b}", "\u{7f}", "\t", "\u{3}"] {
            XCTAssertFalse(ChatListContainer.typesText(key(other)), "\(other.debugDescription) should do nothing")
        }
        XCTAssertFalse(ChatListContainer.typesText(key("a", .command)), "a ⌘ key is for the menu, not the input")
    }

    // MARK: The input

    /// The Chat View drawn in a hidden window, as the App Window draws it, with its link's tmux commands sent to `link`.
    private func drawn(on link: FakeEnvironmentLink, height: CGFloat = 500) -> (chat: ChatView, window: NSWindow) {
        _ = NSApplication.shared
        let chat = chatView(on: link)
        chat.makeRunner = { { try await link.view($0) } }
        let frame = NSRect(x: 0, y: 0, width: 600, height: height)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: ChatViewPanel(chatView: chat))
        host.frame = frame
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        return (chat, window)
    }

    private func sent(_ text: String, to pane: String) -> [ViewCommand] {
        [.paste(pane: pane, text: text), .sendKeys(target: pane, keys: ["Enter"], literal: false, client: nil)]
    }

    func testAKeyTypedOnTheListGoesIntoTheInputAndReturnSendsItAsAPasteThenEnter() async throws {
        let link = FakeEnvironmentLink()
        let (chat, window) = drawn(on: link)
        defer { window.contentView = nil }
        chat.follow()
        link.sendConversation([head("a", count: 0)])
        let list = try XCTUnwrap(chat.keyView), input = try XCTUnwrap(chat.inputView)
        window.makeFirstResponder(list)

        list.keyDown(with: key("h"))
        XCTAssertTrue(window.firstResponder === input, "the input did not take Focus from the list")
        XCTAssertTrue(chat.hasKeyFocus, "the input's Focus is not the Chat View's")
        window.firstResponder?.keyDown(with: key("i"))
        window.firstResponder?.keyDown(with: key("\r", .shift))
        window.firstResponder?.keyDown(with: key("x"))
        XCTAssertEqual(chat.draft, "hi\nx", "⇧↩ did not make a new line")
        XCTAssertEqual(link.commands, [], "a key sent before ↩")

        window.firstResponder?.keyDown(with: key("\r"))
        await eventually("the paste and its Enter did not reach the Pane") { link.commands.count == 2 && chat.draft.isEmpty }
        XCTAssertEqual(link.commands, sent("hi\nx", to: "%1"))
        XCTAssertEqual(chat.draft, "", "the input kept the text that reached the Pane")
        XCTAssertEqual(chat.entries, [], "the chat showed a message that the Agent did not write as its Entry")
        XCTAssertEqual(chat.pending.map(\.text), ["hi\nx"], "the sent message did not show at once")
        XCTAssertNil(chat.sendFailure)
    }

    // MARK: Pending messages

    func testASentMessageShowsAtOnceAsPendingUntilTheUserEntryOfItsTurnComes() async throws {
        let link = FakeEnvironmentLink()
        let (chat, window) = drawn(on: link)
        defer { window.contentView = nil }
        var release: CheckedContinuation<Void, Never>?
        chat.makeRunner = { { command in
            if case .paste = command { await withCheckedContinuation { release = $0 } }
            return try await link.view(command)
        } }
        chat.follow()
        link.sendConversation([head("a", count: 2), entry(0, .user, "first", turn: 1), entry(1, .assistant, "ok", turn: 1)])
        chat.edit("  second  ")
        chat.send()
        XCTAssertEqual(chat.pendingRows.map(\.row), [.pending(text: "second", status: "Sending…")], "the message did not show at once")
        XCTAssertEqual(chat.pendingRows.map(\.id), ["chat-pending-1"])
        XCTAssertEqual(chat.pendingRows.first?.index, 2, "the pending row is not after the last Entry")
        window.contentView?.layoutSubtreeIfNeeded()
        let list = try XCTUnwrap(chat.keyView)
        func rowIDs(_ view: NSView) -> [String] { (view as? ChatRowView).map { [$0.item.id] } ?? view.subviews.flatMap(rowIDs) }
        XCTAssertEqual(rowIDs(list).suffix(1), ["chat-pending-1"], "the list did not draw the pending row last")
        XCTAssertNil(chat.emptyState)

        await eventually("the paste did not wait") { release != nil }
        release?.resume()
        await eventually("the send did not end") { !chat.isSending }
        XCTAssertEqual(chat.pendingRows.map(\.row), [.pending(text: "second", status: "Sent · waiting for Claude Code")])
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(rowIDs(list).filter { $0 == "chat-pending-1" }.count, 1, "the row of the sending message stayed under the sent one")

        link.sendConversation([head("a", count: 3), entry(2, .user, "<task-notification>", turn: 1)])
        XCTAssertEqual(chat.pending.count, 1, "a user Entry that opens no turn took the message")
        link.sendConversation([head("a", count: 4), entry(3, .user, "second, as the Agent wrote it", turn: 2)])
        XCTAssertEqual(chat.pending, [], "the Entry of the message's turn did not replace it")
    }

    private func pendingChat(_ texts: [String]) async -> (FakeEnvironmentLink, ChatView) {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        chat.makeRunner = { { try await link.view($0) } }
        chat.follow()
        link.sendConversation([head("a", count: 1), entry(0, .user, "first", turn: 1)])
        for text in texts {
            chat.edit(text)
            chat.send()
            await eventually("the send did not end") { !chat.isSending }
        }
        return (link, chat)
    }

    func testEachNewTurnTakesTheOldestPendingMessage() async {
        let (link, chat) = await pendingChat(["two", "three"])
        XCTAssertEqual(chat.pending.map(\.text), ["two", "three"])
        link.sendConversation([head("a", count: 2), entry(1, .user, "two", turn: 2)])
        XCTAssertEqual(chat.pending.map(\.text), ["three"], "one turn took both messages, or the newer one")
        link.sendConversation([head("a", count: 3), entry(2, .assistant, "ok", turn: 2)])
        XCTAssertEqual(chat.pending.map(\.text), ["three"], "the turn that took the first message took the second")
        link.sendConversation([head("a", count: 4), entry(3, .user, "3", turn: 3)])
        XCTAssertEqual(chat.pending, [])
    }

    func testPendingMessagesGoWithANewConversationOrAnAgentThatEnded() async {
        var (link, chat) = await pendingChat(["two"])
        link.sendConversation([head("b", count: 0)])
        XCTAssertEqual(chat.pending, [], "a new conversation kept a message of the old one")
        (link, chat) = await pendingChat(["two"])
        link.sendConversation([head("a", count: 1, agent: nil, status: nil)])
        XCTAssertEqual(chat.pending, [], "an Agent that ended kept the message")
    }

    func testAMessageSentBeforeTheAgentHadAConversationBelongsToTheFirstOneThatComes() async {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        chat.makeRunner = { { try await link.view($0) } }
        chat.follow()
        link.sendConversation([head(nil, count: 0)])
        chat.edit("hello")
        chat.send()
        await eventually("the send did not end") { !chat.isSending }
        XCTAssertEqual(link.commands, sent("hello", to: "%1"), "an Agent with no conversation yet got no text")
        link.sendConversation([head("a", count: 0)])
        XCTAssertEqual(chat.pending.map(\.text), ["hello"], "the first conversation took the message away")
        link.sendConversation([head("a", count: 1), entry(0, .user, "hello", turn: 1)])
        XCTAssertEqual(chat.pending, [])
    }

    func testAFailedSendShowsNoPendingMessage() async {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        chat.makeRunner = { { _ in throw TmuxError.failed(status: 1, stderr: "can't find pane: %1") } }
        chat.follow()
        link.sendConversation([head("a", count: 0)])
        chat.edit("hello")
        chat.send()
        XCTAssertEqual(chat.pending.map(\.text), ["hello"])
        await eventually("the failed send said nothing") { chat.sendFailure != nil }
        XCTAssertEqual(chat.pending, [], "the text shows twice: in the input and as a pending message")
        XCTAssertEqual(chat.draft, "hello")
    }

    func testAPendingMessageStaysWhileTheViewDoesNotFollowAndShowsOnlyInThePanesChat() async {
        let (link, chat) = await pendingChat(["two"])
        chat.unfollow()
        chat.follow()
        link.sendConversation([head("a", count: 1), entry(0, .user, "first", turn: 1)])
        XCTAssertEqual(chat.pending.map(\.text), ["two"], "the message went when the view stopped following")
        chat.open(ThreadRef(id: "t1", kind: .claude, title: "look"))
        XCTAssertEqual(chat.pending, [], "a sub-agent's chat showed the Pane's message")
    }

    func testReturnOnTheListOnlyMovesFocusToTheInputAndDoesNotSend() throws {
        let link = FakeEnvironmentLink()
        let (chat, window) = drawn(on: link)
        defer { window.contentView = nil }
        chat.follow()
        link.sendConversation([head("a", count: 0)])
        chat.edit("held")
        let list = try XCTUnwrap(chat.keyView)
        window.makeFirstResponder(list)
        list.keyDown(with: key("\r"))
        XCTAssertTrue(window.firstResponder === chat.inputView)
        XCTAssertEqual(chat.draft, "held")
        XCTAssertEqual(link.commands, [])
    }

    func testTheTextIsTrimmedAndBlankTextDoesNotSend() async {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        chat.makeRunner = { { try await link.view($0) } }
        chat.follow()
        link.sendConversation([head("a", count: 0)])
        chat.edit(" \n\t ")
        XCTAssertFalse(chat.canSend)
        chat.send()
        chat.edit("\n  go on  \n")
        chat.send()
        await eventually("the text did not reach the Pane") { link.commands.count == 2 }
        XCTAssertEqual(link.commands, sent("go on", to: "%1"), "blank text sent, or the text was not trimmed")
    }

    func testSendIsOffWhileTheAgentWaitsForAnAnswerAndTheTextStays() async {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        chat.makeRunner = { { try await link.view($0) } }
        chat.follow()
        chat.edit("yes")
        XCTAssertEqual(chat.sendBlock, .waiting, "the input sends before the feed says which Agent runs")
        for (item, block) in [(head("a", count: 0, status: .blocked), ChatSendBlock.approval),
                              (.head(ConversationHead(agent: .claude, id: "a", count: 0, status: .working, approvals: ["p1"])), .approval),
                              (head("a", count: 0, agent: nil, status: nil), .agentEnded)] {
            link.sendConversation([item])
            XCTAssertEqual(chat.sendBlock, block)
            XCTAssertFalse(chat.canSend)
            chat.send()
        }
        XCTAssertEqual(ChatSendBlock.approval.reason, "Answer the Approval first")
        await settle { !link.commands.isEmpty }
        XCTAssertEqual(link.commands, [], "the input sent while the Agent could not take it")
        XCTAssertEqual(chat.draft, "yes", "the input lost the text it could not send")

        link.sendConversation([head("a", count: 0, status: .working)])
        XCTAssertNil(chat.sendBlock)
        XCTAssertTrue(chat.canSend)
    }

    func testABlockedAgentWithNoCardOffersItsTerminalOnceACardHadTimeToCome() {
        let scheduler = VirtualScheduler()
        let chat = ChatView(paneID: "%1", scheduler: scheduler)
        chat.follow()
        chat.edit("yes")
        chat.receive([head("a", count: 0, status: .blocked)])
        scheduler.advance(by: .seconds(1.9))
        XCTAssertEqual(chat.sendBlock, .approval, "the card can still come")
        chat.receive([head("a", count: 1, status: .blocked)])
        scheduler.advance(by: .seconds(0.2))
        XCTAssertEqual(chat.sendBlock, .approvalInTerminal, "a new head started the wait again")
        XCTAssertEqual(chat.sendBlock?.reason, "The Approval is in the terminal · Answer in Terminal")
        XCTAssertFalse(chat.canSend)

        chat.receive([.head(ConversationHead(agent: .claude, id: "a", count: 1, status: .blocked, approvals: ["p1"]))])
        XCTAssertEqual(chat.sendBlock, .approval)
        chat.receive([head("a", count: 1, status: .working)])
        XCTAssertNil(chat.sendBlock)
        chat.receive([head("a", count: 1, status: .blocked)])
        XCTAssertEqual(chat.sendBlock, .approval, "the next Approval did not get its own time")
    }

    func testDuringAutoReviewSendIsOnAndTheStatusLineSaysWhoDecides() {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        chat.follow()
        chat.edit("go on")
        link.sendConversation([.head(ConversationHead(agent: .codex, id: "a", count: 0, status: .working, autoReview: true))])
        XCTAssertTrue(chat.canSend)
        XCTAssertEqual(chat.statusLine(at: .now, active: chat.active), "Codex · working · Auto-review")
        link.sendConversation([.head(ConversationHead(agent: .codex, id: "a", count: 0, status: .working))])
        XCTAssertEqual(chat.statusLine(at: .now, active: chat.active)?.contains("Auto-review"), false)
    }

    // MARK: An Agent that starts

    private func startingHead(_ agent: AgentKind = .claude, id: String? = nil, count: Int = 0, now: Date? = nil) -> ConversationItem {
        .head(ConversationHead(agent: agent, id: id, count: count, status: nil, now: now, starting: true))
    }

    func testAStartingAgentShowsItsNameAndTakesNoMessageUntilItsExtensionReports() {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        chat.follow()
        chat.edit("hello")
        link.sendConversation([startingHead()])
        XCTAssertEqual(chat.emptyState, "Starting Claude Code…")
        XCTAssertEqual(chat.sendBlock, .starting)
        XCTAssertEqual(ChatSendBlock.starting.reason, "Agent is starting")
        XCTAssertFalse(chat.canSend)

        link.sendConversation([head("c-1", count: 0)])
        XCTAssertEqual(chat.emptyState, "No turn yet")
        XCTAssertNil(chat.sendBlock)
        XCTAssertTrue(chat.canSend)
    }

    func testAResumedConversationShowsItsEntriesWhileTheAgentStarts() {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        chat.follow()
        link.sendConversation([startingHead(id: "c-1", count: 2), entry(0, .user, "earlier"), entry(1)])
        XCTAssertEqual(chat.entries.map(\.entry.text), ["earlier", "text"])
        XCTAssertNil(chat.emptyState)
        XCTAssertEqual(chat.sendBlock, .starting)
    }

    func testAnAgentThatTakesLongToStartSaysSoOnceAndTheTerminalViewIsOneButtonAway() {
        let scheduler = VirtualScheduler()
        let link = FakeEnvironmentLink()
        try? link.connect()
        let chat = ChatView(paneID: "%1", scheduler: scheduler)
        chat.watcher = { target, after, have, watch, onItems in link.watchConversation(target, after: after, have: have, watch: watch, onItems) }
        // The Host's clock is 5 s behind this one, and the Agent's program started 4 s ago by the Host's clock.
        let host = scheduler.now.addingTimeInterval(-5)
        chat.follow(startedAt: host.addingTimeInterval(-4))
        chat.receive([startingHead(now: host)], at: scheduler.now)
        XCTAssertNil(chat.slowStartHint, "4 s of 15 are over")

        scheduler.advance(by: .seconds(10.9))
        XCTAssertNil(chat.slowStartHint)
        scheduler.advance(by: .seconds(0.2))
        XCTAssertEqual(chat.slowStartHint, "Claude Code is taking long to start. It can be waiting for an answer in its terminal.")

        var terminal = 0
        chat.showTerminal = { terminal += 1 }
        chat.showTerminal?()
        XCTAssertEqual(terminal, 1)

        chat.receive([head("c-1", count: 0)], at: scheduler.now)
        XCTAssertNil(chat.slowStartHint, "the Extension reported")
        XCTAssertEqual(scheduler.pending, 0, "no timer is left for an Agent that started")
    }

    func testAnAgentThatStartedLongAgoIsSlowAtOnceAndANewStartStartsTheCountAgain() {
        let scheduler = VirtualScheduler()
        let link = FakeEnvironmentLink()
        try? link.connect()
        let chat = ChatView(paneID: "%1", scheduler: scheduler)
        chat.watcher = { target, after, have, watch, onItems in link.watchConversation(target, after: after, have: have, watch: watch, onItems) }
        chat.follow(startedAt: scheduler.now.addingTimeInterval(-40))
        chat.receive([startingHead(now: scheduler.now)], at: scheduler.now)
        XCTAssertNotNil(chat.slowStartHint)

        chat.follow(startedAt: scheduler.now)
        chat.receive([startingHead(now: scheduler.now)], at: scheduler.now)
        XCTAssertNil(chat.slowStartHint, "an Agent that began to start now is not slow")
        chat.unfollow()
        XCTAssertEqual(scheduler.pending, 0)
    }

    // MARK: An Agent with a Chat Adapter

    private func adapterHead(_ id: String, count: Int, verbs: [AdapterVerb] = [.say], failure: String? = nil, restarts: Bool = false) -> ConversationItem {
        .head(ConversationHead(agent: .named("membr"), id: id, count: count, status: .working, verbs: verbs, adapterFailure: failure,
                               adapterRestarts: restarts))
    }

    func testANamedAgentOffersTheChatViewOnlyWhenItsPaneNamesItsAdapter() {
        var named = pane("%1", agent: "membr")
        XCTAssertEqual(PaneViews().view(of: named, features: .all, opening: .chat), .terminal)
        named.agentAdapter = #"["membr","adapter"]"#
        XCTAssertEqual(PaneViews().view(of: named, features: .all, opening: .chat), .chat)
        named.agentAdapter = "membr adapter"
        XCTAssertEqual(PaneViews().view(of: named, features: .all, opening: .chat), .terminal, "an option that is not a JSON array")
    }

    func testASayReplacesThePasteAndTheEntryWithItsIndexTakesThePendingMessage() async {
        let link = FakeEnvironmentLink()
        link.sayResult = .success(7)
        let chat = chatView(on: link)
        chat.sayer = { say in try await link.say(say) }
        chat.makeRunner = { { try await link.view($0) } }
        chat.follow()
        link.sendConversation([adapterHead("m-1", count: 7)])
        chat.edit("go on")
        chat.send()
        await eventually("the Say did not go") { !chat.isSending }
        XCTAssertEqual(link.says, [ConversationSay(conversation: "m-1", text: "go on")])
        XCTAssertEqual(link.commands, [], "a Say pastes nothing into the Pane")
        XCTAssertEqual(chat.pending.map(\.text), ["go on"])
        XCTAssertEqual(chat.pending.first?.index, 7)
        XCTAssertEqual(chat.draft, "")
        // An Entry of another turn with another index does not take it, the one with its index does.
        link.sendConversation([adapterHead("m-1", count: 8), entry(7, .user, "go on, with a change", turn: 4)])
        XCTAssertEqual(chat.pending, [])
    }

    func testAnAdapterWithoutSayGetsAPasteAndAFailedSayKeepsTheText() async {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        chat.sayer = { say in try await link.say(say) }
        chat.makeRunner = { { try await link.view($0) } }
        chat.follow()
        link.sendConversation([adapterHead("m-1", count: 0, verbs: [])])
        chat.edit("hello")
        chat.send()
        await eventually("the send did not end") { !chat.isSending }
        XCTAssertEqual(link.commands, sent("hello", to: "%1"))
        XCTAssertEqual(link.says, [])
        link.sayResult = .failure(ConversationFeedError.adapter(.unavailable("gone")))
        link.sendConversation([adapterHead("m-1", count: 0)])
        chat.edit("again")
        chat.send()
        await eventually("the failure did not show") { chat.sendFailure != nil }
        XCTAssertEqual(chat.sendFailure, "Not sent: gone")
        XCTAssertEqual(chat.draft, "again")
        XCTAssertEqual(chat.pending.map(\.text), ["hello"], "the failed Say left a pending message")
    }

    func testTheHeadsReasonTurnsSendOffAndKeepsTheChat() {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        chat.follow()
        func head(_ status: AgentStatus, _ reason: String?) -> ConversationItem {
            .head(ConversationHead(agent: .claude, id: "c-1", count: 0, status: status, sendOff: reason))
        }
        // A blocked background session: the Pane shows the list, so there is no dialog to answer in it.
        link.sendConversation([head(.blocked, "Claude Code shows its agent list")])
        XCTAssertEqual(chat.sendBlock, .off("Claude Code shows its agent list"))
        XCTAssertEqual(chat.sendBlock?.reason, "Claude Code shows its agent list")
        XCTAssertEqual(chat.emptyState, "No turn yet")
        link.sendConversation([head(.done, nil)])
        XCTAssertNil(chat.sendBlock)
    }

    func testAnAdapterFailureBlocksSendAndShowsInPlaceOfAnEmptyChat() {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        chat.follow()
        link.sendConversation([adapterHead("m-1", count: 0, failure: "The Adapter exited with status 1: boom", restarts: true)])
        XCTAssertEqual(chat.sendBlock, .adapterFailure("The Adapter exited with status 1: boom"))
        XCTAssertEqual(chat.sendBlock?.reason, "The Adapter exited with status 1: boom")
        XCTAssertEqual(chat.emptyState, "The Adapter exited with status 1: boom\nRestarting…")
        link.sendConversation([adapterHead("m-1", count: 0, failure: "The Adapter cannot start", restarts: false)])
        XCTAssertEqual(chat.emptyState, "The Adapter cannot start")
        link.sendConversation([adapterHead("m-1", count: 0)])
        XCTAssertNil(chat.sendBlock)
        XCTAssertEqual(chat.emptyState, "No turn yet")
    }

    func testAFailedSendKeepsTheTextAndSaysWhyUntilTheTextChanges() async {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        chat.makeRunner = { { _ in throw TmuxError.failed(status: 1, stderr: "can't find pane: %1") } }
        chat.follow()
        link.sendConversation([head("a", count: 0)])
        chat.edit("hello")
        chat.send()
        await eventually("the failed send said nothing") { chat.sendFailure != nil }
        XCTAssertEqual(chat.draft, "hello")
        XCTAssertTrue(chat.sendFailure?.contains("can't find pane") == true, String(describing: chat.sendFailure))
        XCTAssertTrue(chat.canSend, "a failed send left Send off")
        chat.edit("hello!")
        XCTAssertNil(chat.sendFailure)
    }

    func testADialogThatOpensBeforeTheEnterKeepsTheEnterAndTheText() async {
        for opens in [head("a", count: 0, status: .blocked),
                      .head(ConversationHead(agent: .claude, id: "a", count: 0, status: .working, approvals: ["p1"]))] {
            let link = FakeEnvironmentLink()
            let chat = chatView(on: link)
            chat.makeRunner = { { command in
                let output = try await link.view(command)
                // The dialog opens right after the paste reached the Pane, in the pause before Enter.
                if case .paste = command { link.sendConversation([opens]) }
                return output
            } }
            chat.follow()
            link.sendConversation([head("a", count: 0)])
            chat.edit("yes")
            chat.send()
            await eventually("the send did not end") { !chat.isSending }
            XCTAssertEqual(link.commands, [.paste(pane: "%1", text: "yes")], "the Enter went to the dialog")
            XCTAssertEqual(chat.draft, "yes")
            XCTAssertEqual(chat.sendFailure, "Enter not sent: an Approval opened. The text is in the Agent's prompt.")
        }
    }

    func testAPaneLeftBeforeTheEnterGetsNoEnterAndKeepsItsText() async {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        chat.makeRunner = { { command in
            let output = try await link.view(command)
            if case .paste = command { chat.unfollow() }
            return output
        } }
        chat.follow()
        link.sendConversation([head("a", count: 0)])
        chat.edit("yes")
        chat.send()
        await eventually("the paste did not go") { !link.commands.isEmpty }
        chat.follow()
        await eventually("the send did not end") { !chat.isSending }
        XCTAssertEqual(link.commands, [.paste(pane: "%1", text: "yes")], "an Enter went to a Pane whose dialogs the view did not see")
        XCTAssertEqual(chat.draft, "yes")
        XCTAssertEqual(chat.sendFailure, "Enter not sent: the Chat View left the Pane. The text is in the Agent's prompt.")
    }

    func testASendWhoseLinkChangedStopsAndKeepsTheText() async {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        chat.makeRunner = { { _ in throw ChatSendStop.linkChanged } }
        chat.follow()
        link.sendConversation([head("a", count: 0)])
        chat.edit("hello")
        chat.send()
        await eventually("the stopped send said nothing") { chat.sendFailure != nil }
        XCTAssertEqual(chat.draft, "hello")
        XCTAssertEqual(chat.sendFailure, "Not sent: the connection to the Environment changed")
    }

    func testAViewKeepsTheTextInItsInputWhileItDoesNotFollow() {
        let chat = ChatView(paneID: "%1")
        chat.follow()
        chat.edit("for one")
        chat.unfollow()
        XCTAssertEqual(chat.draft, "for one")
        chat.follow()
        XCTAssertEqual(chat.draft, "for one")
    }

    // MARK: Focus

    private func gap(chatView: Bool, gitView: Bool = false, shown: PanelLayout.Shown = .both, last: FocusHolder? = .terminal) -> FocusGap {
        FocusGap(firstResponderIsView: false, paletteIsOpen: false, sheetIsOpen: false, showsEmptyPage: false,
                 gitViewIsOpen: gitView, chatViewIsShown: chatView, layout: PanelLayout(shown: shown), lastFocus: last)
    }

    func testTheChatViewTakesFocusFromTheTerminalItCoversAndTheGitViewCoversTheChatView() {
        XCTAssertEqual(gap(chatView: true, last: .terminal).focusToRestore, .chatView)
        XCTAssertEqual(gap(chatView: true, last: .chatView).focusToRestore, .chatView)
        XCTAssertEqual(gap(chatView: true, last: nil).focusToRestore, .chatView)
        XCTAssertEqual(gap(chatView: false, last: .chatView).focusToRestore, .terminal, "a Terminal View gives the Terminal Focus")
        XCTAssertEqual(gap(chatView: true, gitView: true).focusToRestore, .gitView, "the Git View covers the Chat View")
        XCTAssertEqual(gap(chatView: true, last: .browser).focusToRestore, .browser, "the Browser keeps the Focus it had")
        XCTAssertEqual(gap(chatView: true, shown: .browser, last: .chatView).focusToRestore, .browser,
                       "with the Terminal's place hidden the Chat View has no place")
    }

    // MARK: The drawn list

    /// The rows that the drawn Chat View lists, after the window lays out what changed.
    private func drawnRows(in window: NSWindow) -> [ChatRowView] {
        window.layoutIfNeeded()
        window.contentView?.layoutSubtreeIfNeeded()
        func walk(_ view: NSView) -> [ChatRowView] { ((view as? ChatRowView).map { [$0] } ?? []) + view.subviews.flatMap(walk) }
        return window.contentView.map(walk) ?? []
    }

    private func drawnList(in window: NSWindow) -> NSScrollView? {
        func walk(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.documentView?.subviews.contains(where: { $0 is ChatRowView }) == true { return scroll }
            return view.subviews.lazy.compactMap(walk).first
        }
        return window.contentView.flatMap(walk)
    }

    func testAnAppendToTheTranscriptDrawsOnlyTheNewRow() throws {
        let counted = BodyCount.isOn
        BodyCount.isOn = true
        defer { BodyCount.isOn = counted }
        let link = FakeEnvironmentLink()
        let (chat, window) = drawn(on: link)
        defer { window.contentView = nil }
        chat.follow()
        link.sendConversation([head("a", count: 40)] + entries(0...39).map(ConversationItem.entry))
        eventually("the Chat View drew no rows") { drawnRows(in: window).count >= 40 }
        BodyCount.reset()
        link.sendConversation([head("a", count: 41), .entry(made(40, .user, "appended for the count"))])
        eventually("the appended Entry did not show") { drawnRows(in: window).contains { $0.item.index == 40 } }
        XCTAssertLessThanOrEqual(BodyCount.counts["ChatRow", default: 0], 1, "an append drew old rows again: \(BodyCount.counts)")
    }

    func testTheNewEntriesPillShowsWhenScrolledUpAndTakesTheListToTheEnd() throws {
        let link = FakeEnvironmentLink()
        let (chat, window) = drawn(on: link)
        defer { window.contentView = nil }
        chat.follow()
        link.sendConversation([head("a", count: 40)] + entries(0...39).map(ConversationItem.entry))
        eventually("the Chat View drew no rows") { drawnRows(in: window).count >= 40 }
        let scroll = try XCTUnwrap(drawnList(in: window))
        func buttons(_ view: NSView) -> [NSButton] { ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons) }
        let pill = try XCTUnwrap(window.contentView.map(buttons)?.first { $0.accessibilityIdentifier() == "chat-new-entries" })
        XCTAssertTrue(pill.isHidden, "the pill shows at the end of the list")
        let clip = scroll.contentView
        let end = { max(0, (scroll.documentView?.bounds.height ?? 0) - clip.bounds.height) }
        clip.scroll(to: NSPoint(x: 0, y: end() - 800))
        scroll.reflectScrolledClipView(clip)
        link.sendConversation([head("a", count: 43)] + (40...42).map { .entry(made($0, .user, "pill check \($0)")) })
        eventually("no \"↓ 3 new\": \(pill.isHidden ? "hidden" : pill.title)") { _ = drawnRows(in: window); return !pill.isHidden && pill.title == "↓ 3 new" }
        pill.performClick(nil)
        eventually("the pill stayed after it took the list to the end") { _ = drawnRows(in: window); return pill.isHidden }
        XCTAssertEqual(clip.bounds.origin.y, end(), accuracy: 1, "the pill did not take the list to its end")
    }
}
