import Foundation

/// What `muxify environment show --json` prints, and each item of the Host Server's `snapshot` subscription (ADR
/// 0093): the keys of the `EnvironmentSnapshot`, with the Config's `sidebar` beside them. The CLI adds its
/// `capabilities`; the subscription carries none, because the phone reads them from the server's `hello`.
public struct EnvironmentShown: Codable, Equatable, Sendable {
    public var snapshot: EnvironmentSnapshot
    public var sidebar: Sidebar
    /// What the CLI that printed it can do; nil in a `snapshot` item.
    public var capabilities: [String]?
    /// The Board in the form of the Bench line, set by `environment show --json` only. That output has no negotiation, so
    /// its `unpinned` stays the `in_play` mapping and this key, `bench_line_board`, carries `bench_line` (ADR 0106).
    public var benchLineBoard: EnvironmentSnapshot.Unpinned?

    /// Which Sidebar modes the Config shows.
    public struct Sidebar: Codable, Equatable, Sendable {
        /// Whether the Config shows the Board view, `sidebar.board`. The key stays `topics` for the readers it has.
        public var topics = true
        public var sessions = true

        public init() {}

        public init(_ config: Config.Sidebar) {
            topics = config.board
            sessions = config.sessions
        }
    }

    public init(snapshot: EnvironmentSnapshot, sidebar: Sidebar, capabilities: [String]? = nil) {
        self.snapshot = snapshot
        self.sidebar = sidebar
        self.capabilities = capabilities
    }

    /// The `snapshot` item of the Environment that `contents` and `tmux` show, under `config`.
    public init(contents: TopicContents, tmux: TmuxSnapshot, config: Config) {
        self.init(snapshot: EnvironmentSnapshot(contents: contents, tmux: tmux, topics: config.topics, notifications: config.notifications),
                  sidebar: Sidebar(config.sidebar))
    }

    private enum CodingKeys: String, CodingKey {
        case capabilities, sidebar
        case benchLineBoard = "bench_line_board"
    }

    public init(from decoder: Decoder) throws {
        snapshot = try EnvironmentSnapshot(from: decoder)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        sidebar = try values.decodeIfPresent(Sidebar.self, forKey: .sidebar) ?? Sidebar()
        capabilities = try values.decodeIfPresent([String].self, forKey: .capabilities)
        benchLineBoard = try values.decodeIfPresent(EnvironmentSnapshot.Unpinned.self, forKey: .benchLineBoard)
    }

    /// What `environment show --json` prints: the `in_play` mapping in `unpinned`, and the Bench line form in
    /// `bench_line_board`.
    public init(forEnvironmentShow snapshot: EnvironmentSnapshot, sidebar: Sidebar, capabilities: [String]?) {
        self.init(snapshot: snapshot.inPlayForm, sidebar: sidebar, capabilities: capabilities)
        if case .benchLine = snapshot.unpinned { benchLineBoard = snapshot.unpinned }
    }

    public func encode(to encoder: Encoder) throws {
        try snapshot.encode(to: encoder)
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(sidebar, forKey: .sidebar)
        try values.encodeIfPresent(capabilities, forKey: .capabilities)
        try values.encodeIfPresent(benchLineBoard, forKey: .benchLineBoard)
    }
}
