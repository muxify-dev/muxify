import Foundation
import PaneCore

/// Replies for a Pane removed and then added again must belong to the new read.
public struct ScreenRead: Hashable, Sendable {
    public typealias Reply = (ok: Bool, lines: [Data])
    public static let historyLines = 2000
    public static let grace = Duration.seconds(1)
    public let pane: PaneID
    let serial: Int

    public static func pause(after failures: Int) -> TimeInterval { min(pow(2, Double(min(failures, 5))), 30) }

    /// Send on one line so tmux cannot send Pane output between the captures.
    public var commands: [String] {
        let target = "-t \(pane.rawValue)"
        // `off` and `on` make tmux send from the screen that it has now, and not from where it stopped for this client,
        // which tmux 3.8a leaves behind when the client leaves the Pane's Session. They do not end a pause.
        let fromNow = ["off", "on", "continue"].map { "-A '\(pane.rawValue):\($0)'" }.joined(separator: " ")
        return ["refresh-client \(fromNow)",
                "display-message -p \(target) '\(PaneScreen.stateFormat)'",
                "capture-pane -p -e -J \(target) -S -\(Self.historyLines) -E -1",
                "capture-pane -p -e -J \(target)",
                // The normal screen under an alternate one.
                "capture-pane -p -e -J \(target) -a -q",
                // The start of an escape sequence that the Pane has not finished.
                "capture-pane -p -P -C \(target)"]
    }
}

/// The bytes that make an empty terminal show what a Pane shows, in the modes that the Pane's program set.
public struct PaneScreen {
    /// `name=value` pairs. A format that this tmux does not have gives an empty value.
    public static let stateFormat = ["history_size", "alternate_on", "alternate_saved_x", "alternate_saved_y", "cursor_x",
                              "cursor_y", "cursor_flag", "pane_height", "scroll_region_upper", "scroll_region_lower",
                              "origin_flag", "insert_flag", "wrap_flag", "keypad_cursor_flag", "keypad_flag",
                              "mouse_standard_flag", "mouse_button_flag", "mouse_all_flag", "mouse_utf8_flag",
                              "mouse_sgr_flag", "bracket_paste_flag"].map { "\($0)=#{\($0)}" }.joined(separator: " ")

    public let bytes: Data

    public init(state: String, history: [Data], visible: [Data], saved: [Data], pending: [Data]) {
        var values: [String: Int] = [:]
        for pair in state.split(separator: " ") {
            let parts = pair.split(separator: "=")
            if parts.count == 2 { values[String(parts[0])] = Int(parts[1]) }
        }
        func value(_ name: String) -> Int { values[name] ?? 0 }
        var bytes = Data()
        func write(_ text: String) { bytes.append(contentsOf: text.utf8) }
        /// The lines of one capture, which starts and ends with no attribute set.
        func write(lines: [Data]) {
            var background: String?
            for (index, line) in lines.enumerated() {
                // A new line that scrolls the terminal takes the background that is set, so none is set for it.
                if index > 0 { write(background.map { "\u{1b}[49m\r\n\u{1b}[\($0)m" } ?? "\r\n") }
                bytes.append(line)
                background = Self.background(after: line, from: background)
            }
            write("\u{1b}[0m")
        }

        // A full reset, and no lines above the screen. The terminal draws nothing until the whole screen is there.
        write("\u{1b}c\u{1b}[3J\u{1b}[?2026h")
        let alternate = value("alternate_on") == 1
        // With no history, tmux answers `-E -1` with the first line of the screen.
        if value("history_size") > 0 {
            write(lines: history)
            write("\r\n")
        }
        write(lines: alternate ? saved : visible)
        if alternate {
            // Where the cursor goes when the program leaves the alternate screen.
            write("\u{1b}[\(min(value("alternate_saved_y"), 9998) + 1);\(min(value("alternate_saved_x"), 9998) + 1)H")
            write("\u{1b}[?1049h\u{1b}[H")
            write(lines: visible)
        }
        let top = value("scroll_region_upper"), bottom = value("scroll_region_lower")
        if top > 0 || (bottom > 0 && bottom < value("pane_height") - 1) { write("\u{1b}[\(top + 1);\(bottom + 1)r") }
        for (name, mode) in [("insert_flag", "\u{1b}[4h"), ("keypad_cursor_flag", "\u{1b}[?1h"), ("keypad_flag", "\u{1b}="),
                             ("mouse_standard_flag", "\u{1b}[?1000h"), ("mouse_button_flag", "\u{1b}[?1002h"),
                             ("mouse_all_flag", "\u{1b}[?1003h"), ("mouse_utf8_flag", "\u{1b}[?1005h"),
                             ("mouse_sgr_flag", "\u{1b}[?1006h"), ("bracket_paste_flag", "\u{1b}[?2004h"),
                             ("origin_flag", "\u{1b}[?6h")] where value(name) == 1 {
            write(mode)
        }
        if values["wrap_flag"] == 0 { write("\u{1b}[?7l") }
        let row = value("cursor_y") - (value("origin_flag") == 1 ? top : 0)
        write("\u{1b}[\(row + 1);\(value("cursor_x") + 1)H")
        if values["cursor_flag"] == 0 { write("\u{1b}[?25l") }
        write("\u{1b}[?2026l")
        for (index, line) in pending.enumerated() {
            if index > 0 { write("\n") }
            bytes.append(ControlModeParser.unescaped(line))
        }
        self.bytes = bytes
    }

    /// The background that is set after `line`, as the parameters of its escape sequence, when `before` was set
    /// before it.
    private static func background(after line: Data, from before: String?) -> String? {
        var background = before
        for sequence in String(decoding: line, as: UTF8.self).components(separatedBy: "\u{1b}[").dropFirst() {
            let body = sequence.prefix { $0.isNumber || $0 == ";" || $0 == ":" }
            guard sequence.dropFirst(body.count).first == "m" else { continue }
            var codes = body.split(separator: ";", omittingEmptySubsequences: false).map(String.init)[...]
            while let code = codes.popFirst() {
                switch Int(code.isEmpty ? "0" : code) ?? -1 {
                case 0, 49: background = nil
                case 40...47, 100...107: background = code
                case 38, 48:
                    // `5;n` or `2;r;g;b` follows.
                    let count = codes.first == "5" ? 2 : codes.first == "2" ? 4 : 0
                    if code == "48" { background = ([code] + codes.prefix(count)).joined(separator: ";") }
                    codes = codes.dropFirst(count)
                default: break
                }
            }
        }
        return background
    }
}
