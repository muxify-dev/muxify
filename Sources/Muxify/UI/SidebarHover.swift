import AppKit
import SwiftUI

extension View {
    /// AppKit tracks the visible part of each region, even in a background App Window.
    /// `gap` is the space between this view and the next in its list: the region takes half of it on each side, so the
    /// regions of the list meet and the pointer is always on one of them.
    func onSidebarHover(gap: CGFloat = 0, _ change: @escaping (Bool) -> Void) -> some View {
        background { SidebarHover(change: change).padding(.vertical, -gap / 2).accessibilityHidden(true) }
    }
}

/// The card or rail cell that the pointer is on. It changes when the pointer goes to another one or leaves the list, never
/// at the exit of one, so there is no moment on none between two cards, in which the Location would show its border.
@MainActor @Observable final class HoverPointer<ID: Hashable> {
    private(set) var item: ID?
    /// The list of `item`.
    @ObservationIgnored private var list: String?
    /// Keeps the last item after the pointer leaves its list, until `clear()`.
    @ObservationIgnored private let keepsLast: Bool
    @ObservationIgnored var onEnter: (() -> Void)?

    init(keepsLast: Bool = false) { self.keepsLast = keepsLast }

    func enter(_ item: ID, in list: String = "") {
        onEnter?()
        self.list = list
        if self.item != item { self.item = item }
    }

    /// The exit of one list and the entry of a card in another come in either order.
    func leave(_ list: String = "") {
        if !keepsLast, self.list == list { clear() }
    }

    func clear() {
        if item != nil { item = nil }
    }
}

private struct SidebarHover: NSViewRepresentable {
    let change: (Bool) -> Void

    func makeNSView(context: Context) -> SidebarHoverView { SidebarHoverView(frame: .zero) }

    func updateNSView(_ view: SidebarHoverView, context: Context) {
        view.change = change
    }

    static func dismantleNSView(_ view: SidebarHoverView, coordinator: ()) {
        view.change = nil
    }
}

final class SidebarHoverView: NSView {
    var change: ((Bool) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        // An unclipped view can have a visible rectangle wider than the row.
        clipsToBounds = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func mouseEntered(with event: NSEvent) {
        var ancestor = superview
        while let view = ancestor {
            if let page = view as? SidebarPageHost, !page.takesInput { return }
            ancestor = view.superview
        }
        change?(true)
    }

    override func mouseExited(with event: NSEvent) { change?(false) }
}
