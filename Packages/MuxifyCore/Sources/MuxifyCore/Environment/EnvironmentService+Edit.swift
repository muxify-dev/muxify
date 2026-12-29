import Foundation

// The edit lane: every command that reads, plans, and then changes git, the records and tmux.
extension EnvironmentService {
    /// A plan with what the host shows when the plan itself selects nothing.
    private struct Planned {
        var edit: TopicEdit
        var shown: Location?
        /// The Board Session that the plan ends, written with the record before tmux changes: its Board Session goes into a
        /// Topic, whose new record takes its place, or ends.
        var endedSession: String? = nil
        /// What the plan renames, for the answer. What a plan makes comes from tmux instead.
        var session: SessionID? = nil
        var sessionName: String? = nil
        var window: WindowID? = nil
        var stopped: [PaneID]? = nil
        /// True when the plan found the Topic that an earlier run of the same Request made, so the answer says, as
        /// that run's answer did, that the Request made the Topic.
        var madeByRequest = false
        /// The command that the service types into the first Pane of the Session that the plan makes, when the request's
        /// command does not say it by itself.
        var typedCommand: [String]? = nil
    }

    /// `session move up|down` has one meaning for each Session: a Session in an open Topic takes one place among the
    /// Topic's Sessions, and a Board Session, which is always in no Topic, moves its card, also when it is Dormant.
    func stepSession(_ request: EnvironmentRequest, _ move: CardMove, client: String?) -> EnvironmentResponse {
        if case .boardSession? = request.target { return moveCard(request, move, client: client) }
        do {
            let records = try store.read().records
            let window = try sessionWindow(request.target, caller: request.caller, snapshot: try serverSnapshot(), client: client)
            if records.contains(where: { $0.id == window.topicID && $0.settledAt == nil }) { return edit(request, client: client) }
            return moveCard(request, move, client: client)
        } catch {
            return .failed(failure(error, phase: .nothingChanged))
        }
    }

    /// The Topics are chosen in the same transaction that removes them, so a Topic that a Reopen wrote back before it
    /// stays. The answer lists the forgotten Topics, oldest first.
    func forgetSettled(olderThan days: Int, asOf: Date?, topics: [SettledTopic]?, client: String?) -> EnvironmentResponse {
        var phase = TopicFailure.Phase.nothingChanged
        do {
            let records = try store.read().records
            let forgotten = try store.write { transaction in
                let chosen = if let topics {
                    SettledAge.settled(topics, in: transaction.records)
                } else {
                    SettledAge.settled(olderThan: days, in: transaction.records, now: asOf ?? Date(), calendar: .autoupdatingCurrent)
                }
                try transaction.forget(chosen.map(\.id))
                return chosen
            }
            phase = .recordSaved
            let labels = TopicLabels(records)
            return .topics(forgotten.map { TopicSummary(record: $0, labels: labels) })
        } catch {
            return .failed(failure(error, phase: phase))
        }
    }

    func edit(_ request: EnvironmentRequest, client: String?) -> EnvironmentResponse {
        var phase = TopicFailure.Phase.nothingChanged
        do {
            let snapshot = try serverSnapshot()
            let contents = try store.read()
            let records = contents.records
            let planned = try plan(request, contents: contents, snapshot: snapshot, client: client)
            let edit = planned.edit
            try TopicWorktrees.check(edit.commands)
            var postCreate: String?
            if let new = edit.newWorktree {
                try TopicWorktrees.add(new)
                postCreate = try setUpWorktree(new)
            }
            let read = edit.record.flatMap { record in records.first { $0.id == record.id } }
            // A plan names the Board Session of any Session in no Topic that it ends; only a Board Session has one.
            let endedSession = planned.endedSession.flatMap { id in contents.boardSessions.contains { $0.id == id } ? id : nil }
            if let record = edit.record {
                try store.write { transaction in
                    if let left = edit.leftTopic {
                        try transaction.apply(TopicRecordChange(before: records.first { $0.id == left.id }, after: left))
                    }
                    try transaction.apply(TopicRecordChange(before: read, after: record), endingSession: endedSession, after: request.command.after)
                }
                phase = .recordSaved
            } else if let ended = endedSession {
                try store.write { $0.takeOffBoard(ended) }
                phase = .recordSaved
            } else {
                phase = .changesStarted
            }
            let launch = (planned.typedCommand ?? request.command.launchCommand).map(TmuxObjectPlan.shellCommand)
            let launchers = AgentLaunchers.learned(panes: snapshot.panes,
                                                   sessions: records.flatMap(\.sessions) + contents.boardSessions.map(\.session))
            let starting = launch.flatMap { AgentStart.kind(starting: $0, launchers: launchers) }.map { (kind: $0, now: Date()) }
            let made = try executor.run(edit.commands, client: client, starting: starting)
            let typed = [postCreate, launch].compactMap { $0 }
            if !typed.isEmpty, let pane = made?.pane {
                server.reportColours(beforeTypingInto: pane.rawValue)
                for line in typed {
                    try server.run(["send-keys", "-t", pane.rawValue, "-l", line])
                    try server.run(["send-keys", "-t", pane.rawValue, "Enter"])
                }
            }
            switch edit.completion {
            case .save(let record):
                let before = edit.record ?? records.first { $0.id == record.id }
                try store.write { try $0.apply(TopicRecordChange(before: before, after: record)) }
            case .forget(let id):
                try store.write { try $0.forget([id]) }
            case nil: break
            }
            phase = .selectionFailed
            let selection = edit.selection == .made ? made.map { .paneID($0.pane.rawValue) } ?? .unchanged : edit.selection
            let shown = try executor.show(selection, client: client) ?? planned.shown
            let remade = edit.commands.compactMap { command -> MadeWorktree? in
                guard case .restoreWorktree(let worktree) = command else { return nil }
                return MadeWorktree(path: worktree.spec.path, branch: worktree.spec.branch)
            }
            return .changed(TopicChange(topicID: edit.completion?.topicID ?? edit.record?.id,
                                        created: planned.madeByRequest || (edit.record != nil && read == nil), shown: shown,
                                        session: made?.session ?? planned.session, sessionName: made?.sessionName ?? planned.sessionName,
                                        window: made?.window ?? planned.window, pane: made?.pane, stopped: planned.stopped,
                                        madeWorktrees: remade.isEmpty ? nil : remade))
        } catch {
            return .failed(failure(error, phase: phase))
        }
    }

    private func plan(_ request: EnvironmentRequest, contents: TopicContents, snapshot: TmuxSnapshot, client: String?) throws -> Planned {
        let records = contents.records
        func source() throws -> (TopicPaneSource, TmuxSnapshot) {
            guard let pane = paneRequest(request.target, caller: request.caller) else { throw TopicRequestError.noTarget }
            let resolved = try executor.pane(pane, in: snapshot, client: client)
            return (resolved.source, resolved.snapshot)
        }
        switch request.command {
        case .list, .show, .environmentShow, .note, .pin, .unpin, .moveCard, .putCard, .moveBenchLine, .chooseUnbenched, .replaceFromBench, .unbenchTopic, .benchTopic,
             .chooseInPlay, .makeGuest, .fillOpenPlace, .markRead, .markAllRead, .forgetSettled, .createWorktree, .removeWorktree, .listWorktrees, .editTabs:
            throw TopicRequestError.noTarget
        case .create(let title, _):
            let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            // The Topic of a Request has the Request's id, so the Request finds the Topic that its first run made and
            // makes no second one.
            let id = self.request?.id.rawValue ?? UUID().uuidString.lowercased()
            if let made = records.first(where: { $0.id == id }) {
                return Planned(edit: TopicEdit(record: made, commands: [], selection: .emptyTopic(id)), madeByRequest: true)
            }
            let record = TopicRecord(newTopic: id, title: title, slug: TopicNaming.slug(title: title, records: records), now: Date())
            return Planned(edit: TopicEdit(record: record, commands: [], selection: .emptyTopic(record.id)))
        case .addSession(let repositoryPath, let choice, let name, let chosenName, _):
            let topic = try openTopic(request.target, caller: request.caller, records: records, snapshot: snapshot, client: client)
            let sessionPath = try sessionPath(at: repositoryPath)
            let plan = try TopicSessionPlan(topic: topic, sessionPath: sessionPath, workingCopy: workingCopy(choice, of: sessionPath),
                                            windows: snapshot.windows, sessionPaths: sessionPaths, order: topics.sessionOrder, baseName: name,
                                            chosenName: chosenName)
            return Planned(edit: plan.edit, session: plan.found.flatMap { SessionID(rawValue: $0.sessionID) }, sessionName: plan.found?.sessionName,
                           window: plan.found.flatMap { WindowID(rawValue: $0.id) })
        case .settle(let choices):
            let topic = try openTopic(request.target, caller: request.caller, records: records, snapshot: snapshot, client: client)
            try checkMembership(request.expectedSessionIDs, choices: choices, topic: topic, snapshot: snapshot)
            var snapshot = snapshot
            snapshot.commandLines = PaneCommandLines().updating(for: snapshot) { processes(PaneCommandLines.terminals(of: snapshot)) }
            return Planned(edit: TopicSettlePlan(topic: topic, snapshot: snapshot, sessionPaths: sessionPaths, choices: choices,
                                                 mergedWorktrees: TopicWorktrees.merged(in: topic, paths: paths),
                                                 order: topics.sessionOrder).edit)
        case .forget(let choices, let worktrees):
            let topic = try forgetTopic(request.target, caller: request.caller, records: records, snapshot: snapshot, client: client)
            try checkMembership(request.expectedSessionIDs, choices: choices, topic: topic, snapshot: snapshot)
            return Planned(edit: TopicForgetPlan(topic: topic, snapshot: snapshot, sessionPaths: sessionPaths, choices: choices,
                                                  worktrees: worktrees, paths: paths).edit)
        case .move(let destination):
            if case .newWindow(let title) = destination {
                if case .session = request.target { throw TopicRequestError.noTarget }
                if case .window = request.target { throw TopicRequestError.noTarget }
                let (pane, _) = try source()
                let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
                var commands: [TopicPlan.Command] = []
                if pane.window.paneCount > 1 {
                    var arguments = ["break-pane", "-d", "-s", pane.paneID, "-t", pane.window.sessionID + ":"]
                    if !title.isEmpty { arguments += ["-n", title] }
                    commands.append(.tmux(arguments))
                } else if !title.isEmpty {
                    commands.append(.tmux(["rename-window", "-t", pane.window.id, title]))
                }
                return Planned(edit: TopicEdit(record: nil, commands: commands, selection: .paneID(pane.paneID)))
            }
            let moved: TopicMembershipPlan.Source
            let selection: TopicEdit.Selection
            let windows: [TmuxWindow]
            let directory: String?
            if case .session(let id) = request.target {
                guard let window = snapshot.windows.first(where: { $0.sessionID == id.rawValue }) else { throw TopicEditFailure.sourceUnavailable }
                (moved, selection, windows) = (.session(window), .unchanged, snapshot.windows)
                directory = nil
            } else {
                let (pane, fresh) = try source()
                let paneTarget: Bool
                if case .window = request.target { paneTarget = false } else { paneTarget = true }
                guard let paneID = PaneID(rawValue: pane.paneID) else { throw TopicEditFailure.invalidTmuxResponse }
                (moved, selection, windows) = (paneTarget ? .pane(paneID, pane.window) : .window(pane.window),
                                                 paneTarget ? .paneID(pane.paneID) : .unchanged, fresh.windows)
                directory = paneTarget ? pane.directory : nil
            }
            let plan: TopicMembershipPlan
            switch destination {
            case .newWindow: throw TopicRequestError.noTarget
            case .session(let id):
                guard let target = windows.first(where: { $0.sessionID == id.rawValue }) else { throw TopicMembershipPlan.Failure.destinationUnavailable }
                let topic = records.first { $0.id == target.topicID && $0.settledAt == nil }
                plan = try TopicMembershipPlan(source: moved, destination: topic, records: records, windows: windows,
                    sessionPaths: sessionPaths, clientTTY: client, order: topics.sessionOrder, destinationSession: id.rawValue, launchDirectory: directory)
            case .newSession(let ref):
                let topic = try ref?.resolve(in: records, open: true)
                plan = try TopicMembershipPlan(source: moved, destination: topic, records: records, windows: windows,
                    sessionPaths: sessionPaths, clientTTY: client, order: topics.sessionOrder, createSession: true, launchDirectory: directory)
            case .topic(let ref):
                plan = try TopicMembershipPlan(source: moved, destination: ref.resolve(in: records, open: true), records: records,
                                               windows: windows, sessionPaths: sessionPaths, clientTTY: client, order: topics.sessionOrder, launchDirectory: directory)
            case .newTopic(let title):
                plan = try TopicMembershipPlan(source: moved, title: title.trimmingCharacters(in: .whitespacesAndNewlines), records: records, windows: windows,
                                               sessionPaths: sessionPaths, clientTTY: client, order: topics.sessionOrder, launchDirectory: directory)
            }
            var edit = TopicEdit(record: plan.record, commands: plan.commands, selection: selection)
            edit.leftTopic = plan.leftTopic
            return Planned(edit: edit, shown: WindowID(rawValue: moved.window.id).map { .window($0) }, endedSession: plan.endedSession)
        case .removeFromTopic:
            if case .window = request.target { throw TopicRequestError.noTarget }
            let plan = TopicMembershipPlan(removingSession: try sessionWindow(request.target, caller: request.caller, snapshot: snapshot, client: client),
                                           records: records, sessionPaths: sessionPaths, windows: snapshot.windows)
            return Planned(edit: TopicEdit(record: plan.record, commands: plan.commands, selection: .unchanged))
        case .removeAndKill(let worktrees):
            let window = try sessionWindow(request.target, caller: request.caller, snapshot: snapshot, client: client)
            guard let topic = TopicMembershipPlan.openTopic(of: window, records: records) else { throw TopicRequestError.sourceHasNoTopic }
            let next = snapshot.windows.first { $0.topicID == topic.id && $0.sessionID != window.sessionID && $0.isActive }
                ?? snapshot.windows.first { $0.topicID == topic.id && $0.sessionID != window.sessionID }
            var commands: [TopicPlan.Command] = []
            if let client, let next { commands.append(.tmux(["switch-client", "-c", client, "-t", next.sessionID + ":" + next.id])) }
            commands.append(.tmux(["kill-session", "-t", window.sessionID]))
            if let tree = madeWorktree(of: window, topic: topic, snapshot: snapshot), tree.canRemove(killing: [window.sessionID]),
               worktrees.contains(tree.id) {
                commands.append(.removeCleanWorktree(tree.spec))
            }
            return Planned(edit: TopicEdit(record: topic.forgetting(window), commands: commands,
                                           selection: next.map { .sessionID($0.sessionID) } ?? .emptyTopic(topic.id)))
        case .rename(let title):
            let topic = try openTopic(request.target, caller: request.caller, records: records, snapshot: snapshot, client: client)
            return Planned(edit: try TopicRenamePlan(topic: topic, title: title, records: records,
                                                     windows: snapshot.windows, sessionPaths: sessionPaths).edit)
        case .moveSession(let placement):
            let window = try sessionWindow(request.target, caller: request.caller, snapshot: snapshot, client: client)
            guard let topic = records.first(where: { $0.id == window.topicID && $0.settledAt == nil }) else {
                throw TopicEditFailure.sessionUnavailable
            }
            return Planned(edit: try TopicSessionOrderPlan(moving: window.sessionID, to: placement, topic: topic, labels: TopicLabels(records),
                                                           windows: snapshot.windows,
                                                           order: topics.sessionOrder).edit)
        case .sortSessions:
            let topic = try openTopic(request.target, caller: request.caller, records: records, snapshot: snapshot, client: client)
            return Planned(edit: TopicSessionOrderPlan(sortingByCreation: topic).edit)
        case .newWindow(let command, let directory?):
            return try newWindow(in: directory, command: command, request: request, records: records, snapshot: snapshot, client: client)
        case .newWindow(let command, nil):
            let window: TmuxWindow
            switch request.target {
            case .topic(let ref)?:
                let topic = try ref.resolve(in: records, open: true)
                switch TmuxObjectPlan.place(in: topic, windows: snapshot.windows, order: topics.sessionOrder) {
                case .session(let found): window = found
                case .chooseSession(let sessions): throw TopicRequestError.chooseSession(topic: TopicLabels(records).label(of: topic), sessions: sessions)
                case .emptyTopic(let dormant): throw TopicRequestError.topicEmpty(topic: TopicLabels(records).label(of: topic), id: topic.id, dormant: dormant)
                }
            case .session?, .sessionName?, .boardSession?:
                let found = try sessionWindow(request.target, caller: request.caller, snapshot: snapshot, client: client)
                window = snapshot.windows.first { $0.sessionID == found.sessionID && $0.isActive } ?? found
            case .window?, .pane?, nil:
                window = try source().0.window
            }
            return Planned(edit: TmuxObjectPlan.newWindow(beside: window, command: command))
        case .renameSession(let name):
            if case .topic = request.target { throw TopicRequestError.noTarget }
            let window = try sessionWindow(request.target, caller: request.caller, snapshot: snapshot, client: client)
            guard (try? SessionNaming.validate(name)) != nil else { throw TopicRequestError.sessionNameInvalid(name) }
            let topic = records.first { $0.id == window.topicID && $0.settledAt == nil }
            let taken = Set(snapshot.windows.filter { $0.sessionID != window.sessionID }.map(\.sessionName))
            let full = SessionNaming.available(name, topic: topic?.slug, taken: taken)
            return Planned(edit: TopicEdit(record: nil, commands: [.tmux(["rename-session", "-t", window.sessionID, full])], selection: .unchanged),
                           session: SessionID(rawValue: window.sessionID), sessionName: full)
        case .renameWindow(let name):
            switch request.target {
            case .topic?, .session?, .sessionName?, .boardSession?: throw TopicRequestError.noTarget
            case .window?, .pane?, nil: break
            }
            let window = try source().0.window
            return Planned(edit: TopicEdit(record: nil, commands: [.tmux(["rename-window", "-t", window.id, name])], selection: .unchanged),
                           window: WindowID(rawValue: window.id))
        case .moveWindow(let placement):
            switch request.target {
            case .topic?, .session?, .sessionName?, .boardSession?: throw TopicRequestError.noTarget
            case .window?, .pane?, nil: break
            }
            let window = try source().0.window
            return Planned(edit: try TmuxObjectPlan.moveWindow(window, to: placement, windows: snapshot.windows).get(), window: WindowID(rawValue: window.id))
        case .zoomPane:
            switch request.target {
            case .topic?, .session?, .sessionName?, .boardSession?: throw TopicRequestError.noTarget
            case .window?, .pane?, nil: break
            }
            let pane = try source().0
            return Planned(edit: TopicEdit(record: nil, commands: [.tmux(["resize-pane", "-Z", "-t", pane.paneID])], selection: .unchanged),
                           window: WindowID(rawValue: pane.window.id))
        case .killPane(let ifIdle):
            switch request.target {
            case .topic?, .session?, .sessionName?, .boardSession?: throw TopicRequestError.noTarget
            case .window?, .pane?, nil: break
            }
            if case .pane(let id)? = request.target, !snapshot.panes.contains(where: { $0.id == id.rawValue }) {
                throw TopicEditFailure.sourceUnavailable
            }
            let pane = try source().0
            let window = pane.window
            let topic = records.first { $0.id == window.topicID && $0.settledAt == nil }
            let kill = TmuxObjectPlan.kill(pane: pane.paneID, of: window, snapshot: snapshot, expectedPaneIDs: request.expectedPaneIDs,
                                           topic: topic, order: topics.sessionOrder)
            let edit = try kill.get()
            if ifIdle {
                let tty = snapshot.panes.first { $0.id == pane.paneID }?.tty ?? ""
                switch PaneCommandLines.work(on: tty, in: processes([tty]) ?? "") {
                case .idle: break
                case .program(let line): throw TopicRequestError.paneBusy(line)
                case .unknown: throw TopicRequestError.paneBusy(nil)
                }
            }
            // The last Pane of a Session's last Window ends the Session, as Kill Window does.
            let ends = !snapshot.panes.contains { $0.windowID == window.id && $0.id != pane.paneID }
                && !snapshot.windows.contains { $0.sessionID == window.sessionID && $0.id != window.id }
            return Planned(edit: edit, endedSession: ends && topic == nil && !window.savedSessionID.isEmpty ? window.savedSessionID : nil,
                           stopped: snapshot.panes.filter { $0.id == pane.paneID && !$0.agent.isEmpty }.compactMap { PaneID(rawValue: $0.id) })
        case .killWindow, .killSession:
            let session = request.command == .killSession
            let window: TmuxWindow
            switch request.target {
            case .topic?: throw TopicRequestError.noTarget
            case .session?, .sessionName?, .boardSession?:
                guard session else { throw TopicRequestError.noTarget }
                window = try sessionWindow(request.target, caller: request.caller, snapshot: snapshot, client: client)
            case .window?, .pane?, nil:
                window = try source().0.window
            }
            let topic = records.first { $0.id == window.topicID && $0.settledAt == nil }
            let kill = TmuxObjectPlan.kill(window, session: session, snapshot: snapshot, expectedPaneIDs: request.expectedPaneIDs,
                                           topic: topic, order: topics.sessionOrder)
            // A kill that ends a Board Session takes its card off the Board too: the tmux server may exit with it, and a Session that
            // ends with its server comes back as a Dormant Board Session.
            let ends = session || !snapshot.windows.contains { $0.sessionID == window.sessionID && $0.id != window.id }
            return Planned(edit: try kill.get(), endedSession: ends && topic == nil && !window.savedSessionID.isEmpty ? window.savedSessionID : nil,
                           stopped: TmuxObjectPlan.agents(killedBy: window, session: session, in: snapshot))
        case .newSession(let path, let name, _):
            let launch = try sessionPath(at: path)
            let base = name ?? launch.name
            guard (try? SessionNaming.validate(base)) != nil else { throw TopicRequestError.sessionNameInvalid(base) }
            return Planned(edit: TmuxObjectPlan.newSession(named: SessionNaming.available(base, taken: Set(snapshot.windows.map(\.sessionName))),
                                                           in: launch.folder.path))
        case .reopen, .startFresh:
            let choice: TopicReopening.Choice = request.command == .startFresh ? .startFresh : .reopen
            if case .boardSession(let id)? = request.target {
                let boardSession = try boardSessionRow(id, in: contents)
                return Planned(edit: try BoardSessionReopenPlan(boardSession: boardSession, records: records, windows: snapshot.windows, choice: choice).edit)
            }
            guard case .topic(let ref) = request.target else { throw TopicRequestError.noTarget }
            let topic = try ref.resolve(in: records, open: false)
            return Planned(edit: try TopicReopenPlan(topic: topic, records: records, windows: snapshot.windows, sessionPaths: sessionPaths,
                                                     folders: .onDisk, remakesWorktrees: request.recreateWorktrees || topics.recreateWorktreesOnReopen,
                                                     choice: choice).edit)
        }
    }

    /// A Window in the Topic's Session for `directory`, which the plan adds when the Topic has none there. The Topic
    /// is the target's, or the Topic of the target's Window or of the caller's Pane, so several Sessions do not fail.
    private func newWindow(in directory: String, command: [String]?, request: EnvironmentRequest, records: [TopicRecord],
                           snapshot: TmuxSnapshot, client: String?) throws -> Planned {
        let topic = try openTopic(request.target, caller: request.caller, records: records, snapshot: snapshot, client: client)
        // The caller's Pane says which Session of the folder to prefer. A target that is no Pane names none.
        let callerRequest = paneRequest(nil, caller: request.caller) ?? paneRequest(request.target, caller: nil)
        let current = callerRequest.flatMap { try? executor.pane($0, in: snapshot, client: client).source.window }
        let sessionPath = try sessionPath(at: directory)
        let choice = SessionChoice.containing(sessionPath.folder, in: sessionPaths)
        let folder = choice?.directory ?? sessionPath.folder
        switch TmuxObjectPlan.place(directory: folder, in: topic, windows: snapshot.windows, order: topics.sessionOrder, current: current) {
        case .session(let found):
            return Planned(edit: TmuxObjectPlan.newWindow(beside: found, directory: folder.path, command: command))
        case .addSession:
            let plan = try TopicSessionPlan(topic: topic, sessionPath: choice?.sessionPath ?? sessionPath,
                                            workingCopy: workingCopy(choice?.workingCopy(newWorktree: false) ?? .directory, of: choice?.sessionPath ?? sessionPath),
                                            windows: snapshot.windows, sessionPaths: sessionPaths, order: topics.sessionOrder,
                                            baseName: choice?.name)
            return Planned(edit: plan.edit, typedCommand: command)
        }
    }

    /// `path` is a request's, given on this Mac, so it may reach the Config's folder through a symlink.
    private func sessionPath(at path: String) throws -> SessionPath {
        let folder = Folder.local(path)
        if let match = sessionPaths.first(where: { $0.folder == folder }) { return match }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw TopicRequestError.sessionPathUnavailable(path)
        }
        return SessionPath(folder: folder, name: SessionPath.sessionName((folder.path as NSString).lastPathComponent), layout: RepositoryLayout.detect(at: folder.path))
    }

    private func workingCopy(_ choice: TopicWorkingCopyChoice, of sessionPath: SessionPath) throws -> TopicWorkingCopy {
        func worktree(at path: String) throws -> Worktree {
            let folder = Folder.local(path)
            guard let match = sessionPath.layout.worktrees.first(where: { $0.folder == folder }) else {
                throw TopicRequestError.sessionPathUnavailable(path)
            }
            return match
        }
        /// The folder that holds the new Worktree, and the setup it gets, from the Worktree it starts from (ADR 0062).
        func place(from base: Worktree) throws -> (parent: String, setup: TopicPlan.Setup) {
            let repository = try worktrees.repository(at: base.folder.path)
            return (repository.parent(root: worktreesRoot, defaultRoot: paths.worktrees.path, repositoryFolder: sessionPath.name), repository.topicSetup)
        }
        switch choice {
        case .directory: return .directory
        case .worktree(let path): return .worktree(try worktree(at: path))
        case .newWorktree(let path, .head):
            let base = try worktree(at: path), place = try place(from: base)
            return .newWorktree(at: try TopicWorktrees.commit(nil, in: base), parent: place.parent, setup: place.setup)
        case .newWorktree(let path, .ref(let ref)):
            let base = try worktree(at: path), place = try place(from: base)
            return .newWorktree(at: try TopicWorktrees.commit(ref, in: base), parent: place.parent, setup: place.setup)
        case .newWorktree(let path, .branch(let branch)):
            let base = try worktree(at: path), place = try place(from: base)
            let commit = try TopicWorktrees.branchStart(branch, in: base)
            return .branchWorktree(branch: branch, commit: commit, parent: place.parent, setup: place.setup)
        }
    }

    private func checkMembership(_ expected: [String]?, choices: [TopicSettleSession], topic: TopicRecord, snapshot: TmuxSnapshot) throws {
        if let expected {
            let current = Set(snapshot.windows.filter { $0.topicID == topic.id }.map(\.sessionID))
            guard current == Set(expected) else { throw TopicRequestError.topicMembershipChanged }
        }
        for choice in choices {
            if let reviewed = choice.reviewedWindows,
               reviewed.mapValues({ $0.sorted() }) != TopicSettleSession.windows(in: choice.id, snapshot: snapshot) {
                throw TopicRequestError.topicMembershipChanged
            }
        }
    }
}
