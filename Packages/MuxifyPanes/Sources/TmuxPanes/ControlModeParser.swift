import Foundation
import PaneCore

/// What a control client hears from tmux.
public enum ControlMessage: Equatable, Sendable {
    case output(PaneID, Data)
    /// The answer to one command that this client sent, in the order sent.
    case reply(number: Int, ok: Bool, lines: [Data])
    /// `visible` is the layout on the screen: of a Zoomed Window, the Zoomed Pane only.
    case layout(WindowID, visible: String, zoomed: Bool)
    case activePane(WindowID, PaneID)
    case paused(PaneID), continued(PaneID)
    case exit(reason: String?)
    /// Each other line, and the error lines of a block that tmux wrote by itself, such as a refused attach.
    case other(Data)
}

/// Reads a control client's output as bytes. `%output` can cut a character in two, so nothing is decoded as text here.
public struct ControlModeParser {
    /// The bytes of the line that has not ended.
    private var rest: [UInt8] = []
    /// The block that is open. One that answers no command of this client, such as the attach or a hook that ran in
    /// its queue, has flags 0.
    private var block: (edge: BlockEdge, lines: [Data])?

    /// What tmux writes after `%begin`, and again after the `%end` or `%error` of the same block.
    private struct BlockEdge: Equatable {
        let time: String
        let number: Int
        let flags: String?
    }

    public init() {}

    public mutating func feed(_ bytes: Data) -> [ControlMessage] {
        var messages: [ControlMessage] = []
        var search = rest.count
        var start = 0
        rest.append(contentsOf: bytes)
        while let newline = rest[search...].firstIndex(of: UInt8(ascii: "\n")) {
            var line = rest[start..<newline]
            if line.last == UInt8(ascii: "\r") { line = line.dropLast() }
            read(line, into: &messages)
            start = newline + 1
            search = start
        }
        rest.removeFirst(start)
        return messages
    }

    /// Undoes tmux's octal escapes: bytes below a space and backslash come as `\NNN`.
    public static func unescaped(_ bytes: some Collection<UInt8>) -> Data {
        let bytes = Array(bytes)
        guard bytes.contains(UInt8(ascii: "\\")) else { return Data(bytes) }
        var plain: [UInt8] = []
        plain.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "\\"), index + 3 < bytes.count,
               let value = UInt8(String(decoding: bytes[index + 1...index + 3], as: UTF8.self), radix: 8) {
                plain.append(value)
                index += 4
            } else {
                plain.append(bytes[index])
                index += 1
            }
        }
        return Data(plain)
    }

    private mutating func read(_ line: ArraySlice<UInt8>, into messages: inout [ControlMessage]) {
        if let open = block {
            // Only its own `%end` or `%error` closes a block: a captured line can start with `%`, and look like one.
            if line.first == UInt8(ascii: "%"), let end = Self.blockEdge(line), end.name != "%begin", end.edge == open.edge {
                block = nil
                if open.edge.flags != "0" {
                    messages.append(.reply(number: open.edge.number, ok: end.name == "%end", lines: open.lines))
                } else if end.name == "%error" {
                    messages += open.lines.map { .other($0) }
                }
            } else {
                block?.lines.append(Data(line))
            }
            return
        }
        guard !line.isEmpty else { return }
        guard line.first == UInt8(ascii: "%") else { return messages.append(.other(Data(line))) }
        if let begin = Self.blockEdge(line), begin.name == "%begin" {
            block = (begin.edge, [])
        } else if let message = Self.notification(line) {
            messages.append(message)
        } else {
            messages.append(.other(Data(line)))
        }
    }

    /// `%begin`, `%end` or `%error`, then `<time> <number> <flags>`.
    private static func blockEdge(_ line: ArraySlice<UInt8>) -> (name: String, edge: BlockEdge)? {
        guard line.starts(with: "%begin ".utf8) || line.starts(with: "%end ".utf8) || line.starts(with: "%error ".utf8)
        else { return nil }
        let words = String(decoding: line, as: UTF8.self).components(separatedBy: " ")
        guard words.count >= 3, let number = Int(words[2]) else { return nil }
        return (words[0], BlockEdge(time: words[1], number: number, flags: words.count > 3 ? words[3] : nil))
    }

    private static func notification(_ line: ArraySlice<UInt8>) -> ControlMessage? {
        let space = UInt8(ascii: " ")
        let name = String(decoding: line.prefix { $0 != space }, as: UTF8.self)
        let tail = line.dropFirst(name.utf8.count + 1)
        // Output is the hot path, and its bytes are not text.
        if name == "%output" || name == "%extended-output" {
            guard let end = tail.firstIndex(of: space),
                  let pane = PaneID(rawValue: String(decoding: tail[..<end], as: UTF8.self)) else { return nil }
            var value = tail[(end + 1)...]
            if name == "%extended-output" {
                // `<age> … : <value>`
                guard let colon = value.firstIndex(of: UInt8(ascii: ":")), colon + 1 < value.endIndex else { return nil }
                value = value[(colon + 2)...]
            }
            return .output(pane, unescaped(value))
        }
        let words = String(decoding: tail, as: UTF8.self).components(separatedBy: " ")
        switch name {
        case "%layout-change":
            // `<window> <layout> <visible layout> <flags>`
            guard words.count >= 2, let window = WindowID(rawValue: words[0]) else { return nil }
            return .layout(window, visible: words.count > 2 ? words[2] : words[1],
                           zoomed: words.count > 3 && words[3].contains("Z"))
        case "%window-pane-changed":
            guard words.count >= 2, let window = WindowID(rawValue: words[0]), let pane = PaneID(rawValue: words[1])
            else { return nil }
            return .activePane(window, pane)
        case "%pause": return PaneID(rawValue: words[0]).map { .paused($0) }
        case "%continue": return PaneID(rawValue: words[0]).map { .continued($0) }
        case "%exit": return .exit(reason: tail.isEmpty ? nil : String(decoding: tail, as: UTF8.self))
        default: return nil
        }
    }
}
