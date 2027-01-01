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
    /// The area to centre the picture in, in this view's coordinates; nil for the view itself. A picture that this view
    /// would cut off there goes to the centre of the view.
    var area: CGRect? {
        didSet { if area != oldValue { needsDisplay = true } }
    }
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

    /// The text of this moment, and where it goes.
    func picture(reduced: Bool) -> (text: String, rect: CGRect) {
        if let area {
            let text = text(reduced: reduced, in: area), rect = rect(of: text, in: area)
            if bounds.contains(rect) { return (text, rect) }
        }
        let text = text(reduced: reduced, in: bounds)
        return (text, rect(of: text, in: bounds))
    }

    private func text(reduced: Bool, in area: CGRect) -> String {
        let cell = ("M" as NSString).size(withAttributes: [.font: font])
        let columns = max(0, Int(area.width / cell.width))
        let rows = max(0, Int(area.height / ceil(cell.height)))
        if hasNotice, columns < LoadingAnimation.columns || rows < LoadingAnimation.rows { return "" }
        let time = sequence.elapsed
        return reduced ? LoadingAnimation.still(at: time, columns: columns, rows: rows)
            : sequence.animation.presentationFrame(at: time, columns: columns, rows: rows)
    }

    private func rect(of text: String, in area: CGRect) -> CGRect {
        let cell = ("M" as NSString).size(withAttributes: [.font: font])
        let logo = text.contains("\n")
        let width = CGFloat(logo ? LoadingAnimation.columns : text.count) * cell.width
        let height = CGFloat(logo ? LoadingAnimation.rows : 1) * ceil(cell.height)
        return CGRect(x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = GhosttyRuntime.shared.theme
        (theme?.background ?? .textBackgroundColor).setFill()
        bounds.fill()
        let picture = picture(reduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: theme?.foreground ?? NSColor.labelColor]
        (picture.text as NSString).draw(at: picture.rect.origin, withAttributes: attributes)
    }
}
