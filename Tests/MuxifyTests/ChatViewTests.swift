import AppKit
import XCTest
@testable import MuxifyCore

/// The Chat View's rules (ADR 0108): which Panes open in it, that the switch stays with the Pane, what the view shows of
/// the feed, and where Focus goes.
@MainActor
final class ChatViewTests: XCTestCase {
    private func pane(_ id: String, agent: String = "", command: String? = nil, active: Bool = false) -> TmuxPane {
        TmuxPane(id: id, windowID: "@1", index: 0, isActive: active, title: "", path: "/work/app",
                 command: command ?? (agent.isEmpty ? "zsh" : "2.1.289"), agent: agent, agentStatus: agent.isEmpty ? "" : "working",
                 unread: false)
    }

    private func entry(_ index: Int, _ role: Entry.Role = .assistant, _ text: String = "text") -> ConversationItem {
        .entry(ConversationEntry(entry: Entry(index: index, at: nil, role: role, text: text, turn: 1)))
    }

    private func head(_ id: String?, count: Int, agent: AgentKind? = .claude, status: AgentStatus? = .working) -> ConversationItem {
        .head(ConversationHead(agent: agent, id: id, count: count, status: status))
    }

    // MARK: The default and the switch

    func testOnlyAClaudeOrCodexPaneThatTheLinkCanReadOpensInTheChatView() {
        let views = PaneViews()
        let features = EnvironmentFeatures.all
        XCTAssertEqual(views.view(of: pane("%1", agent: "claude"), features: features), .chat)
        XCTAssertEqual(views.view(of: pane("%2", agent: "codex"), features: features), .chat)
        XCTAssertEqual(views.view(of: pane("%3"), features: features), .terminal, "a shell Pane has only its Terminal View")
        XCTAssertEqual(views.view(of: pane("%4", agent: "pi"), features: features), .terminal, "Pi has no Chat Adapter")
        XCTAssertEqual(views.view(of: pane("%5", agent: "opencode"), features: features), .terminal, "OpenCode has no Chat Adapter")
        XCTAssertEqual(views.view(of: pane("%6", agent: "not-an-agent"), features: features), .terminal, "an Agent of an unknown kind")
        XCTAssertEqual(views.view(of: pane("%7", agent: "claude", command: "zsh"), features: features), .terminal,
                       "an Agent that ended and left its options in a shell")
        XCTAssertEqual(views.view(of: pane("%1", agent: "claude"), features: [.topics, .git, .worktrees]), .terminal,
                       "a Host Server without the conversation capability")
        XCTAssertEqual(views.view(of: pane("%1", agent: "claude"), features: []), .terminal, "a Sessions-only link")
    }

    func testTheSwitchStaysWithItsPaneAcrossAChangeOfTheActivePane() {
        var views = PaneViews()
        let features = EnvironmentFeatures.all
        let first = pane("%1", agent: "claude"), second = pane("%2", agent: "codex")
        views.switchView(of: first, to: .terminal)
        XCTAssertEqual(views.view(of: second, features: features), .chat, "another Pane did not keep its default")
        views.switchView(of: second, to: .terminal)
        views.switchView(of: second, to: .chat)
        XCTAssertEqual(views.view(of: first, features: features), .terminal, "the first Pane lost its switch while the second was active")
        XCTAssertEqual(views.view(of: second, features: features), .chat)
    }

    func testAPaneThatLostItsChoiceStartsInTheDefaultAgain() {
        var views = PaneViews()
        let first = pane("%1", agent: "claude")
        views.switchView(of: first, to: .terminal)
        views.keep(only: ["%2"])
        XCTAssertEqual(views.view(of: first, features: .all), .chat, "a new Pane with a used id kept the old Pane's switch")
    }

    // MARK: What the view shows

    func testTheChatViewFollowsThePaneItIsToldAndGivesItBack() {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        chat.follow("%1")
        XCTAssertEqual(link.watchedConversations.map(\.target), [.pane("%1")])
        chat.follow("%1")
        XCTAssertEqual(link.watchedConversations.count, 1, "following the same Pane again subscribed again")

        link.sendConversation([head("a", count: 1), entry(0, .user, "hello")])
        XCTAssertEqual(chat.entries.map(\.entry.text), ["hello"])

        chat.follow("%2")
        XCTAssertEqual(link.cancelledConversations, 1, "the old Pane's subscription kept running")
        XCTAssertEqual(link.watchedConversations.map(\.target), [.pane("%1"), .pane("%2")])
        XCTAssertEqual(chat.entries, [], "the new Pane showed the old Pane's Entries")
        XCTAssertNil(chat.head)

        chat.follow(nil)
        XCTAssertEqual(link.cancelledConversations, 2, "giving the place back to the Terminal left a subscription")
        XCTAssertNil(chat.paneID)
    }

    func testALateItemOfAnOldSubscriptionIsDropped() {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        chat.follow("%1")
        chat.follow("%2")
        link.sendConversation([head("new", count: 1), entry(0, .user, "new")])
        link.sendConversation([head("old", count: 1), entry(0, .user, "old")], subscription: 0)
        XCTAssertEqual(chat.entries.map(\.entry.text), ["new"])
    }

    func testANewConversationIdStartsTheListAgainAndAShorterTranscriptDropsTheEntriesPastIt() {
        let chat = ChatView(windowID: "@1")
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
        let chat = ChatView(windowID: "@1")
        XCTAssertNil(chat.emptyState, "before the first head the view says nothing")
        chat.receive([head(nil, count: 0, agent: .claude, status: .working)])
        XCTAssertEqual(chat.emptyState, "No turn yet")
        XCTAssertEqual(chat.statusLine, "Claude Code · working")
        chat.receive([head(nil, count: 0, agent: nil, status: nil)])
        XCTAssertEqual(chat.emptyState, "Agent ended")
        XCTAssertNil(chat.statusLine)
        chat.receive([head("a", count: 1, agent: .codex, status: .blocked), entry(0, .user, "hi")])
        XCTAssertNil(chat.emptyState, "a list with rows has no empty state")
        XCTAssertEqual(chat.statusLine, "Codex · blocked")
    }

    func testANewLinkAsksOnlyForTheEntriesAfterTheLastOneHeld() {
        let link = FakeEnvironmentLink()
        let chat = chatView(on: link)
        chat.follow("%1")
        link.sendConversation([head("a", count: 2), entry(0, .user, "one"), entry(1, .assistant, "two")])
        chat.linkChanged()
        XCTAssertEqual(link.cancelledConversations, 1)
        XCTAssertEqual(link.watchedConversations.count, 2)
        XCTAssertEqual(link.watchedConversations.last?.after, 1)
        XCTAssertEqual(link.watchedConversations.last?.have, "a")
        link.sendConversation([head("a", count: 3), entry(2, .assistant, "three")])
        XCTAssertEqual(chat.entries.map(\.entry.text), ["one", "two", "three"])
    }

    func testEachPaneKeepsItsScrollAnchor() {
        let chat = ChatView(windowID: "@1")
        XCTAssertEqual(chat.anchor(for: "%1"), .end, "a Pane opens at the last row")
        chat.setAnchor(.offset(120), for: "%1")
        chat.setAnchor(.end, for: "%2")
        XCTAssertEqual(chat.anchor(for: "%1"), .offset(120))
        XCTAssertEqual(chat.anchor(for: "%2"), .end)
    }

    private func chatView(on link: FakeEnvironmentLink) -> ChatView {
        let chat = ChatView(windowID: "@1")
        chat.watcher = { target, after, have, onItems in link.watchConversation(target, after: after, have: have, onItems) }
        return chat
    }

    // MARK: Keys

    private func key(_ characters: String, _ modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
                         characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0)!
    }

    func testAKeyThatTypesTextGoesToTheTerminalAndAnyOtherKeyDoesNothing() {
        for typed in ["a", "A", " ", "/", "1", "é", "\r"] {
            XCTAssertTrue(ChatListContainer.typesText(key(typed)), "\(typed.debugDescription) should go to the terminal")
        }
        XCTAssertTrue(ChatListContainer.typesText(key("A", .shift)))
        let arrow = String(UnicodeScalar(NSUpArrowFunctionKey)!)
        for other in [arrow, "\u{1b}", "\u{7f}", "\t", "\u{3}"] {
            XCTAssertFalse(ChatListContainer.typesText(key(other)), "\(other.debugDescription) should do nothing")
        }
        XCTAssertFalse(ChatListContainer.typesText(key("a", .command)), "a ⌘ key is for the menu, not the terminal")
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
}
