import AppKit
import MuxifyCore

extension FindColors {
    /// The highlights of a match and of the current one. A system color takes its light appearance's value, so they are
    /// the same in every theme.
    var highlights: (match: PaneSearch.Highlight, current: PaneSearch.Highlight) {
        func highlight(_ color: MarkColor.Single) -> PaneSearch.Highlight {
            var resolved = NSColor.black
            NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
                resolved = color.nsColor.usingColorSpace(.sRGB) ?? .black
            }
            func channel(_ value: CGFloat) -> UInt8 { UInt8((min(max(value, 0), 1) * 255).rounded()) }
            return PaneSearch.highlight(red: channel(resolved.redComponent), green: channel(resolved.greenComponent),
                                        blue: channel(resolved.blueComponent))
        }
        return (highlight(match), highlight(current))
    }

    /// The same colors as settings of Ghostty, whose search marks the matches in a native Pane.
    var ghosttySettings: String {
        let (match, current) = highlights
        return """
        search-background = \(match.background)
        search-foreground = \(match.text)
        search-selected-background = \(current.background)
        search-selected-foreground = \(current.text)
        """
    }
}
