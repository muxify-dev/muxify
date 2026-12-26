import SwiftUI
import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// A Chat View takes the place of its own Pane only (ADR 0111): which Chat Views show and where, and which view takes
/// the keys.
@MainActor
final class ChatPanesTests: XCTestCase {
    private struct Shown {
        let app: AppHarness
        let hosted: HostedWindow
        let window: String
        /// The two Panes, left and right. The left one is active.
        let left: TmuxPane, right: TmuxPane
        let terminal: FakeTerminal

        @MainActor var chatPanes: [String] { app.store.chatPanes.map(\.id) }
        @MainActor var active: String? { app.tmux.windows.first { $0.id == window }?.activePaneID }
        @MainActor func chat(_ pane: TmuxPane) -> ChatView? { app.store.chatView(of: pane) }
        @MainActor func select(_ pane: TmuxPane) throws { _ = try app.tmux.run(["select-pane", "-t", pane.id]) }
        @MainActor var terminalHasFocus: Bool { terminal.window?.firstResponder === terminal }
        /// The middle of the Pane, in the Terminal's place.
        @MainActor func middle(of pane: TmuxPane) throws -> CGPoint {
            let frame = try XCTUnwrap(app.store.paneFrames?[pane: XCTUnwrap(PaneID(rawValue: pane.id))])
            return CGPoint(x: frame.midX, y: frame.midY)
        }
    }

    private static let grid = TerminalGrid(columns: 80, rows: 24, cell: CGSize(width: 8, height: 16), origin: CGPoint(x: 2, y: 2))

    /// An App Window on screen with a Window of two Panes side by side; `agents` says which of them run an Agent.
    private func showing(left: Bool = true, right: Bool = true, config: String = "chat_view:\n  open_agents: true\n") async throws -> Shown {
        let app = try AppHarness(self, config: config)
        try app.session("base")
        let window = try app.session("work", panes: 2)
        let ids = app.tmux.panes.filter { $0.windowID == window }.map(\.id)
        for (id, runs) in zip(ids, [left, right]) where runs {
            try app.tmux.start("sleep", in: id)
            try app.tmux.setPaneOption(id, "@muxify_agent", "claude")
            try app.tmux.setPaneOption(id, "@muxify_agent_status", "done")
            try app.tmux.setPaneOption(id, "@muxify_agent_conversation", "c-\(id.dropFirst())")
        }
        _ = try app.tmux.run(["select-pane", "-t", ids[0]])
        try app.tmux.setLayout(window, "0000,80x24,0,0{40x24,0,0,\(ids[0].dropFirst()),39x24,41,0,\(ids[1].dropFirst())}")
        try await app.show(window)
        let terminal = try XCTUnwrap(app.store.terminal as? FakeTerminal)
        terminal.grid = Self.grid
        let hosted = HostedWindow(app, size: NSSize(width: 1400, height: 800)) {
            ContentView(store: $0, configStore: ConfigStore(path: app.configPath))
        }
        addTeardownBlock { @MainActor in hosted.close() }
        try app.tmux.setPaneOption(ids[0], Tmux.agentUnreadOption, "1")
        await app.until("the store did not read the Panes' places") { app.store.paneFrames != nil && app.store.panes.contains { $0.id == ids[0] && $0.unread } }
        await hosted.settle()
        let panes = app.store.panes.filter { $0.windowID == window }
        return Shown(app: app, hosted: hosted, window: window, left: try XCTUnwrap(panes.first { $0.id == ids[0] }),
                     right: try XCTUnwrap(panes.first { $0.id == ids[1] }), terminal: terminal)
    }

    private func focus(_ chat: ChatView?, _ shown: Shown, _ message: String, file: StaticString = #filePath, line: UInt = #line) async {
        await shown.app.until(message, file: file, line: line) {
            shown.hosted.window.contentView?.layoutSubtreeIfNeeded()
            return chat?.hasKeyFocus == true
        }
    }

    private func elements(_ shown: Shown, _ id: String) -> [CGRect] {
        shown.hosted.elements.filter { $0.identifier == id }.map(\.frame).sorted { $0.minX < $1.minX }
    }

    func testTwoAgentsBesideEachOtherShowTwoChatViewsAndEachHoldsItsHooks() async throws {
        let shown = try await showing()
        XCTAssertEqual(shown.chatPanes, [shown.left.id, shown.right.id])
        XCTAssertEqual(shown.app.store.activeChatView?.paneID, shown.left.id)
        XCTAssertEqual(shown.app.store.chatFrame(of: shown.right), CGRect(x: 330, y: 2, width: 312, height: 384))
        for pane in [shown.left, shown.right] {
            XCTAssertEqual(shown.app.link.watchedConversations.last { $0.target == .pane(pane.id) }?.watch, true, "\(pane.id)")
        }
        await shown.hosted.settle()
        let inputs = elements(shown, "chat-input")
        XCTAssertEqual(inputs.count, 2, "two inputs, one in each Pane")
        XCTAssertLessThan(inputs.first?.maxX ?? .infinity, inputs.last?.minX ?? 0, "one Chat View lies over the other")
        await focus(shown.chat(shown.left), shown, "the active Pane's Chat View does not have Focus")
    }

    func testAShellBesideAnAgentStaysVisibleAndTakesItsOwnKeys() async throws {
        let shown = try await showing(right: false)
        XCTAssertEqual(shown.chatPanes, [shown.left.id])
        await focus(shown.chat(shown.left), shown, "the Agent's Chat View does not have Focus")
        try shown.select(shown.right)
        await shown.app.until("the Terminal does not take the keys of the shell Pane") { shown.terminalHasFocus }
        XCTAssertNil(shown.app.store.activeChatPane)
        XCTAssertEqual(shown.chatPanes, [shown.left.id], "the Agent's Chat View went when its Pane stopped being active")
        try shown.select(shown.left)
        await focus(shown.chat(shown.left), shown, "Focus did not go back to the Chat View with the active Pane")
    }

    func testFocusStaysWhereItIsUntilTheActivePaneOrItsViewChanges() async throws {
        let shown = try await showing(right: false)
        await focus(shown.chat(shown.left), shown, "the Agent's Chat View does not have Focus")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        shown.hosted.window.contentView?.addSubview(field)
        shown.hosted.window.makeFirstResponder(field)
        let typing = shown.hosted.window.firstResponder
        try shown.app.tmux.start("vim", in: shown.right.id)
        await shown.app.until("the store did not read") { shown.app.store.panes.contains { $0.id == shown.right.id && $0.command == "vim" } }
        XCTAssertTrue(shown.hosted.window.firstResponder === typing, "an unrelated read moved Focus")
        try shown.select(shown.right)
        await shown.app.until("the store did not read the active Pane") { shown.app.store.activeChatPane == nil }
        await waitForTheMainQueueAsync()
        XCTAssertTrue(shown.hosted.window.firstResponder === typing, "a change of the active Pane took Focus from a text field")
    }

    func testAClickInAShellBesideAChatViewSelectsItAndFocusDoesNotJumpBack() async throws {
        let shown = try await showing(right: false)
        await focus(shown.chat(shown.left), shown, "the Agent's Chat View does not have Focus")
        // tmux with `mouse off` selects no Pane for the click, so the app does.
        shown.app.store.clickedPanes(at: try shown.middle(of: shown.right))
        shown.hosted.window.makeFirstResponder(shown.terminal)
        shown.app.store.releasedPanes()
        await shown.app.until("no select-pane: \(shown.app.link.commands)") { shown.app.link.commands.contains(.selectPane(target: shown.right.id)) }
        await shown.app.until("the store did not read the active Pane") { shown.app.store.activeChatPane == nil }
        await waitForTheMainQueueAsync()
        XCTAssertTrue(shown.terminalHasFocus)
    }

    func testAClickInTheChatViewOfAPaneThatIsNotActiveSelectsItsPane() async throws {
        let shown = try await showing()
        await focus(shown.chat(shown.left), shown, "the active Pane's Chat View does not have Focus")
        shown.app.store.clickedPanes(at: try shown.middle(of: shown.right))
        await shown.app.until("the other Chat View did not take Focus") { shown.chat(shown.right)?.hasKeyFocus == true }
        XCTAssertEqual(shown.active, shown.right.id)
        XCTAssertEqual(shown.chatPanes, [shown.left.id, shown.right.id])
    }

    func testAChatViewTakesTheKeysAtTheClickBeforeTheStoreReadsTheNewActivePane() async throws {
        let shown = try await showing()
        await focus(shown.chat(shown.left), shown, "the active Pane's Chat View does not have Focus")
        var held: [CheckedContinuation<Void, Never>] = []
        shown.app.link.afterRead = { await withCheckedContinuation { held.append($0) } }
        defer {
            shown.app.link.afterRead = nil
            held.forEach { $0.resume() }
        }
        shown.app.store.clickedPanes(at: try shown.middle(of: shown.right))
        await waitForTheMainQueueAsync()
        XCTAssertEqual(shown.app.store.selectedWindow?.activePaneID, shown.left.id, "the store read the new active Pane, so this test proves nothing")
        XCTAssertEqual(shown.chat(shown.right)?.hasKeyFocus, true, "text typed right after the click goes to the other Chat View")
    }

    func testAClickOnNoPaneOrOnAPaneControlSelectsNothingAndTheChatViewKeepsTheKeys() async throws {
        let shown = try await showing(right: false)
        await focus(shown.chat(shown.left), shown, "the Agent's Chat View does not have Focus")
        shown.app.store.pointerInTerminal = try shown.middle(of: shown.right)
        await shown.app.until("no Pane controls") {
            shown.hosted.window.contentView?.layoutSubtreeIfNeeded()
            return shown.app.store.paneOverlays["controls"] != nil
        }
        let controls = try XCTUnwrap(shown.app.store.paneOverlays["controls"])
        shown.app.store.clickedPanes(at: CGPoint(x: controls.midX, y: controls.midY))
        // The border between the Panes: the Terminal takes the click.
        shown.app.store.clickedPanes(at: CGPoint(x: 326, y: 20))
        shown.hosted.window.makeFirstResponder(shown.terminal)
        shown.app.store.releasedPanes()
        await focus(shown.chat(shown.left), shown, "a drag of the border left the keys with the program under the Chat View")
        XCTAssertFalse(shown.app.link.commands.contains { if case .selectPane = $0 { true } else { false } })
    }

    func testAClickThatCannotSelectItsPaneGivesTheKeysBackToTheChatView() async throws {
        let shown = try await showing(right: false)
        await focus(shown.chat(shown.left), shown, "the Agent's Chat View does not have Focus")
        let point = try shown.middle(of: shown.right)
        try shown.app.tmux.killPane(shown.right.id)
        shown.app.store.clickedPanes(at: point)
        shown.hosted.window.makeFirstResponder(shown.terminal)
        await focus(shown.chat(shown.left), shown, "the keys stayed with the program under the Chat View")
    }

    func testAChatViewTakesTheClicksOverAFloatingPaneThatItCovers() async throws {
        let shown = try await showing(right: false)
        let ids = [shown.left, shown.right].map(\.id)
        try shown.app.tmux.setLayout(shown.window, """
        {"V":2,"L":{"t":"h","w":80,"h":24,"x":0,"y":0,"c":[{"t":"p","w":80,"h":24,"x":0,"y":0,"I":"\(ids[0])"},\
        {"t":"p","w":20,"h":6,"x":10,"y":5,"z":0,"I":"\(ids[1])"}]}}
        """)
        await shown.app.until("the store did not read the floating Pane") { shown.app.store.chatFrame(of: shown.right)?.width == 160 }
        let point = try shown.middle(of: shown.right)
        shown.app.store.pointerInTerminal = point
        XCTAssertEqual(shown.app.store.hoveredPane?.pane.id, shown.left.id, "the controls of a Pane that the user cannot see show")
        shown.app.store.clickedPanes(at: point)
        await waitForTheMainQueueAsync()
        XCTAssertFalse(shown.app.link.commands.contains(.selectPane(target: shown.right.id)), "the click selected a Pane that the user cannot see")

        try shown.select(shown.right)
        await shown.app.until("the Chat View covers the active Pane") { shown.chatPanes.isEmpty }
        XCTAssertEqual(shown.app.store.hoveredPane?.pane.id, shown.right.id)
    }

    func testAVisitReadsTheAgentsInTheirTerminalViewOnly() async throws {
        let shown = try await showing(config: "")
        let app = shown.app
        app.store.run(.chatView, on: shown.left)
        XCTAssertEqual(shown.chatPanes, [shown.left.id])
        let base = try XCTUnwrap(app.tmux.windows.first { $0.id != shown.window }).id
        try await app.show(base)
        for pane in [shown.left, shown.right] { try app.tmux.setPaneOption(pane.id, Tmux.agentUnreadOption, "1") }
        await app.until("the store did not read the Unread Agents") { app.store.panes.filter(\.unread).count == 2 }
        try await app.show(shown.window)
        let unread = { (pane: TmuxPane) in app.tmux.panes.first { $0.id == pane.id }?.unread == true }
        await app.until("the visit did not read the Agent beside the Chat View") { !unread(shown.right) }
        XCTAssertTrue(unread(shown.left), "a look at the Terminal read an Agent whose terminal a Chat View covers")
    }

    func testAZoomedPaneShowsItsChatViewAlone() async throws {
        let shown = try await showing()
        let other = shown.chat(shown.right)
        let ids = [shown.left, shown.right].map { $0.id.dropFirst() }
        try shown.app.tmux.setLayout(shown.window, "0000,80x24,0,0{40x24,0,0,\(ids[0]),39x24,41,0,\(ids[1])}", zoomed: true)
        await shown.app.until("the Zoomed Pane does not show alone: \(shown.chatPanes)") { shown.chatPanes == [shown.left.id] }
        XCTAssertEqual(shown.app.store.chatFrame(of: shown.left), CGRect(x: 2, y: 2, width: 640, height: 384))
        XCTAssertTrue(shown.chat(shown.right) === other)
        XCTAssertEqual(other?.watching, false, "a Chat View that is not on the screen holds its Agent's hooks")
    }

    func testWhileThePlacesAreNotKnownTheActivePanesChatViewCoversAllAndTheOthersKeepTheirState() async throws {
        let shown = try await showing()
        let other = try XCTUnwrap(shown.chat(shown.right))
        other.edit("half a message")
        // The Terminal has a new size and tmux has not laid the Window out for it yet.
        shown.terminal.grid = TerminalGrid(columns: 90, rows: 24, cell: Self.grid.cell, origin: Self.grid.origin)
        try shown.app.tmux.setPaneOption(shown.left.id, Tmux.agentUnreadOption, nil)
        await shown.app.until("the store did not read") { shown.app.store.panes.contains { $0.id == shown.left.id && !$0.unread } }
        XCTAssertEqual(shown.chatPanes, [shown.left.id, shown.right.id], "a resize took a Chat View away before tmux could answer")
        // The drag goes on: the wait starts again with each size.
        shown.app.clock.advance(by: .milliseconds(600))
        shown.terminal.grid = TerminalGrid(columns: 100, rows: 24, cell: Self.grid.cell, origin: Self.grid.origin)
        shown.app.store.terminalHost.onResize()
        await waitForTheMainQueueAsync()
        shown.app.clock.advance(by: .milliseconds(600))
        XCTAssertEqual(shown.chatPanes, [shown.left.id, shown.right.id], "a long drag took a Chat View away")
        shown.app.clock.advance(by: .milliseconds(400))
        XCTAssertEqual(shown.chatPanes, [shown.left.id])
        XCTAssertNil(shown.app.store.chatFrame(of: shown.left), "the Chat View does not cover the whole area")
        XCTAssertNil(shown.app.store.hoveredPane)
        shown.terminal.grid = Self.grid
        try shown.app.tmux.setPaneOption(shown.left.id, Tmux.agentUnreadOption, "1")
        await shown.app.until("the Chat Views did not come back") { shown.chatPanes == [shown.left.id, shown.right.id] }
        XCTAssertTrue(shown.chat(shown.right) === other)
        XCTAssertEqual(other.draft, "half a message")
    }

    func testAChatViewGoesWithItsPaneAndNotWithItsWindow() async throws {
        let shown = try await showing()
        let chat = try XCTUnwrap(shown.chat(shown.right))
        try shown.app.tmux.breakPane(shown.right.id)
        await shown.app.until("the Pane did not move") { shown.app.store.panes.contains { $0.id == shown.right.id && $0.windowID != shown.window } }
        XCTAssertTrue(shown.chat(shown.right) === chat)
        XCTAssertFalse(chat.following, "a Chat View of a Window that does not show still follows")
        try shown.app.tmux.killPane(shown.right.id)
        await shown.app.until("the Chat View of a Pane that is gone stayed") { shown.chat(shown.right) == nil }
    }

    func testTheControlOfAPaneThatShowsItsChatViewSwitchesItBackAndSelectsNoPane() async throws {
        let shown = try await showing()
        await focus(shown.chat(shown.left), shown, "the active Pane's Chat View does not have Focus")
        shown.app.store.pointerInTerminal = try shown.middle(of: shown.right)
        await shown.hosted.settle()
        XCTAssertEqual(shown.hosted.element("pane-chat-view")?.label, "Show Terminal View")
        XCTAssertGreaterThanOrEqual(shown.app.store.paneOverlays["controls"]?.minY ?? 0, 24,
                                    "the controls cover the Chat View's top line")
        XCTAssertTrue(shown.hosted.press("pane-chat-view"))
        XCTAssertEqual(shown.chatPanes, [shown.left.id])
        await shown.hosted.settle()
        XCTAssertEqual(shown.hosted.element("pane-chat-view")?.label, "Show Chat View")
        XCTAssertTrue(shown.hosted.press("pane-chat-view"))
        XCTAssertEqual(shown.chatPanes, [shown.left.id, shown.right.id])
        XCTAssertEqual(shown.active, shown.left.id)
        XCTAssertEqual(shown.chat(shown.left)?.hasKeyFocus, true, "a control took Focus from the active Pane")
    }

    func testEachPaneInItsTerminalViewShowsItsOwnAnswerHereBarAndAnswersItsOwnApproval() async throws {
        let shown = try await showing(config: "")
        XCTAssertEqual(shown.chatPanes, [])
        let link = shown.app.link
        for (pane, id) in [(shown.left, "one"), (shown.right, "two")] {
            let at = try XCTUnwrap(link.watchedConversations.lastIndex { $0.target == .pane(pane.id) })
            XCTAssertEqual(link.watchedConversations[at].watch, false, "a Terminal View held the hooks")
            let approval = Approval(id: id, kind: .tool, title: "Allow?", body: "", terminal: .blocked, options: [
                Approval.Option(id: "terminal", label: "Answer in Terminal", toTerminal: true),
            ])
            link.sendConversation([.approval(approval), .head(ConversationHead(agent: .codex, id: pane.id, count: 0, status: .blocked,
                                                                              approvals: [id]))], subscription: at)
        }
        XCTAssertEqual(shown.app.store.heldApprovals.map(\.approval.id), ["one", "two"])
        await shown.hosted.settle()
        let bars = elements(shown, "approval-bar")
        XCTAssertEqual(bars.count, 2)
        XCTAssertLessThan(bars.first?.maxX ?? .infinity, bars.last?.minX ?? 0, "the bars are not in their Panes")
        shown.chat(shown.right)?.answerHere()
        await shown.app.until("no answer went") { !link.approvalAnswers.isEmpty }
        XCTAssertEqual(link.approvalAnswers.map(\.approval), ["two"])
    }
}
