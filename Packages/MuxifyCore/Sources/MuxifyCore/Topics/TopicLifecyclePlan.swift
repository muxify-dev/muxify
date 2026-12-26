import Foundation

public struct TopicSettleSession: Identifiable, Codable, Hashable, Sendable {
    /// Raw values are the Settle sheet's titles; the wire uses `kill` and `keep`.
    public enum Disposition: String, CaseIterable, Codable, Sendable {
        case kill = "Kill"
        case keep = "Keep with no Topic"

        public init(from decoder: Decoder) throws {
            switch try decoder.singleValueContainer().decode(String.self) {
            case "kill": self = .kill
            case "keep": self = .keep
            case let value: throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "unknown disposition \(value)"))
            }
        }

        public func encode(to encoder: Encoder) throws {
            var value = encoder.singleValueContainer()
            try value.encode(self == .kill ? "kill" : "keep")
        }
    }

    public let id: String
    public let name: String
    public var disposition: Disposition
    public let worktree: TopicPlan.WorktreeSpec?
    public var removeWorktree = false
    public var reviewedWindows: [String: [String]]? = nil

    private enum CodingKeys: String, CodingKey {
        case id, name, disposition, worktree
        case reviewedWindows = "reviewed_windows"
        case removeWorktree = "remove_worktree"
    }

    public static func choices(topic: TopicRecord, snapshot: TmuxSnapshot, sessionPaths: [SessionPath],
                        mergedWorktrees: Set<Folder> = []) -> [TopicSettleSession] {
        var seen: Set<String> = []
        return snapshot.windows.filter { $0.topicID == topic.id && seen.insert($0.sessionID).inserted }.map { window in
            let remembered = topic.session(of: window)
            let worktree = remembered?["worktree_path"]?.string.flatMap { path -> TopicPlan.WorktreeSpec? in
                guard mergedWorktrees.contains(.local(path)), let branch = remembered?["branch"]?.string,
                      let repository = remembered?["repository_path"]?.string else { return nil }
                return .init(repositoryPath: repository, path: path, branch: branch)
            }
            return Self(id: window.sessionID, name: window.sessionName, disposition: .kill,
                        worktree: worktree, reviewedWindows: windows(in: window.sessionID, snapshot: snapshot))
        }
    }

    static func windows(in sessionID: String, snapshot: TmuxSnapshot) -> [String: [String]] {
        Dictionary(uniqueKeysWithValues: snapshot.windows.filter { $0.sessionID == sessionID }.map { window in
            (window.id, snapshot.panes.filter { $0.windowID == window.id }.map(\.id).sorted())
        })
    }
}

struct TopicSettlePlan {
    public let edit: TopicEdit

    public init(topic: TopicRecord, snapshot: TmuxSnapshot, sessionPaths: [SessionPath], choices: [TopicSettleSession],
         mergedWorktrees: Set<Folder> = [], now: Date = Date(), order: SessionOrder = .oldestFirst) {
        var record = topic.remembering(snapshot, order: order) ?? topic
        record.settledAt = ISO8601DateFormatter().string(from: now)
        // The Note says where the work stopped. Settled work is done, so a Reopened Topic starts without one.
        record.note = nil
        let defaults = TopicSettleSession.choices(topic: record, snapshot: snapshot, sessionPaths: sessionPaths,
                                                 mergedWorktrees: mergedWorktrees)
        var commands: [TopicPlan.Command] = []
        var taken = Set(snapshot.windows.map(\.sessionName))
        // A Session the request does not name is kept: only an explicit choice stops it, as from a URL with no choices.
        for session in defaults {
            switch choices.first(where: { $0.id == session.id })?.disposition ?? .keep {
            case .kill: commands.append(.tmux(["kill-session", "-t", session.id]))
            case .keep:
                if let window = snapshot.windows.first(where: { $0.sessionID == session.id }) {
                    commands += record.detachedCommands(for: window, sessionPaths: sessionPaths, taken: &taken)
                }
            }
        }
        let windows = snapshot.windows.map { window in
            (sessionID: window.sessionID, folders: window.folders + snapshot.panes.filter { $0.windowID == window.id }.map { Folder.local($0.path) })
        }
        var removedWorktrees: Set<Folder> = []
        for session in defaults {
            guard let choice = choices.first(where: { $0.id == session.id }), choice.disposition == .kill,
                  choice.removeWorktree, let worktree = session.worktree else { continue }
            let keptWindows = windows.filter { window in
                let member = defaults.first { $0.id == window.sessionID }
                let disposition = member.flatMap { member in choices.first { $0.id == member.id }?.disposition ?? .keep }
                return member == nil || disposition == .keep
            }
            let folder = Folder.local(worktree.path)
            guard !keptWindows.contains(where: { $0.folders.contains(where: folder.contains) }) else { continue }
            guard removedWorktrees.insert(folder).inserted else { continue }
            commands.append(.removeMergedWorktree(worktree))
        }
        edit = TopicEdit(record: record, commands: commands, selection: .unchanged)
    }
}

/// What Reopen or Start Fresh creates for a Dormant or Settled Topic. The app shows it before the user
/// chooses, and `TopicReopenPlan` turns the same value into tmux commands, so the two cannot disagree.
public struct TopicReopening: Hashable {
    public enum Choice: Hashable, Sendable {
        /// The remembered Windows, their Tabs and their Agents.
        case reopen
        /// One shell Window in each remembered Session.
        case startFresh
    }

    public struct Session: Hashable {
        public let id: String
        public let repositoryPath: String?
        public let baseName: String
        public let name: String
        public let directory: String
        public let branch: String?
        /// The Worktree that Reopen makes again for this Session, when its folder is gone or holds something else.
        /// `directory` is already inside it. Nil when the Session needs none.
        public let remade: TopicPlan.RemadeWorktree?
        public let windows: [Window]
    }

    public struct Window: Hashable {
        public let name: String
        /// tmux or Muxify chose the name, so the Window can follow the title of its Agent again.
        public var hasAutomaticName = false
        public let directory: String
        public let browser: StoredBrowser
        /// tmux `#{window_layout}`, nil for a Window with one Pane or a record from before Panes were remembered.
        public let layout: String?
        /// In tmux order, at least one.
        public let panes: [Pane]

        public var agents: [AgentResume] {
            panes.compactMap { if case .agent(let agent) = $0.start { return agent }; return nil }
        }
    }

    public struct Pane: Hashable {
        public enum Start: Hashable {
            case shell
            /// The Agent's resume command runs.
            case agent(AgentResume)
            /// The Resume Command that the program wrote on its Pane runs.
            case resume(String)
            /// The program's command line is typed at the shell's prompt, and the user presses ↩ to run it.
            case typed(String)
        }

        public let directory: String
        public let isActive: Bool
        public let start: Start
    }

    public struct AgentResume: Hashable {
        public let kind: AgentKind
        public let conversation: String
        /// The command that started the Agent, such as `claude-personal`. Nil when the Agent ran as itself.
        public var launcher: String? = nil
    }

    /// Nil when the Topic remembers no Session, so nothing is created.
    public let slug: String?
    public let sessions: [Session]

    public init(topic: TopicRecord, records: [TopicRecord], windows: [TmuxWindow], sessionPaths: [SessionPath],
                folders: WorktreeFolders, choice: Choice) throws {
        guard !topic.sessions.isEmpty else {
            slug = nil
            sessions = []
            return
        }
        let slug = topic.slug ?? TopicNaming.slug(title: topic.title ?? "", records: records, excludingTopicID: topic.id)
        self.slug = slug
        let liveNames = Set(windows.map(\.sessionName))
        var taken = liveNames.union(topic.sessions.compactMap { $0["name"]?.string })
        var identities = Set(windows.map(\.sessionRecordID))
        var remade: [String: TopicPlan.RemadeWorktree] = [:]
        var claimed: Set<String> = []
        sessions = try topic.sessions.map { remembered in
            let worktree = try Self.remade(remembered, folders: folders, made: &remade, claimed: &claimed)
            let session = Self.relinked(remembered, to: worktree)
            guard let savedID = session["id"]?.string, !savedID.isEmpty, let savedName = session["name"]?.string,
                  let directory = session["directory"]?.string, !directory.isEmpty else { throw TopicEditFailure.invalidSessionPath }
            // Keep leaves the original alive. A recreated Session must not alias its identity.
            let id = identities.contains(savedID) ? UUID().uuidString.lowercased() : savedID
            identities.insert(id)
            try SessionNaming.validate(savedName)
            let name = liveNames.contains(savedName)
                ? SessionNaming.available(SessionNaming.base(of: savedName, topic: topic),
                    topic: savedName.hasSuffix("/" + slug) ? slug : nil, taken: taken)
                : savedName
            taken.insert(name)
            let branch = session["branch"]?.string.flatMap { $0.isEmpty ? nil : $0 }
            return Session(id: id, repositoryPath: session["repository_path"]?.string, baseName: SessionNaming.base(of: name, topic: topic), name: name, directory: directory, branch: branch,
                           remade: worktree,
                           windows: Self.windows(of: session, directory: directory, choice: choice))
        }
    }

    /// The Windows that `choice` creates for one Remembered Session: its remembered ones for Reopen, one shell Window in
    /// `directory` for Start Fresh or when it remembers none.
    static func windows(of session: JSONValue, directory: String, choice: Choice) -> [Window] {
        let saved = session["windows"]?.array ?? []
        guard choice == .reopen, !saved.isEmpty else {
            return [Window(name: "shell", hasAutomaticName: true, directory: directory, browser: StoredBrowser(), layout: nil,
                           panes: [Pane(directory: directory, isActive: true, start: .shell)])]
        }
        return saved.map { window($0, directory: directory) }
    }

    private static func remade(_ session: JSONValue, folders: WorktreeFolders, made: inout [String: TopicPlan.RemadeWorktree],
                               claimed: inout Set<String>) throws -> TopicPlan.RemadeWorktree? {
        guard let path = session["worktree_path"]?.string, let repository = session["repository_path"]?.string else { return nil }
        if let shared = made[path] { return shared }
        let branch = session["branch"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        var target = path
        switch folders.at(path) {
        case .missing:
            break
        case .checkout(let current):
            guard let branch, current != branch, TopicWorktrees.isCreated(session) else { return nil }
            target = free(after: path, folders: folders, claimed: claimed)
        case .other:
            guard TopicWorktrees.isCreated(session) else { return nil }
            target = free(after: path, folders: folders, claimed: claimed)
        }
        guard let branch else { throw TopicEditFailure.invalidSessionPath }
        claimed.insert(target)
        let worktree = TopicPlan.RemadeWorktree(
            spec: .init(repositoryPath: repository, path: target, branch: branch), base: session[TopicWorktrees.baseKey]?.string,
            recordID: session[TopicWorktrees.idKey]?.string ?? UUID().uuidString.lowercased(), movedFrom: target == path ? nil : path)
        made[path] = worktree
        return worktree
    }

    private static func free(after path: String, folders: WorktreeFolders, claimed: Set<String>) -> String {
        var number = 2
        while folders.at(path + "-\(number)") != .missing || claimed.contains(path + "-\(number)") { number += 1 }
        return path + "-\(number)"
    }

    static func relinked(_ session: JSONValue, to worktree: TopicPlan.RemadeWorktree?) -> JSONValue {
        guard let worktree, var fields = session.object else { return session }
        fields[TopicWorktrees.idKey] = .string(worktree.recordID)
        guard let old = worktree.movedFrom else { return .object(fields) }
        let new = worktree.spec.path
        // tmux reports real paths, so a Window's folder is compared with the old Worktree by its real path.
        let oldReal = Folder.local(old).real
        func moved(_ value: JSONValue?) -> JSONValue? {
            guard let path = value?.string else { return value }
            let real = Folder.local(path).real
            if real == oldReal { return .string(new) }
            return real.hasPrefix(oldReal + "/") ? .string(new + real.dropFirst(oldReal.count)) : value
        }
        for key in ["worktree_path", "directory"] { fields[key] = moved(fields[key]) }
        fields["windows"] = fields["windows"].map { windows in
            .array((windows.array ?? []).map { window in
                guard var window = window.object else { return window }
                window["directory"] = moved(window["directory"])
                window["panes"] = window["panes"].map { panes in
                    .array((panes.array ?? []).map { pane in
                        guard var pane = pane.object else { return pane }
                        pane["directory"] = moved(pane["directory"])
                        return .object(pane)
                    })
                }
                return .object(window)
            })
        }
        return .object(fields)
    }

    static func window(_ window: JSONValue, directory: String) -> Window {
        let tabs = window["browser_tabs"]?.array?.compactMap(\.string) ?? []
        let active: Int
        if case .integer(let value)? = window["browser_active_tab"] { active = Int(value) } else { active = 0 }
        let browserOpen: Bool
        if case .bool(let value)? = window["browser_open"] { browserOpen = value } else { browserOpen = !tabs.isEmpty }
        let terminalOpen: Bool
        if case .bool(let value)? = window["terminal_open"] { terminalOpen = value } else { terminalOpen = true }
        let shown: PanelLayout.Shown = !browserOpen ? .terminal : terminalOpen ? .both : .browser
        let windowDirectory = window["directory"]?.string ?? directory
        // A record from before Panes were remembered has one Pane, with the Window's folder and Agent.
        let panes = (window["panes"]?.array).flatMap { $0.isEmpty ? nil : $0.map { Self.pane($0, directory: windowDirectory) } }
            ?? [Pane(directory: windowDirectory, isActive: true, start: agent(window).map(Pane.Start.agent) ?? .shell)]
        let layout = window["layout"]?.string
        return Window(name: window["name"]?.string ?? "shell", hasAutomaticName: window["automatic_name"] == .bool(true), directory: windowDirectory,
                      browser: StoredBrowser(tabURLs: tabs, activeTab: active, layout: PanelLayout(shown: shown)),
                      layout: panes.count > 1 && layout?.isEmpty == false ? layout : nil, panes: panes)
    }

    private static func pane(_ pane: JSONValue, directory: String) -> Pane {
        let start: Pane.Start
        if let resume = line(pane, "resume_command") {
            start = .resume(resume)
        } else if let agent = agent(pane) {
            start = .agent(agent)
        } else if let command = line(pane, "command") {
            start = .typed(command)
        } else {
            start = .shell
        }
        let isActive: Bool
        if case .bool(true)? = pane["active"] { isActive = true } else { isActive = false }
        return Pane(directory: pane["directory"]?.string ?? directory, isActive: isActive, start: start)
    }

    private static func agent(_ fields: JSONValue) -> AgentResume? {
        guard let kind = fields["agent"]?.string.flatMap(AgentKind.init(rawValue:)),
              let conversation = fields["agent_conversation"]?.string, !conversation.isEmpty else { return nil }
        return AgentResume(kind: kind, conversation: conversation, launcher: line(fields, "agent_launcher"))
    }

    /// A saved value that Reopen types into a shell: one line, so it cannot press ↩ or send other keys by itself.
    private static func line(_ fields: JSONValue, _ key: String) -> String? {
        fields[key]?.string.flatMap { !$0.isEmpty && $0.rangeOfCharacter(from: .controlCharacters) == nil ? $0 : nil }
    }
}

struct TopicReopenPlan {
    public let edit: TopicEdit

    public init(topic: TopicRecord, records: [TopicRecord], windows: [TmuxWindow], sessionPaths: [SessionPath],
         folders: WorktreeFolders, remakesWorktrees: Bool, choice: TopicReopening.Choice = .reopen) throws {
        guard !windows.contains(where: { $0.topicID == topic.id }) else { throw TopicEditFailure.destinationUnavailable }
        let reopening = try TopicReopening(topic: topic, records: records, windows: windows, sessionPaths: sessionPaths,
                                           folders: folders, choice: choice)
        guard let slug = reopening.slug, let home = reopening.sessions.first else {
            var reopened: TopicRecord?
            if topic.settledAt != nil {
                var record = topic
                record.settledAt = nil
                reopened = record
            }
            edit = TopicEdit(record: nil, commands: [], selection: .emptyTopic(topic.id), completion: reopened.map(TopicEdit.Completion.save))
            return
        }
        var commands: [TopicPlan.Command] = []
        var remade: [TopicPlan.RemadeWorktree] = []
        for session in reopening.sessions {
            if let worktree = session.remade, !remade.contains(worktree) {
                remade.append(worktree)
                commands.append(.restoreWorktree(worktree))
            }
            commands += Self.creating(session.name, in: session.directory, windows: session.windows,
                                      options: [("@muxify_topic", topic.id), ("@muxify_session_id", session.id)])
        }
        guard remade.isEmpty || remakesWorktrees else { throw TopicRequestError.worktreesNotRemade(remade) }
        var reopened = topic
        reopened.slug = slug
        reopened.settledAt = nil
        for (index, session) in reopening.sessions.enumerated() {
            guard var fields = TopicReopening.relinked(reopened.sessions[index], to: session.remade).object else { continue }
            fields["id"] = .string(session.id)
            fields["name"] = .string(session.name)
            fields["base_name"] = .string(session.baseName)
            reopened.sessions[index] = .object(fields)
        }
        edit = TopicEdit(record: topic, commands: commands, selection: .sessionName(home.name), completion: .save(reopened))
    }
}

extension TopicReopenPlan {
    /// The commands that create the Session `name` in `directory` again with `windows`, each with its Browser and its
    /// Panes, and set the Session `options` on it as soon as it exists.
    static func creating(_ name: String, in directory: String, windows: [TopicReopening.Window],
                         options: [(name: String, value: String)]) -> [TopicPlan.Command] {
        var commands: [TopicPlan.Command] = []
        let target = "=" + name + ":"
        let windowTarget = target + "$"
        for (index, window) in windows.enumerated() {
            let first = window.panes[0].directory
            if index == 0 {
                commands.append(.reopenSession(name: name, directory: directory, windowName: window.name))
                commands += options.map { .tmux(["set-option", "-t", target, $0.name, $0.value]) }
                if first != directory {
                    commands.append(.tmux(["respawn-window", "-k", "-t", windowTarget, "-c", first]))
                }
            } else {
                commands.append(.tmux(["new-window", "-d", "-a", "-t", windowTarget, "-c", first, "-n", window.name]))
            }
            if window.hasAutomaticName {
                commands.append(.tmux(["set-option", "-w", "-t", windowTarget, Tmux.automaticNameOption, window.name]))
            }
            commands.append(.tmux(window.browser.setOptionArgs(windowID: windowTarget)))
            commands += panes(of: window, target: windowTarget)
        }
        return commands
    }

    /// The Window's first Pane exists. Each split puts the new Pane last and makes it active, so after the splits a
    /// `.+N` target, N Panes on from the active one with wrap, reaches each Pane whatever `pane-base-index` is. The
    /// layout comes last: a layout from a newer tmux also names its active Pane, and `select-layout` makes it active.
    /// The Window is tiled before each split, so a small detached Window has room for the next Pane.
    static func panes(of window: TopicReopening.Window, target: String) -> [TopicPlan.Command] {
        var commands: [TopicPlan.Command] = []
        for (position, pane) in window.panes.enumerated().dropFirst() {
            if position > 1 { commands.append(.tmux(["select-layout", "-t", target, "tiled"])) }
            commands.append(.tmux(["split-window", "-t", target, "-c", pane.directory]))
        }
        let last = window.panes.count - 1
        let paneTarget = { (position: Int) in position == last ? target : target + ".+" + String(position + 1) }
        // A command that runs waits on its Pane until the App Window's Terminal shows the Window (ADR 0136): a program
        // that asks tmux which terminal shows it, as Claude Code does once at its start, gets no answer from a detached
        // Window.
        // The Agent's kind waits with the command, so the start that the App Window types records it then (`AgentStart`).
        let waits = { (position: Int, kind: AgentKind?, command: String) in
            TopicPlan.Command.tmux(["set-option", "-p", "-t", paneTarget(position), Tmux.pendingStartOption,
                                    AgentStart.pending(kind, command: command)])
        }
        for (position, pane) in window.panes.enumerated() {
            switch pane.start {
            case .shell:
                break
            case .agent(let agent):
                commands.append(waits(position, agent.kind.isBuiltIn ? agent.kind : nil,
                                      agent.kind.resumeCommand(conversation: agent.conversation, launcher: agent.launcher)))
            case .resume(let command):
                commands.append(waits(position, AgentStart.kind(starting: command), command))
            case .typed(let command):
                commands.append(.sendKeys(target: paneTarget(position), keys: [command], literal: true))
            }
        }
        if let active = window.panes.firstIndex(where: \.isActive), active != last {
            commands.append(.tmux(["select-pane", "-t", paneTarget(active)]))
        }
        if last > 0 { commands.append(.tmux(["select-layout", "-t", target, window.layout ?? "tiled"])) }
        return commands
    }
}

extension TopicReopening.Session {
    /// The Session that Reopen or Start Fresh creates for a Dormant Board Session, which the app shows before the user
    /// chooses: its remembered name, +2 when a live Session has it, in its folder, with the Windows that `choice` gives. A
    /// Board Session has no Topic, so it makes no Worktree again.
    public init(boardSession: BoardSession, windows: [TmuxWindow], choice: TopicReopening.Choice) throws {
        guard let directory = boardSession.session["directory"]?.string, !directory.isEmpty else { throw TopicEditFailure.invalidSessionPath }
        try SessionNaming.validate(boardSession.name)
        let name = SessionNaming.available(boardSession.name, taken: Set(windows.map(\.sessionName)))
        self.init(id: boardSession.id, repositoryPath: nil, baseName: name, name: name, directory: directory, branch: nil, remade: nil,
                  windows: TopicReopening.windows(of: boardSession.session, directory: directory, choice: choice))
    }
}

/// What Reopen or Start Fresh creates for a Dormant Board Session: the Session of `TopicReopening.Session(boardSession:)`,
/// pointing at its row with `@muxify_session_id`. Reopen of a live Board Session only shows it. Start Fresh of a live
/// one fails, as it does for a live Topic.
struct BoardSessionReopenPlan {
    let edit: TopicEdit

    init(boardSession: BoardSession, records: [TopicRecord], windows: [TmuxWindow], choice: TopicReopening.Choice = .reopen) throws {
        if let live = boardSession.windows(in: windows, open: records.openTopicIDs).first {
            guard choice == .reopen else { throw TopicRequestError.boardSessionLive(boardSession.id) }
            edit = TopicEdit(record: nil, commands: [], selection: .sessionID(live.sessionID))
            return
        }
        let session = try TopicReopening.Session(boardSession: boardSession, windows: windows, choice: choice)
        edit = TopicEdit(record: nil, commands: TopicReopenPlan.creating(session.name, in: session.directory, windows: session.windows,
                                                                         options: [("@muxify_session_id", boardSession.id)]),
                         selection: .sessionName(session.name))
    }
}

extension AgentKind {
    /// The shell line that resumes `conversation`, run by `launcher`, such as a wrapper `claude-personal`, in place of
    /// the Agent's own command. The launcher keeps its arguments, so a wrapper must pass its own on to the Agent.
    public func resumeCommand(conversation: String, launcher: String? = nil) -> String {
        let program = launcher.map(Self.shellWord) ?? rawValue
        let argument = Self.quoted(conversation)
        switch self {
        case .claude: return program + " --resume " + argument
        case .codex: return program + " resume " + argument
        case .opencode: return program + " --session " + argument
        case .pi: return program + " --session " + argument
        case .named: return program
        }
    }

    private static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// A plain name such as `claude-personal` or `~/bin/claude` stays as it is, so the shell still finds it on `PATH`
    /// and expands `~`. Anything else is quoted, so a Launcher cannot add shell syntax to the line.
    private static func shellWord(_ text: String) -> String {
        let plain = text.range(of: #"^~?[A-Za-z0-9_./+-]+$"#, options: .regularExpression) != nil
        return plain ? text : quoted(text)
    }
}
