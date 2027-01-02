import Foundation
import MuxifyCore

/// Every verb of the command line, in the order that `muxify --help` lists them.
enum CLIVerbs {
    static let all: [CLIVerb] = browser + session + extensions + environment + board + topic + window + worktree + agent + read + diagnostics + server

    /// The verb that the words name, and the words after it. The longest match wins.
    static func verb(for arguments: ArraySlice<String>) -> (CLIVerb, ArraySlice<String>)? {
        all.filter { arguments.starts(with: $0.words) }.max { $0.words.count < $1.words.count }
            .map { ($0, arguments.dropFirst($0.words.count)) }
    }

    /// The help for every verb.
    static let usage = usage(for: [])

    /// The help for the verbs whose words start with `scope`: one verb, the verbs of one noun, or all of them.
    static func usage(for scope: [String]) -> String {
        let verbs = all.filter { $0.words.starts(with: scope) }
        let synopses = verbs.enumerated().map { index, verb in
            let lead = (index == 0 ? "usage: " : "       ") + "muxify " + verb.path.rawValue
            let indent = String(repeating: " ", count: lead.count + 1)
            return verb.synopsis.isEmpty ? lead : lead + " " + verb.synopsis.replacingOccurrences(of: "\n", with: "\n" + indent)
        }
        let column = 15
        let paragraphs = verbs.map { verb in
            let lines = verb.help.split(separator: "\n", omittingEmptySubsequences: false)
            let indent = String(repeating: " ", count: column)
            let first = verb.path.rawValue.count < column ? verb.path.rawValue.padding(toLength: column, withPad: " ", startingAt: 0) + lines[0]
                                                  : verb.path.rawValue + "\n" + indent + lines[0]
            return ([first] + lines.dropFirst().map { indent + $0 }).joined(separator: "\n")
        }
        var footer: [String] = []
        if verbs.contains(where: { !$0.targets.isEmpty }) { footer.append(targetFooter) }
        if verbs.contains(where: { $0.path == .windowMove }) { footer.append(bindingFooter) }
        var lines: [String] = synopses + [""] + paragraphs
        if !footer.isEmpty { lines += ["", footer.joined(separator: "\n\n")] }
        return lines.joined(separator: "\n")
    }

    /// The words of `arguments` that name verbs: the longest run from the start that begins the words of a verb.
    /// `browser` names the Browser verbs; `browser open` names one; `unknown` names none, so the help shows them all.
    static func scope(of arguments: ArraySlice<String>) -> [String] {
        var scope: [String] = []
        for word in arguments {
            let next = scope + [word]
            guard all.contains(where: { $0.words.starts(with: next) }) else { break }
            scope = next
        }
        return scope
    }

    private static let targetFooter = """
    A Topic command acts on this Pane, or on the target that you name:
                     --topic <id|label>  an open Topic, e.g. --topic "Fix login"
                     --window <id>       a tmux Window, e.g. --window @12
                     --session <name|id> a tmux Session, where a command takes it, e.g. --session gs/fix
                     --pane <id>         a tmux Pane, e.g. --pane %3
    A command that changes something prints the id of each Topic that it changes, else the Window or Session it makes or renames.
                     --json              print the full result as one line of JSON
                     --request <uuid>    apply the change one time only: a second command with the
                                         same id and arguments prints the first answer and changes nothing
    """

    private static let bindingFooter = "Optional tmux binding: bind T run-shell 'muxify window move --new-topic --pane #{pane_id} >/dev/null'"

    /// The options of every Browser command that acts on a Tab.
    private static let agentOptions: [CLIOption] = [.value("--window", aliases: ["-w"]), .value("--tab")]

    private static let topicTarget = "[--topic <id|label> | --window <id> | --pane <id>]"
    private static let cardTarget = "[--topic <id|label> | --session <name|id> | --window <id> | --pane <id>]"
    private static let boardCardTarget = "[--topic <id|label> | --session <name|id> | --board-session <id> | --window <id> | --pane <id>]"

    // MARK: - browser

    private static let browser: [CLIVerb] = [
        CLIVerb(path: .browserOpen, synopsis: "[--window <id>] [--json] <url>...\n[--window <id>] [--json] --tab <id> <url>",
                options: agentOptions + [.flag("--json")], afterDashes: .operands,
                help: """
                Opens each URL in a new Tab of this tmux Window's Browser, or goes to
                the Tab that shows it already. It returns when the page has loaded. While
                Muxify does not run, the Tab waits in the Window until Muxify shows it.
                  --window <id>   open in another Window instead, e.g. --window @12
                  --tab <id>      load the URL in this Tab, in place of its page
                  --json          print each Tab's id, URL and title as one line of JSON
                """) { parsed in
            guard !parsed.operands.isEmpty else { throw CLIError.usage }
            let target = try BrowserAgentInvocation.target(parsed)
            let tab = try BrowserAgentInvocation.tab(parsed)
            if tab != nil, parsed.operands.count > 1 { throw CLIError("--tab takes one URL", exitCode: 2) }
            for url in parsed.operands where url.contains(where: { $0.isWhitespace }) {
                throw CLIError("'\(url)' contains spaces; pass one URL per argument")
            }
            return .browserOpen(window: target, tab: tab, urls: parsed.operands, json: parsed.flag("--json"))
        },
        CLIVerb(path: .browserTabs, synopsis: "[--window <id>] [--json]",
                options: [.value("--window", aliases: ["-w"]), .flag("--json")],
                help: """
                Lists the Tabs of this Window's Browser: id, URL, title, and active
                for the Tab that the Browser shows. While Muxify does not run, it lists
                the Tabs that Muxify shows when it starts, with titles from Browser History when available.
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .browser(try BrowserAgentInvocation(.tabs, parsed: parsed))
        },
        CLIVerb(path: .browserSnapshot, synopsis: "[--window <id>] [--tab <id>]", options: agentOptions,
                help: """
                Prints the page of the active Tab, or of --tab, as an accessibility tree.
                Each element has a Ref, such as e3, for click, fill and press. A Ref
                stays valid until the Tab loads a new document. Without --tab, every
                Browser command acts on the Tab that the Browser shows.
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .browser(try BrowserAgentInvocation(.snapshot, parsed: parsed))
        },
        CLIVerb(path: .browserClick, synopsis: "[--window <id>] [--tab <id>] <ref>", options: agentOptions,
                help: """
                Clicks the element of the Ref, with DOM events. It returns when the page
                that the click opens has loaded. A link to a new window loads in this Tab.
                """) { parsed in
            guard parsed.operands.count == 1 else { throw CLIError.usage }
            return .browser(try BrowserAgentInvocation(.click(ref: try BrowserAgentInvocation.ref(parsed.operands[0])), parsed: parsed))
        },
        CLIVerb(path: .browserFill, synopsis: "[--window <id>] [--tab <id>] <ref> <text>", options: agentOptions,
                afterDashes: .operands,
                help: """
                Replaces the value of the field of the Ref with <text>, and sends input
                and change, as typing does. For a select, <text> is an option's value
                or label.
                """) { parsed in
            guard parsed.operands.count >= 2 else { throw CLIError.usage }
            let ref = try BrowserAgentInvocation.ref(parsed.operands[0])
            return .browser(try BrowserAgentInvocation(.fill(ref: ref, text: parsed.operands.dropFirst().joined(separator: " ")), parsed: parsed))
        },
        CLIVerb(path: .browserPress, synopsis: "[--window <id>] [--tab <id>] <key> [<ref>]", options: agentOptions,
                help: """
                Presses a key, such as Enter, Escape, ArrowDown or a, on the element of
                the Ref, or on the element that has the page's focus. It returns when
                the page that the key opens has loaded.
                """) { parsed in
            guard (1...2).contains(parsed.operands.count), !parsed.operands[0].isEmpty else { throw CLIError.usage }
            let ref = try parsed.operands.dropFirst().first.map(BrowserAgentInvocation.ref)
            return .browser(try BrowserAgentInvocation(.press(key: parsed.operands[0], ref: ref), parsed: parsed))
        },
        CLIVerb(path: .browserWait, synopsis: "[--window <id>] [--tab <id>] (--load | --text <text> | --selector <css>)\n[--timeout <seconds>]",
                options: agentOptions + [.flag("--load"), .value("--text"), .value("--selector"), .value("--timeout")],
                help: """
                Waits until the page has loaded, shows the text, or shows an element that
                matches the CSS selector. Fails after 10 seconds, or after --timeout.
                The page has loaded when it is complete and has not gone to another page
                for 400 ms.
                """) { parsed in
            guard parsed.operands.isEmpty, parsed.count(of: ["--load", "--text", "--selector"]) == 1 else { throw CLIError.usage }
            let condition: BrowserAgentWait = try parsed.value("--text").map { .text($0) }
                ?? parsed.value("--selector").map { .selector($0) } ?? .load
            let timeout = try parsed.value("--timeout").map { value in
                guard let seconds = TimeInterval(value), seconds > 0, seconds <= 600 else {
                    throw CLIError("--timeout takes seconds from 0 to 600, such as --timeout 30", exitCode: 2)
                }
                return seconds
            } ?? 10
            return .browser(try BrowserAgentInvocation(.wait(condition, timeout: timeout), parsed: parsed))
        },
        CLIVerb(path: .browserEval, synopsis: "[--window <id>] [--tab <id>] <js>", options: agentOptions, afterDashes: .operands,
                help: """
                Runs JavaScript in the page of the active Tab, or of --tab, and prints
                the result as JSON. Give an expression, or statements with return.
                await works.
                """) { parsed in
            guard !parsed.operands.isEmpty else { throw CLIError.usage }
            return .browser(try BrowserAgentInvocation(.eval(script: parsed.operands.joined(separator: " ")), parsed: parsed))
        },
        CLIVerb(path: .browserScreenshot, synopsis: "[--window <id>] [--tab <id>] [--out <file.png>]",
                options: agentOptions + [.value("--out")],
                help: """
                Writes a PNG of the active Tab's page, or of --tab, and prints its path.
                  --out <file.png>  write it there, not in the temporary directory
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            let name = "muxify-screenshot-\(Int(parsed.now.timeIntervalSince1970 * 1000)).png"
            let path = try parsed.value("--out").map { URL(fileURLWithPath: $0).absoluteURL.path }
                ?? URL(fileURLWithPath: parsed.environment["TMPDIR"] ?? "/tmp").appendingPathComponent(name).path
            return .browser(try BrowserAgentInvocation(.screenshot, parsed: parsed, screenshotPath: path))
        },
        CLIVerb(path: .browserClose, synopsis: "[--window <id>] [--tab <id>]", options: agentOptions,
                help: """
                Closes the active Tab, or --tab. Reopen Closed Tab brings it back.
                Closing the last Tab closes the Browser.
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .browser(try BrowserAgentInvocation(.close, parsed: parsed))
        },
        CLIVerb(path: .browserAvailable, synopsis: "", options: [],
                help: """
                Prints local or remote when Muxify shows this Pane's tmux server, else no.
                Exits 0 for local or remote, 1 for no, and 2 when it cannot read tmux.
                remote: Muxify on a Mac shows this Host. Browser commands work, but the Mac's
                Browser cannot load this Host's localhost. Such a Tab shows a note: give it
                another address with muxify browser open --tab <id> <url>.
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError("browser available takes no arguments", exitCode: 2) }
            return .browserAvailable(pane: parsed.environment["TMUX_PANE"])
        },
    ]

    // MARK: - session

    private static let session: [CLIVerb] = [
        CLIVerb(path: .sessionOpen, synopsis: "<session name>", options: [], afterDashes: .operands,
                help: """
                Shows the tmux Session in Muxify. The name may contain spaces,
                quoted or not: muxify session open my session
                """) { parsed in
            guard !parsed.operands.isEmpty else { throw CLIError.usage }
            return .sessionOpen(name: parsed.operands.joined(separator: " "))
        },
        CLIVerb(path: .sessionRemoveFromTopic, synopsis: "[--kill [--remove-worktree]] [--session <name|id> | --pane <id>] [--json]",
                options: [.flag("--kill"), .flag("--remove-worktree"), .flag("--json")], targets: [.session, .pane],
                help: """
                Takes this Pane's Session, or the Session that --session names, out of its
                Topic. The Topic forgets it, so Reopen does not make it again. The Session
                stays in No Topic.
                  --kill             also stop the Session, as Remove and Kill does
                  --remove-worktree  with --kill, also remove the Worktree that the Topic made
                                     for the Session. It fails when the Worktree has
                                     uncommitted changes or another live Session uses it.
                """) { parsed in
            let kill = parsed.flag("--kill"), removeWorktree = parsed.flag("--remove-worktree")
            guard parsed.operands.isEmpty, kill || !removeWorktree else { throw CLIError.usage }
            return .request(try RequestInvocation(.removeSessionFromTopic(kill: kill, removeWorktree: removeWorktree), parsed: parsed))
        },
        CLIVerb(path: .sessionNew, synopsis: "<dir> [--name <name>] [--json] [-- <command> [<argument>...]]",
                options: [.value("--name"), .flag("--json")], afterDashes: .command,
                help: """
                Makes a No Topic Session in <dir>. Its name is the Session Path's name, or
                <name>; a name that a Session has gets +2, +3.
                Prints the id of its Window.
                  --name <name>   name the Session
                  -- <command>    type this command into the Session's shell, so the Session
                                  starts with it in one Window, e.g. -- claude "Read /tmp/task.md".
                                  The shell stays when the command ends.
                """) { parsed in
            let name = try parsed.value("--name")
            guard parsed.operands.count == 1, name?.isEmpty != true, parsed.command?.isEmpty != true else { throw CLIError.usage }
            return .request(try RequestInvocation(.newSession(directory: parsed.operands[0], name: name, command: parsed.command), parsed: parsed))
        },
        CLIVerb(path: .sessionRename, synopsis: "\"name\" [--session <name|id> | --window <id> | --pane <id>] [--json]",
                options: [.flag("--json")], targets: [.session, .window, .pane],
                help: """
                Renames this Pane's Session, as Rename does. A Session in a Topic keeps the
                Topic's slug after the name. Prints the full name.
                """) { parsed in
            guard parsed.operands.count == 1, !parsed.operands[0].allSatisfy(\.isWhitespace) else { throw CLIError.usage }
            return .request(try RequestInvocation(.renameSession(name: parsed.operands[0]), parsed: parsed))
        },
        CLIVerb(path: .sessionKill, synopsis: "[--session <name|id> | --window <id> | --pane <id>] [--json]",
                options: [.flag("--json")], targets: [.session, .window, .pane],
                help: """
                Kills this Pane's Session and every process in it, as Kill Session does.
                Its Topic remembers what is left; with no Session left, the Topic is Empty.
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .request(try RequestInvocation(.kill(session: true), parsed: parsed))
        },
        CLIVerb(path: .sessionMove,
                synopsis: "(up | down | --topic <id|label> | --new-topic [\"title\"]) [--session <name|id> | --board-session <id> | --pane <id>] [--json]",
                options: [.value("--topic"), .flag("--new-topic"), .flag("--json")], targets: [.session, .boardSession, .pane],
                help: """
                Moves this Pane's Session, or the Session that --session or --pane names.
                  up | down              one place up or down among the Sessions of its Topic, as
                                         Move Up and Move Down do on its row
                  --topic <id|label>     the whole Session into the open Topic that has this id
                                         or exact label, as Move Session does
                  --new-topic ["title"]  the whole Session into a new Topic, Untitled without a
                                         title. A new Topic goes directly above the Bench line;
                                         from a Board Session, it takes the card's place.
                For a Board Session, which is in no Topic, `up` and `down` move its card as Move
                Topic Up and Down do: see `topic move`. At the end they fail. `up` on a Session
                that is in no Topic and has no card makes it a Board Session, directly above the
                Bench line, as Unbench does. `down` on it fails: unbench it first.
                --board-session names a Board Session by the id that environment show gives
                it, also a Dormant one, whose Session tmux no longer has: `up` and `down`
                move its card.
                """) { parsed in
            let topic = try parsed.value("--topic"), newTopic = parsed.flag("--new-topic")
            switch (topic, newTopic) {
            case (nil, false):
                return .request(try RequestInvocation(.moveSession(try upOrDown(parsed) ? .up : .down), parsed: parsed))
            case (let topic?, false) where parsed.operands.isEmpty:
                return .request(try RequestInvocation(.moveWholeSession(to: .topic(try RequestInvocation.TargetOption.topicName(topic))),
                                                      parsed: parsed))
            case (nil, true):
                guard parsed.operands.count <= 1 else { throw CLIError.usage }
                return .request(try RequestInvocation(.moveWholeSession(to: .newTopic(title: parsed.operands.first ?? "")), parsed: parsed))
            default:
                throw CLIError("session move takes one destination: up, down, --topic <id|label> or --new-topic [\"title\"]", exitCode: 2)
            }
        },
        CLIVerb(path: .sessionList, synopsis: "[--json]", options: [.flag("--json")],
                help: """
                Prints every running Session and each unused exact-named launch path,
                with running or launchable, its directory, and Topic label when present.
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .sessionList(SessionListInvocation(output: parsed.output, paths: parsed.paths))
        },
    ]

    // MARK: - worktree

    private static let worktree: [CLIVerb] = [
        CLIVerb(path: .worktreeInit, synopsis: "", options: [],
                help: """
                Writes a .worktree.json to the top folder of the checkout you are in,
                with every key that worktree create reads and a commented example of
                each. It refuses when the file is already there.
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .worktreeInit(directory: FileManager.default.currentDirectoryPath)
        },
        CLIVerb(path: .worktreeCreate, synopsis: "<name> [--base <ref> | --branch <name>] [--no-open] [--json]",
                options: [.value("--base"), .value("--branch"), .flag("--no-open"), .flag("--json")],
                help: """
                Makes a Muxify Worktree <name> of the repository you are in, at
                <worktrees.root_path>/<repository>/<name>, with a No Topic Session
                <repository>/<name> in it, and shows that Session. The project's
                .worktree.json copies and links files into it, and its postCreate
                hooks run in the Session's first Window. The branch <name> is checked
                out when it exists, else made at HEAD.
                  --base <ref>     make the branch <name> at <ref>
                  --branch <name>  check out this local branch instead
                  --no-open        keep this terminal where it is
                """) { parsed in
            let base = try parsed.value("--base"), branch = try parsed.value("--branch")
            guard parsed.operands.count == 1, base == nil || branch == nil else { throw CLIError.usage }
            let start: WorktreeStart = branch.map(WorktreeStart.branch) ?? base.map(WorktreeStart.ref) ?? .head
            return .request(try RequestInvocation(.createWorktree(name: parsed.operands[0], from: FileManager.default.currentDirectoryPath,
                                                                  start: start, open: !parsed.flag("--no-open")), parsed: parsed))
        },
        CLIVerb(path: .worktreeRemove, synopsis: "<name|path|id> [--kill] [--force] [--json]",
                options: [.flag("--kill"), .flag("--force"), .flag("--json")],
                help: """
                Removes a Muxify Worktree after its preDelete hooks. The branch stays.
                A Topic keeps its Sessions in the Worktree, so Reopen makes the Worktree
                again on that branch. It fails when a live Session uses the Worktree,
                when it has changes, or when a hook fails.
                  --kill   stop the Sessions that use it; this terminal moves first
                  --force  remove it with changes, or after a failed hook
                """) { parsed in
            guard parsed.operands.count == 1, !parsed.operands[0].isEmpty else { throw CLIError.usage }
            return .request(try RequestInvocation(.removeWorktree(parsed.operands[0], kill: parsed.flag("--kill"), force: parsed.flag("--force")),
                                                  parsed: parsed))
        },
        CLIVerb(path: .worktreeList, synopsis: "[--all] [--json]", options: [.flag("--all"), .flag("--json")],
                help: """
                Lists the Muxify Worktrees of the repository you are in: name, branch,
                clean, dirty or missing, path, the Sessions that use it and its Topic.
                  --all    list those of every repository
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .request(try RequestInvocation(.listWorktrees(from: parsed.flag("--all") ? nil : FileManager.default.currentDirectoryPath),
                                                  parsed: parsed))
        },
    ]

    // MARK: - extensions

    private static let extensions: [CLIVerb] = [
        CLIVerb(path: .extensionsInstall, synopsis: "", options: [],
                help: "Installs or updates Extensions for Agents configured under HOME.") { parsed in
            guard parsed.operands.isEmpty else { throw CLIError("extensions install takes no arguments") }
            return .extensionsInstall
        },
        CLIVerb(path: .extensionsCheck, synopsis: "", options: [],
                help: """
                Checks whether the Extensions installed for Agents under HOME match the ones
                bundled in the app, and changes nothing. Prints one line per Agent. Exits 0
                when none is outdated, 3 when one is, 1 when a check failed.
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError("extensions check takes no arguments") }
            return .extensionsCheck
        },
    ]

    // MARK: - environment

    private static let environment: [CLIVerb] = [
        CLIVerb(path: .environmentShow, synopsis: "[--json]", options: [.flag("--json")],
                help: """
                Shows the Sessions and the Board of the Environment, in the order that
                Muxify shows them: the Sessions in tmux order, then the Pinned cards, the
                cards above the Bench line, the Bench line, and the Bench cards below it, each with its
                Sessions, and each No Topic Session. JSON includes each Session's Windows in tmux index order,
                with marks. JSON also has `sidebar`,
                {"topics":bool,"sessions":bool}: which of the two views the Config shows, the
                Board and the Sessions (sidebar.board, sidebar.sessions; both true when unset).
                JSON keeps `unpinned` in the form `in_play`, with the cards above the line as
                `places`, no `guests` and the cards below as `bench`, for the readers that know
                only it, and has the Bench line form in `bench_line_board`:
                {"kind":"bench_line","above":[...],"below":[...]}.
                For a Topic's
                Panes, use topic show. It changes nothing.
                  --json          print the full result as one line of JSON
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .request(try RequestInvocation(.environmentShow, parsed: parsed))
        },
    ]

    // MARK: - board

    private static let benchLineAfterOptions = ["--after", "--after-session", "--after-board-session"]

    private static let board: [CLIVerb] = [
        CLIVerb(path: .boardBenchLine, synopsis: "(up | down | --after <id|label> | --after-session <name|id> | --after-board-session <id>) [--json]",
                options: benchLineAfterOptions.map { .value($0) } + [.flag("--json")],
                help: """
                Moves the Bench line, as Raise the Bench line, Lower the Bench line and a drag of
                the line do. up moves it up past one card, so one card fewer shows. down moves
                it down past one card, so one more card shows. No card changes its order. The
                line goes up to the first card that is not Pinned, and down to the end of the
                list. A Board Session that goes below the line leaves the Board, because the
                Bench holds only Topics.
                  --after <id|label>             directly after this open Topic
                  --after-session <name|id>      directly after this Board Session, by its live Session
                  --after-board-session <id>     directly after this Board Session, also a Dormant one
                """) { parsed in
            let named = parsed.values(of: benchLineAfterOptions)
            guard parsed.count(of: benchLineAfterOptions) == named.count else { throw CLIError.usage }
            if let (option, value) = named.first {
                guard named.count == 1, !value.isEmpty, parsed.operands.isEmpty else { throw CLIError.usage }
                let card: RequestInvocation.CardName = option == "--after-session" ? .session(value)
                    : option == "--after-board-session" ? .boardSession(value) : .topic(value)
                return .request(try RequestInvocation(.moveBenchLine(.after(card)), parsed: parsed))
            }
            return .request(try RequestInvocation(.moveBenchLine(try upOrDown(parsed) ? .up : .down), parsed: parsed))
        },
    ]

    // MARK: - diagnostics

    private static let diagnostics: [CLIVerb] = [
        CLIVerb(path: .diagnosticsSummary, synopsis: "[--date YYYY-MM-DD] [--folder PATH]",
                options: [.value("--date"), .value("--folder")],
                help: """
                Prints a digest of one day of the Diagnostics log: its records, minutes
                and gaps, the CPU of each process group and the main thread's load over
                idle minutes and minutes with input, memory, the 10 worst Bursts and the
                freezes with their sample digests, and the errors by kind. It ends with
                a trend line for each day file in the folder. It reads the folder
                itself, needs no running app and changes nothing.
                  --date YYYY-MM-DD  the local day (default today)
                  --folder PATH      the Diagnostics log folder (default
                                     ~/Library/Logs/Muxify)
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            let date = try parsed.value("--date").map { word in
                guard let day = DiagnosticsSummaryInvocation.day(word) else { throw CLIError.usage }
                return day
            } ?? DiagnosticsSummaryInvocation.dayFormatter().string(from: parsed.now)
            let folder = try parsed.value("--folder").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
                ?? DiagnosticsSummaryInvocation.defaultFolder(home: parsed.paths.home)
            return .diagnosticsSummary(DiagnosticsSummaryInvocation(date: date, folder: folder))
        },
    ]

    // MARK: - server

    private static let server: [CLIVerb] = [
        CLIVerb(path: .server, synopsis: "", options: [],
                help: """
                Runs the Host Server on stdin and stdout, which a Muxify window starts
                over SSH: one line of JSON per message, after a MUXIFY-PROTOCOL line.
                It logs to stderr. It exits when stdin ends, when asked to shut down, or after
                45 s with no message (MUXIFY_SERVER_SILENCE sets other seconds).
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            let silence = try parsed.environment["MUXIFY_SERVER_SILENCE"].map { word in
                guard let seconds = TimeInterval(word), seconds > 0 else { throw CLIError("MUXIFY_SERVER_SILENCE takes seconds, e.g. 45", exitCode: 2) }
                return seconds
            } ?? HostProtocol.serverSilence
            return .server(silence: silence, paths: parsed.paths)
        },
        CLIVerb(path: .askpass, synopsis: "<prompt>", options: [], afterDashes: .operands,
                help: """
                The askpass helper of the Git View's fetch, push and pull, which git runs as
                GIT_ASKPASS and ssh as SSH_ASKPASS: asks the prompt in the Git View that
                started the command and prints the answer. Exits 1 at once when the question
                is cancelled or Muxify cannot be reached, so git stops.
                """) { parsed in
            guard !parsed.operands.isEmpty else { throw CLIError.usage }
            let names = [GitAskpass.socketVariable, GitAskpass.operationVariable]
            return .askpass(prompt: parsed.operands.joined(separator: " "), environment: parsed.environment.filter { names.contains($0.key) })
        },
    ]

    // MARK: - topic

    private static func topicVerb(_ path: CLIVerbPath, synopsis: String, options: [CLIOption] = [],
                                  afterDashes: CLIVerb.AfterDashes = .refused, removed: [RemovedForm] = [], help: String,
                                  build: @escaping (ParsedArguments) throws -> RequestInvocation.Command) -> CLIVerb {
        CLIVerb(path: path, synopsis: synopsis, options: options + [.flag("--json")],
                targets: [.topic, .window, .pane], afterDashes: afterDashes, removed: removed,
                help: help) { parsed in
            .request(try RequestInvocation(try build(parsed), parsed: parsed))
        }
    }

    /// A value option that must not look like an option, as a folder or a ref.
    private static func plainValue(_ name: String, in parsed: ParsedArguments) throws -> String? {
        guard let value = try parsed.value(name) else { return nil }
        guard !value.isEmpty, !value.hasPrefix("-") else { throw CLIError.usage }
        return value
    }

    /// The forms of `topic new` before ADR 0039, when it also started a Session or moved the caller's Pane.
    private static let removedTopicNew: [RemovedForm] = [
        RemovedForm(options: [.value("--directory")], matches: { $0.flag("--directory") }) { parsed in
            """
            topic new makes an Empty Topic and no longer takes --directory. Use two commands:
              id=$(muxify \(CLIVerbPath.topicNew.rawValue) "\(parsed.operands.first ?? "title")" --json | jq -r .changed.topic_id)
              muxify \(CLIVerbPath.topicAddSession.rawValue) \(parsed.values("--directory").first ?? "<dir>") --topic "$id"
            """
        },
        RemovedForm(matches: { [.window, .pane].contains($0.targets.chosen?.option) }) { parsed in
            // A titled old form started a Session in the Pane's folder; an untitled one moved the Pane.
            let move = "To move a Pane or Window into a new Topic, use: muxify \(CLIVerbPath.windowMove.rawValue) --new-topic [\"title\"] [--window <id> | --pane <id>]"
            guard let title = parsed.operands.first else { return "topic new makes an Empty Topic and takes no Pane or Window. " + move }
            return """
            topic new makes an Empty Topic and takes no Pane or Window. To start a Session in the folder of a Pane, use two commands:
              id=$(muxify \(CLIVerbPath.topicNew.rawValue) "\(title)" --json | jq -r .changed.topic_id)
              muxify \(CLIVerbPath.topicAddSession.rawValue) <dir> --topic "$id"
            \(move)
            """
        },
        RemovedForm(matches: { $0.operands.isEmpty }) { _ in
            "topic new needs a title. To move this Pane into a new Topic, use: muxify \(CLIVerbPath.windowMove.rawValue) --new-topic [\"title\"]"
        },
    ]

    /// The options of `topic move` that name another card. A command line gives one of them, or up or down.
    private static let cardMoveOptions = ["--before", "--after", "--before-session", "--after-session"]

    private static func upOrDown(_ parsed: ParsedArguments) throws -> Bool {
        guard parsed.operands.count == 1, ["up", "down"].contains(parsed.operands[0]) else { throw CLIError.usage }
        return parsed.operands[0] == "up"
    }

    /// `--session <name|id>` of exec, status and diff.
    private static func sessionFilter(_ parsed: ParsedArguments) throws -> String? {
        let session = try parsed.value("--session")
        if session?.isEmpty == true { throw CLIError.usage }
        return session
    }

    private static let topic: [CLIVerb] = [
        CLIVerb(path: .topicOpen, synopsis: topicTarget, options: [], targets: [.topic, .window, .pane],
                help: """
                Shows this Pane's Topic in Muxify, or the Topic that --topic names, as Jump To
                does. A Dormant Topic that remembers Sessions is Reopened.
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .request(try RequestInvocation(.open, parsed: parsed))
        },
        topicVerb(.topicNew, synopsis: "\"title\" [--json]", removed: removedTopicNew,
                  help: """
                  Makes an Empty Topic with this title, as New Topic does. Its card goes
                  directly above the Bench line. Move it with topic move, or to the Bench with
                  topic bench. It starts no Session, so it also works outside
                  tmux. Add a Session with topic add-session.
                  """) { parsed in
            guard parsed.operands.count == 1, !parsed.operands[0].allSatisfy(\.isWhitespace) else { throw CLIError.usage }
            return .new(title: parsed.operands[0])
        },
        CLIVerb(path: .topicSessionPaths, synopsis: "\(topicTarget) [--json]", options: [.flag("--json")],
                targets: [.topic, .window, .pane],
                help: "Prints the Add a Session rows and other running Sessions for this Topic.") { parsed in
            .topicSessionPaths(try TopicSessionPathsInvocation(parsed: parsed))
        },
        CLIVerb(path: .sessionPaths, synopsis: "[--query <text>] [--json]", options: [.value("--query"), .flag("--json")],
                help: """
                Prints this machine's Session Paths and Worktrees, in the order of Go to…:
                the last visited first, or the best match of <text> first. It needs no
                Topic, Window or Pane. It answers from the last discovery and then finds
                the folders again, so the next answer is up to date.
                  --query <text>   only the rows that match <text>
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .sessionPaths(SessionPathsInvocation(.list(query: try parsed.value("--query") ?? ""), parsed: parsed))
        },
        CLIVerb(path: .sessionPathsVisit, synopsis: "<dir> [--json]", options: [.flag("--json")],
                help: """
                Records that a Session opened in <dir> now, as a look at the Session in
                Muxify does, so its Session Path or Worktree ranks first in Go to… and in
                session-paths. Prints the visited folder.
                """) { parsed in
            guard parsed.operands.count == 1 else { throw CLIError.usage }
            return .request(try RequestInvocation(.visitSessionPath(directory: parsed.operands[0], at: parsed.now), parsed: parsed))
        },
        CLIVerb(path: .goTo, synopsis: "[--query <text>] [--current-session <name>] [--json]",
                options: [.value("--query"), .value("--current-session"), .flag("--json")],
                help: """
                Prints this machine's Go to… list as the Mac app gives it: the Topics, the
                Sessions and the Session Paths of the Go to… palette, with its show,
                tiebreak and order. It needs no Topic, Window or Pane.
                  --query <text>             only the rows that match <text>
                  --current-session <name>   the Session that the caller shows: its row and
                                             its Topic's row go last when there is no <text>
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .goTo(GoToInvocation(GoToRequest(query: try parsed.value("--query") ?? "",
                                                    currentSession: try parsed.value("--current-session")), parsed: parsed))
        },
        CLIVerb(path: .goToVisit, synopsis: "<session> [--json]", options: [.flag("--json")],
                help: """
                Records that the caller shows the Session named <session> now, as a look
                at the Session in Muxify does, so go-to and Go to… rank it, its Topic and
                its Session Path by this visit. Prints the Session's name.
                """) { parsed in
            guard parsed.operands.count == 1 else { throw CLIError.usage }
            return .request(try RequestInvocation(.visitSession(name: parsed.operands[0], at: parsed.now), parsed: parsed))
        },
        CLIVerb(path: .sessionPathsNew, synopsis: "<dir> [--json]", options: [.flag("--json")],
                help: """
                Makes the folder <dir>, which must be a new folder in one of the
                sessions.paths roots, such as a folder in ~/Dev/* when sessions.paths has
                ~/Dev/*/*. It starts no Session: use topic add-session <dir> or session
                new <dir> for that. An empty folder that is there already counts as made.
                Prints the new Session Path as session-paths does. See session-paths
                parents for the folders that a new folder can go in.
                """) { parsed in
            guard parsed.operands.count == 1 else { throw CLIError.usage }
            return .sessionPaths(SessionPathsInvocation(.new(directory: parsed.operands[0]), parsed: parsed))
        },
        CLIVerb(path: .sessionPathsParents, synopsis: "[--json]", options: [.flag("--json")],
                help: """
                Prints the folders where session-paths new can make a folder: each folder
                where a new child is a Session Path by the rules of the sessions.paths
                roots. A parent under a root whose last path part is a glob, such as proj-*,
                also gives the pattern that the new folder's name must match. It finds the
                folders anew, not from the last discovery.
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .sessionPaths(SessionPathsInvocation(.parents, parsed: parsed))
        },
        CLIVerb(path: .sessionPathsRefresh, synopsis: "", options: [],
                help: """
                Finds the Session Paths again and saves them for session-paths, which
                runs it after each answer.
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .sessionPaths(SessionPathsInvocation(.refresh, parsed: parsed))
        },
        topicVerb(.topicAddSession,
                  synopsis: "<dir> [--name <name>] [--worktree [--base <ref> | --branch <name>]]\n\(topicTarget) [--json] [-- <command> [<argument>...]]",
                  options: [.value("--name"), .flag("--worktree"), .value("--base"), .value("--branch")], afterDashes: .command,
                  help: """
                  Creates another Session at <dir> in this Pane's Topic, even if that folder is already used.
                    --name <name>    name the Session <name> in the Topic. When the Topic has a Session
                                     with that name, the command finds it and creates nothing.
                    --worktree       start a new Worktree from it, on a new branch named from the Topic
                    --base <ref>     start the new branch at <ref>, not at HEAD
                    --branch <name>  check out the local branch <name> in the new Worktree. No other
                                     Worktree can have it checked out. Settle removes the Worktree
                                     and keeps the branch.
                    -- <command>     type this command into the new Session's shell, after the
                                     Worktree's postCreate, so the Session starts with it in one
                                     Window, e.g. -- claude "Read /tmp/task.md". The shell stays when
                                     the command ends. A Session that --name finds runs nothing.
                  """) { parsed in
            let base = try plainValue("--base", in: parsed), branch = try plainValue("--branch", in: parsed)
            let name = try plainValue("--name", in: parsed)
            guard parsed.operands.count == 1, base == nil || branch == nil, parsed.command?.isEmpty != true else { throw CLIError.usage }
            guard parsed.flag("--worktree") else {
                guard base == nil, branch == nil else { throw CLIError.usage }
                return .addSession(directory: parsed.operands[0], newWorktree: nil, name: name, command: parsed.command)
            }
            let start: WorktreeStart = branch.map(WorktreeStart.branch) ?? base.map(WorktreeStart.ref) ?? .head
            return .addSession(directory: parsed.operands[0], newWorktree: start, name: name, command: parsed.command)
        },
        topicVerb(.topicForget, synopsis: "[--kill-sessions] [--remove-worktrees] \(topicTarget) [--json]",
                  options: [.flag("--kill-sessions"), .flag("--remove-worktrees")],
                  help: "Removes this Topic for good. Sessions stay running, without the Topic.") { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .forget(removeWorktrees: parsed.flag("--remove-worktrees"), killSessions: parsed.flag("--kill-sessions"))
        },
        CLIVerb(path: .topicForgetSettled, synopsis: "[--older-than <days>] [--json]", options: [.value("--older-than"), .flag("--json")],
                help: """
                Forgets every Settled Topic that was Settled more than <days> days ago, as
                Forget Settled Older Than… does. A Topic that you Forget can never be Reopened.
                Its Worktrees stay. It prints each Topic that it forgot.
                  --older-than <days>   a whole number, 1 or more. Without it, the number
                                        that topics.forget_settled_older_than gives,
                                        else 14.
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            let days = try parsed.value("--older-than").map { value -> Int in
                guard let days = Int(value), days >= 1 else { throw CLIError("--older-than takes a whole number of days, 1 or more", exitCode: 2) }
                return days
            }
            return .request(try RequestInvocation(.forgetSettled(olderThan: days), parsed: parsed))
        },
        topicVerb(.topicSettle, synopsis: "[--kill-sessions] [--remove-worktrees] \(topicTarget) [--json]",
                  options: [.flag("--kill-sessions"), .flag("--remove-worktrees")],
                  help: """
                  Settles this Pane's Topic. Without a flag, Sessions and Worktrees are kept.
                    --kill-sessions    explicitly stop the Topic's Sessions (also for forget)
                    --remove-worktrees  also remove each Worktree that the Topic made
                                        and that is merged, as the Settle sheet offers.
                                        If one has uncommitted work, nothing changes.
                  """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .settle(removeWorktrees: parsed.flag("--remove-worktrees"), killSessions: parsed.flag("--kill-sessions"))
        },
        topicVerb(.topicRename, synopsis: "\"title\" \(topicTarget) [--json]",
                  help: "Gives this Pane's Topic a new title, as Rename Topic does.") { parsed in
            guard parsed.operands.count == 1, !parsed.operands[0].allSatisfy(\.isWhitespace) else { throw CLIError.usage }
            return .rename(title: parsed.operands[0])
        },
        topicVerb(.topicNote, synopsis: "(\"text\" | --clear) \(topicTarget) [--json]", options: [.flag("--clear")],
                  help: """
                  Sets the Topic Note of this Pane's Topic, as Set Topic Note does: one line
                  that tells you what you were doing there. Line breaks become spaces.
                  --clear removes the Note, as Clear Topic Note does.
                  """) { parsed in
            switch (parsed.flag("--clear"), parsed.operands.count) {
            case (true, 0): return .note(nil)
            case (false, 1) where !parsed.operands[0].allSatisfy(\.isWhitespace): return .note(parsed.operands[0])
            default: throw CLIError.usage
            }
        },
        CLIVerb(path: .topicReopen, synopsis: "(--topic <id|label> | --board-session <id>) [--recreate-worktrees] [--json]",
                options: [.flag("--json"), .flag("--recreate-worktrees")],
                targets: [.topic, .boardSession, .window, .pane],
                help: """
                Makes the remembered Sessions, Windows, Tabs and Agents of a Dormant or
                Settled Topic again, as Reopen Topic does.
                With --board-session, it makes the Session of a Dormant Board Session again,
                with its Windows, Panes, Tabs and Agents, as a click on its card does. Its card
                stays at its place. environment show gives the id,
                on the Board Session's "dormant session" line. A live Board Session does not
                change.
                When a Session's Worktree is gone, for example after worktree remove, the
                command makes it again: it checks out the Session's branch at its folder, or
                at the next free folder when something else is in it. A branch that is gone
                starts again at the Session's base commit. Making a Worktree again needs
                consent: --recreate-worktrees gives it for this command, and
                worktrees.recreate_on_reopen in the Config (true by default) gives it for
                every command. Without consent, the command fails and changes nothing.
                The command prints "Made the Worktree <path> again on <branch>" for each
                Worktree it made.
                """) { parsed in
            .request(try RequestInvocation(try reopening(.reopen(recreateWorktrees: parsed.flag("--recreate-worktrees")), parsed), parsed: parsed))
        },
        CLIVerb(path: .topicStartFresh, synopsis: "(--topic <id|label> | --board-session <id>) [--recreate-worktrees] [--json]",
                options: [.flag("--json"), .flag("--recreate-worktrees")],
                targets: [.topic, .boardSession, .window, .pane],
                help: """
                Makes one Session with one shell Window in each Session Path that a
                Dormant or Settled Topic remembers, as Start Topic Fresh does.
                With --board-session, it makes the Session of a Dormant Board Session again,
                with its name and folder and one shell Window, as Start Fresh on its card
                does. Its card stays at its place. A live Board
                Session does not change, and the command fails.
                When a Session's Worktree is gone, the command makes it again, with the same
                consent and report as topic reopen: --recreate-worktrees, or
                worktrees.recreate_on_reopen in the Config.
                """) { parsed in
            .request(try RequestInvocation(try reopening(.startFresh(recreateWorktrees: parsed.flag("--recreate-worktrees")), parsed), parsed: parsed))
        },
        CLIVerb(path: .topicPin, synopsis: boardCardTarget + " [--json]", options: [.flag("--json")],
                targets: [.topic, .session, .boardSession, .window, .pane],
                help: """
                Pins this Pane's card, its Topic or its Board Session, as Pin does: the card
                goes last among the Pinned cards. --board-session names a
                Board Session by the id that environment show gives it, also a Dormant one.
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .request(try RequestInvocation(.pin(true), parsed: parsed))
        },
        CLIVerb(path: .topicUnpin, synopsis: boardCardTarget + " [--json]", options: [.flag("--json")],
                targets: [.topic, .session, .boardSession, .window, .pane],
                help: """
                Ends the Pin of this Pane's card, its Topic or its Board Session, as Unpin
                does: the card goes last above the Bench line. --board-session names a Board Session by the id that
                environment show gives it, also a Dormant one.
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .request(try RequestInvocation(.pin(false), parsed: parsed))
        },
        topicVerb(.topicMove, synopsis: """
                  (up | down | (--before | --after) <id|label>
                  | (--before-session | --after-session) <name|id>) \(topicTarget) [--json]
                  """,
                  options: cardMoveOptions.map { .value($0) },
                  removed: [RemovedForm(options: [.value("--before-place"), .value("--after-place")],
                                        matches: { !$0.values("--before-place").isEmpty || !$0.values("--after-place").isEmpty }) { _ in
                      "topic move no longer takes --before-place or --after-place: the Board has no Open Places. "
                          + "To move the Bench line, use: muxify board bench-line up|down|--after <card>"
                  }],
                  help: """
                  Moves the card of this Pane's Topic one place up or down in the list of the cards
                  with the same Pin, as Move Topic Up and Down do. The Bench line counts as a card
                  that it passes: Down from the last card above the line makes the card the first
                  below it, and Up from the first card below the line makes it the last above.
                  At the end of the list it fails.
                  For the card of a Board Session, or a Session in no Topic that has no card, see
                  `session move`.
                  The command acts as if the Bench shows.
                  With --before or --after, the card goes next to the card that you name, as a drag
                  does. A card keeps its Pin: next to a card with the other Pin,
                  it goes to the edge of its own Pin group. The same command again changes nothing.
                    --before <id|label>, --after <id|label>             next to this open Topic
                    --before-session, --after-session <name|id>         next to this Board Session
                  A card goes next to a card on the other side of the Bench line the same way, so
                  it crosses the line. The Bench holds only Topics: a Board Session that goes
                  below the line leaves the Board.
                  """) { parsed in
            let named = parsed.values(of: cardMoveOptions)
            guard let (option, value) = named.first else { return .moveCard(try upOrDown(parsed) ? .up : .down) }
            guard named.count == 1, !value.isEmpty, parsed.operands.isEmpty else { throw CLIError.usage }
            let card: RequestInvocation.CardName = option.hasSuffix("-session") ? .session(value)
                : .topic(value)
            return .placeCard(next: card, after: option.hasPrefix("--after"))
        },
        CLIVerb(path: .topicChooseUnbenched, synopsis: "(--topic <id|label> | --session <name|id> | --board-session <id>)... [--json]",
                options: [.value("--topic"), .value("--session"), .value("--board-session"), .flag("--json")],
                help: """
                Sets the cards above the Bench line, as Choose Unbenched does. The cards that
                you name go above the line, in the order that you name them. Every other card
                that is not Pinned goes below it, in its order. A Board Session that was above
                the line and that you do not name leaves the Board, because the Bench holds
                only Topics. Name at least one card. To hide every card, raise the Bench line.
                  --topic <id|label>       an open Topic that is not Pinned; give one for each card
                  --session <name|id>      the live Session of a Board Session
                  --board-session <id>     a Board Session, also a Dormant one, by the id that
                                           environment show gives
                """) { parsed in
            let cards = try parsed.values(of: ["--topic", "--session", "--board-session"]).map { option -> RequestInvocation.CardName in
                guard !option.value.isEmpty else { throw CLIError.usage }
                switch option.name {
                case "--topic": return .topic(option.value)
                case "--session": return .session(option.value)
                default: return .boardSession(option.value)
                }
            }
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            guard !cards.isEmpty else {
                throw CLIError("topic choose-unbenched needs at least one card. To hide the rest, raise the Bench line: muxify board bench-line up", exitCode: 2)
            }
            return .request(try RequestInvocation(.chooseUnbenched(cards), parsed: parsed))
        },
        CLIVerb(path: .topicChooseInPlay, synopsis: "[--topic <id|label> | --session <name|id> | --board-session <id>]... [--json]",
                options: [.value("--topic"), .value("--session"), .value("--board-session"), .flag("--json")],
                removed: [RemovedForm(matches: { _ in true }) { _ in
                    "topic choose-in-play is gone: the Board has no In Play places. Use: muxify topic choose-unbenched "
                        + "(--topic <id|label> | --session <name|id> | --board-session <id>)..."
                }],
                help: "Gone. Use topic choose-unbenched.") { _ in throw CLIError.usage }
,
        CLIVerb(path: .topicReplaceFromBench,
                synopsis: "--with <id|label>\n[--topic <id|label> | --session <name|id> | --board-session <id> | --window <id> | --pane <id>] [--json]",
                options: [.value("--with"), .flag("--json")], targets: [.topic, .session, .boardSession, .window, .pane],
                removed: [RemovedForm(options: [.value("--with-session")], matches: { !$0.values("--with-session").isEmpty }) { _ in
                    "topic replace-from-bench no longer takes --with-session: the Bench holds only Topics, so no Board Session "
                        + "is on the Bench. Name the Benched Topic with --with <id|label>."
                }],
                help: """
                Puts a Benched Topic in the place of this Pane's card, which must be above the
                Bench line, as Replace from Bench does. The replaced card goes to the end of
                the list, below the line. A replaced Board Session leaves the
                Board, because the Bench holds only Topics. --session and --board-session
                name a Board Session.
                  --with <id|label>          the Benched Topic that comes above the line
                """) { parsed in
            guard let topic = try parsed.value("--with"), !topic.isEmpty else { throw CLIError.usage }
            let benched = RequestInvocation.CardName.topic(topic)
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .request(try RequestInvocation(.replaceFromBench(with: benched), parsed: parsed))
        },
        CLIVerb(path: .topicUnbench, synopsis: cardTarget + " [--json]", options: [.flag("--json")],
                targets: [.topic, .session, .window, .pane],
                help: """
                Puts this Pane's Benched Topic last above the Bench line, as Unbench does: no
                other card moves. A Session in no Topic that has no card becomes a Board
                Session: it gets a card directly above the line. A card that is above the line
                does not change.
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .request(try RequestInvocation(.unbench, parsed: parsed))
        },
        CLIVerb(path: .topicMakeGuest, synopsis: cardTarget + " [--json]", options: [.flag("--json")],
                targets: [.topic, .session, .window, .pane],
                help: """
                An alias of topic unbench, which it names on stderr. Muxify will remove it.
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .request(try RequestInvocation(.makeGuest, parsed: parsed))
        },
        CLIVerb(path: .topicBench, synopsis: "[--topic <id|label> | --session <name|id> | --board-session <id> | --window <id> | --pane <id>] [--json]",
                options: [.flag("--json")], targets: [.topic, .session, .boardSession, .window, .pane],
                help: """
                Puts this Pane's Topic first below the Bench line, as Bench does.
                It keeps its Sessions and Agents. No card moves up to fill its place.
                The Bench holds only Topics, so a Board Session's card leaves the Board: its
                Session stays in No Topic, and the other cards keep their positions.
                --board-session names a Board Session by the id that environment show gives
                it, also a Dormant one.
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .request(try RequestInvocation(.benchTopic, parsed: parsed))
        },
        CLIVerb(path: .topicFillPlace,
                synopsis: "[<place>] [--topic <id|label> | --session <name|id> | --board-session <id> | --window <id> | --pane <id>] [--json]",
                options: [.flag("--json")], targets: [.topic, .session, .boardSession, .window, .pane],
                removed: [RemovedForm(matches: { _ in true }) { _ in
                    "topic fill-place is gone: the Board has no Open Places. To put a Benched Topic above the Bench line, use: "
                        + "muxify topic unbench"
                }],
                help: "Gone. Use topic unbench.") { _ in throw CLIError.usage }
,
        topicVerb(.topicSortSessions, synopsis: "\(topicTarget) [--json]",
                  help: """
                  Lists the Sessions of this Pane's Topic by creation again, as Sort Sessions by
                  Creation does. It ends the order that session move or a drag gave.
                  """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .sortSessions
        },
        topicVerb(.topicList, synopsis: "[--json]",
                  help: """
                  Prints each open Topic's id and label without starting Muxify, in the order of
                  the Board: Pinned Topics first. With --json, also whether each is Pinned.
                  """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .list
        },
        topicVerb(.topicShow, synopsis: "[--conversations] \(topicTarget) [--json]", options: [.flag("--conversations")],
                  help: """
                  Prints this Pane's Topic: its id and label, then a line for each live
                  Session: its name, base name, folder and branch. With --json, also its
                  Windows and Panes, and the Agent, Status, Unread and conversation of each Pane.
                    --conversations      also a line for the conversation of each Agent that
                                         the Topic has or remembers: its kind and id
                  """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .show(conversations: parsed.flag("--conversations"))
        },
        topicVerb(.topicStatus, synopsis: "[--session <name|id>] \(topicTarget) [--json]", options: [.value("--session")],
                  help: """
                  Prints the git status of each live Session of this Pane's Topic, as
                  git status --short --branch does, with each untracked file, under a
                  "==> <session> <==" line.
                  With --json, also each Session's upstream, ahead, behind and base.
                  A Session whose folder is in no repository has "git": null.
                    --session <name|id>   only this exact Session
                  """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .status(sessionPath: try sessionFilter(parsed))
        },
        topicVerb(.topicDiff, synopsis: "[--stat] [--session <name|id>] \(topicTarget) [--json]",
                  options: [.flag("--stat"), .value("--session")],
                  help: """
                  Prints one patch of the Topic's work in all its live Sessions. Each
                  path starts with the Session's name. A Session's work is its commits,
                  changes and untracked files since its base: the commit its Worktree
                  started at, else the merge base with origin/HEAD, main or master.
                    --stat               print a summary, not the patch
                    --session <name|id>   only this exact Session
                  """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .diff(sessionPath: try sessionFilter(parsed), stat: parsed.flag("--stat"))
        },
        topicVerb(.topicExec, synopsis: "[--session <name|id>] [--timeout <seconds>] \(topicTarget) [--json] -- <command> [<argument>...]",
                  options: [.value("--session"), .value("--timeout")], afterDashes: .command,
                  help: """
                  Runs <command> once in the folder of each live Session of this Pane's
                  Topic, all at the same time, and prints each Session's output under
                  a "==> <session> <==" line. It types nothing into a Pane. It exits
                  with 1 when a run does not exit with 0.
                    --session <name|id>   run only in this exact Session
                    --timeout <seconds>  stop a run after this time (default 60)
                  """) { parsed in
            var timeout: TimeInterval = 60
            if let value = try parsed.value("--timeout") {
                guard let seconds = TimeInterval(value), seconds > 0, seconds.isFinite else { throw CLIError.usage }
                timeout = seconds
            }
            guard parsed.operands.isEmpty, let command = parsed.command, !command.isEmpty else { throw CLIError.usage }
            return .exec(sessionPath: try sessionFilter(parsed), timeout: timeout, command: command)
        },
    ]

    /// A Dormant or Settled Topic has no Pane, so Reopen and Start Fresh name it, or a Dormant Board Session by its id.
    private static func reopening(_ command: RequestInvocation.Command, _ parsed: ParsedArguments) throws -> RequestInvocation.Command {
        guard parsed.operands.isEmpty else { throw CLIError.usage }
        guard parsed.targets.chosen != nil else {
            throw CLIError("\(command.phrase) takes the Topic: --topic <id|label>, or the Board Session: --board-session <id>. "
                           + "A Dormant or Settled Topic has no Pane.", exitCode: 2)
        }
        return command
    }

    // MARK: - window

    private static let window: [CLIVerb] = [
        CLIVerb(path: .windowOpen, synopsis: "[--window <id> | --pane <id>]", options: [], targets: [.window, .pane],
                help: "Shows this Pane's tmux Window in Muxify, or the Window of --window or --pane.") { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            switch parsed.targets.chosen?.target {
            case .window(let id)?: return .windowOpen(target: id.rawValue)
            case .pane(let id)?: return .windowOpen(target: id.rawValue)
            default:
                let caller = try parsed.targets.caller(environment: parsed.environment, needed: true, offered: [.window, .pane])
                guard let caller else { throw CLIError.usage }
                return .windowOpen(target: caller.rawValue)
            }
        },
        CLIVerb(path: .windowMove,
                synopsis: """
                (--topic <id|label> [--session <name|id> | --new-session] | --new-topic ["title"] | --new-window ["title"]
                 | --before <window> | --after <window>) [--window <id> | --pane <id>] [--json]
                """,
                options: [.value("--topic"), .value("--session"), .flag("--new-session"), .flag("--new-topic"), .flag("--new-window"),
                          .value("--before"), .value("--after"), .flag("--json")],
                targets: [.window, .pane],
                help: """
                Moves this Pane's Window, or the Window that --window or --pane
                names, as Move does.
                  --topic <id|label>    into the open Topic that has this id or exact label
                  --session <name|id>   choose a destination when several Sessions exist
                  --new-session         create a destination instead of reusing one
                  --new-topic ["title"]  into a new Topic, Untitled without a title
                  --new-window ["title"] this Pane into a new Window of its Session
                  --before <window>     before this Window of its Session, e.g. @3
                  --after <window>      after this Window of its Session
                """) { parsed in
            let topic = try parsed.value("--topic")
            let newTopic = parsed.flag("--new-topic"), newWindow = parsed.flag("--new-window")
            let before = try parsed.value("--before"), after = try parsed.value("--after")
            guard [topic != nil, newTopic, newWindow, before != nil, after != nil].filter({ $0 }).count == 1 else {
                throw CLIError("window move takes one destination: --topic <id|label>, --new-topic [\"title\"], --new-window [\"title\"], "
                               + "--before <window> or --after <window>", exitCode: 2)
            }
            let session = try parsed.value("--session")
            let newSession = parsed.flag("--new-session")
            guard session?.isEmpty != true, session == nil || !newSession else { throw CLIError.usage }
            if let anchor = before ?? after {
                guard parsed.operands.isEmpty, session == nil, !newSession else { throw CLIError.usage }
                guard let id = WindowID(rawValue: anchor) else {
                    throw CLIError("--\(before == nil ? "after" : "before") takes a tmux Window id, e.g. @3", exitCode: 2)
                }
                return .request(try RequestInvocation(.placeWindow(before == nil ? .after(id) : .before(id)), parsed: parsed))
            }
            guard let topic else {
                guard parsed.operands.count <= 1, session == nil, !newSession else { throw CLIError.usage }
                let title = parsed.operands.first ?? ""
                return .request(try RequestInvocation(newTopic ? .moveToNewTopic(title: title) : .moveToNewWindow(title: title), parsed: parsed))
            }
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .request(try RequestInvocation(.moveWindow(topic: try RequestInvocation.TargetOption.topicName(topic), session: session,
                                                              newSession: newSession), parsed: parsed))
        },
        CLIVerb(path: .windowRemoveFromTopic, synopsis: "(--session <name|id> | --new-session) [--window <id> | --pane <id>] [--json]",
                options: [.value("--session"), .flag("--new-session"), .flag("--json")], targets: [.window, .pane],
                help: """
                Moves this Pane's Window, or the Window that --window or --pane names,
                out of its Topic, into a No Topic Session.
                  --session <name|id>   the No Topic Session to move it into
                  --new-session         a new No Topic Session
                """) { parsed in
            let session = try parsed.value("--session")
            guard parsed.operands.isEmpty, session?.isEmpty != true else { throw CLIError.usage }
            guard (session != nil) != parsed.flag("--new-session") else {
                throw CLIError("window remove-from-topic takes the destination: --session <name|id> of a No Topic Session, or --new-session",
                               exitCode: 2)
            }
            return .request(try RequestInvocation(.removeWindowFromTopic(session: session), parsed: parsed))
        },
        CLIVerb(path: .windowNew,
                synopsis: "[--dir <path>] [--topic <id|label> | --session <name|id> | --window <id> | --pane <id>] [--json] [-- <command> [<argument>...]]",
                options: [.value("--dir"), .flag("--json")], targets: [.topic, .session, .window, .pane], afterDashes: .command,
                help: """
                Makes a tmux Window in this Pane's Session, or in the Session that the
                target names, as New tmux Window does. The Window starts in the folder of
                the target's Window. --topic names the Topic's only live Session: it fails
                when the Topic has none or more than one, and it never makes a Session.
                Prints the id of the new Window.
                  --dir <path>    open the Window in this folder, in the Topic's Session for
                                  it: the Session of this Pane's Window when the Topic has
                                  several there, else the one added first. A Topic with no
                                  Session there gets one, and the Window is its first.
                                  With --dir, --topic does not fail for a Topic with several
                                  Sessions. A relative path starts at this folder.
                  -- <command>    run this command in the Window, not the default shell,
                                  e.g. -- claude "Read /tmp/handoff.md"
                """) { parsed in
            guard parsed.operands.isEmpty, parsed.command?.isEmpty != true, try parsed.value("--dir")?.isEmpty != true else { throw CLIError.usage }
            return .request(try RequestInvocation(.newWindow(command: parsed.command, directory: try parsed.value("--dir")), parsed: parsed))
        },
        CLIVerb(path: .windowRename, synopsis: "\"name\" [--window <id> | --pane <id>] [--json]",
                options: [.flag("--json")], targets: [.window, .pane],
                help: "Renames this Pane's Window, as Rename does. Prints the id of the Window.") { parsed in
            guard parsed.operands.count == 1, !parsed.operands[0].allSatisfy(\.isWhitespace) else { throw CLIError.usage }
            return .request(try RequestInvocation(.renameWindow(name: parsed.operands[0]), parsed: parsed))
        },
        CLIVerb(path: .windowZoom, synopsis: "[--window <id> | --pane <id>] [--json]",
                options: [.flag("--json")], targets: [.window, .pane],
                help: """
                Zooms this Pane, as Zoom Pane does: it fills its Window and hides the other
                Panes. With --window, it zooms the Window's current Pane. When the Window
                has a Zoomed Pane, it ends the Zoom. Prints the id of the Window.
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .request(try RequestInvocation(.zoomPane, parsed: parsed))
        },
        CLIVerb(path: .windowKill, synopsis: "[--window <id> | --pane <id>] [--json]",
                options: [.flag("--json")], targets: [.window, .pane],
                help: """
                Kills this Pane's Window and every process in it, as Kill Window does.
                With --json, "stopped" lists the Agent Panes that stopped.
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .request(try RequestInvocation(.kill(session: false), parsed: parsed))
        },
        CLIVerb(path: .paneKill, synopsis: "[--window <id> | --pane <id>] [--json]",
                options: [.flag("--json")], targets: [.window, .pane],
                help: """
                Closes this Pane and stops every process in it, as Close Pane does. With
                --window, it closes the Window's current Pane. The last Pane closes its
                Window. It does not ask. With --json, "stopped" lists the Agent Pane
                that stopped.
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            return .request(try RequestInvocation(.killPane, parsed: parsed))
        },
    ]

    // MARK: - read

    private static let read: [CLIVerb] = readVerbs(.topic, synopsis: "[--topic-only] " + topicTarget, what: """
        this Pane's Topic and each Agent in its Sessions
        """)
        + readVerbs(.session, synopsis: "[--session <name|id> | --window <id> | --pane <id>]", what: "each Agent in this Pane's Session")
        + readVerbs(.window, synopsis: "[--window <id> | --pane <id>]", what: "each Agent in this Pane's Window")
        + readVerbs(.pane, synopsis: "[--pane <id>]", what: "the Agent in this Pane")
        + [CLIVerb(path: .markAllRead, synopsis: "[--json]", options: [.flag("--json")],
                   help: "Marks every Topic and every Agent Read, as Mark All as Read does.") { parsed in
               guard parsed.operands.isEmpty else { throw CLIError.usage }
               return .request(try RequestInvocation(.markAllRead, parsed: parsed))
           }]

    /// Mark Read and Mark Unread of one scope. Each prints the id of each Topic and each Agent Pane that changed.
    /// The Topic verbs also take `--topic-only`, which narrows the scope to `topicMark`.
    private static func readVerbs(_ scope: ReadScope, synopsis: String, what: String) -> [CLIVerb] {
        [ReadChange.read, .unread].map { change in
            let command = RequestInvocation.Command.markRead(change, scope: scope)
            let topicOnly = scope == .topic
            let help = (change == .read ? "Marks \(what) Read, as Mark Read does."
                                        : "Marks \(what) Unread, as Mark Unread does.\nAn Agent that is working does not change.")
                + (topicOnly ? "\n  --topic-only   only the Topic's own mark: the Agents in its Sessions do not change" : "")
            return CLIVerb(path: .markRead(change, scope: scope), synopsis: synopsis + " [--json]",
                           options: [.flag("--json")] + (topicOnly ? [.flag("--topic-only")] : []), targets: command.targets,
                           help: help) { parsed in
                guard parsed.operands.isEmpty else { throw CLIError.usage }
                let narrowed = parsed.flag("--topic-only") ? RequestInvocation.Command.markRead(change, scope: .topicMark) : command
                return .request(try RequestInvocation(narrowed, parsed: parsed))
            }
        }
    }

    private static let agent: [CLIVerb] = [
        CLIVerb(path: .agentList, synopsis: "[--topic <id|label>] [--status <status>] [--unread] [--json]",
                options: [.value("--topic"), .value("--status"), .flag("--unread"), .flag("--json")],
                help: """
                Prints a line for each Agent: its Pane, kind, Status, "unread" when it
                is Unread, and the label of its Topic and the name of its Session.
                  --topic <id|label>  only the Agents in this open Topic
                  --status <status>   only the Agents with this Status: working,
                                      blocked, done or failed
                  --unread            only the Unread Agents
                With --json, also the conversation id of each Agent.
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            let status = try parsed.value("--status").map { value in
                guard let status = AgentStatus(rawValue: value) else { throw CLIError("--status takes working, blocked, done or failed", exitCode: 2) }
                return status
            }
            return .agent(AgentInvocation(topic: try parsed.value("--topic").map(RequestInvocation.TargetOption.topicName), status: status,
                                          unreadOnly: parsed.flag("--unread"), output: parsed.output, paths: parsed.paths))
        },
        CLIVerb(path: .agentConversation,
                synopsis: """
                (<pane> | --conversation <id> --kind <kind> | --transcript <path> [--kind <kind>])
                [--head <n> | --tail <n> | --range <a>..<b>] [--after <index>] [--since <time>]
                [--role <role>,... | --tools | --tool <name>,...] [--grep <regex> [--context <n>]]
                [--max-chars <n> | --full] [--info] [--json]
                """,
                options: ["--conversation", "--kind", "--transcript", "--head", "--tail", "--range", "--after", "--since", "--role",
                          "--tool", "--grep", "--context", "--max-chars"].map { CLIOption.value($0) }
                    + ["--tools", "--full", "--info", "--json"].map(CLIOption.flag),
                help: """
                Prints the Entries of an Agent's conversation from the Transcript that
                its CLI writes: each message, tool call and tool result, with an index
                that does not change. It reads the Agent in <pane>, the conversation
                that --conversation and --kind (claude, codex, pi or opencode) name,
                or the Transcript file at --transcript. Without a selection, it prints
                the last 20 user and assistant Entries, and on stderr what it left out.
                  --head <n>, --tail <n>  the first or last n Entries
                  --range <a>..<b>     the Entries from index a to b; negative counts from
                                       the end (-20..-1) and a side can be open (40..)
                  --after <index>      only the Entries after this index, to read new ones
                  --since <time>       only the Entries from this time, back from now: 2h,
                                       30m, 17:30, today 9am, mon 9am or ISO 8601
                  --role <role>,...    user, assistant, tool_call, tool_result or all
                                       (default user,assistant)
                  --tools              all roles: also the tool calls and tool results
                  --tool <name>,...    only the tool Entries of these tools, e.g. Bash
                  --grep <regex>       only the Entries whose text or tool matches; it
                                       ignores case unless <regex> has a capital letter
                  --context <n>        with --grep, also n Entries before and after
                  --max-chars <n>      cut the text of each Entry at n characters (default 2000)
                  --full               do not cut the text
                  --info               print the size, times and roles, not the Entries
                  --json               print a line of JSON for the conversation, then
                                       one for each Entry
                """) { parsed in
            .agentConversation(try AgentConversationInvocation(parsed))
        },
        CLIVerb(path: .agentSend, synopsis: "<pane> [--conversation <id>] [--json] -- <text>",
                options: [.value("--conversation"), .flag("--json")], afterDashes: .command,
                help: """
                Types <text> into the Agent in <pane> and submits it, as the Chat View
                does. Line breaks in <text> do not submit it early. A Working Agent
                gets the text in its queue. It leaves copy mode first. It exits with 1
                and types nothing when no Agent runs in <pane>, when the Agent is
                blocked, when its prompt holds a draft that the user did not send, or
                when Muxify cannot tell what the Pane shows. It finds a draft on the
                screen, and it can read the prompt of Claude Code, Codex, OpenCode and
                Pi. To another Agent, or to a prompt that it does not recognise, it
                sends nothing. It exits with 3 when the text is in the prompt but
                Enter was not safe to send, for example because the Agent became
                blocked or the user typed in between.
                  --conversation <id>  only when the Agent has this conversation now
                  --json               print the Pane and its Agent
                """) { parsed in
            .agentSend(try AgentSendInvocation(parsed))
        },
        CLIVerb(path: .agentApproval, synopsis: "--agent <kind> [--timeout <seconds>]",
                options: [.value("--agent"), .value("--timeout")],
                help: """
                The approval hook of an Agent's Extension runs this with the hook's
                JSON on stdin. When a Chat View shows the Agent's conversation, it waits
                for an answer there and prints the decision for the Agent. With no
                Chat View, no answer, or an answer in the terminal, it prints nothing,
                and the Agent asks in its terminal. It always exits 0.
                  --agent <kind>        the Agent: claude or codex
                  --timeout <seconds>   the hook's timeout; it stops 1 second before
                """) { parsed in
            guard parsed.operands.isEmpty else { throw CLIError.usage }
            guard let kind = try parsed.value("--agent").flatMap(AgentKind.init(rawValue:)), [.claude, .codex].contains(kind) else {
                throw CLIError("--agent takes claude or codex", exitCode: 2)
            }
            let timeout = try parsed.value("--timeout").map { value in
                guard let seconds = TimeInterval(value), seconds > 0 else { throw CLIError("--timeout takes a number of seconds above 0", exitCode: 2) }
                return seconds
            }
            return .agentApproval(ApprovalInvocation(agent: kind, timeout: timeout, paths: parsed.paths, environment: parsed.environment))
        },
    ]
}
