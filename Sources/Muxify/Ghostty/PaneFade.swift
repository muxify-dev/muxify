import AppKit
import MuxifyCore

/// The Pane fade: a Pane's own background over it, so that the active Pane stands out. The pointer goes through it to
/// the Pane.
final class PaneFade: NSView {
    private var opacity = AppearanceOpacity.full
    private var background = NSColor.textBackgroundColor

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = .init("pane-fade")
        wantsLayer = true
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    /// `opacity` is how much of the Pane stays visible.
    func show(_ opacity: AppearanceOpacity, over background: NSColor) {
        self.opacity = opacity
        self.background = background
        update()
    }

    private func update() {
        let strength = 1 - opacity.value(in: effectiveAppearance)
        isHidden = strength <= 0
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = background.withAlphaComponent(strength).cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        update()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
