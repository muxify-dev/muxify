import Foundation

/// A key by the name that `send-keys -K` takes and that `list-keys` shows: `C-b`, `%`, `M-Left`, `S-F5`.
public struct TmuxKey: Hashable, Sendable {
    public struct Modifiers: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let shift = Modifiers(rawValue: 1 << 0)
        public static let control = Modifiers(rawValue: 1 << 1)
        public static let option = Modifiers(rawValue: 1 << 2)
        public static let command = Modifiers(rawValue: 1 << 3)
    }

    /// The keys that type no character of their own.
    public enum Special: Hashable, Sendable {
        case enter, tab, backspace, escape
        case up, down, left, right
        case home, end, pageUp, pageDown, insert, delete
        /// F1 to F12.
        case function(Int)
    }

    public let name: String

    /// The key that typed `character`, which already has what Shift did to it: Shift+5 is `%`. Nil for what tmux has
    /// no name for: Command, a control character, the private characters that macOS gives its special keys, and more
    /// than one character, which is text.
    public init?(character: String, modifiers: Modifiers = []) {
        guard !modifiers.contains(.command), character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first,
              scalar.properties.generalCategory != .control, scalar.properties.generalCategory != .privateUse
        else { return nil }
        // A terminal without extended keys sends one byte for Control with a letter, with Shift or without it.
        let typed = modifiers.contains(.control) ? character.lowercased() : character
        name = Self.prefix(modifiers.subtracting(.shift)) + (typed == " " ? "Space" : typed)
    }

    public init?(special: Special, modifiers: Modifiers = []) {
        guard !modifiers.contains(.command) else { return nil }
        var modifiers = modifiers
        let base: String
        switch special {
        case .enter: base = "Enter"
        case .tab:
            base = modifiers.contains(.shift) ? "BTab" : "Tab"
            modifiers.remove(.shift)
        case .backspace: base = "BSpace"
        case .escape: base = "Escape"
        case .up: base = "Up"
        case .down: base = "Down"
        case .left: base = "Left"
        case .right: base = "Right"
        case .home: base = "Home"
        case .end: base = "End"
        case .pageUp: base = "PPage"
        case .pageDown: base = "NPage"
        case .insert: base = "IC"
        case .delete: base = "DC"
        case .function(let number):
            guard (1...12).contains(number) else { return nil }
            base = "F\(number)"
        }
        name = Self.prefix(modifiers) + base
    }

    /// In the order that `list-keys` writes them.
    private static func prefix(_ modifiers: Modifiers) -> String {
        (modifiers.contains(.control) ? "C-" : "") + (modifiers.contains(.option) ? "M-" : "")
            + (modifiers.contains(.shift) ? "S-" : "")
    }

    /// A character or a plain arrow: what a program reads as input, and not as a command.
    var isPlain: Bool {
        name.unicodeScalars.count == 1 || ["Space", "Up", "Down", "Left", "Right"].contains(name)
    }
}
