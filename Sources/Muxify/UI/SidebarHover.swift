import AppKit
import SwiftUI

extension View {
    /// AppKit tracks the visible part of each region, even in a background App Window.
    func onSidebarHover(_ change: @escaping (Bool) -> Void) -> some View {
        background { SidebarHover(change: change).accessibilityHidden(true) }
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
