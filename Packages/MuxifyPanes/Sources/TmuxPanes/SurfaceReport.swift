import Foundation

/// What a Pane's Surface writes to its program, as input for that Pane. The Surface also answers the program's
/// questions, but tmux answers those already, so an answer is no input.
public struct SurfaceReport {
    /// Longer runs with control characters are a paste, which must not be typed key by key through the bindings.
    private static let typedLimit = 8

    private static let pasteEnd = Array("\u{1b}[201~".utf8)

    /// A bracketed paste whose end has not come: a Surface writes its start, its text and its end one by one.
    private var paste: [UInt8] = []

    public init() {}

    public mutating func inputs(_ data: Data) -> [PaneInput] {
        var inputs: [PaneInput] = []
        var typed: [UInt8] = []
        var rest = (paste + Array(data))[...]
        paste = []
        func flush() {
            guard !typed.isEmpty else { return }
            inputs.append(Self.input(typed))
            typed = []
        }
        while let first = rest.first {
            guard first == 0x1b, rest.count > 1 else {
                typed.append(rest.removeFirst())
                continue
            }
            let (kind, length) = Self.sequence(rest)
            let bytes = rest.prefix(length)
            rest = rest.dropFirst(length)
            switch kind {
            case .answer:
                continue
            case .mouse:
                flush()
                if case .mouse(let earlier) = inputs.last {
                    inputs[inputs.count - 1] = .mouse(earlier + Data(bytes))
                } else {
                    inputs.append(.mouse(Data(bytes)))
                }
            case .paste:
                flush()
                if bytes.suffix(Self.pasteEnd.count).elementsEqual(Self.pasteEnd) {
                    inputs.append(.paste(String(decoding: bytes, as: UTF8.self)))
                } else {
                    paste = Array(bytes)
                }
            case .typed:
                typed += bytes
            }
        }
        flush()
        return inputs
    }

    private enum Kind { case answer, mouse, paste, typed }

    /// The escape sequence that `bytes` starts with.
    private static func sequence(_ bytes: ArraySlice<UInt8>) -> (Kind, length: Int) {
        let all = Array(bytes)
        switch all[1] {
        case UInt8(ascii: "]"), UInt8(ascii: "P"), UInt8(ascii: "_"):
            // A string answer, up to BEL or ESC \.
            for index in 2..<all.count {
                if all[index] == 0x07 { return (.answer, index + 1) }
                if all[index] == 0x1b, index + 1 < all.count, all[index + 1] == UInt8(ascii: "\\") { return (.answer, index + 2) }
            }
            // Option with the character itself, such as M-].
            return (.typed, 2)
        case UInt8(ascii: "O"):
            return (.typed, min(3, all.count))
        case UInt8(ascii: "["):
            var end = 2
            while end < all.count, !(0x40...0x7e).contains(all[end]) { end += 1 }
            guard end < all.count else { return (.typed, 2) }
            let parameters = String(decoding: all[2..<end], as: UTF8.self)
            let length = end + 1
            switch Character(UnicodeScalar(all[end])) {
            case "M" where parameters.isEmpty:
                // X10: three characters follow, which are more than one byte each in UTF-8 mode.
                var last = length
                for _ in 0..<3 where last < all.count {
                    last += 1
                    while last < all.count, all[last] & 0xc0 == 0x80 { last += 1 }
                }
                return (.mouse, last)
            case "M", "m": return (.mouse, length)
            case "I", "O" where parameters.isEmpty: return (.answer, length)
            case "R", "n", "c", "t", "y": return (.answer, length)
            case "u" where parameters.hasPrefix("?"): return (.answer, length)
            case "~" where parameters == "200":
                let end = pasteEnd
                var index = length
                while index + end.count <= all.count, Array(all[index..<index + end.count]) != end { index += 1 }
                return (.paste, index + end.count <= all.count ? index + end.count : all.count)
            default: return (.typed, length)
            }
        default:
            return (.typed, 2)
        }
    }

    /// A run of what a key binding of Ghostty, a paste or the wheel wrote: the keys that tmux knows, else text.
    private static func input(_ bytes: [UInt8]) -> PaneInput {
        let text = String(decoding: bytes, as: UTF8.self)
        guard bytes.contains(where: { $0 < 0x20 || $0 == 0x7f }), let keys = keys(Array(text.unicodeScalars)),
              keys.count <= typedLimit else { return .paste(text) }
        return .keys(keys)
    }

    private static func keys(_ scalars: [Unicode.Scalar]) -> [TmuxKey]? {
        var keys: [TmuxKey] = []
        var rest = scalars[...]
        while let scalar = rest.popFirst() {
            var modifiers: TmuxKey.Modifiers = []
            var scalar = scalar
            if scalar == "\u{1b}", let next = rest.first {
                rest.removeFirst()
                if next == "[" || next == "O", !rest.isEmpty {
                    var parameters = ""
                    while let byte = rest.first, !(0x40...0x7e).contains(byte.value) { parameters.unicodeScalars.append(rest.removeFirst()) }
                    guard let final = rest.popFirst(), let key = special(Character(final), parameters) else { return nil }
                    keys.append(key)
                    continue
                }
                (scalar, modifiers) = (next, .option)
            }
            let key: TmuxKey? = switch scalar.value {
            case 0x0d: TmuxKey(special: .enter, modifiers: modifiers)
            case 0x09: TmuxKey(special: .tab, modifiers: modifiers)
            case 0x1b: TmuxKey(special: .escape, modifiers: modifiers)
            case 0x7f: TmuxKey(special: .backspace, modifiers: modifiers)
            case 0: TmuxKey(character: " ", modifiers: modifiers.union(.control))
            case 1...26: TmuxKey(character: String(UnicodeScalar(UInt8(scalar.value) + 0x60)), modifiers: modifiers.union(.control))
            case 28...31: TmuxKey(character: String(UnicodeScalar(UInt8(scalar.value) + 0x40)), modifiers: modifiers.union(.control))
            default: TmuxKey(character: String(scalar), modifiers: modifiers)
            }
            guard let key else { return nil }
            keys.append(key)
        }
        return keys
    }

    private static func special(_ final: Character, _ parameters: String) -> TmuxKey? {
        let numbers = parameters.split(separator: ";").map { Int($0) ?? 0 }
        // `1;m` or `code;m`: m - 1 holds Shift 1, Option 2 and Control 4.
        let bits = numbers.count > 1 ? numbers[1] - 1 : 0
        var modifiers: TmuxKey.Modifiers = []
        if bits & 1 != 0 { modifiers.insert(.shift) }
        if bits & 2 != 0 { modifiers.insert(.option) }
        if bits & 4 != 0 { modifiers.insert(.control) }
        let special: TmuxKey.Special? = switch final {
        case "A": .up
        case "B": .down
        case "C": .right
        case "D": .left
        case "H": .home
        case "F": .end
        case "P": .function(1)
        case "Q": .function(2)
        case "S": .function(4)
        case "~":
            switch numbers.first {
            case 1, 7: .home
            case 2: .insert
            case 3: .delete
            case 4, 8: .end
            case 5: .pageUp
            case 6: .pageDown
            case 15: .function(5)
            case 17: .function(6)
            case 18: .function(7)
            case 19: .function(8)
            case 20: .function(9)
            case 21: .function(10)
            case 23: .function(11)
            case 24: .function(12)
            default: nil
            }
        default: nil
        }
        return special.flatMap { TmuxKey(special: $0, modifiers: modifiers) }
    }
}
