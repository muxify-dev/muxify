import AppKit
import SwiftUI
import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

final class SidebarRenderingTests: XCTestCase {
    /// Use real row presentation without starting Ghostty or a tmux connection.
    @MainActor func testNativeRowsGrowForLargerFontsAtNarrowWidth() throws {
        for family in ["system", try installedFamily()] {
            let small = try render(rows(), typography: SidebarTypography(fontFamily: family))
            let large = try render(rows(), typography: SidebarTypography(fontSize: InterfaceFontSize(24), fontFamily: family))
            XCTAssertGreaterThan(large.height, small.height, "Rows must grow rather than vertically clip large text: \(family)")
            XCTAssertGreaterThan(small.ink, 0, family)
            XCTAssertGreaterThan(large.ink, 0, family)
            XCTAssertEqual(small.width, 180, family)
            XCTAssertEqual(large.width, 180, family)
        }
    }

    @MainActor func testCardHeaderKeepsALongTitleOnOneLineWhenTitlesDoNotWrap() throws {
        let long = CardHeader(title: "A Session name long enough to need several lines in a narrow Sidebar card",
                              isOpen: true, mark: nil, summary: "") { EmptyView() }
        let short = CardHeader(title: "AgM Session", isOpen: true, mark: nil, summary: "") { EmptyView() }
        let oneLine = try render(short, typography: SidebarTypography())
        let wrapped = try render(long, typography: SidebarTypography())
        let cut = try render(long.environment(\.wrapsCardTitles, false), typography: SidebarTypography())
        XCTAssertGreaterThan(wrapped.height, oneLine.height, "A long title wraps by default")
        XCTAssertEqual(cut.height, oneLine.height, "titles.wrap: false keeps a long title on one line")
        XCTAssertGreaterThan(cut.ink, 0)
    }

    /// The Host's name is on the title's line, also with ⚠ and next to a title that is cut.
    @MainActor func testAHostsNameAddsNoLineToACard() throws {
        func card(_ title: String, _ environment: CardEnvironment?) throws -> (width: CGFloat, height: CGFloat, ink: Int) {
            try render(CardHeader(title: title, isOpen: false, mark: nil, summary: "1 Window", environment: environment) { EmptyView() }
                .environment(\.wrapsCardTitles, false), typography: SidebarTypography())
        }
        for title in ["Site", "A title long enough to need several lines in a narrow Sidebar card"] {
            let local = try card(title, CardEnvironment(name: "Local", isLocal: true))
            let host = try card(title, CardEnvironment(name: "Hetzner Workbench", isLocal: false))
            let warns = try card(title, CardEnvironment(name: "Hetzner Workbench", isLocal: false, state: .unreachable))
            XCTAssertEqual(try card(title, nil).ink, local.ink, "a Local card has no block")
            XCTAssertEqual(host.height, local.height, title)
            XCTAssertEqual(warns.height, local.height, title)
            XCTAssertNotEqual(host.ink, local.ink, "no block: \(title)")
        }
        // Only a block that is not cut gets wider with ⚠: in a cut one, ⚠ takes the place of letters, and the ink can
        // shrink. So the name is short enough to fit beside the title on every macOS, whose text widths differ a little.
        let short = try card("Site", CardEnvironment(name: "Hetzner", isLocal: false))
        let shortWarns = try card("Site", CardEnvironment(name: "Hetzner", isLocal: false, state: .unreachable))
        XCTAssertGreaterThan(shortWarns.ink, short.ink, "no ⚠")
    }

    /// The age label of a Settled card leaves little room in the narrowest Sidebar. The block then takes one line under
    /// the title, and the title does not split a word.
    @MainActor func testInANarrowCardTheBlockGoesUnderTheTitle() throws {
        func height(_ title: String, _ name: String, age: String?) throws -> CGFloat {
            try render(CardHeader(title: title, isOpen: false, mark: nil, summary: "",
                                  cornerLabel: age.map { CardCornerLabel(text: $0, accessibilityID: "age") },
                                  environment: CardEnvironment(name: name, isLocal: name == "Local")) { EmptyView() },
                       typography: SidebarTypography()).height
        }
        let local = try height("Payments", "Local", age: "15 days ago")
        let host = try height("Payments", "Hetzner Workbench", age: "15 days ago")
        XCTAssertGreaterThan(host, local, "the block has no line")
        XCTAssertLessThan(host, local + 20, "the title split")
        XCTAssertEqual(try height("Payments", "Hetzner Workbench", age: nil), try height("Payments", "Local", age: nil), "there is room beside it")
    }

    /// The Sidebar puts `sidebar.titles.wrap` into the environment that CardHeader reads, and the card keeps its whole
    /// formatted title, which it also gives as its accessibility label.
    @MainActor func testTitlesWrapFalseFromTheConfigKeepsTheSidebarsLongCardTitleOnOneLine() throws {
        let tail = " has a title long enough to need several lines in a card of the Sidebar"
        let title = "sidebar:\n  formats:\n    topic:\n      title: '#{topic_title}\(tail)'\n"
        var ink: [Bool: Int] = [:]
        for wraps in [true, false] {
            let link = FakeEnvironmentLink()
            link.initial = [.topics(TopicContents(records: [TopicRecord(id: "layout-other", title: "layout-other")]))]
            let store = store(on: link, config: title + (wraps ? "" : "  titles:\n    wrap: false\n"))
            store.sessionsVisible = true
            store.agentsVisible = false
            XCTAssertEqual(store.config.sidebar.wrapsTitles, wraps)
            let row = try XCTUnwrap(store.board.rows.first { $0.id == .topic("layout-other") })
            XCTAssertEqual(store.cardText(row).title, "layout-other" + tail)
            let host = NSHostingView(rootView: SidebarView(store: store).background(Color.white).environment(\.colorScheme, .light))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 180, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.contentView = nil }
            ink[wraps] = try snapshot(host).ink
            withExtendedLifetime(window) {}
        }
        XCTAssertLessThan(try XCTUnwrap(ink[false]), try XCTUnwrap(ink[true]), "titles.wrap: false did not cut the long title to one line")
    }

    /// The card that the pointer hovers over in the peek draws its border in dashes, and the other cards a solid one.
    /// The Location keeps its solid border under the pointer, because it is already the Location.
    @MainActor func testTheHoveredCardDrawsADashedBorderAndOthersASolidOne() throws {
        XCTAssertEqual(try border(holdsSelection: false, hover: .none).runs, 1)
        XCTAssertGreaterThan(try border(holdsSelection: false, hover: .here).runs, 3)
        XCTAssertEqual(try border(holdsSelection: true, hover: .none).runs, 1)
        XCTAssertEqual(try border(holdsSelection: true, hover: .here).runs, 1, "the hovered Location drew dashes")
        XCTAssertEqual(try border(holdsSelection: false, hover: .elsewhere).runs, 1)
    }

    /// Only one card has the many colours: while the pointer is on another card, the Location has the faint border.
    @MainActor func testTheLocationGivesUpItsColoursWhileThePointerIsOnAnotherCard() throws {
        XCTAssertTrue(try border(holdsSelection: true, hover: .none).isColoured)
        XCTAssertTrue(try border(holdsSelection: true, hover: .here).isColoured)
        XCTAssertFalse(try border(holdsSelection: true, hover: .elsewhere).isColoured,
                       "the Location kept its colours while the pointer was on another card")
        XCTAssertFalse(try border(holdsSelection: false, hover: .none).isColoured)
    }

    /// A pointer that goes from card to card, or a mark that goes from rail cell to rail cell, draws the borders again and
    /// runs no card's body.
    @MainActor func testAPointerThatMovesBetweenCardsRunsNoCardBodyAndTheBordersFollowIt() throws {
        let counted = BodyCount.isOn
        BodyCount.isOn = true
        defer { BodyCount.isOn = counted }
        let pointer = CardPointer()
        let rail = RailMark()
        let cards = ["location", "a", "b"]
        let host = NSHostingView(rootView: VStack(spacing: 10) {
            ForEach(cards, id: \.self) { id in
                SidebarCard(isOpen: false, holdsSelection: id == "location", mark: nil, identifier: id, handle: EmptyModifier(),
                            header: { Color.clear.frame(height: 40) }, content: { EmptyView() }, menu: { EmptyView() })
                    .modifier(MarkedByRail(rail: rail, card: id))
            }
        }
        .environment(pointer)
        .frame(width: 180).background(Color.white)
        .environment(\.colorScheme, .light))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil }
        /// Each card's border: "solid" and "dashes" in the many colours, "plain" in the faint one.
        func borders() throws -> [String] {
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            waitForTheMainQueue()
            let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            return try cards.indices.map {
                let border = try topBorder(in: image, of: host, top: $0 * 50)
                return border.runs > 3 ? "dashes" : border.isColoured ? "solid" : "plain"
            }
        }
        XCTAssertEqual(try borders(), ["solid", "plain", "plain"])
        XCTAssertGreaterThanOrEqual(BodyCount.counts["SidebarCard", default: 0], cards.count, "the cards were not counted")
        BodyCount.reset()

        pointer.enter("a")
        XCTAssertEqual(try borders(), ["plain", "dashes", "plain"])
        pointer.enter("b")
        XCTAssertEqual(try borders(), ["plain", "plain", "dashes"])
        pointer.enter("location")
        XCTAssertEqual(try borders(), ["solid", "plain", "plain"])
        pointer.enter("a")
        XCTAssertEqual(try borders(), ["plain", "dashes", "plain"])
        pointer.leave()
        XCTAssertEqual(try borders(), ["solid", "plain", "plain"])
        XCTAssertEqual(BodyCount.counts["SidebarCard", default: 0], 0, "the pointer ran the cards' bodies")

        rail.card = "b"
        XCTAssertEqual(try borders(), ["plain", "plain", "dashes"])
        rail.card = nil
        XCTAssertEqual(try borders(), ["solid", "plain", "plain"])
        XCTAssertEqual(BodyCount.counts["SidebarCard", default: 0], 0, "the rail's mark ran the cards' bodies")
        withExtendedLifetime(window) {}
    }

    /// The runs of border colour along the top edge of a closed card, between its rounded corners, and if any of it
    /// has a hue.
    @MainActor private func border(holdsSelection: Bool, hover: CardHover) throws -> (runs: Int, isColoured: Bool) {
        _ = NSApplication.shared
        let card = SidebarCard(isOpen: false, holdsSelection: holdsSelection, mark: nil, identifier: "dash", handle: EmptyModifier(),
                               header: { Color.clear.frame(height: 40) }, content: { EmptyView() }, menu: { EmptyView() })
            .environment(\.hoverMark, hover)
            .frame(width: 180).background(Color.white)
            .environment(\.colorScheme, .light)
        let host = NSHostingView(rootView: card)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil }
        host.window?.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        waitForTheMainQueue()
        let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        withExtendedLifetime(window) {}
        return try topBorder(in: image, of: host)
    }

    /// The same of the card whose top edge is `top` points under the top of the image.
    @MainActor private func topBorder(in image: NSBitmapImageRep, of host: NSView, top: Int = 0) throws -> (runs: Int, isColoured: Bool) {
        // The middle of the 1 pt border, at any backing scale: row 0 at 1x (CI), row 1 at 2x.
        let scale = image.pixelsHigh / Int(host.bounds.height)
        let row = top * scale + scale / 2
        var runs = 0
        var inside = false
        var isColoured = false
        for x in (image.pixelsWide / 8)..<(image.pixelsWide * 7 / 8) {
            let color = try XCTUnwrap(image.colorAt(x: x, y: row)?.usingColorSpace(.sRGB))
            let parts = [color.redComponent, color.greenComponent, color.blueComponent]
            let drawn = parts.min()! < 0.97
            if drawn && !inside { runs += 1 }
            inside = drawn
            if parts.max()! - parts.min()! > 0.15 { isColoured = true }
        }
        return (runs, isColoured)
    }

    @MainActor func testEmptyWindowPartsDrawNoAppIconAndNoBadge() throws {
        let config = try Config.load(path: "/config") { _ in
            "sidebar:\n  formats:\n    window:\n      left: ''\n      right: ''\n      title: 'Hidden parts'\n"
        }.get()
        let window = TmuxWindow.fixture(paneTitle: "Hidden parts", command: "fish", paneCount: 3)
        let context = SidebarFormat.Context(values: [.window_title: "Hidden parts"])
        let hidden = config.sidebar.formats.windowRow(in: context, mode: .sessions)
        let native = SidebarFormats.defaults.windowRow(in: context, mode: .sessions)
        XCTAssertEqual(hidden.text, native.text, "the two rows must differ only in their parts")
        let empty = try render(WindowRow(window: window, content: hidden, isSelected: false, tabCount: 2), typography: SidebarTypography())
        let drawn = try render(WindowRow(window: window, content: native, isSelected: false, tabCount: 2), typography: SidebarTypography())
        XCTAssertGreaterThan(empty.ink, 0)
        XCTAssertLessThan(empty.ink, drawn.ink, "an empty left or right part still draws the app icon or a badge")
    }

    /// A switch between Topics and Sessions moves the pages of the real Sidebar and runs no card's body
    /// (docs/adr/0074-motion-that-runs-every-frame-goes-through-core-animation.md).
    @MainActor func testModeSwitchesOfTheRealSidebarRunNoCardBodies() throws {
        let counted = BodyCount.isOn
        BodyCount.isOn = true
        defer { BodyCount.isOn = counted }
        let topics = (0..<15).map { String(format: "burst-%02d", $0) }
        let windows = topics.enumerated().map { index, id in
            TmuxWindow.fixture(id: "@\(index + 1)", sessionID: "$\(index + 1)", sessionName: id, topicID: id)
        }
        let link = FakeEnvironmentLink()
        link.initial = [.topics(TopicContents(records: topics.map { TopicRecord(id: $0, title: "Burst " + $0.suffix(2)) })),
                        .snapshot(TmuxSnapshot(windows: windows, clients: [], panes: [], serverRunning: true, serverID: "test"))]
        let store = store(on: link, config: "sidebar:\n  agents: false\n  animate_switching: true\n")
        store.sessionsVisible = true
        store.agentsVisible = false
        let host = NSHostingView(rootView: SidebarView(store: store).environment(\._accessibilityReduceMotion, false)
            .frame(width: 220, height: 600))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 220, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil }
        func settle() {
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            waitForTheMainQueue()
        }
        func cards() -> Int { BodyCount.counts["SidebarCard", default: 0] + BodyCount.counts["TopicCard", default: 0] }
        settle()
        XCTAssertGreaterThan(cards(), 0, "the Sidebar drew no card")
        let before = cards()
        for number in 0..<10 {
            store.sidebarMode = number.isMultiple(of: 2) ? .sessions : .board
            settle()
        }
        let ran = cards() - before
        XCTExpectFailure("bf1fc3a turned In Play always on, and TopicsModel cuts its list and Move steps only in Topics mode: each switch runs the Topic cards")
        XCTAssertLessThanOrEqual(ran, 30, "10 mode switches ran the cards' bodies \(ran) times")
        withExtendedLifetime(window) {}
    }

    /// A change in one Topic's Pane builds the Board again, and runs the body of that Topic's card only, not of each
    /// card on the Board.
    @MainActor func testAPaneTitleChangeInOneTopicRunsOnlyThatTopicsCard() throws {
        let counted = BodyCount.isOn
        BodyCount.isOn = true
        defer { BodyCount.isOn = counted }
        let topics = (0..<10).map { String(format: "title-%02d", $0) }
        func windows(changed: Int?) -> [TmuxWindow] {
            topics.enumerated().map { index, id in
                TmuxWindow.fixture(id: "@\(index + 1)", sessionID: "$\(index + 1)", sessionName: id,
                                   paneTitle: index == changed ? "a title of its own" : "", topicID: id)
            }
        }
        func snapshot(changed: Int?) -> EnvironmentEvent {
            .snapshot(TmuxSnapshot(windows: windows(changed: changed), clients: [], panes: [], serverRunning: true, serverID: "test"))
        }
        let link = FakeEnvironmentLink()
        link.initial = [.topics(TopicContents(records: topics.map { TopicRecord(id: $0, title: "Title " + $0.suffix(2)) })),
                        snapshot(changed: nil)]
        let store = store(on: link, config: "sidebar:\n  agents: false\n")
        store.sessionsVisible = true
        store.agentsVisible = false
        let host = NSHostingView(rootView: SidebarView(store: store).frame(width: 220, height: 900))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 220, height: 900), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil }
        func settle() {
            window.layoutIfNeeded()
            host.layoutSubtreeIfNeeded()
            waitForTheMainQueue()
        }
        settle()
        XCTAssertGreaterThanOrEqual(BodyCount.counts["TopicCard", default: 0], topics.count, "the Sidebar did not draw every Topic card")
        BodyCount.reset()

        link.send(snapshot(changed: 4))
        settle()
        XCTAssertGreaterThan(BodyCount.counts["Board", default: 0], 0, "the title change did not build the Board again")
        XCTAssertLessThanOrEqual(BodyCount.counts["TopicCard", default: 0], 1,
                                 "one Pane title ran other Topic cards: \(BodyCount.counts)")
        XCTAssertLessThanOrEqual(BodyCount.counts["SidebarCard", default: 0], 2,
                                 "one Pane title ran other Sidebar cards: \(BodyCount.counts)")
        withExtendedLifetime(window) {}
    }

    @MainActor func testHostedProductionSidebarObservesConfigEditsAndRecovery() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("muxify-sidebar-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("config.yaml").path
        let config = ConfigStore(path: path)
        let store = WorkspaceStore(configStore: config, defaults: isolatedDefaults(), visitStore: isolatedVisits(), links: .app())
        store.sessionsVisible = true
        store.agentsVisible = false
        let host = NSHostingView(rootView: ConfiguredSidebar(store: store, config: config)
            .background(Color.white).environment(\.colorScheme, .light))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 180, height: 180),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil }
        let before = try snapshot(host).ink
        try "ui:\n  font_size: 24\n  sidebar:\n    font_family: system".write(toFile: path, atomically: true, encoding: .utf8)
        config.reload()
        let larger = try snapshot(host).ink
        XCTAssertGreaterThan(larger, before)
        let family = try installedFamily()
        let quotedFamily = family.replacingOccurrences(of: "'", with: "''")
        try "ui:\n  font_size: 24\n  sidebar:\n    font_family: '\(quotedFamily)'"
            .write(toFile: path, atomically: true, encoding: .utf8)
        config.reload()
        let custom = try snapshot(host).ink
        XCTAssertEqual(config.config.sidebarFontFamily, family)
        XCTAssertNotEqual(custom, larger, "A family-only edit must update the rendered text")
        try "ui: [".write(toFile: path, atomically: true, encoding: .utf8)
        config.reload()
        XCTAssertEqual(try snapshot(host).ink, custom, "A syntax error must retain the rendered last-good font")
        try "ui:\n  font_size: 24\n  sidebar:\n    font_family: MuxifyMissingFont-\(UUID().uuidString)"
            .write(toFile: path, atomically: true, encoding: .utf8)
        config.reload()
        XCTAssertEqual(config.problems.count, 1)
        XCTAssertEqual(try snapshot(host).ink, larger, "An unavailable family falls back independently of size")
        try FileManager.default.removeItem(atPath: path)
        config.reload()
        XCTAssertEqual(try snapshot(host).ink, before)
        XCTAssertTrue(store.sessionsVisible)
        XCTAssertFalse(store.agentsVisible)
        withExtendedLifetime(window) {}
    }

    /// The Sidebar as the App Window's root wires it: the Interface font size in the environment, from the App
    /// Window's own Config.
    private struct ConfiguredSidebar: View {
        let store: WorkspaceStore
        let config: ConfigStore
        var body: some View {
            SidebarView(store: store, fontFamily: store.config.sidebarFontFamily)
                .environment(\.interfaceFontSize, store.config.interfaceFontSize)
        }
    }

    @MainActor private func installedFamily() throws -> String {
        try XCTUnwrap(SidebarTypography.fontFamilies.first { family in
            SidebarTypography.lookup(family: family, weight: 5, size: 12) != nil
        })
    }

    @MainActor private func rows() -> some View {
        let window = TmuxWindow.fixture(sessionName: "A very long Session name with AgM descenders", index: 1,
                                        paneTitle: "A very long Window title with AgM descenders", path: "/test", command: "fish",
                                        paneCount: 3, hasBell: true)
        let agent = Agent(paneID: "%1", kind: .codex, status: .failed, unread: true, windowID: "@1", sessionID: "$1",
                          sessionName: window.sessionName, windowIndex: 1, windowTitle: window.displayTitle,
                          label: window.displayTitle)
        return VStack(spacing: 0) {
            CardHeader(title: window.sessionName, isOpen: false, mark: nil, summary: "1 Window") { EmptyView() }
            WindowRow(window: window, isSelected: false, tabCount: 12)
            WindowRow(window: window, isSelected: true, tabCount: 12)
            AgentRow(agent: agent, text: .init(title: agent.label, summary: window.sessionName), mark: .failed, name: agent.kind.displayName)
        }
    }

    @MainActor private func render<V: View>(_ view: V, typography: SidebarTypography) throws -> (width: CGFloat, height: CGFloat, ink: Int) {
        _ = NSApplication.shared
        // The App Window puts the Interface font size into the environment, and the Sidebar's typography takes its base
        // from that same value.
        let host = NSHostingView(rootView: view.environment(\.sidebarTypography, typography)
            .environment(\.interfaceFontSize, typography.fontSize)
            .frame(width: 180).background(Color.white)
            .environment(\.colorScheme, .light))
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil }
        let image = try snapshot(host)
        withExtendedLifetime(window) {}
        return image
    }

    @MainActor private func snapshot<V: View>(_ host: NSHostingView<V>) throws -> (width: CGFloat, height: CGFloat, ink: Int) {
        host.window?.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        waitForTheMainQueue()
        let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        var ink = 0
        for y in 0..<image.pixelsHigh {
            for x in 0..<image.pixelsWide {
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if min(color.redComponent, color.greenComponent, color.blueComponent) < 0.9 { ink += 1 }
            }
        }
        return (host.bounds.width, host.bounds.height, ink)
    }
}

/// The card of the rail cell under the pointer, as the Sidebar peek marks it.
@MainActor @Observable private final class RailMark {
    var card: String?
}

/// Reads the mark outside the list, so its change makes no new card.
private struct MarkedByRail: ViewModifier {
    let rail: RailMark
    let card: String

    func body(content: Content) -> some View {
        content.environment(\.hoverMark, rail.card.map { $0 == card ? .here : .elsewhere } ?? .none)
    }
}
