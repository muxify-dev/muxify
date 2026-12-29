import Foundation

// The values an Environment request and its response are made of. They are a versioned contract: the CLI, the
// muxify://topic URL and a later server all send the same values, so the JSON form is pinned by tests.

public struct SessionID: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String
    /// `$` and a number, as tmux writes it.
    public init?(rawValue: String) {
        guard rawValue.first == "$", rawValue.count > 1, rawValue.dropFirst().allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        self.rawValue = rawValue
    }
}

/// An open Topic, as a request names it.
public enum TopicRef: Codable, Hashable, Sendable {
    /// Exactly this id.
    case id(String)
    /// This id, else the one open Topic with this slug or title.
    case named(String)

    private enum CodingKeys: String, CodingKey { case id, named }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if let id = try values.decodeIfPresent(String.self, forKey: .id) { self = .id(id) }
        else { self = .named(try values.decode(String.self, forKey: .named)) }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .id(let id): try values.encode(id, forKey: .id)
        case .named(let value): try values.encode(value, forKey: .named)
        }
    }
}

/// What a request acts on.
public enum EnvironmentTarget: Codable, Hashable, Sendable {
    case topic(TopicRef)
    case session(SessionID)
    /// The Session with exactly this tmux name.
    case sessionName(String)
    case window(WindowID)
    case pane(PaneID)
    /// A Board Session, live or Dormant, by its id: Reopen, Start Fresh, Bench and the card moves take it, also when
    /// tmux has no Session for it.
    case boardSession(String)

    private enum CodingKeys: String, CodingKey {
        case topic, session, window, pane
        case sessionName = "session_name"
        case boardSession = "board_session"
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if let topic = try values.decodeIfPresent(TopicRef.self, forKey: .topic) { self = .topic(topic) }
        else if let session = try values.decodeIfPresent(SessionID.self, forKey: .session) { self = .session(session) }
        else if let name = try values.decodeIfPresent(String.self, forKey: .sessionName) { self = .sessionName(name) }
        else if let window = try values.decodeIfPresent(WindowID.self, forKey: .window) { self = .window(window) }
        else if let id = try values.decodeIfPresent(String.self, forKey: .boardSession) { self = .boardSession(id) }
        else { self = .pane(try values.decode(PaneID.self, forKey: .pane)) }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .topic(let topic): try values.encode(topic, forKey: .topic)
        case .session(let session): try values.encode(session, forKey: .session)
        case .sessionName(let name): try values.encode(name, forKey: .sessionName)
        case .window(let window): try values.encode(window, forKey: .window)
        case .pane(let pane): try values.encode(pane, forKey: .pane)
        case .boardSession(let id): try values.encode(id, forKey: .boardSession)
        }
    }
}

/// Where a request comes from. It is only the default target: an explicit target always wins.
public enum TopicCaller: Codable, Hashable, Sendable {
    /// A command run in this Pane.
    case pane(PaneID)
    /// The Pane that the host's tmux client shows now.
    case currentClient

    private enum CodingKeys: String, CodingKey {
        case pane
        case currentClient = "current_client"
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if let pane = try values.decodeIfPresent(PaneID.self, forKey: .pane) { self = .pane(pane) }
        else if try values.decode(Bool.self, forKey: .currentClient) { self = .currentClient }
        else { throw DecodingError.dataCorruptedError(forKey: .currentClient, in: values, debugDescription: "expected true") }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .pane(let pane): try values.encode(pane, forKey: .pane)
        case .currentClient: try values.encode(true, forKey: .currentClient)
        }
    }
}

/// Which working copy of a SessionPath a new Session opens.
public enum TopicWorkingCopyChoice: Codable, Hashable, Sendable {
    /// The SessionPath folder.
    case directory
    /// The Worktree at this path.
    case worktree(path: String)
    /// A new Worktree from the Worktree at this path. Wire: `{"new_worktree":{"from":…}}`, with `"base"` for
    /// `.ref` or `"branch"` for `.branch`. Both keys at once do not decode.
    case newWorktree(from: String, start: WorktreeStart = .head)

    private enum CodingKeys: String, CodingKey {
        case directory, worktree
        case newWorktree = "new_worktree"
    }

    private enum WorktreeKeys: String, CodingKey { case path }
    private enum NewWorktreeKeys: String, CodingKey { case from, base, branch }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard values.allKeys.count == 1, let key = values.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(codingPath: values.codingPath, debugDescription: "One working copy"))
        }
        switch key {
        case .directory: self = .directory
        case .worktree: self = .worktree(path: try values.nestedContainer(keyedBy: WorktreeKeys.self, forKey: .worktree).decode(String.self, forKey: .path))
        case .newWorktree:
            let new = try values.nestedContainer(keyedBy: NewWorktreeKeys.self, forKey: .newWorktree)
            let base = try new.decodeIfPresent(String.self, forKey: .base), branch = try new.decodeIfPresent(String.self, forKey: .branch)
            let start: WorktreeStart
            switch (base, branch) {
            case (nil, nil): start = .head
            case (let ref?, nil): start = .ref(ref)
            case (nil, let branch?): start = .branch(branch)
            default: throw DecodingError.dataCorrupted(.init(codingPath: new.codingPath, debugDescription: "base or branch, not both"))
            }
            self = .newWorktree(from: try new.decode(String.self, forKey: .from), start: start)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .directory: _ = values.nestedContainer(keyedBy: WorktreeKeys.self, forKey: .directory)
        case .worktree(let path):
            var worktree = values.nestedContainer(keyedBy: WorktreeKeys.self, forKey: .worktree)
            try worktree.encode(path, forKey: .path)
        case .newWorktree(let from, let start):
            var new = values.nestedContainer(keyedBy: NewWorktreeKeys.self, forKey: .newWorktree)
            try new.encode(from, forKey: .from)
            switch start {
            case .head: break
            case .ref(let ref): try new.encode(ref, forKey: .base)
            case .branch(let branch): try new.encode(branch, forKey: .branch)
            }
        }
    }
}

/// Where a new Worktree starts.
public enum WorktreeStart: Codable, Hashable, Sendable {
    /// A new branch named from the Topic slug, at the HEAD of the Worktree it starts from.
    case head
    /// A new branch named from the Topic slug, at the commit that the ref names.
    case ref(String)
    /// This local branch, which exists and no other Worktree has checked out. Muxify makes the Worktree, so Settle
    /// can remove it (ADR 0038). It never deletes the branch.
    case branch(String)
}

/// A local branch that a new Worktree can start from, as the palette's start step lists it.
public struct WorktreeStartChoice: Codable, Equatable, Sendable {
    public let branch: String
    /// The Worktree that has the branch checked out. git checks out a branch in one Worktree only.
    public let checkedOutAt: String?

    public init(branch: String, checkedOutAt: String?) {
        self.branch = branch
        self.checkedOutAt = checkedOutAt
    }

    private enum CodingKeys: String, CodingKey {
        case branch
        case checkedOutAt = "checked_out_at"
    }
}

/// One move of a card of the Board.
public enum CardMove: Codable, Hashable, Sendable {
    /// One card up or down in the list of the cards with its Pin, where the Bench line counts as a neighbour (`TopicCards`).
    case up, down
    /// Next to another card, shown or not, as the Sidebar drag puts it, also across the Bench line.
    case before(BoardCardRef)
    case after(BoardCardRef)

    private enum BeforeCodingKeys: String, CodingKey { case _0 = "card" }
    private enum AfterCodingKeys: String, CodingKey { case _0 = "card" }
}

/// Where `move_bench_line` puts the Bench line: past one card, or directly after a card (ADR 0106).
public enum BenchLineMove: Codable, Hashable, Sendable {
    /// Raise: the line moves up past one card, so one card fewer shows.
    case up
    /// Lower: the line moves down past one card, so one more card shows.
    case down
    /// Directly after the card, as a drag of the line drops it.
    case after(BoardCardRef)
    /// Above the first card that is not Pinned, as a drag of the line to the top drops it.
    case top

    private enum AfterCodingKeys: String, CodingKey { case _0 = "card" }
}

/// A card on the wire: a Topic, a live Board Session by its tmux id, or a Board Session, live or Dormant, by its id.
public enum BoardCardRef: Codable, Hashable, Sendable {
    case topic(TopicRef)
    case liveSession(SessionID)
    case boardSession(String)

    private enum CodingKeys: String, CodingKey {
        case topic, openPlace
        case liveSession = "lock"
        case boardSession = "board_session"
    }

    private enum TopicCodingKeys: String, CodingKey { case _0 = "ref" }
    private enum LiveSessionCodingKeys: String, CodingKey { case _0 = "session" }
    private enum BoardSessionCodingKeys: String, CodingKey { case _0 = "id" }
    private enum OpenPlaceCodingKeys: String, CodingKey { case _0 = "id" }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if values.contains(.topic) {
            self = .topic(try values.nestedContainer(keyedBy: TopicCodingKeys.self, forKey: .topic).decode(TopicRef.self, forKey: ._0))
        } else if values.contains(.liveSession) {
            self = .liveSession(try values.nestedContainer(keyedBy: LiveSessionCodingKeys.self, forKey: .liveSession).decode(SessionID.self, forKey: ._0))
        } else if values.contains(.boardSession) {
            self = .boardSession(try values.nestedContainer(keyedBy: BoardSessionCodingKeys.self, forKey: .boardSession).decode(String.self, forKey: ._0))
        } else {
            // An older client's Open Place (ADR 0106, protocol 3 removes this): its id is the id of the Dormant Board
            // Session that it stands for (`LegacySnapshot`), so the ref names that Board Session.
            self = .boardSession(try values.nestedContainer(keyedBy: OpenPlaceCodingKeys.self, forKey: .openPlace).decode(String.self, forKey: ._0))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .topic(let topic):
            var nested = values.nestedContainer(keyedBy: TopicCodingKeys.self, forKey: .topic)
            try nested.encode(topic, forKey: ._0)
        case .liveSession(let session):
            var nested = values.nestedContainer(keyedBy: LiveSessionCodingKeys.self, forKey: .liveSession)
            try nested.encode(session, forKey: ._0)
        case .boardSession(let id):
            var nested = values.nestedContainer(keyedBy: BoardSessionCodingKeys.self, forKey: .boardSession)
            try nested.encode(id, forKey: ._0)
        }
    }
}

/// Where `move` puts its target.
public enum TopicDestination: Codable, Hashable, Sendable {
    case topic(TopicRef)
    case session(SessionID)
    case newSession(topic: TopicRef?)
    /// A new Topic with this title.
    case newTopic(title: String)
    /// A new Window in the source Pane's Session.
    case newWindow(title: String)

    private enum CodingKeys: String, CodingKey {
        case topic, session
        case newSession = "new_session"
        case newTopic = "new_topic"
        case newWindow = "new_window"
    }

    private enum TopicCodingKeys: String, CodingKey { case _0 = "ref" }
}

/// Where `moveSession` puts its target Session: before or after another Session of the same Topic, or one place
/// up or down among them.
public enum TopicSessionPlacement: Codable, Hashable, Sendable {
    case before(SessionID)
    case after(SessionID)
    case up
    case down

    private enum BeforeCodingKeys: String, CodingKey { case _0 = "session" }
    private enum AfterCodingKeys: String, CodingKey { case _0 = "session" }
}

/// Where `moveWindow` puts its target Window: before or after another Window of the same Session.
public enum WindowPlacement: Codable, Hashable, Sendable {
    case before(WindowID)
    case after(WindowID)

    private enum BeforeCodingKeys: String, CodingKey { case _0 = "window" }
    private enum AfterCodingKeys: String, CodingKey { case _0 = "window" }
}

public enum EnvironmentCommand: Codable, Hashable, Sendable {
    /// The open Topics.
    case list
    /// The target's open Topic, with its live Sessions, Windows, Panes and Agents. It changes nothing.
    case show
    /// Every live Session and the Board, in the order that Muxify shows them. It takes no target and changes
    /// nothing.
    case environmentShow
    /// An Empty Topic. It starts no Session and reads no target or caller, so it works outside tmux. A Session comes
    /// with `addSession`, and a Pane moves into a new Topic with `move(to: .newTopic)`.
    ///
    /// With `after`, which `unpin` and `unbenchTopic` take too, the card also goes after that sort key: the last one above
    /// the Bench line of any machine that the client shows (ADR 0152). Needs `place-after`.
    case create(title: String, after: SortKey? = nil)
    /// Adds a Session for `sessionPath` to the target's Topic. `name` starts the Session's name, and a name that a
    /// Session has gets `+2`. `chosenName` is the Session's exact name in the Topic: when the Topic has a Session with
    /// that name, the command finds it and adds nothing, so the command can run again. `command` is typed into the
    /// first Pane of a Session that the request makes, after its Worktree's postCreate, so the shell stays when it ends.
    case addSession(sessionPath: String, workingCopy: TopicWorkingCopyChoice, name: String? = nil, chosenName: String? = nil,
                    command: [String]? = nil)
    /// Empty `choices` take the default choice for each Session.
    case settle(choices: [TopicSettleSession])
    case forget(choices: [TopicSettleSession], worktrees: [String])
    /// Forgets every Settled Topic that was Settled more than `olderThan` days before `asOf`, as `SettledAge` counts
    /// days, with one write of the records. It keeps their Worktrees, and a Settled Topic has no live Session to stop.
    /// The palette sends the time at which it listed the Topics, so it forgets the set the user reviewed; nil is now.
    /// With `topics`, the ones that it listed, it forgets those that are Settled since the same time as in the list, and
    /// does not count days: a Host's time zone can differ. An older Host ignores `topics`.
    case forgetSettled(olderThan: Int, asOf: Date?, topics: [SettledTopic]? = nil)
    /// Moves the target Session, Window or Pane. A Pane in a shared Window leaves the other Panes there.
    case move(to: TopicDestination)
    /// Takes the target's Session out of its Topic. The Topic forgets it, so Reopen does not make it again.
    case removeFromTopic
    /// Takes the target Session out of its Topic and kills it. Of the Worktrees in `worktrees`, it removes the clean
    /// one that the Topic made for that Session, as Forget does.
    case removeAndKill(worktrees: [String])
    case rename(title: String)
    /// Creates the remembered Sessions, Windows, Tabs and Agents of a Dormant or Settled Topic again. With a
    /// `board_session` target, it creates the Session of a Dormant Board Session again, and shows a live one.
    case reopen
    /// Creates one Session with one shell Window in each SessionPath that a Dormant or Settled Topic remembers. With a
    /// `board_session` target, it creates the Session of a Dormant Board Session again with one shell Window; a live
    /// one fails, as a live Topic does.
    case startFresh
    /// Puts the target Session before or after another Session of its Topic, or one place up or down. From then on
    /// the Topic keeps its Sessions in the order the user gave them. `up` and `down` on a Board Session, which is in
    /// no Topic, move its card, as `moveCard` does, also when a `board_session` target names a Dormant one. `up` on a
    /// Session in no Topic that has no card makes it a Board Session directly above the Bench line.
    case moveSession(to: TopicSessionPlacement)
    /// The target Topic lists its Sessions by when tmux created them again, in the Config's order.
    case sortSessions
    /// Sets the Topic Note of the target's open Topic; nil clears it. The record keeps the Note as one line, and text
    /// with no words clears it too. It changes nothing in tmux.
    case note(String?)
    /// A tmux Window in the target's Session, in the folder of the target's Window. A `.topic` target names the
    /// Topic's only live Session; with none or more than one the request fails. It never makes a Session.
    /// `command` runs in place of the default shell.
    ///
    /// With `directory`, the Window opens in that folder, in the Topic's Session for it: the Session of the caller's
    /// current Window when the Topic has several there, else the one added first. A Topic with no Session there gets
    /// one, as `addSession` makes it, and the Window is its first. The target names the Topic: a `.topic` target, or
    /// the Topic of the target's Window, so a Topic with several Sessions does not fail.
    case newWindow(command: [String]?, directory: String? = nil)
    /// A No Topic Session in the folder `sessionPath`. `name` nil takes the Session Path's name. A name that a
    /// Session has gets +2, +3, and so on. `command` is typed into the Session's first Pane, as for `addSession`.
    case newSession(sessionPath: String, name: String?, command: [String]? = nil)
    /// Renames the target's Session. A Session in an open Topic keeps the Topic's slug after the name, and a name
    /// that another Session has gets +2.
    case renameSession(name: String)
    /// Renames the target's Window.
    case renameWindow(name: String)
    /// Puts the target's Window before or after another Window of its Session. The Session keeps its current Window.
    case moveWindow(to: WindowPlacement)
    /// Zooms the target Pane, or the current Pane of the target Window, or ends the Zoom of its Window.
    case zoomPane
    /// Closes the target Pane, or the current Pane of the target Window, with `kill-pane`. tmux closes the Window with
    /// its last Pane. With `expectedPaneIDs`, only while the Window's Panes are those. With `ifIdle`, only while the
    /// Pane has an interactive shell and no other program, also no job; else it fails with `pane_busy`. A Topic record
    /// remembers what is left. Needs `kill-pane`.
    case killPane(ifIdle: Bool)
    /// Kills the target's Window. With `expectedPaneIDs`, only while its Panes are the ones the user reviewed. A Topic
    /// record remembers what is left.
    case killWindow
    /// Kills the target's whole Session, with the same rules as `killWindow`.
    case killSession
    /// Puts the edits on the Browser Tabs of the target Window, all or none, answered as `EditedTabs`. Needs `edit-tabs`.
    case editTabs([TabEdit])
    /// Pins or unpins the card of the target's open Topic, or of the target's Board Session, also when a
    /// `board_session` target names a Dormant one. Pin puts it last among the Pinned cards; Unpin puts it last above
    /// the Bench line. A card that already has that Pin does not change.
    case pin
    case unpin(after: SortKey? = nil)
    /// Moves the card of the target's Topic, or of the target's Board Session, one card up or down in the list of the cards
    /// with its Pin (the Bench line is a neighbour), or next to another card.
    case moveCard(CardMove)
    /// Puts the card of the target's Topic or Board Session at this sort key (ADR 0139), on the scale of every Host. A key
    /// below or at the Bench line's is above the line, a key past it is on the Bench, as a move across the line puts the
    /// card there. A Pinned card stays Pinned and moves among the Pinned cards. A key that another card has gives a key
    /// right after that card. Needs a client that declared `sort-keys`.
    case putCard(key: SortKey)
    /// Moves the Bench line (ADR 0106). A Board Session that goes below it leaves the Board. It takes no target. Needs a
    /// client that declared `bench-line`.
    case moveBenchLine(BenchLineMove)
    /// Choose Unbenched (ADR 0107): `cards` go above the Bench line in this order, and every other card that is not Pinned
    /// goes below it in its order. A Board Session that was above and is not chosen leaves the Board. It takes no target.
    case chooseUnbenched([BoardCardRef])
    /// An older client's Choose In Play, which the Host runs as `chooseUnbenched` with the same cards, in the order that the client sends
    /// (ADR 0106). Protocol 3 removes it.
    case chooseInPlay([BoardCardRef])
    /// The Benched Topic `with` takes the position of the target's card, which must be above the Bench line. The target's card goes
    /// to the end of the list, and a Board Session leaves the Board.
    case replaceFromBench(with: BoardCardRef)
    /// Unbench (ADR 0106): the target's Topic or Board Session below the Bench line goes last above it. A target Session in
    /// no Topic gets a row in the state database, which makes it a Board Session directly above the line. A card above the
    /// line does not change.
    case unbenchTopic(after: SortKey? = nil)
    /// An older client's Make a Guest, which the Host runs as `unbenchTopic`. Protocol 3 removes it.
    case makeGuest
    /// Bench: the target's Topic above the Bench line goes first below it. A target Board Session, live or Dormant, leaves
    /// the Board, and the other cards keep their positions.
    case benchTopic
    /// An older client's fill of an In Play place (ADR 0106). The Board has no Open Place, so the Host refuses it with
    /// `place_not_open`. Protocol 3 removes it.
    case fillOpenPlace(place: Int)
    /// Marks the `scope` of the target Read or Unread: the Topic Unread of a Topic, and each Agent there that
    /// `change` applies to. `topicMark` changes only the Topic Unread.
    case markRead(ReadChange, scope: ReadScope)
    /// Marks every Topic and every Agent Read.
    case markAllRead
    /// Makes a Muxify Worktree called `name` from the checkout at `from`, else the folder of the caller's Pane, with
    /// its Worktree setup, and a No Topic Session `<repository>/<name>` in it whose first Window runs postCreate
    /// (ADR 0062). `.head` checks out the local branch `name` when it exists, else makes it at HEAD. `open` switches
    /// the host's client to the Session.
    case createWorktree(name: String, from: String?, start: WorktreeStart, open: Bool)
    /// Removes the Muxify Worktree that `worktree` names by its id, path or name, after its preDelete hooks. `kill`
    /// stops the Sessions that use it; `force` removes it with changes or after a failed hook. The branch stays.
    case removeWorktree(String, kill: Bool, force: Bool)
    /// The Muxify Worktrees of the repository of `from`, else of the caller's Pane; `all`, or no folder, lists every one.
    case listWorktrees(all: Bool, from: String?)

    private enum CodingKeys: String, CodingKey {
        case list, show, create, settle, forget, move, rename, reopen, note
        case environmentShow = "environment_show"
        case startFresh = "start_fresh"
        case forgetSettled = "forget_settled"
        case moveSession = "move_session"
        case sortSessions = "sort_sessions"
        case addSession = "add_session"
        case removeFromTopic = "remove_from_topic"
        case removeAndKill = "remove_and_kill"
        case newWindow = "new_window"
        case newSession = "new_session"
        case renameSession = "rename_session"
        case renameWindow = "rename_window"
        case moveWindow = "move_window"
        case zoomPane = "zoom_pane"
        case killPane = "kill_pane"
        case killWindow = "kill_window"
        case killSession = "kill_session"
        case editTabs = "edit_tabs"
        case pin, unpin
        case moveCard = "move_card"
        case putCard = "put_card"
        case chooseInPlay = "choose_in_play"
        case chooseUnbenched = "choose_unbenched"
        case moveBenchLine = "move_bench_line"
        case unbenchTopic = "unbench_topic"
        case replaceFromBench = "replace_from_bench"
        case makeGuest = "make_guest"
        case benchTopic = "bench_topic"
        case fillOpenPlace = "fill_open_place"
        case markRead = "mark_read"
        case markAllRead = "mark_all_read"
        case createWorktree = "create_worktree"
        case removeWorktree = "remove_worktree"
        case listWorktrees = "list_worktrees"
    }

    private enum RemoveWorktreeCodingKeys: String, CodingKey {
        case _0 = "worktree"
        case kill, force
    }

    private enum NewSessionCodingKeys: String, CodingKey {
        case sessionPath = "directory"
        case name
        case command
    }

    private enum AddSessionCodingKeys: String, CodingKey {
        case sessionPath = "directory"
        case name
        case workingCopy = "working_copy"
        case chosenName = "chosen_name"
        case command
    }

    private enum ForgetSettledCodingKeys: String, CodingKey {
        case olderThan = "older_than"
        case asOf = "as_of"
        case topics
    }
    private enum KillPaneCodingKeys: String, CodingKey { case ifIdle = "if_idle" }
    private enum EditTabsCodingKeys: String, CodingKey { case _0 = "edits" }
    private enum NoteCodingKeys: String, CodingKey { case _0 = "text" }
    private enum MoveCardCodingKeys: String, CodingKey { case _0 = "move" }
    private enum ChooseInPlayCodingKeys: String, CodingKey { case _0 = "cards" }
    private enum ChooseUnbenchedCodingKeys: String, CodingKey { case _0 = "cards" }
    private enum MoveBenchLineCodingKeys: String, CodingKey { case _0 = "move" }
    private enum ReplaceFromBenchCodingKeys: String, CodingKey { case with }
    private enum FillOpenPlaceCodingKeys: String, CodingKey { case place }
    private enum MarkReadCodingKeys: String, CodingKey {
        case _0 = "change"
        case scope
    }
}

extension EnvironmentCommand {
    /// The key that a card goes after, of a command that puts one last above the Bench line.
    var after: SortKey? {
        switch self {
        case .create(_, let after), .unpin(let after), .unbenchTopic(let after): after
        default: nil
        }
    }

    /// The command with the last key above the Bench line of every shown machine (ADR 0152). A command that puts no card
    /// there does not change, and a key that a Host would refuse is left out.
    public func placed(after key: SortKey?) -> EnvironmentCommand {
        guard let key, key.rawValue.count <= SortKey.longestPut else { return self }
        return switch self {
        case .create(let title, _): .create(title: title, after: key)
        case .unpin: .unpin(after: key)
        case .unbenchTopic: .unbenchTopic(after: key)
        default: self
        }
    }
}

public struct EnvironmentRequest: Codable, Hashable, Sendable {
    /// No request JSON crosses a process today: the CLI runs the service in its own process, and the app builds each
    /// request from the muxify://topic URL. So it stayed 2 when `create` and `new_worktree` changed (ADR 0039). Raise
    /// it for a change that an older reader would misread once JSON crosses a process.
    public static let currentVersion = 2

    public var version: Int
    public var command: EnvironmentCommand
    /// Nil: the caller's Pane, when the command needs a target.
    public var target: EnvironmentTarget?
    public var caller: TopicCaller?
    /// Settle and Forget require these live Sessions to match the confirmation the user reviewed.
    public var expectedSessionIDs: [String]?
    /// Kill requires these Panes to be the ones that the target has, as the user reviewed them.
    public var expectedPaneIDs: Set<PaneID>?
    /// The Request id of a write that a Host Server applies one time, however often it is sent (ADR 0093). Only a
    /// client that declared the `request` capability sends it; nil for every other caller.
    public var request: RequestID?
    /// The person who sends a Reopen or a Start Fresh says that it may make a removed Worktree again, whatever
    /// `worktrees.recreate_on_reopen` is. The wire key is optional, and an older peer ignores it: no key means no consent.
    public var recreateWorktrees: Bool

    public init(_ command: EnvironmentCommand, target: EnvironmentTarget? = nil, caller: TopicCaller? = nil, expectedSessionIDs: [String]? = nil,
                expectedPaneIDs: Set<PaneID>? = nil, request: RequestID? = nil, recreateWorktrees: Bool = false) {
        version = Self.currentVersion
        self.command = command
        self.target = target
        self.caller = caller
        self.expectedSessionIDs = expectedSessionIDs
        self.expectedPaneIDs = expectedPaneIDs
        self.request = request
        self.recreateWorktrees = recreateWorktrees
    }

    private enum CodingKeys: String, CodingKey {
        case version, command, target, caller, request
        case expectedSessionIDs = "expected_session_ids"
        case expectedPaneIDs = "expected_pane_ids"
        case recreateWorktrees = "recreate_worktrees"
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        command = try values.decode(EnvironmentCommand.self, forKey: .command)
        let key: SortKey? = if case .putCard(let key) = command { key } else { command.after }
        if let key, key.rawValue.count > SortKey.longestPut {
            throw DecodingError.dataCorruptedError(forKey: .command, in: values,
                                                   debugDescription: "a card's key is at most \(SortKey.longestPut) characters")
        }
        target = try values.decodeIfPresent(EnvironmentTarget.self, forKey: .target)
        caller = try values.decodeIfPresent(TopicCaller.self, forKey: .caller)
        expectedSessionIDs = try values.decodeIfPresent([String].self, forKey: .expectedSessionIDs)
        expectedPaneIDs = try values.decodeIfPresent(Set<PaneID>.self, forKey: .expectedPaneIDs)
        request = try values.decodeIfPresent(RequestID.self, forKey: .request)
        recreateWorktrees = try values.decodeIfPresent(Bool.self, forKey: .recreateWorktrees) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(version, forKey: .version)
        try values.encode(command, forKey: .command)
        try values.encodeIfPresent(target, forKey: .target)
        try values.encodeIfPresent(caller, forKey: .caller)
        try values.encodeIfPresent(expectedSessionIDs, forKey: .expectedSessionIDs)
        try values.encodeIfPresent(expectedPaneIDs, forKey: .expectedPaneIDs)
        try values.encodeIfPresent(request, forKey: .request)
        if recreateWorktrees { try values.encode(true, forKey: .recreateWorktrees) }
    }
}

/// A Worktree that Reopen made again, as the answer tells the caller.
public struct MadeWorktree: Codable, Hashable, Sendable {
    public var path: String
    public var branch: String

    public init(path: String, branch: String) {
        self.path = path
        self.branch = branch
    }
}

/// An open Topic in a list.
public struct TopicSummary: Codable, Hashable, Sendable {
    public var id: String
    public var label: String
    /// Always `[]`: the key stays for a peer that reads it (ADR 0132).
    public var tags = RetiredTags()
    public var pinned: Bool

    public init(id: String, label: String, pinned: Bool = false) {
        self.id = id
        self.label = label
        self.pinned = pinned
    }

    public init(record: TopicRecord, labels: TopicLabels) {
        self.init(id: record.id, label: labels.label(of: record), pinned: record.isPinned)
    }
}

/// What a request changed.
public struct TopicChange: Codable, Hashable, Sendable {
    /// The Topic whose record the request wrote; nil when it changed only tmux.
    public var topicID: String?
    public var created: Bool
    public var shown: Location?
    /// What the request made in tmux, so the next request can name it. Nil when it made nothing.
    public var session: SessionID?
    /// The full tmux name of `session`.
    public var sessionName: String?
    public var window: WindowID?
    /// The first Pane of `window`.
    public var pane: PaneID?
    /// The Agent Panes that a Kill stopped.
    public var stopped: [PaneID]?
    /// The Muxify Worktree that the request made or removed.
    public var worktreeID: String?
    /// What the Worktree's sync or preDelete hooks printed.
    public var output: String?
    /// The Worktrees that a Reopen or a Start Fresh made again, which the caller reports. Nil when it made none, and in an
    /// answer from an older Host.
    public var madeWorktrees: [MadeWorktree]?

    public init(topicID: String?, created: Bool = false, shown: Location? = nil, session: SessionID? = nil, sessionName: String? = nil,
                window: WindowID? = nil, pane: PaneID? = nil, stopped: [PaneID]? = nil, worktreeID: String? = nil, output: String? = nil,
                madeWorktrees: [MadeWorktree]? = nil) {
        self.topicID = topicID
        self.created = created
        self.shown = shown
        self.session = session
        self.sessionName = sessionName
        self.window = window
        self.pane = pane
        self.stopped = stopped
        self.worktreeID = worktreeID
        self.output = output
        self.madeWorktrees = madeWorktrees
    }

    private enum CodingKeys: String, CodingKey {
        case created, shown, session, window, pane, stopped, output
        case madeWorktrees = "made_worktrees"
        case topicID = "topic_id"
        case sessionName = "session_name"
        case worktreeID = "worktree_id"
    }
}

/// A failure is data, not a thrown error, so every transport can send it.
public struct TopicFailure: Error, Codable, Hashable, Sendable, CustomStringConvertible {
    /// An open set: a newer writer may send a kind that an older reader does not know.
    public struct Kind: RawRepresentable, Codable, Hashable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
        public func encode(to encoder: Encoder) throws {
            var value = encoder.singleValueContainer()
            try value.encode(rawValue)
        }

        public static let topicUnavailable = Kind(rawValue: "topic_unavailable")
        public static let topicMembershipChanged = Kind(rawValue: "topic_membership_changed")
        public static let topicAmbiguous = Kind(rawValue: "topic_ambiguous")
        public static let sourceHasNoTopic = Kind(rawValue: "source_has_no_topic")
        public static let sourceUnavailable = Kind(rawValue: "source_unavailable")
        public static let noTarget = Kind(rawValue: "no_target")
        public static let unsupported = Kind(rawValue: "unsupported")
        public static let sessionPathUnavailable = Kind(rawValue: "session_path_unavailable")
        public static let duplicateSession = Kind(rawValue: "duplicate_session")
        public static let tmuxFailed = Kind(rawValue: "tmux_failed")
        public static let gitFailed = Kind(rawValue: "git_failed")
        public static let storeBusy = Kind(rawValue: "store_busy")
        public static let storeFailed = Kind(rawValue: "store_failed")
        public static let branchUnavailable = Kind(rawValue: "branch_unavailable")
        public static let branchCheckedOut = Kind(rawValue: "branch_checked_out")
        public static let chooseSession = Kind(rawValue: "choose_session")
        public static let topicEmpty = Kind(rawValue: "topic_empty")
        public static let topicsUnavailable = Kind(rawValue: "topics_unavailable")
        public static let sessionNameInvalid = Kind(rawValue: "session_name_invalid")
        public static let panesChanged = Kind(rawValue: "panes_changed")
        /// A Close Pane for an idle Pane only found a program there.
        public static let paneBusy = Kind(rawValue: "pane_busy")
        /// The Window cannot hold the Tabs that the edits ask for.
        public static let tabsRefused = Kind(rawValue: "tabs_refused")
        public static let cardAtEnd = Kind(rawValue: "card_at_end")
        public static let sessionAtEnd = Kind(rawValue: "session_at_end")
        public static let cardHidden = Kind(rawValue: "card_hidden")
        public static let windowNotInSession = Kind(rawValue: "window_not_in_session")
        /// What a client that did not declare `bench-line` reads as `cardNotAboveLine` (`BoardForm.failure`).
        public static let cardNotInPlay = Kind(rawValue: "card_not_in_play")
        /// What a client that did not declare `bench-line` reads as `cardNotBelowLine`.
        public static let cardNotBenched = Kind(rawValue: "card_not_benched")
        /// The card is not above the Bench line, or is Pinned (ADR 0106).
        public static let cardNotAboveLine = Kind(rawValue: "card_not_above_line")
        /// The card is not below the Bench line.
        public static let cardNotBelowLine = Kind(rawValue: "card_not_below_line")
        public static let cardPinned = Kind(rawValue: "card_pinned")
        /// An older Host refused to give a Board Session an In Play place. No Muxify sends it now; a reader still decodes it, until protocol 3 (ADR 0106).
        public static let placeNotOpen = Kind(rawValue: "place_not_open")
        public static let worktreeExists = Kind(rawValue: "worktree_exists")
        public static let worktreeUnavailable = Kind(rawValue: "worktree_unavailable")
        public static let worktreeAmbiguous = Kind(rawValue: "worktree_ambiguous")
        public static let worktreeInUse = Kind(rawValue: "worktree_in_use")
        public static let worktreeHasChanges = Kind(rawValue: "worktree_has_changes")
        public static let worktreeSetupInvalid = Kind(rawValue: "worktree_setup_invalid")
        public static let worktreeNameInvalid = Kind(rawValue: "worktree_name_invalid")
        /// Reopen must make a Worktree again, and neither the request nor the Config allows it.
        public static let worktreeRecreationRefused = Kind(rawValue: "worktree_recreation_refused")
        public static let hookFailed = Kind(rawValue: "hook_failed")
        /// The Request id names an earlier write with another command or other arguments (the CLI's exit status 3).
        public static let requestClash = Kind(rawValue: "request_clash")
        /// The Request changed the records and did not finish, and its command could apply the change twice (the
        /// CLI's exit status 4).
        public static let requestInDoubt = Kind(rawValue: "request_in_doubt")
        /// A request that changes nothing carried a Request id.
        public static let requestOnRead = Kind(rawValue: "request_on_read")
    }

    /// How far the request got before it failed.
    public enum Phase: String, Codable, Hashable, Sendable {
        case nothingChanged = "nothing_changed"
        /// The record was written, and some tmux changes may have run.
        case recordSaved = "record_saved"
        /// No record was written, but some tmux changes may have run.
        case changesStarted = "changes_started"
        /// Everything changed, but the host's client could not show the result.
        case selectionFailed = "selection_failed"

        /// What the user can expect to find changed. Every host shows it after the failure's message.
        public var summary: String {
            switch self {
            case .nothingChanged: return "No changes were made."
            case .recordSaved: return "The Topic record was saved. Some Session changes may have occurred."
            case .changesStarted: return "Some Session changes may have occurred."
            case .selectionFailed: return "The Topic changed, but Muxify could not select it."
            }
        }
    }

    public var kind: Kind
    public var phase: Phase
    public var message: String

    public init(kind: Kind, phase: Phase, message: String) {
        self.kind = kind
        self.phase = phase
        self.message = message
    }

    public var description: String { message }
}

/// A Muxify Worktree in a list, with what uses it now.
public struct MuxifyWorktreeSummary: Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var branch: String
    public var path: String
    public var repository: String
    public var base: String
    public var state: MuxifyWorktrees.State
    /// The live Sessions that have a Window or Pane in it.
    public var sessions: [String]
    /// The label of the open Topic that remembers a Session in it.
    public var topic: String?

    public init(record: MuxifyWorktreeRecord, state: MuxifyWorktrees.State, sessions: [String], topic: String?) {
        id = record.id
        name = record.name
        branch = record.branch
        path = record.path
        repository = record.repository
        base = record.base
        self.state = state
        self.sessions = sessions
        self.topic = topic
    }
}

/// What a Mark Read or Mark Unread changed.
public struct TopicReadChange: Codable, Hashable, Sendable {
    /// The Topics whose Topic Unread changed.
    public var topicIDs: [String]
    /// The Agent Panes whose Unread changed.
    public var paneIDs: [PaneID]
    /// The Status that each Agent of `paneIDs` had when the change was written. The app reads tmux only about once a
    /// second, so a Status that it did not read yet can be older than a Read: the app compares the next Statuses with
    /// these, and thus does not show an update that the Read covered as Unread again.
    public var agentStatuses: [PaneID: String]

    public init(topicIDs: [String] = [], paneIDs: [PaneID] = [], agentStatuses: [PaneID: String] = [:]) {
        self.topicIDs = topicIDs
        self.paneIDs = paneIDs
        self.agentStatuses = agentStatuses
    }

    private enum CodingKeys: String, CodingKey {
        case topicIDs = "topic_ids"
        case paneIDs = "pane_ids"
        case agentStatuses = "agent_statuses"
    }

    // The Statuses go as an object keyed by Pane id. An answer of an older Host has none.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        topicIDs = try values.decode([String].self, forKey: .topicIDs)
        paneIDs = try values.decode([PaneID].self, forKey: .paneIDs)
        let statuses = try values.decodeIfPresent([String: String].self, forKey: .agentStatuses) ?? [:]
        agentStatuses = Dictionary(uniqueKeysWithValues: statuses.compactMap { key, status in PaneID(rawValue: key).map { ($0, status) } })
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(topicIDs, forKey: .topicIDs)
        try values.encode(paneIDs, forKey: .paneIDs)
        if !agentStatuses.isEmpty {
            try values.encode(Dictionary(uniqueKeysWithValues: agentStatuses.map { ($0.key.rawValue, $0.value) }), forKey: .agentStatuses)
        }
    }
}

public enum EnvironmentResponse: Codable, Hashable, Sendable {
    case topics([TopicSummary])
    case topic(TopicDetail)
    case snapshot(EnvironmentSnapshot)
    case changed(TopicChange)
    case readChanged(TopicReadChange)
    case worktrees([MuxifyWorktreeSummary])
    case editedTabs(EditedTabs)
    case failed(TopicFailure)

    private enum CodingKeys: String, CodingKey {
        case topics, topic, snapshot, changed, failed, worktrees
        case readChanged = "read_changed"
        case editedTabs = "edited_tabs"
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if let topics = try values.decodeIfPresent([TopicSummary].self, forKey: .topics) { self = .topics(topics) }
        else if let topic = try values.decodeIfPresent(TopicDetail.self, forKey: .topic) { self = .topic(topic) }
        else if let snapshot = try values.decodeIfPresent(EnvironmentSnapshot.self, forKey: .snapshot) { self = .snapshot(snapshot) }
        else if let change = try values.decodeIfPresent(TopicChange.self, forKey: .changed) { self = .changed(change) }
        else if let change = try values.decodeIfPresent(TopicReadChange.self, forKey: .readChanged) { self = .readChanged(change) }
        else if let worktrees = try values.decodeIfPresent([MuxifyWorktreeSummary].self, forKey: .worktrees) { self = .worktrees(worktrees) }
        else if let edited = try values.decodeIfPresent(EditedTabs.self, forKey: .editedTabs) { self = .editedTabs(edited) }
        else { self = .failed(try values.decode(TopicFailure.self, forKey: .failed)) }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .topics(let topics): try values.encode(topics, forKey: .topics)
        case .topic(let topic): try values.encode(topic, forKey: .topic)
        case .snapshot(let snapshot): try values.encode(snapshot, forKey: .snapshot)
        case .changed(let change): try values.encode(change, forKey: .changed)
        case .readChanged(let change): try values.encode(change, forKey: .readChanged)
        case .worktrees(let worktrees): try values.encode(worktrees, forKey: .worktrees)
        case .editedTabs(let edited): try values.encode(edited, forKey: .editedTabs)
        case .failed(let failure): try values.encode(failure, forKey: .failed)
        }
    }
}
