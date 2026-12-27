import Foundation
@testable import MuxifyCore
import MuxifyTestSupport

/// A tmux server in memory, for `FakeEnvironmentLink`: its Sessions, Windows, Panes and Clients, with ids that a new
/// server gives (`$0`, `@0`, `%0`, …). A view command or a change from outside the app, such as a new Session that a
/// program in a Pane made, changes it, and it tells the link what the Listener of `LocalEnvironmentLink` hears of that
/// change, in the same words: `EnvironmentPublisher.News`. A command on a target that it does not have fails with
/// tmux's own error. `LinkContractTests` runs each verb here and the same tmux command on a throwaway server, and
/// checks that the two links send and read the same.
@MainActor
final class FakeTmux {
    private(set) var windows: [TmuxWindow] = []
    private(set) var panes: [TmuxPane] = []
    /// Each command that `startPending` typed with Enter, with its Pane and the Agent whose start it recorded, in order.
    private(set) var started: [(pane: String, command: String, agent: AgentKind?)] = []
    /// The Clients attached from outside the app: Terminals and other screens. The Listener is not one of them; a read
    /// lists it while the link listens.
    private(set) var clients: [TmuxClient] = []
    /// Whether the link's Listener runs. It attaches to the newest Session, as `attach-session` with no target picks
    /// the most recently made, and stays there until that Session ends.
    var listening = false {
        didSet { followListener() }
    }
    private var listenerSession: String?
    private(set) var lastWindowID: String?
    private(set) var browserSocket: String?
    private(set) var serverID: String?
    var serverRunning: Bool { serverID != nil }
    /// While set, every read fails with it, as on a server whose socket this user may not open.
    private(set) var readFailure: TmuxError?
    /// The Panes in copy mode, where Find in Pane's search put them.
    private(set) var copyModePanes: Set<String> = []
    /// The Client that the App Window's marker names, as `updateLocalClient` set it.
    var ownClientTTY: String?
    /// The Client that a Host's attach marked as the App Window's own; each read lists it, as a Host's read does.
    var markedClientTTY: String?
    /// What the Listener hears; the link sends it on as an event.
    var onNews: ((EnvironmentPublisher.News) -> Void)?

    private var nextSession = 0
    private var nextWindow = 0
    private var nextPane = 0
    private var nextClient = 0

    /// A server with no Session, as one that has not started yet.
    init() {}

    /// A server that lists what `snapshot` lists. New ids come after the highest of each kind there.
    init(_ snapshot: TmuxSnapshot) {
        load(snapshot)
    }

    /// Replaces the whole server with what `snapshot` lists, as a server that changed in many ways at once.
    func load(_ snapshot: TmuxSnapshot) {
        windows = snapshot.windows
        panes = snapshot.panes
        clients = snapshot.clients
        lastWindowID = snapshot.lastWindowID
        browserSocket = snapshot.browserSocket
        serverID = snapshot.serverRunning ? snapshot.serverID ?? Self.newServerID() : nil
        func after(_ ids: [String]) -> Int { (ids.compactMap { Int($0.dropFirst()) }.max() ?? -1) + 1 }
        nextSession = after(windows.map(\.sessionID))
        nextWindow = after(windows.map(\.id))
        nextPane = after(panes.map(\.id))
        sessionsByAge = sessionIDs
        listenerSession = nil
        followListener()
        tell(.heard)
    }

    /// What a read of the server answers, in tmux's order: the Sessions by name, each Window by index, each Pane by index
    /// in its Window's place. The Listener is a control Client with `ignore-size` and a pty.
    func snapshot() throws -> TmuxSnapshot {
        if let readFailure { throw readFailure }
        var clients = clients
        if let session = listenerSession, let window = activeWindow(ofSession: session) {
            clients.append(TmuxClient(tty: "/dev/ttys999", sessionID: session, windowID: window.id, pid: 999, isControl: true,
                                      ignoresSize: true))
        }
        let order = windows.sorted { ($0.sessionName, $0.index) < ($1.sessionName, $1.index) }.map(\.id)
        let place = { (window: String) in order.firstIndex(of: window) ?? order.count }
        var snapshot = TmuxSnapshot(windows: order.compactMap { id in windows.first { $0.id == id } }, clients: clients,
                                    panes: panes.sorted { (place($0.windowID), $0.index) < (place($1.windowID), $1.index) },
                                    lastWindowID: lastWindowID, serverRunning: serverRunning, serverID: serverID)
        // A Session with no @muxify_session_id gets the id the real reader gives it (`TmuxSnapshot`'s parse).
        for index in snapshot.windows.indices where snapshot.windows[index].savedSessionID.isEmpty {
            let window = snapshot.windows[index]
            snapshot.windows[index].savedSessionID = "tmux:\(serverID ?? "unknown"):\(window.sessionID):\(window.sessionCreated)"
        }
        snapshot.browserSocket = browserSocket
        snapshot.ownClientTTY = markedClientTTY
        return snapshot
    }

    // MARK: Changes from outside the app

    /// `new-session -d -s <name>`: a Session with one Window and one Pane. It starts the server when none runs.
    @discardableResult
    func newSession(_ name: String, path: String = "/tmp") -> String {
        if serverID == nil { serverID = Self.newServerID() }
        let session = "$\(nextSession)"
        nextSession += 1
        let window = "@\(nextWindow)"
        nextWindow += 1
        let pane = newPane(in: window, index: 0, path: path)
        windows.append(.fixture(id: window, sessionID: session, sessionName: name, index: 0, name: "zsh", path: path,
                                isActive: true, paneCount: 1, sessionPath: path, activePaneID: pane))
        sessionsByAge.append(session)
        followListener()
        tell(.heard)
        return session
    }

    /// `split-window -t <target>`: a new Pane after the target Pane, which becomes its Window's active Pane.
    @discardableResult
    func splitWindow(_ target: String, before: Bool = false, path: String? = nil) throws -> String {
        let at = try pane(target)
        let old = panes[at]
        let index = before ? old.index : old.index + 1
        for other in panes.indices where panes[other].windowID == old.windowID && panes[other].index >= index {
            panes[other].index += 1
        }
        for other in panes.indices where panes[other].windowID == old.windowID { panes[other].isActive = false }
        let pane = newPane(in: old.windowID, index: index, path: path ?? old.path)
        changeWindow(old.windowID) { $0.copy(paneCount: $0.paneCount + 1, activePaneID: pane) }
        tell(.heard)
        return pane
    }

    /// `break-pane -d -s <target>`: the Pane moves to a new Window of its Session, with its id.
    func breakPane(_ target: String) throws {
        let at = try pane(target)
        let old = panes[at]
        let from = windows[try windowOf(old.windowID)]
        let window = "@\(nextWindow)"
        nextWindow += 1
        panes[at] = TmuxPane(id: old.id, windowID: window, index: 0, isActive: true, path: old.path, command: old.command,
                             agent: old.agent, agentStatus: old.agentStatus, unread: old.unread)
        let next = panes.first { $0.windowID == from.id }!.id
        changeWindow(from.id) { $0.copy(paneCount: $0.paneCount - 1, activePaneID: old.isActive ? next : $0.activePaneID) }
        windows.append(.fixture(id: window, sessionID: from.sessionID, sessionName: from.sessionName, index: from.index + 1, name: "zsh",
                                path: old.path, paneCount: 1, sessionPath: from.sessionPath, activePaneID: old.id))
        tell(.heard)
    }

    /// `select-window -t <target>`: its Session shows the Window. The Terminal's Listener tells of it when the Terminal
    /// shows that Session.
    func selectWindow(_ target: String) throws {
        let window = try windowOf(target)
        let session = windows[window].sessionID
        let id = windows[window].id
        makeCurrent(id)
        tell(.heard)
        if session == terminalSession { tell(.focusChanged(window: id)) }
    }

    /// `kill-session -t <target>`. Its Clients detach, and the server exits with its last Session.
    func killSession(_ target: String) throws {
        let session = try sessionOf(target)
        let gone = Set(windows.filter { $0.sessionID == session }.map(\.id))
        windows.removeAll { gone.contains($0.id) }
        panes.removeAll { gone.contains($0.windowID) }
        clients.removeAll { $0.sessionID == session }
        sessionsByAge.removeAll { $0 == session }
        if windows.isEmpty { return killServer() }
        // A Listener whose Session ended attaches again at once.
        if listenerSession == session { listenerSession = nil }
        followListener()
        tell(.heard)
    }

    /// `kill-window -t <target>`. A Session ends with its last Window.
    func killWindow(_ target: String) throws {
        let window = windows[try windowOf(target)]
        guard windows.contains(where: { $0.sessionID == window.sessionID && $0.id != window.id }) else {
            return try killSession(window.sessionID)
        }
        windows.removeAll { $0.id == window.id }
        panes.removeAll { $0.windowID == window.id }
        if window.isActive, let next = windows.filter({ $0.sessionID == window.sessionID }).min(by: { $0.index < $1.index }) {
            changeWindow(next.id) { $0.copy(isActive: true) }
            for client in clients.indices where clients[client].windowID == window.id {
                clients[client] = TmuxClient(tty: clients[client].tty, sessionID: next.sessionID, windowID: next.id, pid: clients[client].pid,
                                             isControl: clients[client].isControl, ignoresSize: clients[client].ignoresSize)
            }
        }
        tell(.heard)
    }

    /// `kill-pane -t <target>`. A Window ends with its last Pane.
    func killPane(_ target: String) throws {
        let gone = panes[try pane(target)]
        guard panes.contains(where: { $0.windowID == gone.windowID && $0.id != gone.id }) else { return try killWindow(gone.windowID) }
        panes.removeAll { $0.id == gone.id }
        let next = panes.first { $0.windowID == gone.windowID }!.id
        changeWindow(gone.windowID) { $0.copy(paneCount: $0.paneCount - 1, activePaneID: gone.isActive ? next : $0.activePaneID) }
        if gone.isActive { selectPane(try pane(next)) }
        tell(.heard)
    }

    /// The Window reports `layout` and, when `zoomed`, a Zoomed Pane, under no status line.
    func setLayout(_ target: String, _ layout: String, zoomed: Bool = false) throws {
        let at = try windowOf(target)
        windows[at] = windows[at].copy(isZoomed: zoomed, layout: layout)
        windows[at].statusRows = StatusRows(above: 0, below: 0)
        tell(.heard)
    }

    /// `rename-window -t <target> <name>`.
    func renameWindow(_ target: String, to name: String) throws {
        let at = try windowOf(target)
        windows[at] = windows[at].copy(name: name)
        tell(.heard)
    }

    /// A program in the Window rings the terminal bell. tmux sets `window_bell_flag` only on a Window that is not its
    /// Session's current Window.
    func ring(_ target: String) throws {
        let at = try windowOf(target)
        guard !windows[at].isActive else { return }
        windows[at] = windows[at].copy(hasBell: true)
        tell(.heard)
    }

    /// Input in the Session: tmux sets its `session_activity` to `time`.
    func touchSession(_ target: String, at time: Int) throws {
        let session = try sessionOf(target)
        for at in windows.indices where windows[at].sessionID == session { windows[at] = windows[at].copy(sessionActivity: time) }
        tell(.heard)
    }

    /// `rename-session -t <target> <name>`.
    func renameSession(_ target: String, to name: String) throws {
        let session = try sessionOf(target)
        for at in windows.indices where windows[at].sessionID == session { windows[at] = windows[at].copy(sessionName: name) }
        tell(.heard)
    }

    /// `set-option -t <session> <option> <value>`, or with nil `set-option -u`: the Session options that a read lists
    /// on each of its Windows, `@muxify_topic` and `@muxify_session_id`.
    func setOption(_ target: String, _ option: String, _ value: String?) throws {
        let session = try sessionOf(target)
        for at in windows.indices where windows[at].sessionID == session {
            switch option {
            case "@muxify_topic": windows[at].topicID = value
            case "@muxify_session_id": windows[at].savedSessionID = value ?? ""
            default: throw Self.unmodelled(["set-option", option])
            }
        }
        tell(.heard)
    }

    /// `set-option -p -t <pane> <option> <value>`, or with nil `set-option -p -u`: the Pane options that a read lists,
    /// which an Agent's Extension sets (its kind, Status, conversation and Transcript) and Muxify sets (its Unread mark).
    func setPaneOption(_ target: String, _ option: String, _ value: String?) throws {
        let at = try pane(target)
        var pane = panes[at]
        switch option {
        case "@muxify_agent": pane.agent = value ?? ""
        case "@muxify_agent_status": pane.agentStatus = value ?? ""
        case "@muxify_agent_conversation": pane.agentConversation = value ?? ""
        case "@muxify_agent_transcript": pane.agentTranscript = value ?? ""
        case Tmux.agentUnreadOption: pane = pane.copy(unread: value == "1")
        case Tmux.pendingStartOption: pane.pendingStart = value ?? ""
        default: throw Self.unmodelled(["set-option", "-p", option])
        }
        panes[at] = pane
        tell(.heard)
    }

    /// A program starts in the Pane, as its command line typed there does: `pane_current_command` names it.
    func start(_ command: String, in target: String) throws {
        let at = try pane(target)
        panes[at] = panes[at].copy(command: command)
        tell(.heard)
    }

    /// `kill-server`: nothing is left, and the next Session starts a new server.
    func killServer() {
        windows = []
        panes = []
        clients = []
        lastWindowID = nil
        browserSocket = nil
        serverID = nil
        sessionsByAge = []
        listenerSession = nil
        tell(.heard)
    }

    /// A Terminal attaches to `session`, as Ghostty's tmux Client does: a Client with a tty.
    @discardableResult
    func attachTerminal(to session: String) throws -> TmuxClient {
        try attach(to: session, isControl: false)
    }

    /// Another screen, such as Muxify Mobile, attaches to `session` with a control Client that sizes its Windows. In
    /// the Terminal's Session it takes the Window that the Terminal shows.
    func attachScreen(to session: String) throws {
        let client = try attach(to: session, isControl: true)
        if client.sessionID == terminalSession { tell(.taken(window: client.windowID)) }
    }

    /// Every read fails with `error` from now on, as when the socket refuses this user; the Listener tells of the next.
    func failReads(with error: TmuxError) {
        readFailure = error
        tell(.readFailed(error))
    }

    /// Reads answer again; the Listener's next read tells of it.
    func answerReads() {
        readFailure = nil
        tell(.heard)
    }

    // MARK: View commands

    /// Runs one of the App Window's own tmux commands and answers what tmux prints.
    func run(_ command: ViewCommand) throws -> String {
        switch command {
        case .selectPane(let target, let move):
            let at = try pane(target)
            guard move == nil else { return "" }
            selectPane(at)
            return ""
        case .switchClient(let tty, let target):
            let window = windows[try windowOf(target)]
            guard let at = clients.firstIndex(where: { $0.tty == tty }) else { throw Self.failed("can't find client: \(tty)") }
            let old = clients[at]
            makeCurrent(window.id)
            clients[at] = TmuxClient(tty: tty, sessionID: window.sessionID, windowID: window.id, pid: old.pid,
                                     isControl: old.isControl, ignoresSize: old.ignoresSize)
            tell(.heard)
            return ""
        case .splitPane(let target, let side, let directory, _):
            try splitWindow(target, before: side == .left || side == .up, path: directory)
            return ""
        case .resizePane(let target, let resize):
            let at = try pane(target)
            if case .zoom = resize { changeWindow(panes[at].windowID) { $0.copy(isZoomed: !$0.isZoomed) } }
            tell(.heard)
            return ""
        case .selectLayout(let target):
            _ = try pane(target)
            tell(.heard)
            return ""
        case .setLastWindow(let window):
            lastWindowID = window
            tell(.heard)
            return ""
        // `set-option -q` answers nothing for a target that is gone.
        case .setAgentUnread(let changes):
            for change in changes {
                guard let at = try? pane(change.pane) else { continue }
                panes[at] = panes[at].copy(unread: change.unread)
            }
            tell(.heard)
            return ""
        case .setBrowser(let window, let browser):
            if let at = try? windowOf(window) { windows[at].storedBrowser = browser }
            tell(.heard)
            return ""
        case .setBrowserView(let window, let view, _):
            if let at = try? windowOf(window) { windows[at].storedBrowser.view = view }
            tell(.heard)
            return ""
        case .clearOpenRequests(let window):
            if let at = try? windowOf(window) { windows[at].openRequests = [] }
            tell(.heard)
            return ""
        case .setBrowserSocket(let path):
            browserSocket = path
            return ""
        case .activePane(let window):
            let at = try pane(window)
            return "\(panes[at].id) \(panes[at].windowID)\n"
        case .paneIsActive(let target):
            return panes[try pane(target)].isActive ? "1\n" : "0\n"
        case .clientPane(let tty):
            guard let client = clients.first(where: { $0.tty == tty }) else { throw Self.failed("can't find client: \(tty)") }
            return panes[try pane(client.windowID)].id + "\n"
        case .newWindow(let target, let after, let directory, _):
            return try newWindow(target, after: after, path: directory) + "\n"
        case .killSession(let session):
            try killSession(session)
            return ""
        // The search puts the Pane in copy mode and finds one match at the top left of its screen, in the status
        // line that PaneSearch.Status reads. PaneSearchTests proves what real tmux answers.
        case .findInPane(_, let query, let target, _):
            let found = panes[try pane(target)].id
            copyModePanes.insert(found)
            return query.isEmpty ? "\(found) 0  0 0 0\n" : "\(found) 1 1 0 0 0\n"
        case .cancelFind(let target):
            copyModePanes.remove(panes[try pane(target)].id)
            return ""
        case .capturePane(let target, _), .paste(let target, _):
            _ = try pane(target)
            return ""
        case .sendKeys(let target, _, _, _):
            _ = try pane(target)
            return ""
        // `set-option -pqu` answers nothing for a Pane that is gone; then `send-keys` fails on it.
        case .startPending(let target, let command, let agent):
            let at = try pane(target)
            panes[at].pendingStart = ""
            started.append((panes[at].id, command, agent))
            tell(.heard)
            return ""
        }
    }

    /// Puts edits on a Window's Tabs, as `WindowTabEditor` does.
    @discardableResult
    func edit(_ window: String, _ edits: TabEdit...) throws -> EditedTabs { try edit(window, edits) }

    func edit(_ window: String, _ edits: [TabEdit]) throws -> EditedTabs {
        _ = try windowOf(window)
        let names = WindowTabEditor.windows(of: edits, on: WindowID(rawValue: window)!)
        let stored = Dictionary(windows.filter { names.contains($0.id) }.map { ($0.id, $0.storedBrowser.tabs) }, uniquingKeysWith: { first, _ in first })
        var edited = WindowTabEditor.edited(stored, by: edits, in: window)
        for at in windows.indices {
            guard var tabs = edited.windows[windows[at].id], tabs != windows[at].storedBrowser.tabs else { continue }
            tabs.revision += 1
            edited.windows[windows[at].id] = tabs
            windows[at].storedBrowser.tabs = tabs
        }
        tell(.heard)
        return edited
    }

    // MARK: Commands of a request

    /// Runs one tmux command that a request's plan sends, as an argument list, and answers what tmux prints. It knows
    /// the commands of the plans that the palette's Actions send; another fails, naming it, so that a test never passes
    /// on a command that changed nothing.
    func run(_ arguments: [String]) throws -> String {
        var flags: [String: String] = [:]
        var switches: Set<String> = []
        var words: [String] = []
        var rest = arguments.dropFirst()
        while let word = rest.popFirst() {
            if ["-t", "-c", "-n", "-F", "-s"].contains(word), let value = rest.popFirst() {
                flags[word] = value
            } else if word.hasPrefix("-"), word.count >= 2, word.dropFirst().allSatisfy(\.isLetter) {
                // Switches may come together, as in `set-option -pqu`.
                for letter in word.dropFirst() { switches.insert("-\(letter)") }
            } else {
                words.append(word)
            }
        }
        let target = flags["-t"] ?? ""
        switch arguments.first {
        case "new-window" where !switches.contains("-a") && !switches.contains("-b"):
            let window = try newWindow(target, after: false, path: flags["-c"] ?? "/tmp")
            if let name = flags["-n"] { try renameWindow(window, to: name) }
            guard switches.contains("-P") else { return "" }
            return try format(flags["-F"] ?? "#{session_name}:#{window_index}.#{pane_index}", pane: pane(window)) + "\n"
        case "new-session" where switches.contains("-d") && flags["-s"] != nil:
            let session = newSession(flags["-s"] ?? "", path: flags["-c"] ?? "/tmp")
            guard let window = windows.first(where: { $0.sessionID == session })?.id else { throw Self.unmodelled(arguments) }
            guard switches.contains("-P") else { return "" }
            return try format(flags["-F"] ?? "#{session_name}:", pane: pane(window)) + "\n"
        case "display-message" where switches.contains("-p") && words.count == 1:
            if let tty = flags["-c"] {
                guard let client = clients.first(where: { $0.tty == tty }) else { throw Self.failed("can't find client: \(tty)") }
                return try format(words[0], pane: pane(client.windowID)) + "\n"
            }
            return try format(words[0], pane: pane(target)) + "\n"
        case "select-pane":
            selectPane(try pane(target))
        case "kill-pane":
            try killPane(target)
        case "kill-window":
            try killWindow(target)
        case "kill-session":
            try killSession(target)
        case "rename-window" where words.count == 1:
            try renameWindow(target, to: words[0])
        case "rename-session" where words.count == 1:
            try renameSession(target, to: words[0])
        case "set-option" where switches.contains("-p") && switches.contains("-u") && words.count == 1:
            try setPaneOption(target, words[0], nil)
        case "set-option" where switches.contains("-p") && words.count == 2:
            try setPaneOption(target, words[0], words[1])
        case "set-option" where switches.contains("-u") && words.count == 1:
            try setOption(target, words[0], nil)
        case "set-option" where words.count == 2:
            try setOption(target, words[0], words[1])
        case "switch-client":
            _ = try run(.switchClient(client: flags["-c"] ?? "", target: target))
        default:
            throw Self.unmodelled(arguments)
        }
        return ""
    }

    /// The fields of a format that a plan asks for, of the Pane at `index` in `panes`.
    private func format(_ format: String, pane index: Int) throws -> String {
        let pane = panes[index]
        let window = windows[try windowOf(pane.windowID)]
        return format.replacingOccurrences(of: "#{session_id}", with: window.sessionID)
            .replacingOccurrences(of: "#{window_id}", with: window.id)
            .replacingOccurrences(of: "#{pane_id}", with: pane.id)
            .replacingOccurrences(of: "#{session_name}", with: window.sessionName)
            .replacingOccurrences(of: "#{window_panes}", with: String(window.paneCount))
    }

    private static func unmodelled(_ arguments: [String]) -> TmuxError {
        failed("the fake tmux does not model: \(arguments.joined(separator: " "))")
    }

    // MARK: The model

    /// The Sessions, oldest first.
    private var sessionsByAge: [String] = []

    private func followListener() {
        if !listening { listenerSession = nil } else if listenerSession == nil { listenerSession = sessionsByAge.last }
    }

    private var sessionIDs: [String] {
        var seen: [String] = []
        for window in windows where !seen.contains(window.sessionID) { seen.append(window.sessionID) }
        return seen
    }

    private var terminalSession: String? {
        ownClientTTY.flatMap { tty in clients.first { $0.tty == tty && !$0.isControl }?.sessionID }
    }

    private func activeWindow(ofSession session: String) -> TmuxWindow? {
        windows.first { $0.sessionID == session && $0.isActive } ?? windows.first { $0.sessionID == session }
    }

    private func newPane(in window: String, index: Int, path: String) -> String {
        let id = "%\(nextPane)"
        nextPane += 1
        var pane = TmuxPane(id: id, windowID: window, index: index, isActive: true, path: path, command: "zsh", agent: "",
                            agentStatus: "", unread: false)
        pane.tty = "/dev/fake\(id.dropFirst())"
        panes.append(pane)
        return id
    }

    private func newWindow(_ target: String, after: Bool, path: String) throws -> String {
        let session: String
        var index: Int
        if after {
            let at = try windowOf(target)
            session = windows[at].sessionID
            index = windows[at].index + 1
            for other in windows.indices where windows[other].sessionID == session && windows[other].index >= index {
                windows[other] = windows[other].copy(index: windows[other].index + 1)
            }
        } else {
            session = try sessionOf(target, as: "window")
            index = (windows.filter { $0.sessionID == session }.map(\.index).max() ?? -1) + 1
        }
        let sibling = windows.first { $0.sessionID == session }
        let window = "@\(nextWindow)"
        nextWindow += 1
        let pane = newPane(in: window, index: 0, path: path)
        var made = TmuxWindow.fixture(id: window, sessionID: session, sessionName: sibling?.sessionName ?? "", index: index,
                                      name: "zsh", path: path, isActive: false, paneCount: 1, sessionPath: path, activePaneID: pane)
        // A read lists the Session's options on each of its Windows, a new one too.
        made.topicID = sibling?.topicID
        made.savedSessionID = sibling?.savedSessionID ?? ""
        windows.append(made)
        let order = sessionIDs
        windows.sort { (order.firstIndex(of: $0.sessionID) ?? 0, $0.index) < (order.firstIndex(of: $1.sessionID) ?? 0, $1.index) }
        tell(.heard)
        return window
    }

    /// The Window becomes its Session's current Window. The one it was before becomes the Session's Last Window
    /// (`window_last_flag`), as `select-window` and `switch-client -t <window>` leave it.
    private func makeCurrent(_ id: String) {
        guard let session = windows.first(where: { $0.id == id })?.sessionID else { return }
        let previous = windows.first { $0.sessionID == session && $0.isActive }?.id
        for other in windows.indices where windows[other].sessionID == session {
            windows[other] = windows[other].copy(isActive: windows[other].id == id)
            if let previous, previous != id { windows[other].isLastWindow = windows[other].id == previous }
        }
        // The Clients on the Session show its current Window.
        for client in clients.indices where clients[client].sessionID == session {
            clients[client] = TmuxClient(tty: clients[client].tty, sessionID: session, windowID: id, pid: clients[client].pid,
                                         isControl: clients[client].isControl, ignoresSize: clients[client].ignoresSize)
        }
    }

    private func selectPane(_ at: Int) {
        let window = panes[at].windowID
        for other in panes.indices where panes[other].windowID == window { panes[other].isActive = other == at }
        let id = panes[at].id
        changeWindow(window) { $0.copy(activePaneID: id) }
        tell(.heard)
        if windows.first(where: { $0.id == window })?.sessionID == terminalSession { tell(.focusChanged(window: window)) }
    }

    private func attach(to target: String, isControl: Bool) throws -> TmuxClient {
        let session = try sessionOf(target)
        guard let window = activeWindow(ofSession: session) else { throw Self.failed("can't find session: \(target)") }
        nextClient += 1
        let client = TmuxClient(tty: isControl ? "" : "/dev/ttys\(900 + nextClient)", sessionID: session, windowID: window.id,
                                pid: 90000 + nextClient, isControl: isControl)
        clients.append(client)
        tell(.heard)
        return client
    }

    private func changeWindow(_ id: String, _ change: (TmuxWindow) -> TmuxWindow) {
        guard let at = windows.firstIndex(where: { $0.id == id }) else { return }
        windows[at] = change(windows[at])
    }

    // tmux's targets, as far as the view commands use them: an id, a Session name with or without `=`, and
    // `<session>:` for a Session's current Window.

    private func pane(_ target: String) throws -> Int {
        if target.hasPrefix("%") {
            guard let at = panes.firstIndex(where: { $0.id == target }) else { throw Self.failed("can't find pane: \(target)") }
            return at
        }
        let window: Int
        if target.hasPrefix("@") || target.contains(":") {
            window = try windowOf(target)
        } else if let session = session(named: target) {
            guard let shown = activeWindow(ofSession: session), let at = windows.firstIndex(of: shown) else {
                throw Self.failed("can't find pane: \(target)")
            }
            window = at
        } else {
            throw Self.failed("can't find pane: \(target)")
        }
        let id = windows[window].id
        guard let at = panes.firstIndex(where: { $0.windowID == id && $0.isActive }) ?? panes.firstIndex(where: { $0.windowID == id }) else {
            throw Self.failed("can't find pane: \(target)")
        }
        return at
    }

    private func windowOf(_ target: String) throws -> Int {
        if target.hasPrefix("@") {
            guard let at = windows.firstIndex(where: { $0.id == target }) else { throw Self.failed("can't find window: \(target)") }
            return at
        }
        if target.hasPrefix("%") {
            guard let pane = panes.first(where: { $0.id == target }), let at = windows.firstIndex(where: { $0.id == pane.windowID }) else {
                throw Self.failed("can't find pane: \(target)")
            }
            return at
        }
        let parts = target.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard let session = session(named: parts[0]) else {
            let name = parts[0].hasPrefix("=") ? String(parts[0].dropFirst()) : parts[0]
            throw Self.failed(parts.count > 1 ? "can't find session: \(name)" : "can't find window: \(name)")
        }
        if parts.count > 1, parts[1].hasPrefix("@") {
            guard let at = windows.firstIndex(where: { $0.sessionID == session && $0.id == parts[1] }) else {
                throw Self.failed("can't find window: \(parts[1])")
            }
            return at
        }
        if parts.count > 1, let index = Int(parts[1]) {
            guard let at = windows.firstIndex(where: { $0.sessionID == session && $0.index == index }) else {
                throw Self.failed("can't find window: \(parts[1])")
            }
            return at
        }
        guard let shown = activeWindow(ofSession: session), let at = windows.firstIndex(of: shown) else {
            throw Self.failed("can't find window: \(target)")
        }
        return at
    }

    private func sessionOf(_ target: String, as kind: String = "session") throws -> String {
        if target.hasPrefix("@") || target.hasPrefix("%") { return windows[try windowOf(target)].sessionID }
        let name = target.hasSuffix(":") ? String(target.dropLast()) : target
        guard let session = session(named: name) else {
            let shown = name.hasPrefix("=") ? String(name.dropFirst()) : name
            throw Self.failed("can't find \(target.hasPrefix("$") || target.hasSuffix(":") ? "session" : kind): \(shown)")
        }
        return session
    }

    private func session(named target: String) -> String? {
        if target.hasPrefix("$") { return windows.first { $0.sessionID == target }?.sessionID }
        let name = target.hasPrefix("=") ? String(target.dropFirst()) : target
        return windows.first { $0.sessionName == name }?.sessionID
    }

    private func tell(_ news: EnvironmentPublisher.News) {
        onNews?(news)
    }

    /// tmux's answer to a command it refuses: exit status 1 and the message on stderr.
    private static func failed(_ message: String) -> TmuxError {
        .failed(status: 1, stderr: message)
    }

    /// `#{pid}:#{start_time}`, as a real server's id is made.
    private static func newServerID() -> String {
        "\(Int.random(in: 10_000...99_999)):\(Int.random(in: 1_700_000_000...1_800_000_000))"
    }
}

extension TmuxWindow {
    /// The Window with the fields that tmux changes, changed.
    func copy(index: Int? = nil, name: String? = nil, sessionName: String? = nil, isActive: Bool? = nil, paneCount: Int? = nil,
              activePaneID: String? = nil, isZoomed: Bool? = nil, hasBell: Bool? = nil, sessionActivity: Int? = nil,
              layout: String? = nil) -> TmuxWindow {
        var window = TmuxWindow.fixture(id: id, sessionID: sessionID, sessionName: sessionName ?? self.sessionName, index: index ?? self.index,
                 name: name ?? self.name,
                 paneTitle: paneTitle, path: path, command: command, isActive: isActive ?? self.isActive,
                 paneCount: paneCount ?? self.paneCount, hasBell: hasBell ?? self.hasBell, sessionActivity: sessionActivity ?? self.sessionActivity, agent: agent,
                 storedBrowser: storedBrowser, openRequests: openRequests, homeDirectory: homeDirectory, hostName: hostName,
                 isRemote: isRemote, sourceID: sourceID, topicID: topicID, savedSessionID: savedSessionID,
                 legacyLockOrder: legacyLockOrder, sessionPath: sessionPath, activePaneID: activePaneID ?? self.activePaneID,
                 startCommand: startCommand, sessionCreated: sessionCreated, layout: layout ?? self.layout,
                 isZoomed: isZoomed ?? self.isZoomed, isLastWindow: isLastWindow, hasAutomaticName: hasAutomaticName)
        window.statusRows = statusRows
        return window
    }
}

extension TmuxPane {
    /// The Pane with Muxify's Unread mark set or cleared.
    func copy(command: String? = nil, unread: Bool? = nil) -> TmuxPane {
        var pane = TmuxPane(id: id, windowID: windowID, index: index, isActive: isActive, title: title, path: path,
                            command: command ?? self.command, agent: agent, agentStatus: agentStatus, unread: unread ?? self.unread)
        pane.agentConversation = agentConversation
        pane.agentTranscript = agentTranscript
        pane.tty = tty
        pane.agentLauncher = agentLauncher
        pane.resumeCommand = resumeCommand
        pane.resumePID = resumePID
        pane.agentAdapter = agentAdapter
        pane.pendingStart = pendingStart
        return pane
    }
}
