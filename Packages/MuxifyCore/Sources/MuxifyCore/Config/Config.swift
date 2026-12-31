#if canImport(AppKit)
import AppKit
#endif
import Foundation
import Yams

/// A Config value that could not apply, or the syntax error that stopped the
/// whole file from applying.
public struct ConfigProblem: Equatable, CustomStringConvertible {
    public let path: String
    public let line: Int
    public let message: String

    public var description: String { "\(path):\(line): \(message)" }
}

/// A Config file that is not valid YAML. Nothing in it applies.
public struct ConfigSyntaxError: Error, Equatable {
    public let problem: ConfigProblem
}

/// What the Sidebar lists above the Agents section: the Board or the Sessions. Raw values are the stored choice and the
/// names of the keys stored by mode, as an older Muxify wrote them, so the Board keeps "Topics".
public enum SidebarMode: String, Sendable {
    case board = "Topics"
    case sessions = "Sessions"

    /// The name that the buttons, the menus and the Commands show.
    public var title: String {
        switch self {
        case .board: "Board"
        case .sessions: "Sessions"
        }
    }
}

/// The Config: how Muxify itself behaves, read from a YAML file.
public struct Config: Equatable {
    public init() {}

    public var sidebar = Sidebar()
    /// What `SessionPathDiscovery` found for `sessionRoots` last. Loading a Config never fills it.
    public var sessionPaths: [SessionPath] = []
    /// `sessions.paths`, in Config order.
    public var sessionRoots: [SessionPathRoot] = []
    /// A SessionPath path as the Config wrote it, `~` included, to its alias, from `sessions.aliases`.
    public var sessionAliases: [String: String] = [:]
    public var topics = Topics()
    public var notifications = Notifications()
    public var hints = Hints()
    public var browser = Browser()

    /// The Browser renders on this Mac, so only the Local Config sets it.
    public struct Browser: Equatable {
        public var vimKeys = true
        /// `browser.history`: Browser History records the pages that the user loads. On by default.
        public var history = true
    }

    /// The `diagnostics` section: the app logs freezes, CPU and errors to a file (docs/development.md). It is about
    /// the app on this Mac, so only the Local Config sets it.
    public struct Diagnostics: Equatable {
        /// `diagnostics.enabled`: off by default.
        public var enabled = false
        /// `diagnostics.display_links`: the display-link probe, off by default, since it fills the log fast.
        public var displayLinks = false
        /// `diagnostics.record_panes`: the app keeps the last minutes of each native Pane in memory, for Save Pane
        /// Recording. Off by default, since a Pane can show secrets.
        public var recordPanes = false

        public init(enabled: Bool = false, displayLinks: Bool = false, recordPanes: Bool = false) {
            self.enabled = enabled
            self.displayLinks = displayLinks
            self.recordPanes = recordPanes
        }
    }

    public var diagnostics = Diagnostics()

    /// The `chat_view` section: which view an Agent's Pane opens in (ADR 0115). Every Pane where an Agent runs offers both
    /// views whatever it says. It is about the app on this Mac, so only the Local Config sets it.
    public struct ChatView: Equatable {
        /// Whether an Agent's Pane opens in the Chat View. Off, it opens in the Terminal View.
        public var opensAgents = false

        public init(opensAgents: Bool = false) { self.opensAgents = opensAgents }
    }

    public var chatView = ChatView()

    /// The `agents` section: what the user calls an Agent that the Pane names (ADR 0120). The Agent names its own Chat
    /// Adapter in its Pane (ADR 0121).
    public struct AgentConfig: Equatable, Sendable {
        /// `agents.<name>.name`: what the sidebar calls the Agent, in place of the name the Pane wrote.
        public var name: String?

        public init(name: String? = nil) {
            self.name = name
        }
    }

    public var agents: [String: AgentConfig] = [:]

    /// What the sidebar and the palette call the Agent: its `name` in `agents`, else its own name.
    public func displayName(of kind: AgentKind) -> String {
        if case .named(let name) = kind, let given = agents[name]?.name { return given }
        return kind.displayName
    }

    /// The `update` section: Muxify's background checks for a newer build, and the Update Channel it reads. It is
    /// about the app on this Mac, so only the Local Config sets it.
    public struct Update: Equatable {
        /// `update.check`: a background check at launch and every 24 hours. On by default; Check for Updates
        /// works either way.
        public var check = true
        /// `update.channel`: which feed the updater reads. Nil reads the build's own channel: a Release reads
        /// stable and a Tip Build tip (`UpdateFeed.buildChannel`).
        public var channel: Channel?

        /// The Update Channel: Releases only, or every Tip Build too.
        public enum Channel: String, Equatable {
            case stable, tip
        }

        public init(check: Bool = true, channel: Channel? = nil) {
            self.check = check
            self.channel = channel
        }
    }

    public var update = Update()

    public struct Hints: Equatable {
        public var holdDelay: TimeInterval? = 0.35
        public var cards = Surface(always: true)
        public var windows = Surface(always: false)
        public var tabs = Surface(always: true)
        public var terminal = Terminal()

        public init() {}

        public struct Surface: Equatable {
            public var always: Bool
            public var hold = true
        }

        public struct Terminal: Equatable {
            public var hold = true
        }
    }

    public struct Topics: Equatable, Sendable {
        public var sessionOrder = SessionOrder.oldestFirst
        /// What `topics.in_play` was, for the one-time import of the Bench line (`TopicTable.importBenchLine`) and for
        /// nothing else: the number of In Play places, when the Config sets one. The Config also gets a problem.
        public static let importedInPlayDefault = 3
        public internal(set) var importedInPlay: Int?
        /// The days that Forget Settled Older Than… offers first. It forgets nothing by itself.
        public var forgetSettledOlderThan = 14
        /// When Muxify launches, it Reopens every Dormant open Topic, once per launch per Environment. False: Dormant
        /// Topics stay Dormant until the user goes to them.
        public var reopenAtLaunch = false
        /// `worktrees.recreate_on_reopen`: where no Reopen page asks first (the CLI, Reopen at launch, a Host's other
        /// clients), Reopen and Start Fresh make a Muxify Worktree again when its folder is gone. False: they refuse,
        /// unless the request says `--recreate-worktrees`, and Reopen at launch leaves the Topic Dormant.
        public var recreateWorktreesOnReopen = true

        public init() {}
    }

    public struct Notifications: Equatable, Sendable {
        public var manualRead = false
        public var doneEnabled = true
        public var failedEnabled = true
        public var blockedEnabled = true

        public init() {}
    }

    public struct Sidebar: Equatable {
        /// `sidebar.board`: the Board view.
        public var board = true
        public var sessions = true
        /// Animate switching between the Board and the Sessions. False keeps swipes and buttons, with an instant switch.
        public var animateSwitching = true
        /// The Agents section, for each Sidebar view. Nil leaves that view to the View menu's Show Agents;
        /// a value decides, and the menu item is disabled in that mode.
        public var agents = PerMode<Bool?>(nil)
        /// The Pane rows. Nil leaves the choice to the View menu's Show Panes; a value decides in both modes.
        public var panes: Bool?
        public var agentsScope = PerMode(AgentsScope.active)
        public var formats = SidebarFormats()
        /// `titles.wrap`: a Topic or Session card's title wraps onto as many lines as it needs.
        /// False keeps it on one line and cuts it with "…".
        public var wrapsTitles = true
        /// `card_rows`: how many rows an open card lists before "N more…". Nil (`all`) lists every row.
        public var cardRows: Int? = 5
        public var windowTooltips = WindowTooltips.always
        public var sessionCards = SessionCards.any
        /// `peek_double_tap`: the limits of the double tap that opens the held peek on the rail. Nil (`false`)
        /// turns the double tap off.
        public var peekDoubleTap: PeekDoubleTap? = PeekDoubleTap()
        /// `peek_hold_delay`: the seconds a held peek that a step or card key opened waits before it shows. 0 shows it at once.
        public var peekHoldDelay: TimeInterval = 0.3

        /// A tap of the card modifier is a press up to `tap` seconds long. The second press must start within
        /// `gap` seconds after the tap goes up.
        public struct PeekDoubleTap: Equatable {
            public var tap: TimeInterval = 0.2
            public var gap: TimeInterval = 0.25
            public init(tap: TimeInterval = 0.2, gap: TimeInterval = 0.25) {
                self.tap = tap
                self.gap = gap
            }
        }

        /// Which Session cards stay open when the Location moves to a Session. Topic cards keep their own rule.
        public enum SessionCards: String {
            /// Only the Location's Session card; one opened by hand stays open until the next move.
            case one
            /// Every card the user opened, and the Location's.
            case any
        }

        /// When a Window row opens its hover label, in either Sidebar view.
        public enum WindowTooltips: String {
            case off
            /// Only when the row cuts off its formatted title.
            case truncated
            case always
        }

        /// The mode the Sidebar shows when the user chose `chosen`; a mode that is off gives way to the other.
        public func shownMode(chosen: SidebarMode) -> SidebarMode {
            board && (!sessions || chosen == .board) ? .board : .sessions
        }

        /// A setting with its own value in the Board view and in the Sessions view.
        public struct PerMode<Value: Equatable>: Equatable {
            public var board: Value
            public var sessions: Value

            public init(_ both: Value) {
                board = both
                sessions = both
            }

            public subscript(mode: SidebarMode) -> Value {
                get { mode == .board ? board : sessions }
                set { if mode == .board { board = newValue } else { sessions = newValue } }
            }
        }

        /// Which Agents the Agents section lists.
        public enum AgentsScope: String {
            /// Those of the Active Topic in the Board view, of the selected Window's Session in the Sessions view.
            case active
            case window
            case all
        }
    }

    public var keybinds = Keybinds.defaults
    /// Height of the app's header in points at the Interface font size 12; at least 24 to fit its buttons. The header
    /// shows it times the factor of `interfaceFontSize` (ADR 0068).
    public var headerHeight: Double = 30
    /// `ui.status_line`: the Session name and Window selector in the header.
    public var statusLine = StatusLine()

    public struct StatusLine: Equatable {
        /// `enabled`: show the Session name and Window selector, independently of Git and panel controls.
        public var enabled = true
        /// `session.wrap`: while the Sidebar shows, the Session name stays over the Sidebar, and a long one is cut
        /// with "…" in the middle. False shows it whole and lets it push the Window list right.
        public var wrapsSession = true
    }

    /// `ui.pulse`: every Working mark moves. False keeps them still.
    public var pulse = true
    /// `ui.native_panes`: the Terminal draws each tmux Pane in a Surface of its own, instead of the one screen that tmux
    /// draws. A change applies the next time a Terminal attaches.
    public var nativePanes = true
    /// `ui.inactive_pane_opacity`: how much of each Pane but the active one stays visible with Native Panes. 1 is no
    /// Pane fade.
    public var inactivePaneOpacity = AppearanceOpacity(light: 1, dark: 1)
    /// `ui.pane_controls`: the Pane under the pointer shows its Pane Controls.
    public var paneControls = true
    /// `ui.focus_marker`: a short line on the top edge of the side that has Focus, while the Terminal and the Browser
    /// both show.
    public var focusMarker = false
    /// `ui.focus_marker_color`. Nil is the system accent color.
    public var focusMarkerColor: MarkColor?
    /// `ui.focus_marker_opacity`.
    public var focusMarkerOpacity = AppearanceOpacity(light: 0.45, dark: 0.45)
    /// `ui.agent_colors`.
    public var agentColors = AgentColors()
    /// `ui.find_colors`.
    public var findColors = FindColors()
    /// The keybinds of an open Command Palette (`keybindings.command_palette`).
    public var paletteKeybinds = PaletteKeybinds.defaults
    /// The keybinds of a find bar's field (`keybindings.find`).
    public var findKeybinds = FindKeybinds.defaults
    /// In Config order (ADR 0009).
    public var commandPalettes = CommandPaletteConfig.defaults
    /// The Go to… palette: the Config's own, else the default one. Its rules rank Go to…, the Host's `go-to` and the Host CLI's `session-paths`.
    public var goToPalette: CommandPaletteConfig { commandPalettes.first { $0.name == CommandPaletteConfig.goTo.name } ?? .goTo }
    /// `pick_lists`: the rules of the Action lists it names.
    public var pickLists: [ActionList: PickRules] = [:]
    /// `ui.font_size`: the Interface font size, which all of Muxify's own text keeps its ratio to (ADR 0068).
    public var interfaceFontSize = InterfaceFontSize()
    /// `ui.sidebar.font_family`: the Sidebar font family, `system` or an installed macOS family.
    public var sidebarFontFamily = "system"
    /// How the Git View opens.
    public var gitView = GitViewConfig()
    /// `worktrees.root_path`: the folder new Muxify Worktrees go in, as `<root>/<repository>/<name>`, on the
    /// Environment's machine. `~/` is that machine's home. Nil: `$XDG_STATE_HOME/muxify/worktrees` there.
    public var worktreesRoot: String?

    /// An Action list's rules: its `pick_lists` entry, else every kind and the standard tiebreak.
    public func rules(for list: ActionList) -> PickRules { pickLists[list] ?? .standard }

    /// This Config, with what names folders on `host`'s machine taken from `host`: the Session Paths, their aliases,
    /// the Pick lists that rank them, and the Muxify Worktrees' folder. An App Window that shows several Environments
    /// runs with the local Config, and uses the Host's for the Host's folders (ADR 0142).
    public func withFolders(of host: Config) -> Config {
        var config = self
        config.sessionRoots = host.sessionRoots
        config.sessionAliases = host.sessionAliases
        config.sessionPaths = host.sessionPaths
        config.pickLists = host.pickLists
        config.worktreesRoot = host.worktreesRoot
        return config
    }
    /// The Ghostty config file the terminal loads on top of Ghostty's
    /// default files, as an absolute path.
    public var ghosttyConfigFile: String?
    /// `ghostty.theme`: the Terminal's Ghostty `theme`, spelled as Ghostty spells it, which wins over every Ghostty
    /// config file. Nil: `defaultGhosttyTheme`, under the Ghostty config files.
    public var ghosttyTheme: String?
    /// The Ghostty themes that apply when neither the Config nor a Ghostty config file sets one.
    public static let defaultGhosttyThemes = (light: "iTerm2 Solarized Light", dark: "Dracula")
    /// `defaultGhosttyThemes` as Ghostty spells the pair.
    public static var defaultGhosttyTheme: String { ghosttyTheme(light: defaultGhosttyThemes.light, dark: defaultGhosttyThemes.dark) }
    static func ghosttyTheme(light: String, dark: String) -> String { "light:\(light),dark:\(dark)" }
    /// `override`: the Config Override paths the Config names, resolved, in list order, missing ones included
    /// (ADR 0075).
    public var overrides: [String] = []
    /// In file order; Local is always available and is never declared here.
    public var remoteEnvironments: [RemoteEnvironment] = []
    public var problems: [ConfigProblem] = []

    /// Reads the Config at `path`, with the Config Overrides it names merged on
    /// top (ADR 0075). A missing file gives the defaults. A value that cannot
    /// apply is skipped and recorded in `problems`; a syntax error in any of the
    /// files fails the whole read. A Remote Environment's Config is at
    /// `host:path`, skips the sections about the app itself (ADR 0010), and its
    /// Override paths resolve on that machine as `host:path`.
    public static func load(path: String, isRemote: Bool = false,
                     fontFamilies: @escaping () -> [String]? = { SidebarTypography.knownFontFamilies },
                     read: (String) -> String?) -> Result<Config, ConfigSyntaxError> {
        guard let text = read(path) else { return .success(Config()) }
        let root: Node?
        do {
            root = try Yams.compose(yaml: text)
        } catch {
            return .failure(ConfigSyntaxError(path: path, error))
        }
        guard let root else { return .success(Config()) }
        return withoutActuallyEscaping(read) { read in
            MergedConfigTree.merge(root, path: path, isRemote: isRemote, read: read).map { tree in
                var reader = ConfigReader(tree: tree, isRemote: isRemote, read: read, fontFamilies: fontFamilies)
                reader.readSections(tree.root)
                return reader.config
            }
        }
    }

    /// What Open Config writes into a new Config file.
    public static var template: String {
        func spell<Action: KeybindAction>(_ defaults: KeyValuePairs<Action, [String]>, indent: String) -> String {
            defaults.map { action, spellings in
                "#\(indent)\(action.rawValue): \(spellings.count == 1 ? spellings[0] : "[\(spellings.joined(separator: ", "))]")"
            }.joined(separator: "\n")
        }
        return """
        # Muxify Config. Muxify reloads it when it changes.
        #
        # # Config Overrides: files whose settings apply on top of this one, such
        # # as a file only this machine has. A mapping merges key by key, and a
        # # list or a single value replaces this file's. One path or a list; a
        # # later one wins. A missing file is skipped. ~/ is the home directory;
        # # a relative path starts at the directory of this file.
        # override: ~/.config/muxify/config.override.yaml
        #
        # ghostty:
        #   # The Ghostty config the terminal loads after Ghostty's default
        #   # files. ~/ is the home directory; a relative path starts at the
        #   # directory of this file.
        #   config_file: ~/.config/ghostty/config
        #   # The Terminal's Ghostty theme, over any theme a Ghostty config
        #   # sets: one theme, or one for light appearance and one for dark.
        #   # Without it, a theme from a Ghostty config applies, else this one.
        #   theme:
        #     light: iTerm2 Solarized Light
        #     dark: Dracula
        #
        # ui:
        #   # The Interface font size: the size in points, like Ghostty's
        #   # font-size, that all of Muxify's own text keeps its ratio to. The
        #   # Terminal and the Browser's pages keep their own. From 9 to 24.
        #   # Changes apply live.
        #   font_size: 12
        #   # Header height in points at font_size 12 (minimum 24); it grows
        #   # with font_size. Changes apply live.
        #   header_height: 30
        #   status_line:
        #     # Show the Session name and Window selector. Git and other controls stay visible.
        #     # While on, tmux shows no status line of its own where the Terminal is.
        #     enabled: true
        #     session:
        #       # A long Session name is cut with "…" in the middle to stay over
        #       # the Sidebar. false shows it whole and lets it push the Window
        #       # list right.
        #       wrap: true
        #   # false keeps every Working mark still.
        #   pulse: true
        #   # true draws each tmux Pane in a terminal of its own, at the
        #   # place that tmux gives it. A change applies the next time a Terminal
        #   # attaches.
        #   native_panes: true
        #   # How much of each Pane but the active one stays visible with
        #   # native_panes: above 0 and at most 1, or a mapping with light and dark.
        #   # 1 fades none. Changes apply live.
        #   inactive_pane_opacity: 1
        #   # false hides the buttons at the top right of the Pane under the pointer.
        #   pane_controls: true
        #   # A short line on the top edge of the Terminal or the Browser, whichever
        #   # has Focus. It shows only while both show.
        #   focus_marker: false
        #   # The marker's color: accent (the macOS accent color), a color as in
        #   # agent_colors, or a mapping with light and dark.
        #   focus_marker_color: accent
        #   # Above 0 and at most 1, or a mapping with light and dark.
        #   focus_marker_opacity: 0.45
        #   # The color of each Agent mark, in the Sidebar and the Command
        #   # Palette: blue, orange, red, green, yellow, purple, pink, teal,
        #   # gray, or a quoted '#RRGGBB'.
        #   agent_colors:
        #     working: gray
        #     done: blue
        #     blocked: orange
        #     failed: red
        #   # The highlight of Find in Pane's matches and of its current match:
        #   # one color name as in agent_colors or a quoted '#RRGGBB', the same
        #   # in every theme.
        #   find_colors:
        #     match: '#FFD54F'
        #     current: '#FF9600'
        #   sidebar:
        #     # The font family of Sidebar text: system, or an installed macOS
        #     # font family (case-insensitive). Changes apply live.
        #     font_family: system
        #
        # git_view:
        #   # The Git View (toggle_git_view, cmd+g) shows the current Window's
        #   # repository: popup over the App Window, or fullscreen in the
        #   # terminal's place.
        #   display: popup
        #   # The popup's share of the App Window, like tmux's
        #   # display-popup -w 80% -h 80%: from 10% to 100%.
        #   width: 80%
        #   height: 80%
        #   # What e runs in a new tmux Window to edit a file, in the
        #   # repository's folder: {file} and {line} are filled in and
        #   # quoted. Without it: ${VISUAL:-${EDITOR:-vi}} +{line} {file}
        #   editor: nvim +{line} {file}
        #   # false runs editor with no Window, for a command that hands the
        #   # file to an editor that already runs, such as
        #   # nvim --server <socket> --remote {file}.
        #   editor_in_window: true
        #
        # sessions:
        #   # Folders where you open Sessions. A path may be a glob, and each
        #   # folder it matches is a root. depth 0 (the default) is the root
        #   # itself; 1 lists its subfolders, 2 goes two levels deep. Hidden
        #   # folders are skipped, and so are folders this machine doesn't
        #   # have. A repository is one SessionPath, with its Worktrees as rows.
        #   # display_depth is how many trailing folder names name a SessionPath.
        #   paths:
        #     - path: ~/Dev/*/*
        #       display_depth: 2
        #     - path: ~/sessionPaths
        #       depth: 1
        #     - path: ~/.dotfiles
        #   # The name lists and the Sidebar show for a SessionPath, by its path.
        #   # tmux Sessions keep the folder name, and typing it still finds
        #   # the SessionPath.
        #   aliases:
        #     - ~/Dev/obsidian_vaults/notes: My Notes
        #
        # worktrees:
        #   # The folder new Muxify Worktrees go in, as <root_path>/<repository>/<name>.
        #   # A project's .worktree.json worktreePath replaces it. The default is
        #   # $XDG_STATE_HOME/muxify/worktrees.
        #   root_path: ~/worktrees
        #   # The CLI and Reopen at launch make a removed Worktree again from its
        #   # branch. false: the CLI needs --recreate-worktrees, and Reopen at launch
        #   # skips the Topic. The app always shows the Reopen page first.
        #   recreate_on_reopen: true
        #
        # command_palettes:
        #   # A palette opens with its sources selected: topics, sessions (with
        #   # the SessionPaths above), windows, agents or commands. Cmd+1–Cmd+5
        #   # select the others too. The defaults are Commands on cmd+shift+p
        #   # and Go to… on cmd+p. An empty list removes both palettes.
        #   - name: Commands
        #     keybinding: cmd+shift+p
        #     sources: [commands]
        #   - name: Go to…
        #     keybinding: cmd+p
        #     sources: [topics, sessions]
        #     # grouped puts each source under its own header; ranked ranks
        #     # the rows of every source in one list for a query.
        #     order: grouped
        #     # On an equal match, the first rule that differs decides:
        #     # open, running, visit, activity or length.
        #     tiebreak: [open, length, running, visit, activity]
        #     # The kinds of rows it lists; without show, every kind:
        #     # topic, settled, session, topic-session,
        #     # session-path, worktree, window, agent or command.
        #     show: [topic, settled, session, session-path, worktree]
        #   - name: Agents
        #     keybinding: cmd+shift+o
        #     sources: [agents]
        #
        # pick_lists:
        #   # An Action's list takes show and tiebreak as a palette does:
        #   # add_session, move, move_session or worktree_start.
        #   add_session:
        #     show: [session-path]
        #
        # remote_environments:
        #   # A Remote Environment's App Window uses that machine's own Config
        #   # when it has one, without its ghostty, browser and remote_environments.
        #   - name: Macbook Home
        #     host: macbook-home.example.ts.net
        #     username: your-user
        #     # port: 22
        #     # identity_file: ~/.ssh/id_ed25519
        #     # forward_agent: false  # Agent forwarding is enabled by default.
        #
        # sidebar:
        #   board: true
        #   sessions: true
        #   # false switches the Board and the Sessions instantly, without a swipe preview or animation.
        #   animate_switching: true
        #   # The Agents section and the Pane rows. Leave them out to choose in the
        #   # View menu; a value here decides, and the menu item is disabled.
        #   agents: true
        #   panes: false
        #   # active: Agents of the Topic or Session you look at. all: every Agent.
        #   # window: Agents of the selected Window; every Agent if none is selected.
        #   agents_scope: active
        #   # agents and agents_scope also take one value for each Sidebar view:
        #   # agents:
        #   #   board: true
        #   #   sessions: false
        #   # agents_scope:
        #   #   board: active
        #   #   sessions: all
        #   # A long Topic or Session card title wraps onto more lines. false keeps
        #   # it on one line and cuts it with "…" at the card's edge.
        #   titles:
        #     wrap: true
        #   # Rows an open card lists before "N more…", or all to list every row.
        #   card_rows: 5
        #   # Window hover labels: off, truncated (only when the title is cut off), or always.
        #   window_tooltips: always
        #   # Session cards open when the Location moves to their Session: one
        #   # keeps only that card open, any keeps every card the user opened.
        #   session_cards: any
        #   # On the rail, tap the card modifier and press it again to open the held peek.
        #   # tap is the longest press that counts as a tap, gap the longest wait between
        #   # the two presses, both in milliseconds. false turns the double tap off.
        #   peek_double_tap:
        #     tap: 200
        #     gap: 250
        #   # Seconds that the held peek of a step or card key waits before it shows,
        #   # so a quick step shows no peek. 0 shows it at once.
        #   peek_hold_delay: 0.3
        #   # Titles and summaries set plain text. Each Format can have topics/sessions values.
        #   # An empty summary hides its line. An empty title uses its default.
        #   formats:
        #     topic:
        #       title: '#{topic_title}'
        #       summary: '#{window_count} Windows'
        #     session:
        #       title: '#{session_name}'
        #     window:
        #       title: '#{window_title}'
        #       summary: '#{pane_current_command}'
        #       # Omitted or null parts keep native content. Empty strings hide them.
        #       left: '#{current_app_icon}'
        #       right: '#{symbol:globe} #{tab_count}  #{symbol:rectangle.split.2x1} #{window_panes}'
        #     pane:
        #       title: '#{pane_label}'
        #       summary: ''
        #     agent:
        #       title: '#{window_name}'
        #       summary: '#{agent_group}'
        #
        # hints:
        #   hold_delay: 0.35 # seconds; 0 shows at once; false disables hold Hints
        #   cards: { always: true, hold: true }
        #   windows: { always: false, hold: true }
        #   tabs: { always: true, hold: true }
        #   terminal: { hold: true }
        #
        # browser:
        #   # h, j, k, l, d, u, gg and G scroll the page when the page does
        #   # not use the key itself and no text field has Focus.
        #   vim_keys: true
        #   # Records the pages that you load, so that the address field
        #   # suggests them. On by default.
        #   history: true
        #
        # diagnostics:
        #   # Logs each freeze, with a sample of the app taken during it, CPU
        #   # and memory each minute, and errors to ~/Library/Logs/Muxify,
        #   # one file a day, kept for 7 days. Off by default.
        #   enabled: false
        #   # Logs each AppKit animation and the display links it leaves
        #   # running. It fills the log fast, so it is off by default.
        #   display_links: false
        #
        # chat_view:
        #   # Every Pane where an Agent runs can switch between the Terminal
        #   # View and the Chat View: its conversation, its Approvals as
        #   # cards, and a Composer. On, an Agent's Pane opens in the Chat
        #   # View. Off, it opens in the Terminal View. Off by default.
        #   # (The older name of this key, `enabled`, still works.)
        #   open_agents: false
        #
        # agents:
        #   # An Agent whose Extension writes another name than claude,
        #   # codex, opencode or pi into the Pane is an Agent with a Status
        #   # and a Terminal View. The Agent gives itself the Chat View when
        #   # it names its Chat Adapter in the Pane. `name` is what the
        #   # sidebar shows.
        #   membr:
        #     name: Membr
        #
        # update:
        #   # Checks for a newer Muxify at launch and every 24 hours, and
        #   # shows it on the Update Button. Check for Updates works either
        #   # way. On by default.
        #   check: true
        #   # stable offers Releases; tip offers every Tip Build, a build of
        #   # each commit on master. Unset, a Release reads stable and a Tip
        #   # Build reads tip. Moving to stable keeps a Tip Build until a
        #   # Release is newer.
        #   channel: stable
        #
        # notifications:
        #   manual_read: false
        #   done_enabled: true
        #   failed_enabled: true
        #   blocked_enabled: true
        #
        # topics:
        #   # The order of a Topic's Sessions, by when tmux created them:
        #   # oldest_first or newest_first. Once you move a Session, the Topic
        #   # keeps your order, and a new Session goes to this order's end.
        #   session_order: oldest_first
        #   # The number of days that Forget Settled Older Than… offers first.
        #   # It forgets the Settled Topics that were Settled more days ago.
        #   # Muxify never forgets a Topic by itself.
        #   forget_settled_older_than: 14
        #   # true: when Muxify launches, it Reopens every Dormant Topic, as
        #   # going to it does, for example after a restart. Settled and Empty
        #   # Topics stay as they are. false: a Topic Reopens when you go to it.
        #   reopen_at_launch: false
        #
        # keybindings:
        #   # An action maps to one trigger or a list of them, spelled as in
        #   # Ghostty. Naming an action replaces its defaults, and [] leaves it
        #   # with no keybinding. A trigger listed here is taken from the
        #   # defaults of other actions.
        #   # Keybindings work throughout Muxify, including in the Browser.
        #   # open_settings opens Settings, also while the Terminal has Focus.
        #   # focus_terminal also uses Ctrl+backquote, Ctrl+0 and Alt+0.
        #   # Cmd+backquote stays available for macOS App Window switching.
        #   # select_card_1 through select_card_9 Jump To Topic or Session cards.
        #   # select_tab_1 through select_tab_9 select Tabs and show the Browser.
        #   # split_pane_right (Cmd+D), split_pane_down (Cmd+Shift+D), split_pane_left
        #   # and split_pane_up run tmux's split-window themselves, so they need no
        #   # tmux key binding. split_pane_left and split_pane_up are unbound.
        #   # split_window_right and split_window_down add a Pane along the Window's
        #   # whole right or bottom edge, as split-window -f does, and are unbound.
        #   # An older Host Server makes a normal split for them.
        #   # equalize_panes spreads the Window's Panes out evenly with tmux's
        #   # select-layout -E, whatever the tmux config binds, and is unbound.
        #   # select_pane_left, select_pane_right, select_pane_up and select_pane_down
        #   # make the Pane in that direction active; select_pane_previous and
        #   # select_pane_next the Pane before or after it in tmux's order. They run
        #   # tmux's select-pane themselves and are unbound.
        #   # close_pane closes the current Pane with kill-pane, and asks first where a program runs in it or it
        #   # is the Window's last Pane. It is unbound.
        #   # toggle_zoom_pane, close_pane, equalize_panes, resize_pane_*, select_pane_* and find_in_pane act only while the
        #   # Terminal has Focus. split_pane_* and split_window_* act while the Terminal or the Chat View has Focus.
        #   # find_in_page, select_next_tab, select_prev_tab,
        #   # browser_back and browser_forward act only while the Browser has Focus. With Focus
        #   # elsewhere, their keys go on to Ghostty, the page or the menu.
        #   # resize_pane_* move the Pane's border 10 cells and are unbound.
        #   # Hold the exact modifiers alone to show Hints after hints.hold_delay.
        #   # On the Board rail, hold the modifiers of a card key alone for
        #   # 0.35 seconds to open the Sidebar peek, even with hold Hints off.
        #   # Hints show the resolved triggers. The shortcuts act without a wait.
        #   # select_window_1 through select_window_9 pick the first through
        #   # ninth Windows, not their tmux indices. In the Board view they are
        #   # the Windows of the Active Topic, as its card lists them, across
        #   # its Sessions; in the Sessions view, and for No Topic, those of
        #   # the current Session.
        #   # select_next_window and select_prev_window wrap within the same
        #   # Windows and have no keybindings until you assign them.
        #   # toggle_last_window selects the Last Window, the one shown before
        #   # the current one: in the Board view, the Active Topic's, which
        #   # Muxify keeps; in the Sessions view, the Session's, as tmux's
        #   # last-window does. Again, it goes back. It acts whatever has
        #   # Focus and is unbound.
        #   # select_next_topic_window and select_prev_topic_window step
        #   # through every Window of the Active Topic in the Board view, and
        #   # wrap within the Session in the Sessions view. They are unbound.
        #   # While the Browser has Focus, these four Window step actions
        #   # select the next or previous Tab instead.
        #   # select_next_session and select_prev_session step through the
        #   # Sessions the Sidebar shows: in the Board view, those of the Active
        #   # Topic. select_next_topic and select_prev_topic visit only cards
        #   # above the Bench line, including Pinned cards and Board Sessions,
        #   # even when the Bench shows. All four wrap and are unbound.
        #   # peek_next_card and peek_prev_card step the same way, and into a
        #   # Bench that shows, but act only while the held Sidebar peek is open.
        #   # peek_toggle_bench shows or hides the Bench in it. Press these over
        #   # the held modifiers: they win over the other keybinds then.
        #   # Otherwise the key goes on to the Terminal, the Browser or the menu.
        #   # The defaults:
        \(spell(ConfigAction.defaultSpelling, indent: "   "))
        #   # While a Command Palette is open, these act instead:
        #   command_palette:
        \(spell(PaletteAction.defaultSpelling, indent: "     "))
        #   # While the field of Find in Pane or Find in Page has Focus, these
        #   # act instead. close in the Terminal goes on to the active Pane, and
        #   # also closes Find in Pane when that Pane is the searched one.
        #   find:
        \(spell(FindAction.defaultSpelling, indent: "     "))

        """
    }
}

/// What Muxify runs with: the last Config that read without a syntax error,
/// and the problems of the latest read. A half-typed edit shows its syntax
/// error but does not reset the keybinds in use.
public struct LoadedConfig: Equatable {
    public private(set) var config = Config()
    public private(set) var problems: [ConfigProblem] = []

    public init() {}

    public mutating func update(sessionPaths: [SessionPath]) {
        config.sessionPaths = sessionPaths
    }

    public mutating func update(with result: Result<Config, ConfigSyntaxError>) {
        switch result {
        case .success(let config):
            self.config = config
            problems = config.problems
        case .failure(let error):
            problems = [error.problem]
        }
    }
}

extension ConfigSyntaxError {
    init(path: String, _ error: Error) {
        switch error as? YamlError {
        case let .scanner(context, message, mark, _), let .parser(context, message, mark, _), let .composer(context, message, mark, _):
            let text = [context?.text, message].compactMap { $0 }.joined(separator: ": ")
            problem = ConfigProblem(path: path, line: mark.line, message: text)
        case let .duplicatedKeysInMapping(duplicates, context):
            problem = ConfigProblem(path: path, line: context.mark.line, message: "duplicate key \(duplicates.joined(separator: ", "))")
        default:
            problem = ConfigProblem(path: path, line: 1, message: "\(error)")
        }
    }
}

/// Turns the YAML nodes of the Config and its Config Overrides into a Config,
/// skipping what cannot apply.
private struct ConfigReader {
    let tree: MergedConfigTree
    let isRemote: Bool
    let read: (String) -> String?
    let fontFamilies: () -> [String]?
    var config = Config()

    /// Who a trigger can be bound to anywhere in an App Window.
    private enum Claimant: Hashable {
        case action(ConfigAction)
        case palette(String)

        var description: String {
            switch self {
            case .action(let action): action.rawValue
            case .palette(let name): "the \(name) Command Palette"
            }
        }

        /// A Command Palette's trigger acts before every keybind, so it shares
        /// with nothing.
        func canShareTrigger(with other: Claimant) -> Bool {
            guard case .action(let action) = self, case .action(let otherAction) = other else { return false }
            return action.canShareTrigger(with: otherAction)
        }

        func takesDefault(_ trigger: KeyTrigger, from action: ConfigAction) -> Bool {
            guard case .action(let claimant) = self else { return true }
            return claimant.takesDefault(trigger, from: action)
        }
    }

    private struct Claim<Owner> {
        let owner: Owner
        let trigger: KeyTrigger
        let node: Node
    }

    /// The `keybindings` actions and Command Palettes, whose triggers are
    /// settled once every section is read.
    private var namedActions: [ConfigAction] = []
    private var palettes: [CommandPaletteConfig]?
    private var claims: [Claim<Claimant>] = []

    init(tree: MergedConfigTree, isRemote: Bool, read: @escaping (String) -> String?, fontFamilies: @escaping () -> [String]?) {
        self.tree = tree
        self.isRemote = isRemote
        self.read = read
        self.fontFamilies = fontFamilies
    }

    static let sections: [String: (inout ConfigReader, Node) -> Void] = [
        "topics": { $0.readTopics($1) },
        "notifications": { $0.readNotifications($1) },
        "hints": { $0.readHints($1) },
        "browser": { $0.readBrowser($1) },
        "diagnostics": { $0.readDiagnostics($1) },
        "chat_view": { $0.readChatView($1) },
        "agents": { $0.readAgents($1) },
        "update": { $0.readUpdate($1) },
        "sidebar": { $0.readSidebar($1) },
        "ghostty": { $0.readGhostty($1) },
        "ui": { $0.readUI($1) },
        "keybindings": { $0.readKeybindings($1) },
        "command_palettes": { $0.readCommandPalettes($1) },
        "pick_lists": { $0.readPickLists($1) },
        "git_view": { $0.readGitView($1) },
        "sessions": { $0.readSessions($1) },
        "worktrees": { $0.readWorktrees($1) },
        "remote_environments": { $0.readRemoteEnvironments($1) },
    ]

    /// About the app on this Mac, not the machine the Config is on.
    static let appSections: Set<String> = ["ghostty", "browser", "diagnostics", "chat_view", "update", "remote_environments"]

    mutating func readSections(_ root: Node) {
        config.overrides = tree.overridePaths
        config.problems = tree.problems
        for (name, key, value) in entries(of: root, "the Config") {
            // Read before the sections, by MergedConfigTree.
            if name == "override" { continue }
            if isRemote, Self.appSections.contains(name) { continue }
            guard let section = Self.sections[name] else {
                problem(at: key, "unknown section \"\(name)\"")
                continue
            }
            section(&self, value)
        }
        resolveKeybindings()
        // In file order, although conflicts are found after every section: the Config, then each Config Override.
        config.problems = config.problems.enumerated()
            .sorted {
                (tree.order(of: $0.element.path), $0.element.line, $0.offset)
                    < (tree.order(of: $1.element.path), $1.element.line, $1.offset)
            }
            .map(\.element)
    }

    /// A folder missing on this machine is not a problem: the Config may be shared by several Macs.
    public mutating func readSessions(_ node: Node) {
        for (name, key, value) in entries(of: node, "sessions") {
            switch name {
            case "paths": readSessionPaths(value)
            case "aliases": readSessionPathAliases(value)
            default: problem(at: key, "unknown key \"sessions.\(name)\"")
            }
        }
    }

    mutating func readSessionPaths(_ node: Node) {
        guard let sequence = node.sequence else {
            problem(at: node, "sessions.paths: expected a list")
            return
        }
        for item in sequence {
            guard item.mapping != nil else {
                problem(at: item, "sessions.paths: expected a mapping with a path")
                continue
            }
            let problemCount = config.problems.count
            var values: [String: Node] = [:]
            for (name, key, value) in entries(of: item, "a sessions.paths entry") {
                guard ["path", "depth", "display_depth"].contains(name) else {
                    problem(at: key, "unknown key \"sessions.paths.\(name)\"")
                    continue
                }
                values[name] = value
            }
            let path = values["path"].flatMap { $0.tag == Yams.Tag(.str) ? string($0) : nil }?.trimmingCharacters(in: .whitespacesAndNewlines)
            if path?.isEmpty != false || path?.rangeOfCharacter(from: .controlCharacters) != nil {
                problem(at: values["path"] ?? item, "sessions.paths.path: expected a path or a path glob")
            }
            let depth = count(values["depth"], "sessions.paths.depth", atLeast: 0) ?? 0
            let displayDepth = count(values["display_depth"], "sessions.paths.display_depth", atLeast: 1) ?? 1
            guard config.problems.count == problemCount, let path else { continue }
            config.sessionRoots.append(SessionPathRoot(path: written(path, at: values["path"] ?? item), depth: depth,
                                                       displayDepth: displayDepth))
        }
    }

    /// A whole number of at least `minimum`; nil when the key is missing or the value is wrong.
    private mutating func count(_ node: Node?, _ place: String, atLeast minimum: Int) -> Int? {
        guard let node, node.null == nil else { return nil }
        guard node.tag == Yams.Tag(.int), let number = node.int, number >= minimum else {
            problem(at: node, "\(place): expected a whole number of \(minimum) or more")
            return nil
        }
        return number
    }

    /// `~` stays, so each machine reads it as its own home folder. A relative path starts at the folder of the file
    /// that `node` was written in.
    private func written(_ path: String, at node: Node) -> String {
        if path == "~" || path.hasPrefix("~/") { return path }
        return ConfigFileSet.resolve(path, relativeTo: directory(of: node))
    }

    /// The folder of the file `node` was written in: the Config's, or a Config Override's.
    private func directory(of node: Node) -> String {
        (tree.file(of: node) as NSString).deletingLastPathComponent
    }

    mutating func readSessionPathAliases(_ node: Node) {
        guard let sequence = node.sequence else {
            problem(at: node, "sessions.aliases: expected a list")
            return
        }
        for entry in sequence {
            guard let pair = entry.mapping, pair.count == 1, let (key, value) = pair.first else {
                problem(at: entry, "sessions.aliases: expected one SessionPath path mapped to its alias")
                continue
            }
            guard key.tag == Yams.Tag(.str), let pattern = key.string, !pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                problem(at: key, "sessions.aliases: expected a SessionPath path")
                continue
            }
            guard value.tag == Yams.Tag(.str), let alias = value.string?.trimmingCharacters(in: .whitespaces), !alias.isEmpty,
                  alias.rangeOfCharacter(from: .controlCharacters) == nil else {
                problem(at: value, "sessions.aliases.\(pattern): expected a nonempty one-line alias")
                continue
            }
            let repositoryPath = written(pattern.trimmingCharacters(in: .whitespacesAndNewlines), at: key)
            let written = repositoryPath.hasPrefix("~/") ? "~/" + (String(repositoryPath.dropFirst(2)) as NSString).standardizingPath : repositoryPath
            guard config.sessionAliases[written] == nil else {
                problem(at: key, "sessions.aliases: \(pattern) already has an alias")
                continue
            }
            config.sessionAliases[written] = alias
        }
    }

    public mutating func readTopics(_ node: Node) {
        for (name, key, value) in entries(of: node, "topics") {
            switch name {
            case "insert_position":
                problem(at: key, "topics.insert_position is gone: a new Topic goes directly above the Bench line, and a returning Topic goes first below it")
            case "session_order":
                guard value.tag == Yams.Tag(.str), let order = value.string.flatMap(SessionOrder.init(rawValue:)) else {
                    problem(at: value, "topics.session_order: expected oldest_first or newest_first")
                    continue
                }
                config.topics.sessionOrder = order
            case "in_play":
                if value.tag == Yams.Tag(.int), let places = value.int, places >= 1 { config.topics.importedInPlay = places }
                problem(at: key, "topics.in_play is gone: the Bench line splits the cards, and you move it in the Sidebar")
            case "forget_settled_older_than":
                if let days = count(value, "topics.forget_settled_older_than", atLeast: 1) { config.topics.forgetSettledOlderThan = days }
            case "reopen_at_launch":
                guard value.tag == Yams.Tag(.bool), let reopens = value.bool else {
                    problem(at: value, "topics.reopen_at_launch: expected a boolean")
                    continue
                }
                config.topics.reopenAtLaunch = reopens
            default: problem(at: key, "unknown key \"topics.\(name)\"")
            }
        }
    }

    mutating func readHints(_ node: Node) {
        for (name, key, value) in entries(of: node, "hints") {
            if name == "hold_delay" {
                if value.tag == Yams.Tag(.bool), value.bool == false {
                    config.hints.holdDelay = nil
                } else if (value.tag == Yams.Tag(.int) || value.tag == Yams.Tag(.float)),
                          let delay = value.float, delay.isFinite, delay >= 0 {
                    config.hints.holdDelay = delay
                } else {
                    problem(at: value, "hints.hold_delay: expected nonnegative seconds or false")
                }
                continue
            }
            guard ["cards", "windows", "tabs", "terminal"].contains(name) else {
                problem(at: key, "unknown key \"hints.\(name)\"")
                continue
            }
            for (setting, settingKey, settingValue) in entries(of: value, "hints.\(name)") {
                guard setting == "hold" || (setting == "always" && name != "terminal") else {
                    problem(at: settingKey, "unknown key \"hints.\(name).\(setting)\"")
                    continue
                }
                guard settingValue.tag == Yams.Tag(.bool), let enabled = settingValue.bool else {
                    problem(at: settingValue, "hints.\(name).\(setting): expected a boolean")
                    continue
                }
                switch (name, setting) {
                case ("cards", "always"): config.hints.cards.always = enabled
                case ("cards", _): config.hints.cards.hold = enabled
                case ("windows", "always"): config.hints.windows.always = enabled
                case ("windows", _): config.hints.windows.hold = enabled
                case ("tabs", "always"): config.hints.tabs.always = enabled
                case ("tabs", _): config.hints.tabs.hold = enabled
                default: config.hints.terminal.hold = enabled
                }
            }
        }
    }

    public mutating func readNotifications(_ node: Node) {
        for (name, key, value) in entries(of: node, "notifications") {
            guard ["manual_read", "done_enabled", "failed_enabled", "blocked_enabled"].contains(name) else {
                problem(at: key, "unknown key \"notifications.\(name)\"")
                continue
            }
            guard value.tag == Yams.Tag(.bool), let enabled = value.bool else {
                problem(at: value, "notifications.\(name): expected a boolean")
                continue
            }
            switch name {
            case "manual_read": config.notifications.manualRead = enabled
            case "done_enabled": config.notifications.doneEnabled = enabled
            case "failed_enabled": config.notifications.failedEnabled = enabled
            default: config.notifications.blockedEnabled = enabled
            }
        }
    }

    mutating func readWorktrees(_ node: Node) {
        for (name, key, value) in entries(of: node, "worktrees") {
            switch name {
            case "root_path":
                guard let path = string(value)?.trimmingCharacters(in: .whitespacesAndNewlines), path.hasPrefix("/") || path.hasPrefix("~/") else {
                    problem(at: value, "worktrees.root_path: expected an absolute path or one that starts with ~/")
                    continue
                }
                config.worktreesRoot = path
            case "recreate_on_reopen":
                guard value.tag == Yams.Tag(.bool), let recreates = value.bool else {
                    problem(at: value, "worktrees.recreate_on_reopen: expected a boolean")
                    continue
                }
                config.topics.recreateWorktreesOnReopen = recreates
            default: problem(at: key, "unknown key \"worktrees.\(name)\"")
            }
        }
    }

    mutating func readGitView(_ node: Node) {
        for (name, key, value) in entries(of: node, "git_view") {
            switch name {
            case "display":
                guard let display = string(value).flatMap({ GitViewConfig.Display(rawValue: $0.trimmingCharacters(in: .whitespaces).lowercased()) }) else {
                    problem(at: value, "git_view.display: expected popup or fullscreen")
                    continue
                }
                config.gitView.display = display
            case "width", "height":
                guard let share = string(value).flatMap(GitViewConfig.share) else {
                    problem(at: value, "git_view.\(name): expected a percentage from 10% to 100%")
                    continue
                }
                if name == "width" { config.gitView.width = share } else { config.gitView.height = share }
            case "editor":
                guard let editor = string(value), GitViewConfig.isEditor(editor) else {
                    problem(at: value, "git_view.editor: expected a command with {file}, and {line} if it takes one")
                    continue
                }
                config.gitView.editor = editor
            case "editor_in_window":
                guard value.tag == Yams.Tag(.bool), let inWindow = value.bool else {
                    problem(at: value, "git_view.editor_in_window: expected a boolean")
                    continue
                }
                config.gitView.editorInWindow = inWindow
            case "services":
                config.gitView.services = []
                for (host, _, entry) in entries(of: value, "git_view.services") {
                    guard let text = string(entry) else {
                        problem(at: entry, "git_view.services.\(host): expected <provider>:<web domain>")
                        continue
                    }
                    switch GitHosting.service(host: host, value: text) {
                    case .success(let service): config.gitView.services.append(service)
                    case .failure(let failure): problem(at: entry, failure.message)
                    }
                }
            default:
                problem(at: key, "unknown key \"git_view.\(name)\"")
            }
        }
    }

    mutating func readBrowser(_ node: Node) {
        for (name, key, value) in entries(of: node, "browser") {
            guard name == "vim_keys" || name == "history" else {
                problem(at: key, "unknown key \"browser.\(name)\"")
                continue
            }
            guard value.tag == Yams.Tag(.bool), let enabled = value.bool else {
                problem(at: value, "browser.\(name): expected a boolean")
                continue
            }
            if name == "vim_keys" { config.browser.vimKeys = enabled } else { config.browser.history = enabled }
        }
    }

    mutating func readDiagnostics(_ node: Node) {
        for (name, key, value) in entries(of: node, "diagnostics") {
            let settings: [String: WritableKeyPath<Config.Diagnostics, Bool>] = [
                "enabled": \.enabled, "display_links": \.displayLinks, "record_panes": \.recordPanes,
            ]
            guard let setting = settings[name] else {
                problem(at: key, "unknown key \"diagnostics.\(name)\"")
                continue
            }
            guard value.tag == Yams.Tag(.bool), let enabled = value.bool else {
                problem(at: value, "diagnostics.\(name): expected a boolean")
                continue
            }
            config.diagnostics[keyPath: setting] = enabled
        }
    }

    mutating func readChatView(_ node: Node) {
        for (name, key, value) in entries(of: node, "chat_view") {
            guard name == "open_agents" || name == "enabled" else {
                problem(at: key, "unknown key \"chat_view.\(name)\"")
                continue
            }
            guard value.tag == Yams.Tag(.bool), let enabled = value.bool else {
                problem(at: value, "chat_view.\(name): expected a boolean")
                continue
            }
            config.chatView.opensAgents = enabled
        }
    }

    mutating func readAgents(_ node: Node) {
        for (agent, agentKey, body) in entries(of: node, "agents") {
            guard AgentKind.isValidName(agent) else {
                problem(at: agentKey, "agents.\(agent): a name is 1 to 32 letters, digits, _ or -")
                continue
            }
            var made = config.agents[agent] ?? Config.AgentConfig()
            for (name, key, value) in entries(of: body, "agents.\(agent)") {
                switch name {
                case "name":
                    guard value.tag == Yams.Tag(.str), let text = value.string, !text.isEmpty else {
                        problem(at: value, "agents.\(agent).name: expected a name")
                        continue
                    }
                    made.name = text
                default:
                    problem(at: key, "unknown key \"agents.\(agent).\(name)\"")
                }
            }
            config.agents[agent] = made
        }
    }

    mutating func readUpdate(_ node: Node) {
        for (name, key, value) in entries(of: node, "update") {
            switch name {
            case "check":
                guard value.tag == Yams.Tag(.bool), let check = value.bool else {
                    problem(at: value, "update.check: expected a boolean")
                    continue
                }
                config.update.check = check
            case "channel":
                guard value.tag == Yams.Tag(.str), let channel = value.string.flatMap(Config.Update.Channel.init(rawValue:)) else {
                    problem(at: value, "update.channel: expected stable or tip")
                    continue
                }
                config.update.channel = channel
            default:
                problem(at: key, "unknown key \"update.\(name)\"")
            }
        }
    }

    public mutating func readSidebar(_ node: Node) {
        for (name, key, value) in entries(of: node, "sidebar") {
            switch name {
            case "board", "topics", "sessions", "animate_switching", "panes":
                guard value.tag == Yams.Tag(.bool), let enabled = value.bool else {
                    problem(at: value, "sidebar.\(name): expected a boolean")
                    continue
                }
                switch name {
                case "board": config.sidebar.board = enabled
                case "topics":
                    problem(at: key, "sidebar.topics is now sidebar.board: rename the key")
                    config.sidebar.board = enabled
                case "sessions": config.sidebar.sessions = enabled
                case "animate_switching": config.sidebar.animateSwitching = enabled
                default: config.sidebar.panes = enabled
                }
            case "agents":
                config.sidebar.agents = perMode(value, "sidebar.agents", config.sidebar.agents, expected: "a boolean") {
                    guard $0.tag == Yams.Tag(.bool), let enabled = $0.bool else { return Bool??.none }
                    return enabled
                }
            case "formats":
                readSidebarFormats(value)
            case "titles":
                for (part, key, value) in entries(of: value, "sidebar.titles") {
                    guard part == "wrap" else {
                        problem(at: key, "unknown key \"sidebar.titles.\(part)\"")
                        continue
                    }
                    guard value.tag == Yams.Tag(.bool), let wraps = value.bool else {
                        problem(at: value, "sidebar.titles.wrap: expected a boolean")
                        continue
                    }
                    config.sidebar.wrapsTitles = wraps
                }
            case "card_rows":
                if value.scalar?.string == "all" {
                    config.sidebar.cardRows = nil
                } else if value.tag == Yams.Tag(.int), let rows = value.int, rows >= 1 {
                    config.sidebar.cardRows = rows
                } else {
                    problem(at: value, "sidebar.card_rows: expected a whole number of 1 or more, or all")
                }
            case "window_tooltips":
                // YAML also tags the unquoted word off as a boolean; use the scalar's spelling.
                guard let tooltips = value.scalar.flatMap({ Config.Sidebar.WindowTooltips(rawValue: $0.string) }) else {
                    problem(at: value, "sidebar.window_tooltips: expected off, truncated or always")
                    continue
                }
                config.sidebar.windowTooltips = tooltips
            case "session_cards":
                guard value.tag == Yams.Tag(.str), let cards = value.string.flatMap(Config.Sidebar.SessionCards.init(rawValue:)) else {
                    problem(at: value, "sidebar.session_cards: expected one or any")
                    continue
                }
                config.sidebar.sessionCards = cards
            case "peek_double_tap":
                readPeekDoubleTap(value)
            case "peek_hold_delay":
                guard value.tag == Yams.Tag(.int) || value.tag == Yams.Tag(.float), let delay = value.float,
                      delay.isFinite, delay >= 0 else {
                    problem(at: value, "sidebar.peek_hold_delay: expected nonnegative seconds")
                    continue
                }
                config.sidebar.peekHoldDelay = delay
            case "agents_scope":
                config.sidebar.agentsScope = perMode(value, "sidebar.agents_scope", config.sidebar.agentsScope,
                                                     expected: "active, window or all") { node in
                    node.null == nil ? node.scalar.flatMap { Config.Sidebar.AgentsScope(rawValue: $0.string) } : nil
                }
            default:
                problem(at: key, "unknown key \"sidebar.\(name)\"")
            }
        }
    }

    private mutating func readPeekDoubleTap(_ node: Node) {
        if node.tag == Yams.Tag(.bool), let enabled = node.bool {
            config.sidebar.peekDoubleTap = enabled ? Config.Sidebar.PeekDoubleTap() : nil
            return
        }
        var limits = Config.Sidebar.PeekDoubleTap()
        for (name, key, value) in entries(of: node, "sidebar.peek_double_tap") {
            guard name == "tap" || name == "gap" else {
                problem(at: key, "unknown key \"sidebar.peek_double_tap.\(name)\"")
                continue
            }
            guard value.tag == Yams.Tag(.int) || value.tag == Yams.Tag(.float), let milliseconds = value.float,
                  milliseconds.isFinite, milliseconds > 0 else {
                problem(at: value, "sidebar.peek_double_tap.\(name): expected positive milliseconds")
                continue
            }
            if name == "tap" { limits.tap = milliseconds / 1000 } else { limits.gap = milliseconds / 1000 }
        }
        config.sidebar.peekDoubleTap = limits
    }

    private mutating func readSidebarFormats(_ node: Node) {
        for (name, key, value) in entries(of: node, "sidebar.formats") {
            guard let object = SidebarFormats.Object(rawValue: name) else {
                problem(at: key, "unknown key \"sidebar.formats.\(name)\"")
                continue
            }
            for (part, key, value) in entries(of: value, "sidebar.formats.\(name)") {
                let place = "sidebar.formats.\(name).\(part)"
                if object == .window, part == "left" || part == "right" {
                    let current = part == "left" ? config.sidebar.formats.windowParts.left : config.sidebar.formats.windowParts.right
                    let parsed = perMode(value, place, current, expected: "a Format string or null") { node -> SidebarPartFormat?? in
                        if node.null != nil { return .some(nil) }
                        guard node.tag == Yams.Tag(.str), let source = node.string else { return nil }
                        let format = try SidebarPartFormat(source)
                        // Linux has no SF Symbols to check against, so a Config shared from a Mac reads there.
                        #if canImport(AppKit)
                        for name in format.symbolNames {
                            guard NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil else {
                                throw SidebarFormat.Failure(description: "unknown SF Symbol \"\(name)\"")
                            }
                        }
                        #endif
                        return .some(format)
                    }
                    if part == "left" { config.sidebar.formats.windowParts.left = parsed }
                    else { config.sidebar.formats.windowParts.right = parsed }
                    continue
                }
                guard part == "title" || part == "summary" else {
                    problem(at: key, "unknown key \"\(place)\"")
                    continue
                }
                let defaults = SidebarFormats.defaults[object]
                let fallback = part == "title" ? defaults.title : defaults.summary
                let parsed = perMode(value, place, fallback, expected: "a Format string") { node in
                    guard node.tag == Yams.Tag(.str), let source = node.string else { return nil }
                    return try SidebarFormat(source)
                }
                if part == "title" { config.sidebar.formats[object].title = parsed }
                else { config.sidebar.formats[object].summary = parsed }
            }
        }
    }

    public mutating func readGhostty(_ node: Node) {
        for (name, key, value) in entries(of: node, "ghostty") {
            switch name {
            case "config_file":
                guard let path = string(value) else {
                    problem(at: value, "ghostty.config_file: expected a path")
                    continue
                }
                let file = ConfigFileSet.resolve(path, relativeTo: directory(of: value))
                // Kept although missing, so the watcher sees the file appear.
                config.ghosttyConfigFile = file
                if read(file) == nil { problem(at: value, "ghostty.config_file \(file): not found") }
            case "theme":
                if let theme = ghosttyTheme(value) { config.ghosttyTheme = theme }
            default:
                problem(at: key, "unknown key \"ghostty.\(name)\"")
            }
        }
    }

    /// A theme name, or a mapping with a theme name for `light`, `dark` or both, as Ghostty spells the pair. A
    /// side the mapping leaves out keeps its default.
    private mutating func ghosttyTheme(_ node: Node) -> String? {
        func name(_ node: Node, _ place: String, pair: Bool) -> String? {
            let name = string(node)?.trimmingCharacters(in: .whitespaces)
            // A comma or a colon would end a theme name of Ghostty's light:dark pair; a newline would end the line.
            let forbidden = CharacterSet.controlCharacters.union(pair ? CharacterSet(charactersIn: ",:") : [])
            guard let name, !name.isEmpty, name.rangeOfCharacter(from: forbidden) == nil else {
                problem(at: node, "\(place): expected a theme name")
                return nil
            }
            return name
        }
        guard node.mapping != nil else { return name(node, "ghostty.theme", pair: false) }
        var (light, dark) = Config.defaultGhosttyThemes
        var valid = true
        for (key, keyNode, value) in entries(of: node, "ghostty.theme") {
            guard key == "light" || key == "dark" else {
                problem(at: keyNode, "unknown key \"ghostty.theme.\(key)\"")
                valid = false
                continue
            }
            guard let theme = name(value, "ghostty.theme.\(key)", pair: true) else {
                valid = false
                continue
            }
            if key == "light" { light = theme } else { dark = theme }
        }
        return valid ? Config.ghosttyTheme(light: light, dark: dark) : nil
    }

    public mutating func readRemoteEnvironments(_ node: Node) {
        guard let sequence = node.sequence else {
            problem(at: node, "remote_environments: expected a list")
            return
        }
        var names: Set<String> = ["Local"]
        for item in sequence {
            let problemCount = config.problems.count
            let fields = entries(of: item, "a Remote Environment")
            var values: [String: Node] = [:]
            for (name, key, value) in fields {
                guard ["name", "host", "username", "port", "identity_file", "forward_agent"].contains(name) else {
                    problem(at: key, "unknown Remote Environment key \"\(name)\"")
                    continue
                }
                values[name] = value
            }
            func required(_ key: String) -> String? {
                values[key].flatMap(string)?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let name = required("name")
            let host = required("host")
            let username = required("username")
            for (key, value) in [("name", name), ("host", host), ("username", username)] {
                if value?.isEmpty != false {
                    problem(at: values[key] ?? item, "Remote Environment \(key): expected a nonempty string")
                }
            }
            if let name, name.rangeOfCharacter(from: .controlCharacters) != nil {
                problem(at: values["name"] ?? item, "Remote Environment name: control characters are not allowed")
            }
            for (key, value) in [("host", host), ("username", username)] {
                if let value, !value.isEmpty,
                   value.hasPrefix("-") || value.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) != nil {
                    problem(at: values[key] ?? item, "Remote Environment \(key): expected a host or username without whitespace or a leading '-'")
                }
            }
            var port: Int?
            if let value = values["port"], value.null == nil {
                if let number = value.int, (1...65535).contains(number) {
                    port = number
                } else {
                    problem(at: value, "Remote Environment port: expected an integer from 1 to 65535")
                }
            }
            var identityFile: String?
            if let value = values["identity_file"], value.null == nil {
                if let path = string(value), !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   path.rangeOfCharacter(from: .controlCharacters) == nil {
                    identityFile = ConfigFileSet.resolve(path, relativeTo: directory(of: value))
                } else {
                    problem(at: value, "Remote Environment identity_file: expected a local path")
                }
            }
            var forwardAgent = true
            if let value = values["forward_agent"], value.null == nil {
                if let enabled = value.bool {
                    forwardAgent = enabled
                } else {
                    problem(at: value, "Remote Environment forward_agent: expected true or false")
                }
            }
            if let name, names.contains(name) {
                problem(at: values["name"] ?? item, "Remote Environment name \"\(name)\" is already used (Local is reserved)")
            }
            guard config.problems.count == problemCount, let name, let host, let username else { continue }
            names.insert(name)
            config.remoteEnvironments.append(RemoteEnvironment(
                name: name, host: host, username: username, port: port, identityFile: identityFile,
                forwardAgent: forwardAgent
            ))
        }
    }

    public mutating func readUI(_ node: Node) {
        for (name, key, value) in entries(of: node, "ui") {
            switch name {
            case "font_size":
                guard value.tag == Yams.Tag(.int) || value.tag == Yams.Tag(.float),
                      let size = value.float, size.isFinite, InterfaceFontSize.range.contains(size) else {
                    problem(at: value, "ui.font_size: expected a number from 9 to 24 points")
                    continue
                }
                config.interfaceFontSize = InterfaceFontSize(size)
            case "header_height":
                guard let height = value.float, height.isFinite, height >= 24 else {
                    problem(at: value, "ui.header_height: expected a finite number of at least 24 points")
                    continue
                }
                config.headerHeight = height
            case "status_line":
                readUIStatusLine(value)
            case "pulse":
                guard value.tag == Yams.Tag(.bool), let pulse = value.bool else {
                    problem(at: value, "ui.pulse: expected a boolean")
                    continue
                }
                config.pulse = pulse
            case "native_panes":
                guard value.tag == Yams.Tag(.bool), let enabled = value.bool else {
                    problem(at: value, "ui.native_panes: expected a boolean")
                    continue
                }
                config.nativePanes = enabled
            case "pane_controls":
                guard value.tag == Yams.Tag(.bool), let enabled = value.bool else {
                    problem(at: value, "ui.pane_controls: expected a boolean")
                    continue
                }
                config.paneControls = enabled
            case "focus_marker":
                guard value.tag == Yams.Tag(.bool), let enabled = value.bool else {
                    problem(at: value, "ui.focus_marker: expected a boolean")
                    continue
                }
                config.focusMarker = enabled
            case "focus_marker_color":
                if value.tag == Yams.Tag(.str), string(value)?.lowercased() == "accent" {
                    config.focusMarkerColor = nil
                } else if let color = markColor(value, "ui.focus_marker_color") {
                    config.focusMarkerColor = color
                }
            case "inactive_pane_opacity":
                if let opacity = appearanceOpacity(value, "ui.inactive_pane_opacity") { config.inactivePaneOpacity = opacity }
            case "focus_marker_opacity":
                if let opacity = appearanceOpacity(value, "ui.focus_marker_opacity") { config.focusMarkerOpacity = opacity }
            case "sidebar":
                readUISidebar(value)
            case "agent_colors":
                readAgentColors(value)
            case "find_colors":
                readFindColors(value)
            default:
                problem(at: key, "unknown key \"ui.\(name)\"")
            }
        }
    }

    mutating func readUIStatusLine(_ node: Node) {
        for (name, key, value) in entries(of: node, "ui.status_line") {
            switch name {
            case "enabled":
                guard value.tag == Yams.Tag(.bool), let enabled = value.bool else {
                    problem(at: value, "ui.status_line.enabled: expected a boolean")
                    continue
                }
                config.statusLine.enabled = enabled
            case "session":
                for (part, key, value) in entries(of: value, "ui.status_line.session") {
                    guard part == "wrap" else {
                        problem(at: key, "unknown key \"ui.status_line.session.\(part)\"")
                        continue
                    }
                    guard value.tag == Yams.Tag(.bool), let wraps = value.bool else {
                        problem(at: value, "ui.status_line.session.wrap: expected a boolean")
                        continue
                    }
                    config.statusLine.wrapsSession = wraps
                }
            default:
                problem(at: key, "unknown key \"ui.status_line.\(name)\"")
            }
        }
    }

    mutating func readAgentColors(_ node: Node) {
        for (name, key, value) in entries(of: node, "ui.agent_colors") {
            guard let mark = AgentMark(rawValue: name) else {
                problem(at: key, "unknown key \"ui.agent_colors.\(name)\"")
                continue
            }
            guard let color = markColor(value, "ui.agent_colors.\(name)") else { continue }
            config.agentColors[mark] = color
        }
    }

    mutating func readFindColors(_ node: Node) {
        for (name, key, value) in entries(of: node, "ui.find_colors") {
            switch name {
            case "match": if let color = singleColor(value, "ui.find_colors.match") { config.findColors.match = color }
            case "current": if let color = singleColor(value, "ui.find_colors.current") { config.findColors.current = color }
            default: problem(at: key, "unknown key \"ui.find_colors.\(name)\"")
            }
        }
    }

    mutating func readUISidebar(_ node: Node) {
        for (name, key, value) in entries(of: node, "ui.sidebar") {
            switch name {
            case "font_size":
                // Removed, as a removed keybinding name is: the old value never silently stops working.
                problem(at: key, "ui.sidebar.font_size is gone: use ui.font_size")
            case "font_family":
                guard value.tag == Yams.Tag(.str), let name = value.string,
                      !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      name.rangeOfCharacter(from: .controlCharacters) == nil else {
                    problem(at: value, "ui.sidebar.font_family: expected a nonempty font family name")
                    continue
                }
                guard let family = SidebarTypography.canonicalFamily(name, families: fontFamilies) else {
                    problem(at: value, "ui.sidebar.font_family: font family \"\(name.trimmingCharacters(in: .whitespacesAndNewlines))\" is not installed")
                    continue
                }
                config.sidebarFontFamily = family
            default:
                problem(at: key, "unknown key \"ui.sidebar.\(name)\"")
            }
        }
    }

    /// Old `keybindings` names and the actions that replaced them. A Config
    /// that names one gets a problem, so the old name never silently stops working.
    static let removedActions: [String: ConfigAction] = [
        "move_keyboard_to_terminal": .focusTerminal,
        "new_topic_from_pane": .movePane,
        "move_session_to_topic": .moveSession,
        "choose_in_play": .chooseUnbenched,
    ]

    /// The same for `keybindings.command_palette`. Its old move_* names are
    /// valid `keybindings` actions, so each scope keeps its own table.
    static let removedPaletteActions: [String: PaletteAction] = [
        "add_session": .addSessionToTopic,
        "settle": .settleTopic,
        "forget": .forgetTopic,
        "reopen": .reopenTopic,
        "start_fresh": .startTopicFresh,
        "pin": .pinTopic,
        "unpin": .unpinTopic,
        "copy_path": .copyFolder,
        "paste_path": .pasteFolder,
        "reveal": .revealFolder,
        "copy_target": .copyTmuxTarget,
        "move_pane": .choosePane,
        "move_window": .chooseWindow,
        "move_session": .chooseSession,
        "include_tab": .toggleIncludeTab,
        "new_worktree": .toggleNewWorktree,
        "make_guest": .unbench,
        "lock_session": .unbench,
        "unlock_session": .bench,
    ]

    mutating func readKeybindings(_ node: Node) {
        for (name, key, value) in entries(of: node, "keybindings") {
            if name == "command_palette" {
                readPaletteKeybindings(value)
                continue
            }
            if name == "find" {
                readFindKeybindings(value)
                continue
            }
            if name == "open_switcher" {
                problem(at: key, "open_switcher is gone: the Go to… Command Palette replaces the Switcher; bind it in command_palettes")
                continue
            }
            if name == "toggle_lock" {
                problem(at: key, "toggle_lock is gone: use unbench and bench in keybindings.command_palette, or move_topic_up on the opened No Topic Session")
                continue
            }
            if let renamed = Self.removedActions[name] {
                problem(at: key, "\(name) is gone: use \(renamed.rawValue)")
                continue
            }
            guard let action = ConfigAction(rawValue: name) else {
                problem(at: key, "unknown action \"\(name)\"")
                continue
            }
            guard let listed = triggers(in: value, of: name) else { continue }
            namedActions.append(action)
            claims += listed.map { Claim(owner: .action(action), trigger: $0.trigger, node: $0.node) }
        }
    }

    /// Only while a palette is open, so they never conflict with the others.
    mutating func readPaletteKeybindings(_ node: Node) {
        config.paletteKeybinds = scopedKeybindings(node, "keybindings.command_palette", kind: "Command Palette",
                                                   removed: Self.removedPaletteActions)
    }

    /// Only while a find field has Focus, so they never conflict with the others.
    mutating func readFindKeybindings(_ node: Node) {
        config.findKeybinds = scopedKeybindings(node, "keybindings.find", kind: "find", removed: [:])
    }

    /// The keybinds of a scope that acts on its own, with the overlay rules among themselves.
    private mutating func scopedKeybindings<Action: KeybindAction>(_ node: Node, _ place: String, kind: String,
                                                                   removed: [String: Action]) -> KeybindSet<Action> {
        var named: [Action] = []
        var claims: [Claim<Action>] = []
        for (name, key, value) in entries(of: node, place) {
            if let renamed = removed[name] {
                problem(at: key, "\(name) is gone: use \(renamed.rawValue)")
                continue
            }
            guard let action = Action(rawValue: name) else {
                problem(at: key, "unknown \(kind) action \"\(name)\"")
                continue
            }
            guard let listed = triggers(in: value, of: name) else { continue }
            named.append(action)
            claims += listed.map { Claim(owner: action, trigger: $0.trigger, node: $0.node) }
        }
        let kept = resolve(claims, describe: \.rawValue) { $0.canShareTrigger(with: $1) }
        let claimed = Set(kept.values.joined())
        return overlay(named: named, kept: kept) { _, trigger in claimed.contains(trigger) }
    }

    mutating func readCommandPalettes(_ node: Node) {
        guard let sequence = node.sequence else {
            problem(at: node, "command_palettes: expected a list")
            return
        }
        var palettes: [CommandPaletteConfig] = []
        for item in sequence {
            let problemCount = config.problems.count
            var values: [String: Node] = [:]
            for (name, key, value) in entries(of: item, "a Command Palette") {
                guard ["name", "keybinding", "sources", "order", "tiebreak", "show"].contains(name) else {
                    problem(at: key, "unknown Command Palette key \"\(name)\"")
                    continue
                }
                values[name] = value
            }
            let name = values["name"].flatMap(string)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if name?.isEmpty != false || name?.rangeOfCharacter(from: .controlCharacters) != nil {
                problem(at: values["name"] ?? item, "Command Palette name: expected a nonempty string")
            } else if let name, palettes.contains(where: { $0.name == name }) {
                problem(at: values["name"] ?? item, "Command Palette name \"\(name)\" is already used")
            }
            var sources: [PaletteSource] = []
            for value in values["sources"].map({ $0.sequence ?? [$0] }) ?? [] {
                guard let source = string(value).flatMap(PaletteSource.init(rawValue:)) else {
                    problem(at: value, "Command Palette sources: expected topics, sessions, windows, agents or commands")
                    continue
                }
                if !sources.contains(source) { sources.append(source) }
            }
            if sources.isEmpty, config.problems.count == problemCount {
                problem(at: values["sources"] ?? item, "Command Palette sources: expected a list of topics, sessions, windows, agents or commands")
            }
            var order = PaletteOrder.grouped
            if let value = values["order"] {
                if let parsed = string(value).flatMap(PaletteOrder.init(rawValue:)) { order = parsed } else {
                    problem(at: value, "Command Palette order: expected grouped or ranked")
                }
            }
            let rules = readPickRules(values, label: { "Command Palette " + $0 }, kinds: RowKind.all)
            guard config.problems.count == problemCount, let name, let rules else { continue }
            palettes.append(CommandPaletteConfig(name: name, triggers: [], sources: sources, order: order, rules: rules))
            // A bad trigger is skipped; the palette still applies.
            if let value = values["keybinding"], value.null == nil, let listed = triggers(in: value, of: "Command Palette keybinding") {
                claims += listed.map { Claim(owner: .palette(name), trigger: $0.trigger, node: $0.node) }
            }
        }
        self.palettes = palettes
    }

    /// A bad entry is left out with a problem, so its list keeps every kind and the standard tiebreak.
    mutating func readPickLists(_ node: Node) {
        for (name, key, value) in entries(of: node, "pick_lists") {
            guard let list = ActionList(rawValue: name) else {
                problem(at: key, "unknown pick list \"\(name)\": expected " + spelledOut(ActionList.allCases.map(\.rawValue)))
                continue
            }
            let problemCount = config.problems.count
            var values: [String: Node] = [:]
            for (keyName, key, value) in entries(of: value, "pick_lists.\(name)") {
                guard ["show", "tiebreak"].contains(keyName) else {
                    problem(at: key, "unknown key \"pick_lists.\(name).\(keyName)\"")
                    continue
                }
                values[keyName] = value
            }
            let rules = readPickRules(values, label: { "pick_lists.\(name).\($0)" }, kinds: list.kinds)
            guard config.problems.count == problemCount, let rules else { continue }
            config.pickLists[list] = rules
        }
    }

    /// The `show` and `tiebreak` keys of a Command Palette or a `pick_lists` entry, which `values` holds when they are
    /// set. Nil, with a problem, when `show` is empty or names a word outside `kinds`, or a tiebreak word is unknown.
    private mutating func readPickRules(_ values: [String: Node], label: (String) -> String, kinds: Set<RowKind>) -> PickRules? {
        var rules = PickRules.standard
        var valid = true
        let kindWords = spelledOut(RowKind.allCases.filter(kinds.contains).map(\.rawValue))
        if let node = values["show"] {
            var show: Set<RowKind> = []
            for value in node.sequence ?? [node] {
                guard let kind = string(value).flatMap(RowKind.init(rawValue:)), kinds.contains(kind) else {
                    problem(at: value, label("show") + ": expected " + kindWords)
                    valid = false
                    continue
                }
                show.insert(kind)
            }
            if show.isEmpty, valid {
                problem(at: node, label("show") + ": expected a list of " + kindWords)
                valid = false
            }
            rules.show = show
        }
        var tiebreak: [PaletteTiebreak] = []
        for value in values["tiebreak"].map({ $0.sequence ?? [$0] }) ?? [] {
            guard let rule = string(value).flatMap(PaletteTiebreak.init(rawValue:)) else {
                problem(at: value, label("tiebreak") + ": expected open, running, visit, activity or length")
                valid = false
                continue
            }
            if !tiebreak.contains(rule) { tiebreak.append(rule) }
        }
        if !tiebreak.isEmpty { rules.tiebreak = tiebreak }
        return valid ? rules : nil
    }

    /// The overlay rules across `keybindings` and `command_palettes`. An
    /// action the user named has only the triggers listed for it; so does a
    /// palette the Config defines. The default palettes keep their defaults
    /// minus any trigger listed for another; an action not named keeps the
    /// defaults no listed trigger takes from it (`takesDefault(_:from:)`).
    private mutating func resolveKeybindings() {
        let kept = resolve(claims, describe: \.description) { $0.canShareTrigger(with: $1) }
        let claimed = Set(kept.values.joined())
        var actions: [ConfigAction: [KeyTrigger]] = [:]
        for case let (.action(action), triggers) in kept { actions[action] = triggers }
        config.keybinds = overlay(named: namedActions, kept: actions) { action, trigger in
            kept.contains { claimant, triggers in triggers.contains(trigger) && claimant.takesDefault(trigger, from: action) }
        }
        if let palettes {
            config.commandPalettes = palettes.map { palette in
                var palette = palette
                palette.triggers = kept[.palette(palette.name)] ?? []
                return palette
            }
        } else {
            config.commandPalettes = CommandPaletteConfig.defaults.map { palette in
                var palette = palette
                palette.triggers.removeAll(where: claimed.contains)
                return palette
            }
        }
    }

    /// A trigger listed for two owners that cannot share it stays with the
    /// first.
    private mutating func resolve<Owner: Hashable>(_ claims: [Claim<Owner>], describe: (Owner) -> String,
                                                   canShare: (Owner, Owner) -> Bool) -> [Owner: [KeyTrigger]] {
        var owners: [KeyTrigger: [Owner]] = [:]
        var kept: [Owner: [KeyTrigger]] = [:]
        for claim in claims {
            let current = owners[claim.trigger, default: []]
            if current.contains(claim.owner) { continue }
            if let owner = current.first(where: { !canShare(claim.owner, $0) }) {
                problem(at: claim.node, "\(claim.node.string ?? "") is already bound to \(describe(owner))")
                continue
            }
            owners[claim.trigger, default: []].append(claim.owner)
            kept[claim.owner, default: []].append(claim.trigger)
        }
        return kept
    }

    private func overlay<Action: KeybindAction>(named: [Action], kept: [Action: [KeyTrigger]],
                                                takenFrom: (Action, KeyTrigger) -> Bool) -> KeybindSet<Action> {
        var triggers: [Action: [KeyTrigger]] = [:]
        for action in Action.allCases {
            triggers[action] = named.contains(action)
                ? kept[action] ?? []
                : Action.defaultTriggers[action, default: []].filter { !takenFrom(action, $0) }
        }
        return KeybindSet(triggers: triggers)
    }

    /// One trigger or a list of them. A bad item of a list is skipped; a bad
    /// single value skips the setting, so it keeps its defaults.
    private mutating func triggers(in node: Node, of setting: String) -> [(trigger: KeyTrigger, node: Node)]? {
        if let sequence = node.sequence {
            return sequence.compactMap { trigger(in: $0, of: setting) }
        }
        return trigger(in: node, of: setting).map { [$0] }
    }

    private mutating func trigger(in node: Node, of setting: String) -> (trigger: KeyTrigger, node: Node)? {
        guard let spelling = string(node) else {
            problem(at: node, "\(setting): expected a trigger or a list of triggers")
            return nil
        }
        do {
            return (try KeyTrigger(spelling), node)
        } catch {
            problem(at: node, "\(error)")
            return nil
        }
    }

    private mutating func entries(of node: Node, _ place: String) -> [(name: String, key: Node, value: Node)] {
        guard let mapping = node.mapping else {
            problem(at: node, "\(place): expected a mapping")
            return []
        }
        return mapping.map { ($0.key.string ?? "", $0.key, $0.value) }
    }

    /// One value for both Sidebar views, or a mapping with a value for `board`, `sessions` or both. The older key
    /// `topics` still reads as `board`, with a problem that names the new key. A view that the mapping leaves out keeps
    /// `current`.
    private mutating func perMode<Value>(_ node: Node, _ place: String, _ current: Config.Sidebar.PerMode<Value>,
                                         expected: String, parse: (Node) throws -> Value?) -> Config.Sidebar.PerMode<Value> {
        guard node.mapping != nil else {
            do {
                guard let value = try parse(node) else {
                    problem(at: node, "\(place): expected \(expected)")
                    return current
                }
                return Config.Sidebar.PerMode(value)
            } catch {
                problem(at: node, "\(place): \(error)")
                return current
            }
        }
        var result = current
        for (name, key, value) in entries(of: node, place) {
            let modes: [String: SidebarMode] = ["board": .board, "topics": .board, "sessions": .sessions]
            guard let mode = modes[name] else {
                problem(at: key, "unknown key \"\(place).\(name)\"")
                continue
            }
            if name == "topics" { problem(at: key, "\(place).topics is now \(place).board: rename the key") }
            do {
                guard let parsed = try parse(value) else {
                    problem(at: value, "\(place).\(name): expected \(expected)")
                    continue
                }
                result[mode] = parsed
            } catch {
                problem(at: value, "\(place).\(name): \(error)")
            }
        }
        return result
    }

    /// One color, or a mapping with one color for `light` and one for `dark` appearance. Nil after a problem.
    private mutating func markColor(_ node: Node, _ place: String) -> MarkColor? {
        let expected = Self.expectedColor
        func single(_ node: Node) -> MarkColor.Single? { color(node) }
        guard node.mapping != nil else {
            guard let color = single(node) else {
                problem(at: node, "\(place): \(expected), or a mapping with light and dark")
                return nil
            }
            return .single(color)
        }
        let fields = entries(of: node, place)
        var colors: [String: MarkColor.Single] = [:]
        var valid = true
        for (name, key, value) in fields {
            guard ["light", "dark"].contains(name) else {
                problem(at: key, "unknown key \"\(place).\(name)\"")
                valid = false
                continue
            }
            guard let color = single(value) else {
                problem(at: value, "\(place).\(name): \(expected)")
                valid = false
                continue
            }
            colors[name] = color
        }
        let missing = ["light", "dark"].filter { side in !fields.contains { $0.name == side } }
        if !missing.isEmpty {
            problem(at: node, "\(place): missing \(missing.joined(separator: " and "))")
        }
        guard valid, let light = colors["light"], let dark = colors["dark"] else { return nil }
        return .pair(light: light, dark: dark)
    }

    /// One color, the same in light and dark appearance. Nil after a problem.
    private mutating func singleColor(_ node: Node, _ place: String) -> MarkColor.Single? {
        guard let color = color(node) else {
            problem(at: node, "\(place): \(Self.expectedColor)")
            return nil
        }
        return color
    }

    private static let expectedColor = "expected one of \(SystemColorName.allCases.map(\.rawValue).joined(separator: ", ")), or a quoted '#RRGGBB'"

    // An unquoted #RRGGBB is a YAML comment, so it arrives here as null.
    private func color(_ node: Node) -> MarkColor.Single? {
        guard node.tag == Yams.Tag(.str), let text = string(node) else { return nil }
        return MarkColor.Single(text)
    }

    /// One opacity, or a mapping with one for `light` and one for `dark` appearance. Nil after a problem.
    private mutating func appearanceOpacity(_ node: Node, _ place: String) -> AppearanceOpacity? {
        let expected = "expected a number above 0 and at most 1"
        func single(_ node: Node) -> Double? {
            guard node.mapping == nil, let value = node.float, value > 0, value <= 1 else { return nil }
            return value
        }
        guard node.mapping != nil else {
            guard let opacity = single(node) else {
                problem(at: node, "\(place): \(expected), or a mapping with light and dark")
                return nil
            }
            return AppearanceOpacity(light: opacity, dark: opacity)
        }
        let fields = entries(of: node, place)
        var opacities: [String: Double] = [:]
        var valid = true
        for (name, key, value) in fields {
            guard ["light", "dark"].contains(name) else {
                problem(at: key, "unknown key \"\(place).\(name)\"")
                valid = false
                continue
            }
            guard let opacity = single(value) else {
                problem(at: value, "\(place).\(name): \(expected)")
                valid = false
                continue
            }
            opacities[name] = opacity
        }
        let missing = ["light", "dark"].filter { side in !fields.contains { $0.name == side } }
        if !missing.isEmpty {
            problem(at: node, "\(place): missing \(missing.joined(separator: " and "))")
        }
        guard valid, let light = opacities["light"], let dark = opacities["dark"] else { return nil }
        return AppearanceOpacity(light: light, dark: dark)
    }

    /// A scalar other than null (empty, `~` or `null`).
    private func string(_ node: Node) -> String? {
        guard let scalar = node.scalar, node.null == nil else { return nil }
        return scalar.string
    }

    private mutating func problem(at node: Node, _ message: String) {
        config.problems.append(ConfigProblem(path: tree.file(of: node), line: node.mark?.line ?? 1, message: message))
    }
}
