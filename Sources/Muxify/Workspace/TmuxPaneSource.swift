import Foundation
import MuxifyCore

/// The `PaneSource` of a tmux server, on this Mac or over SSH: one control client that gets the Panes' output and
/// sizes the Window it shows.
@MainActor
final class TmuxPaneSource: PaneSource {
    /// The lines above the screen that a `.screen` has.
    static let historyLines = 2000
    /// Output that waits this long for the app pauses its Pane. The Pane then starts again from a new screen.
    static let pauseAfterSeconds = 1

    private(set) var limits: PaneSourceLimits = []
    var onEvent: (PaneSourceEvent) -> Void = { _ in }

    /// The tmux command line for some arguments, on this Mac or over SSH.
    private let invocation: ([String]) throws -> CommandInvocation
    private var client: ControlClient?
    /// Closed, or ended: nothing goes out any more.
    private var finished = false

    /// A line of commands whose replies are still to come. The line after it prints `marker`, so its end is known
    /// even where an error stops the line early.
    private struct Request {
        let marker: Data
        var replies: [(ok: Bool, lines: [Data])] = []
        let done: ([(ok: Bool, lines: [Data])]) -> Void
    }
    private var requests: [Request] = []
    private var requestCount = 0
    /// Makes `marker` a line that no Pane can show, as a request can read what a Pane shows.
    private let requestToken = UUID().uuidString

    private var window: WindowID?
    /// Counts the Windows shown, so a reply about an earlier one is dropped.
    private var shows = 0
    /// The last `.layout` of `window`.
    private var shown: (layout: WindowLayout, zoomed: PaneID?, active: PaneID)?
    private var active: PaneID?
    /// The Panes on the screen: false while a Pane's screen is read, when its output is already in that screen.
    private var panes: [PaneID: Bool] = [:]
    /// What tmux said outside the protocol before it showed a Window: why it refused.
    private var refusal: String?

    init(invocation: @escaping ([String]) throws -> CommandInvocation) {
        self.invocation = invocation
    }

    func show(_ window: WindowID, columns: Int, rows: Int) {
        if client == nil, !finished { start(window) }
        guard !finished else { return }
        if window != self.window {
            self.window = window
            shows += 1
            shown = nil
            active = nil
            panes = [:]
        }
        let show = shows
        let target = window.rawValue
        // `select-window` also makes this client the latest on the Window, whose size the Window then takes.
        request(["refresh-client -C \(max(1, columns))x\(max(1, rows))", "switch-client -t \(target)",
                 "select-window -t \(target)",
                 "display-message -p -t \(target) '#{version} #{window_zoomed_flag} #{pane_id} #{window_visible_layout}'"]) { [weak self] replies in
            guard let self, show == shows, replies.count == 4, let line = replies[3].lines.first else { return }
            let words = String(decoding: line, as: UTF8.self).split(separator: " ", maxSplits: 3).map(String.init)
            guard words.count == 4, let pane = PaneID(rawValue: words[2]), let layout = WindowLayout(words[3]) else { return }
            limits = PaneSourceLimits(version: words[0])
            active = pane
            apply(layout, zoomed: words[1] == "1")
        }
    }

    func close() {
        finished = true
        client?.stop()
        client = nil
        requests = []
    }

    private func start(_ window: WindowID) {
        do {
            // `-E`: the Session gets none of the app's environment (`update-environment`).
            let invocation = try invocation(["-C", "attach-session", "-E", "-f", "pause-after=\(Self.pauseAfterSeconds)",
                                             "-t", window.rawValue])
            var environment = ProcessInfo.processInfo.environment
            // tmux uses the socket in $TMUX before the one in $TMUX_TMPDIR.
            environment["TMUX"] = nil
            environment["TMUX_PANE"] = nil
            var parser = ControlModeParser()
            client = try ControlClient(binary: invocation.executable, arguments: invocation.arguments, environment: environment,
                                       onBytes: { [weak self] bytes in
                let messages = parser.feed(bytes)
                guard !messages.isEmpty else { return }
                // `sync`: the reading waits for the app, so a flood stays in tmux, which pauses the Pane.
                DispatchQueue.main.sync { MainActor.assumeIsolated { self?.handle(messages) } }
            }, onEnd: { [weak self] in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.end(nil) } }
            }, onExit: {})
        } catch {
            end(error.localizedDescription)
        }
    }

    private func end(_ reason: String?) {
        guard !finished else { return }
        close()
        onEvent(.ended(reason: reason ?? refusal))
    }

    private func emit(_ event: PaneSourceEvent) {
        if !finished { onEvent(event) }
    }

    private func request(_ commands: [String], then done: @escaping ([(ok: Bool, lines: [Data])]) -> Void) {
        requestCount += 1
        let marker = "muxify-pane-source-\(requestToken)-\(requestCount)"
        requests.append(Request(marker: Data(marker.utf8), done: done))
        client?.send(commands.joined(separator: " ; ") + "\ndisplay-message -p \(marker)")
    }

    private func handle(_ messages: [ControlMessage]) {
        for message in messages where !finished {
            switch message {
            case .output(let pane, let data):
                if panes[pane] == true { emit(.output(pane, data)) }
            case .reply(_, let ok, let lines):
                guard let request = requests.first else { continue }
                if ok, lines == [request.marker] {
                    requests.removeFirst()
                    request.done(request.replies)
                } else {
                    requests[0].replies.append((ok, lines))
                }
            case .layout(let changed, let visible, let zoomed):
                // Before the first `.layout`, the reply to `show` is still to come, and it has this change.
                if changed == window, shown != nil, let layout = WindowLayout(visible) { apply(layout, zoomed: zoomed) }
            case .activePane(let changed, let pane):
                guard changed == window else { continue }
                // A split names its new Pane before the layout that has it.
                active = pane
                if let shown, shown.layout.panes.contains(where: { $0.id == pane }) { apply(shown.layout, zoomed: shown.zoomed != nil) }
            case .paused(let pane):
                if panes[pane] != nil { readScreen(of: pane) }
            case .exit(let reason):
                end(reason)
            case .other(let line):
                if shown == nil, line.first != UInt8(ascii: "%") { refusal = String(decoding: line, as: UTF8.self) }
            case .continued:
                break
            }
        }
    }

    private func apply(_ layout: WindowLayout, zoomed: Bool) {
        let ids = layout.panes.map(\.id)
        let zoomedPane = zoomed ? ids.first : nil
        guard let pane = zoomedPane ?? active.flatMap({ ids.contains($0) ? $0 : nil }) ?? ids.first,
              shown.map({ $0 != (layout, zoomedPane, pane) }) ?? true else { return }
        shown = (layout, zoomedPane, pane)
        panes = panes.filter { ids.contains($0.key) }
        let show = shows
        emit(.layout(layout, zoomed: zoomedPane, active: pane))
        for id in ids where show == shows && panes[id] == nil { readScreen(of: id) }
    }

    /// Reads what `pane` shows, in one line, so tmux takes no output of the Pane between the reads. Output that comes
    /// before the replies is in them; output after them is not.
    private func readScreen(of pane: PaneID) {
        panes[pane] = false
        let show = shows
        let target = "-t \(pane.rawValue)"
        request(["refresh-client -A '\(pane.rawValue):continue'",
                 "display-message -p \(target) '\(PaneScreen.stateFormat)'",
                 "capture-pane -p -e -J \(target) -S -\(Self.historyLines) -E -1",
                 "capture-pane -p -e -J \(target)",
                 // The normal screen under an alternate one.
                 "capture-pane -p -e -J \(target) -a -q",
                 // The start of an escape sequence that the Pane has not finished.
                 "capture-pane -p -P -C \(target)"]) { [weak self] replies in
            guard let self, show == shows, panes[pane] != nil, replies.count == 6, replies.allSatisfy(\.ok),
                  let state = replies[1].lines.first else { return }
            panes[pane] = true
            emit(.screen(pane, PaneScreen(state: String(decoding: state, as: UTF8.self), history: replies[2].lines,
                                          visible: replies[3].lines, saved: replies[4].lines,
                                          pending: replies[5].lines).bytes))
        }
    }
}

/// The bytes that make an empty terminal show what a Pane shows, in the modes that the Pane's program set.
struct PaneScreen {
    /// `name=value` pairs. A format that this tmux does not have gives an empty value.
    static let stateFormat = ["history_size", "alternate_on", "alternate_saved_x", "alternate_saved_y", "cursor_x",
                              "cursor_y", "cursor_flag", "pane_height", "scroll_region_upper", "scroll_region_lower",
                              "origin_flag", "insert_flag", "wrap_flag", "keypad_cursor_flag", "keypad_flag",
                              "mouse_standard_flag", "mouse_button_flag", "mouse_all_flag", "mouse_utf8_flag",
                              "mouse_sgr_flag", "bracket_paste_flag"].map { "\($0)=#{\($0)}" }.joined(separator: " ")

    let bytes: Data

    init(state: String, history: [Data], visible: [Data], saved: [Data], pending: [Data]) {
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

        // A full reset, and no lines above the screen.
        write("\u{1b}c\u{1b}[3J")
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
