import AppKit
import GhosttyKit
import MuxifyTestSupport
import XCTest
@testable import MuxifyCore

/// `NativePanes` with real Ghostty Surfaces, on no screen.
@MainActor
class NativePanesTestCase: XCTestCase {
    let delegate = NativePanesDelegate()
    var panes: NativePanes!
    var hosting: NSWindow!

    override func setUp() async throws {
        _ = NSApplication.shared
        GhosttyRuntime.shared.start(ghosttyConfigFile: nil, theme: nil)
    }

    override func tearDown() async throws {
        panes?.close()
        panes = nil
        hosting = nil
    }

    override class func tearDown() {
        MainActor.assumeIsolated { GhosttyRuntime.shared.stop() }
        super.tearDown()
    }

    func show(_ source: any PaneSource, window: WindowID?, scheduler: any Scheduler = SystemScheduler.shared) throws {
        panes = try XCTUnwrap(NativePanes(source: source, window: window, delegate: delegate, scheduler: scheduler))
        delegate.panes = panes
        hosting = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.titled],
                           backing: .buffered, defer: false)
        hosting.isReleasedWhenClosed = false
        hosting.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        panes.frame = hosting.contentView!.bounds
        hosting.contentView!.addSubview(panes)
    }

    /// The Surfaces of the Panes on the screen, from left to right.
    var surfaces: [TerminalSurfaceView] {
        descendants(of: panes).compactMap { $0 as? TerminalSurfaceView }
            .filter { $0.accessibilityIdentifier() == "native-pane" && !$0.isHiddenOrHasHiddenAncestor }
            .sorted { $0.convert(NSPoint.zero, to: panes).x < $1.convert(NSPoint.zero, to: panes).x }
    }

    func descendants(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { descendants(of: $0) }
    }

    /// How strong the Pane fade of each Surface on the screen is, from left to right; 0 without one.
    var fades: [Double] {
        surfaces.map { surface in
            guard let fade = surface.superview?.subviews.first(where: { $0 is PaneFade }), !fade.isHidden else { return 0 }
            XCTAssertEqual(fade.frame, surface.superview?.bounds)
            let alpha = Double(fade.layer?.backgroundColor?.alpha ?? 0)
            return (alpha * 100).rounded() / 100
        }
    }

    func press(_ view: NSView, keyCode: UInt16, characters: String, modifiers: NSEvent.ModifierFlags = []) {
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 1, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)
        else { return XCTFail("no event") }
        view.keyDown(with: event)
    }

    func screen(_ view: TerminalSurfaceView) -> String {
        guard let surface = view.surface else { return "" }
        let selection = ghostty_selection_s(
            top_left: ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0),
            bottom_right: ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0),
            rectangle: false)
        var text = ghostty_text_s()
        guard ghostty_surface_read_text(surface, selection, &text) else { return "" }
        defer { ghostty_surface_free_text(surface, &text) }
        return text.text.map { String(decoding: UnsafeRawBufferPointer(start: $0, count: Int(text.text_len)), as: UTF8.self) } ?? ""
    }
}

final class NativePanesTests: NativePanesTestCase {
    func testOneAnimationForTheWholeSwitchAndNoTimersAfterClose() throws {
        try layout()
        let target = try XCTUnwrap(WindowID(rawValue: "@2"))
        panes.show(target)
        try layout()
        scheduler.advance(by: NativePanes.switchLimit)
        let views = descendants(of: panes).compactMap { $0 as? PaneLoading }
        XCTAssertEqual(views.count, 2)
        let first = try XCTUnwrap(views.first)
        let last = try XCTUnwrap(views.last)
        XCTAssertIdentical(first.sequence, last.sequence)
        let still = first.picture(reduced: true).text
        XCTAssertEqual(still.split(separator: "\n").count, 13)
        scheduler.advance(by: .milliseconds(400))
        XCTAssertNotEqual(still.last, last.picture(reduced: true).text.last)
        XCTAssertEqual(still.dropLast(), last.picture(reduced: true).text.dropLast())
        XCTAssertEqual(first.picture(reduced: false).text, last.picture(reduced: false).text)
        let bitmap = try XCTUnwrap(first.bitmapImageRepForCachingDisplay(in: first.bounds))
        first.cacheDisplay(in: first.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let evidence = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        evidence.name = "Loading Pane"
        evidence.lifetime = .keepAlways
        add(evidence)
        first.frame.size = CGSize(width: 210, height: 30)
        XCTAssertFalse(first.picture(reduced: false).text.contains("\n"))
        source.onEvent(.screenLate(left, reason: nil))
        XCTAssertTrue(views.contains { $0.hasNotice })
        panes.close()
        XCTAssertEqual(scheduler.pending, 0)
    }

    func testLoadingStaysCentredWhenThePaneChangesShape() throws {
        try layout(width: 40)
        scheduler.advance(by: NativePanes.switchLimit)
        for width in [40, 20, 45] {
            try layout(width: width)
            let covers = descendants(of: panes).compactMap { $0 as? PaneLoading }
            XCTAssertEqual(covers.count, 2)
            for view in covers {
                XCTAssertEqual(view.frame, view.superview?.bounds)
                for reduced in [true, false] {
                    let rect = view.picture(reduced: reduced).rect
                    XCTAssertEqual(rect.midX, view.bounds.midX, accuracy: 0.01)
                    XCTAssertEqual(rect.midY, view.bounds.midY, accuracy: 0.01)
                }
            }
        }
    }

    func testLoadingStaysInPlaceWhenTheLayoutOfOnePaneComes() throws {
        // The view is not a whole number of cells. A Window with fewer cells is one whose size another Client holds.
        for (index, (height, fewer, zoomed)) in [(507.0, 0, false), (507, 2, false), (507, 2, true), (215, 0, false)].enumerated() {
            panes.frame.size = CGSize(width: 803, height: height)
            panes.show(try XCTUnwrap(WindowID(rawValue: "@\(index + 2)")))
            scheduler.advance(by: NativePanes.switchLimit)
            let before = try loadingPicture()
            let grid = try XCTUnwrap(panes.grid)
            let (columns, rows) = (grid.columns - fewer, grid.rows - fewer)
            let size = "\(columns)x\(rows),0,0"
            let cells = zoomed ? "\(size){20x\(rows),0,0,1,\(columns - 21)x\(rows),21,0,2}" : "\(size),1"
            source.onEvent(.layout(try XCTUnwrap(WindowLayout("0000,\(cells)")), zoomed: zoomed ? left : nil, active: left))
            let after = try loadingPicture()
            XCTAssertEqual(after.text, before.text)
            XCTAssertEqual(after.rect, before.rect)
        }
    }

    func testLoadingIsNotCutOffInAWindowMuchSmallerThanTheTerminal() throws {
        scheduler.advance(by: NativePanes.switchLimit)
        source.onEvent(.layout(try XCTUnwrap(WindowLayout("0000,40x14,0,0,1")), zoomed: nil, active: left))
        let view = try XCTUnwrap(descendants(of: panes).compactMap { $0 as? PaneLoading }.first)
        let picture = view.picture(reduced: true)
        XCTAssertTrue(view.bounds.contains(picture.rect))
        XCTAssertEqual(picture.rect.midX, view.bounds.midX, accuracy: 0.01)
        XCTAssertEqual(picture.rect.midY, view.bounds.midY, accuracy: 0.01)
    }

    /// The one loading picture on the screen, and where it is in the Terminal.
    private func loadingPicture() throws -> (text: String, rect: CGRect) {
        let views = descendants(of: panes).compactMap { $0 as? PaneLoading }.filter { !$0.isHiddenOrHasHiddenAncestor }
        XCTAssertEqual(views.count, 1)
        let view = try XCTUnwrap(views.first)
        let picture = view.picture(reduced: true)
        return (picture.text, view.convert(picture.rect, to: panes))
    }

    func testVisibleLoadingFinishesOnceAcrossLayoutAndDoesNotHoldInput() async throws {
        scheduler.advance(by: NativePanes.switchLimit)
        var finished = false
        panes.onDrawn = { _ in finished = true }
        let whole = try XCTUnwrap(descendants(of: panes).compactMap { $0 as? PaneLoading }.first)
        _ = whole.picture(reduced: false).text
        scheduler.advance(by: .milliseconds(150))
        try layout()
        let covers = descendants(of: panes).compactMap { $0 as? PaneLoading }
        XCTAssertEqual(covers.count, 2)
        source.onEvent(.screen(left, Data("left".utf8)))
        source.onEvent(.screen(right, Data("right".utf8)))
        await eventually("switch still waiting for the animation") { finished }
        scheduler.advance(by: .milliseconds(249))
        XCTAssertTrue(covers.allSatisfy { $0.superview != nil })
        scheduler.advance(by: .milliseconds(1))
        XCTAssertTrue(covers.allSatisfy { $0.superview == nil })
    }

    func testOnlyTheLastPickCanRevealOrSendInput() async throws {
        try layout()
        let old = surfaces
        panes.takeFocus()
        let middle = try XCTUnwrap(WindowID(rawValue: "@2"))
        let last = try XCTUnwrap(WindowID(rawValue: "@3"))
        var revealed = [WindowID?]()
        panes.onReveal = { revealed.append($0) }
        panes.show(middle)
        XCTAssertLessThan(try XCTUnwrap(old.first?.superview?.alphaValue), 1)
        try layout()
        source.onEvent(.screen(left, Data("middle".utf8)))
        panes.show(last)
        try layout(active: right)
        press(try XCTUnwrap(hosting.firstResponder as? NSView), keyCode: 0, characters: "a")
        XCTAssertTrue(source.sent.isEmpty)
        source.onEvent(.screen(right, Data("last".utf8)))
        let staged = descendants(of: panes).compactMap { $0 as? TerminalSurfaceView }.filter { !old.contains($0) }
        await eventually("missing staged picture") { staged.contains { self.screen($0).contains("last") } }
        XCTAssertEqual(surfaces, old)
        XCTAssertEqual(revealed, [])
        scheduler.advance(by: NativePanes.switchLimit)
        XCTAssertEqual(revealed, [last])
        XCTAssertTrue(old.allSatisfy { $0.surface == nil })
        await eventually("no input after reveal") { self.source.sent.count == 1 }
        XCTAssertEqual(source.sent.map(\.pane), [right])
        XCTAssertIdentical(hosting.firstResponder, surfaces[1])
        let waiting = try XCTUnwrap(descendants(of: panes).compactMap { $0 as? PaneLoading }.first)
        _ = waiting.picture(reduced: false).text
        scheduler.advance(by: .milliseconds(400))
        XCTAssertEqual(descendants(of: panes).filter { $0.identifier?.rawValue == "native-pane-loading" }.count, 1)
        var finished = false
        panes.onDrawn = { _ in finished = true }
        source.onEvent(.screen(left, Data("rest".utf8)))
        await eventually("last Pane did not draw") { finished }
        scheduler.advance(by: .milliseconds(1))
        await eventually("loading view stayed") {
            !self.descendants(of: self.panes).contains { $0.identifier?.rawValue == "native-pane-loading" }
        }
        XCTAssertEqual(revealed, [last])
    }

    func testResizeKeepsThePreviousPictureAtItsOriginalSizeUntilTheNextDraw() async throws {
        try layout(width: 20)
        source.onEvent(.screen(left, Data("left".utf8)))
        source.onEvent(.screen(right, Data("right".utf8)))
        await eventually("first picture missing") { !self.panes.isSwitching }
        scheduler.advance(by: .milliseconds(400))
        let original = surfaces[0].frame
        try layout(width: 30)
        let picture = try XCTUnwrap(descendants(of: panes).first { $0.identifier?.rawValue == "native-last-picture" })
        XCTAssertNotNil(picture.layer?.contents)
        XCTAssertEqual(picture.frame, original)
        try layout(width: 15)
        XCTAssertEqual(picture.frame, original)
        source.onEvent(.screen(left, Data("new".utf8)))
        await eventually("old picture stayed") { picture.superview == nil }
    }

    func testSwitchKeepsPreviousPanesUntilTheTargetDraws() async throws {
        try layout()
        let old = surfaces
        source.onEvent(.windowChanged(try XCTUnwrap(WindowID(rawValue: "@7"))))
        let size = try XCTUnwrap(source.sizes.last)
        let next = try XCTUnwrap(WindowLayout("0000,\(size.columns)x\(size.rows),0,0,3"))
        let pane = try XCTUnwrap(PaneID(rawValue: "%3"))
        source.onEvent(.layout(next, zoomed: nil, active: pane))
        XCTAssertEqual(surfaces, old)
        source.onEvent(.screen(pane, Data("target".utf8)))
        await eventually("missing target") { self.surfaces.count == 1 && self.screen(self.surfaces[0]).contains("target") }
    }

    private let scheduler = VirtualScheduler()
    private let source = FakePaneSource()
    private let window = WindowID(rawValue: "@1")!
    private let left = PaneID(rawValue: "%1")!, right = PaneID(rawValue: "%2")!

    override func setUp() async throws {
        try await super.setUp()
        try show(source, window: window, scheduler: scheduler)
    }

    /// Two Panes side by side that fill the size that was asked for, the left one `width` cells wide.
    private func layout(width: Int? = nil, zoomed: PaneID? = nil, active: PaneID? = nil) throws {
        let size = try XCTUnwrap(source.sizes.last)
        let width = width ?? size.columns / 2
        let rest = size.columns - width - 1
        let layout = try XCTUnwrap(WindowLayout(
            "0000,\(size.columns)x\(size.rows),0,0{\(width)x\(size.rows),0,0,1,\(rest)x\(size.rows),\(width + 1),0,2}"))
        source.onEvent(.layout(layout, zoomed: zoomed, active: active ?? left))
    }

    /// A new Surface's terminal takes the size of its Pane some time after the layout, and a screen that came before
    /// would lose its first rows when the terminal shrinks to that size.
    func testAScreenThatComesWithTheLayoutShowsAtTheSizeOfThePane() async throws {
        try layout()
        let rows = try XCTUnwrap(source.sizes.last).rows
        source.onEvent(.screen(left, Data(("\u{1b}cfirst" + String(repeating: "\r\n", count: rows - 1) + "last\u{1b}[H").utf8)))
        // Written after the screen, so the terminal has read the screen when it shows.
        source.onEvent(.output(left, Data("\u{1b}[2;1Hmarked".utf8)))
        await eventually("the screen did not show: \(screen(surfaces[0]))") { self.screen(self.surfaces[0]).contains("marked") }
        XCTAssertTrue(screen(surfaces[0]).hasPrefix("first"), screen(surfaces[0]))
        XCTAssertTrue(screen(surfaces[0]).contains("last"), screen(surfaces[0]))
    }

    func testItAsksForTheCellsThatFitAndDrawsEachPaneAtItsPlace() throws {
        let size = try XCTUnwrap(source.sizes.last)
        let grid = try XCTUnwrap(panes.grid)
        XCTAssertEqual([size.columns, size.rows], [grid.columns, grid.rows])

        try layout(width: 20)

        XCTAssertEqual(surfaces.count, 2)
        for (surface, columns) in zip(surfaces, [20, size.columns - 21]) {
            XCTAssertEqual(surface.grid?.columns, columns)
            XCTAssertEqual(surface.grid?.rows, size.rows)
        }
        let start = surfaces[1].convert(NSPoint.zero, to: panes).x + (surfaces[1].grid?.origin.x ?? 0)
        XCTAssertEqual(start, grid.origin.x + 21 * grid.cell.width, accuracy: 0.6)
    }

    func testAPaneThatStaysKeepsItsSurfaceAndItsScreen() async throws {
        try layout(width: 20)
        let before = surfaces
        source.onEvent(.screen(left, Data("kept".utf8)))
        await eventually("no screen: \(screen(before[0]))") { self.screen(before[0]).contains("kept") }

        try layout(width: 30)
        XCTAssertEqual(surfaces, before)
        XCTAssertEqual(surfaces[0].grid?.columns, 30)
        XCTAssertTrue(screen(surfaces[0]).contains("kept"))

        try layout(zoomed: right, active: right)
        XCTAssertEqual(surfaces, [before[1]])
        try layout(width: 30)
        XCTAssertEqual(surfaces, before)
        XCTAssertTrue(screen(surfaces[0]).contains("kept"))
    }

    func testFocusFollowsTheActivePane() throws {
        try layout()
        panes.takeFocus()
        XCTAssertIdentical(hosting.firstResponder, surfaces[0])

        let before = surfaces
        try layout(zoomed: right, active: right)
        XCTAssertEqual(surfaces, [before[1]])
        XCTAssertIdentical(hosting.firstResponder, before[1])
        try layout(active: right)
        XCTAssertEqual(surfaces, before)
        XCTAssertIdentical(hosting.firstResponder, surfaces[1])
        try layout(active: left)
        XCTAssertIdentical(hosting.firstResponder, surfaces[0])
    }

    func testEveryVisiblePaneButTheActiveOneFades() throws {
        try layout()
        XCTAssertEqual(fades, [0, 0])
        panes.inactiveOpacity = { AppearanceOpacity(light: 0.7, dark: 0.7) }
        XCTAssertEqual(fades, [0, 0.3])
        try layout(active: right)
        XCTAssertEqual(fades, [0.3, 0])
        try layout(zoomed: right, active: right)
        XCTAssertEqual(fades, [0])
        try layout(active: left)
        XCTAssertEqual(fades, [0, 0.3])

        let size = try XCTUnwrap(source.sizes.last)
        let only = try XCTUnwrap(WindowLayout("0000,\(size.columns)x\(size.rows),0,0,2"))
        source.onEvent(.layout(only, zoomed: nil, active: right))
        XCTAssertEqual(fades, [0])
    }

    func testTheFadeTakesTheValueOfTheAppearanceThatDrawsThePane() throws {
        panes.inactiveOpacity = { AppearanceOpacity(light: 0.8, dark: 0.6) }
        try layout()
        hosting.appearance = NSAppearance(named: .aqua)
        XCTAssertEqual(fades, [0, 0.2])
        hosting.appearance = NSAppearance(named: .darkAqua)
        XCTAssertEqual(fades, [0, 0.4])
    }

    func testAClickOnAFadedPaneReachesItAndMovesTheFadeBeforeTheSourceAnswers() throws {
        panes.inactiveOpacity = { AppearanceOpacity(light: 0.7, dark: 0.7) }
        try layout()
        scheduler.advance(by: NativePanes.switchLimit)
        // Without their loading views, which lie over a Pane until it draws.
        descendants(of: panes).filter { $0 is PaneLoading }.forEach { $0.removeFromSuperview() }
        let target = surfaces[1]
        let middle = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
        let content = try XCTUnwrap(hosting.contentView)
        let hit = try XCTUnwrap(content.hitTest(content.convert(middle, from: nil)))
        XCTAssertIdentical(hit, target)
        hit.mouseDown(with: try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: middle, modifierFlags: [], timestamp: 1, windowNumber: hosting.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        XCTAssertEqual(source.asked, ["select %2"])
        XCTAssertEqual(fades, [0.3, 0])
    }

    func testATypedKeyGoesByNameAndAPasteAsText() async throws {
        try layout()

        press(surfaces[0], keyCode: 0, characters: "a")
        press(surfaces[0], keyCode: 126, characters: "\u{F700}", modifiers: [.function, .numericPad])
        press(surfaces[0], keyCode: 8, characters: "\u{3}", modifiers: [.control])
        XCTAssertEqual(source.sent.map(\.input), [
            .keys([try XCTUnwrap(TmuxKey(character: "a"))]),
            .keys([try XCTUnwrap(TmuxKey(special: .up))]),
            .keys([try XCTUnwrap(TmuxKey(character: "c", modifiers: .control))]),
        ])
        XCTAssertEqual(Set(source.sent.map(\.pane)), [left])

        source.onEvent(.screen(left, Data("\u{1b}[?2004hbracketed".utf8)))
        await eventually("no screen") { self.screen(self.surfaces[0]).contains("bracketed") }
        "two\nlines".withCString { ghostty_surface_text(surfaces[0].surface, $0, UInt(strlen($0))) }
        await eventually("no paste") { self.source.sent.count == 4 }
        XCTAssertEqual(source.sent.last?.input, .paste("\u{1b}[200~two\nlines\u{1b}[201~"))
    }

    func testASurfacesAnswersToAProgramDoNotGoOut() async throws {
        try layout()

        // The queries, and text that shows that the Surface read them.
        source.onEvent(.output(left, Data("\u{1b}[6n\u{1b}[cread".utf8)))
        await eventually("no output") { self.screen(self.surfaces[0]).contains("read") }
        "after".withCString { ghostty_surface_text(surfaces[0].surface, $0, UInt(strlen($0))) }
        await eventually("no paste") { !self.source.sent.isEmpty }

        XCTAssertEqual(source.sent.map(\.input), [.paste("after")])
    }

    func testDroppedInputHasANoticeAndNoSendOrDropShortcut() throws {
        try layout()
        source.onEvent(.dropped(DroppedInput(pane: left, what: .keys(8))))
        XCTAssertEqual(descendants(of: panes).filter { $0.identifier?.rawValue == "native-dropped" }.count, 1)
        panes.takeFocus()
        _ = panes.performKeyEquivalent(with: command(36))
        _ = panes.performKeyEquivalent(with: command(51))
        XCTAssertEqual(source.asked, [])
        XCTAssertTrue(source.sent.isEmpty)
        scheduler.advance(by: .seconds(6))
        XCTAssertEqual(notices, [])
    }

    func testAReadingNoticeDoesNotCoverTheDroppedInputNotice() throws {
        try layout()
        source.onEvent(.screenLate(left, reason: nil))
        source.onEvent(.dropped(DroppedInput(pane: left, what: .paste)))
        let frames = panes.subviews.filter { notices.contains($0.identifier?.rawValue ?? "") }.map(\.frame)
        XCTAssertEqual(frames.count, 2)
        XCTAssertFalse(try XCTUnwrap(frames.first).intersects(XCTUnwrap(frames.last)))

        source.onEvent(.dropped(DroppedInput(pane: right, what: .keys(8))))
        panes.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(panes.bitmapImageRepForCachingDisplay(in: panes.bounds))
        panes.cacheDisplay(in: panes.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let evidence = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        evidence.name = "Dropped input"
        evidence.lifetime = .keepAlways
        add(evidence)
    }

    func testWakeAsksOnlyOpenNativePanes() throws {
        try layout()
        let center = NSWorkspace.shared.notificationCenter
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertEqual(source.asked.filter { $0 == "wake" }.count, 1)
        panes.close()
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertEqual(source.asked.filter { $0 == "wake" }.count, 1)
    }

    func testAPaneWithoutItsScreenSaysSoUntilTheScreenComesAndTheLinksNoticeComesFirst() throws {
        try layout()
        XCTAssertEqual(notices, [])

        source.onEvent(.screenLate(left, reason: nil))
        source.onEvent(.screenLate(right, reason: "no space"))
        XCTAssertEqual(notices, ["native-screen-late", "native-screen-late"])

        source.onEvent(.silent(true))
        XCTAssertEqual(notices, ["native-link-silent"])
        source.onEvent(.linkLost(reason: "tmux did not answer"))
        XCTAssertEqual(notices, [])
        source.onEvent(.reconnecting(host: "Home"))
        XCTAssertEqual(notices, ["native-link-lost"])
        source.onEvent(.refused(host: "Home", cause: DisconnectCause(.authentication, detail: "Permission denied")))
        XCTAssertEqual(notices, ["native-link-refused"])
        // The link is up, and the Panes still have no screen.
        try layout()
        XCTAssertEqual(notices, ["native-screen-late", "native-screen-late"])

        source.onEvent(.screen(left, Data("here".utf8)))
        XCTAssertEqual(notices, ["native-screen-late"])
        source.onEvent(.silent(true))
        source.onEvent(.silent(false))
        source.onEvent(.screen(right, Data("here".utf8)))
        XCTAssertEqual(notices, [])
    }

    /// The identifiers of the notices over the Panes.
    private var notices: [String] {
        panes.subviews.filter { String(describing: type(of: $0)).contains("NativePaneNotice") }.map { $0.identifier?.rawValue ?? "" }
    }

    /// AppKit offers a key equivalent to every view of the window, wherever Focus is.
    func testDroppedInputShortcutsDoNothingWhileFocusIsElsewhere() throws {
        try layout()
        source.onEvent(.dropped(DroppedInput(pane: left, what: .paste)))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        try XCTUnwrap(hosting.contentView).addSubview(field)
        XCTAssertTrue(hosting.makeFirstResponder(field))

        _ = hosting.performKeyEquivalent(with: command(36))
        _ = hosting.performKeyEquivalent(with: command(51))

        XCTAssertEqual(source.asked, [])
    }

    func testAProgramWritesTheClipboardOnlyWhenTheSourceLetsIt() async throws {
        let clipboard = NSPasteboard.withUniqueName()
        GhosttyRuntime.shared.clipboard = clipboard
        defer {
            GhosttyRuntime.shared.clipboard = .general
            clipboard.releaseGlobally()
        }
        clipboard.setString("before", forType: .string)
        try layout()

        source.onEvent(.output(left, Data("\u{1b}]52;c;aGk=\u{7}read".utf8)))
        await eventually("no output") { self.screen(self.surfaces[0]).contains("read") }
        // absence: the write would come through the runtime's next tick.
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(clipboard.string(forType: .string), "before")

        // The user's own copy passes.
        XCTAssertTrue("select_all".withCString { ghostty_surface_binding_action(surfaces[0].surface, $0, UInt(strlen($0))) })
        XCTAssertTrue("copy_to_clipboard".withCString { ghostty_surface_binding_action(surfaces[0].surface, $0, UInt(strlen($0))) })
        await eventually("the user's copy did not reach the clipboard") {
            clipboard.string(forType: .string)?.contains("read") == true
        }

        source.programsMayCopy = true
        source.onEvent(.output(left, Data("\u{1b}]52;c;aGk=\u{7}".utf8)))
        await eventually("the program's write did not pass") { clipboard.string(forType: .string) == "hi" }
    }

    private func command(_ keyCode: UInt16) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 1, windowNumber: 0, context: nil,
                         characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: keyCode)!
    }

    func testABindingThatOpensAScreenSaysSoWhileTheLinkIsDown() throws {
        try layout()
        var said: [String] = []
        panes.explain = { title, value in said.append("\(title): \(value)") }

        source.onEvent(.linkLost(reason: nil))
        source.onEvent(.screenCommand("display-popup", pane: left))

        XCTAssertEqual(said, ["Not opened: The link to tmux is down"])
    }

    func testAMovedClientShowsItsNewWindowAtTheSameSize() throws {
        let size = try XCTUnwrap(source.sizes.last)

        source.onEvent(.windowChanged(try XCTUnwrap(WindowID(rawValue: "@7"))))

        XCTAssertEqual(source.sizes.last?.window?.rawValue, "@7")
        XCTAssertEqual(source.sizes.last?.columns, size.columns)
    }

    func testADragOfADividerResizesThePaneBeforeIt() throws {
        try layout(width: 20)
        try dragDivider()
        XCTAssertEqual(source.asked, ["resize %1 -x 23"])
    }

    /// The size of a Pane in a nested split moves a border of that split.
    func testADragOfADividerAfterANestedSplitResizesAPaneThatMovesIt() throws {
        let size = try XCTUnwrap(source.sizes.last)
        let (columns, rows) = (size.columns, size.rows), rest = columns - 21
        func show(_ last: String) throws {
            source.onEvent(.layout(try XCTUnwrap(WindowLayout(
                "0000,\(columns)x\(rows),0,0{20x\(rows),0,0[20x5,0,0{9x5,0,0,1,10x5,10,0,2},20x\(rows - 6),0,6\(last)],\(rest)x\(rows),21,0,4}")),
                zoomed: nil, active: left))
        }
        // `%1|%2` over `%3`, left of `%4`.
        try show(",3")
        try dragDivider(left: 20)
        XCTAssertEqual(source.asked, ["resize %3 -x 23"])

        // Both rows on the left are split, so only `%4` moves the border.
        try show("{9x\(rows - 6),0,6,3,10x\(rows - 6),10,6,5}")
        try dragDivider(left: 20)
        XCTAssertEqual(source.asked.last, "resize %4 -x \(rest - 3)")
    }

    /// Drags the divider `left` cells from the left three cells to the right.
    private func dragDivider(left: Int = 20) throws {
        let grid = try XCTUnwrap(panes.grid)
        let divider = try XCTUnwrap(descendants(of: panes).first {
            $0.accessibilityIdentifier() == "pane-divider" && abs($0.frame.minX - grid.origin.x - CGFloat(left) * grid.cell.width) < 1
        })
        let cell = try XCTUnwrap(panes.grid?.cell)
        let start = divider.convert(NSPoint(x: divider.bounds.midX, y: divider.bounds.midY), to: nil)
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: start.y), modifierFlags: [], timestamp: 1,
                               windowNumber: hosting.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }

        divider.mouseDown(with: mouse(.leftMouseDown, start.x))
        divider.mouseDragged(with: mouse(.leftMouseDragged, start.x + 3 * cell.width))
    }

    func testTheSourcesEndIsTheTerminalsEnd() {
        var ended = false
        panes.onEnd = { ended = true }

        source.onEvent(.ended(reason: nil))

        XCTAssertTrue(ended)
        XCTAssertTrue(panes.processExited)
        XCTAssertEqual(panes.clientEnd?.exitStatus, 0)
        panes.close()
        XCTAssertNil(panes.ttyName)
        XCTAssertEqual(source.asked, ["close"])
    }
}

final class NativePanesDelegate: GhosttyRuntimeDelegate {
    weak var panes: NativePanes?

    func ghosttyOpenURL(_ url: URL) {}
    func ghosttyNewTab() {}
    func ghosttyNewWindow() {}
    func ghosttyNewSplit(_ direction: ghostty_action_split_direction_e) {}
    func ghosttyGotoSplit(_ direction: ghostty_action_goto_split_e) {}
    func ghosttyToggleSplitZoom() {}
    func ghosttyStartSearch() {}
    func ghosttyEqualizeSplits() {}
    func ghosttyGotoTab(_ tab: Int32) {}
    func ghosttySurfaceClosed(_ view: TerminalSurfaceView) { MainActor.assumeIsolated { panes?.surfaceClosed(view) } }
    func ghosttyThemeChanged(_ theme: TerminalTheme) {}
    func ghosttyReloadConfig() {}
}
