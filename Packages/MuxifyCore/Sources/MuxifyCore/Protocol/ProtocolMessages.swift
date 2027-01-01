import Foundation

// The messages of the Host Server protocol: the Mac app and `muxify server` speak it over one SSH channel, and a test
// over a pair of pipes. Each frame is one line of JSON (ADR 0085). The two sides agree on a protocol number and on
// capabilities, never on a build (ADR 0086). The JSON form of every message is a contract pinned by tests, and a
// fixtures folder per release keeps the older forms decodable.

/// The constants of the wire and of the version contract.
public enum HostProtocol {
    /// The server's first line. The client skips what a login shell prints before it.
    public static let magicLine = "MUXIFY-PROTOCOL"
    /// The longest frame, without its newline. A longer line is a protocol error that closes the channel.
    public static let maxFrameBytes = 16 * 1024 * 1024
    /// The most shell output that the client skips before the magic line.
    public static let maxPreambleBytes = 64 * 1024
    /// The largest chunk of a streamed response, before base64.
    public static let maxChunkBytes = 64 * 1024
    /// The protocols that this build speaks. Both ends started at 1; a bump needs an ADR. 2 adds the Mac's colours
    /// (`colours`) and the `focus` subscription, with no fallback to 1, so a Mac and a Host Server of different builds
    /// do not connect (ADR 0098).
    public static let supported: ClosedRange<Int> = 2...2
    /// What this build's Host Server adds to its protocol, declared in its `hello`. A client declares only what it
    /// uses, such as the Mac's `macCapabilities`.
    public static let capabilities: [String] = HostCapability.allCases.map(\.rawValue)
    /// What the Mac uses of a Host Server's capabilities.
    public static let macCapabilities: [String] = [HostCapability.statusLine.rawValue, HostCapability.board.rawValue, HostCapability.benchLine.rawValue,
                                                   HostCapability.conversation.rawValue,
                                                   HostCapability.approvals.rawValue, HostCapability.gitParts.rawValue,
                                                   HostCapability.turnSpans.rawValue, HostCapability.topicWindows.rawValue,
                                                   HostCapability.newSessionPath.rawValue, HostCapability.agentPhase.rawValue,
                                                   HostCapability.subagents.rawValue, HostCapability.tasks.rawValue, HostCapability.sortKeys.rawValue,
                                                   HostCapability.killPane.rawValue, HostCapability.request.rawValue, HostCapability.sayRequest.rawValue,
                                                   HostCapability.editTabs.rawValue, HostCapability.reopenTabs.rawValue,
                                                   HostCapability.placeAfter.rawValue]
    /// How long the client waits for the server's `hello`.
    public static let helloTimeout: TimeInterval = 10
    /// How long the server waits for any frame before it exits. Longer than the Mac's own master timeout
    /// (`ServerAliveInterval=15` × `ServerAliveCountMax=2`), so a server never exits while the Mac holds its master.
    public static let serverSilence: TimeInterval = 45
    /// A request or a Topic read that takes at least this long gets a line in the server's log, which the phone keeps
    /// beside its own lines of the Connection. A shorter one gets none, so a busy Mac does not fill that log.
    public static let slowLog: TimeInterval = 0.5
}

/// What a Host Server adds to its protocol's base (ADR 0086's change rule, ADR 0093). Each side sends a request case, a
/// subscription case or a key that a capability adds only when the other side's `hello` declared it, and the server
/// answers `unsupported` to one that a client sends without declaring it.
public enum HostCapability: String, CaseIterable, Sendable {
    /// An `environment` request may carry a Request id, which applies it one time however often it is sent.
    case request
    /// `subscribe { snapshot }`: the computed `environment show` view.
    case snapshot
    /// `subscribe { topic }`: one Topic's detail.
    case topicDetail = "topic-detail"
    /// `session_paths` with `query` or `topic`, and `visit_session_path`.
    case rankedSessionPaths = "ranked-session-paths"
    /// `browser_tabs`: a Window's stored Browser Tabs.
    case browserTabs = "browser-tabs"
    /// `status_line`: the Host Server's Listener hides tmux's status line in the Terminal's Sessions (ADR 0099).
    case statusLine = "status-line"
    /// The Board Sessions, which a tmux restart keeps and which sit above the Bench line or are Pinned: the
    /// `board_sessions` event of the `environment` subscription, `dormant_session` cards in `snapshot` items and
    /// `environment_show` answers, and the `board_session` target and card of an `environment` request, which `reopen`,
    /// `start_fresh`, `bench_topic` and the card moves take. A client
    /// that did not declare it gets no `board_sessions` event, and no card for a Dormant Board Session; it still gets a
    /// live one as a `session` card, and, by the old-client mapping that protocol 3 removes (ADR 0106), an Open Place
    /// card for a Dormant one in an In Play place.
    case board
    /// `go_to`: the Mac app's whole Go to… list, and `visit_session`: a visit to a Session (ADR 0105).
    case goTo = "go-to"
    /// The movable Bench line (ADR 0106): the `bench_line` event of the `environment` subscription, `unpinned: {kind:
    /// "bench_line", above, below}` in `snapshot` items and `environment_show` answers, the failure kinds
    /// `card_not_above_line` and `card_not_below_line`, and the requests `unbench_topic`, `move_bench_line` and
    /// `choose_unbenched`. A client that did not declare it gets no `bench_line` event: its
    /// `unpinned` is `in_play` with the cards above the line as `places`, no `guests`, and the cards below as `bench`
    /// (`LegacySnapshot`). The Host runs its `make_guest` as Unbench and its `choose_in_play` as Choose
    /// Unbenched…, and refuses its `fill_open_place`. A client with `board` gets no `open_place` card. It implies `board`.
    case benchLine = "bench-line"
    /// `subscribe { conversation }`: an Agent's conversation as Entries and Markers, with `conversation_entries` for older
    /// or whole Entries (ADR 0109). A client that did not declare it shows the Terminal View only.
    case conversation
    /// The Approvals of a conversation (ADR 0110, ADR 0112): the `watch` key of `subscribe { conversation }`,
    /// `head.approvals`, the `approval` and `approval_closed` items, and `answer`. A client that did not declare it gets
    /// none of them, and its subscription never holds a hook.
    case approvals
    /// The Git View's reads in parts (ADR 0122): the `changes`, `branches`, `history` and `stashes` cases of a `git`
    /// request, which answer the Changes, Branches, History and Stashes parts, and the later `untracked` and `divergence`
    /// cases, which answer the untracked files' line counts and each branch's ahead and behind HEAD. The Mac sends them
    /// only to a server that declared it; an older server's Git View reads `status` alone and takes all of them from that.
    case gitParts = "git-parts"
    /// `turn` items in a Conversation Feed and `turns` in a `conversation_entries` range reply.
    case turnSpans = "turn-spans"
    /// The `directory` key of the `new_window` command of an `environment` request (ADR 0128): the Window opens in the
    /// Topic's Session for that folder. A server that did not declare it would open the Window in the current Session
    /// and say nothing, so the Mac and the phone send the key only to a server that declared it, and the server answers
    /// `unsupported` to a client that sends it without declaring it.
    case topicWindows = "topic-windows"
    /// `make_session_path`: a new folder in one of the `sessions.paths` roots on the Host (`NewSessionPath`). A Mac that
    /// finds it missing offers no New Folder row for this Host.
    case newSessionPath = "new-session-path"
    /// A starting Agent in `subscribe { conversation }` (ADR 0129): its kind in `head.agent`, and `head.starting`. A client
    /// that did not declare it gets `agent: null` for a starting Agent, so it does not offer Send to the Agent's start-up
    /// screen.
    case agentPhase = "agent-phase"
    /// The `subagents` item of a Pane's `subscribe { conversation }` (ADR 0131): every sub-agent of its conversation at
    /// every depth, and which of them run. A client that did not declare it gets no list, and shows no sub-agent as active.
    case subagents
    /// The `tasks` item of a Pane's `subscribe { conversation }` (ADR 0137): the background shells and Monitors that run now,
    /// of the Pane's Agent and of its sub-agents. A client that did not declare it gets no list, and counts no task.
    case tasks
    /// The sort keys of the Board (ADR 0139): `sort_key` on each card of the `snapshot` item and in the `unpinned` form
    /// of the Bench line, and the `put_card` request, which puts a card at a key. The `environment` events carry the keys
    /// too (ADR 0140): `sort_key` on each Topic record and Board Session, and on the `bench_line` event. A client that did
    /// not declare it gets no key, and its `put_card` is answered `unsupported`. It implies `bench-line`: a client declares both.
    case sortKeys = "sort-keys"
    /// The `request` key of `say`: a Request id that the Host Server answers again with the first answer and sends the
    /// text once for. A server that did not declare it would send the text each time, so the phone sends the key only to a
    /// server that declared it, and the server answers `unsupported` to a client that sends it without declaring it. A `say`
    /// with no `request` needs nothing new. It implies `conversation`.
    case sayRequest = "say-request"
    /// The `kill_pane` command of an `environment` request. A server that did not declare it does not know the command,
    /// so the Mac offers Close Pane only for a server that declared it.
    case killPane = "kill-pane"
    /// The `edit_tabs` command of an `environment` request: edits of a Window's Browser Tabs by their ids (ADR 0148), and the
    /// `set_browser_view` view command, which writes what the Window shows without its Tabs. A server that did not declare it takes only the whole list, with `set_browser`.
    case editTabs = "edit-tabs"
    /// The `reopen` edit of `edit_tabs`, and the closed Tabs that the server then keeps on the Window. The Mac sends edits
    /// only to a server that declared both, because its Reopen Closed Tab needs them. It implies `edit-tabs`.
    case reopenTabs = "reopen-tabs"
    /// The `after` key of the `create`, `unpin` and `unbench_topic` commands of an `environment` request (ADR 0152): the card
    /// goes last above the Bench line and after this sort key, the last one above the line of any machine that the client
    /// shows. A server that did not declare it would ignore the key, so a client sends it only to a server that declared
    /// it, and the server answers `unsupported` to a client that sends it without declaring it.
    case placeAfter = "place-after"
}

/// The `kind` of a frame.
public enum ProtocolKind: String, Codable, Sendable {
    case hello, request, item, end, cancel
}

/// What each side says first. The server's carries the protocols it speaks; the client's names the one it picked.
public struct ProtocolHello: Codable, Equatable, Sendable {
    /// The server's highest protocol, or the protocol that the client picked.
    public var protocolVersion: Int
    /// The server's lowest protocol. The client's `hello` has none.
    public var minProtocol: Int?
    /// The `muxify --version` line, `muxify <short-sha> <commit-unix-time>`. Never compared: it goes to Diagnostics
    /// and to the reason a window gives when it falls back to Sessions only.
    public var build: String
    /// What this side adds to its protocol. The other side sends only what this side declared.
    public var capabilities: [String]
    /// The client's only: the nonce of its App Window's Client marker, `@muxify_client_<nonce>`, so the server's
    /// `server` event can name that Client.
    public var nonce: String?
    /// The client's only: the id that the phone's Log puts on each line of this Connection, such as `c7f3`. The
    /// server names it in its own log, so the two logs read together.
    public var connection: String?

    public init(protocolVersion: Int, minProtocol: Int? = nil, build: String, capabilities: [String] = [], nonce: String? = nil,
                connection: String? = nil) {
        self.protocolVersion = protocolVersion
        self.minProtocol = minProtocol
        self.build = build
        self.capabilities = capabilities
        self.nonce = nonce
        self.connection = connection
    }

    /// The protocols that a server's `hello` offers.
    public var offered: ClosedRange<Int>? {
        let lowest = minProtocol ?? protocolVersion
        return lowest <= protocolVersion ? lowest...protocolVersion : nil
    }

    private enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol"
        case minProtocol = "min_protocol"
        case build, capabilities, nonce, connection
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        protocolVersion = try values.decode(Int.self, forKey: .protocolVersion)
        minProtocol = try values.decodeIfPresent(Int.self, forKey: .minProtocol)
        build = try values.decodeIfPresent(String.self, forKey: .build) ?? ""
        capabilities = try values.decodeIfPresent([String].self, forKey: .capabilities) ?? []
        nonce = try values.decodeIfPresent(String.self, forKey: .nonce)
        connection = try values.decodeIfPresent(String.self, forKey: .connection)
    }
}

/// Why a request ended without `ok`.
public enum ProtocolErrorCode: String, Codable, Sendable, CaseIterable {
    /// The receiver does not know the request.
    case unsupported
    /// The receiver knows the request, but its values do not decode or make no sense.
    case invalid
    /// The request was cancelled before it changed anything.
    case cancelled
    /// The channel ended, or a subscriber fell behind.
    case unavailable
    /// A domain failure, with MuxifyCore's message.
    case failed

    /// A code that a newer peer added reads as `failed`, so its message still reaches the user.
    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .failed
    }
}

/// The `error` of an `end`.
public struct ProtocolError: Error, Codable, Equatable, Sendable, LocalizedError {
    public var code: ProtocolErrorCode
    public var message: String
    /// The `TopicFailure` of a `failed` Environment request, so the Mac shows its phase and kind as the local path
    /// does. Optional, as every new key is.
    public var topicFailure: TopicFailure?

    public init(_ code: ProtocolErrorCode, _ message: String, topicFailure: TopicFailure? = nil) {
        self.code = code
        self.message = message
        self.topicFailure = topicFailure
    }

    private enum CodingKeys: String, CodingKey {
        case code, message
        case topicFailure = "topic_failure"
    }

    public var errorDescription: String? { message }

    /// Every waiting request fails with this when its channel ends. Nothing is replayed.
    public static let channelEnded = ProtocolError(.unavailable, "the connection to the Host Server ended")
}

/// The `ok` of a request that answers nothing: `{}`.
public struct ProtocolEmpty: Codable, Equatable, Sendable {
    public init() {}
}

/// One `item` of a streamed response: at most `HostProtocol.maxChunkBytes`, as base64.
public struct ProtocolChunk: Codable, Equatable, Sendable {
    public var data: Data

    public init(data: Data) { self.data = data }
}

/// A request that the Mac sends to the Host Server (ADR 0087): a typed MuxifyCore command or subscription, never
/// a script or a raw tmux command. Later releases add cases, each behind a capability or a protocol of its own. A case that this build does
/// not know is answered `unsupported`.
public enum HostRequest: Codable, Equatable, Sendable {
    /// Answers `ok`. The Mac sends one every 15 s when it has sent nothing else.
    case ping
    /// Answers `ok`, then the server exits.
    case shutdown
    /// A subscription: its items are events, the first holding the whole state.
    case subscribe(HostSubscription)
    /// An `EnvironmentRequest`, run by the Host's `EnvironmentService` and answered with its `EnvironmentResponse`.
    /// A failure ends `failed` with MuxifyCore's message.
    case environment(EnvironmentRequest)
    /// Unread on visit: clears the Unread marks of what the App Window shows. Answers `{}`.
    case markRead(MarkRead)
    /// One of the App Window's own tmux commands, answered with tmux's output as `ViewOutput`.
    case view(ViewCommand)
    /// The Sessions that Settle or Forget offers for a Topic, as the Host's `EnvironmentService` reads them now,
    /// answered as `TopicChoices`. A failure ends `failed` with its `TopicFailure`.
    case topicChoices(TopicChoicesRequest)
    /// New Worktree's start choices from a checkout on the Host (`git worktree list`, `for-each-ref`), answered as
    /// `WorktreeStarts`.
    case worktreeStarts(WorktreeStartsRequest)
    /// The Mac's Muxify Worktree rows that wait to move to this Host (ADR 0090). The server writes each as a record
    /// of the Host, as the import of the old record files does, and answers `AdoptedWorktrees`, one per row.
    case adoptWorktrees(AdoptWorktrees)
    /// The App Window of this channel now consumes `@muxify_open`: the server writes its own socket into
    /// `@muxify_browser_socket` (ADR 0091). Answers `{}`.
    case claimOpen
    /// The App Window of this channel no longer consumes `@muxify_open`: the server clears
    /// `@muxify_browser_socket` if it still names its own socket. Answers `{}`.
    case releaseOpen
    /// One of the Git View's reads, run by the Host's `GitReader`. A snapshot, log or remote answers as its value; a
    /// diff streams its text as chunks. A failure ends `failed` with the Git View's message.
    case git(GitRead)
    /// One of the Git View's writes that need no network, run by the Host's `GitWriter`, answered as `GitWritten`. A
    /// failure ends `failed` with git's words. It is never sent again: a channel that ends first leaves it unknown.
    case gitWrite(GitWrite)
    /// One of the Git View's commands that talk to a remote, run by the Host's `GitNetworkRunner`, answered as
    /// `GitWritten`. Each of git's and ssh's questions comes to the Mac as an `ask` of its operation while it runs. A
    /// cancelled question ends it `cancelled`; any other failure `failed` with git's words. It is never sent again.
    case gitNetwork(GitNetworkRequest)
    /// Session Path discovery on the Host, for New Session and Add Session, answered as `SessionPathsOutput`. With the
    /// `ranked-session-paths` capability it also answers Go to…'s rows (`RankedSessionPathsAnswer`) and a Topic's Add
    /// a Session rows (`TopicSessionPathsAnswer`).
    case sessionPaths(SessionPathsRequest)
    /// Records a visit to a folder, as `muxify session-paths visit` does. Answers `{}`. It needs `ranked-session-paths`.
    case visitSessionPath(VisitSessionPath)
    /// Makes a new folder that one of the Mac's `sessions.paths` roots makes a Session Path of, on the Host, as `muxify
    /// session-paths new` does, answered as `MadeSessionPath`. A refusal or a failure ends `failed` with
    /// `NewFolderRefusal`'s words. An empty folder that is there already counts as made. Needs `new-session-path`.
    case makeSessionPath(MakeSessionPath)
    /// The Go to… list of the Mac app for the Host's state now, answered as `GoToAnswer`: the Topics, the Sessions and
    /// the Session Paths, ranked by the Go to… palette's rules, as `muxify go-to --json` prints them. Needs `go-to`.
    case goTo(GoToRequest)
    /// Records a visit to a Session, as a look at it in the app does and as `muxify go-to visit` does. Answers `{}`.
    /// Needs `go-to`.
    case visitSession(VisitSession)
    /// One chunk of an Attachment's upload, answered with the file's path on the Host as `UploadPath`. A failed chunk
    /// ends `failed` and the server deletes the partial file.
    case upload(UploadChunk)
    /// A Window's stored Browser Tabs (ADR 0084), answered as the JSON array that `muxify browser tabs --window <id>
    /// --json` prints when no Mac serves the Window. The server never asks a client for them. A target that names no
    /// Window ends `failed` with the CLI's message. Needs `browser-tabs`.
    case browserTabs(BrowserTabsRequest)
    /// The Mac's Terminal colours, which the Host Server's Listener writes as Colour Reports by the rules that it
    /// writes them on the Mac (ADR 0098); none stops its writes, as for an App Window that is not key. With a
    /// `window`, it writes every Pane of that Window now, as the Mac decided after a `focus` event; without one, every
    /// Pane of the Session that the Terminal shows. Answers `{}`. Protocol 2's base.
    case colours(ColoursRequest)
    /// Whether the Mac's header shows the Session and its Windows, so that the Host Server's Listener hides tmux's status
    /// line in each Session that the Terminal moves to, or gives it back to every Session that Muxify hid it in
    /// (ADR 0099). Answers `{}`. Needs `status-line`: a Mac sends it only to a server that declared it, and an older
    /// server's Sessions keep their status line.
    case statusLine(StatusLineRequest)
    /// Older Entries of a conversation that a `conversation` subscription follows, or one Entry whole, answered as
    /// `ConversationEntries`. Needs `conversation`.
    case conversationEntries(ConversationEntriesRequest)
    /// An answer to an open Approval, answered `ApprovalAnswerResult`: `{}` when it won, else its refusal. Needs
    /// `approvals`.
    case answer(ApprovalAnswer)
    /// Text for the Agent of a conversation whose Chat Adapter offers `say`, answered `ConversationSaid`. Needs
    /// `conversation`.
    case say(ConversationSay)

    /// Every capability that the client must have declared for the server to serve this request: `capability`, and
    /// `topic-windows` for a `new_window` with a `directory`, `sort-keys` and `bench-line` for a `put_card`,
    /// `place-after` for a command with `after`, and
    /// `kill-pane` for a `kill_pane`, and `edit-tabs` for an `edit_tabs` or a `set_browser_view`, with `reopen-tabs` for a
    /// `reopen`.
    public var capabilities: [HostCapability] {
        var needed = capability.map { [$0] } ?? []
        if case .environment(let request) = self, case .newWindow(_, .some) = request.command { needed.append(.topicWindows) }
        if case .environment(let request) = self, case .putCard = request.command { needed += [.sortKeys, .benchLine] }
        if case .environment(let request) = self, request.command.after != nil { needed.append(.placeAfter) }
        if case .environment(let request) = self, case .killPane = request.command { needed.append(.killPane) }
        if case .environment(let request) = self, case .editTabs(let edits) = request.command {
            needed.append(.editTabs)
            if edits.contains(where: \.isReopen) { needed.append(.reopenTabs) }
        }
        if case .view(.setBrowserView) = self { needed.append(.editTabs) }
        if case .say(let say) = self, say.request != nil { needed.append(.sayRequest) }
        return needed
    }

    /// The capability that the client must have declared for the server to serve this request; nil for the
    /// protocol's base. A new case does not compile until it chooses.
    public var capability: HostCapability? {
        switch self {
        case .environment(let request): return request.request == nil ? nil : .request
        case .sessionPaths(let request): return request.ask.capability
        case .visitSessionPath: return .rankedSessionPaths
        case .makeSessionPath: return .newSessionPath
        case .goTo, .visitSession: return .goTo
        case .subscribe(let subscription): return subscription.capability
        case .browserTabs: return .browserTabs
        case .statusLine: return .statusLine
        case .conversationEntries, .say: return .conversation
        case .answer: return .approvals
        case .git(let read): return read.capability
        case .ping, .shutdown, .markRead, .view, .topicChoices, .worktreeStarts, .adoptWorktrees, .claimOpen, .releaseOpen, .gitWrite,
             .gitNetwork, .upload, .colours:
            return nil
        }
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case ping, shutdown, subscribe, environment
        case markRead = "mark_read"
        case view
        case topicChoices = "topic_choices"
        case worktreeStarts = "worktree_starts"
        case adoptWorktrees = "adopt_worktrees"
        case claimOpen = "claim_open"
        case releaseOpen = "release_open"
        case git
        case gitWrite = "git_write"
        case gitNetwork = "git_network"
        case sessionPaths = "session_paths"
        case visitSessionPath = "visit_session_path"
        case makeSessionPath = "make_session_path"
        case goTo = "go_to"
        case visitSession = "visit_session"
        case upload
        case browserTabs = "browser_tabs"
        case colours
        case statusLine = "status_line"
        case conversationEntries = "conversation_entries"
        case answer, say
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: ProtocolKey.self)
        guard let known = CodingKeys.allCases.first(where: { values.contains(ProtocolKey($0.rawValue)) }) else {
            let names = values.allKeys.map(\.stringValue).sorted().joined(separator: ", ")
            throw ProtocolError(.unsupported, "this muxify does not know the request \(names.isEmpty ? "{}" : names)")
        }
        let key = ProtocolKey(known.rawValue)
        switch known {
        case .ping: self = .ping
        case .shutdown: self = .shutdown
        case .subscribe: self = .subscribe(try values.decode(HostSubscription.self, forKey: key))
        case .environment: self = .environment(try values.decode(EnvironmentRequest.self, forKey: key))
        case .markRead: self = .markRead(try values.decode(MarkRead.self, forKey: key))
        case .view: self = .view(try values.decode(ViewCommand.self, forKey: key))
        case .topicChoices: self = .topicChoices(try values.decode(TopicChoicesRequest.self, forKey: key))
        case .worktreeStarts: self = .worktreeStarts(try values.decode(WorktreeStartsRequest.self, forKey: key))
        case .adoptWorktrees: self = .adoptWorktrees(try values.decode(AdoptWorktrees.self, forKey: key))
        case .claimOpen: self = .claimOpen
        case .releaseOpen: self = .releaseOpen
        case .git: self = .git(try values.decode(GitRead.self, forKey: key))
        case .gitWrite: self = .gitWrite(try values.decode(GitWrite.self, forKey: key))
        case .gitNetwork: self = .gitNetwork(try values.decode(GitNetworkRequest.self, forKey: key))
        case .sessionPaths: self = .sessionPaths(try values.decode(SessionPathsRequest.self, forKey: key))
        case .visitSessionPath: self = .visitSessionPath(try values.decode(VisitSessionPath.self, forKey: key))
        case .makeSessionPath: self = .makeSessionPath(try values.decode(MakeSessionPath.self, forKey: key))
        case .goTo: self = .goTo(try values.decode(GoToRequest.self, forKey: key))
        case .visitSession: self = .visitSession(try values.decode(VisitSession.self, forKey: key))
        case .upload: self = .upload(try values.decode(UploadChunk.self, forKey: key))
        case .browserTabs: self = .browserTabs(try values.decode(BrowserTabsRequest.self, forKey: key))
        case .colours: self = .colours(try values.decode(ColoursRequest.self, forKey: key))
        case .statusLine: self = .statusLine(try values.decode(StatusLineRequest.self, forKey: key))
        case .conversationEntries: self = .conversationEntries(try values.decode(ConversationEntriesRequest.self, forKey: key))
        case .answer: self = .answer(try values.decode(ApprovalAnswer.self, forKey: key))
        case .say: self = .say(try values.decode(ConversationSay.self, forKey: key))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .ping: try values.encode(ProtocolEmpty(), forKey: .ping)
        case .shutdown: try values.encode(ProtocolEmpty(), forKey: .shutdown)
        case .subscribe(let subscription): try values.encode(subscription, forKey: .subscribe)
        case .environment(let request): try values.encode(request, forKey: .environment)
        case .markRead(let mark): try values.encode(mark, forKey: .markRead)
        case .view(let command): try values.encode(command, forKey: .view)
        case .topicChoices(let choices): try values.encode(choices, forKey: .topicChoices)
        case .worktreeStarts(let request): try values.encode(request, forKey: .worktreeStarts)
        case .adoptWorktrees(let adopt): try values.encode(adopt, forKey: .adoptWorktrees)
        case .claimOpen: try values.encode(ProtocolEmpty(), forKey: .claimOpen)
        case .releaseOpen: try values.encode(ProtocolEmpty(), forKey: .releaseOpen)
        case .git(let read): try values.encode(read, forKey: .git)
        case .gitWrite(let write): try values.encode(write, forKey: .gitWrite)
        case .gitNetwork(let network): try values.encode(network, forKey: .gitNetwork)
        case .sessionPaths(let request): try values.encode(request, forKey: .sessionPaths)
        case .visitSessionPath(let visit): try values.encode(visit, forKey: .visitSessionPath)
        case .makeSessionPath(let make): try values.encode(make, forKey: .makeSessionPath)
        case .goTo(let request): try values.encode(request, forKey: .goTo)
        case .visitSession(let visit): try values.encode(visit, forKey: .visitSession)
        case .upload(let chunk): try values.encode(chunk, forKey: .upload)
        case .browserTabs(let request): try values.encode(request, forKey: .browserTabs)
        case .colours(let request): try values.encode(request, forKey: .colours)
        case .statusLine(let request): try values.encode(request, forKey: .statusLine)
        case .conversationEntries(let request): try values.encode(request, forKey: .conversationEntries)
        case .answer(let answer): try values.encode(answer, forKey: .answer)
        case .say(let say): try values.encode(say, forKey: .say)
        }
    }
}

/// A request that the Host Server sends to its Mac (ADR 0091): what a program on the Host sent the server's own
/// socket. Protocol 1's base, so it needs no capability. A Mac with no handler for it ends it `unavailable`.
public enum MacRequest: Codable, Equatable, Sendable {
    /// A Browser command, served by the Browsers of the App Window whose channel carried it. Its `end` is the
    /// `BrowserAgentReply`, except that a `png` comes as `ProtocolChunk` items of at most
    /// `HostProtocol.maxChunkBytes`, and its `end` is `{"png": ""}`.
    case browser(BrowserAgentRequest)
    /// A view verb: the App Window shows the target and comes to the front. Answers `{}`.
    case select(SelectRequest)
    /// git's or ssh's question from the askpass helper of a `git_network` request's operation, asked in the Git View
    /// that started it. Answers `AskAnswer`; a cancelled question ends `cancelled`, and an `ask` that no operation waits
    /// for ends `unavailable`.
    case ask(AskRequest)

    private enum CodingKeys: String, CodingKey, CaseIterable { case browser, select, ask }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: ProtocolKey.self)
        guard let known = CodingKeys.allCases.first(where: { values.contains(ProtocolKey($0.rawValue)) }) else {
            let names = values.allKeys.map(\.stringValue).sorted().joined(separator: ", ")
            throw ProtocolError(.unsupported, "this Muxify does not know the request \(names.isEmpty ? "{}" : names)")
        }
        let key = ProtocolKey(known.rawValue)
        switch known {
        case .browser: self = .browser(try values.decode(BrowserAgentRequest.self, forKey: key))
        case .select: self = .select(try values.decode(SelectRequest.self, forKey: key))
        case .ask: self = .ask(try values.decode(AskRequest.self, forKey: key))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .browser(let request): try values.encode(request, forKey: .browser)
        case .select(let request): try values.encode(request, forKey: .select)
        case .ask(let request): try values.encode(request, forKey: .ask)
        }
    }
}

/// What a `subscribe` request subscribes to. Later releases add cases.
public enum HostSubscription: Codable, Equatable, Sendable {
    /// The Host's Sessions, Topic records, Bench line, Board Sessions and server, as `EnvironmentItem`s keyed `session <id>`,
    /// `topic <id>`, `bench_line`, `board_sessions` and `server`.
    case environment
    /// The Host's Config, as `HostConfig` items keyed `config`: the whole Config each time, first at once, then
    /// after each change in its folders that changes it. One without `text` says the Host has no Config.
    case config
    /// A folder's repository, as `RepositoryEvent`s keyed `repository`: the first is the whole state, each later one a
    /// change of HEAD, the index or the working tree.
    case repository(RepositorySubscription)
    /// One Topic's detail, as `TopicDetailItem`s keyed `topic <id>`: the first is the current state, each later one
    /// the detail after a change of the Topic's record or of its Sessions, Windows or Panes. Needs `topic-detail`.
    case topic(TopicSubscription)
    /// The computed view, as `EnvironmentShown` items keyed `snapshot` with no `capabilities`: the JSON of
    /// `muxify environment show --json`, first at once, then each time it changes. Needs `snapshot`.
    case snapshot
    /// What the Host Server's Listener hears of the focus in the Window that the App Window's Terminal shows, as
    /// `FocusEvent`s keyed by their kind: the Mac decides whose screen made each and whether to write that Window
    /// (ADR 0098). Nothing comes first. Protocol 2's base.
    case focus
    /// One Agent's conversation, as `ConversationItem`s: a `head` and the last Entries first, then each Entry and Marker as
    /// the Agent writes it. Needs `conversation`.
    case conversation(ConversationSubscription)

    /// The capability that this subscription needs; nil for the protocol's base.
    public var capability: HostCapability? {
        switch self {
        case .environment, .config, .repository, .focus: return nil
        case .topic: return .topicDetail
        case .snapshot: return .snapshot
        case .conversation: return .conversation
        }
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case environment, config, repository, topic, snapshot, focus, conversation }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: ProtocolKey.self)
        guard let known = CodingKeys.allCases.first(where: { values.contains(ProtocolKey($0.rawValue)) }) else {
            let names = values.allKeys.map(\.stringValue).sorted().joined(separator: ", ")
            throw ProtocolError(.unsupported, "this muxify does not know the subscription \(names.isEmpty ? "{}" : names)")
        }
        switch known {
        case .environment: self = .environment
        case .config: self = .config
        case .repository: self = .repository(try values.decode(RepositorySubscription.self, forKey: ProtocolKey(known.rawValue)))
        case .topic: self = .topic(try values.decode(TopicSubscription.self, forKey: ProtocolKey(known.rawValue)))
        case .snapshot: self = .snapshot
        case .focus: self = .focus
        case .conversation: self = .conversation(try values.decode(ConversationSubscription.self, forKey: ProtocolKey(known.rawValue)))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .environment: try values.encode(ProtocolEmpty(), forKey: .environment)
        case .config: try values.encode(ProtocolEmpty(), forKey: .config)
        case .repository(let repository): try values.encode(repository, forKey: .repository)
        case .topic(let topic): try values.encode(topic, forKey: .topic)
        case .snapshot: try values.encode(ProtocolEmpty(), forKey: .snapshot)
        case .focus: try values.encode(ProtocolEmpty(), forKey: .focus)
        case .conversation(let conversation): try values.encode(conversation, forKey: .conversation)
        }
    }
}

// MARK: - The Conversation Feed

/// `subscribe { conversation }`: follow the Agent of a Pane, or a sub-agent, as `ConversationItem`s.
public struct ConversationSubscription: Codable, Equatable, Sendable {
    public var target: ConversationTarget
    /// The index of the last Entry that the client holds, or nil to open: the server sends the last
    /// `ConversationFeed.openCount` Entries. It counts only with the `have` of the conversation that the client holds.
    public var after: Int?
    /// The conversation id that `after` belongs to. When it is not the current id, the server sends the new `head` and
    /// ignores `after`.
    public var have: String?
    /// A Chat View shows the Pane, so the subscription holds the hooks of its Approvals. Only with `approvals`.
    public var watch: Bool

    public init(_ target: ConversationTarget, after: Int? = nil, have: String? = nil, watch: Bool = false) {
        self.target = target
        self.after = after
        self.have = have
        self.watch = watch
    }

    private enum CodingKeys: String, CodingKey { case pane, thread, after, have, watch }

    private struct Thread: Codable {
        var id: String
        var kind: AgentKind
        var parent: String
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if let pane = try values.decodeIfPresent(String.self, forKey: .pane) {
            target = .pane(pane)
        } else if let thread = try values.decodeIfPresent(Thread.self, forKey: .thread) {
            target = .thread(id: thread.id, kind: thread.kind, parent: thread.parent)
        } else {
            throw ProtocolError(.invalid, "a conversation subscription names a pane or a thread")
        }
        after = try values.decodeIfPresent(Int.self, forKey: .after)
        have = try values.decodeIfPresent(String.self, forKey: .have)
        watch = try values.decodeIfPresent(Bool.self, forKey: .watch) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch target {
        case .pane(let pane): try values.encode(pane, forKey: .pane)
        case .thread(let id, let kind, let parent): try values.encode(Thread(id: id, kind: kind, parent: parent), forKey: .thread)
        }
        try values.encode(after, forKey: .after)
        try values.encode(have, forKey: .have)
        try values.encode(watch, forKey: .watch)
    }
}

/// `conversation_entries`: Entries of the conversation with this id, which a `head` named. Entries `from` to `to`, both
/// included, at most `ConversationFeed.rangeCount`, cut as the pushed ones are; or one Entry `whole`, with its text up to
/// `ConversationFeed.wholeBytes`, where `clipped` stays set when it is longer.
public struct ConversationEntriesRequest: Codable, Equatable, Sendable {
    public enum Selection: Equatable, Sendable {
        case range(from: Int, to: Int)
        case whole(index: Int)
    }

    public var conversation: String
    public var selection: Selection

    public init(conversation: String, _ selection: Selection) {
        self.conversation = conversation
        self.selection = selection
    }

    private enum CodingKeys: String, CodingKey { case conversation, from, to, index, whole }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        conversation = try values.decode(String.self, forKey: .conversation)
        if try values.decodeIfPresent(Bool.self, forKey: .whole) == true {
            selection = .whole(index: try values.decode(Int.self, forKey: .index))
        } else {
            selection = .range(from: try values.decode(Int.self, forKey: .from), to: try values.decode(Int.self, forKey: .to))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(conversation, forKey: .conversation)
        switch selection {
        case .range(let from, let to):
            try values.encode(from, forKey: .from)
            try values.encode(to, forKey: .to)
        case .whole(let index):
            try values.encode(index, forKey: .index)
            try values.encode(true, forKey: .whole)
        }
    }
}

/// The answer to `conversation_entries`: the Entries in index order. A Transcript range includes the Turn Spans
/// of those Entries when the client declares `turn-spans`.
public struct ConversationEntries: Codable, Equatable, Sendable {
    public var entries: [ConversationEntry]
    public var turns: [TurnSpan]?

    public init(entries: [ConversationEntry], turns: [TurnSpan]? = nil) {
        self.entries = entries
        self.turns = turns
    }
}

/// `say`: `text` is the user's turn for the Agent of the conversation with this id, which a `head` named and whose
/// `verbs` hold `say`. `request` is optional and needs `say-request`: a second `say` with the same id, conversation and
/// text gets the first answer and sends nothing; the same id with another conversation or text is `invalid`.
public struct ConversationSay: Codable, Equatable, Sendable {
    public var conversation: String
    public var text: String
    public var request: RequestID?

    public init(conversation: String, text: String, request: RequestID? = nil) {
        self.conversation = conversation
        self.text = text
        self.request = request
    }
}

/// The answer to `say`: the index of the Entry that the Agent made of the text, when its Adapter knows it; the Entry itself
/// comes on the subscription.
public struct ConversationSaid: Codable, Equatable, Sendable {
    public var index: Int?

    public init(index: Int?) { self.index = index }

    private enum CodingKeys: String, CodingKey { case index }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encodeIfPresent(index, forKey: .index)
    }
}

/// A `conversation` item has one JSON key. `approval` and `approval_closed` require `approvals`.
/// `turn` requires `turn-spans`. `subagents` requires `subagents`, `tasks` requires `tasks`, and `thread_activity` goes only to a client that did
/// not declare `subagents` (ADR 0131).
extension ConversationItem: Codable {
    private enum CodingKeys: String, CodingKey {
        case head, entry, marker, turn, approval, subagents, tasks
        case approvalClosed = "approval_closed"
        case threadActivity = "thread_activity"
    }

    private struct ActivityBody: Codable {
        var thread: String
        var tools: Int
        var now: Subagent.Now?
    }

    private struct MarkerBody: Codable {
        var before: Int
        var kind: Marker.Kind
        var at: String?
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if let head = try values.decodeIfPresent(ConversationHead.self, forKey: .head) {
            self = .head(head)
        } else if let entry = try values.decodeIfPresent(ConversationEntry.self, forKey: .entry) {
            self = .entry(entry)
        } else if let marker = try values.decodeIfPresent(MarkerBody.self, forKey: .marker) {
            self = .marker(Marker(before: marker.before, kind: marker.kind, at: ConversationWireTime.parse(marker.at)))
        } else if let turn = try values.decodeIfPresent(TurnSpan.self, forKey: .turn) {
            self = .turn(turn)
        } else if let approval = try values.decodeIfPresent(Approval.self, forKey: .approval) {
            self = .approval(approval)
        } else if let closed = try values.decodeIfPresent(ApprovalClosed.self, forKey: .approvalClosed) {
            self = .approvalClosed(closed)
        } else if let activity = try values.decodeIfPresent(ActivityBody.self, forKey: .threadActivity) {
            self = .threadActivity(ThreadActivity(thread: activity.thread, tools: activity.tools, now: activity.now))
        } else if let subagents = try values.decodeIfPresent([Subagent].self, forKey: .subagents) {
            self = .subagents(subagents)
        } else if let tasks = try values.decodeIfPresent([BackgroundTask].self, forKey: .tasks) {
            self = .tasks(tasks)
        } else {
            throw ProtocolError(.unsupported, "this Muxify does not know the conversation item")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .head(let head): try values.encode(head, forKey: .head)
        case .entry(let entry): try values.encode(entry, forKey: .entry)
        case .marker(let marker):
            try values.encode(MarkerBody(before: marker.before, kind: marker.kind, at: marker.at.map(ConversationWireTime.format)), forKey: .marker)
        case .turn(let turn): try values.encode(turn, forKey: .turn)
        case .approval(let approval): try values.encode(approval, forKey: .approval)
        case .approvalClosed(let closed): try values.encode(closed, forKey: .approvalClosed)
        case .threadActivity(let activity):
            try values.encode(ActivityBody(thread: activity.thread, tools: activity.tools, now: activity.now), forKey: .threadActivity)
        case .subagents(let subagents): try values.encode(subagents, forKey: .subagents)
        case .tasks(let tasks): try values.encode(tasks, forKey: .tasks)
        }
    }
}

/// `parent` and `now` are absent when they are none.
extension Subagent: Codable {
    private enum CodingKeys: String, CodingKey { case thread, parent, title, name, running, tools, now }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(thread: try values.decode(String.self, forKey: .thread), parent: try values.decodeIfPresent(String.self, forKey: .parent),
                  title: try values.decode(String.self, forKey: .title), name: try values.decode(String.self, forKey: .name),
                  running: try values.decode(Bool.self, forKey: .running), tools: try values.decode(Int.self, forKey: .tools),
                  now: try values.decodeIfPresent(Now.self, forKey: .now))
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(thread, forKey: .thread)
        try values.encodeIfPresent(parent, forKey: .parent)
        try values.encode(title, forKey: .title)
        try values.encode(name, forKey: .name)
        try values.encode(running, forKey: .running)
        try values.encode(tools, forKey: .tools)
        try values.encodeIfPresent(now, forKey: .now)
    }
}

/// `owner` is absent for a task of the Pane's Agent.
extension BackgroundTask: Codable {
    private enum CodingKeys: String, CodingKey { case id, owner, kind, title }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try values.decode(String.self, forKey: .id), owner: try values.decodeIfPresent(String.self, forKey: .owner),
                  kind: try values.decode(Kind.self, forKey: .kind), title: try values.decode(String.self, forKey: .title))
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encodeIfPresent(owner, forKey: .owner)
        try values.encode(kind, forKey: .kind)
        try values.encode(title, forKey: .title)
    }
}

/// The Host sends this item only to a client that declares `turn-spans`.
struct ConversationTurn: Codable {
    let turn: TurnSpan
}

extension TurnSpan: Codable {
    private enum CodingKeys: String, CodingKey {
        case turn, started, ended, end
        case durationMs = "duration_ms"
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let started = try ConversationWireTime.style.parse(values.decode(String.self, forKey: .started))
        self.init(turn: try values.decode(Int.self, forKey: .turn), started: started,
                  ended: ConversationWireTime.parse(try values.decodeIfPresent(String.self, forKey: .ended)),
                  durationMs: try values.decodeIfPresent(Int.self, forKey: .durationMs),
                  end: try values.decodeIfPresent(End.self, forKey: .end))
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(turn, forKey: .turn)
        try values.encode(ConversationWireTime.format(started), forKey: .started)
        try values.encode(ended.map(ConversationWireTime.format), forKey: .ended)
        try values.encode(durationMs, forKey: .durationMs)
        try values.encode(end, forKey: .end)
    }
}

private enum ConversationWireTime {
    static let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    static func parse(_ text: String?) -> Date? {
        text.flatMap { try? style.parse($0) }
    }

    static func format(_ date: Date) -> String {
        // The format drops fractions below a millisecond. Round to the nearest millisecond first.
        style.format(date.addingTimeInterval(0.0005))
    }
}

// MARK: - Approvals

/// `call` and `thread` are `null` when they are none, as the contract writes them.
extension Approval: Codable {
    private enum CodingKeys: String, CodingKey { case id, kind, title, body, call, thread, terminal, options, questions }

    private struct Thread: Codable {
        var id: String
        var kind: AgentKind
        var title: String
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try values.decode(String.self, forKey: .id), kind: try values.decode(Kind.self, forKey: .kind),
                  title: try values.decode(String.self, forKey: .title), body: try values.decode(String.self, forKey: .body),
                  call: try values.decodeIfPresent(String.self, forKey: .call),
                  thread: try values.decodeIfPresent(Thread.self, forKey: .thread).map { ThreadRef(id: $0.id, kind: $0.kind, title: $0.title) },
                  terminal: try values.decode(Terminal.self, forKey: .terminal), options: try values.decode([Option].self, forKey: .options),
                  questions: try values.decodeIfPresent([Question].self, forKey: .questions) ?? [])
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(kind, forKey: .kind)
        try values.encode(title, forKey: .title)
        try values.encode(body, forKey: .body)
        try values.encode(call, forKey: .call)
        try values.encode(thread.map { Thread(id: $0.id, kind: $0.kind, title: $0.title) }, forKey: .thread)
        try values.encode(terminal, forKey: .terminal)
        try values.encode(options, forKey: .options)
        try values.encode(questions, forKey: .questions)
    }
}

/// `option`, `answers` and `text` are `null` when they are none. `other` came later: it is left out when it is none, so an
/// answer without typed text reads and writes as before it.
extension ApprovalAnswer: Codable {
    private enum CodingKeys: String, CodingKey { case request, approval, option, answers, other, text }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(request: try values.decodeIfPresent(RequestID.self, forKey: .request), approval: try values.decode(String.self, forKey: .approval),
                  option: try values.decodeIfPresent(String.self, forKey: .option),
                  answers: try values.decodeIfPresent([String: [String]].self, forKey: .answers),
                  other: try values.decodeIfPresent([String: String].self, forKey: .other),
                  text: try values.decodeIfPresent(String.self, forKey: .text))
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(request, forKey: .request)
        try values.encode(approval, forKey: .approval)
        try values.encode(option, forKey: .option)
        try values.encode(answers, forKey: .answers)
        try values.encodeIfPresent(other, forKey: .other)
        try values.encode(text, forKey: .text)
    }
}

/// `{}` for the answer that won, `{"error": "stale"}` for a refusal.
extension ApprovalAnswerResult: Codable {
    private enum CodingKeys: String, CodingKey { case error }

    public init(from decoder: Decoder) throws {
        self.init(refusal: try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(Refusal.self, forKey: .error))
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encodeIfPresent(refusal, forKey: .error)
    }
}

extension Marker.Kind: Codable {}

extension ConversationHead: Codable {
    private enum CodingKeys: String, CodingKey {
        case agent, id, count, status, approvals, verbs, now, starting
        case adapterFailure = "adapter_failure"
        case adapterRestarts = "adapter_restarts"
        case sendOff = "send_off"
        case autoReview = "auto_review"
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // A verb that this Muxify does not know is not offered.
        let verbs = (try values.decodeIfPresent([String].self, forKey: .verbs) ?? []).compactMap(AdapterVerb.init(rawValue:))
        self.init(agent: try values.decodeIfPresent(AgentKind.self, forKey: .agent), id: try values.decodeIfPresent(String.self, forKey: .id),
                  count: try values.decode(Int.self, forKey: .count), status: try values.decodeIfPresent(AgentStatus.self, forKey: .status),
                  approvals: try values.decodeIfPresent([String].self, forKey: .approvals) ?? [], verbs: verbs,
                  adapterFailure: try values.decodeIfPresent(String.self, forKey: .adapterFailure),
                  adapterRestarts: try values.decodeIfPresent(Bool.self, forKey: .adapterRestarts) ?? false,
                  now: ConversationWireTime.parse(try values.decodeIfPresent(String.self, forKey: .now)),
                  starting: try values.decodeIfPresent(Bool.self, forKey: .starting) ?? false,
                  sendOff: try values.decodeIfPresent(String.self, forKey: .sendOff),
                  autoReview: try values.decodeIfPresent(Bool.self, forKey: .autoReview) ?? false)
    }

    /// `agent`, `id` and `status` are `null` when they are none, so a client can tell "none" from a key that an older
    /// server does not send.
    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(agent, forKey: .agent)
        try values.encode(id, forKey: .id)
        try values.encode(count, forKey: .count)
        try values.encode(status, forKey: .status)
        try values.encode(approvals, forKey: .approvals)
        try values.encodeIfPresent(now.map(ConversationWireTime.format), forKey: .now)
        if !verbs.isEmpty { try values.encode(verbs, forKey: .verbs) }
        try values.encodeIfPresent(adapterFailure, forKey: .adapterFailure)
        if adapterRestarts { try values.encode(true, forKey: .adapterRestarts) }
        if starting { try values.encode(true, forKey: .starting) }
        try values.encodeIfPresent(sendOff, forKey: .sendOff)
        if autoReview { try values.encode(true, forKey: .autoReview) }
    }
}

extension ConversationEntry: Codable {
    private enum CodingKeys: String, CodingKey { case index, at, role, tool, text, call, thread, threads, clipped, meta, notice, turn }

    private struct Thread: Codable {
        var id: String
        var kind: AgentKind
        var title: String
    }

    private struct Notice: Codable {
        var status: String?
        var summary: String
        var toolUses: Int?
        var durationMs: Int?
        var taskID: String?

        private enum CodingKeys: String, CodingKey {
            case status, summary
            case toolUses = "tool_uses"
            case durationMs = "duration_ms"
            case taskID = "task_id"
        }
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let notice = try values.decodeIfPresent(Notice.self, forKey: .notice)
        // A Host from before `threads` sends only the first thread, as `thread`.
        let threads = try values.decodeIfPresent([Thread].self, forKey: .threads)
            ?? values.decodeIfPresent(Thread.self, forKey: .thread).map { [$0] } ?? []
        entry = Entry(
            index: try values.decode(Int.self, forKey: .index),
            at: ConversationWireTime.parse(try values.decodeIfPresent(String.self, forKey: .at)),
            role: try values.decode(Entry.Role.self, forKey: .role), tool: try values.decodeIfPresent(String.self, forKey: .tool),
            text: try values.decode(String.self, forKey: .text), call: try values.decodeIfPresent(String.self, forKey: .call),
            threads: threads.map { ThreadRef(id: $0.id, kind: $0.kind, title: $0.title) },
            meta: try values.decodeIfPresent(String.self, forKey: .meta).flatMap(Entry.Meta.init(rawValue:)),
            notice: notice.map { Entry.Notice(status: $0.status, summary: $0.summary, toolUses: $0.toolUses, durationMs: $0.durationMs, taskID: $0.taskID) },
            turn: try values.decodeIfPresent(Int.self, forKey: .turn) ?? 0)
        clipped = try values.decodeIfPresent(Int.self, forKey: .clipped)
    }

    /// A key with no value is left out, as the contract's `?` says.
    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(entry.index, forKey: .index)
        try values.encodeIfPresent(entry.at.map(ConversationWireTime.format), forKey: .at)
        try values.encode(entry.role, forKey: .role)
        try values.encodeIfPresent(entry.tool, forKey: .tool)
        try values.encode(entry.text, forKey: .text)
        try values.encodeIfPresent(entry.call, forKey: .call)
        // `thread` is the first of `threads`, for a client from before there were several.
        if !entry.threads.isEmpty {
            let threads = entry.threads.map { Thread(id: $0.id, kind: $0.kind, title: $0.title) }
            try values.encode(threads, forKey: .threads)
            try values.encode(threads[0], forKey: .thread)
        }
        try values.encodeIfPresent(clipped, forKey: .clipped)
        try values.encodeIfPresent(entry.meta?.rawValue, forKey: .meta)
        try values.encodeIfPresent(entry.notice.map { Notice(status: $0.status, summary: $0.summary, toolUses: $0.toolUses, durationMs: $0.durationMs, taskID: $0.taskID) },
                                   forKey: .notice)
        try values.encode(entry.turn, forKey: .turn)
    }
}

/// `colours`: the Mac's Terminal colours, as `#rrggbb`, and the Window to write now, if any. `{}` carries no colours.
public struct ColoursRequest: Codable, Equatable, Sendable {
    /// Nil: the Host Server's Listener writes no Colour Report from now on.
    public var colours: TerminalColours?
    /// A Window id, such as `@3`, whose every Pane gets the colours now.
    public var window: String?

    public init(_ colours: TerminalColours?, window: String? = nil) {
        self.colours = colours
        self.window = window
    }

    private enum CodingKeys: String, CodingKey { case background, foreground, window }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let background = try values.decodeIfPresent(String.self, forKey: .background)
        let foreground = try values.decodeIfPresent(String.self, forKey: .foreground)
        window = try values.decodeIfPresent(String.self, forKey: .window)
        switch (background, foreground) {
        case (nil, nil): colours = nil
        case (let background?, let foreground?):
            guard let background = TerminalColour(hex: background), let foreground = TerminalColour(hex: foreground) else {
                throw ProtocolError(.invalid, "colours are #rrggbb")
            }
            colours = TerminalColours(background: background, foreground: foreground)
        default: throw ProtocolError(.invalid, "colours carry both a background and a foreground, or neither")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encodeIfPresent(colours?.background.hex, forKey: .background)
        try values.encodeIfPresent(colours?.foreground.hex, forKey: .foreground)
        try values.encodeIfPresent(window, forKey: .window)
    }
}

/// `status_line`: whether the Terminal's Sessions have no tmux status line.
public struct StatusLineRequest: Codable, Equatable, Sendable {
    public var hidden: Bool

    public init(hidden: Bool) {
        self.hidden = hidden
    }
}

/// An item of the `focus` subscription: what the Host Server's Listener heard in the Window that the Terminal
/// shows. tmux does not say whose screen made it, so the Host Server does not decide: the Mac does, as for this Mac.
public enum FocusEvent: Codable, Equatable, Sendable {
    /// The focus changed in the Window: its active Pane, or the Window that the Terminal's Session shows.
    case focusChanged(window: String)
    /// Another screen took the Window: another Client moved into the Terminal's Session, or the Window took a size
    /// that is not the Terminal's.
    case taken(window: String)

    /// The item's key, which is also its one JSON key: a newer event of one kind replaces an unsent one of that kind.
    public var key: String {
        switch self {
        case .focusChanged: CodingKeys.focusChanged.rawValue
        case .taken: CodingKeys.taken.rawValue
        }
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case focusChanged = "focus_changed"
        case taken
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if let window = try values.decodeIfPresent(String.self, forKey: .focusChanged) {
            self = .focusChanged(window: window)
        } else if let window = try values.decodeIfPresent(String.self, forKey: .taken) {
            self = .taken(window: window)
        } else {
            throw ProtocolError(.unsupported, "this Muxify does not know the focus event")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .focusChanged(let window): try values.encode(window, forKey: .focusChanged)
        case .taken(let window): try values.encode(window, forKey: .taken)
        }
    }
}

/// What the `topic` subscription subscribes to: one Topic, by its id.
public struct TopicSubscription: Codable, Equatable, Sendable {
    public var id: String

    public init(id: String) { self.id = id }
}

/// An item of the `topic` subscription: the Topic's detail exactly as `environment { show }` answers it, which is the
/// JSON of `muxify topic show --json`, or nil, sent as `null`, when the Topic is gone: forgotten, Settled or never there.
public typealias TopicDetailItem = EnvironmentResponse?

/// `mark_read`: Unread on visit. The server clears the Topic Unread of `topics` and the Agent Unread of `panes`,
/// then reads the server again, which writes the Topics' remembered Sessions and sends the events of all of it. With
/// `notifications.manual_read` on in the Host's Config, it clears nothing and still answers ok.
public struct MarkRead: Codable, Equatable, Sendable {
    /// The ids of the Topics whose Unread the visit clears.
    public var topics: [String]
    /// The ids of the Agent Panes whose Unread the visit clears.
    public var panes: [String]

    public init(topics: [String] = [], panes: [String] = []) {
        self.topics = topics
        self.panes = panes
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        topics = try values.decodeIfPresent([String].self, forKey: .topics) ?? []
        panes = try values.decodeIfPresent([String].self, forKey: .panes) ?? []
    }
}

/// `topic_choices`: which Action's choices, for which Topic.
public struct TopicChoicesRequest: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable {
        case settle, forget
    }

    public var action: Action
    public var target: EnvironmentTarget

    public init(_ action: Action, target: EnvironmentTarget) {
        self.action = action
        self.target = target
    }
}

/// The answer to `topic_choices`: the Topic's Sessions, each with what the Action does to it by default.
public struct TopicChoices: Codable, Equatable, Sendable {
    public var sessions: [TopicSettleSession]

    public init(sessions: [TopicSettleSession]) { self.sessions = sessions }
}

/// `worktree_starts`: the checkout that a new Worktree starts from.
public struct WorktreeStartsRequest: Codable, Equatable, Sendable {
    public var from: String

    public init(from: String) { self.from = from }
}

/// The answer to `worktree_starts`: each local branch, newest commit first, with the Worktree that has it checked out.
public struct WorktreeStarts: Codable, Equatable, Sendable {
    public var starts: [WorktreeStartChoice]

    public init(starts: [WorktreeStartChoice]) { self.starts = starts }
}

/// `adopt_worktrees`: the Mac's rows waiting to move to this Host, as records.
public struct AdoptWorktrees: Codable, Equatable, Sendable {
    public var rows: [MuxifyWorktreeRecord]

    public init(rows: [MuxifyWorktreeRecord]) { self.rows = rows }
}

/// The answer to `adopt_worktrees`: one entry for each row, in order.
public struct AdoptedWorktrees: Codable, Equatable, Sendable {
    public var rows: [AdoptedWorktree]

    public init(rows: [AdoptedWorktree]) { self.rows = rows }
}

/// What the Host did with one row: `taken`, so the Mac deletes its row, or `skipped` with the reason, so the Mac
/// keeps it and sends it again on the next connect.
public struct AdoptedWorktree: Codable, Equatable, Sendable {
    public enum Result: String, Codable, Sendable {
        case taken, skipped
    }

    public var id: String
    public var result: Result
    public var reason: String?

    public init(id: String) {
        self.id = id
        result = .taken
        reason = nil
    }

    public init(id: String, skipped reason: String) {
        self.id = id
        result = .skipped
        self.reason = reason
    }
}

/// `session_paths`. With `roots` alone, the roots of the Mac's Config's `sessions.paths`, each with its depth: the
/// Host runs `SessionPathDiscovery` with them, so `~` is the Host's home, and answers `SessionPathsOutput`. With the
/// `ranked-session-paths` capability, a `topic` asks for that Topic's Add a Session rows (`TopicSessionPathsAnswer`),
/// and a `query`, or no key at all, for the Host's rows of Go to… (`RankedSessionPathsAnswer`).
public struct SessionPathsRequest: Codable, Equatable, Sendable {
    public struct Root: Codable, Equatable, Sendable {
        /// Absolute, or starting with `~`. It may be a glob.
        public var path: String
        /// 0 is each matched folder itself.
        public var depth: Int

        public init(path: String, depth: Int) {
            self.path = path
            self.depth = depth
        }
    }

    /// What the request asks the Host for.
    public enum Ask: Equatable, Sendable {
        /// The discovery's output for these roots. How a SessionPath is named stays with the Mac, which reads it.
        case discovery([SessionPathRoot])
        /// The Host's Session Paths and Worktrees with no Topic, ranked for the text as Go to… ranks them, the last
        /// visited first for "": the rows of `muxify session-paths --query <text> --json`.
        case ranked(query: String)
        /// The Add a Session rows of the Topic with this id, slug or title: those of
        /// `muxify topic session-paths --topic <topic> --json`.
        case topic(String)

        /// Nil for the discovery, protocol 1's base.
        public var capability: HostCapability? {
            if case .discovery = self { return nil }
            return .rankedSessionPaths
        }
    }

    public var roots: [Root]?
    public var query: String?
    public var topic: String?

    public init(roots: [SessionPathRoot]) {
        self.roots = roots.map { Root(path: $0.path, depth: $0.depth) }
    }

    public init(_ ask: Ask) {
        switch ask {
        case .discovery(let roots): self.roots = roots.map { Root(path: $0.path, depth: $0.depth) }
        case .ranked(let query): self.query = query
        case .topic(let topic): self.topic = topic
        }
    }

    /// A `topic` before a `query`, and a `query` before `roots`; with no key, the ranking for "".
    public var ask: Ask {
        if let topic { return .topic(topic) }
        if let query { return .ranked(query: query) }
        if let roots { return .discovery(roots.map { SessionPathRoot(path: $0.path, depth: $0.depth) }) }
        return .ranked(query: "")
    }
}

/// `visit_session_path`: a Session opened at `folder` on the Host now. The visit goes to the Session Path or Worktree
/// that holds the folder, else to the folder itself, as `muxify session-paths visit` records it.
public struct VisitSessionPath: Codable, Equatable, Sendable {
    public var folder: String

    public init(folder: String) { self.folder = folder }
}

/// `make_session_path`: the folder `path` on the Host, made if one of `roots` makes a Session Path of it. `roots` are
/// the Mac's `sessions.paths`, `~` being the Host's home, as for `session_paths`; here each also carries its
/// `display_depth`, which names the Session that the folder gets.
public struct MakeSessionPath: Codable, Equatable, Sendable {
    public struct Root: Codable, Equatable, Sendable {
        public var path: String
        public var depth: Int
        public var displayDepth: Int

        public init(_ root: SessionPathRoot) {
            path = root.path
            depth = root.depth
            displayDepth = root.displayDepth
        }

        public var root: SessionPathRoot { SessionPathRoot(path: path, depth: depth, displayDepth: displayDepth) }

        private enum CodingKeys: String, CodingKey {
            case path, depth
            case displayDepth = "display_depth"
        }
    }

    public var path: String
    public var roots: [Root]

    public init(path: String, roots: [SessionPathRoot]) {
        self.path = path
        self.roots = roots.map(Root.init)
    }
}

/// The answer to `make_session_path`: the made folder, as the Host spells it.
public struct MadeSessionPath: Codable, Equatable, Sendable {
    public var path: String

    public init(path: String) { self.path = path }
}

/// `go_to`: the Go to… list for `query`, with every row for "". `current_session` names the Session that the client
/// shows: its row and its Topic's row are the current ones, which go last for "". An older client's `tag` is ignored.
public struct GoToRequest: Codable, Equatable, Sendable {
    public var query: String
    public var currentSession: String?

    public init(query: String = "", currentSession: String? = nil) {
        self.query = query
        self.currentSession = currentSession
    }

    private enum CodingKeys: String, CodingKey {
        case query
        case currentSession = "current_session"
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        query = try values.decodeIfPresent(String.self, forKey: .query) ?? ""
        currentSession = try values.decodeIfPresent(String.self, forKey: .currentSession)
    }
}

/// `visit_session`: the client shows the Session with this name on the Host now. The visit goes to the Session, its
/// Topic and the Session Path or Worktree that holds its start folder, as a look at the Session in the app records it.
public struct VisitSession: Codable, Equatable, Sendable {
    public var session: String

    public init(session: String) { self.session = session }
}

/// The answer to `session_paths`: `SessionPathDiscovery`'s output, which the Mac reads and saves as it reads a local
/// run's. Null when discovery found nothing to run or failed.
public struct SessionPathsOutput: Codable, Equatable, Sendable {
    public var output: String?

    public init(output: String?) { self.output = output }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(output, forKey: .output)
    }
}

/// `browser_tabs`: the Window whose stored Browser Tabs the client reads. A Window id, such as `@12`; a Pane id names
/// its Window, as `--window` of the CLI takes one.
public struct BrowserTabsRequest: Codable, Equatable, Sendable {
    public var window: String

    public init(window: String) { self.window = window }
}

/// `upload`: one chunk of an Attachment. An upload is a pipelined run of these, of at most
/// `HostProtocol.maxChunkBytes` each, in order of `offset`; the one at offset 0 starts it, and the one with `last`
/// publishes the whole file under `name`.
public struct UploadChunk: Codable, Equatable, Sendable {
    /// The file's name on the Host: one path component.
    public var name: String
    /// Where `data` starts in the file.
    public var offset: Int
    public var data: Data
    public var last: Bool

    public init(name: String, offset: Int, data: Data, last: Bool) {
        self.name = name
        self.offset = offset
        self.data = data
        self.last = last
    }
}

/// The answer to each `upload` chunk: the path that the file has on the Host once its last chunk is written.
public struct UploadPath: Codable, Equatable, Sendable {
    public var path: String

    public init(path: String) { self.path = path }
}

/// The answer to a `view` request: what tmux printed.
public struct ViewOutput: Codable, Equatable, Sendable {
    public var output: String

    public init(output: String) { self.output = output }
}

/// A key named at run time, such as the payload key of a frame, which is its `kind`.
struct ProtocolKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }

    init(_ name: String) { stringValue = name }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}
