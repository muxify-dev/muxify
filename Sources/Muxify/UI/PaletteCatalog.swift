import Foundation
import MuxifyCore

/// What a Command Palette row acts on. Its row's kind picks the icon.
struct PaletteItem: Equatable {
    enum Ref: Equatable {
        /// Nil `window`: Dormant or Settled, so ↩ shows the Topic's Reopen choice.
        case topic(id: String, window: TmuxWindow?)
        /// A Dormant Board Session, by its id: ↩ creates its Session again.
        case boardSession(id: String)
        case session(SessionGroup)
        case sessionPath(OpenDirectory)
        case window(TmuxWindow)
        case agent(Agent)
        case choice(PaletteChoice)
        case command(PaletteCommand)
    }

    let ref: Ref
    /// What Copy Path copies; empty for a Topic.
    var path = ""
    /// What Copy tmux Target copies: a Session name, `session:index`, or a Pane ID.
    var target: String?
    /// A `Resources/Logos` name, for Windows and Agents.
    var logo: String?
    /// An SF Symbol, for a row that is not a tmux thing, such as a Tab.
    var systemImage: String?
    /// An Agent's Status, which its row shows as text.
    var status: AgentStatus?
    var mark: CardMark?
    /// Another shown Environment that has it; nil for the Active one.
    var machine: String?
}

enum MoveDestination: Hashable {
    case topic(id: String)
    case noTopic
    case session(id: String)
    case newSession(topic: String?)
    /// An empty title makes an Untitled Topic.
    case newTopic(title: String)
    case newWindow(title: String)
}

/// What the Command Palettes of an App Window search, as sections for the ranker: one for each Source, with
/// the topics Source's Settled section after all of them.
struct PaletteCatalog {
    /// The Active Environment's.
    var machine: PaletteMachine
    /// Every shown Environment, in the Environment menu's order, for the rows of the topics and sessions Sources.
    /// Empty stands for `machine` alone.
    var shown: [PaletteMachine] = []
    /// The machine whose folders win in the sessions Source (ADR 0151).
    var target: String?
    var selectedWindowID: String?
    var board: BoardModel? = nil
    var lastWindowByGroup: [TopicGroupID: String] = [:]
    /// The time the rows' ages and the ranking count from.
    var now: Date
    var commands: [PaletteCommand] = []
    var commandShortcuts: [PaletteCommand: String] = [:]
    var commandSummaries: [PaletteCommand: String] = [:]
    /// When each Command last ran, for the `visit` tiebreak.
    var commandRuns: [PaletteCommand: Date] = [:]
    /// The Agent mark of each Agent, by Pane ID.
    var agentMarks: [String: AgentMark] = [:]

    /// Whether the topics Source has rows, of any shown Environment.
    var offersTopics: Bool { board?.topicsEnabled == true || shown.contains { $0.offersTopics && !isActive($0) } }

    private func isActive(_ other: PaletteMachine) -> Bool { other.environment.name == machine.environment.name }

    func list(_ sources: [PaletteSource], query: String, rules: PickRules,
              order: PaletteOrder = .grouped, goTo: GoToMachines? = nil) -> PickList<PaletteItem> {
        (goTo ?? self.goTo).list(sources, query: query, rules: rules, order: order, payload: goToItem) { otherSections($0, among: sources) }
    }

    func sections(_ sources: [PaletteSource], ranksSetAside: Bool = false) -> [PickSectionInput<PaletteItem>] {
        goTo.sections(sources, ranksSetAside: ranksSetAside, rules: .standard, payload: goToItem) { otherSections($0, among: sources) }
    }

    /// The machines that the list joins. It builds the Board of each, so a caller that needs it twice keeps it.
    var goTo: GoToMachines {
        let machines = shown.isEmpty ? [machine] : shown
        return GoToMachines(parts: machines.map { other in
            GoToMachines.Part(machine: other.environment.name, shownName: other.environment.isLocal ? nil : other.environment.name,
                              canStart: other.startRefusal == nil, input: isActive(other) ? activeGoTo : other.goTo(now: now))
        }, target: target ?? machine.environment.name, active: machine.environment.name)
    }

    private var activeGoTo: GoToInput {
        GoToInput(board: board?.topicsEnabled == true ? board?.board : nil, records: machine.records, windows: machine.windows, sessionPaths: machine.sessionPaths,
                  sessionMarks: board?.sessionMarks ?? [:], visits: machine.visits.times,
                  current: selectedWindowID.map(GoToLocation.window) ?? board?.activeTopic.map(GoToLocation.page),
                  home: machine.homeDirectory, now: now)
    }

    private func otherSections(_ source: PaletteSource, among sources: [PaletteSource]) -> [PickSectionInput<PaletteItem>] {
        switch source {
        case .commands:
            let shown = Set(commands)
            return [PickSectionInput(id: "commands", title: "Commands", rule: .ranked(showsWhenEmpty: true),
                                     candidates: commands.map { command in
                let aliases = command.partner.flatMap { shown.contains($0) ? nil : [SearchField.alias($0.rawValue)] } ?? []
                return PickCandidate(id: "command-" + command.rawValue, kind: .command, title: command.rawValue, fields: aliases,
                                     note: commandSummaries[command], trailing: commandShortcuts[command] ?? "", lastVisit: commandRuns[command],
                                     pick: .available(PaletteItem(ref: .command(command))))
            }, shorterTitleFirst: false)]
        case .windows:
            let hidden = sources.contains(.agents) ? Set(machine.agents.map(\.windowID)) : []
            return [PickSectionInput(id: "windows", title: "Windows", rule: .ranked(showsWhenEmpty: sources == [.windows]),
                                     candidates: machine.windows.filter { !hidden.contains($0.id) }.map(windowCandidate))]
        case .agents:
            return [PickSectionInput(id: "agents", title: "Agents", rule: .ranked(showsWhenEmpty: true), candidates: agentCandidates)]
        case .topics, .sessions:
            return []
        }
    }

    private var goToItem: (MachineTarget) -> PaletteItem {
        let active = activeItem
        let others = Dictionary(shown.filter { !isActive($0) }.map { ($0.environment.name, item(on: $0)) }, uniquingKeysWith: { first, _ in first })
        return { row in others[row.machine]?(row.target) ?? active(row.target) }
    }

    /// The items of another machine's rows. ↩ is their one action, and the visit finds the Window there, so a live
    /// Topic holds any Window of its own.
    private func item(on other: PaletteMachine) -> (GoToTarget) -> PaletteItem {
        let topics = Dictionary(other.windows.compactMap { window in window.topicID.map { ($0, window) } }, uniquingKeysWith: { first, _ in first })
        let sessions = Dictionary(grouping: other.windows, by: \.sessionID)
        return { target in
            let ref: PaletteItem.Ref = switch target {
            case .topic(let id, _): .topic(id: id, window: topics[id])
            case .settled(let id): .topic(id: id, window: nil)
            case .boardSession(let id): .boardSession(id: id)
            case .session(let id, let name): .session(SessionGroup(id: id, name: name, windows: sessions[id] ?? []))
            case .sessionPath(let directory, let name): .sessionPath(OpenDirectory(directory: other.folders.folder(directory), name: name))
            }
            return PaletteItem(ref: ref, machine: other.environment.name)
        }
    }

    private var activeItem: (GoToTarget) -> PaletteItem {
        let rows = Dictionary((board?.rows ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let sessions = Dictionary(grouping: machine.windows, by: \.sessionID)
        let directories = Dictionary(SessionChoice.launches(in: machine.sessionPaths).map { ($0.directory.path, $0.directory) }, uniquingKeysWith: { first, _ in first })
        return { target in
            switch target {
            case .topic(let id, _):
                let window = rows[.topic(id)].flatMap { EntryWindow.of($0, lastWindowByGroup: lastWindowByGroup, visits: machine.visits) }
                return PaletteItem(ref: .topic(id: id, window: window))
            case .settled(let id):
                return PaletteItem(ref: .topic(id: id, window: nil))
            case .boardSession(let id):
                return PaletteItem(ref: .boardSession(id: id))
            case .session(let id, let name):
                let members = sessions[id] ?? []
                return PaletteItem(ref: .session(SessionGroup(id: id, name: name, windows: members)), path: EntryWindow.folder(ofSession: members),
                                   target: name)
            case .sessionPath(let directory, let name):
                return PaletteItem(ref: .sessionPath(OpenDirectory(directory: directories[directory] ?? machine.folders.folder(directory), name: name)),
                                   path: directory)
            }
        }
    }

    private func age(_ key: VisitKey) -> String? {
        machine.visits.last(key).map { VisitAge.short(since: $0, now: now) }
    }

    private func topicFields(_ row: BoardModel.Row, type: String) -> [SearchField] {
        [.typeWord(type)] + row.sessions.map { .label($0.baseName) }
    }

    // MARK: Sessions and SessionPaths

    /// The ids of the Topic records that are not Settled. A Session in one of them is a Topic Session.
    var openTopicIDs: Set<String> { Set(machine.records.filter { $0.settledAt == nil }.map(\.id)) }

    private func sessionKind(_ window: TmuxWindow, open: Set<String>) -> RowKind {
        window.topicID.map(open.contains) == true ? .topicSession : .session
    }

    /// Running Sessions and launch folders share one rank in Add a Session.
    func addSessionList(topic: String, query: String, rows: [SessionPathRow], rules: PickRules) -> PickList<PaletteItem> {
        var seen: Set<String> = []
        let open = openTopicIDs
        let sessions = machine.windows.filter { $0.topicID != topic && seen.insert($0.sessionID).inserted }.map { window in
            return PickCandidate(id: "running-" + window.sessionID, kind: sessionKind(window, open: open), symbol: "■", title: window.sessionName,
                fields: [.detail(window.sessionPath)],
                lastVisit: machine.visits.last(.session(name: window.sessionName)), activity: window.sessionActivity,
                pick: .available(PaletteItem(ref: .choice(.session(window.sessionID)))))
        }
        let paths = rows.map { row in
            let note = SessionPathRow(choice: row.choice, alsoIn: row.alsoIn.filter { $0.id != topic }).note
            return PickCandidate(id: row.id, kind: row.choice.isWorktree ? .worktree : .sessionPath, symbol: "□", title: row.choice.displayName,
                fields: [.detail(row.choice.directory.path)] + row.choice.nameFields, note: note,
                lastVisit: machine.visits.last(.directory(row.choice.directory.real)),
                pick: .available(PaletteItem(ref: .choice(.sessionPath(row.choice)))))
        }
        return FuzzyRanker.list([PickSectionInput(id: "add-session", rule: .ranked(showsWhenEmpty: true), candidates: sessions + paths)]
                                + newFolderSections(query: query), query: FuzzyQuery(query), rules: rules)
    }

    /// The ＋ New Folder row of Add a Session and Start a Session…: last, whatever the query matches, so ↩ on a match
    /// never makes a folder. It needs a typed name, a place to make it and an Environment that makes folders.
    private func newFolderSections(query: String) -> [PickSectionInput<PaletteItem>] {
        let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard machine.features.contains(.newFolder), !machine.sessionPathParents.isEmpty, !name.isEmpty else { return [] }
        let pick: Pick<PaletteItem> = NewSessionPath.refusal(name: name).map { .blocked(reason: $0.message) }
            ?? .available(PaletteItem(ref: .choice(.newFolder(name: name))))
        return [PickSectionInput(id: "new-folder", rule: .fixed, candidates: [
            PickCandidate(id: "new-folder", kind: .sessionPath, symbol: "＋", title: "New Folder", note: "“" + name + "”", pick: pick)])]
    }

    /// The parents of the New Folder step. The newest visit to a SessionPath inside a parent ranks it first, then
    /// Config order, which the sort keeps. A parent where the name cannot be made is blocked with the reason.
    func newFolderParentList(_ name: String, query: String, rules: PickRules) -> PickList<PaletteItem> {
        let roots = machine.config.sessionRoots
        let rows = machine.sessionPathParents.map { parent in
            let inside = machine.sessionPaths.filter { parent.folder.contains($0.folder) && $0.folder != parent.folder }
            let lastVisit = inside.compactMap { machine.visits.last(.directory($0.folder.real)) }.max()
            let path = Paths.tildify(parent.folder.path + "/" + name, home: machine.homeDirectory)
            let title = (parent.folder.path as NSString).lastPathComponent
            switch NewSessionPath.plan(name: name, in: parent, roots: roots, sessionPaths: machine.sessionPaths) {
            case .failure(let refusal):
                return PickCandidate<PaletteItem>(id: "parent:" + parent.folder.path, kind: .sessionPath, symbol: "□", title: title,
                                                  fields: [.detail(path)], lastVisit: lastVisit, pick: .blocked(reason: refusal.message))
            case .success(let plan):
                let note = plan.existing != nil ? "Exists" : plan.name == name ? nil : "Session " + plan.name
                return PickCandidate(id: "parent:" + parent.folder.path, kind: .sessionPath, symbol: "□", title: title,
                                     fields: [.detail(path)], note: note, lastVisit: lastVisit,
                                     pick: .available(PaletteItem(ref: .choice(.newFolderParent(parent)), path: parent.folder.path)))
            }
        }
        return FuzzyRanker.list([PickSectionInput(id: "new-folder-parents", rule: .ranked(showsWhenEmpty: true), candidates: rows,
                                                  shorterTitleFirst: false)], query: FuzzyQuery(query), rules: rules)
    }

    /// The folders of the open Topic `topic`, one for each live Session, in card order.
    private func topicFolders(_ topic: String) -> [Folder] {
        let live = board?.rows.first { $0.id == .topic(topic) }?.sessions.compactMap { $0.windows.first?.sessionPath }
            ?? machine.windows.filter { $0.topicID == topic }.map(\.sessionPath)
        var seen: Set<String> = []
        return live.map(machine.folders.folder).filter { seen.insert($0.real).inserted }
    }

    /// New Window in…: where a Window of the Topic can open, one row for each folder. With no query the rows come in
    /// tiers: the folders of the Topic in card order, the other checkouts of its repositories, the other Session Paths,
    /// and the home folder. With a query the score ranks them all, and a folder of the Topic wins a tie (ADR 0128).
    func newWindowInList(topic: String, query: String, rows: [SessionPathRow], rules: PickRules) -> PickList<PaletteItem> {
        let own = topicFolders(topic)
        let ownReal = Set(own.map(\.real))
        let home = machine.folders.folder(machine.homeDirectory)
        func row(_ choice: SessionChoice, note: String?, inTopic: Bool) -> PickCandidate<PaletteItem> {
            PickCandidate(id: choice.id, kind: choice.isWorktree ? .worktree : .sessionPath, symbol: "□", title: choice.displayName,
                fields: [.detail(choice.directory.path)] + choice.nameFields, note: note,
                lastVisit: machine.visits.last(.directory(choice.directory.real)), isSetAside: !inTopic,
                pick: .available(PaletteItem(ref: .choice(.sessionPath(choice)))))
        }
        func folderRow(_ folder: Folder, title: String, inTopic: Bool) -> PickCandidate<PaletteItem> {
            PickCandidate(id: folder.real, kind: .sessionPath, symbol: "□", title: title, fields: [.detail(folder.path)],
                lastVisit: machine.visits.last(.directory(folder.real)), isSetAside: !inTopic,
                pick: .available(PaletteItem(ref: .choice(.folder(folder.path)))))
        }
        func note(_ row: SessionPathRow) -> String? { SessionPathRow(choice: row.choice, alsoIn: row.alsoIn.filter { $0.id != topic }).note }
        let inTopic = own.map { folder in
            rows.first { $0.choice.directory.real == folder.real }.map { row($0.choice, note: note($0), inTopic: true) }
                ?? folderRow(folder, title: (folder.path as NSString).lastPathComponent, inTopic: true)
        }
        let others = rows.filter { !ownReal.contains($0.choice.directory.real) }
        let repositories = Set(rows.filter { ownReal.contains($0.choice.directory.real) }.map(\.choice.sessionPath.folder.real))
        let checkouts = others.filter { repositories.contains($0.choice.sessionPath.folder.real) }.map { row($0.choice, note: note($0), inTopic: false) }
        let elsewhere = others.filter { !repositories.contains($0.choice.sessionPath.folder.real) }.map { row($0.choice, note: note($0), inTopic: false) }
        let homeRow = ownReal.contains(home.real) || rows.contains { $0.choice.directory.real == home.real }
            ? [] : [folderRow(home, title: "Home Folder", inTopic: false)]
        let query = FuzzyQuery(query)
        if query.isEmpty {
            return FuzzyRanker.list([PickSectionInput(id: "topic", rule: .fixed, candidates: inTopic),
                                     PickSectionInput(id: "checkouts", rule: .ranked(showsWhenEmpty: true), candidates: checkouts),
                                     PickSectionInput(id: "session-paths", rule: .ranked(showsWhenEmpty: true), candidates: elsewhere),
                                     PickSectionInput(id: "home", rule: .fixed, candidates: homeRow)], query: query, rules: rules)
        }
        var ranking = rules
        ranking.tiebreak = [.open] + rules.tiebreak.filter { $0 != .open }
        return FuzzyRanker.list([PickSectionInput(id: "new-window-in", rule: .ranked(showsWhenEmpty: true),
                                                  candidates: inTopic + checkouts + elsewhere + homeRow)], query: query, rules: ranking)
    }

    /// Start a Session…: each Session Path and Worktree, and the home folder. A row starts a No Topic Session in its
    /// folder, named after it, as Open as Session does. The home folder row ignores `show`: it leads on an empty query,
    /// so ↩ starts there, and follows the matches of a query.
    func startSessionList(query: String, rules: PickRules) -> PickList<PaletteItem> {
        let running = Dictionary(machine.windows.map { ($0.sessionName, "session:\($0.sessionID)") }, uniquingKeysWith: { first, _ in first })
        var names: Set<String> = []
        let paths = machine.sessionPaths.flatMap(SessionChoice.choices).filter { names.insert($0.name).inserted }
        let home = machine.folders.folder(machine.homeDirectory)
        let homeName = SessionPath.named(at: home, in: machine.sessionPaths).name
        let homeRow = PickCandidate(
            id: "home-folder", kind: .sessionPath, symbol: "□", title: "Home Folder",
            fields: [.typeWord("folder"), .detail("~")], trailing: "↩ open", lastVisit: machine.visits.last(.directory(home.real)), unopened: true,
            pick: .available(PaletteItem(ref: .sessionPath(OpenDirectory(directory: home, name: homeName)), path: home.path)),
            paste: home.path)
        let homeSection = PickSectionInput(id: "home", rule: .fixed, candidates: [homeRow])
        let pathSection = PickSectionInput(id: "session-paths", rule: .ranked(showsWhenEmpty: true),
                                           candidates: paths.map { pathCandidate($0, shadowedBy: running[$0.name]) })
        let fuzzy = FuzzyQuery(query)
        return FuzzyRanker.list((fuzzy.isEmpty ? [homeSection, pathSection] : [pathSection, homeSection]) + newFolderSections(query: query),
                                query: fuzzy, rules: rules)
    }

    func destinationList(_ source: TmuxWindow, topic: String?, query: String, rules: PickRules) -> PickList<PaletteItem> {
        var seen: Set<String> = []
        let open = openTopicIDs
        let rows = machine.windows.filter {
            $0.topicID.flatMap { open.contains($0) ? $0 : nil } == topic && $0.sessionID != source.sessionID && seen.insert($0.sessionID).inserted
        }.map { window in
            PickCandidate(id: "destination-" + window.sessionID, kind: sessionKind(window, open: open), title: window.sessionName,
                fields: [.detail(window.sessionPath)], pick: .available(PaletteItem(ref: .choice(.move(.session(id: window.sessionID))))))
        }
        let new = PickCandidate(id: "new-session", kind: .session, title: "New Session",
                                pick: .available(PaletteItem(ref: .choice(.move(.newSession(topic: topic))))))
        return FuzzyRanker.list([PickSectionInput(id: "sessions", rule: .ranked(showsWhenEmpty: true), candidates: rows),
            PickSectionInput(id: "new", rule: .fixed, candidates: [new])], query: FuzzyQuery(query), rules: rules)
    }

    private func pathCandidate(_ choice: SessionChoice, shadowedBy: String?) -> PickCandidate<PaletteItem> {
        .sessionPath(choice, lastVisit: machine.visits.last(.directory(choice.directory.real)), home: machine.homeDirectory, shadowedBy: shadowedBy,
                     pick: .available(PaletteItem(ref: .sessionPath(OpenDirectory(directory: choice.directory, name: choice.name)),
                                                  path: choice.directory.path)))
    }

    // MARK: Windows and Agents

    private func windowCandidate(_ window: TmuxWindow) -> PickCandidate<PaletteItem> {
        let target = "\(window.sessionName):\(window.index)"
        let isCurrent = window.id == selectedWindowID
        return PickCandidate(
            id: "window:\(window.id)", kind: .window, title: window.displayTitle,
            fields: [.typeWord("window"), .detail(target), .detail(window.abbreviatedPath), .hidden(window.command)],
            trailing: isCurrent ? "Current" : "", isCurrent: isCurrent, activity: window.sessionActivity,
            pick: .available(PaletteItem(ref: .window(window), path: window.path, target: target, logo: window.logoName)),
            paste: window.path)
    }

    /// Those with a Notification first, then working ones, then the rest, each in tmux order.
    private var agentCandidates: [PickCandidate<PaletteItem>] {
        let windowsByID = Dictionary(machine.windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func rank(_ agent: Agent) -> Int {
            switch agentMarks[agent.paneID] {
            case .working?: return 1
            case nil: return 2
            default: return 0
            }
        }
        let ordered = machine.agents.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
        return ordered.map { agent in
            let window = windowsByID[agent.windowID]
            let path = agent.path.isEmpty ? window?.path ?? "" : agent.path
            return PickCandidate(
                id: "agent:\(agent.paneID)", kind: .agent, title: agent.label,
                fields: [.detail(machine.config.displayName(of: agent.kind)), .detail(agent.location), .hidden(agent.status?.rawValue ?? ""),
                         .hidden(Paths.tildify(path, home: machine.homeDirectory))],
                isCurrent: agent.windowID == selectedWindowID, activity: window?.sessionActivity ?? 0,
                pick: .available(PaletteItem(ref: .agent(agent), path: path, target: agent.paneID,
                                             logo: agent.kind.rawValue, status: agent.status,
                                             mark: agentMarks[agent.paneID].map(CardMark.agent))),
                paste: path.isEmpty ? nil : path)
        }
    }

    // MARK: Move

    /// The open Topics minus the source's own, ranked for `query`, then the New Topic row titled
    /// by it. A Topic with a Session in the source's folder is offered too: Topics group Sessions, not folders.
    func moveList(_ source: TmuxWindow, query: String, scope: MoveDraft.Scope = .session, rules: PickRules) -> PickList<PaletteItem> {
        guard let board else { return .empty }
        let candidates = board.rows.compactMap { row -> PickCandidate<PaletteItem>? in
            guard case .topic(let id) = row.id, scope != .session || id != source.topicID,
                  machine.records.contains(where: { $0.id == id }) else { return nil }
            return PickCandidate(
                id: row.id.accessibilityID, kind: .topic, symbol: row.state == .live ? "◆" : "◇", title: row.title,
                fields: topicFields(row, type: row.idleLabel?.lowercased() ?? "topic"),
                trailing: age(.topic(row.id)) ?? "", mark: row.mark,
                lastVisit: machine.visits.last(.topic(row.id)), isPinned: row.isPinned,
                pick: .available(PaletteItem(ref: .choice(.move(.topic(id: id))))))
        }
        let title = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let newTopic = PickCandidate(
            id: "new-topic", kind: .topic, symbol: "＋", title: "New Topic", note: title.isEmpty ? "Untitled" : "“" + title + "”",
            pick: .available(PaletteItem(ref: .choice(.move(.newTopic(title: title))))))
        var newRows = [newTopic]
        if query.isEmpty || "No Topic".localizedCaseInsensitiveContains(query) {
            newRows.append(PickCandidate(id: "no-topic", kind: .session, title: "No Topic",
                pick: .available(PaletteItem(ref: .choice(.move(.noTopic))))))
        }
        if scope == .pane {
            newRows.append(PickCandidate(id: "new-window", kind: .window, symbol: "＋", title: "New Window in " + source.sessionName,
                                        note: title.isEmpty ? nil : title,
                                        pick: .available(PaletteItem(ref: .choice(.move(.newWindow(title: title)))))))
        }
        let destinations = PickSectionInput(id: "move", rule: .ranked(showsWhenEmpty: true), candidates: candidates)
        let create = PickSectionInput(id: "new-topic", rule: .fixed, candidates: newRows)
        return FuzzyRanker.list(scope == .session ? [destinations, create] : [create, destinations], query: FuzzyQuery(query), rules: rules)
    }

    /// The path as one shell word: bare when the shell reads it as is, quoted otherwise.
    static func shellWord(_ path: String) -> String {
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/._-+@%,:=")
        return !path.isEmpty && path.unicodeScalars.allSatisfy(plain.contains) ? path : Tmux.shellQuote(path)
    }
}

extension EntryWindow {
    /// For a Topic or No Topic: the remembered one, else the active Window of the member Session visited
    /// last, else the first active member. Nil when Dormant.
    static func of(_ row: BoardModel.Row, lastWindowByGroup: [TopicGroupID: String], visits: VisitLog) -> TmuxWindow? {
        let members = row.sessions.flatMap(\.windows)
        if let remembered = members.first(where: { $0.id == lastWindowByGroup[row.id] }) { return remembered }
        let visited = row.sessions.filter { !$0.windows.isEmpty }
            .compactMap { session in visits.last(.session(name: session.windows[0].sessionName)).map { (session, $0) } }
            .max { $0.1 < $1.1 }?.0
        if let visited { return ofSession(visited.windows) }
        return ofSession(members)
    }
}
