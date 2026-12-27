import Foundation
import MuxifyCore

/// The `PaneSource` of a tmux server, on this Mac or over SSH: one control client that gets the Panes' output, sizes
/// the Window it shows and types into its Panes.
@MainActor
final class TmuxPaneSource: PaneSource {
    /// The lines above the screen that a `.screen` has.
    /// Read again each time a Window is shown, so not more than what most Panes have. Copy mode has the rest.
    static let historyLines = 2000
    /// Output that waits this long for the app pauses its Pane. The Pane then starts again from a new screen.
    static let pauseAfterSeconds = 1
    /// A Pane that waits this long for its screen says so. Most reads end long before, also over SSH.
    static let screenGrace = Duration.seconds(1)
    /// The subscription that says when an option that `readKeys` reads changed.
    private static let keysSubscription = "muxify-keys"

    private(set) var limits: PaneSourceLimits = []
    var onReconnect: () -> Void = {}
    var onEvent: (PaneSourceEvent) -> Void = { _ in }

    /// The tmux command line for some arguments, on this Mac or over SSH.
    private let invocation: ([String]) throws -> CommandInvocation
    /// The same for a Client that draws on a terminal.
    private let terminalInvocation: ([String]) throws -> CommandInvocation
    /// The server option that this client names itself in, where no one else does: over SSH (`ClientMarker`).
    private let marker: String?
    /// Opens what each attach goes over, such as an SSH master. It blocks.
    private let open: (@Sendable () throws -> Void)?
    private(set) var clientName: String?
    /// As tmux's `set-clipboard` says. tmux itself takes the write out for a Client with a terminal, but not here.
    private(set) var programsMayCopy = false
    private var version = ""
    /// The screen that a temporary Client draws, until the owner says that the Client ended.
    private struct Screen {
        /// The server option that the Client writes its name in: over SSH its tty is one of the Host's.
        let option: String
        /// A menu, or another screen that only a probe can find closed.
        let needsProbe: Bool
        let chooses: Bool
        /// Nil until the Client attached.
        var client: String?
        /// The Pane that was seen in a mode.
        var modePane: PaneID?
    }
    private var screen: Screen?
    private var screenCount = 0
    /// Ends the temporary Client once tmux answered the keys that are on their way to it.
    private var endAfterKeys: (() -> Void)?
    private let scheduler: any Scheduler
    /// The tmux version that `limits` come from, when not the server's own: a test of the paths of an older tmux.
    private let assumedVersion: String?
    /// The Environment, for the log.
    private let name: String
    /// Takes a line for the log. None has what a Pane shows, or a key.
    private let report: (String) -> Void
    private var client: ControlClient?
    /// Counts the clients, so that nothing of an earlier one is read.
    private var clients = 0
    private var link = Link.idle
    private var recovery = LinkWatch()
    private var linkTimer: Scheduled?
    private var wakeCheck: Scheduled?
    private var now: Duration { .seconds(scheduler.now.timeIntervalSinceReferenceDate) }
    private enum Link {
        /// Before the first `show`.
        case idle
        /// The first client, which has shown no Window yet.
        case attaching
        /// The client showed a Window.
        case up
        /// From the break until a new Client gives the layout and the Pane marks.
        case down
        /// Closed, or ended: nothing goes out any more.
        case finished
    }
    private var isUp: Bool { if case .up = link { true } else { false } }
    private var isDown: Bool { if case .down = link { true } else { false } }
    private var isFinished: Bool { if case .finished = link { true } else { false } }
    /// Whether the client still answers.
    private lazy var watch = AnswerWatch(scheduler: scheduler) { [weak self] in self?.found($0) }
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
    /// The Window that tmux moved this client to, which the owner's `show` then only reads: a later switch can
    /// already be on its way, and a switch from here would undo it.
    private var followed: WindowID?
    /// Counts the Windows shown, so a reply about an earlier one is dropped.
    private var shows = 0
    private var layoutRetry: Scheduled?
    /// The last `.layout` of `window`.
    private var shown: (layout: WindowLayout, zoomed: PaneID?, active: PaneID)?
    private var active: PaneID?
    /// The Panes on the screen. Output only adds to a screen that tmux and the Surface have alike.
    private var panes: [PaneID: ScreenState] = [:]
    /// A Pane has its screen, or something is on its way that gives it one.
    private enum ScreenState {
        /// The Surface has the screen, so output goes to it.
        case shown
        /// The screen is on its way, with all the output until then in it. `again`: it is of the past already, so
        /// another read follows it.
        case reading(ScreenWait, again: Bool)
        /// The last read gave no screen, and `retry` starts the next one.
        case failed(ScreenWait, retry: Scheduled)
    }
    /// From the first read that a Pane needs until its screen comes.
    private final class ScreenWait {
        var failures = 0
        /// Why the last read gave no screen.
        var reason: String?
        /// The grace time passed.
        var isLate = false
        var grace: Scheduled?
    }
    /// What tmux, or SSH, said outside the protocol before the client showed a Window: why it could not.
    private var refusal: [String] = []

    private var outbox = KeyLane(token: String(UUID().uuidString.filter(\.isHexDigit).prefix(12)))
    private var keyTable = KeyTable(listKeys: "", prefixes: [])
    private var prefixTimeout: TimeInterval = 0
    private var repeatTime: TimeInterval = 0
    private var initialRepeatTime: TimeInterval = 0
    /// Keys that wait for the key that ends their sequence. tmux gets none of them before that one.
    private var waiting: (pane: PaneID, keys: [TmuxKey], table: String, since: Date)?
    /// The table that tmux looks in again, after a binding that repeats.
    private var repeating: (table: String, until: Date)?
    /// What the owner asked while a binding ran, in order. tmux types into its active Pane only, and a binding can
    /// change that Pane, so nothing goes out before tmux says which one it is now.
    private var steps: [Step] = []
    private enum Step {
        /// `follows`: typed where the keys go, not at a Pane of its own as a drop or a mouse report is.
        case input(PaneInput, pane: PaneID, follows: Bool, at: Date)
        /// Input for the next active Pane, from a closed screen or during a switch.
        case returned(PaneInput, at: Date)
        case select(PaneID)
    }
    /// What `steps` wait for.
    private var waitsFor: Wait?
    private enum Wait {
        /// Which Pane is active, by the answer with this number.
        case place(Int)
        /// The first read of the Window that is active now, with its Pane.
        case window(PaneID)
        /// The owner has picked a Window but has not shown the active Pane's screen yet.
        case presentation(WindowID?, expiry: Scheduled?)
        /// The attach of the temporary Client, whether it took these keys, or its end.
        case screenClient, screenKeys(PaneInput), screenEnd
    }
    private var placeCount = 0
    /// The Pane that has the owner's Focus, and the one that the next step of `steps` types into.
    private var focused: PaneID?
    private var target: PaneID?
    /// The Pane that `select` named while the link was down.
    private var selectedWhileDown: PaneID?
    /// The key table of a temporary Client whose screen tmux has no end for, such as a menu.
    private static let screenTable = "muxify-screen"
    /// The key table that a key for a temporary Client goes to when its screen is closed. Its binding sets the option
    /// of the same name, so the key is known to have reached no one.
    private static let returnTable = "muxify-returned"
    /// The option that names the temporary Client that was told to end. Before tmux 3.8 a Client stays listed for a
    /// moment after `detach-client`, and drops each key.
    private static let endedOption = "@muxify-ended"
    /// Ends the Client that runs it.
    private static let end = "set-option -sF \(endedOption) \"#{client_name}\" ; detach-client"
    /// A key that no one types. A menu or a prompt takes it and does nothing; once neither is open, it reaches the
    /// Client's key table, which says so.
    private static let screenProbe = "C-M-S-F12"
    /// Whether a Pane is in a mode of tmux, such as copy mode or a chooser, which only a Client with a terminal draws.
    private static let inMode = "#{!=:#{pane_in_mode},0}"

    init(invocation: @escaping ([String]) throws -> CommandInvocation,
         terminalInvocation: (([String]) throws -> CommandInvocation)? = nil, marker: String? = nil,
         open: (@Sendable () throws -> Void)? = nil, scheduler: any Scheduler = SystemScheduler.shared, assumedVersion: String? = nil,
         name: String = "Local", report: @escaping (String) -> Void = Diagnostics.report) {
        self.invocation = invocation
        self.terminalInvocation = terminalInvocation ?? invocation
        self.marker = marker
        self.open = open
        self.scheduler = scheduler
        self.assumedVersion = assumedVersion
        self.name = name
        self.report = report
    }

    func show(_ window: WindowID?, columns: Int, rows: Int) {
        guard !isFinished else { return }
        let previous = self.window
        if window != previous {
            self.window = window
            forgetScreens()
        }
        size = (max(1, columns), max(1, rows))
        if case .idle = link {
            link = .attaching
            return start()
        }
        if window != previous {
            if isDown { react(.userActed) }
            readKeys()
        }
        readWindow(moves: window != followed)
        followed = nil
    }

    func beginSwitch(to window: WindowID?) {
        guard !isFinished else { return }
        if case .presentation(nil, let expiry) = waitsFor, self.window == nil, followed == window {
            // tmux picked the first Window for a Client with no initial destination.
            waitsFor = .presentation(window, expiry: expiry)
            return
        }
        cancelSwitch()
        // Only a switch made by a binding takes the steps that followed that binding.
        if followed != window || window == nil { discardSteps() }
        waiting = nil
        repeating = nil
        waitsFor = .presentation(window, expiry: steps.isEmpty ? nil : inputExpiry())
    }

    func sendDuringSwitch(_ input: PaneInput) {
        guard case .presentation(let window, let expiry) = waitsFor else { return }
        if case .mouse = input { return }
        steps.append(.returned(input, at: scheduler.now))
        if expiry == nil { waitsFor = .presentation(window, expiry: inputExpiry()) }
    }

    func finishSwitch(on pane: PaneID) {
        guard case .presentation(let picked, let expiry) = waitsFor, picked == nil || picked == window,
              isUp, shown?.active == pane, case .shown = panes[pane] else { return }
        expiry?.cancel()
        // A binding in the held input can itself open a screen or change the active Pane.
        for index in steps.indices {
            if case .returned(let input, let time) = steps[index] {
                steps[index] = .input(input, pane: pane, follows: true, at: time)
            }
        }
        settle(on: pane)
    }

    func cancelSwitch() {
        guard case .presentation(_, let expiry) = waitsFor else { return }
        expiry?.cancel()
        layoutRetry?.cancel()
        layoutRetry = nil
        waitsFor = nil
        discardSteps()
    }

    private func inputExpiry() -> Scheduled {
        scheduler.after(.seconds(2)) { [weak self] in
            guard let self, case .presentation(let window, _) = waitsFor else { return }
            waitsFor = .presentation(window, expiry: nil)
            discardSteps()
        }
    }

    private func discardSteps() {
        var count = 0
        for step in steps {
            switch step {
            case .select: continue
            case .input(let input, _, _, _), .returned(let input, _):
                switch input {
                case .keys(let keys): count += keys.count
                case .text(let text), .paste(let text): count += text.count
                case .mouse: break
                }
            }
        }
        steps.removeAll()
        if count > 0 { emit(.switchInputDropped(count)) }
    }

    func send(_ input: PaneInput, to pane: PaneID) {
        guard !isFinished else { return }
        if case .presentation = waitsFor { return sendDuringSwitch(input) }
        if isDown { react(.userActed) }
        var follows = pane == focused
        if case .mouse = input { follows = false }
        steps.append(.input(input, pane: pane, follows: follows, at: scheduler.now))
        takeSteps()
    }

    private struct Split {
        let session: SessionID
        let verb: SplitLane.Verb
        let line: String
        let answer: CheckedContinuation<String, Error>
    }

    private var splitSession: SessionID?
    private var splits: [Split] = []
    private var lane = SplitLane.State()

    func split(_ command: ViewCommand) async throws -> String {
        guard case .splitPane(let target, let side, _, _) = command, PaneID(rawValue: target) != nil,
              let verb = SplitLane.Verb(rawValue: side.rawValue), let session = splitSession,
              !isFinished, serverPID != nil else { throw TmuxError.notReady }
        if isDown { react(.userActed) }
        let line = ViewCommandExecutor.arguments(for: command).map(KeyLane.quote).joined(separator: " ")
        return try await withCheckedThrowingContinuation { answer in
            splits.append(Split(session: session, verb: verb, line: line, answer: answer))
            nextSplit()
        }
    }

    private func nextSplit() {
        guard isUp, client != nil, case .idle = lane.phase, let split = splits.first else { return }
        stepSplit(.input(.tapped(split.verb, session: split.session.rawValue,
                                 guarded: !limits.contains(.noSplitGuard), serverPID: serverPID)))
    }

    private func stepSplit(_ event: LaneEvent<SplitLane.Event>) {
        let result = SplitLane.step(lane, event)
        lane = result.state
        for effect in result.effects {
            switch effect {
            case .read(let sent): readSplitReceipt(sent)
            case .send(let sent): sendSplit(sent)
            case .doubt, .settled(_, .waits): continue
            case .settled(_, .made):
                splits.removeFirst().answer.resume(returning: "")
                nextSplit()
            case .settled(_, .dropped(let reason)), .settled(_, .refused(let reason)):
                splits.removeFirst().answer.resume(throwing: EnvironmentLinkError.refused(reason))
                nextSplit()
            }
        }
    }

    private var splitOp: String { "@muxify-split-\(requestToken)" }

    private func sendSplit(_ sent: SplitLane.Sent) {
        guard let split = splits.first else { return }
        let target = KeyLane.quote(sent.session + ":")
        let record = "set-option -t \(target) \(splitOp) \(sent.op)"
        guard sent.guarded else { return readSplitReceipt(sent, after: [split.line, record]) }
        let condition = "#{e|<:#{e|+:0,#{\(splitOp)}},\(sent.op)}"
        let run = "\(split.line) ; \(record) ; set-option -F -t \(target) \(splitOp)-pane '#{pane_id}'"
        readSplitReceipt(sent, after: ["if-shell -F -t \(target) '\(condition)' \(KeyLane.quote(run))"])
    }

    private func readSplitReceipt(_ sent: SplitLane.Sent, after commands: [String] = []) {
        let target = KeyLane.quote(sent.session + ":")
        let read = "display-message -p -t \(target) '#{pid}:#{\(splitOp)}:#{\(splitOp)-pane}:#{pane_id}'"
        request(commands + [read]) { [weak self] replies in
            guard let self else { return }
            let error = Self.refusal(in: replies)
            guard let last = replies.last, last.ok,
                  let match = Self.text(last.lines).wholeMatch(of: /(\d+):(\d*):(%\d+)?:(%\d+)?/),
                  let pid = Int(match.1) else {
                return stepSplit(.input(.answered(.failed(error ?? "tmux did not confirm the split."))))
            }
            stepSplit(.input(.answered(.read(held: Int(match.2) ?? 0, serverPID: pid, error: error,
                                            made: match.3.map(String.init), active: match.4.map(String.init)))))
        }
    }

    func select(_ pane: PaneID) {
        if case .presentation = waitsFor { return }
        if isDown { react(.userActed) }
        focused = pane
        steps.append(.select(pane))
        takeSteps()
    }

    func resize(_ pane: PaneID, columns: Int?, rows: Int?) {
        let size = (columns.map { " -x \($0)" } ?? "") + (rows.map { " -y \($0)" } ?? "")
        request(["resize-pane -t \(pane.rawValue)\(size)"]) { _ in }
    }

    func gaveAllLines(of pane: PaneID, _ answer: @escaping (Bool) -> Void) {
        // The alternate screen of a program, such as an editor, has no older lines, but tmux keeps those from before it.
        let all = "#{||:#{==:#{history_size},0},#{&&:#{!=:#{alternate_on},1},#{e|<=:#{history_size},\(Self.historyLines)}}}"
        request(["display-message -p -t \(pane.rawValue) '\(all)'"]) { answer($0.first.map { $0.ok && Self.text($0.lines) == "1" } ?? false) }
    }

    func openScreen(for command: String) -> ScreenClient? {
        guard let window, let clientName else { return nil }
        // A command that waits for its screen holds back the command after it, which then detaches. A menu does not
        // wait, and `-b` asks for no wait, so there a key tells whether the screen is still open.
        // A popup gives a key to its program, so it gets none, and its `-b` is about its border.
        let isPopup = command.contains("display-popup")
        let needsProbe = command.contains("display-menu") || !isPopup && command.contains(/\s-b\s/)
        screenCount += 1
        let option = "@muxify-screen-\(requestToken)-\(screenCount)"
        var arguments = ["attach-session", "-E", "-f", "ignore-size,no-detach-on-destroy", "-t", window.rawValue]
        // Unlike a command of the list itself, one that fails in `run-shell -C` leaves the commands after it.
        // `run-shell` reads the formats in its argument, and `##` keeps them for the command. It leaves `##[` as it is.
        if needsProbe { arguments += [";", "switch-client", "-T", Self.screenTable] }
        // One list with the command, so that the screen is open when a key can come after the message.
        let tells = "set-option -su \(Self.endedOption) ; set-option -s \(option) '#{client_name}' ; display-message -c '\(clientName)' \(option)" + (command.isEmpty ? "" : " ; ")
        arguments += [";", "run-shell", "-C", tells + command.replacing(/#+(?![#\[])/) { $0.output + $0.output }]
        arguments += needsProbe ? [";", "send-keys", "-K", Self.screenProbe]
            : [";", "if-shell", "-F", Self.inMode, "", Self.end]
        guard let invocation = try? terminalInvocation(arguments) else { return nil }
        screen = Screen(option: option, needsProbe: needsProbe,
                        chooses: command.contains(/\b(choose-\w+|customize-mode|find-window|switch-mode)\b/))
        // `send-keys -K` gives a popup's program no arrow and no function key.
        return ScreenClient(invocation: invocation, takesKeys: !isPopup)
    }

    func screenClosed() {
        guard let closed = screen else { return }
        screen = nil
        endAfterKeys = nil
        guard !isFinished, !isDown else { return }
        if closed.client == nil {
            // A Client that never attached cannot give keys back to the Pane.
            request([Self.read(closed.option), "set-option -su \(closed.option)"]) { [weak self] replies in
                guard let self, case .screenClient = waitsFor else { return }
                waitsFor = nil
                if replies.first.map({ Self.text($0.lines) }) ?? "" == "", let pane = target ?? active { dropDependentSteps(on: pane) }
                askPlace()
            }
        } else {
            // One that the user detached leaves the Pane in its mode.
            followMode()
        }
        switch waitsFor {
        case .screenEnd, nil: askPlace()
        // Its answer comes and goes on.
        case .screenClient, .screenKeys, .place, .window, .presentation: break
        }
    }

    func checkScreen() {
        // A popup gives the key to its program, so only a menu gets it.
        // A key on its way asks again after its answer. Before tmux 3.8 its own question would read a probe's return as its.
        guard let screen, screen.needsProbe, let client = screen.client else { return }
        if case .screenKeys = waitsFor { return }
        press([Self.screenProbe], in: client) { [weak self] in if $0 { self?.endScreen(client, unlessInMode: nil) } }
    }

    /// Types `keys` into the screen of `client`, and says whether they came back, as it shows none.
    private func press(_ keys: [String], in client: String, then done: @escaping (_ returned: Bool) -> Void) {
        // An open menu or prompt keeps a key from the key tables. A mode is the Pane's own, so its keys go through
        // the Client's normal tables, as from its terminal. tmux reads the prefix before any table.
        // A Client that is gone, or about to end, takes no key. One that ends with the key took it.
        let isClient = "#{==:#{client_name},\(client)}"
        request(keys: ["list-clients -F '#{?#{&&:\(isClient),#{!=:#{\(Self.endedOption)},#{client_name}}},there,}'",
                       "set-option -su @\(Self.returnTable)",
                       "if-shell -F '\(Self.inMode)' '' 'switch-client -c \(client) -T \(Self.returnTable)'",
                       "send-keys -K -c \(client) -- " + keys.map(KeyLane.quote).joined(separator: " ")],
                thenAsk: ["display-message -p '#{?#{@\(Self.returnTable)},returned,}'",
                          "list-clients -F '#{?#{&&:\(isClient),#{&&:#{==:#{client_key_table},prefix},#{!=:\(Self.inMode),1}}},returned,}'"]
        ) { typed, answers in
            let wasThere = typed.first?.lines.contains(Data("there".utf8)) == true
            done(!wasThere || answers.contains { $0.lines.contains(Data("returned".utf8)) })
        }
    }

    /// Ends the temporary Client, unless `pane`, or the active one, is in a mode.
    private func endScreen(_ client: String, unlessInMode pane: PaneID?) {
        // The answer to a key on its way is about a Client that is still there.
        if case .screenKeys = waitsFor {
            endAfterKeys = { [weak self] in self?.endScreen(client, unlessInMode: pane) }
            return
        }
        request(["if-shell -F\(pane.map { " -t \($0.rawValue)" } ?? "") '\(Self.inMode)' " +
                 "'' 'set-option -s \(Self.endedOption) \(client) ; detach-client -t \(client)'"]) { _ in }
    }

    /// `afterBreak`: tmux told no one of a mode that ended while the link was down.
    private func readScreenClient(afterBreak: Bool = false) {
        guard let option = screen?.option, screen?.client == nil else { return }
        request([Self.read(option)]) { [weak self] replies in
            // The form of a tty, as the name goes into commands.
            guard let self, screen?.option == option, screen?.client == nil, let reply = replies.first,
                  case let name = Self.text(reply.lines), name.wholeMatch(of: /\/dev\/[A-Za-z0-9\/]+/) != nil else { return }
            screen?.client = name
            request(["set-option -su \(option)"]) { _ in }
            // Another Pane can have become active during the attach.
            if afterBreak || screen?.modePane != nil { followMode(ended: afterBreak) }
            if case .screenClient = waitsFor {
                waitsFor = nil
                takeSteps()
            }
        }
    }

    private static func read(_ option: String) -> String { "display-message -p '#{\(option)}'" }

    func check() {
        if requests.isEmpty { ask() }
    }

    func tryNow() {
        if isDown { react(.tryNow) }
    }

    func didWake() {
        if isDown, client == nil {
            if case .refused = recovery.state { return }
            return tryNow()
        }
        guard client != nil, wakeCheck == nil else { return }
        ask()
        wakeCheck = scheduler.after(AnswerWatch.asksAfter) { [weak self] in
            self?.connectAgain(reason: "tmux did not answer after wake")
        }
    }

    func close() {
        cancelSwitch()
        linkTimer?.cancel()
        link = .finished
        dropClient()
        steps = []
        waiting = nil
        waitsFor = nil
        outbox.removeAll()
        for split in splits { split.answer.resume(throwing: EnvironmentLinkError.refused("The tmux link ended before it confirmed the split.")) }
        splits.removeAll()
    }

    private func dropClient() {
        layoutRetry?.cancel()
        layoutRetry = nil
        wakeCheck?.cancel()
        wakeCheck = nil
        client?.stop()
        client = nil
        requests = []
        stepSplit(.lost)
        watch.stop()
        keepScreens(of: [])
    }

    // MARK: - The link

    private func start() {
        guard !isFinished else { return }
        clients += 1
        let token = clients
        guard let open else { return attach(token) }
        Task { [weak self] in
            let failure = await Task.detached { () -> String? in
                do { try open() }
                catch TmuxError.failed(_, let stderr) { return stderr }
                catch { return error.localizedDescription }
                return nil
            }.value
            guard let self, !isFinished, token == clients else { return }
            if let failure { return connectAgain(reason: failure, cause: Self.cause(failure)) }
            attach(token)
        }
    }

    private func attach(_ token: Int) {
        log("Client \(token) starts")
        forgetScreens()
        refusal = []
        do {
            // `-N`: a server that is gone stays gone.
            let invocation = try invocation(["-N", "-C", "attach-session", "-f",
                                             "pause-after=\(Self.pauseAfterSeconds),no-detach-on-destroy"]
                + (window.map { ["-t", $0.rawValue] } ?? []))
            var environment = ProcessInfo.processInfo.environment
            // tmux uses the socket in $TMUX before the one in $TMUX_TMPDIR.
            environment["TMUX"] = nil
            environment["TMUX_PANE"] = nil
            // What libghostty gives the Client of the other Terminal, so that `update-environment` copies the same.
            environment["MUXIFY_TERMINAL"] = "1"
            if let resources = environment["GHOSTTY_RESOURCES_DIR"] {
                environment["TERMINFO"] = URL(fileURLWithPath: resources).deletingLastPathComponent().appendingPathComponent("terminfo").path
            }
            var parser = ControlModeParser()
            client = try ControlClient(binary: invocation.executable, arguments: invocation.arguments, environment: environment,
                                       keepsErrors: true, onBytes: { [weak self] bytes in
                // Also with no whole message, such as in the middle of a long reply: the client is not silent then.
                let messages = parser.feed(bytes)
                // `sync`: the reading waits for the app, so a flood stays in tmux, which pauses the Pane.
                DispatchQueue.main.sync { MainActor.assumeIsolated { self?.handle(messages, of: token) } }
            }, onEnd: { [weak self] in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.lost(token, reason: nil) } }
            }, onExit: {})
        } catch {
            let reason = error.localizedDescription
            return connectAgain(reason: reason, cause: Self.cause(reason))
        }
        request(["refresh-client -B '\(Self.keysSubscription)::#{prefix} #{prefix2} #{prefix-timeout} #{repeat-time} #{set-clipboard}'"]) { _ in }
        if let marker {
            // As the script of an attach Client does, with the fields of `ClientMarker`. A tmux before 3.2 has no `-F`.
            let value = ["#{client_pid}", "#{client_name}", "#{HOME}", "#{host}", "remote", ClientMarker.control]
                .joined(separator: Tmux.separator)
            request(["set-option -sqF \(marker) '\(value)'"]) { _ in }
        }
        request(["display-message -p '#{client_name}'",
                 "bind-key -T \(Self.screenTable) Any if-shell -F '\(Self.inMode)' '' '\(Self.end)'",
                 "bind-key -T \(Self.returnTable) Any set-option -s @\(Self.returnTable) 1"]) { [weak self] replies in
            // `client-<pid>` or a tty, as the name goes into commands.
            if let reply = replies.first, reply.ok, case let name = Self.text(reply.lines),
               name.wholeMatch(of: /[A-Za-z0-9\/_-]+/) != nil { self?.clientName = name }
        }
        // Before the Window, so that the bindings are known when its Panes can take keys.
        readKeys()
        if window == nil { readPickedWindow() } else { readWindow() }
    }

    private func lost(_ token: Int, reason: String?) {
        guard !isFinished, token == clients, client != nil else { return }
        let said = refusal.joined(separator: "\n")
        let detail = said.isEmpty ? reason : said
        let cause = isUp || said.isEmpty ? DisconnectCause(.transportLost) : Self.cause(said)
        connectAgain(reason: detail, cause: cause)
    }

    private func connectAgain(reason: String?, cause: DisconnectCause = DisconnectCause(.transportLost)) {
        if cause.kind == .sessionEnded || cause.kind == .userClosed {
            return react(.closed(cause))
        }
        dropClient()
        repeating = nil
        if !isUp { failures = min(failures + 1, 2) }
        if !isDown {
            link = .down
            outbox.linkLost()
            queueIncompleteSequence()
            // What waits goes behind the binding, as keys that tmux did not confirm.
            if case .window(let pane) = waitsFor { target = pane }
            if case .screenKeys(let input) = waitsFor { drop(input) }
            if case .presentation(let window, let expiry) = waitsFor {
                expiry?.cancel()
                waitsFor = .presentation(window, expiry: nil)
                discardSteps()
            } else {
                waitsFor = nil
                takeSteps()
            }
            emit(.linkLost(reason: reason))
        }
        react(.closed(cause))
    }

    private func react(_ event: LinkWatch.Event, due: Duration? = nil) {
        guard !isFinished else { return }
        // A Date can round a fractional deadline down. The timer that fired has reached at least its own deadline.
        let time = due.map { max(now, $0) } ?? now
        linkTimer?.cancel()
        let previous = recovery.state
        let actions = recovery.handle(event, at: time, luck: Double.random(in: 0...1))
        var connect = false
        for action in actions {
            switch action {
            case .shows(.down):
                if case .down = previous { continue }
                emit(.reconnecting(host: name))
            case .shows(.refused(let cause)):
                switch cause.kind {
                case .sessionEnded, .userClosed: end(cause.detail.isEmpty ? nil : cause.detail)
                default: emit(.refused(host: name, cause: cause))
                }
            case .shows: break
            case .connect:
                connect = true
            case .wake(let at):
                if case .closed = event, let next = recovery.nextTry {
                    log("Client \(clients) is lost; the next one starts in \(Int((next - time).timeInterval)) s")
                }
                linkTimer = scheduler.after(at - time) { [weak self] in self?.react(.wake, due: at) }
            }
        }
        // A Client can fail to start synchronously. Its next timer must replace the one for this try.
        if connect { start() }
    }

    /// The seconds before the next screen or layout read. The pauses double up to 30 seconds.
    private static func pause(after failures: Int) -> TimeInterval { min(pow(2, Double(min(failures, 5))), 30) }

    private func found(_ finding: AnswerWatch.Finding) {
        let quiet = Int(watch.quiet)
        switch finding {
        case .ask:
            log("Client \(clients) is silent for \(quiet) s while \(requests.count) requests wait; asks tmux")
            ask()
        case .silent:
            log("Client \(clients) is silent for \(quiet) s")
            // While the link is down, the owner says so already.
            if !isDown { emit(.silent(true)) }
        case .answered(let wasSilent):
            log("Client \(clients) answers after \(quiet) s")
            if wasSilent, !isDown { emit(.silent(false)) }
        case .dead:
            log("Client \(clients) is silent for \(quiet) s; replaces it")
            connectAgain(reason: "tmux did not answer")
        }
    }

    /// Any answer to this command, which changes nothing, shows that the client works.
    private func ask() {
        request(["display-message -p ''"]) { _ in }
    }

    private func log(_ text: String) { report("Native Panes: \(name): \(text)") }

    static func cause(_ message: String) -> DisconnectCause {
        let text = message.lowercased()
        let kind: DisconnectCause.Kind
        if ["host key", "host identification", "authenticity of host"].contains(where: text.contains) {
            kind = .hostKey
        } else if ["permission denied", "identity", "publickey", "authentication", "private key"].contains(where: text.contains) {
            kind = .authentication
        } else if ["can't find", "no sessions", "server exited", "no server running", "error connecting to"].contains(where: text.contains) {
            kind = .sessionEnded
        } else if RemoteSSH.isTransportFailure(text) || text == "the ssh connection did not open" {
            kind = .hostUnreachable
        } else if text.contains("tmux") {
            kind = .serverMissing
        } else {
            kind = .unknown
        }
        return DisconnectCause(kind, detail: message)
    }

    private func end(_ reason: String?) {
        guard !isFinished else { return }
        log("Client \(clients) ended: \(reason ?? "no reason")")
        close()
        onEvent(.ended(reason: reason))
    }

    private func emit(_ event: PaneSourceEvent) {
        if !isFinished { onEvent(event) }
    }

    private func request(_ commands: [String], then done: @escaping ([(ok: Bool, lines: [Data])]) -> Void) {
        guard let client else { return }
        requestCount += 1
        let marker = "muxify-pane-source-\(requestToken)-\(requestCount)"
        requests.append(Request(marker: Data(marker.utf8), done: done))
        watch.requestWaits(failures: failures)
        client.send(commands.joined(separator: " ; ") + "\ndisplay-message -p \(marker)")
    }

    /// Runs `keys`, commands with `send-keys -K`, and then `questions`, which tmux answers once the keys had their effect.
    private func request(keys: [String], thenAsk questions: [String],
                         then done: @escaping (_ keys: [(ok: Bool, lines: [Data])], _ answers: [(ok: Bool, lines: [Data])]) -> Void) {
        if limits.contains(.lateKeys) {
            // tmux answers the keys' own line before it runs them, and runs them before it reads another line.
            request(keys) { [weak self] typed in self?.request(questions) { done(typed, $0) } }
        } else {
            var typed: [(ok: Bool, lines: [Data])] = []
            request(keys) { typed = $0 }
            request(questions) { done(typed, $0) }
        }
    }

    private func handle(_ messages: [ControlMessage], of token: Int) {
        guard token == clients, client != nil else { return }
        wakeCheck?.cancel()
        wakeCheck = nil
        watch.heard()
        defer { if requests.isEmpty { watch.stop() } }
        for message in messages where token == clients && client != nil {
            switch message {
            case .output(let pane, let data):
                if case .shown = panes[pane] { emit(.output(pane, data)) }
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
                // tmux ends a Client with no reason when it means to, as for a detach or the last Session's end. A
                // Client that it could not keep, and a link that breaks, come back.
                if isUp, reason.map({ $0.hasPrefix("detached") || $0.hasPrefix("server exited") }) ?? true {
                    let kind: DisconnectCause.Kind = reason?.hasPrefix("detached") == true ? .userClosed : .sessionEnded
                    react(.closed(DisconnectCause(kind, detail: reason ?? "")))
                } else {
                    lost(token, reason: reason)
                }
            case .other(let line):
                let text = String(decoding: line, as: UTF8.self)
                if text.hasPrefix("%subscription-changed \(Self.keysSubscription) ") {
                    readKeys()
                } else if text.hasPrefix("%session-changed ") || text.hasPrefix("%session-window-changed ") {
                    follow()
                } else if let screen, text == "%message \(screen.option)" {
                    readScreenClient()
                } else if text.hasPrefix("%client-session-changed ") {
                    // A choice in the temporary Client's screen moves that Client only, so this one goes after it.
                    let words = text.split(separator: " ").map(String.init)
                    if words.count > 2, let client = screen?.client, words[1] == client, let session = SessionID(rawValue: words[2]) {
                        request(["switch-client -t '\(session.rawValue)'"]) { _ in }
                        switch waitsFor {
                        case .place, .window, nil: askPlace()
                        case .screenClient, .screenKeys, .screenEnd, .presentation: break
                        }
                    }
                } else if text.hasPrefix("%pane-mode-changed ") {
                    modeChanged(PaneID(rawValue: String(text.dropFirst("%pane-mode-changed ".count))))
                } else if !isUp, !text.hasPrefix("%") {
                    refusal.append(text)
                }
            case .continued:
                break
            }
        }
    }

    /// Reads which Window this client shows now, and says so when it is another one.
    private func follow() {
        guard isUp else { return }
        let show = shows
        request(["display-message -p '#{window_id}'"]) { [weak self] replies in
            guard let self, show == shows, let reply = replies.first, reply.ok,
                  let shownWindow = WindowID(rawValue: Self.text(reply.lines)), shownWindow != window else { return }
            follow(to: shownWindow)
        }
    }

    private func follow(to shownWindow: WindowID) {
        followed = shownWindow
        emit(.windowChanged(shownWindow))
    }

    private func modeChanged(_ pane: PaneID?) {
        guard let pane, pane == shown?.active || pane == screen?.modePane else { return }
        followMode(ended: true)
    }

    /// Opens a temporary Client while the active Pane is in a mode, whatever put it there, and ends it after that.
    /// `ended`: a mode of a Pane changed, so a chooser that opened none by now is done.
    private func followMode(ended: Bool = false) {
        guard isUp else { return }
        let show = shows
        request(["display-message -p '#{pane_id} \(Self.inMode)'"]) { [weak self] replies in
            guard let self, show == shows, let reply = replies.first, reply.ok else { return }
            let words = Self.text(reply.lines).split(separator: " ").map(String.init)
            guard words.count == 2, let pane = PaneID(rawValue: words[0]), pane == shown?.active else { return }
            if words[1] == "1" {
                if screen == nil { emit(.screenCommand("", pane: pane)) }
                screen?.modePane = pane
            } else if let screen, let client = screen.client, screen.modePane != nil || ended && screen.chooses {
                endScreen(client, unlessInMode: nil)
            }
        }
    }

    // MARK: - The Window

    private func forgetScreens() {
        layoutRetry?.cancel()
        layoutRetry = nil
        shows += 1
        shown = nil
        active = nil
        keepScreens(of: [])
    }

    private func keepScreens(of kept: [PaneID]) {
        for (pane, state) in panes where !kept.contains(pane) {
            switch state {
            case .shown: break
            case .reading(let wait, _): wait.grace?.cancel()
            case .failed(let wait, let retry):
                wait.grace?.cancel()
                retry.cancel()
            }
            panes[pane] = nil
        }
    }

    /// Reads which Window tmux picked for a client that was given none, so that the owner shows it.
    private func readPickedWindow() {
        let show = shows
        request(["display-message -p '#{window_id}'"]) { [weak self] replies in
            guard let self, show == shows, window == nil else { return }
            guard let reply = replies.first, reply.ok, let picked = WindowID(rawValue: Self.text(reply.lines)) else {
                return end(replies.first.map { Self.text($0.lines) } ?? "tmux shows no Window.")
            }
            follow(to: picked)
        }
    }

    /// Reads the Window at the asked size. With `moves`, the client also goes to it first.
    private func readWindow(moves: Bool = true, attempts: Int = 0) {
        guard let window else { return }
        layoutRetry?.cancel()
        layoutRetry = nil
        let show = shows
        let target = window.rawValue
        // `select-window` also makes this client the latest on the Window, whose size the Window then takes.
        let move = moves ? ["switch-client -t \(target)", "select-window -t \(target)"] : []
        request(["refresh-client -C \(size.columns)x\(size.rows)"] + move + [
                 "display-message -p -t \(target) '#{version} #{window_zoomed_flag} #{pane_id} #{session_id} #{window_visible_layout}'",
                 outbox.marksLine]) { [weak self] replies in
            guard let self, show == shows else { return }
            layoutRetry?.cancel()
            layoutRetry = nil
            let words = replies.count == move.count + 3
                ? Self.text(replies[move.count + 1].lines).split(separator: " ", maxSplits: 4).map(String.init) : []
            guard words.count == 5, let pane = PaneID(rawValue: words[2]), let layout = WindowLayout(words[4]) else {
                let reason = Self.refusal(in: replies)
                if !isUp { return end(reason) }
                log("the read of Window \(target) failed: \(reason ?? "no layout")")
                if let reason, ["window", "session", "pane"].contains(where: { reason.contains("can't find \($0): \(target)") }) {
                    cancelSwitch()
                    if case .window = waitsFor {
                        waitsFor = nil
                        discardSteps()
                    }
                    return emit(.layoutFailed(window))
                }
                layoutRetry = scheduler.after(.seconds(Self.pause(after: attempts))) { [weak self] in
                    self?.readWindow(moves: moves, attempts: attempts + 1)
                }
                return
            }
            let marks = PaneMark.panes(replies[move.count + 2].lines.map { String(decoding: $0, as: UTF8.self) })
            if let pid = marks.values.first?.serverPID {
                // Another server on the same socket has other Windows under these names.
                if let serverPID, serverPID != pid { return end("The tmux server ended.") }
                serverPID = pid
            }
            splitSession = SessionID(rawValue: words[3])
            version = assumedVersion ?? words[0]
            limits = PaneSourceLimits(version: version)
            if !isUp, limits.contains(.noColourReports) { emit(.missing(.noColourReports, version: version)) }
            if !isUp { log("Client \(clients) shows Window \(target)") }
            failures = 0
            let wasDown = isDown
            link = .up
            if wasDown { react(.opened) }
            if wasDown {
                resume(marks)
                stepSplit(.connected)
                nextSplit()
                onReconnect()
            }
            guard show == shows else { return }
            active = pane
            apply(layout, zoomed: words[1] == "1")
            if show == shows, case .window(let fallback) = waitsFor { settle(on: shown?.active ?? fallback) }
        }
    }

    /// Sends what did not arrive over the link that broke, before anything typed from now on.
    private func resume(_ marks: [PaneID: PaneMark]) {
        queueIncompleteSequence()
        let result = outbox.afterBreak(marks, table: limits.contains(.noKeyTables) ? nil : keyTable, at: scheduler.now)
        result.burns.forEach { write($0) }
        result.dropped.forEach { emit(.dropped($0)) }
        var pane: PaneID?
        for batch in result.send {
            // A click while the link was down: each key goes to the Pane that it was typed at.
            if selectedWhileDown != nil, batch.pane != pane { select(batch.pane) }
            pane = batch.pane
            write(batch)
        }
        if let selectedWhileDown { select(selectedWhileDown) }
        selectedWhileDown = nil
        readScreenClient(afterBreak: true)
        endAfterKeys?()
        endAfterKeys = nil
        // tmux told no one that a mode ended in between.
        if let screen, let client = screen.client, screen.chooses || screen.modePane != nil {
            endScreen(client, unlessInMode: screen.modePane)
        }
    }

    private func apply(_ layout: WindowLayout, zoomed: Bool) {
        let ids = layout.panes.map(\.id)
        let zoomedPane = zoomed ? ids.first : nil
        guard let pane = zoomedPane ?? active.flatMap({ ids.contains($0) ? $0 : nil }) ?? ids.first,
              shown.map({ $0 != (layout, zoomedPane, pane) }) ?? true else { return }
        let isOther = shown?.active != pane
        let before = Dictionary(uniqueKeysWithValues: (shown?.layout.panes ?? []).map { ($0.id, $0.cells) })
        // tmux and a Surface wrap their lines again each in its own way, and a program draws from where tmux's cursor is.
        let resized = Set(layout.panes.filter { pane in
            before[pane.id].map { ($0.columns, $0.rows) != (pane.cells.columns, pane.cells.rows) } ?? false
        }.map(\.id))
        shown = (layout, zoomedPane, pane)
        focused = pane
        if waitsFor == nil { target = pane }
        keepScreens(of: ids)
        let show = shows
        // What a Pane is now, for the keys that a break leaves unconfirmed. Asked before the owner can type into it.
        if ids.contains(where: { panes[$0] == nil }) {
            request([outbox.marksLine]) { [weak self] replies in
                self?.outbox.saw(PaneMark.panes(replies.flatMap(\.lines).map { String(decoding: $0, as: UTF8.self) }))
            }
        }
        if limits.contains(.noFloatingPlaces), layout.panes.contains(where: \.floats) { emit(.missing(.noFloatingPlaces, version: version)) }
        emit(.layout(layout, zoomed: zoomedPane, active: pane))
        for id in ids where show == shows && (panes[id] == nil || resized.contains(id)) { readScreen(of: id) }
        if isOther, show == shows { followMode() }
    }

    // MARK: - Input

    private func takeSteps() {
        while waitsFor == nil, !steps.isEmpty {
            switch steps.removeFirst() {
            case .input(let input, let pane, true, let time):
                if screen != nil, waiting == nil {
                    typeIntoScreen(input, from: pane, at: time)
                } else {
                    take(input, for: target ?? pane, at: time)
                }
            case .input(let input, let pane, false, let time):
                take(input, for: pane, at: time)
            case .returned(let input, let time):
                if let pane = target ?? active { take(input, for: pane, at: time) }
            case .select(let pane):
                target = pane
                makeActive(pane)
            }
        }
    }

    private func makeActive(_ pane: PaneID) {
        if isDown {
            selectedWhileDown = pane
        } else {
            request(["select-pane -t \(pane.rawValue)"]) { _ in }
        }
    }

    /// Asks which Pane is active before the next step goes out.
    private func askPlace() {
        guard !isDown, client != nil else { return }
        placeCount += 1
        let number = placeCount
        waitsFor = .place(number)
        request([Self.place]) { [weak self] in self?.arrive(number, $0.first) }
    }

    private static let place = "display-message -p '#{window_id} #{pane_id}'"

    /// Reads the answer to `place`, unless a later one is on its way.
    private func arrive(_ number: Int, _ reply: (ok: Bool, lines: [Data])?) {
        guard case .place(number) = waitsFor else { return }
        let words = reply.map { Self.text($0.lines).split(separator: " ").map(String.init) } ?? []
        guard words.count == 2, let shownWindow = WindowID(rawValue: words[0]), let pane = PaneID(rawValue: words[1]) else {
            waitsFor = nil
            return takeSteps()
        }
        if shownWindow == window, pane == shown?.active { return settle(on: pane) }
        // The owner's Focus goes there first, so that its next key is for that Pane.
        waitsFor = .window(pane)
        if shownWindow == window { return readWindow(moves: false) }
        follow(to: shownWindow)
        if shownWindow != window { settle(on: pane) }
    }

    /// The steps go on, into `pane`.
    private func settle(on pane: PaneID) {
        waitsFor = nil
        target = pane
        takeSteps()
    }

    private func take(_ input: PaneInput, for pane: PaneID, at time: Date) {
        switch input {
        case .keys(let keys) where !limits.contains(.noKeyTables):
            for key in keys { type(key, into: pane, at: time) }
        case .text, .paste:
            // A paste must not end a sequence, and so become a command.
            waiting = nil
            put(input, into: pane, at: time)
        case .keys(let keys):
            // With no key tables, the prefix goes to the program, and no binding runs.
            if keys.contains(where: { keyTable.next(after: $0, in: "root") == .waits("prefix") }) { emit(.missing(.noKeyTables, version: version)) }
            put(input, into: pane, at: time)
        case .mouse:
            put(input, into: pane, at: time)
        }
    }

    /// Reads the bindings again. tmux does not say when one changes, so this runs when a client attaches, when another
    /// Window is shown and when a key starts to wait, whose answer comes before a human types the next key. A new prefix
    /// would never make a key wait, so tmux says when the options change. `set-clipboard` is no key's, but it is read at the same times.
    private func readKeys() {
        request(["list-keys",
                 "display-message -p '#{prefix} #{prefix2} #{prefix-timeout} #{repeat-time} #{initial-repeat-time} #{set-clipboard}'"]) { [weak self] replies in
            guard let self, replies.count == 2, replies.allSatisfy(\.ok) else { return }
            let options = Self.text(replies[1].lines).split(separator: " ", omittingEmptySubsequences: false).map(String.init)
            guard options.count == 6 else { return }
            keyTable = KeyTable(listKeys: replies[0].lines.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n"),
                                prefixes: Array(options[..<2]))
            // In milliseconds, and empty where this tmux has no such option.
            let seconds = options[2..<5].map { (Double($0) ?? 0) / 1000 }
            (prefixTimeout, repeatTime, initialRepeatTime) = (seconds[0], seconds[1], seconds[2])
            programsMayCopy = options[5] == "on"
        }
    }

    /// One key, by the table that tmux would look in. The keys of a sequence go as one Batch.
    private func type(_ key: TmuxKey, into pane: PaneID, at now: Date) {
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
            let keys = (waiting?.keys ?? []) + [key]
            waiting = nil
            if isDown { return put(.keys(keys), into: pane, at: now) }
            if limits.contains(.noMenus), command.contains("display-menu") { return emit(.missing(.noMenus, version: version)) }
            // The screen before it is closed, and its Client ends.
            if screen != nil, !isDown {
                waitsFor = .screenEnd
                return steps.insert(.returned(.keys(keys), at: now), at: 0)
            }
            return emit(.screenCommand(command, pane: pane))
        }
        let keys = (waiting?.keys ?? []) + [key]
        if case .waits(let other) = next {
            if waiting == nil { readKeys() }
            waiting = (pane, keys, other, now)
            return
        }
        waiting = nil
        if case .repeats(let other) = next {
            let first = table != repeated?.table && initialRepeatTime > 0
            repeating = (other, now.addingTimeInterval(first ? initialRepeatTime : repeatTime))
        }
        put(.keys(keys), into: pane, at: now, repeatsBinding: repeats)
    }

    private func queueIncompleteSequence() {
        guard let waiting else { return }
        self.waiting = nil
        _ = outbox.put(.keys(waiting.keys), for: waiting.pane, at: waiting.since, runsBinding: true)
    }

    private func put(_ input: PaneInput, into pane: PaneID, at time: Date, repeatsBinding: Bool = false) {
        var binding = false
        if !limits.contains(.noKeyTables), case .keys(let keys) = input {
            binding = keys.count > 1 || repeatsBinding || keys.contains(where: keyTable.binds)
        }
        let batches = outbox.put(input, for: pane, at: time, runsBinding: binding)
        batches.forEach { write($0) }
    }

    /// Makes this client the one in use, as a key typed into it does: tmux gives a Window the size of that client, and
    /// `switch-client` in a Pane moves it. No mouse has this button, and tmux gives a program no mouse event by name, so
    /// the key itself does nothing.
    private static let marksInUse = "send-keys -K SecondClick11Border"

    private func write(_ batch: KeyBatch) {
        if batch.runsBinding { return write(binding: batch) }
        var isMouse = false
        if case .mouse = batch.input { isMouse = true }
        let marks = isMouse || limits.contains(.noKeyTables) || keyTable.bindsAnyKey ? [] : [Self.marksInUse]
        request(marks + [outbox.line(for: batch, runsBinding: false)]) { [weak self] replies in
            guard let self, let last = replies.last else { return }
            if last.ok { answered(batch, last.lines); return }
            // A command of the line failed, so its mark was not printed.
            request([outbox.markLine(batch.pane)]) { [weak self] replies in
                self?.answered(batch, replies.last?.lines ?? [])
            }
        }
    }

    /// tmux takes the next command only once the binding's own are done, so the answer to the second request is of the
    /// Pane that the binding left active.
    private func write(binding batch: KeyBatch) {
        placeCount += 1
        let number = placeCount
        waitsFor = .place(number)
        let command = outbox.line(for: batch, runsBinding: true)
        request(keys: [command], thenAsk: [Self.place, outbox.markLine(batch.pane)]) { [weak self] typed, replies in
            guard let self else { return }
            // A binding can close its Pane. The mark on the key line can still confirm it.
            let mark = [replies.last, typed.last].compactMap { reply in
                reply.flatMap { $0.ok ? $0.lines.last : nil }.flatMap { PaneMark(String(decoding: $0, as: UTF8.self)) }
            }.first
            let skipped = answered(batch, mark: mark)
            if skipped, case .place(number) = waitsFor {
                dropDependentSteps(on: batch.pane)
            }
            arrive(number, replies.first)
        }
    }

    // MARK: - The keys of a temporary Client's screen

    /// The control client types them, as the Client's terminal reads nothing any more once its screen closed: tmux
    /// then gives the key back, and it goes to the active Pane. Each waits for the answer to the one before it.
    private func typeIntoScreen(_ input: PaneInput, from pane: PaneID, at time: Date) {
        var keys: [TmuxKey] = switch input {
        case .keys(let keys): keys
        case .text(let text), .paste(let text): text.compactMap { TmuxKey(character: String($0)) }
        case .mouse: []
        }
        if isDown { return drop(input) }
        guard let screen, let client = screen.client else {
            waitsFor = .screenClient
            steps.insert(.input(input, pane: pane, follows: true, at: time), at: 0)
            return
        }
        guard let first = keys.first else { return }
        // More keys than one can go together only when none of them closes a screen: a held arrow over a slow link.
        var sent = input
        if keys.count > 1 {
            let rest: PaneInput
            if case .paste(let text) = input {
                let characters = text.filter { TmuxKey(character: String($0)) != nil }
                sent = .paste(String(characters.prefix(1)))
                rest = .paste(String(characters.dropFirst()))
            } else {
                rest = .keys(Array(keys.dropFirst()))
                sent = .keys([first])
            }
            steps.insert(.input(rest, pane: pane, follows: true, at: time), at: 0)
            keys = [first]
        }
        while Self.moves.contains(first.name), case .input(.keys([first]), _, true, _) = steps.first {
            steps.removeFirst()
            keys.append(first)
        }
        if keys.count > 1 { sent = .keys(keys) }
        waitsFor = .screenKeys(sent)
        press(keys.map(\.name), in: client) { [weak self] returned in
            guard let self, case .screenKeys = waitsFor else { return }
            waitsFor = nil
            endAfterKeys?()
            endAfterKeys = nil
            if returned {
                steps.insert(.returned(sent, at: time), at: 0)
                askPlace()
            } else if screen == nil {
                askPlace()
            } else {
                takeSteps()
            }
            checkScreen()
        }
    }

    private static let moves: Set<String> = ["Up", "Down", "Left", "Right", "PPage", "NPage"]

    private func drop(_ input: PaneInput) {
        guard let pane = target ?? active else { return }
        KeyLane.notices(for: [input], on: pane).forEach { emit(.dropped($0)) }
    }

    private func dropDependentSteps(on pane: PaneID) {
        var lost: [PaneInput] = []
        var follows = true
        steps.removeAll { step in
            guard follows else { return false }
            switch step {
            case .input(let input, pane, _, _):
                lost.append(input)
                return true
            case .returned(let input, _) where target == pane:
                lost.append(input)
                return true
            case .select: follows = false
            default: break
            }
            return false
        }
        KeyLane.notices(for: lost, on: pane).forEach { emit(.dropped($0)) }
    }

    private func write(_ burn: KeyLane.Burn) {
        request([outbox.line(for: burn)]) { [weak self] replies in
            guard let mark = replies.last?.lines.last.flatMap({ PaneMark(String(decoding: $0, as: UTF8.self)) }) else { return }
            self?.outbox.saw([burn.pane: mark])
        }
    }

    @discardableResult
    private func answered(_ batch: KeyBatch, _ lines: [Data]) -> Bool {
        answered(batch, mark: lines.last.flatMap { PaneMark(String(decoding: $0, as: UTF8.self)) })
    }

    private func answered(_ batch: KeyBatch, mark: PaneMark?) -> Bool {
        let result = outbox.answered(batch.number, on: batch.pane, mark: mark)
        result.burns.forEach { write($0) }
        result.dropped.forEach { emit(.dropped($0)) }
        return mark != nil && !result.dropped.isEmpty
    }

    private static func text(_ lines: [Data]) -> String {
        lines.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n")
    }

    /// What tmux said of the command that failed.
    private static func refusal(in replies: [(ok: Bool, lines: [Data])]) -> String? {
        replies.first { !$0.ok }.map { text($0.lines) }
    }

    /// Reads what `pane` shows, in one line, so tmux takes no output of the Pane between the reads. Output that comes
    /// before the replies is in them; output after them is not.
    private func readScreen(of pane: PaneID) {
        // One read at a time, so a drag that gives many sizes does not fill the link with screens that no one sees.
        let wait: ScreenWait
        switch panes[pane] {
        case .reading(let current, _): return panes[pane] = .reading(current, again: true)
        case .failed(let current, let retry):
            retry.cancel()
            wait = current
        case .shown, nil:
            wait = ScreenWait()
            wait.grace = scheduler.after(Self.screenGrace) { [weak self, weak wait] in
                guard let wait else { return }
                wait.isLate = true
                self?.emit(.screenLate(pane, reason: wait.reason))
            }
        }
        panes[pane] = .reading(wait, again: false)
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
            guard let self, show == shows, case .reading(let current, let again) = panes[pane], current === wait else { return }
            guard replies.count == 6, replies.allSatisfy(\.ok), let state = replies[1].lines.first else {
                return screenFailed(pane, wait, reason: Self.refusal(in: replies) ?? "tmux gave no screen")
            }
            wait.grace?.cancel()
            panes[pane] = .shown
            if again { return readScreen(of: pane) }
            emit(.screen(pane, PaneScreen(state: String(decoding: state, as: UTF8.self), history: replies[2].lines,
                                          visible: replies[3].lines, saved: replies[4].lines,
                                          pending: replies[5].lines).bytes))
        }
    }

    private func screenFailed(_ pane: PaneID, _ wait: ScreenWait, reason: String) {
        let delay = Self.pause(after: wait.failures)
        wait.failures += 1
        wait.reason = reason
        log("read \(wait.failures) of the screen of \(pane.rawValue) failed: \(reason); reads again in \(Int(delay)) s")
        panes[pane] = .failed(wait, retry: scheduler.after(.seconds(delay)) { [weak self] in self?.readScreen(of: pane) })
        if wait.isLate { emit(.screenLate(pane, reason: reason)) }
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
