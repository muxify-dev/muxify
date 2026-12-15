import Foundation

/// An Agent that runs in a Pane, or that Muxify typed there, before its Extension reports a conversation (ADR 0129).
/// The Host reads it, so that a client opens the Chat View as soon as the Agent's program starts.
public struct AgentStart: Equatable, Hashable, Sendable, Codable {
    public var kind: AgentKind
    /// When the Host first saw the start, in seconds since 1970 by the Host's clock. The Chat View's hint counts from here.
    public var since: Int
    /// The conversation that the program's own resume syntax names; nil for a new one.
    public var conversation: String?

    public init(kind: AgentKind, since: Int, conversation: String? = nil) {
        self.kind = kind
        self.since = since
        self.conversation = conversation
    }

    /// How long a start that Muxify typed counts while no Agent process leads the Pane.
    public static let optionLifetime = 15

    /// What Muxify writes in `@muxify_agent_starting` before it types an Agent's command.
    static func option(kind: AgentKind, since: Int) -> String { "\(kind.rawValue) \(since)" }

    /// The tmux command that tells the Host that `kind` starts in the Pane `target` at `now`. It runs before the keys that
    /// type the Agent's command, so the Host sees the start before it sees a process.
    static func recording(_ kind: AgentKind, in target: String, now: Date) -> [String] {
        ["set-option", "-p", "-t", target, Tmux.agentStartingOption, option(kind: kind, since: Int(now.timeIntervalSince1970))]
    }

    /// `making`, a `new-session` or `new-window` that makes the Pane where Muxify types `kind`'s command, with the start
    /// recorded on that Pane in the same tmux call. A client reads a new Pane at once, and tmux tells it of a later
    /// option change only at its next subscription check, so a start recorded in a later call can show the Terminal
    /// View first. A global `after-…` hook, set before `making` and unset after it, writes the option: tmux runs the
    /// hook on the new Pane before the next command of the call, and so no read of the server comes between them.
    static func recording(_ kind: AgentKind, whileMaking making: [String], now: Date) -> [String] {
        let hook = "after-\(making[0])[\(hookIndex)]"
        let write = "set-option -p \(Tmux.agentStartingOption) '\(option(kind: kind, since: Int(now.timeIntervalSince1970)))'"
        return ["set-hook", "-g", hook, write, ";"] + making + [";", "set-hook", "-gu", hook]
    }

    /// What Reopen writes in `@muxify_pending_start` (ADR 0136): the built-in Agent that `command` starts, or `-` for a
    /// program that is no Agent, then the command. The start is recorded only when the App Window types the command.
    static func pending(_ kind: AgentKind?, command: String) -> String { (kind?.rawValue ?? "-") + " " + command }

    /// The Agent and the command of a `@muxify_pending_start` value; nil when the value is empty or malformed.
    public static func pending(option: String) -> (kind: AgentKind?, command: String)? {
        guard let space = option.firstIndex(of: " ") else { return nil }
        let word = String(option[..<space]), command = String(option[option.index(after: space)...])
        guard !command.isEmpty else { return nil }
        if word == "-" { return (nil, command) }
        guard let kind = AgentKind(rawValue: word), kind.isBuiltIn else { return nil }
        return (kind, command)
    }

    /// The index of Muxify's one-time hook in the hook's array, away from the indexes that a user's config takes.
    private static let hookIndex = 4242

    /// The start that an `@muxify_agent_starting` value records; nil when it is empty, malformed or names no built-in Agent.
    init?(option: String) {
        let words = option.split(separator: " ", omittingEmptySubsequences: true)
        guard words.count == 2, let kind = AgentKind(rawValue: String(words[0])), kind.isBuiltIn, let since = Int(words[1]) else { return nil }
        self.init(kind: kind, since: since)
    }

    /// The built-in Agent that the shell line `command` starts, as its first word names it, or a Launcher in
    /// `launchers` names it; nil for a print run, a subcommand or another program. Muxify writes
    /// `@muxify_agent_starting` for it before it types the line.
    static func kind(starting command: String, launchers: AgentLaunchers = AgentLaunchers()) -> AgentKind? {
        guard case .interactive(let kind, _)? = Invocation(command, launchers: launchers) else { return nil }
        return kind
    }

    /// The Agent that a Pane's foreground runs, from the command lines of its foreground process group, the leader's first.
    /// The first line of an Agent's program decides: an interactive session is a start, and a print run or a subcommand of
    /// that program is none, even when a later line of the group is an Agent too. A wrapper that starts the Agent as a child
    /// is no Agent program, so the group's next line decides.
    static func read(foreground lines: [String], since: Int) -> AgentStart? {
        for line in lines {
            switch Invocation(line) {
            case .interactive(let kind, let conversation)?: return AgentStart(kind: kind, since: since, conversation: conversation)
            case .other?: return nil
            case nil: continue
            }
        }
        return nil
    }
}

/// A command line of one of the built-in Agents' programs.
/// The Launchers that each start one built-in Agent, such as a wrapper `claude-personal` that runs `claude`, by the last
/// part of their path. An Agent's Extension reports the Launcher that started it (`@muxify_agent_launcher`), so Muxify
/// learns them from the live Panes and from the Panes that Topic memory keeps, and needs no setting. Muxify then knows
/// that a line it types starts an Agent when the line starts with a Launcher. A Launcher seen with two Agents names none.
struct AgentLaunchers: Equatable {
    private var kinds: [String: AgentKind] = [:]

    init() {}

    /// `pairs` are a Launcher and the raw `AgentKind` of the Agent it started; an empty Launcher is an Agent that ran as itself.
    init(_ pairs: [(launcher: String, agent: String)]) {
        var seen: [String: AgentKind?] = [:]
        for pair in pairs {
            guard let kind = AgentKind(rawValue: pair.agent), kind.isBuiltIn else { continue }
            let name = Invocation.name(pair.launcher.trimmingCharacters(in: .whitespaces))
            guard !name.isEmpty, !name.contains(" "), name != kind.rawValue else { continue }
            if let known = seen[name] { seen[name] = known == kind ? kind : .some(nil) } else { seen[name] = kind }
        }
        kinds = seen.compactMapValues { $0 }
    }

    /// The Launchers that the live `panes` and the remembered `sessions` (Topic and Board Session records) show.
    static func learned(panes: [TmuxPane], sessions: [JSONValue]) -> AgentLaunchers {
        var pairs = panes.map { (launcher: $0.agentLauncher, agent: $0.agent) }
        func pair(_ fields: JSONValue) -> (launcher: String, agent: String)? {
            guard let launcher = fields["agent_launcher"]?.string, let agent = fields["agent"]?.string else { return nil }
            return (launcher, agent)
        }
        for window in sessions.flatMap({ $0["windows"]?.array ?? [] }) {
            pairs += [window].compactMap(pair) + (window["panes"]?.array ?? []).compactMap(pair)
        }
        return AgentLaunchers(pairs)
    }

    subscript(program: String) -> AgentKind? { kinds[program] }
}

private enum Invocation {
    /// A session that the user talks to, with the conversation that `--resume` names.
    case interactive(AgentKind, conversation: String?)
    /// A print run, a subcommand, `--version` or `--help`.
    case other

    /// `ps` joins the arguments with spaces, so a quoted argument is several words here.
    init?(_ line: String, launchers: AgentLaunchers = AgentLaunchers()) {
        let words = Self.programWords(line.split(whereSeparator: \.isWhitespace).map(String.init))
        guard let first = words.first else { return nil }
        let program = Self.program(first)
        guard let kind = AgentKind.builtIn.first(where: { $0.rawValue == program }) ?? Self.packages[Self.packageName(first)]
                ?? launchers[program], let table = kind.table else { return nil }
        let arguments = Array(words.dropFirst())
        let subcommand = arguments.first { !$0.hasPrefix("-") }
        if arguments.contains(where: { table.flags.contains($0) }) || subcommand.map({ table.subcommands.contains($0) }) == true {
            self = .other
        } else {
            self = .interactive(kind, conversation: table.conversation(in: arguments, subcommand: subcommand))
        }
    }

    /// The words from the program that the line runs on. A runtime (`node …/pi`) runs the script after it. A package
    /// runner (`npx`, `npm exec`, `pnpm dlx`, `bunx`) runs the first word after its own options: a package, such as
    /// `@anthropic-ai/claude-code`, or a program that a package installed, such as `claude` in `npx -p <package> claude`.
    /// `npx` shows in `ps` as `npm exec`, and `pnpm` as `node …/pnpm`.
    private static func programWords(_ line: [String]) -> [String] {
        var words = line[...]
        if let first = words.first, runtimes.contains(name(first)), words.count > 1, runner(words) == nil {
            words.removeFirst()
        }
        guard let skip = runner(words) else { return Array(words) }
        words.removeFirst(skip)
        while let word = words.first, word.hasPrefix("-") {
            words.removeFirst()
            if word == "--" { break }
            if runnerValueOptions.contains(word) { words.popFirst() }
        }
        return Array(words)
    }

    /// The number of words that name a package runner at the start of `words`, such as 2 for `pnpm dlx`; nil for none.
    private static func runner(_ words: ArraySlice<String>) -> Int? {
        guard let first = words.first, let verbs = runners[name(first)] else { return nil }
        if verbs.isEmpty { return 1 }
        return words.dropFirst().first.map(verbs.contains) == true ? 2 : nil
    }

    /// A package runner, with the verb that makes it run a package; an empty set when the runner needs none.
    private static let runners: [String: Set<String>] = ["npx": [], "bunx": [], "npm": ["exec", "x"], "pnpm": ["dlx", "exec"],
                                                         "yarn": ["dlx", "exec"], "bun": ["x"]]
    /// A runner's options that take the next word as their value.
    private static let runnerValueOptions: Set<String> = ["-p", "--package", "-c", "--call"]
    /// The npm package of each built-in Agent.
    private static let packages: [String: AgentKind] = ["@anthropic-ai/claude-code": .claude, "@openai/codex": .codex,
                                                        "opencode-ai": .opencode, "@earendil-works/pi-coding-agent": .pi]

    /// A package without its version: `@openai/codex` from `@openai/codex@latest`.
    private static func packageName(_ spec: String) -> String {
        guard let at = spec.dropFirst().firstIndex(of: "@") else { return spec }
        return String(spec[..<at])
    }

    /// The program's name from its path. Claude Code's own installer runs a binary named by its version, such as
    /// `~/.local/share/claude/versions/2.1.337`, so a file in a `versions` folder takes the name of the folder above.
    private static func program(_ word: String) -> String {
        let parts = word.split(separator: "/").map(String.init)
        if parts.count >= 3, parts[parts.count - 2] == "versions" { return parts[parts.count - 3] }
        return parts.last ?? word
    }

    /// A program that runs an Agent's script, such as Pi's: the Agent is the script's name.
    private static let runtimes: Set<String> = ["node", "bun"]

    static func name(_ word: String) -> String {
        word.split(separator: "/").last.map(String.init) ?? word
    }
}

/// What D1 lists for one Agent's program: the flags that make a run something other than a session, its subcommands, and
/// how it takes a conversation to resume. It is the one place that knows each program's command line.
fileprivate struct InvocationTable {
    /// A print run or an answer about the program. Any word of the line makes it so.
    let flags: Set<String>
    /// Programs of their own. The line's first word that is no flag names one.
    let subcommands: Set<String>
    /// `--resume <id>` or `--resume=<id>`.
    let resumeFlags: Set<String>
    /// `codex resume <id>`: the subcommand that takes the id.
    let resumeSubcommand: String?
    /// Whether a word is an id of this Agent. A `--resume` can take a search term, which is not a conversation.
    let isConversation: (String) -> Bool

    func conversation(in arguments: [String], subcommand: String?) -> String? {
        var words = arguments[...]
        while let word = words.popFirst() {
            var value: String?
            if resumeFlags.contains(word) {
                value = words.first
            } else if let equals = word.firstIndex(of: "="), resumeFlags.contains(String(word[..<equals])) {
                value = String(word[word.index(after: equals)...])
            } else if let resumeSubcommand, word == resumeSubcommand, subcommand == word {
                value = words.first
            }
            if let value { return isConversation(value) ? value : nil }
        }
        return nil
    }
}

fileprivate extension AgentKind {
    /// Nil for an Agent that is not built in: its program has no list.
    var table: InvocationTable? {
        switch self {
        case .claude:
            return InvocationTable(
                flags: ["-p", "--print", "-v", "--version", "-h", "--help", "--input-format", "--output-format"],
                subcommands: ["accept-program", "agents", "attach", "auth", "auto-mode", "doctor", "gateway", "help", "import", "install",
                              "kill", "logs", "mcp", "plugin", "plugins", "purge", "respawn", "rm", "setup-token", "stop", "ultrareview",
                              "update", "upgrade"],
                resumeFlags: ["-r", "--resume"], resumeSubcommand: nil, isConversation: Self.isUUID)
        case .codex:
            return InvocationTable(
                flags: ["-h", "--help", "-V", "--version"],
                subcommands: ["a", "agents", "app", "app-server", "apply", "archive", "cloud", "completion", "debug", "delete", "doctor",
                              "e", "exec", "exec-server", "features", "help", "login", "logout", "mcp", "migrate-nfs-db", "migrate-rollouts",
                              "plugin", "queue", "remote-control", "review", "sandbox", "unarchive", "update"],
                resumeFlags: [], resumeSubcommand: "resume", isConversation: Self.isUUID)
        case .opencode:
            return InvocationTable(
                flags: ["-h", "--help", "-v", "--version"],
                subcommands: ["acp", "agent", "attach", "auth", "completion", "db", "debug", "export", "github", "import", "mcp", "models",
                              "plug", "plugin", "pr", "providers", "run", "serve", "session", "stats", "uninstall", "upgrade", "web"],
                resumeFlags: ["-s", "--session"], resumeSubcommand: nil, isConversation: Self.isSafeID)
        case .pi:
            return InvocationTable(
                flags: ["-p", "--print", "-h", "--help", "-v", "--version", "--export", "--list-models"],
                subcommands: ["auth", "config", "install", "list", "mcp", "remove", "uninstall", "update"],
                resumeFlags: ["--session"], resumeSubcommand: nil, isConversation: Self.isSafeID)
        case .named:
            return nil
        }
    }

    private static func isUUID(_ word: String) -> Bool { UUID(uuidString: word) != nil }

    private static func isSafeID(_ word: String) -> Bool { AgentConversation(kind: .opencode, id: word).hasSafeID }
}

/// What a Pane shows of its Agent: the one rule that the Chat View's offer, the Conversation Feed and the phone's list use.
public enum AgentPhase: Equatable, Sendable {
    /// No Agent runs, or one that no client can follow.
    case none
    /// Its program runs or was typed, and its Extension has not reported a conversation. The Send box is off.
    case starting(AgentStart)
    /// The Extension reported. `conversation` is nil for a Codex that shows its id in the title and has no report yet:
    /// an empty chat, with the Send box on.
    case running(AgentKind, conversation: String?)
}

extension TmuxPane {
    /// `agentPhase` of an Agent that a client can follow: a built-in Agent reads its Transcript, and an Agent that is not
    /// built in needs the Chat Adapter that its Pane names (ADR 0121).
    public var chatPhase: AgentPhase {
        if case .running(.named, _) = agentPhase, adapterCommand == nil { return .none }
        return agentPhase
    }

    /// A running Agent that names its conversation wins over a start. A start needs `agentStart`, which only the Host's
    /// read of the Pane's processes and `@muxify_agent_starting` sets (`PaneCommandLines.apply`).
    public var agentPhase: AgentPhase {
        if Agent.runs(in: self), let kind = AgentKind(rawValue: agent) {
            if !agentConversation.isEmpty { return .running(kind, conversation: agentConversation) }
            if kind == .codex, CodexReports.prefix(in: title) != nil { return .running(.codex, conversation: nil) }
        }
        return agentStart.map(AgentPhase.starting) ?? .none
    }
}
