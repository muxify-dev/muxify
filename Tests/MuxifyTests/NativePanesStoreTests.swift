import AppKit
import MuxifyTestSupport
import XCTest
@testable import MuxifyCore

/// How the store attaches a Terminal with native Panes.
@MainActor
final class NativePanesStoreTests: XCTestCase {
    func testByDefaultTheTerminalGetsASourceForTheWindow() async throws {
        let app = try AppHarness(self)
        let source = FakePaneSource()
        app.link.panes = source
        let session = app.tmux.newSession("work")
        let window = try XCTUnwrap(app.tmux.windows.first { $0.sessionID == session }?.id)
        app.store.refresh()
        await eventually("no Terminal") { app.store.terminal != nil }

        let terminal = try XCTUnwrap(app.store.terminal as? FakeTerminal)
        XCTAssertIdentical(terminal.panes?.source, source)
        XCTAssertEqual(terminal.panes?.window?.rawValue, window)
    }

    func testWithNativePanesOffTheTerminalAttachesItsOwnClient() async throws {
        let app = try AppHarness(self, config: "ui:\n  native_panes: false\n")
        app.link.panes = FakePaneSource()
        _ = app.tmux.newSession("work")
        app.store.refresh()
        await eventually("no Terminal") { app.store.terminal != nil }

        XCTAssertNil((app.store.terminal as? FakeTerminal)?.panes)
    }

    func testAMissingAbilityIsExplainedOnceForEachVersion() throws {
        let app = try AppHarness(self)

        app.store.explainLimit(.noKeyTables, version: "3.3a")
        XCTAssertEqual(app.store.pills.shown?.title, "Your tmux key bindings need tmux 3.4")
        let first = app.store.pills.shown

        app.store.explainLimit(.noKeyTables, version: "3.3a")
        XCTAssertEqual(app.store.pills.shown, first)

        app.store.explainLimit(.noKeyTables, version: "3.3")
        XCTAssertNotEqual(app.store.pills.shown, first)
    }
}

/// The Sidebar moves when the Router picks a Window. The browser and header follow the first picture.
final class NativeWindowStoreTests: NativePanesTestCase {
    private let source = FakePaneSource()
    private var app: AppHarness!

    override func setUp() async throws {
        try await super.setUp()
        let terminals = Terminals(theme: { nil }, failure: { nil }, make: { launch in
            guard let panes = launch.panes else { return nil }
            return NativePanes(source: panes.source, window: panes.window, delegate: launch.delegate, scheduler: launch.scheduler)
        })
        app = try AppHarness(self, config: "ui:\n  native_panes: true\n", topics: [AppHarness.topic("first")], terminals: terminals)
        app.link.panes = source
        hosting = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.titled],
                           backing: .buffered, defer: false)
        hosting.isReleasedWhenClosed = false
        hosting.contentView = app.store.terminalHost
        let first = try app.session("first", topic: "first")
        app.store.refresh()
        await eventually("the first Window did not attach") { self.source.sizes.last?.window?.rawValue == first }
        app.clock.advance(by: NativePanes.switchLimit)
    }

    override func tearDown() async throws {
        if let app {
            await withCheckedContinuation { wait in app.store.shutdown { wait.resume() } }
        }
        app = nil
        try await super.tearDown()
    }

    func testALateHostReadCannotUndoATopicPickButAClientMoveCan() async throws {
        let first = try XCTUnwrap(source.sizes.last?.window)
        source.clientName = try app.tmux.attachTerminal(to: first.rawValue).tty
        try app.addTopic(AppHarness.topic("second"))
        let second = try app.session("second", topic: "second")
        let inventory = try app.link.snapshotNow()
        app.link.send(.snapshot(inventory))
        func layout(_ number: Int) throws {
            let size = try XCTUnwrap(source.sizes.last)
            let layout = try XCTUnwrap(WindowLayout("0000,\(size.columns)x\(size.rows),0,0,\(number)"))
            source.onEvent(.layout(layout, zoomed: nil, active: try XCTUnwrap(PaneID(rawValue: "%\(number)"))))
        }
        try layout(0)
        app.store.goToTopic(.topic("second"))
        XCTAssertEqual(app.store.board.activeTopic, .topic("second"))
        XCTAssertEqual(source.sizes.last?.window?.rawValue, second)
        try layout(1)
        await waitForTheMainQueueAsync()

        // The Host still lists the first Window when the control Client has reached the second.
        app.link.send(.snapshot(inventory))
        XCTAssertEqual(app.store.board.activeTopic, .topic("second"))
        XCTAssertEqual(source.sizes.last?.window?.rawValue, second)

        // A tmux binding really moves the Client back. No further inventory change follows.
        source.onEvent(.windowChanged(first))
        app.link.send(.snapshot(inventory))
        XCTAssertEqual(app.store.board.activeTopic, .topic("first"), "a read before the layout must follow the Client")
        try layout(0)
        await eventually("the Sidebar did not follow tmux") { self.app.store.board.activeTopic == .topic("first") }
    }

    func testSavePaneRecordingShowsOnlyWhilePanesAreRecordedAndSaysWhereTheFilesAre() async throws {
        defer { PaneRecorder.setOn(false) }
        panes = try XCTUnwrap(app.store.terminal as? NativePanes)
        let size = try XCTUnwrap(source.sizes.last)
        let pane = try XCTUnwrap(PaneID(rawValue: "%1"))
        source.onEvent(.layout(try XCTUnwrap(WindowLayout("0000,\(size.columns)x\(size.rows),0,0,1")), zoomed: nil, active: pane))
        XCTAssertFalse(app.store.palette.commands.contains(.savePaneRecording))
        PaneRecorder.setOn(true)
        XCTAssertTrue(app.store.palette.commands.contains(.savePaneRecording))

        source.text = .success("other")
        source.onEvent(.screen(pane, Data("\u{1b}cshown".utf8)))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("recordings-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        app.store.savePaneRecording(to: PaneRecordingFiles(folder: folder))
        await eventually("no Pill") { self.app.store.pills.shown != nil }
        let saved = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        XCTAssertEqual(app.store.pills.shown?.title, "Saved. The Pane has other text than tmux")
        XCTAssertTrue(app.store.pills.shown?.value.hasSuffix(saved.lastPathComponent) == true)
        XCTAssertEqual(try String(contentsOf: saved.appendingPathComponent("ghostty.txt"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), "shown")
    }

    func testAConfigChangeFadesTheInactivePanesOfAnOpenTerminal() async throws {
        let terminal = try XCTUnwrap(app.store.terminal as? NativePanes)
        panes = terminal
        let size = try XCTUnwrap(source.sizes.last)
        let left = size.columns / 2
        let layout = try XCTUnwrap(WindowLayout(
            "0000,\(size.columns)x\(size.rows),0,0{\(left)x\(size.rows),0,0,1,\(size.columns - left - 1)x\(size.rows),\(left + 1),0,2}"))
        source.onEvent(.layout(layout, zoomed: nil, active: try XCTUnwrap(PaneID(rawValue: "%1"))))
        app.clock.advance(by: NativePanes.switchLimit)
        XCTAssertEqual(fades, [0, 0])

        try app.writeConfig("ui:\n  native_panes: true\n  inactive_pane_opacity: 0.6\n")
        await eventually("the Pane did not fade") { self.fades == [0, 0.4] }
        try app.writeConfig("ui:\n  native_panes: true\n")
        await eventually("the Pane stayed faded") { self.fades == [0, 0] }
        XCTAssertIdentical(app.store.terminal, terminal)
    }

    func testReopeningATopicGivesFocusToTheActivePaneOfTheNewLayout() async throws {
        let terminal = try XCTUnwrap(app.store.terminal as? NativePanes)
        let first = try XCTUnwrap(source.sizes.last?.window)
        source.clientName = try app.tmux.attachTerminal(to: first.rawValue).tty
        try app.addTopic(AppHarness.topic("second"))
        _ = try app.session("second", topic: "second")
        app.link.send(.snapshot(try app.link.snapshotNow()))

        func showSplit(active: Int) throws {
            let size = try XCTUnwrap(source.sizes.last)
            let left = size.columns / 2
            let layout = try XCTUnwrap(WindowLayout(
                "0000,\(size.columns)x\(size.rows),0,0{\(left)x\(size.rows),0,0,1,\(size.columns - left - 1)x\(size.rows),\(left + 1),0,2}"))
            source.onEvent(.layout(layout, zoomed: nil, active: try XCTUnwrap(PaneID(rawValue: "%\(active)"))))
            app.clock.advance(by: NativePanes.switchLimit)
        }
        try showSplit(active: 1)
        terminal.takeFocus()
        let old = try XCTUnwrap(terminal.activeSurface)
        XCTAssertIdentical(hosting.firstResponder, old)
        app.store.goToTopic(.topic("second"))
        try showSplit(active: 1)
        app.store.goToTopic(.topic("first"))
        try showSplit(active: 2)
        XCTAssertEqual(app.store.board.activeTopic, .topic("first"))
        XCTAssertEqual(source.sizes.last?.window, first)
        XCTAssertEqual(terminal.activePane?.rawValue, "%2")
        let current = try XCTUnwrap(terminal.activeSurface)
        XCTAssertFalse(current === old)
        XCTAssertIdentical(hosting.firstResponder, current)
    }

    func testFastPicksKeepTheFirstBrowserAndHeaderUntilTheLastWindowReplacesThem() async throws {
        let first = try XCTUnwrap(app.store.currentBrowser)
        let second = try app.session("second")
        let third = try app.session("third")
        app.store.refresh()
        await eventually("missing Sessions") { self.app.store.windows.count == 3 }
        for id in [second, third] {
            app.store.select(try XCTUnwrap(app.store.windows.first { $0.id == id }))
            XCTAssertEqual(app.store.selectedWindowID, id)
            XCTAssertEqual(source.sizes.last?.window?.rawValue, id)
            XCTAssertIdentical(app.store.presentedBrowser, first)
            XCTAssertEqual(app.store.presentedWindow?.sessionName, "first")
        }
        app.clock.advance(by: NativePanes.switchLimit)
        XCTAssertIdentical(app.store.presentedBrowser, app.store.browser(for: third))
        XCTAssertEqual(app.store.presentedWindow?.sessionName, "third")
    }

    func testANewEnvironmentWithTheSameWindowIDKeepsTheOldTerminalUntilTheLimit() async throws {
        let first = try XCTUnwrap(app.store.terminal)
        let host = RemoteEnvironment(name: "Other", host: "other", username: "user")
        let other = try app.environment(host, topics: [AppHarness.topic("second")], onThisMac: false)
        let session = other.tmux.newSession("second")
        try other.tmux.setOption(session, "@muxify_topic", "second")
        let next = FakePaneSource()
        other.link.panes = next
        app.show(host, link: other.link)
        func card() -> BoardModel.EnvironmentCard? {
            app.store.board.list.compactMap { item -> BoardModel.EnvironmentCard? in
                if case .environmentCard(let card) = item, card.card == .topic("second") { return card }
                return nil
            }.first
        }
        await eventually("the Host has not listed its Window") { card()?.windowCount == 1 }
        app.store.go(to: try XCTUnwrap(card()))
        XCTAssertEqual(next.sizes.last?.window, source.sizes.last?.window)
        XCTAssertEqual(app.store.board.activeTopic, .topic("second"))
        XCTAssertNil(app.store.presentedEnvironment)
        XCTAssertIdentical(first.superview, app.store.terminalHost)
        XCTAssertLessThan(first.alphaValue, 1)
        XCTAssertGreaterThan(first.alphaValue, 0)
        let container = app.store.terminalHost
        XCTAssertIdentical(container.hitTest(NSPoint(x: container.frame.midX, y: container.frame.midY)), container)
        app.clock.advance(by: NativePanes.switchLimit - .milliseconds(1))
        XCTAssertIdentical(first.superview, container)
        app.clock.advance(by: .milliseconds(1))
        XCTAssertNil(first.superview)
        XCTAssertEqual(app.store.presentedEnvironment, host)
        XCTAssertEqual(app.store.terminal?.alphaValue, 1)
    }
}
