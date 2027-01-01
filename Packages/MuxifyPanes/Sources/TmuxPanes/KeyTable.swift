import Foundation

/// tmux's key bindings, from `list-keys`: what a key does beyond going to the program.
public struct KeyTable: Equatable, Sendable {
    /// Where tmux looks for the key that comes next.
    public enum Next: Equatable, Sendable {
        /// The start table.
        case start
        /// This table: after the prefix, or `switch-client -T`. The two keys go in one Batch.
        case waits(String)
        /// This table again for `repeat-time`, after a binding with `-r`. The key has its effect at once.
        case repeats(String)
    }

    private struct Binding: Equatable, Sendable {
        /// The command line, as tmux can parse it again.
        let command: String
        let repeats: Bool
        let opensScreen: Bool
        let switchesTo: String?
    }

    private var tables: [String: [String: Binding]] = [:]
    private let prefixes: Set<String>
    /// The table of a key that no other key came before. A tool such as tmux-fingers names its own one while it runs,
    /// and then no binding of the root table runs.
    public let start: String

    /// `prefixes` are the values of the `prefix` and `prefix2` options, and `start` is the Session's `key-table`, which
    /// `list-keys` does not show.
    public init(listKeys: String, prefixes: [String], start: String = "root") {
        self.start = start.isEmpty ? "root" : start
        self.prefixes = Set(prefixes).subtracting(["None"])
        for line in listKeys.split(whereSeparator: \.isNewline).map(String.init) {
            let tokens = Self.tokens(line)
            guard tokens.first?.text == "bind-key" || tokens.first?.text == "bind" else { continue }
            var index = 1
            var table = "prefix"
            var repeats = false
            while index < tokens.count, ["-r", "-n", "-T"].contains(tokens[index].raw) {
                if tokens[index].raw == "-r" { repeats = true }
                if tokens[index].raw == "-n" { table = "root" }
                if tokens[index].raw == "-T", index + 1 < tokens.count {
                    index += 1
                    table = tokens[index].text
                }
                index += 1
            }
            guard index + 1 < tokens.count else { continue }
            let key = tokens[index].text
            let body = tokens[(index + 1)...]
            let commands = Self.commands(body)
            tables[table, default: [:]][key] = Binding(
                command: Self.text(of: body, in: line), repeats: repeats,
                opensScreen: commands.contains { Self.screenCommands.contains($0.name) },
                switchesTo: commands.lazy.compactMap(Self.switchedTable).first)
        }
    }

    /// The command of `key` in `table` when it can draw a screen that only a tmux Client shows, else nil. The whole
    /// command comes back, so its `if-shell` conditions still decide. A script that opens a popup is not seen.
    public func opensTmuxScreen(_ key: TmuxKey, table: String) -> String? {
        guard let binding = binding(key.name, table), binding.opensScreen else { return nil }
        return binding.command
    }

    public func next(after key: TmuxKey, in table: String) -> Next {
        // tmux looks for the prefix before it looks for a binding.
        if table != "prefix", prefixes.contains(key.name) { return .waits("prefix") }
        guard let binding = binding(key.name, table) else { return .start }
        if let other = binding.switchesTo, other != start { return .waits(other) }
        return binding.repeats ? .repeats(table) : .start
    }

    /// Whether tmux reads `key` as a command when no other key came before it.
    public func binds(_ key: TmuxKey) -> Bool {
        prefixes.contains(key.name) || binding(key.name, start) != nil
    }

    /// Whether the start table takes every key, also one that no one types.
    public var bindsAnyKey: Bool { tables[start]?["Any"] != nil }

    private func binding(_ key: String, _ table: String) -> Binding? {
        tables[table]?[key] ?? tables[table]?["Any"]
    }

    // MARK: - tmux's command syntax

    private struct Token {
        /// As written, so that a quoted `;` or `{` is not syntax.
        let raw: Substring
        /// What tmux reads it as.
        let text: String
        /// A `;` between commands. `list-keys` writes it `\;` outside a `{ }` block, where inside one `\;` is an argument.
        var isSeparator = false
    }

    private static let screenCommands: Set<String> = [
        "command-prompt", "confirm-before", "confirm", "display-popup", "popup", "display-menu", "menu",
        "choose-tree", "choose-buffer", "choose-client", "customize-mode", "find-window", "findw", "switch-mode",
        "display-panes", "displayp",
        // tmux shows what these print in a mode of the Pane, but gives it to a control client as text.
        "list-keys", "lsk", "list-commands", "lscm", "list-buffers", "lsb", "list-clients", "lsc", "list-panes", "lsp",
        "list-sessions", "ls", "list-windows", "lsw", "show-options", "show", "show-window-options", "showw",
        "show-environment", "showenv", "show-hooks", "show-messages", "showmsgs", "show-buffer", "showb",
    ]

    private static func tokens(_ line: String) -> [Token] {
        var tokens: [Token] = []
        var depth = 0
        var index = line.startIndex
        while index < line.endIndex {
            if line[index].isWhitespace {
                index = line.index(after: index)
                continue
            }
            let start = index
            var text = ""
            var quote: Character?
            while index < line.endIndex {
                let character = line[index]
                if quote == nil, character.isWhitespace { break }
                index = line.index(after: index)
                if character == quote {
                    quote = nil
                } else if quote == nil, character == "\"" || character == "'" {
                    quote = character
                } else if character == "\\", quote != "'", index < line.endIndex {
                    text.append(escape(line, &index))
                } else {
                    text.append(character)
                }
            }
            let raw = line[start..<index]
            if raw == "{" { depth += 1 }
            if raw == "}" { depth -= 1 }
            tokens.append(Token(raw: raw, text: text, isSeparator: raw == ";" || (raw == "\\;" && depth == 0)))
        }
        return tokens
    }

    /// The character that the escape at `index`, after its backslash, stands for.
    private static func escape(_ line: String, _ index: inout String.Index) -> Character {
        let first = line[index]
        index = line.index(after: index)
        if let high = first.wholeNumberValue, first.isASCII {
            let rest = line[index...].prefix(2)
            guard rest.count == 2, let low = Int(rest, radix: 8), let scalar = UnicodeScalar(high * 64 + low) else { return first }
            index = line.index(index, offsetBy: 2)
            return Character(scalar)
        }
        switch first {
        case "n": return "\n"
        case "r": return "\r"
        case "t": return "\t"
        case "e": return "\u{1b}"
        default: return first
        }
    }

    /// The command line of `body`, where a `\;` between two commands is `;` again, as outside `bind-key`.
    private static func text(of body: ArraySlice<Token>, in line: String) -> String {
        var text = ""
        var from = body.startIndex < body.endIndex ? body[body.startIndex].raw.startIndex : line.endIndex
        for token in body where token.isSeparator && token.raw == "\\;" {
            text += line[from..<token.raw.startIndex] + ";"
            from = token.raw.endIndex
        }
        return text + line[from...]
    }

    private struct Command {
        let name: String
        let arguments: ArraySlice<Token>
    }

    /// Each command that `tokens` can run: of a sequence, of a `{ }` block, of the branches of `if-shell`, and of
    /// `run-shell -C`.
    private static func commands(_ tokens: ArraySlice<Token>) -> [Command] {
        var found: [Command] = []
        var rest = tokens
        while let first = rest.first {
            if first.isSeparator || first.raw == "{" || first.raw == "}" {
                rest = rest.dropFirst()
                continue
            }
            // A command ends at a separator outside its blocks, or where the block around it closes.
            var depth = 0
            var end = rest.startIndex
            while end < rest.endIndex {
                let token = rest[end]
                if depth == 0, token.isSeparator || token.raw == "}" { break }
                if token.raw == "{" { depth += 1 }
                if token.raw == "}" { depth -= 1 }
                end += 1
            }
            let command = Command(name: first.text, arguments: rest[(rest.startIndex + 1)..<end])
            found.append(command)
            found += nested(in: command)
            rest = rest[end...]
        }
        return found
    }

    private static func nested(in command: Command) -> [Command] {
        var arguments = command.arguments
        var flags = ""
        while let flag = arguments.first, flag.raw.hasPrefix("-") {
            arguments = arguments.dropFirst()
            flags += flag.text
            if flag.text.hasSuffix("t") || flag.text.hasSuffix("d") { arguments = arguments.dropFirst() }
        }
        switch command.name {
        case "if-shell", "if":
            arguments = arguments.dropFirst() // the condition
        case "run-shell", "run":
            guard flags.contains("C") else { return [] }
        default:
            return []
        }
        var found: [Command] = []
        while let argument = arguments.first {
            guard argument.raw == "{" else {
                found += commands(tokens(argument.text)[...])
                arguments = arguments.dropFirst()
                continue
            }
            var depth = 0
            var end = arguments.startIndex
            while end < arguments.endIndex {
                if arguments[end].raw == "{" { depth += 1 }
                if arguments[end].raw == "}" { depth -= 1 }
                end += 1
                if depth == 0 { break }
            }
            found += commands(arguments[arguments.startIndex..<end])
            arguments = arguments[end...]
        }
        return found
    }

    private static func switchedTable(_ command: Command) -> String? {
        guard command.name == "switch-client" || command.name == "switchc" else { return nil }
        let words = command.arguments.map(\.text)
        guard let flag = words.firstIndex(of: "-T"), flag + 1 < words.count else { return nil }
        return words[flag + 1]
    }
}
