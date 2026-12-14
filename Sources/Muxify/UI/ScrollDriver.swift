import AppKit
import SwiftUI

/// Scrolls the SwiftUI scroll view that `ScrollDriverView` sits in by points: while a lifted card's pointer rests at an
/// edge, each tick, with no gesture event to drive it; by the distance a card moved in a layout, before that layout
/// is drawn; and to a card that a pill or a Jump To reveals. `ScrollViewReader` scrolls to a view only within the
/// content's height of the last layout, and it keeps its target armed after the scroll, so the next scroll from
/// AppKit, such as a wheel's, can glide back to it. It is the same NSClipView move that the TestDriver's Reveal makes.
@MainActor final class ScrollDriver {
    private weak var scrollView: NSScrollView?
    private weak var document: NSView?
    private var pointer: CGFloat?
    private var area: (CGFloat) -> ClosedRange<CGFloat> = { _ in 0...0 }
    private var dwell = EdgeAutoScroll.Dwell()
    private var loop: Task<Void, Never>?

    /// Follows a lifted card's pointer, its y in the viewport, until it is nil. `area` gives, for a scroll offset, the
    /// part of the viewport whose edges scroll. `scheduler` is the clock of the ticks: the view's.
    func autoScroll(pointer: CGFloat?, scheduler: any Scheduler, area: @escaping (CGFloat) -> ClosedRange<CGFloat>) {
        self.pointer = pointer
        self.area = area
        guard pointer != nil else {
            loop?.cancel()
            loop = nil
            dwell = EdgeAutoScroll.Dwell()
            return
        }
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled, let driver = self {
                driver.tick(at: scheduler.now.timeIntervalSinceReferenceDate)
                try? await scheduler.sleep(for: .milliseconds(16))
            }
        }
    }

    /// Moves the content `delta` points up. In the layout that makes the content taller, SwiftUI reports the new
    /// geometry before AppKit gives the scroll view its new height, so a move past the old end waits: the rest is
    /// moved when the content's frame changes, in the same pass of the run loop, before it is drawn. What is left at the
    /// end of that pass is dropped.
    func scroll(by delta: CGFloat) {
        pending = move(by: delta)
        guard pending != 0, waits == nil else { return }
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, 3_000_000) {
            [weak self] _, _ in
            self?.pending = 0
            self?.waits = nil
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        waits = observer
    }

    /// Called when the user starts to scroll: a wheel, a trackpad or a scroll bar, not a move of the driver.
    var onLiveScroll: (() -> Void)?
    private var pending: CGFloat = 0
    private var alignment: CGRect?
    private var waits: CFRunLoopObserver?
    private var resizes: NSObjectProtocol?

    fileprivate func attach(_ scrollView: NSScrollView) {
        guard scrollView !== self.scrollView || scrollView.documentView !== document else { return }
        self.scrollView = scrollView
        document = scrollView.documentView
        if let resizes { NotificationCenter.default.removeObserver(resizes) }
        document?.postsFrameChangedNotifications = true
        resizes = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: document,
                                                         queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.pending != 0 { self.pending = self.move(by: self.pending) }
                self.alignIfReady()
            }
        }
        alignIfReady()
    }

    /// Scrolls only as far as needed to show `card`, a frame in the content (see `PeekScroll`), or cancels a request
    /// with nil. A peek can measure its target before AppKit attaches the document or gives it the card's height, so the
    /// request waits and is consumed once, when the scroll view can reach the offset.
    func reveal(_ card: CGRect?) {
        alignment = card
        alignIfReady()
    }

    private func alignIfReady() {
        guard let card = alignment, let scrollView, let document else { return }
        let clip = scrollView.contentView
        let end = max(0, document.bounds.height - clip.bounds.height)
        guard clip.bounds.height > 0, document.bounds.height + 0.5 >= card.maxY else { return }
        alignment = nil
        let current = document.isFlipped ? clip.bounds.origin.y : end - clip.bounds.origin.y
        guard let offset = PeekScroll.offset(showing: card, viewport: clip.bounds.height, current: current) else { return }
        _ = move(by: offset - current)
    }

    /// Glides the content to `offset` points from its top, within its scroll range, as a click on a pill does.
    func scroll(to offset: CGFloat) {
        guard let scrollView, let document = scrollView.documentView else { return }
        let clip = scrollView.contentView
        let end = max(0, document.bounds.height - clip.bounds.height)
        let y = min(max(0, offset), end)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            clip.animator().setBoundsOrigin(NSPoint(x: clip.bounds.origin.x, y: document.isFlipped ? y : end - y))
        }
        scrollView.reflectScrolledClipView(clip)
    }

    /// Moves the content `delta` points within its scroll range, and returns the part of `delta` it could not move.
    private func move(by delta: CGFloat) -> CGFloat {
        guard let scrollView, let document = scrollView.documentView else { return 0 }
        let clip = scrollView.contentView
        let end = max(0, document.bounds.height - clip.bounds.height)
        let offset = document.isFlipped ? clip.bounds.origin.y : end - clip.bounds.origin.y
        let y = min(max(0, offset + delta), end)
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: document.isFlipped ? y : end - y))
        scrollView.reflectScrolledClipView(clip)
        return offset + delta - y
    }

    private func tick(at time: TimeInterval) {
        guard let scrollView, let document = scrollView.documentView else { return }
        let clip = scrollView.contentView
        let end = max(0, document.bounds.height - clip.bounds.height)
        let offset = document.isFlipped ? clip.bounds.origin.y : end - clip.bounds.origin.y
        let step = EdgeAutoScroll.step(pointer: pointer, in: area(offset), offset: offset, end: end)
        let delta = dwell.pass(step, at: time)
        if delta != 0 { _ = move(by: delta) }
    }
}

/// A view of no size in a scroll view's content that hands its scroll view to `driver`.
struct ScrollDriverView: NSViewRepresentable {
    let driver: ScrollDriver

    final class Anchor: NSView {
        var driver: ScrollDriver?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSScrollView.willStartLiveScrollNotification, object: nil)
            if let scrollView = enclosingScrollView {
                driver?.attach(scrollView)
                center.addObserver(self, selector: #selector(cancelAlignment), name: NSScrollView.willStartLiveScrollNotification,
                                   object: scrollView)
            }
        }

        @objc private func cancelAlignment(_ notification: Notification) {
            driver?.reveal(nil)
            driver?.onLiveScroll?()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Anchor {
        let view = Anchor()
        view.driver = driver
        return view
    }

    func updateNSView(_ view: Anchor, context: Context) {
        view.driver = driver
        if let scrollView = view.enclosingScrollView { driver.attach(scrollView) }
    }
}
