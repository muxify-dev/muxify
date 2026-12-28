import AppKit
import MuxifyTestSupport
import SwiftUI
import XCTest
@testable import MuxifyCore

/// The Pane fade over the Chat Views of the App Window, beside the one over the terminals.
final class ChatViewFadeTests: NativePanesTestCase {
    private struct Shown {
        let app: AppHarness
        let source: FakePaneSource
        let hosted: HostedWindow
        let window: String
        let left: PaneID, right: PaneID
    }

    /// An App Window with a Window of two Panes side by side. The left one is active, and `agents` says which run an Agent.
    private func showing(agents: [Bool] = [true, true], native: Bool = true) async throws -> Shown {
        let source = FakePaneSource()
        let terminals = Terminals(theme: { nil }, failure: { nil }, make: { launch in
            guard let panes = launch.panes else {
                return TerminalSurfaceView(io: .app(onInput: { _ in }), delegate: launch.delegate, scheduler: launch.scheduler)
            }
            return NativePanes(source: panes.source, window: panes.window, delegate: launch.delegate, scheduler: launch.scheduler)
        })
        let app = try AppHarness(self, config: """
        ui:
          native_panes: \(native)
          inactive_pane_opacity: 0.6
        chat_view:
          open_agents: true

        """, terminals: terminals)
        app.link.panes = source
        let window = try app.session("work", panes: 2)
        let ids = app.tmux.panes.filter { $0.windowID == window }.map(\.id)
        for (id, runs) in zip(ids, agents) where runs {
            try app.tmux.start("sleep", in: id)
            try app.tmux.setPaneOption(id, "@muxify_agent", "claude")
            try app.tmux.setPaneOption(id, "@muxify_agent_status", "done")
            try app.tmux.setPaneOption(id, "@muxify_agent_conversation", "c-\(id.dropFirst())")
        }
        _ = try app.tmux.run(["select-pane", "-t", ids[0]])
        app.store.refresh()
        await eventually("no Terminal") { app.store.terminal != nil }
        let hosted = HostedWindow(app, size: NSSize(width: 1400, height: 800)) {
            ContentView(store: $0, configStore: ConfigStore(path: app.configPath))
        }
        addTeardownBlock { @MainActor in
            hosted.close()
            await withCheckedContinuation { wait in app.store.shutdown { wait.resume() } }
        }
        await hosted.settle()
        panes = app.store.terminal as? NativePanes
        XCTAssertEqual(panes != nil, native)
        let shown = Shown(app: app, source: source, hosted: hosted, window: window,
                          left: try XCTUnwrap(PaneID(rawValue: ids[0])), right: try XCTUnwrap(PaneID(rawValue: ids[1])))
        try layout(shown)
        app.clock.advance(by: NativePanes.switchLimit)
        await eventually("the Chat Views do not show") {
            app.store.refresh()
            hosted.root.layoutSubtreeIfNeeded()
            return !app.store.waitingForPanes && app.store.paneFrames != nil && app.store.chatPanes.count == agents.filter { $0 }.count
        }
        await hosted.settle()
        return shown
    }

    /// Lays the Window out in tmux, and in the Terminal's source.
    private func layout(_ shown: Shown, only: Bool = false, zoomed: Bool = false) throws {
        let grid = try XCTUnwrap(shown.app.store.terminal?.grid)
        let (columns, rows, left) = (grid.columns, grid.rows, grid.columns / 2)
        let (one, two) = (shown.left.rawValue.dropFirst(), shown.right.rawValue.dropFirst())
        let text = only ? "0000,\(columns)x\(rows),0,0,\(one)"
            : "0000,\(columns)x\(rows),0,0{\(left)x\(rows),0,0,\(one),\(columns - left - 1)x\(rows),\(left + 1),0,\(two)}"
        try shown.app.tmux.setLayout(shown.window, text, zoomed: zoomed)
        shown.source.onEvent(.layout(try XCTUnwrap(WindowLayout(text)), zoomed: zoomed ? shown.left : nil, active: shown.left))
    }

    private func strength(_ fade: PaneFade) -> Double {
        fade.isHidden ? 0 : (Double(fade.layer?.backgroundColor?.alpha ?? 0) * 100).rounded() / 100
    }

    /// The fades drawn over the Chat Views on the screen, from left to right: one for each, whose parts must agree.
    private func chatFades(_ shown: Shown) async -> [Double] {
        await shown.hosted.settle()
        let terminal = shown.app.store.terminal
        let parts = descendants(of: shown.hosted.root).compactMap { $0 as? PaneFade }
            .filter { fade in !fade.bounds.isEmpty && terminal.map { !fade.isDescendant(of: $0) } ?? true }
        let byPlace = Dictionary(grouping: parts) { $0.convert($0.bounds, to: nil).minX.rounded() }
        return byPlace.sorted { $0.key < $1.key }.map { place in
            let strengths = Set(place.value.map(strength))
            XCTAssertEqual(strengths.count, 1, "the parts of one Chat View fade by different values")
            return strengths.first ?? 0
        }
    }

    private func click(_ pane: PaneID, _ shown: Shown) throws {
        let frame = try XCTUnwrap(shown.app.store.paneFrames?[pane: pane])
        shown.app.store.clickedPanes(at: CGPoint(x: frame.midX, y: frame.midY))
    }

    /// The store's reads wait, so what shows after this comes before tmux's answer.
    private func holdReads(_ shown: Shown) {
        var held: [CheckedContinuation<Void, Never>] = []
        let link = shown.app.link
        link.afterRead = { await withCheckedContinuation { held.append($0) } }
        addTeardownBlock { @MainActor in
            link.afterRead = nil
            held.forEach { $0.resume() }
        }
    }

    func testTheChatViewOfAnInactivePaneFadesAndThatOfALoneOrZoomedPaneDoesNot() async throws {
        let shown = try await showing()
        var chat = await chatFades(shown)
        XCTAssertEqual(chat, [0, 0.4])
        XCTAssertEqual(fades, [0, 0.4])

        try layout(shown, zoomed: true)
        await shown.app.until("the Zoomed Pane does not show alone") { shown.app.store.chatPanes.map(\.id) == [shown.left.rawValue] }
        chat = await chatFades(shown)
        XCTAssertEqual(chat, [0])

        try shown.app.tmux.killPane(shown.right.rawValue)
        try layout(shown, only: true)
        await shown.app.until("the Pane did not go") { shown.app.store.panes.filter { $0.windowID == shown.window }.count == 1 }
        chat = await chatFades(shown)
        XCTAssertEqual(chat, [0])
    }

    func testAClickOnAnInactiveChatViewMovesBothFadesBeforeTmuxAnswersAndSoDoesAClickBack() async throws {
        let shown = try await showing()
        holdReads(shown)
        try click(shown.right, shown)
        XCTAssertEqual(fades, [0.4, 0])
        var chat = await chatFades(shown)
        XCTAssertEqual(chat, [0.4, 0])
        XCTAssertEqual(shown.app.store.selectedWindow?.activePaneID, shown.left.rawValue, "the store read the answer, so this proves nothing")

        try click(shown.left, shown)
        XCTAssertEqual(fades, [0, 0.4])
        chat = await chatFades(shown)
        XCTAssertEqual(chat, [0, 0.4])
        await eventually("the click back did not reach tmux") {
            shown.app.link.commands.last { if case .selectPane = $0 { true } else { false } } == .selectPane(target: shown.left.rawValue)
        }
    }

    func testAClickOnATerminalBesideTheActiveChatViewMovesBothFadesBeforeTmuxAnswers() async throws {
        let shown = try await showing(agents: [true, false])
        var chat = await chatFades(shown)
        XCTAssertEqual(chat, [0])
        XCTAssertEqual(fades, [0, 0.4])
        holdReads(shown)
        try click(shown.right, shown)
        let target = surfaces[1]
        target.mouseDown(with: try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil),
            modifierFlags: [], timestamp: 1, windowNumber: shown.hosted.window.windowNumber, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 1)))
        XCTAssertEqual(fades, [0.4, 0])
        chat = await chatFades(shown)
        XCTAssertEqual(chat, [0.4])
        XCTAssertEqual(shown.app.store.selectedWindow?.activePaneID, shown.left.rawValue, "the store read the answer, so this proves nothing")
    }

    func testAClickThatCannotSelectItsPanePutsTheFadesBack() async throws {
        let shown = try await showing()
        try shown.app.tmux.killPane(shown.right.rawValue)
        try click(shown.right, shown)
        XCTAssertEqual(fades, [0.4, 0])
        await eventually("the fade stayed with the click") { self.fades == [0, 0.4] }
    }

    func testASplitLeavesOneClearPaneBeforeTheStoreReadsIt() async throws {
        let shown = try await showing(agents: [true, false])
        holdReads(shown)
        let grid = try XCTUnwrap(shown.app.store.terminal?.grid)
        let (columns, rows, left) = (grid.columns, grid.rows, grid.columns / 2)
        let (right, top) = (columns - left - 1, rows / 2)
        let (one, two) = (shown.left.rawValue.dropFirst(), shown.right.rawValue.dropFirst())
        let new = try XCTUnwrap(PaneID(rawValue: "%99"))
        func split(_ columns: Int, at x: Int, _ pane: Substring) -> String {
            "\(columns)x\(rows),\(x),0[\(columns)x\(top),\(x),0,\(pane),\(columns)x\(rows - top - 1),\(x),\(top + 1),99]"
        }
        // The new Pane beside the Chat View, then under it.
        for (cells, expected) in [("\(left)x\(rows),0,0,\(one),\(split(right, at: left + 1, two))", [0.4]),
                                  ("\(split(left, at: 0, one)),\(right)x\(rows),\(left + 1),0,\(two)", [0])] {
            try layout(shown)
            var chat = await chatFades(shown)
            XCTAssertEqual(chat, [0])
            let layout = try XCTUnwrap(WindowLayout("0000,\(columns)x\(rows),0,0{\(cells)}"))
            shown.source.onEvent(.layout(layout, zoomed: nil, active: new))
            chat = await chatFades(shown)
            XCTAssertEqual(chat, expected)
            XCTAssertEqual(fades.filter { $0 == 0 }.count, 1)
        }
    }

    func testNoChatViewFadesOverATerminalThatTmuxDraws() async throws {
        let shown = try await showing(native: false)
        var chat = await chatFades(shown)
        XCTAssertEqual(chat, [0, 0])
        // The setting applies at the next attach; the Terminal shown now is still tmux's.
        try shown.app.writeConfig("ui:\n  native_panes: true\n  inactive_pane_opacity: 0.5\nchat_view:\n  open_agents: true\n")
        await eventually("the store did not read the Config") { shown.app.store.config.inactivePaneOpacity.light == 0.5 }
        XCTAssertTrue(shown.app.store.config.nativePanes)
        chat = await chatFades(shown)
        XCTAssertEqual(chat, [0, 0])
    }

    // MARK: The panel

    private func panel(_ opacity: Double, chat: ChatView) -> HostedWindow {
        HostedWindow(ChatViewPanel(chatView: chat, opacity: AppearanceOpacity(light: opacity, dark: opacity)),
                     size: NSSize(width: 600, height: 500))
    }

    private func chatWithACard() -> ChatView {
        let chat = ChatView(paneID: "%1")
        let approval = Approval(id: "p1", kind: .tool, title: "Allow this command?", body: "make build", terminal: .live,
                                options: [Approval.Option(id: "allow", label: "Allow")])
        chat.receive([.approval(approval),
                      .head(ConversationHead(agent: .claude, id: "a", count: 1, status: .working, approvals: ["p1"])),
                      .entry(ConversationEntry(entry: Entry(index: 0, at: nil, role: .user, text: "Build the app, please", turn: 1)))])
        return chat
    }

    private func picture(_ hosted: HostedWindow) throws -> NSBitmapImageRep {
        hosted.layout()
        let image = try XCTUnwrap(hosted.root.bitmapImageRepForCachingDisplay(in: hosted.root.bounds))
        hosted.root.cacheDisplay(in: hosted.root.bounds, to: image)
        return image
    }

    /// How far the pixels of `rows`, from the top in points, are from the background at most.
    private func contrast(_ image: NSBitmapImageRep, _ rows: Range<Int>) throws -> Double {
        let scale = image.pixelsHigh / 500
        func light(_ x: Int, _ y: Int) throws -> Double {
            let color = try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
            return Double(color.redComponent + color.greenComponent + color.blueComponent) / 3
        }
        let background = try light(2, rows.lowerBound * scale)
        var most = 0.0
        for y in stride(from: rows.lowerBound * scale, to: rows.upperBound * scale, by: 1) {
            for x in stride(from: 0, to: image.pixelsWide, by: 1) { most = max(most, abs(try light(x, y) - background)) }
        }
        return most
    }

    func testTheApprovalCardsStayAtFullStrengthWhileTheRestOfThePanelFades() throws {
        let chat = chatWithACard()
        let clear = panel(1, chat: chat)
        defer { clear.close() }
        let clearPicture = try picture(clear)
        let faded = panel(0.4, chat: chat)
        defer { faded.close() }
        let fadedPicture = try picture(faded)
        XCTAssertNil(faded.element("chat-empty"), "the list has no row to fade")
        let card = try XCTUnwrap(faded.element("approval-cards")).frame
        let top = Int((500 - card.maxY).rounded(.up)), bottom = Int((500 - card.minY).rounded(.down))
        XCTAssertGreaterThan(bottom - top, 40)
        XCTAssertGreaterThan(try contrast(clearPicture, top..<bottom), 0.3, "the card is not in the picture")
        XCTAssertEqual(try contrast(fadedPicture, top..<bottom), try contrast(clearPicture, top..<bottom), accuracy: 0.02)
        for (part, rows) in [("Status line", 0..<26), ("list", 30..<(top - 2)), ("input", (bottom + 2)..<500)] {
            let before = try contrast(clearPicture, rows), after = try contrast(fadedPicture, rows)
            XCTAssertGreaterThan(before, 0.1, "\(part) is not in the picture")
            XCTAssertEqual(after, before * 0.4, accuracy: 0.05, part)
        }
    }

    func testAFadedChatViewTakesClicksTheWheelAndTextAsAClearOne() throws {
        let chat = chatWithACard()
        let hosted = panel(0.4, chat: chat)
        defer { hosted.close() }
        hosted.layout()
        let input = try XCTUnwrap(chat.inputView), list = try XCTUnwrap(chat.keyView)
        // AppKit sends the wheel, as a click, to the view that the hit test finds.
        func hit(_ view: NSView) -> NSView? {
            let middle = view.convert(NSPoint(x: view.visibleRect.midX, y: view.visibleRect.midY), to: nil)
            return hosted.root.hitTest(hosted.root.superview?.convert(middle, from: nil) ?? middle)
        }
        XCTAssertTrue(hit(input)?.isDescendant(of: input) == true, "\(String(describing: hit(input)))")
        XCTAssertTrue(hit(list)?.isDescendant(of: list) == true, "\(String(describing: hit(list)))")
        XCTAssertTrue(hosted.window.makeFirstResponder(input))
        (input as? NSTextView)?.insertText("go on", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(chat.draft, "go on")
        XCTAssertFalse(hosted.elements.contains { $0.object is PaneFade }, "the fade is an accessibility element")
    }
}
