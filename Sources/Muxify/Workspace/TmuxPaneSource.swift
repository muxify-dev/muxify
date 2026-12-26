import Foundation
import MuxifyCore

/// The `PaneSource` of a tmux server, on this Mac or over SSH: one control client that gets the Panes' output, sizes
/// the Window it shows and types into its Panes.
@MainActor
final class TmuxPaneSource: PaneSource {
    /// The lines above the screen that a `.screen` has.
    static let historyLines = 2000
    /// Output that waits this long for the app pauses its Pane. The Pane then starts again from a new screen.
    static let pauseAfterSeconds = 1
    /// The subscription that says when the options that the key bindings depend on changed.
    private static let keysSubscription = "muxify-keys"

    private(set) var limits: PaneSourceLimits = []
    var onEvent: (PaneSourceEvent) -> Void = { _ in }

    /// The tmux command line for some arguments, on this Mac or over SSH.
    private let invocation: ([String]) throws -> CommandInvocation
    private let scheduler: any Scheduler
    /// The tmux version that `limits` come from, when not the server's own: a test of the paths of an older tmux.
    private let assumedVersion: String?
    private var client: ControlClient?
    /// Counts the clients, so that nothing of an earlier one is read.
    private var clients = 0
    /// Closed, or ended: nothing goes out any more.
    private var finished = false
    /// The client showed a Window.
    private var attached = false
    /// From the break until a new client has sent what did not arrive.
    private var linkDown = false
    private var retry: Scheduled?
    /// The clients in a row that did not attach.
    private var failures = 0
    private var serverPID: Int?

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
    private var size = (columns: 80, rows: 24)
    /// Counts the Windows shown, so a reply about an earlier one is dropped.
    private var shows = 0
    /// The last `.layout` of `window`.
    private var shown: (layout: WindowLayout, zoomed: PaneID?, active: PaneID)?
    private var active: PaneID?
    /// The Panes on the screen: false while a Pane's screen is read, when its output is already in that screen.
    private var panes: [PaneID: Bool] = [:]
    /// What tmux, or SSH, said outside the protocol before the client showed a Window: why it could not.
    private var refusal: [String] = []

    private var outbox = KeyOutbox(token: String(UUID().uuidString.filter(\.isHexDigit).prefix(12)))
    private var keyTable = KeyTable(listKeys: "", prefixes: [])
    private var prefixTimeout: TimeInterval = 0
    private var repeatTime: TimeInterval = 0
    private var initialRepeatTime: TimeInterval = 0
    /// Keys that wait for the key that ends their sequence. tmux gets none of them before that one.
    private var waiting: (keys: [TmuxKey], table: String, since: Date)?
    /// The table that tmux looks in again, after a binding that repeats.
    private var repeating: (table: String, until: Date)?
    /// The Pane that `select` named while the link was down.
    private var selectedWhileDown: PaneID?
    private var typedPanes: Set<PaneID> = []
    private var reportedHeld: [PaneID: HeldKeys] = [:]

    init(invocation: @escaping ([String]) throws -> CommandInvocation, scheduler: any Scheduler = SystemScheduler.shared,
         assumedVersion: String? = nil) {
        self.invocation = invocation
        self.scheduler = scheduler
        self.assumedVersion = assumedVersion
    }

    func show(_ window: WindowID, columns: Int, rows: Int) {
        guard !finished else { return }
        let previous = self.window
        if window != previous {
            self.window = window
            forgetScreens()
        }
        size = (max(1, columns), max(1, rows))
        if previous == nil { return start() }
        if window != previous { readKeys() }
        readWindow()
    }

    func send(_ input: PaneInput, to pane: PaneID) {
        guard !finished else { return }
        switch input {
        case .keys(let keys) where !limits.contains(.noKeyTables):
            for key in keys { type(key, into: pane) }
        case .text:
            // A paste must not end a sequence, and so become a command.
            waiting = nil
            put(input, into: pane)
        case .keys, .mouse:
            put(input, into: pane)
        }
        reportHeld()
    }

    func select(_ pane: PaneID) {
        if linkDown {
            selectedWhileDown = pane
        } else {
            request(["select-pane -t \(pane.rawValue)"]) { _ in }
        }
    }

    func releaseHeld(_ pane: PaneID) {
        let batches = outbox.release(pane)
        guard !batches.isEmpty else { return }
        // tmux types keys into the active Pane only.
        select(pane)
        batches.forEach { write($0) }
        reportHeld()
    }

    func dropHeld(_ pane: PaneID) {
        guard let burn = outbox.drop(pane) else { return }
        if !linkDown { write(burn) }
        reportHeld()
    }

    func close() {
        finished = true
        retry?.cancel()
        client?.stop()
        client = nil
        requests = []
    }

    // MARK: - The link

    private func start() {
        guard !finished, let window else { return }
        clients += 1
        let token = clients
        forgetScreens()
        refusal = []
        do {
            // `-N`: a server that is gone stays gone. `-E`: the Session gets none of the app's environment
            // (`update-environment`).
            let invocation = try invocation(["-N", "-C", "attach-session", "-E", "-f", "pause-after=\(Self.pauseAfterSeconds)",
                                             "-t", window.rawValue])
            var environment = ProcessInfo.processInfo.environment
            // tmux uses the socket in $TMUX before the one in $TMUX_TMPDIR.
            environment["TMUX"] = nil
            environment["TMUX_PANE"] = nil
            var parser = ControlModeParser()
            client = try ControlClient(binary: invocation.executable, arguments: invocation.arguments, environment: environment,
                                       keepsErrors: true, onBytes: { [weak self] bytes in
                let messages = parser.feed(bytes)
                guard !messages.isEmpty else { return }
                // `sync`: the reading waits for the app, so a flood stays in tmux, which pauses the Pane.
                DispatchQueue.main.sync { MainActor.assumeIsolated { self?.handle(messages, of: token) } }
            }, onEnd: { [weak self] in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.lost(token, reason: nil) } }
            }, onExit: {})
        } catch {
            return end(error.localizedDescription)
        }
        request(["refresh-client -B '\(Self.keysSubscription)::#{prefix} #{prefix2} #{prefix-timeout} #{repeat-time}'"]) { _ in }
        // Before the Window, so that the bindings are known when its Panes can take keys.
        readKeys()
        readWindow()
    }

    private func lost(_ token: Int, reason: String?) {
        guard !finished, token == clients, client != nil else { return }
        client?.stop()
        client = nil
        requests = []
        repeating = nil
        let said = refusal.joined(separator: "\n")
        if !attached, !Self.canRetry(said) { return end(said) }
        let wasAttached = attached
        attached = false
        if !linkDown {
            linkDown = true
            outbox.linkLost()
            emit(.linkLost(reason: reason ?? (said.isEmpty ? nil : said)))
        }
        // The pace of the Listener and the Terminal: at once after a client that attached, then 1 s, 2 s, up to 30 s.
        if wasAttached {
            start()
        } else {
            let delay = min(pow(2, Double(min(failures, 5))), 30)
            failures += 1
            retry = scheduler.after(.seconds(delay)) { [weak self] in self?.start() }
        }
    }

    /// Whether another try can help a client that did not attach and said `refusal`. One that said nothing was ended
    /// from outside, and an SSH that lost its way can find it again. What tmux itself refuses, it refuses again.
    private static func canRetry(_ refusal: String) -> Bool {
        if refusal.isEmpty { return true }
        if ["can't find", "no server running", "error connecting to", "no sessions"].contains(where: refusal.contains) { return false }
        return RemoteSSH.isTransportFailure(refusal)
    }

    private func end(_ reason: String?) {
        guard !finished else { return }
        close()
        onEvent(.ended(reason: reason))
    }

    private func emit(_ event: PaneSourceEvent) {
        if !finished { onEvent(event) }
    }

    private func request(_ commands: [String], then done: @escaping ([(ok: Bool, lines: [Data])]) -> Void) {
        guard let client else { return }
        requestCount += 1
        let marker = "muxify-pane-source-\(requestToken)-\(requestCount)"
        requests.append(Request(marker: Data(marker.utf8), done: done))
        client.send(commands.joined(separator: " ; ") + "\ndisplay-message -p \(marker)")
    }

    private func handle(_ messages: [ControlMessage], of token: Int) {
        for message in messages where !finished && token == clients && client != nil {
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
                lost(token, reason: reason)
            case .other(let line):
                let text = String(decoding: line, as: UTF8.self)
                if text.hasPrefix("%subscription-changed \(Self.keysSubscription) ") {
                    readKeys()
                } else if !attached, !text.hasPrefix("%") {
                    refusal.append(text)
                }
            case .continued:
                break
            }
        }
    }

    // MARK: - The Window

    private func forgetScreens() {
        shows += 1
        shown = nil
        active = nil
        panes = [:]
    }

    private func readWindow() {
        guard let window else { return }
        let show = shows
        let target = window.rawValue
        // `select-window` also makes this client the latest on the Window, whose size the Window then takes.
        request(["refresh-client -C \(size.columns)x\(size.rows)", "switch-client -t \(target)", "select-window -t \(target)",
                 "display-message -p -t \(target) '#{version} #{window_zoomed_flag} #{pane_id} #{window_visible_layout}'",
                 outbox.marksLine]) { [weak self] replies in
            guard let self, show == shows else { return }
            let words = replies.count == 5 ? Self.text(replies[3].lines).split(separator: " ", maxSplits: 3).map(String.init) : []
            guard words.count == 4, let pane = PaneID(rawValue: words[2]), let layout = WindowLayout(words[3]) else {
                if !attached { end(replies.first { !$0.ok }.map { Self.text($0.lines) }) }
                return
            }
            let marks = PaneMark.panes(replies[4].lines.map { String(decoding: $0, as: UTF8.self) })
            if let pid = marks.values.first?.serverPID {
                // Another server on the same socket has other Windows under these names.
                if let serverPID, serverPID != pid { return end("The tmux server ended.") }
                serverPID = pid
            }
            limits = PaneSourceLimits(version: assumedVersion ?? words[0])
            attached = true
            failures = 0
            if linkDown { resume(marks) }
            active = pane
            apply(layout, zoomed: words[1] == "1")
            reportHeld()
        }
    }

    /// Sends what did not arrive over the link that broke, before anything typed from now on.
    private func resume(_ marks: [PaneID: PaneMark]) {
        linkDown = false
        let result = outbox.afterBreak(marks, table: limits.contains(.noKeyTables) ? nil : keyTable, at: scheduler.now)
        result.burns.forEach { write($0) }
        var pane: PaneID?
        for batch in result.send {
            // A click while the link was down: each key goes to the Pane that it was typed at.
            if selectedWhileDown != nil, batch.pane != pane { select(batch.pane) }
            pane = batch.pane
            write(batch)
        }
        if let selectedWhileDown { select(selectedWhileDown) }
        selectedWhileDown = nil
    }

    private func apply(_ layout: WindowLayout, zoomed: Bool) {
        let ids = layout.panes.map(\.id)
        let zoomedPane = zoomed ? ids.first : nil
        guard let pane = zoomedPane ?? active.flatMap({ ids.contains($0) ? $0 : nil }) ?? ids.first,
              shown.map({ $0 != (layout, zoomedPane, pane) }) ?? true else { return }
        shown = (layout, zoomedPane, pane)
        panes = panes.filter { ids.contains($0.key) }
        let show = shows
        // What a Pane is now, for the keys that a break leaves unconfirmed. Asked before the owner can type into it.
        if ids.contains(where: { panes[$0] == nil }) {
            request([outbox.marksLine]) { [weak self] replies in
                self?.outbox.saw(PaneMark.panes(replies.flatMap(\.lines).map { String(decoding: $0, as: UTF8.self) }))
            }
        }
        emit(.layout(layout, zoomed: zoomedPane, active: pane))
        for id in ids where show == shows && panes[id] == nil { readScreen(of: id) }
    }

    // MARK: - Input

    /// Reads the bindings again. tmux does not say when one changes, so this runs when a client attaches, when another
    /// Window is shown and when a key starts to wait, whose answer comes before a human types the next key. A new prefix
    /// would never make a key wait, so tmux says when the options change.
    private func readKeys() {
        request(["list-keys",
                 "display-message -p '#{prefix} #{prefix2} #{prefix-timeout} #{repeat-time} #{initial-repeat-time}'"]) { [weak self] replies in
            guard let self, replies.count == 2, replies.allSatisfy(\.ok) else { return }
            let options = Self.text(replies[1].lines).split(separator: " ", omittingEmptySubsequences: false).map(String.init)
            guard options.count == 5 else { return }
            keyTable = KeyTable(listKeys: replies[0].lines.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n"),
                                prefixes: Array(options[..<2]))
            // In milliseconds, and empty where this tmux has no such option.
            let seconds = options[2...].map { (Double($0) ?? 0) / 1000 }
            (prefixTimeout, repeatTime, initialRepeatTime) = (seconds[0], seconds[1], seconds[2])
        }
    }

    /// One key, by the table that tmux would look in. The keys of a sequence go as one Batch.
    private func type(_ key: TmuxKey, into pane: PaneID) {
        let now = scheduler.now
        // As tmux: a prefix that waited too long is forgotten, and this key is read on its own.
        if let waiting, waiting.table == "prefix", prefixTimeout > 0, now.timeIntervalSince(waiting.since) > prefixTimeout {
            self.waiting = nil
        }
        var table = waiting?.table ?? "root"
        var repeats = false
        let repeated = repeating
        repeating = nil
        if waiting == nil, let repeated, now < repeated.until, case .repeats = keyTable.next(after: key, in: repeated.table) {
            (table, repeats) = (repeated.table, true)
        }
        let next = keyTable.next(after: key, in: table)
        // The prefix comes before a binding of the same key.
        if next != .waits("prefix"), let command = keyTable.opensTmuxScreen(key, table: table) {
            waiting = nil
            return emit(.screenCommand(command, pane: pane))
        }
        let keys = (waiting?.keys ?? []) + [key]
        if case .waits(let other) = next {
            if waiting == nil { readKeys() }
            waiting = (keys, other, now)
            return
        }
        waiting = nil
        if case .repeats(let other) = next {
            let first = table != repeated?.table && initialRepeatTime > 0
            repeating = (other, now.addingTimeInterval(first ? initialRepeatTime : repeatTime))
        }
        put(.keys(keys), into: pane, repeatsBinding: repeats)
    }

    private func put(_ input: PaneInput, into pane: PaneID, repeatsBinding: Bool = false) {
        typedPanes.insert(pane)
        outbox.put(input, for: pane, at: scheduler.now, repeatsBinding: repeatsBinding).forEach { write($0) }
    }

    /// Whether a binding of tmux takes the Batch. Then tmux looks it up, and every other Batch goes to its Pane by name.
    private func runsBinding(_ batch: KeyBatch) -> Bool {
        guard !limits.contains(.noKeyTables), case .keys(let keys) = batch.input else { return false }
        return keys.count > 1 || batch.repeatsBinding || keys.contains(where: keyTable.binds)
    }

    /// Makes this client the one in use, as a key typed into it does: tmux gives a Window the size of that client, and
    /// `switch-client` in a Pane moves it. No mouse has this button, and tmux gives a program no mouse event by name, so
    /// the key itself does nothing.
    private static let marksInUse = "send-keys -K SecondClick11Border"

    private func write(_ batch: KeyBatch) {
        let runsBinding = runsBinding(batch)
        var isMouse = false
        if case .mouse = batch.input { isMouse = true }
        let marks = runsBinding || isMouse || limits.contains(.noKeyTables) || keyTable.bindsAnyKey ? [] : [Self.marksInUse]
        request(marks + [outbox.line(for: batch, runsBinding: runsBinding)]) { [weak self] replies in
            guard let self, let last = replies.last else { return }
            if last.ok { return answered(batch, last.lines) }
            // A command of the line failed, so its mark was not printed.
            request([outbox.markLine(batch.pane)]) { [weak self] replies in
                self?.answered(batch, replies.last?.lines ?? [])
            }
        }
    }

    private func write(_ burn: KeyOutbox.Burn) {
        request([outbox.line(for: burn)]) { [weak self] replies in
            guard let mark = replies.last?.lines.last.flatMap({ PaneMark(String(decoding: $0, as: UTF8.self)) }) else { return }
            self?.outbox.saw([burn.pane: mark])
        }
    }

    private func answered(_ batch: KeyBatch, _ lines: [Data]) {
        outbox.answered(batch.number, on: batch.pane, mark: lines.last.flatMap { PaneMark(String(decoding: $0, as: UTF8.self)) })
        reportHeld()
    }

    private func reportHeld() {
        for pane in typedPanes {
            let held = outbox.held(on: pane).map { HeldKeys(reason: $0.reason, inputs: $0.batches.map(\.input)) }
            guard held != reportedHeld[pane] else { continue }
            reportedHeld[pane] = held
            emit(.held(pane, held))
        }
    }

    private static func text(_ lines: [Data]) -> String {
        lines.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n")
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
