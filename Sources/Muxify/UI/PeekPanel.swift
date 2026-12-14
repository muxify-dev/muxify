import AppKit
import MuxifyCore
import SwiftUI

@MainActor final class RailPointer {
    private var onRail = false
    private var onPanel = false
    private var pending: Scheduled?

    func overRail(_ inside: Bool, store: WorkspaceStore) {
        guard inside != onRail else { return }
        onRail = inside
        update(store)
    }

    func overPanel(_ inside: Bool, store: WorkspaceStore) {
        onPanel = inside
        update(store)
    }

    func panelClosed() {
        pending?.cancel()
        onPanel = false
    }

    func cancel() {
        panelClosed()
        onRail = false
    }

    private func update(_ store: WorkspaceStore) {
        pending?.cancel()
        if onRail && store.sidebarPeek == .closed {
            pending = store.scheduler.after(.milliseconds(250)) { [weak store] in
                guard let store, !store.palette.isOpen, store.sidebarRailShown, store.sidebarPeek == .closed else { return }
                store.sidebarPeek = .hover
            }
        } else if !onPanel && !onRail && store.sidebarPeek == .hover {
            pending = store.scheduler.after(.milliseconds(300)) { [weak store] in
                if store?.sidebarPeek == .hover { store?.sidebarPeek = .closed }
            }
        }
    }
}

/// Only a change of target can move the list: the list shows each target once, and the user can scroll away.
struct PeekPosition: Equatable {
    var target: QuickSwitchTarget?
    private var hasTarget = false

    /// Records `target`. True when the list must scroll to show it. A peek that `opensAtTop` only records its first
    /// target: it starts at its top, and the next target scrolls it.
    mutating func arrive(at target: QuickSwitchTarget, opensAtTop: Bool) -> Bool {
        guard target != self.target else { return false }
        self.target = target
        defer { hasTarget = true }
        return hasTarget || !opensAtTop
    }
}

/// The offset that shows a card in a list, scrolling only as far as needed.
enum PeekScroll {
    /// `card` is the card's frame in the list's content, `viewport` the height of the view, `current` the scroll offset.
    /// Nil when the card is in view. A card below the view comes to its bottom, a card above it to its top, and a card
    /// taller than the view shows its top.
    static func offset(showing card: CGRect, viewport: CGFloat, current: CGFloat) -> CGFloat? {
        let target: CGFloat
        if card.height > viewport || card.minY < current {
            target = card.minY
        } else if card.maxY > current + viewport {
            target = card.maxY - viewport
        } else {
            return nil
        }
        return target == current ? nil : target
    }
}

private struct PeekTargetKey: EnvironmentKey {
    static let defaultValue: QuickSwitchTarget? = nil
}

extension EnvironmentValues {
    /// The card that the peek shows: the hovered one, or the Location.
    var peekTarget: QuickSwitchTarget? {
        get { self[PeekTargetKey.self] }
        set { self[PeekTargetKey.self] = newValue }
    }
}

private struct PeekContent: View {
    let store: WorkspaceStore
    let pointer: RailPointer
    let target: QuickSwitchTarget?
    let colors: AgentColors
    let pulses: Bool

    var body: some View {
        SidebarView(store: store, fontFamily: store.config.sidebarFontFamily)
            // A hold can take over a hover peek. Start with a fresh scroll position and no hover mark.
            .id(store.sidebarPeek.isHeld)
            .chrome(theme: store.theme, material: .sidebar)
            .environment(\.peekTarget, target)
            .environment(\.scheduler, store.scheduler)
            .environment(\.quickSwitchHints, store.hintPresentation)
            .environment(\.pulses, pulses)
            .environment(\.agentColors, colors)
            .environment(\.chromeTheme, store.theme)
            .environment(\.interfaceFontSize, store.config.interfaceFontSize)
            .onSidebarHover { pointer.overPanel($0, store: store) }
            .onChange(of: store.selectedWindowID) {
                if store.sidebarPeek == .hover { store.sidebarPeek = .closed }
            }
    }
}

struct PeekPanel: NSViewRepresentable {
    let store: WorkspaceStore
    let width: CGFloat
    let pointer: RailPointer
    let target: QuickSwitchTarget?
    let peek: SidebarPeek
    @Environment(\.agentColors) private var colors
    @Environment(\.pulses) private var pulses

    final class Edge: NSView {
        fileprivate var root: PeekContent?
        var width: CGFloat = 0
        private var panel: NSPanel?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            refresh()
        }

        override func layout() {
            super.layout()
            position()
        }

        private func position() {
            guard let window, let panel else { return }
            let rail = window.convertToScreen(convert(bounds, to: nil))
            panel.setFrame(NSRect(x: rail.maxX, y: rail.minY, width: width, height: rail.height), display: true)
        }

        func refresh() {
            guard let window, let root else { return close() }
            root.store.closePeekPanel = { [weak self] in self?.hide() }
            if let panel, let host = panel.contentView as? NSHostingView<PeekContent> {
                host.rootView = root
                position()
                if panel.parent == nil { show(panel, in: window) }
                return
            }
            // Measure the first card at the final width. A zero-width panel wraps every title.
            let size = NSSize(width: width, height: bounds.height)
            let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: true)
            panel.becomesKeyOnlyIfNeeded = true
            panel.hidesOnDeactivate = false
            panel.setAccessibilityIdentifier("sidebar-peek")
            let host = NSHostingView(rootView: root)
            host.sizingOptions = []
            host.frame = NSRect(origin: .zero, size: size)
            panel.contentView = host
            self.panel = panel
            position()
            show(panel, in: window)
        }

        private func show(_ panel: NSPanel, in window: NSWindow) {
            window.addChildWindow(panel, ordered: .above)
            panel.orderFront(nil)
        }

        /// Takes the panel off the screen and keeps its views, which can be in the middle of an update: the store
        /// can close the peek from one of them. The next update of the rail closes the panel.
        private func hide() {
            guard let panel else { return }
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }

        func close() {
            guard let panel else { return }
            hide()
            panel.contentView = nil
            self.panel = nil
        }
    }

    func makeNSView(context: Context) -> Edge { Edge() }

    func updateNSView(_ view: Edge, context: Context) {
        view.width = width
        view.root = peek == .closed ? nil : PeekContent(store: store, pointer: pointer, target: target,
                                                        colors: colors, pulses: pulses)
        view.refresh()
    }

    static func dismantleNSView(_ view: Edge, coordinator: ()) {
        view.root = nil
        view.close()
    }
}
