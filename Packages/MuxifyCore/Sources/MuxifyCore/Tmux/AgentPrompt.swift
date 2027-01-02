import Foundation

/// What the prompt of an Agent holds, read from the screen of its Pane. A program that types into the prompt needs it:
/// its Enter also submits what the user typed there and did not send. No Agent tells this in another way.
///
/// Only `empty` is a promise. A reader looks for the exact shape of the Agent's empty prompt, and every other screen is
/// `text` or `unreadable`, so a new layout of an Agent stops a message and never submits a draft.
public enum AgentPrompt: Equatable, Sendable {
    case empty
    /// The text that shows, without white space. It is empty for a draft of only spaces or line breaks, and a part of
    /// the draft when the prompt scrolls.
    case text(String)
    case unreadable

    /// The tmux commands that print the screen with its cursor. One command line, so nothing draws in between.
    /// They read the program's own screen, also when the Pane is in copy mode.
    public static func arguments(for pane: PaneID) -> [String] {
        ["display-message", "-p", "-t", pane.rawValue, "#{cursor_x} #{cursor_y}", ";", "capture-pane", "-p", "-e", "-t", pane.rawValue]
    }

    /// Reads what `arguments(for:)` printed.
    public init(_ output: String, of kind: AgentKind) {
        guard let screen = Screen(output) else { self = .unreadable; return }
        switch kind {
        case .claude: self = Self.ruled(screen, mark: "❯", isHint: { $0.isDim || $0.isGrey })
        case .codex: self = Self.ruled(screen, mark: "›", isHint: \.isDim)
        case .pi: self = Self.ruled(screen, mark: nil, isHint: { _ in false })
        case .opencode: self = Self.barred(screen)
        case .named: self = .unreadable
        }
    }

    /// Whether the screen proves that the prompt holds more than `message`, which was just pasted into an empty prompt.
    /// False when it cannot tell: an Agent shows a long paste as a marker, or only its end.
    public func holdsMore(than message: String) -> Bool {
        guard case .text(let shown) = self else { return false }
        let message = Self.squeezed(message)
        if let end = shown.range(of: String(message.suffix(40)), options: [.backwards, .literal]) {
            if end.upperBound != shown.endIndex { return true }
            return shown.hasSuffix(message) && shown != message
        }
        guard let marker = shown.range(of: #"\[[Pp]aste[^\]]*\]"#, options: .regularExpression) else { return false }
        return marker != shown.startIndex..<shown.endIndex
    }

    private static func squeezed(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter {
            !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.controlCharacters.contains($0)
        }))
    }

    private static func squeezed(_ cells: some Sequence<Cell>) -> String { squeezed(String(cells.map(\.character))) }

    // MARK: - Claude Code, Codex and Pi

    /// A prompt between two horizontal rules. Claude Code and Codex start its first row with a mark and a space, which
    /// become `!` in their shell mode. The hint is the text that the Agent shows in an empty prompt: a placeholder or a
    /// suggestion. Claude Code draws the first character of it under the cursor in the style of typed text.
    private static func ruled(_ screen: Screen, mark: Character?, isHint: (Cell) -> Bool) -> AgentPrompt {
        let cursor = screen.cursor
        guard let top = screen.rows[...cursor.row].lastIndex(where: isRule),
              let bottom = screen.rows[cursor.row...].firstIndex(where: isRule),
              top < cursor.row, cursor.row < bottom else { return .unreadable }
        var rows = screen.rows[(top + 1)..<bottom].map { $0[...] }
        if let mark {
            // Without its mark, the first row is a shell command, or the draft starts above the screen.
            guard rows[0].first?.character == mark else { return .text(squeezed(rows.joined().filter { !isHint($0) })) }
            rows[0] = rows[0].dropFirst(2)
        }
        let atStart = cursor == (mark == nil ? 0 : 2, top + 1)
        let shown = rows.joined().filter { !$0.isBlank }
        var typed = shown.filter { !isHint($0) }
        if atStart, typed.count == 1, shown.count > 1, let first = rows[0].first, !first.isBlank, !isHint(first) { typed = [] }

        let rules = screen.rows[top] + screen.rows[bottom]
        // A rule counts the rows of a long draft that it hides, and Codex counts them beside the draft.
        let scrolls = (rules + shown).contains { $0.character == "↑" || $0.character == "↓" }
        // A blank row is a line break that the user typed.
        let isBroken = rows.dropFirst().contains { $0.allSatisfy(\.isBlank) }
        // Pi has no mark, so a plain line could be one that the user typed.
        let isPlain = mark == nil && rules.contains { !$0.isBlank && !$0.isDim && $0.colour == nil }
        return atStart && typed.isEmpty && !scrolls && !isBroken && !isPlain ? .empty : .text(squeezed(typed))
    }

    private static func isRule(_ row: [Cell]) -> Bool {
        row.count > 2 && row[0].character == "─" && row[1].character == "─" && row.last { !$0.isBlank }?.character == "─"
    }

    // MARK: - OpenCode

    /// A prompt beside a vertical bar: a blank row, the text, a blank row, the name of the OpenCode agent, and the end
    /// of the bar. The name is `Shell` in the shell mode.
    private static func barred(_ screen: Screen) -> AgentPrompt {
        let cursor = screen.cursor
        func content(_ row: Int) -> ArraySlice<Cell>? {
            guard screen.rows.indices.contains(row), let bar = screen.rows[row].firstIndex(where: { !$0.isBlank }),
                  screen.rows[row][bar].character == "┃" else { return nil }
            return screen.rows[row][(bar + 1)...]
        }
        guard let line = content(cursor.row) else { return .unreadable }
        var top = cursor.row, name = cursor.row
        while content(top - 1) != nil { top -= 1 }
        while content(name + 1) != nil { name += 1 }
        guard name > cursor.row, screen.rows.indices.contains(name + 1),
              screen.rows[name + 1].first(where: { !$0.isBlank })?.character == "╹" else { return .unreadable }
        let text = squeezed((top..<name).flatMap { content($0) ?? [] })
        let agent = squeezed(content(name) ?? [])
        guard !agent.isEmpty, agent != "Shell", top == cursor.row - 1, name == cursor.row + 2, cursor.column == line.startIndex + 2,
              text.isEmpty || text.hasPrefix("Askanything…\"") else { return .text(text) }
        return .empty
    }
}

/// One character of a screen with the styles that tell a hint from typed text.
private struct Cell {
    var character: Character
    var isDim = false
    /// The parameters of its foreground colour, such as `38;5;240`. Nil is the default colour.
    var colour: String?

    var isBlank: Bool { character.isWhitespace }

    /// A middle grey. Claude Code draws its hint with one, and not dim, in a light theme.
    var isGrey: Bool {
        let codes = (colour ?? "").split(separator: ";").compactMap { Int($0) }
        if codes.count == 3, codes[1] == 5 { return (236...250).contains(codes[2]) }
        if codes.count == 5 { return codes[2] == codes[3] && codes[3] == codes[4] && (60...190).contains(codes[2]) }
        return false
    }
}

private struct Screen {
    var rows: [[Cell]]
    var cursor: (column: Int, row: Int)

    init?(_ output: String) {
        // By scalar: a combining mark after a line break would join it in one Character.
        var lines = output.components(separatedBy: "\n")[...]
        let position = (lines.popFirst() ?? "").split(separator: " ").compactMap { Int($0) }
        guard position.count == 2, lines.indices.contains(lines.startIndex + position[1]) else { return nil }
        cursor = (position[0], position[1])
        // tmux writes a style only where it changes, so a line starts with the style that the last one left.
        var style = Cell(character: " ")
        rows = lines.map { Self.cells(of: $0, style: &style) }
    }

    private static func cells(of line: String, style: inout Cell) -> [Cell] {
        var cells: [Cell] = []
        var rest = Substring(line)
        while let character = rest.popFirst() {
            guard character == "\u{1B}" else {
                style.character = character
                if let first = character.unicodeScalars.first, !CharacterSet.controlCharacters.contains(first) { cells.append(style) }
                continue
            }
            switch rest.popFirst() {
            case "[":
                let parameters = rest.prefix { $0.isNumber || $0 == ";" || $0 == ":" }
                rest = rest.dropFirst(parameters.count)
                if rest.popFirst() == "m" { apply(parameters, to: &style) }
            case "]":
                // A link: it ends with `ESC \`.
                rest = rest.range(of: "\u{1B}\\").map { rest[$0.upperBound...] } ?? ""
            default: break
            }
        }
        return cells
    }

    private static func apply(_ parameters: Substring, to style: inout Cell) {
        var codes = parameters.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) ?? 0 }[...]
        while let code = codes.popFirst() {
            switch code {
            case 0: style = Cell(character: " ")
            case 2: style.isDim = true
            case 22: style.isDim = false
            case 30...37, 90...97: style.colour = "\(code)"
            case 39: style.colour = nil
            case 38, 48:
                let value = codes.prefix(codes.first == 5 ? 2 : 4)
                codes = codes.dropFirst(value.count)
                if code == 38 { style.colour = ([code] + value).map(String.init).joined(separator: ";") }
            default: break
            }
        }
    }
}
