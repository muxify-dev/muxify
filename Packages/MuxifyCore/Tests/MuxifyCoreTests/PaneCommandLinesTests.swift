import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

final class PaneCommandLinesTests: XCTestCase {
    private func snapshot(_ command: String, topic: String? = "topic") -> TmuxSnapshot {
        let window = TmuxWindow.fixture(sessionName: "game", name: "dev", command: command, topicID: topic)
        let pane = TmuxPane(id: "%1", windowID: "@1", command: command, agent: "", agentStatus: "", unread: false, tty: "/dev/pts/4")
        return TmuxSnapshot(windows: [window], clients: [], panes: [pane], serverRunning: true)
    }

    func testPsRunsOnlyWhenAPaneStartsAnotherProgram() {
        var reads = 0
        let ps = { () -> String? in
            reads += 1
            return "  41   41   41 pts/4    make watch\n  42   41   41 pts/4    sh -c build\n  43   43   43 pts/5    vim notes\n"
        }
        let first = PaneCommandLines().updating(for: snapshot("make"), ps: ps)
        XCTAssertEqual(first[snapshot("make").panes[0]], "make watch")
        let same = first.updating(for: snapshot("make"), ps: ps)
        XCTAssertEqual(same[snapshot("make").panes[0]], "make watch")
        XCTAssertEqual(reads, 1, "the same program is not read again")

        XCTAssertNil(same[snapshot("vim").panes[0]], "a line read for another program is stale")
        _ = same.updating(for: snapshot("vim"), ps: ps)
        XCTAssertEqual(reads, 2)

        _ = PaneCommandLines().updating(for: snapshot("zsh"), ps: ps)
        XCTAssertEqual(reads, 2, "a shell needs no ps")
        let outside = PaneCommandLines().updating(for: snapshot("make", topic: nil), ps: ps)
        XCTAssertEqual(reads, 3, "a Pane outside every Topic can start an Agent too")
        XCTAssertEqual(outside[snapshot("make", topic: nil).panes[0]], "make watch")
    }

    func testAResumeCommandHoldsOnlyWhileTheProcessThatWroteItLeadsThePane() {
        var membr = snapshot("bun")
        membr.panes[0].agent = "claude"
        membr.panes[0].resumeCommand = "membr default"
        membr.panes[0].resumePID = "41"
        let lines = PaneCommandLines().updating(for: membr) { "  41   41   41 pts/4    bun /home/me/.local/bin/membr\n" }
        XCTAssertEqual(lines.resumeCommand(of: membr.panes[0]), "membr default")
        XCTAssertEqual(lines[membr.panes[0]], "bun /home/me/.local/bin/membr", "a Pane marked as an Agent keeps its command line too")

        var nvim = membr
        nvim.panes[0] = TmuxPane(id: "%1", windowID: "@1", command: "nvim", agent: "claude", agentStatus: "", unread: false, tty: "/dev/pts/4",
                                 resumeCommand: "membr default", resumePID: "41")
        let after = lines.updating(for: nvim) { "  57   57   57 pts/4    nvim notes.md\n" }
        XCTAssertNil(after.resumeCommand(of: nvim.panes[0]), "the next program got the Resume Command of one that ended")
        XCTAssertEqual(after[nvim.panes[0]], "nvim notes.md")

        var restarted = membr
        restarted.panes[0].resumePID = "41"
        let again = after.updating(for: restarted) { "  63   63   63 pts/4    bun /home/me/.local/bin/membr\n" }
        XCTAssertNil(again.resumeCommand(of: restarted.panes[0]), "a pid that leads no foreground any more")

        var sameName = membr
        sameName.panes[0].resumePID = "63"
        let rewritten = lines.updating(for: sameName) { "  63   63   63 pts/4    bun /home/me/.local/bin/membr\n" }
        XCTAssertEqual(rewritten.resumeCommand(of: sameName.panes[0]), "membr default",
                       "a program that restarted under the same name and wrote its new pid")
    }

    func testAResumePIDThatPsPaddedStillMatches() {
        let row = ["P", "%1", "@1", "bun", "claude", "", "0", "", "0", "1", "/work", "membr", "/dev/pts/4", "", "", "membr default", "   41"]
        var membr = snapshot("bun")
        membr.panes = Tmux.parseSnapshot(row.joined(separator: Tmux.separator)).panes
        let lines = PaneCommandLines().updating(for: membr) { "  41   41   41 pts/4    bun /home/me/.local/bin/membr\n" }
        XCTAssertEqual(lines.resumeCommand(of: membr.panes[0]), "membr default", "`ps -o tpgid=` pads the pid with spaces")
    }

    // MARK: Agent start

    private static let uuid = "0d3a1c1e-7b1d-4c6e-9a55-3f2f2f1b9a10"
    private static let moment = Date(timeIntervalSince1970: 1_800_000_000)

    /// The `agentStart` that the Host sets on a Pane that runs `ps`'s foreground, as the Pane's `pane_current_command` is `command`.
    private func agentStart(command: String = "2.1.337", _ ps: String, option: String = "", at now: Date = moment) -> AgentStart? {
        var shown = snapshot(command)
        shown.panes[0].agentStarting = option
        let lines = PaneCommandLines().updating(for: shown, now: now) { ps }
        lines.apply(to: &shown, now: now)
        return shown.panes[0].agentStart
    }

    private func leader(_ line: String) -> String { "  500   500   500 pts/4    \(line)\n" }

    func testAnInteractiveAgentIsAStartEvenWhenTmuxNamesItByVersion() {
        let start = Int(Self.moment.timeIntervalSince1970)
        XCTAssertEqual(agentStart(leader("claude")), AgentStart(kind: .claude, since: start))
        XCTAssertEqual(agentStart(command: "claude", leader("claude --dangerously-skip-permissions")), AgentStart(kind: .claude, since: start))
        XCTAssertEqual(agentStart(command: "codex", leader("/usr/local/bin/codex")), AgentStart(kind: .codex, since: start))
        XCTAssertEqual(agentStart(command: "opencode", leader("opencode")), AgentStart(kind: .opencode, since: start))
        XCTAssertEqual(agentStart(command: "node", leader("node /home/me/.bun/bin/pi")), AgentStart(kind: .pi, since: start),
                       "Pi is a script: the Agent is its name")
    }

    func testAResumeNamesTheConversationThatTheProgramWillOpen() {
        let start = Int(Self.moment.timeIntervalSince1970)
        let id = Self.uuid
        XCTAssertEqual(agentStart(leader("claude --resume \(id)")), AgentStart(kind: .claude, since: start, conversation: id))
        XCTAssertEqual(agentStart(leader("claude --dangerously-skip-permissions --resume=\(id)")),
                       AgentStart(kind: .claude, since: start, conversation: id))
        XCTAssertEqual(agentStart(command: "codex", leader("codex resume \(id)")), AgentStart(kind: .codex, since: start, conversation: id))
        XCTAssertEqual(agentStart(command: "opencode", leader("opencode -s ses_2f1a")),
                       AgentStart(kind: .opencode, since: start, conversation: "ses_2f1a"))
        XCTAssertEqual(agentStart(command: "node", leader("node /home/me/.bun/bin/pi --session abc123")),
                       AgentStart(kind: .pi, since: start, conversation: "abc123"))
        XCTAssertEqual(agentStart(leader("claude --resume fix-the-build")), AgentStart(kind: .claude, since: start),
                       "a search term is no conversation")
    }

    /// The lines are what `ps` showed for each way of starting an Agent: a package runner, which `ps` shows as `npm exec`
    /// for `npx` and as `node …/pnpm` for `pnpm`, and the versioned binary of Claude Code's own installer.
    func testAnAgentThatAPackageRunnerOrItsVersionedBinaryRunsIsAStart() {
        let start = Int(Self.moment.timeIntervalSince1970)
        let starts: [(command: String, line: String, kind: AgentKind)] = [
            ("node", "npm exec @anthropic-ai/claude-code", .claude),
            ("node", "/Users/me/.local/share/mise/installs/node/24/bin/node /Users/me/.local/share/mise/installs/pnpm/10/bin/pnpm dlx @anthropic-ai/claude-code", .claude),
            ("2.1.337", "/Users/me/.local/share/claude/versions/2.1.337", .claude),
            ("node", "npm exec @openai/codex", .codex),
            ("bun", "bunx @openai/codex", .codex),
            ("bun", "bun x @openai/codex@latest", .codex),
            ("bun", "bunx opencode-ai", .opencode),
            ("node", "npm exec @earendil-works/pi-coding-agent@1.6.0", .pi),
        ]
        for (command, line, kind) in starts {
            XCTAssertEqual(agentStart(command: command, leader(line)), AgentStart(kind: kind, since: start), line)
        }
        XCTAssertEqual(agentStart(command: "node", leader("npm exec -p @anthropic-ai/claude-code -- claude --resume \(Self.uuid)")),
                       AgentStart(kind: .claude, since: start, conversation: Self.uuid), "a program that the package installed")
        XCTAssertEqual(AgentStart.kind(starting: "npx -y @anthropic-ai/claude-code"), .claude, "a line that Muxify types")
        for line in ["npm exec @anthropic-ai/claude-code -p hi", "npm exec @openai/codex exec fix the tests", "npm run dev", "npx prettier .",
                     "pnpm install", "bunx vite", "/opt/app/versions/2.0/server"] {
            XCTAssertNil(agentStart(command: "node", leader(line)), line)
        }
    }

    func testARunThatIsNoSessionIsNoStart() {
        for line in ["claude -p say hi", "claude --print --output-format json hello", "claude mcp list", "claude --version",
                     "claude update", "claude --resume \(Self.uuid) -p again"] {
            XCTAssertNil(agentStart(leader(line)), line)
        }
        XCTAssertNil(agentStart(command: "codex", leader("codex exec fix the tests")))
        XCTAssertNil(agentStart(command: "codex", leader("codex mcp list")))
        XCTAssertNil(agentStart(command: "opencode", leader("opencode run hello")))
        XCTAssertNil(agentStart(command: "node", leader("node /home/me/.bun/bin/pi -p hello")))
        XCTAssertNil(agentStart(command: "vim", leader("vim claude.md")), "a program that only names an Agent")
        XCTAssertNil(agentStart(command: "node", leader("node server.js --resume")))
    }

    func testCodexTakesDashPForAProfileSoItStaysASession() {
        let start = Int(Self.moment.timeIntervalSince1970)
        XCTAssertEqual(agentStart(command: "codex", leader("codex -p work")), AgentStart(kind: .codex, since: start))
    }

    /// A Launcher such as `claude-personal` is learned from what Extensions reported, live or in Topic memory, so a line
    /// that Muxify types with it starts that Agent, with the Agent's own rules for print runs and subcommands.
    func testALearnedLauncherStartsItsAgentAndALauncherOfTwoAgentsStartsNone() {
        let remembered: [JSONValue] = [
            .object(["windows": .array([.object(["agent": .string("claude"), "agent_launcher": .string("/Users/me/.local/bin/claude-personal")])])]),
            .object(["windows": .array([.object(["panes": .array([
                .object(["agent": .string("codex"), "agent_launcher": .string("codex-work")]),
                .object(["agent": .string("claude"), "agent_launcher": .string("ai")]),
                .object(["agent": .string("codex"), "agent_launcher": .string("ai")]),
                .object(["agent": .string("claude"), "agent_launcher": .string("")]),
            ])])])]),
        ]
        let launchers = AgentLaunchers.learned(panes: [], sessions: remembered)
        XCTAssertEqual(AgentStart.kind(starting: "claude-personal", launchers: launchers), .claude)
        XCTAssertEqual(AgentStart.kind(starting: "codex-work resume", launchers: launchers), .codex)
        XCTAssertNil(AgentStart.kind(starting: "claude-personal -p say hi", launchers: launchers), "a print run through a Launcher")
        XCTAssertNil(AgentStart.kind(starting: "ai", launchers: launchers), "a Launcher seen with two Agents")
        XCTAssertNil(AgentStart.kind(starting: "claude-personal"), "an unknown Launcher")
    }

    func testAWrapperThatStartsTheAgentAsAChildOfItsOwnStillStartsIt() {
        let start = Int(Self.moment.timeIntervalSince1970)
        let wrapper = leader("bun /home/me/.local/bin/membr") + "  501   500   500 pts/4    claude --resume \(Self.uuid)\n"
        XCTAssertEqual(agentStart(command: "bun", wrapper), AgentStart(kind: .claude, since: start, conversation: Self.uuid))

        let printing = leader("bun /home/me/.local/bin/ask") + "  501   500   500 pts/4    claude -p hello\n"
        XCTAssertNil(agentStart(command: "bun", printing))

        let child = "  501   500   500 pts/4    claude mcp list\n  502   500   500 pts/4    claude\n"
        XCTAssertNil(agentStart(command: "bun", leader("bun /home/me/.local/bin/membr") + child), "the first Agent program of the group decides")
    }

    func testOnlyTheForegroundGroupOfThePanesTerminalCounts() {
        let background = "  600   600   500 pts/4    claude\n"
        XCTAssertNil(agentStart(command: "make", leader("make watch") + background), "a background job is no start")
        let otherTerminal = "  700   700   700 pts/9    claude\n"
        XCTAssertNil(agentStart(command: "make", leader("make watch") + otherTerminal))
    }

    func testAPaneKeepsTheMomentThatItsAgentWasFirstSeen() {
        var shown = snapshot("2.1.337")
        shown.panes.append(TmuxPane(id: "%2", windowID: "@1", command: "make", agent: "", agentStatus: "", unread: false, tty: "/dev/pts/5"))
        let first = Self.moment
        let ps = "  500   500   500 pts/4    claude\n  800   800   800 pts/5    make\n"
        let lines = PaneCommandLines().updating(for: shown, now: first, ps: { ps })

        var later = shown
        later.panes[1] = TmuxPane(id: "%2", windowID: "@1", command: "vim", agent: "", agentStatus: "", unread: false, tty: "/dev/pts/5")
        let reread = lines.updating(for: later, now: first.addingTimeInterval(40)) { "  500   500   500 pts/4    claude\n  810   810   810 pts/5    vim\n" }
        reread.apply(to: &later, now: first.addingTimeInterval(40))
        XCTAssertEqual(later.panes[0].agentStart?.since, Int(first.timeIntervalSince1970), "a read for another Pane does not restart the clock")
    }

    func testATypedStartCountsUntilItIsFifteenSecondsOld() {
        let typedAt = Int(Self.moment.timeIntervalSince1970)
        let option = "claude \(typedAt)"
        XCTAssertEqual(agentStart(command: "zsh", "", option: option), AgentStart(kind: .claude, since: typedAt),
                       "the shell has not started the Agent yet")
        XCTAssertEqual(agentStart(command: "zsh", "", option: option, at: Self.moment.addingTimeInterval(14)),
                       AgentStart(kind: .claude, since: typedAt))
        XCTAssertNil(agentStart(command: "zsh", "", option: option, at: Self.moment.addingTimeInterval(15)),
                     "a command that failed does not leave the Pane starting")
        XCTAssertEqual(agentStart(command: "zsh", "", option: option, at: Self.moment.addingTimeInterval(-14)),
                       AgentStart(kind: .claude, since: typedAt), "a clock a little behind the Host's")
        XCTAssertNil(agentStart(command: "zsh", "", option: option, at: Self.moment.addingTimeInterval(-15)),
                     "a clock far behind the Host's does not keep the Pane starting")
        XCTAssertNil(agentStart(command: "zsh", "", option: "claude soon"))
        XCTAssertNil(agentStart(command: "zsh", "", option: "vim \(typedAt)"), "an Agent that is not built in has no start")
        XCTAssertNil(agentStart(command: "zsh", "", option: "named \(typedAt)"))
    }

    func testTheProcessWinsOverTheTypedStart() {
        let typedAt = Int(Self.moment.timeIntervalSince1970) - 3
        let found = agentStart(leader("claude --resume \(Self.uuid)"), option: "claude \(typedAt)")
        XCTAssertEqual(found, AgentStart(kind: .claude, since: Int(Self.moment.timeIntervalSince1970), conversation: Self.uuid))
        let ended = agentStart(command: "2.1.337", leader("claude -p hi"), option: "claude \(typedAt)")
        XCTAssertEqual(ended?.since, typedAt, "a print run is no process start, so the typed one stays until it ages")
    }
}
