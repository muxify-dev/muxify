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

struct PeekAnchor: Equatable {
    let target: QuickSwitchTarget
    let top: CGFloat

    func offset(cardTop: CGFloat, viewport: CGFloat) -> CGFloat {
        max(0, cardTop - min(max(0, top), max(0, viewport - 34)))
    }
}

/// Only a change of target can move the Board. Keep the extra space below the last card
/// when the pointer leaves its cell, so moving into the peek does not move the list.
struct PeekPosition: Equatable {
    var target: QuickSwitchTarget?
    var offset: CGFloat = 0

    mutating func align(_ target: QuickSwitchTarget, at top: CGFloat) {
        guard target != self.target else { return }
        self.target = target
        offset = max(0, top)
    }
}

private struct PeekAnchorKey: EnvironmentKey {
    static let defaultValue: PeekAnchor? = nil
}

extension EnvironmentValues {
    var peekAnchor: PeekAnchor? {
        get { self[PeekAnchorKey.self] }
        set { self[PeekAnchorKey.self] = newValue }
    }
}

private struct PeekContent: View {
    let store: WorkspaceStore
    let pointer: RailPointer
    let anchor: PeekAnchor?
    let colors: AgentColors
    let pulses: Bool

    var body: some View {
        SidebarView(store: store, fontFamily: store.config.sidebarFontFamily)
            // A hold can take over a hover peek. Start with a fresh scroll position and no hover mark.
            .id(store.sidebarPeek == .held)
            .padding(.top, store.board.showsToggle ? 30 : 0)
            .chrome(theme: store.theme, material: .sidebar)
            .environment(\.peekAnchor, anchor)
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
    let anchor: PeekAnchor?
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
            if let host = panel?.contentView as? NSHostingView<PeekContent> {
                host.rootView = root
                position()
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
            window.addChildWindow(panel, ordered: .above)
            panel.orderFront(nil)
        }

        func close() {
            guard let panel else { return }
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            panel.contentView = nil
            self.panel = nil
        }
    }

    func makeNSView(context: Context) -> Edge { Edge() }

    func updateNSView(_ view: Edge, context: Context) {
        view.width = width
        view.root = peek == .closed ? nil : PeekContent(store: store, pointer: pointer, anchor: anchor,
                                                        colors: colors, pulses: pulses)
        view.refresh()
    }

    static func dismantleNSView(_ view: Edge, coordinator: ()) {
        view.root = nil
        view.close()
    }
}
