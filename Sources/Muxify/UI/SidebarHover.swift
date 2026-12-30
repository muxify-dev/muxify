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

/// The card or rail cell that the pointer is on, in one list. It stays while the pointer goes to the next one, so the
/// Location does not flash its border between two cards.
@MainActor @Observable final class HoverPointer<ID: Hashable> {
    private enum Region: Equatable {
        case item(ID), line
    }

    /// Longer than the time between the exit of one region and the entry of the next, and too short to see.
    @ObservationIgnored private let grace = Duration.milliseconds(50)
    private(set) var item: ID?
    @ObservationIgnored private var region: Region?
    @ObservationIgnored private var pending: Scheduled?

    func pointer(isInside: Bool, item: ID, scheduler: any Scheduler) {
        if isInside, self.item != item { self.item = item }
        move(isInside: isInside, region: .item(item), scheduler: scheduler)
    }

    /// The Bench line is between two cards and is no card: the last card keeps the pointer there.
    func pointer(isOnLine: Bool, scheduler: any Scheduler) {
        move(isInside: isOnLine, region: .line, scheduler: scheduler)
    }

    func clear() {
        pending?.cancel()
        region = nil
        if item != nil { item = nil }
    }

    /// The exit of one region and the entry of the next come in either order.
    private func move(isInside: Bool, region: Region, scheduler: any Scheduler) {
        if isInside {
            pending?.cancel()
            self.region = region
        } else if self.region == region {
            self.region = nil
            pending?.cancel()
            pending = scheduler.after(grace) { [weak self] in self?.clear() }
        }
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
