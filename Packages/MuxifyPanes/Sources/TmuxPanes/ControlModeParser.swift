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

/// A Client that waits for the attach needs even the blocks that answer no command.
public enum ControlRecord: Equatable, Sendable {
    case output(PaneID, Data)
    case reply(number: Int, ok: Bool, mine: Bool, lines: [Data])
    case layout(WindowID, full: String, visible: String, flags: String)
    case activePane(WindowID, PaneID)
    case paused(PaneID), continued(PaneID)
    case exit(reason: String?)
    case other(Data)

    fileprivate func appendMessages(to messages: inout [ControlMessage]) {
        switch self {
        case .output(let pane, let bytes): messages.append(.output(pane, bytes))
        case .reply(let number, let ok, let mine, let lines):
            if mine {
                messages.append(.reply(number: number, ok: ok, lines: lines))
            } else if !ok {
                messages += lines.map { .other($0) }
            }
        case .layout(let window, _, let visible, let flags):
            messages.append(.layout(window, visible: visible, zoomed: flags.contains("Z")))
        case .activePane(let window, let pane): messages.append(.activePane(window, pane))
        case .paused(let pane): messages.append(.paused(pane))
        case .continued(let pane): messages.append(.continued(pane))
        case .exit(let reason): messages.append(.exit(reason: reason))
        case .other(let line): messages.append(.other(line))
        }
    }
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
        consume(bytes) { $0.appendMessages(to: &messages) }
        return messages
    }

    /// Consumes the same stream as feed. Use one method per Client.
    public mutating func feedRecords(_ bytes: Data) -> [ControlRecord] {
        var records: [ControlRecord] = []
        consume(bytes) { records.append($0) }
        return records
    }

    private mutating func consume(_ bytes: Data, emit: (ControlRecord) -> Void) {
        var search = rest.count
        var start = 0
        rest.append(contentsOf: bytes)
        while let newline = rest[search...].firstIndex(of: UInt8(ascii: "\n")) {
            var line = rest[start..<newline]
            if line.last == UInt8(ascii: "\r") { line = line.dropLast() }
            read(line, emit: emit)
            start = newline + 1
            search = start
        }
        rest.removeFirst(start)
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

    private mutating func read(_ line: ArraySlice<UInt8>, emit: (ControlRecord) -> Void) {
        if let open = block {
            // Only its own `%end` or `%error` closes a block: a captured line can start with `%`, and look like one.
            if line.first == UInt8(ascii: "%"), let end = Self.blockEdge(line), end.name != "%begin", end.edge == open.edge {
                block = nil
                emit(.reply(number: open.edge.number, ok: end.name == "%end",
                            mine: open.edge.flags != "0", lines: open.lines))
            } else {
                block?.lines.append(Data(line))
            }
            return
        }
        guard !line.isEmpty else { return }
        guard line.first == UInt8(ascii: "%") else { return emit(.other(Data(line))) }
        if let begin = Self.blockEdge(line), begin.name == "%begin" {
            block = (begin.edge, [])
        } else if let message = Self.notification(line) {
            emit(message)
        } else {
            emit(.other(Data(line)))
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

    private static func notification(_ line: ArraySlice<UInt8>) -> ControlRecord? {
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
            return .layout(window, full: words[1], visible: words.count > 2 ? words[2] : words[1],
                           flags: words.count > 3 ? words[3] : "")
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
