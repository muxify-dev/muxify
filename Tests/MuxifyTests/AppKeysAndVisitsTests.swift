import AppKit
import SwiftUI
import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

/// Keybindings, Commands and visits whose result is a tmux command, a Read mark or a Location, on an App Window that
/// shows a live Session: the Pane and Window keys, the Read keys, the Chat View switch, and what a visit to an Empty
/// Topic reads.
@MainActor
final class AppKeysAndVisitsTests: XCTestCase {
    private typealias Topic = AppHarness

    /// A Session whose one Pane runs an Agent of `status`, Unread when `unread`; returns its Window and Pane.
    private func agentSession(_ app: AppHarness, _ name: String, topic: String? = nil, status: String = "done",
                              unread: Bool = true) throws -> (window: String, pane: String) {
        let window = try app.session(name, topic: topic)
        let pane = try XCTUnwrap(app.tmux.panes.first { $0.windowID == window }).id
        try app.tmux.start("sleep", in: pane)
        try app.tmux.setPaneOption(pane, "@muxify_agent", "claude")
        try app.tmux.setPaneOption(pane, "@muxify_agent_status", status)
        if unread { try app.tmux.setPaneOption(pane, Tmux.agentUnreadOption, "1") }
        return (window, pane)
    }

    private func unread(_ app: AppHarness, _ pane: String) -> Bool {
        app.tmux.panes.first { $0.id == pane }?.unread == true
    }

    // MARK: Pane and Window keys

    func testEqualizePanesRunsSelectLayoutOnTheWindowsPane() async throws {
        let app = try AppHarness(self)
        let window = try app.session("panels", panes: 2)
        try await app.show(window)
        let active = try XCTUnwrap(app.tmux.windows.first { $0.id == window }?.activePaneID)
        app.palette.run("Equalize Panes")
        await app.until("Equalize Panes sent no select-layout: \(app.link.commands)") {
            app.link.commands.contains(.selectLayout(target: active))
        }
    }

    func testTheToggleLastWindowKeyGoesToTheLastWindowAndBackAgain() async throws {
        let app = try AppHarness(self, config: "keybindings:\n  toggle_last_window: ctrl+alt+l\n")
        let a = try app.session("panels")
        let session = try XCTUnwrap(app.sessionOf(a))
        let b = try XCTUnwrap(app.tmux.run(["new-window", "-d", "-P", "-F", "#{window_id}", "-t", session])
            .split(separator: "\n").first.map(String.init))
        try await app.show(a)
        try await app.show(b)
        func isLast(_ window: String) -> Bool { app.tmux.windows.first { $0.id == window }?.isLastWindow == true }
        await app.until("tmux does not mark \(a) as the Last Window") { isLast(a) }
        for (expected, left) in [(a, b), (b, a)] {
            await app.until("the store did not read the Last Window \(expected)") { app.store.windows.first { $0.id == expected }?.isLastWindow == true }
            app.keys.press("⌃⌥L")
            await app.until("toggle_last_window did not go to \(expected)") { app.terminalWindow == expected && app.store.selectedWindowID == expected }
            await app.until("tmux does not mark \(left), the Window just left, as the Last Window") { isLast(left) }
        }
    }

    func testTheTerminalToggleHidesTheTerminalAndTellsTmuxThatTheBrowserIsAlone() async throws {
        let app = try AppHarness(self)
        let window = try app.session("panels")
        try await app.show(window)
        app.store.toggle(.browser)
        XCTAssertEqual(app.store.panelLayout.shown, .both, "the Browser toggle did not show the Browser")
        app.store.toggle(.terminal)
        XCTAssertEqual(app.store.panelLayout.shown, .browser, "the Terminal toggle did not hide the Terminal")
        // The store writes a Window's Browser state onto the tmux Window 300 ms after the last change.
        app.clock.advance(by: .milliseconds(300))
        await app.until("the tmux Window does not say that the Browser is alone") {
            app.tmux.windows.first { $0.id == window }?.storedBrowser.layout.shown == .browser
        }
        app.store.toggle(.terminal)
        XCTAssertEqual(app.store.panelLayout.shown, .both, "the Terminal toggle did not show the Terminal again")
        app.clock.advance(by: .milliseconds(300))
        await app.until("the tmux Window does not say that both sides show") {
            app.tmux.windows.first { $0.id == window }?.storedBrowser.layout.shown == .both
        }
    }

    // MARK: Read keys

    func testRemappedReadUnreadAndAllReadKeysActOnTheShownWindowAndTheEnvironment() async throws {
        let app = try AppHarness(self, config: """
            keybindings:
              mark_read: ctrl+alt+r
              mark_unread: ctrl+alt+u
              mark_all_read: ctrl+alt+a
            notifications:
              manual_read: true

            """)
        let (window, pane) = try agentSession(app, "unread-remap")
        let (_, other) = try agentSession(app, "unread-remap-other", status: "working")
        try await app.show(window)
        await app.until("the store did not read the Agents") { app.store.agents.count == 2 }
        // A read key acts only when the store can change the Read state: not while a read or a switch is still
        // under way. Each press waits for that, as a person sees it in the enabled Command.
        await app.until("the store cannot mark the shown Agent Read") { app.store.canChangeRead(.read, in: app.store.currentReadTarget) }
        app.keys.press("⌃⌥R")
        await app.until("⌃⌥R did not read the shown Agent: \(app.link.requests) \(app.alerts) \(app.store.pills.shown.map { $0.title + " " + $0.value } ?? "")") { !self.unread(app, pane) }
        XCTAssertTrue(unread(app, other), "⌃⌥R read an Agent of another Session")
        await app.until("the store cannot mark the shown Agent Unread") { app.store.canChangeRead(.unread, in: app.store.currentReadTarget) }
        app.keys.press("⌃⌥U")
        await app.until("⌃⌥U did not make the shown Agent Unread") { self.unread(app, pane) }
        await app.until("the store cannot mark every Agent Read") { app.store.canChangeRead(.read, in: .environment) }
        app.keys.press("⌃⌥A")
        await app.until("⌃⌥A did not read every Agent") { !self.unread(app, pane) && !self.unread(app, other) }
    }

    func testWithManualReadingNavigationKeepsUnreadAndMarkReadReadsOnlyTheShownWindowInSessions() async throws {
        let app = try AppHarness(self, config: "notifications:\n  manual_read: true\n", topics: [Topic.topic("manual-topic")])
        let (first, one) = try agentSession(app, "manual-one", topic: "manual-topic")
        let (_, two) = try agentSession(app, "manual-two", topic: "manual-topic", status: "failed")
        let (_, other) = try agentSession(app, "manual-other")
        try await app.show(first)
        app.store.goToTopic(.topic("manual-topic"))
        await app.until("Go to Topic did not show the Topic's Window") { app.store.selectedWindowID == first }
        app.clock.advance(by: .seconds(3))
        await waitForTheMainQueueAsync()
        XCTAssertTrue(unread(app, one) && unread(app, two), "a visit read an Agent with manual_read on")
        XCTAssertTrue(app.menu.choose("View", "Switch to Sessions"))
        await app.until("Commands does not offer Mark Read: \(app.store.currentReadTarget.map { "\($0)" } ?? "no target")") {
            app.palette.offers("Mark Read")
        }
        app.palette.run("Mark Read")
        await app.until("Mark Read did not read the shown Window's Agent") { !self.unread(app, one) }
        XCTAssertTrue(unread(app, two), "Mark Read read another Window of the Topic")
        XCTAssertTrue(unread(app, other), "Mark Read read an Agent of another Topic")
    }

    // MARK: The Chat View

    func testTheChatViewKeyAndTheViewMenuSwitchThePaneAndTheItemSaysWhatItSwitchesTo() async throws {
        let app = try AppHarness(self, config: "chat_view:\n  open_agents: true\n")
        let (window, pane) = try agentSession(app, "chat", status: "working", unread: false)
        try app.tmux.setPaneOption(pane, "@muxify_agent_conversation", "6556aa6c-7edd-4a18-9ec2-72926dd97a52")
        try await app.show(window)
        await app.until("the Agent's Pane did not open in the Chat View") { app.store.activeChatPane?.id == pane }
        XCTAssertEqual(app.menu.item("View", "Show Terminal View")?.isEnabled, true, "the View menu does not offer the Terminal View")
        app.keys.press("⌥⌘C")
        XCTAssertNil(app.store.activeChatPane, "the key did not switch to the Terminal View")
        XCTAssertNotNil(app.menu.item("View", "Show Chat View"), "the View menu does not say it switches back")
        XCTAssertTrue(app.menu.choose("View", "Show Chat View"))
        XCTAssertEqual(app.store.activeChatPane?.id, pane, "the View menu did not switch back to the Chat View")
    }

    func testTheHeaderIconSwitchesToTheTerminalViewAndThePaneKeepsIt() async throws {
        let app = try AppHarness(self, config: "chat_view:\n  open_agents: true\n")
        let (window, agent) = try agentSession(app, "chat-icon", status: "working", unread: false)
        try app.tmux.setPaneOption(agent, "@muxify_agent_conversation", "6556aa6c-7edd-4a18-9ec2-72926dd97a52")
        let shell = try app.tmux.splitWindow(agent)
        _ = try app.tmux.run(["select-pane", "-t", agent])
        try await app.show(window)
        await app.until("the Agent's Pane did not open in the Chat View") { app.store.activeChatPane?.id == agent }
        // The Terminal, the Chat View over it and the Header icon, in one hidden window, as the App Window has them.
        let chat = try XCTUnwrap(app.store.activeChatView)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 640))
        for (view, frame) in [(app.store.terminalHost, NSRect(x: 0, y: 0, width: 900, height: 600)),
                              (NSHostingView(rootView: ChatViewPanel(chatView: chat).environment(\.scheduler, app.clock)),
                               NSRect(x: 0, y: 0, width: 900, height: 600)),
                              (NSHostingView(rootView: HeaderChatButton(store: app.store, help: { $0 })
                                .transaction { $0.disablesAnimations = true }), NSRect(x: 0, y: 600, width: 120, height: 40))] {
            view.frame = frame
            content.addSubview(view)
        }
        let header = HostedWindow(content, size: content.frame.size)
        defer { header.close() }
        await header.settle()
        chat.takeFocus()
        await app.until("the Chat View did not take Focus") { chat.hasKeyFocus }
        let icon = { header.element("toggle-chat-view")?.value }
        XCTAssertTrue(header.press("toggle-chat-view"), "the Header icon took no press")
        XCTAssertNil(app.store.activeChatPane, "the Header icon did not switch to the Terminal View")
        await app.until("the Terminal does not have Focus") { app.store.terminalHasFocus }
        await header.settle()
        XCTAssertEqual(icon(), "off", "the Header icon does not show the Terminal View")
        // The shell Pane, then the Agent Pane again: the Pane is still in the Terminal View.
        _ = try app.tmux.run(["select-pane", "-t", shell])
        await app.until("the Header icon stays for the shell Pane") { app.store.chatOfferedPane == nil }
        await header.settle()
        XCTAssertNil(header.element("toggle-chat-view"), "the Header icon shows for the shell Pane")
        _ = try app.tmux.run(["select-pane", "-t", agent])
        await app.until("the Header icon is missing for the Agent Pane") { app.store.chatOfferedPane?.id == agent }
        await waitForTheMainQueueAsync()
        await header.settle()
        XCTAssertNil(app.store.activeChatPane, "the Agent Pane went back to the Chat View after another Pane was active")
        XCTAssertEqual(icon(), "off", "the Header icon does not show the Terminal View for the Agent Pane")
    }

    // MARK: Visits to an Empty Topic

    func testWithAutomaticReadingAnEmptyTopicIsReadOnlyOnTheNextVisit() async throws {
        let app = try AppHarness(self, config: "notifications:\n  manual_read: false\n",
                                 topics: [Topic.topic("empty-auto-target"), Topic.topic("empty-auto-away")])
        try await app.show(app.session("base"))
        try await app.recordsRead()
        app.store.goToTopic(.topic("empty-auto-target"))
        await app.until("the Empty Topic page did not show") { app.emptyTopicPage == .topic("empty-auto-target") }
        app.palette.run("Mark Unread")
        await app.until("Mark Unread did not mark the Topic") { (try? app.record("empty-auto-target"))??.isUnread == true }
        let reads = app.link.topicsMarkedRead.count
        app.store.goToTopic(.topic("empty-auto-target"))
        app.clock.advance(by: .seconds(3))
        await waitForTheMainQueueAsync()
        XCTAssertEqual(app.link.topicsMarkedRead.count, reads, "going to the Topic it shows read it")
        XCTAssertEqual(try app.record("empty-auto-target")?.isUnread, true)
        app.store.goToTopic(.topic("empty-auto-away"))
        await app.until("the other Empty Topic page did not show") { app.emptyTopicPage == .topic("empty-auto-away") }
        app.store.goToTopic(.topic("empty-auto-target"))
        await app.until("the next visit did not read the Topic: \(app.link.topicsMarkedRead)") {
            app.link.topicsMarkedRead.dropFirst(reads).contains(["empty-auto-target"])
        }
    }

    func testWithAutomaticReadingAVisitToALiveTopicKeepsItsUnreadRecord() async throws {
        let app = try AppHarness(self, config: "notifications:\n  manual_read: false\n",
                                 topics: [Topic.topic("live-auto-target"), Topic.topic("live-auto-away")])
        let (window, _) = try agentSession(app, "live-auto-target", topic: "live-auto-target", status: "working", unread: false)
        try await app.show(window)
        try await app.recordsRead()
        await app.until("the visit's own read did not end, so no row offers Mark Unread") {
            app.store.canChangeRead(.unread, in: .topic("live-auto-target"))
        }
        app.palette.open(named: "Go to…", query: "live-auto-target")
        app.palette.act("Mark Unread", on: "topic-live-auto-target")
        await app.until("Mark Unread did not mark the Topic") { (try? app.record("live-auto-target"))??.isUnread == true }
        app.store.goToTopic(.topic("live-auto-away"))
        await app.until("the Empty Topic page did not show") { app.emptyTopicPage == .topic("live-auto-away") }
        app.store.goToTopic(.topic("live-auto-target"))
        await app.until("the Topic's Window did not show") { app.store.selectedWindowID == window }
        app.clock.advance(by: .seconds(3))
        await waitForTheMainQueueAsync()
        XCTAssertFalse(app.link.topicsMarkedRead.contains(["live-auto-target"]), "a visit to the live Topic read its record")
        XCTAssertEqual(try app.record("live-auto-target")?.isUnread, true)
    }

    func testTheEmptyTopicPageStaysWhenTheTmuxServerStops() async throws {
        let app = try AppHarness(self, topics: [Topic.topic("offline-stays-target")])
        try await app.show(app.session("base"))
        try await app.recordsRead()
        app.store.goToTopic(.topic("offline-stays-target"))
        await app.until("the Empty Topic page did not show") { app.emptyTopicPage == .topic("offline-stays-target") }
        app.tmux.killServer()
        await app.until("the store did not see the server stop") { !app.store.serverRunning }
        app.clock.advance(by: .seconds(3))
        await waitForTheMainQueueAsync()
        XCTAssertEqual(app.emptyTopicPage, .topic("offline-stays-target"), "the Empty Topic page closed with the server")
    }

    /// The App Window's views show the Git View that `currentGitView` gives.
    func testAnEmptyTopicPageShowsNoGitViewAndItsWindowShowsItAgainAsItWasLeft() async throws {
        let app = try AppHarness(self, topics: [Topic.topic("gv-empty-page")])
        let window = try app.session("base")
        try await app.show(window)
        try await app.recordsRead()
        app.store.toggleGitView()
        let gitView = try XCTUnwrap(app.store.currentGitView)
        XCTAssertTrue(gitView.isOpen, "the Git View did not open")
        gitView.perform(.tab(.branches))
        app.store.goToTopic(.topic("gv-empty-page"))
        await app.until("the Empty Topic page did not show") { app.emptyTopicPage == .topic("gv-empty-page") }
        XCTAssertNil(app.store.currentGitView, "the Git View shows over the Empty Topic page")
        try await app.show(window)
        XCTAssertTrue(app.store.currentGitView === gitView, "the Window did not show its Git View again")
        XCTAssertTrue(gitView.isOpen)
        XCTAssertEqual(gitView.list, .branches, "the Git View was not as it was left")
    }

    // MARK: The Sidebar's cards

    func testGoToSessionGoesToTheSessionsActiveWindow() async throws {
        let app = try AppHarness(self)
        let base = try app.session("base")
        let first = try app.session("card-session")
        let session = try XCTUnwrap(app.sessionOf(first))
        let second = try XCTUnwrap(app.tmux.run(["new-window", "-d", "-P", "-F", "#{window_id}", "-t", session])
            .split(separator: "\n").first.map(String.init))
        try app.tmux.selectWindow(second)
        try await app.show(base)
        app.store.sidebarMode = .sessions
        app.store.goToSession(session)
        await app.until("Go to Session did not go to its active Window \(second): the Terminal is on \(app.terminalWindow ?? "none")") {
            app.terminalWindow == second
        }
    }

    func testSessionsModeListsEverySessionThoseOfTopicsToo() async throws {
        let app = try AppHarness(self, topics: [Topic.topic("listed-topic")])
        try await app.show(app.session("base"))
        try app.session("listed")
        try app.session("alpha/listed-topic", topic: "listed-topic")
        app.store.sidebarMode = .sessions
        let live = Set(app.tmux.windows.map(\.sessionID))
        await app.until("Sessions mode lacks Sessions: \(app.store.sessions.map(\.name))") { Set(app.store.sessions.map(\.id)) == live }
        XCTAssertEqual(app.store.shownSidebarMode, .sessions)
        XCTAssertTrue(app.store.board.groups.isEmpty, "Sessions mode lists the Settled group")
    }

    func testTheBenchLineShowsTheBenchAndGoingBetweenTopicsKeepsItShown() async throws {
        let app = try AppHarness(self, topics: [Topic.topic("bench-toggle-a", order: 0), Topic.topic("bench-toggle-b", order: 1),
                                                Topic.topic("bench-toggle-c", order: 2)], benchLineAfter: "bench-toggle-a")
        var windows: [String: String] = [:]
        for card in ["a", "b", "c"] { windows[card] = try app.session("bench-toggle-" + card, topic: "bench-toggle-" + card) }
        try await app.show(try XCTUnwrap(windows["a"]))
        try await app.recordsRead()
        if app.store.board.isBenchShown == true { app.store.toggleBench() }
        let below = { Array(app.board.drop { $0 != "bench line" }.dropFirst()).filter { $0.hasPrefix("bench-toggle") } }
        XCTAssertEqual(below(), [], "a hidden Bench shows cards: \(app.board)")
        XCTAssertLessThan(try XCTUnwrap(app.board.firstIndex(of: "bench-toggle-a")), try XCTUnwrap(app.board.firstIndex(of: "bench line")))
        XCTAssertEqual(app.menu.item("View", "Show Bench")?.isEnabled, true)
        app.store.toggleBench()
        XCTAssertEqual(below(), ["bench-toggle-b", "bench-toggle-c"], "showing the Bench did not show the Benched cards")
        try await app.show(try XCTUnwrap(windows["b"]))
        try await app.show(try XCTUnwrap(windows["c"]))
        XCTAssertEqual(app.store.board.isBenchShown, true, "going from one Benched Topic to another hid the Bench")
        try await app.show(try XCTUnwrap(windows["a"]))
        app.clock.advance(by: .seconds(3))
        await waitForTheMainQueueAsync()
        XCTAssertEqual(app.store.board.isBenchShown, true, "going to the Topic In Play hid the Bench")
        XCTAssertNotNil(app.menu.item("View", "Hide Bench"))
    }
}

/// Lets the main queue run the jobs queued before the call, from an async test on the main actor.
@MainActor
func waitForTheMainQueueAsync() async {
    await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
}
