import Foundation

/// One event of the `environment` subscription. Each has a key, and an event replaces the last one of its key whole,
/// so a subscriber that missed some needs only the last of each key.
public enum EnvironmentChange: Equatable {
    /// That Session's Windows and Panes, or nil when it is gone.
    case session(String, EnvironmentSession?)
    /// One Topic record, or nil when it is gone.
    case topic(String, TopicRecord?)
    /// The Open Places that an older Host sent. This Host sends none, and a state ignores them (ADR 0086: no key leaves a
    /// protocol; ADR 0106 removes it in protocol 3).
    case openPlaces
    /// The stored order of the Bench line (ADR 0106), or nil while none is stored. Only to a client that declared
    /// `bench-line`: an older one does not know the key (`EnvironmentState.boardClientChanges`).
    /// `key` is the line's sort key (ADR 0139): the publisher's events carry it in this process, and the wire carries it
    /// only to a peer that declared `sort-keys` (ADR 0140).
    case benchLine(Double?, key: SortKey? = nil)
    /// The Board Sessions, live or Dormant.
    case boardSessions([BoardSession])
    /// The server as a whole: its Clients, the last Window, whether it runs, its socket and home.
    case server(EnvironmentServer)

    /// What the event replaces: `session <id>`, `topic <id>`, `open_places`, `bench_line`, `board_sessions` or `server`.
    public var key: String {
        switch self {
        case .session(let id, _): "session \(id)"
        case .topic(let id, _): "topic \(id)"
        case .openPlaces: "open_places"
        case .benchLine: "bench_line"
        case .boardSessions: "board_sessions"
        case .server: "server"
        }
    }
}

/// One Session as a snapshot read it: its Windows, its Panes and the command lines of its Panes' programs.
public struct EnvironmentSession: Equatable {
    public var windows: [TmuxWindow]
    public var panes: [TmuxPane]
    public var commandLines: PaneCommandLines
    /// The order of the Board Session whose live Session this is, set only on an event for a client that did not declare
    /// `board` (`EnvironmentState.olderClientChanges`). Each Window goes out with it as `lock_order`, where
    /// an older Mac finds its Locks, as it calls the cards. No decoder sets it.
    public var lockOrder: Double?

    public init(windows: [TmuxWindow], panes: [TmuxPane], commandLines: PaneCommandLines = PaneCommandLines(), lockOrder: Double? = nil) {
        self.windows = windows
        self.panes = panes
        self.commandLines = commandLines
        self.lockOrder = lockOrder
    }
}

/// What a snapshot read of the server as a whole, beside its Sessions.
public struct EnvironmentServer: Equatable {
    public var clients: [TmuxClient]
    public var lastWindowID: String?
    public var isRunning: Bool
    /// `#{pid}:#{start_time}`, which changes when another server takes the socket. A subscriber stamps it as the
    /// `sourceID` of what it shows.
    public var serverID: String?
    public var socketPath: String?
    public var browserSocket: String?
    public var home: String
    /// The name of the machine that the server runs on.
    public var hostName: String
    /// The subscriber's own Client, which its Client marker names; nil until the attach writes the marker, or when
    /// the publisher reads no marker.
    public var ownClient: ViewCommandExecutor.Client?

    public init(clients: [TmuxClient] = [], lastWindowID: String? = nil, isRunning: Bool, serverID: String? = nil,
                socketPath: String? = nil, browserSocket: String? = nil, home: String, hostName: String = Tmux.hostName,
                ownClient: ViewCommandExecutor.Client? = nil) {
        self.clients = clients
        self.lastWindowID = lastWindowID
        self.isRunning = isRunning
        self.serverID = serverID
        self.socketPath = socketPath
        self.browserSocket = browserSocket
        self.home = home
        self.hostName = hostName
        self.ownClient = ownClient
    }
}

/// The state that a run of `environment` events left: the publisher's last sent state, or a subscriber's view.
public struct EnvironmentState: Equatable {
    public private(set) var sessions: [String: EnvironmentSession] = [:]
    public private(set) var topics: [String: TopicRecord] = [:]
    /// The Bench line's `order` as the wire gives it: its place as a number, for a reader that has no sort keys (ADR 0138).
    public private(set) var benchLine: Double?
    public private(set) var boardSessions: [BoardSession] = []
    public private(set) var server: EnvironmentServer?
    /// The sort keys that the events carried (ADR 0139, 0140): the publisher's in this process, and a peer's from a Host that
    /// sends them to a client that declared `sort-keys`. A Host without that has none. `topics` and `boardSessions` hold
    /// no key, so that a key alone never makes a record differ.
    private var cardKeys: [BoardCardID: SortKey] = [:]
    private var lineKey: SortKey?

    public init() {}

    /// `topicContents` with the sort keys that the events carried: for the `snapshot` of a client that declared `sort-keys`,
    /// and for the Mac, whose Board sorts by them. A card with no key sorts by its `order` (ADR 0138).
    public var keyedContents: TopicContents {
        var contents = topicContents
        for index in contents.records.indices { contents.records[index].sortKey = cardKeys[.topic(contents.records[index].id)] }
        for index in contents.boardSessions.indices { contents.boardSessions[index].sortKey = cardKeys[.session(contents.boardSessions[index].id)] }
        contents.benchLine?.sortKey = lineKey
        return contents
    }

    /// The Topic records in id order, as the state database lists them, the Board Sessions. With no sort keys, each place
    /// is the key of its `order`, as an older Host's records are read (ADR 0138).
    public var topicContents: TopicContents {
        TopicContents(records: topics.values.sorted { $0.id < $1.id }, benchLine: benchLine.map { BenchLinePlace(order: $0) },
                      boardSessions: boardSessions)
    }

    /// The Sessions in tmux's order: by name, each with its Windows and Panes in the order they came.
    private var orderedSessions: [EnvironmentSession] {
        sessions.values.sorted {
            ($0.windows.first?.sessionName ?? "", $0.windows.first?.sessionID ?? "") < ($1.windows.first?.sessionName ?? "", $1.windows.first?.sessionID ?? "")
        }
    }

    /// The server as these events show it, in tmux's order. Nil before a `server` event.
    public var snapshot: TmuxSnapshot? {
        guard let server else { return nil }
        let ordered = orderedSessions
        var snapshot = TmuxSnapshot(windows: ordered.flatMap(\.windows), clients: server.clients, panes: ordered.flatMap(\.panes),
                                    lastWindowID: server.lastWindowID, serverRunning: server.isRunning, serverID: server.serverID,
                                    ownClientTTY: server.ownClient?.tty, homeDirectory: server.home)
        snapshot.socketPath = server.socketPath
        snapshot.browserSocket = server.browserSocket
        snapshot.commandLines = ordered.reduce(PaneCommandLines()) { $0.merging($1.commandLines) }
        return snapshot
    }

    /// `all` with the sort keys that the events carried, as the first item of a client that declared `sort-keys` (ADR 0140).
    var keyedAll: [EnvironmentChange] {
        all.map { change in
            switch change {
            case .topic(let id, var record?):
                record.sortKey = cardKeys[.topic(id)]
                return .topic(id, record)
            case .benchLine(let order, _): return .benchLine(order, key: lineKey)
            case .boardSessions(var sessions):
                for index in sessions.indices { sessions[index].sortKey = cardKeys[.session(sessions[index].id)] }
                return .boardSessions(sessions)
            default: return change
            }
        }
    }

    /// The events of every key, as the first item of a subscription carries them.
    public var all: [EnvironmentChange] {
        sessions.sorted { $0.key < $1.key }.map { .session($0.key, $0.value) }
            + topics.values.sorted { $0.id < $1.id }.map { .topic($0.id, $0) }
            + [.benchLine(benchLine), .boardSessions(boardSessions)]
            + (server.map { [.server($0)] } ?? [])
    }

    public mutating func apply(_ changes: [EnvironmentChange]) {
        for change in changes {
            switch change {
            case .session(let id, let session): sessions[id] = session
            case .topic(let id, let record):
                topics[id] = record?.withoutSortKey
                cardKeys[.topic(id)] = record?.sortKey
            case .openPlaces: break
            case .benchLine(let order, let key):
                benchLine = order
                lineKey = key
            case .boardSessions(let boardSessions):
                self.boardSessions = boardSessions.map(\.withoutSortKey)
                cardKeys = cardKeys.filter { if case .topic = $0.key { true } else { false } }
                for session in boardSessions { cardKeys[.session(session.id)] = session.sortKey }
            case .server(let server): self.server = server
            }
        }
    }

    /// Puts the Sessions of `snapshot` in place of these Sessions, as the server showed them: without the stamp of the
    /// snapshot's reader on each Window. Each Session keeps the command lines that these events gave it, because the
    /// reader of `snapshot` reads them on its own schedule. True when the Sessions changed.
    @discardableResult
    public mutating func takeSessions(of snapshot: TmuxSnapshot) -> Bool {
        var snapshot = snapshot
        for index in snapshot.windows.indices { snapshot.windows[index].sourceID = "" }
        var next = Self.sessions(in: snapshot)
        for (id, session) in sessions where next[id] != nil {
            next[id]?.commandLines = session.commandLines
        }
        guard next != sessions else { return false }
        sessions = next
        return true
    }

    /// The events that bring this state to `snapshot`: a Session that differs, one that is gone, and the server when
    /// it differs. With `all`, every Session and the server.
    public func changes(to snapshot: TmuxSnapshot, home: String, hostName: String = Tmux.hostName,
                        ownClient: ViewCommandExecutor.Client? = nil, all: Bool = false) -> [EnvironmentChange] {
        let next = Self.sessions(in: snapshot)
        let server = EnvironmentServer(clients: snapshot.clients, lastWindowID: snapshot.lastWindowID,
                                       isRunning: snapshot.serverRunning, serverID: snapshot.serverID,
                                       socketPath: snapshot.socketPath, browserSocket: snapshot.browserSocket, home: home,
                                       hostName: hostName, ownClient: ownClient)
        var changes: [EnvironmentChange] = []
        for (id, session) in next.sorted(by: { $0.key < $1.key }) where all || sessions[id] != session {
            changes.append(.session(id, session))
        }
        for id in sessions.keys.sorted() where next[id] == nil {
            changes.append(.session(id, nil))
        }
        if all || self.server != server { changes.append(.server(server)) }
        return changes
    }

    /// The events that bring this state to `contents`: a record that differs, one that is gone, and the Board
    /// Sessions and the Bench line when they differ. With `all`, every record, the Bench line and the Board Sessions.
    public func changes(to contents: TopicContents, all: Bool = false) -> [EnvironmentChange] {
        var changes: [EnvironmentChange] = []
        let ids = Set(contents.records.map(\.id))
        for record in contents.records where all || topics[record.id] != record.withoutSortKey || cardKeys[.topic(record.id)] != record.sortKey {
            changes.append(.topic(record.id, record))
        }
        for id in topics.keys.sorted() where !ids.contains(id) {
            changes.append(.topic(id, nil))
        }
        if all || benchLine != contents.benchLine?.order || lineKey != contents.benchLine?.sortKey {
            changes.append(.benchLine(contents.benchLine?.order, key: contents.benchLine?.sortKey))
        }
        if all || boardSessions != contents.boardSessions.map(\.withoutSortKey) || sessionKeys != Self.sessionKeys(of: contents.boardSessions) {
            changes.append(.boardSessions(contents.boardSessions))
        }
        return changes
    }

    private var sessionKeys: [BoardCardID: SortKey] { cardKeys.filter { if case .session = $0.key { true } else { false } } }

    private static func sessionKeys(of boardSessions: [BoardSession]) -> [BoardCardID: SortKey] {
        boardSessions.reduce(into: [:]) { $0[.session($1.id)] = $1.sortKey }
    }

    /// `changes` without those that only change a sort key, to be called before `apply`. The wire carries no key, so a
    /// subscriber has what such an event says (ADR 0139); the keyed `snapshot` reads the key from the state, not from the event.
    public func withoutKeyOnlyChanges(_ changes: [EnvironmentChange]) -> [EnvironmentChange] {
        changes.filter { change in
            switch change {
            case .topic(let id, let record?):
                !(topics[id] == record.withoutSortKey && cardKeys[.topic(id)] != record.sortKey)
            case .benchLine(let order, let key):
                !(benchLine == order && lineKey != key)
            case .boardSessions(let next):
                !(boardSessions == next.map(\.withoutSortKey) && sessionKeys != Self.sessionKeys(of: next))
            default: true
            }
        }
    }

    /// `changes` as a client that declared `board` but not `bench-line` reads them: without the `bench_line` event, which
    /// it does not know (ADR 0106). Its Board comes from `LegacySnapshot`, not from its events.
    public func boardClientChanges(_ changes: [EnvironmentChange]) -> [EnvironmentChange] {
        changes.filter { if case .benchLine = $0 { false } else { true } }
    }

    /// The order of each live Board Session, by its Session's tmux id.
    public var lockOrders: [String: Double] {
        boardSessions.bySession(in: orderedSessions.flatMap(\.windows), open: Array(topics.values).openTopicIDs).mapValues(\.order)
    }

    /// `changes`, which this state applied last, as a client that did not declare `board` reads them, so an
    /// older Mac still shows each live Board Session (ADR 0086: no key leaves a protocol). It gets no `board_sessions`
    /// event, and each Window of a live Board Session has its card's order as `lock_order`, as an older Host sent the
    /// Session's `@muxify_lock`. A Session whose order differs from `before`, the `lockOrders` before `changes`,
    /// goes out again, so a move, a new card and an ended one reach that client too.
    public func olderClientChanges(_ changes: [EnvironmentChange], lockOrdersBefore before: [String: Double]) -> [EnvironmentChange] {
        let orders = lockOrders
        var sent: Set<String> = []
        var older = changes.compactMap { change -> EnvironmentChange? in
            switch change {
            case .boardSessions, .benchLine: return nil
            case .session(let id, var session):
                sent.insert(id)
                session?.lockOrder = orders[id]
                return .session(id, session)
            case .topic, .openPlaces, .server: return change
            }
        }
        for id in Set(before.keys).union(orders.keys).sorted() where !sent.contains(id) && before[id] != orders[id] {
            guard var session = sessions[id] else { continue }
            session.lockOrder = orders[id]
            older.append(.session(id, session))
        }
        return older
    }

    /// The snapshot's Sessions by id. A Pane belongs to the Session of the first Window line that names its Window.
    static func sessions(in snapshot: TmuxSnapshot) -> [String: EnvironmentSession] {
        var sessions: [String: EnvironmentSession] = [:]
        var sessionOfWindow: [String: String] = [:]
        for window in snapshot.windows {
            sessions[window.sessionID, default: EnvironmentSession(windows: [], panes: [])].windows.append(window)
            if sessionOfWindow[window.id] == nil { sessionOfWindow[window.id] = window.sessionID }
        }
        for pane in snapshot.panes {
            guard let id = sessionOfWindow[pane.windowID] else { continue }
            sessions[id]?.panes.append(pane)
        }
        for (id, session) in sessions {
            sessions[id]?.commandLines = snapshot.commandLines.only(Set(session.panes.map(\.id)))
        }
        return sessions
    }
}
