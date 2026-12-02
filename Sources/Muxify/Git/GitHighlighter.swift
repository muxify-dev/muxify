import AppKit
import SwiftUI
import MuxifyCore

/// The Git View's colors: the Ghostty theme's, or system colors without a
/// theme. Labels and fills come from the system (`.primary`, `.secondary`)
/// in the theme's light or dark appearance.
struct GitColors {
    let background: NSColor
    let foreground: NSColor
    /// Line numbers and comments: the foreground faded toward the background.
    let dim: NSColor
    let red: NSColor
    let green: NSColor
    let yellow: NSColor
    let blue: NSColor
    let magenta: NSColor
    let cyan: NSColor
    let isDark: Bool

    init(_ theme: TerminalTheme?) {
        if let theme {
            background = theme.background
            foreground = theme.foreground
            isDark = theme.isDark
        } else {
            background = .textBackgroundColor
            foreground = .labelColor
            isDark = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
        let ansi = theme?.ansi ?? []
        func color(_ index: Int, _ fallback: NSColor) -> NSColor { ansi.indices.contains(index) ? ansi[index] : fallback }
        red = color(1, .systemRed)
        green = color(2, .systemGreen)
        yellow = color(3, .systemYellow)
        blue = color(4, .systemBlue)
        magenta = color(5, .systemPurple)
        cyan = color(6, .systemTeal)
        dim = foreground.blended(withFraction: 0.45, of: background) ?? .secondaryLabelColor
    }

    /// The toolbar and source list: the background shaded toward the
    /// foreground, like the Sidebar.
    var chrome: NSColor { background.blended(withFraction: 0.06, of: foreground) ?? background }
    /// Code in diffs, a little stronger than a light theme's foreground.
    var code: NSColor { isDark ? foreground : foreground.blended(withFraction: 0.15, of: .black) ?? foreground }
    var separator: NSColor { foreground.withAlphaComponent(isDark ? 0.12 : 0.22) }
    var softSeparator: NSColor { foreground.withAlphaComponent(isDark ? 0.065 : 0.13) }

    var addedText: NSColor { strong(green) }
    var removedText: NSColor { isDark ? red.blended(withFraction: 0.3, of: .white) ?? red : red.blended(withFraction: 0.12, of: .black) ?? red }
    var addedLine: NSColor { green.withAlphaComponent(isDark ? 0.15 : 0.14) }
    var addedGutter: NSColor { green.withAlphaComponent(isDark ? 0.26 : 0.25) }
    var removedLine: NSColor { red.withAlphaComponent(isDark ? 0.2 : 0.1) }
    var removedGutter: NSColor { red.withAlphaComponent(isDark ? 0.34 : 0.2) }
    /// A changed word, over its line's band: stronger, but light enough
    /// that syntax colors stay readable on it.
    var addedWord: NSColor { green.withAlphaComponent(isDark ? 0.3 : 0.26) }
    var removedWord: NSColor { red.withAlphaComponent(isDark ? 0.34 : 0.2) }

    /// A tag's text: `color` darkened on a light theme, lightened on a dark one.
    func strong(_ color: NSColor) -> NSColor {
        color.blended(withFraction: isDark ? 0.25 : 0.28, of: isDark ? .white : .black) ?? color
    }

    /// A tag's background.
    func tint(_ color: NSColor) -> NSColor { color.withAlphaComponent(isDark ? 0.18 : 0.15) }

    /// Initials get one color per author.
    func author(_ name: String) -> NSColor {
        let palette = [blue, magenta, cyan, green, yellow, red]
        let hash = name.unicodeScalars.reduce(UInt(5381)) { ($0 &* 33) &+ UInt($1.value) }
        return palette[Int(hash % UInt(palette.count))]
    }
}

/// Basic syntax highlighting of the code in a patch, in the theme's colors.
/// Sendable because its colors are never mutated, so big patches can be
/// highlighted off the main thread.
struct GitHighlighter: @unchecked Sendable {
    let colors: GitColors
    let fontSize: CGFloat

    /// Highlights and word-diffs the whole patch.
    func highlight(_ patch: inout GitPatch) {
        var styler = GitPatchStyler(patch, self)
        styler.styleNext(.max)
        patch = styler.patch
    }

    /// Highlights and word-diffs the lines of a hunk in `range` that are not yet, and its context. `state` is the
    /// comment or string open where `range` starts, and where it ends after. Returns how many lines and contexts it
    /// styled.
    @discardableResult
    func highlight(_ hunk: inout GitHunk, lines range: Range<Int>, _ language: SyntaxLanguage?, state: inout SyntaxState) -> Int {
        var count = 0
        if hunk.styledContext == nil {
            var context = SyntaxState()
            hunk.styledContext = styled(hunk.context, language, &context)
            count += 1
        }
        if range.contains(where: { hunk.lines[$0].styled == nil }) { GitWordDiff.mark(&hunk.lines, in: range) }
        for index in range {
            if hunk.lines[index].styled == nil {
                var text = styled(hunk.lines[index].shown, language, &state)
                mark(&text, hunk.lines[index])
                hunk.lines[index].styled = text
                count += 1
            } else if let language {
                _ = language.tokens(in: Array(hunk.lines[index].shown.utf16), state: &state)
            }
        }
        return count
    }

    func styled(_ text: String, _ language: SyntaxLanguage?, _ state: inout SyntaxState) -> AttributedString {
        var result = AttributedString(text)
        guard let language else { return result }
        for (range, token) in language.tokens(in: Array(text.utf16), state: &state) {
            guard let characters = Range(range, in: text), let styledRange = Range(characters, in: result) else { continue }
            switch token {
            case .keyword: result[styledRange].foregroundColor = Color(nsColor: colors.magenta)
            case .type: result[styledRange].foregroundColor = Color(nsColor: colors.yellow)
            case .string: result[styledRange].foregroundColor = Color(nsColor: colors.green)
            case .number: result[styledRange].foregroundColor = Color(nsColor: colors.cyan)
            case .attribute, .key: result[styledRange].foregroundColor = Color(nsColor: colors.blue)
            case .comment:
                result[styledRange].foregroundColor = Color(nsColor: colors.dim)
                result[styledRange].font = .system(size: fontSize, design: .monospaced).italic()
            }
        }
        return result
    }

    /// The line's changed words on their own background, so they stay
    /// marked when the line wraps.
    func mark(_ text: inout AttributedString, _ line: GitDiffLine) {
        guard !line.marks.isEmpty else { return }
        let color = Color(nsColor: line.kind == .added ? colors.addedWord : colors.removedWord)
        let characters = text.characters
        for columns in line.marks {
            guard let lower = characters.index(characters.startIndex, offsetBy: columns.lowerBound, limitedBy: characters.endIndex),
                  let upper = characters.index(lower, offsetBy: columns.count, limitedBy: characters.endIndex) else { continue }
            text[lower..<upper].backgroundColor = color
        }
    }
}

/// A patch highlighted and word-diffed a part at a time, so a big diff shows once its first screen is: `style(_:)` does
/// the rows of a screen, and `styleNext(_:)` the rest in order from the top. Only a line's colors arrive; its text, and
/// so its numbers, width and wrapping, stay as parsed.
struct GitPatchStyler {
    /// How many lines the rest is styled by between two updates of the diff shown.
    static let batch = 1_000

    private(set) var patch: GitPatch
    let highlighter: GitHighlighter
    /// The lines and hunk contexts not yet styled.
    private var remaining: Int
    /// Where `styleNext` has reached, by index, and the comment or string open there: they carry over lines within a
    /// hunk only.
    private var next = (file: 0, hunk: 0, line: 0)
    private var state = SyntaxState()

    init(_ patch: GitPatch, _ highlighter: GitHighlighter) {
        self.patch = patch
        self.highlighter = highlighter
        remaining = patch.files.reduce(0) { $0 + $1.hunks.reduce(0) { $0 + $1.lines.count + 1 } }
    }

    var isDone: Bool { remaining == 0 }

    /// Styles the lines of `rows`, and the contexts of their hunks.
    mutating func style(_ rows: some Sequence<GitView.DiffRow>) {
        // The lines shown of each hunk, by file id and hunk index. A hunk's header row is above its first line.
        var shown: [[Int]: Range<Int>] = [:]
        for row in rows {
            guard let file = row.file, let hunk = row.hunk else { continue }
            let lines = (row.lines.min() ?? 0)..<(row.lines.max().map { $0 + 1 } ?? 0)
            shown[[file, hunk]] = shown[[file, hunk]].map { min($0.lowerBound, lines.lowerBound)..<max($0.upperBound, lines.upperBound) } ?? lines
        }
        for (key, lines) in shown {
            guard let file = patch.files.firstIndex(where: { $0.id == key[0] }), patch.files[file].hunks.indices.contains(key[1]) else { continue }
            let language = SyntaxLanguage.forPath(patch.files[file].path)
            // The comment or string open at the first line shown, from the hunk's start.
            var state = SyntaxState()
            if let language {
                for line in patch.files[file].hunks[key[1]].lines[..<lines.lowerBound] {
                    _ = language.tokens(in: Array(line.shown.utf16), state: &state)
                }
            }
            remaining -= highlighter.highlight(&patch.files[file].hunks[key[1]], lines: lines, language, state: &state)
        }
    }

    /// Styles up to `count` more lines in order from the top, past those already styled.
    mutating func styleNext(_ count: Int) {
        var styled = 0
        while styled < count, !isDone, next.file < patch.files.count {
            let (file, hunk, line) = next
            guard hunk < patch.files[file].hunks.count else {
                next = (file + 1, 0, 0)
                continue
            }
            if line == 0 { state = SyntaxState() }
            let lines = patch.files[file].hunks[hunk].lines.count
            let end = line + min(lines - line, count - styled)
            let language = SyntaxLanguage.forPath(patch.files[file].path)
            let done = highlighter.highlight(&patch.files[file].hunks[hunk], lines: line..<end, language, state: &state)
            styled += done
            remaining -= done
            next = end == lines ? (file, hunk + 1, 0) : (file, hunk, end)
        }
    }
}
