import AppKit
import MuxifyCore

@MainActor
final class PaneLoading: NSView {
    /// Panes can start waiting at different times in one Window. They share the choice and the first frame's time.
    @MainActor
    final class Sequence {
        let animation: LoadingAnimation
        let scheduler: any Scheduler
        private var start: Date?
        private let visible = NSHashTable<PaneLoading>.weakObjects()

        func moved(_ view: PaneLoading) {
            if view.window == nil { visible.remove(view) } else { visible.add(view) }
            if visible.allObjects.isEmpty { start = nil }
        }

        var remaining: Duration {
            guard start != nil else { return .zero }
            return max(.zero, .milliseconds(LoadingAnimation.firstPassMilliseconds) - elapsed)
        }

        init(scheduler: any Scheduler) {
            self.scheduler = scheduler
            var random = SystemRandomNumberGenerator()
            animation = LoadingAnimation.pick(using: &random)
        }

        var elapsed: Duration {
            let now = scheduler.now
            if let start { return .seconds(max(0, now.timeIntervalSince(start))) }
            start = now
            return .zero
        }
    }

    let sequence: Sequence
    var hasNotice = false {
        didSet { if hasNotice != oldValue { needsDisplay = true } }
    }
    private var tick: Scheduled?
    private let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    init(frame: NSRect, sequence: Sequence) {
        self.sequence = sequence
        super.init(frame: frame)
        identifier = .init("native-pane-loading")
        autoresizingMask = [.width, .height]
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Reading the Pane")
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        sequence.moved(self)
        tick?.cancel()
        if window != nil { step() }
    }

    private func step() {
        needsDisplay = true
        let delay: Duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .milliseconds(400) : .milliseconds(50)
        tick = sequence.scheduler.after(delay) { [weak self] in self?.step() }
    }

    func text(reduced: Bool) -> String {
        let cell = ("M" as NSString).size(withAttributes: [.font: font])
        let columns = max(0, Int(bounds.width / cell.width))
        let rows = max(0, Int(bounds.height / ceil(cell.height)))
        if hasNotice, columns < LoadingAnimation.columns || rows < LoadingAnimation.rows { return "" }
        let time = sequence.elapsed
        return reduced ? LoadingAnimation.still(at: time, columns: columns, rows: rows)
            : sequence.animation.presentationFrame(at: time, columns: columns, rows: rows)
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = GhosttyRuntime.shared.theme
        (theme?.background ?? .textBackgroundColor).setFill()
        bounds.fill()
        let frame = text(reduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) as NSString
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: theme?.foreground ?? NSColor.labelColor]
        let size = frame.size(withAttributes: attributes)
        frame.draw(at: CGPoint(x: floor(bounds.midX - size.width / 2), y: floor(bounds.midY - size.height / 2)),
                   withAttributes: attributes)
    }
}
