# An Agent's Pane opens in the Chat View from the Host's Agent Phase

> Changes the offer rule of [ADR-0115](0115-a-setting-says-which-view-an-agents-pane-opens-in-and-the-switch-is-always-there.md) ("every Pane where an Agent runs") and of [ADR-0121](0121-an-agent-names-its-chat-adapter-in-its-pane-not-in-the-config.md) ("a Pane that has a conversation id"). Both rules read the Extension's report, so they come late.

Decided on 2026-12-07, at Gleb's request.

A Pane offers the Chat View only after its Agent's Extension has written `@muxify_agent` and `@muxify_agent_conversation`, or Codex shows its id in its title. Until then the Pane shows its terminal. A user who starts `claude` in a Pane sees the terminal first, then the Chat View. An existing conversation shows its Entries only after the Chat View has found and read the Transcript.

The Host knows more than the Extension has said. It lists every process of every Pane, and it types the Agent's command itself for a new Session and for Reopen. We decide that the Host derives an **Agent Phase** for each Pane from this, and that each client picks the view from the phase only.

## D1 and D2: the Host finds an Agent's start in the Pane's processes

- **`AgentStart` is the Agent that a Pane's foreground runs.** It has the kind, the time that the Host first saw it (`since`, seconds since 1970 by the Host's clock) and the conversation that the program's own resume syntax names. It is the Pane's `agent_start` on the wire, and an older client ignores it.
- **The Host reads the foreground process group.** `ps` gives `pid`, `pgid`, `tpgid`, `tty` and the arguments. The foreground group of a Pane's terminal is the rows with `pgid == tpgid`, and the leader is the row with `pid == tpgid`. The Host reads this for every Pane with a terminal and a program that is not a shell, not only for the Windows of Topics. The first-seen time stays while the Pane keeps its program.
- **A program can come through a package runner or a versioned binary.** `npx`, `npm exec`, `pnpm dlx`, `yarn dlx` and `bunx` run the first word after their own options: an Agent's npm package (`@anthropic-ai/claude-code`, `@openai/codex`, `opencode-ai`, `@earendil-works/pi-coding-agent`) or a program that the package installed. `ps` shows `npx` as `npm exec <package>` and `pnpm` as `node …/pnpm dlx <package>`, and the runner leads the Pane for the whole session. Claude Code's own installer runs `…/claude/versions/<version>`, so a file in a `versions` folder takes the name of the folder above. These came from a survey of `ps` in a Pane for each way of starting an Agent; aliases, functions, `env`, `nice`, `sh -c`, `mise exec`, `direnv exec`, `vakhter run` and wrappers with or without `exec` needed no rule.
- **The first line of an Agent's program decides.** The leader's line comes first, then the other lines of the group. A line of the program of a built-in Agent (`claude`, `codex`, `opencode`, or `pi` under `node` or `bun`) is a start when it is an interactive session. It is no start when any word is a print flag or the first word that is no flag is a subcommand of that program, such as `claude -p …`, `claude mcp list`, `claude --version` or `codex exec …`. Such a line also ends the search: a later line of the group does not make a start. A wrapper that starts the Agent as a child, without `exec`, is no Agent program, so the next line decides.
- **One table lists the programs.** `AgentKind.table` in `AgentStart.swift` has, for each built-in Agent, its print and information flags, its subcommands, and how it takes a conversation to resume (`--resume <id>` for Claude Code, `codex resume <id>`, `--session <id>` for Pi and OpenCode). A resume id counts only when it fits the Agent: a UUID for Claude Code and Codex, a safe id for Pi and OpenCode. `--resume` also takes a search word, and that is no conversation. Codex's `-p` is a profile, so it is no print flag.
- **An Agent that is not built in has no list.** Its start is not read. Its Pane offers the Chat View when it names an Adapter and a conversation, as before.
- **A shell is never an Agent.** A Pane whose `pane_current_command` is a shell, such as a `bash` wrapper script, is not read. A wrapper that is a runtime of its own, such as `bun`, is read.

## D3: Muxify writes `@muxify_agent_starting` before it types an Agent's command

At the moment that Muxify types `claude` into a new Pane, the shell has not started it yet, so no process says it. Before the `send-keys`, Muxify writes `@muxify_agent_starting "<kind> <seconds>"` on the Pane. The writers are the typed command of a new Session's or Window's Pane (`EnvironmentService+Edit`) and Reopen for `.agent` and `.resume` Panes (`TopicLifecyclePlan`).

The Edit path writes it in the same tmux call that makes the Pane: a global `after-new-session` or `after-new-window` hook, set before the `new-session` or `new-window` and unset after it, runs `set-option -p` on the new Pane. A client reads a new Pane at once, and tmux tells it of a later option change only at its next subscription check, about once a second. A measurement of `muxify session new -- claude` with the option in a later call showed the Terminal View for up to 0.36 s in 2 runs of 4. `new-window -d` does not make its Pane the target of the next command, so the hook is the one way that reaches it in the same call. Reopen writes it in a later call: no client shows a Session that Reopen makes until the plan ends. Since [ADR 0136](0136-reopen-starts-a-panes-program-once-the-terminal-shows-its-window.md) Reopen leaves the command and its kind on the Pane, and `start_pending` writes the start when the Terminal types it. They write it only when the first word of the line names a built-in Agent's program and the line is no print run or subcommand.

The first word can also be a Launcher, a wrapper such as `claude-personal` that runs `claude`. An Agent's Extension writes the Launcher that started it in `@muxify_agent_launcher`, from `MUXIFY_AGENT_LAUNCHER`, and Topic memory keeps it as `agent_launcher` for Reopen. The Edit path learns each Launcher's Agent from the live Panes and from the Panes in Topic and Board Session records (`AgentLaunchers`), so it needs no setting. A line that starts with a Launcher follows its Agent's rules for print runs and subcommands. A Launcher seen with two Agents names none. A Launcher that Muxify has never seen gives no start: its Pane shows the Terminal View until the Agent's process leads the Pane.

The option is never cleared. The Host counts it only while it is younger than 15 seconds and no process of an Agent leads the Pane, so a command that failed does not leave the Pane in "starting". `@muxify_agent_starting` is in the Panes' format and in the subscription's format, so a later change reaches the Host by the next subscription check.

## D6 and the Agent Phase

`TmuxPane.agentPhase` is the one rule, in `AgentStart.swift`:

- A running Agent that names its conversation, `.running(kind, conversation)`, wins over a start.
- A running Codex with no conversation and its id in the title (`CodexReports.prefix(in:)`) is `.running(.codex, conversation: nil)`: an empty chat, with Send on. `CodexReports.apply` sets the Agent for any `codex` command, so the title decides whether Codex has started.
- Otherwise a start (`agentStart`) is `.starting`.
- Otherwise `.none`.

`chatPhase` is `agentPhase`, except that a named Agent with no Adapter is `.none`. **A client opens the Chat View when `chatPhase` is not `.none`.** `PaneViews.offersChat` is gone. `PaneViews.offer(for:features:)` returns the phase, and the Mac, the Conversation Feed and the phone's list read it.

## The Conversation Feed follows a starting Pane

- A subscriber of a `.starting` Pane gets a head with `agent` set to the kind and `starting: true`. The key `starting` is on the wire only when it is true. When the Extension reports, the subscriber gets the head of the conversation and its Entries. A subscriber never gets `agent: nil` while the phase is not `.none`.
- With a `--resume` id in the start, the feed follows that conversation at once, so an existing conversation shows its Entries before the Extension reports.
- A running Codex with no id is an empty chat with `agent: codex` and no `starting`.
- The Host Server sends every snapshot to the feed, with or without subscribers, so the Warm Tails (D8) follow the Panes.

## D4: a hint after 15 seconds, and the Chat View keeps waiting

The Mac's Chat View shows "Starting Claude Code…" in the empty chat, and the Send box says "Agent is starting" and is off. After 15 seconds from `since`, a banner above the input says "Claude Code is taking long to start. It can be waiting for an answer in its terminal." with a "Show terminal" button, which is the existing switch to the Terminal View. The Chat View does not leave by itself. When the Agent ends, the phase is `.none`, and the Pane shows the Terminal View as before. The time comes from the Host's clock, and goes through the Chat View's `Scheduler`, so a test sets it.

## D7: the phone's snapshot lists the Agents of each Window

`EnvironmentSnapshot.Window.agents` is a list of `{pane, kind, phase, conversation, since}`. `phase` is `starting` or `running`, and `conversation` and `since` are `null` when there is none. A new Host always sends the key, `[]` for a Window with no Agent. A missing key is an older Host, and the phone keeps its old rule for it. The key needs no capability. A starting Agent in `subscribe { conversation }` needs the `agent-phase` capability: a client that did not declare it gets `agent: null` for a starting Agent, as before this change, because an older phone shows the Chat View for any head with an Agent and its Send would type into the Agent's start-up screen. The Mac and the phone declare it. Protocol fixture 15 (`15-agent-phase`) pins it. The earlier fixtures stay as they were, because the key is sent only by a Host that lists Agents.

## D8: the feed keeps a Warm Tail for each running Agent

For each Pane whose Agent runs a conversation of a Transcript file, the Conversation Feed holds one tail of that file, acquired off the thread of `update`. A subscriber that opens later shares the tail and gets its head and last Entries with no walk of the Transcript folder and no decode. The feed lets go of a tail when the Pane is gone, the Agent stops or the conversation changes, and `stop()` lets go of all. A Pane that records its Transcript file costs no walk. A walk that finds no file waits 5 seconds before the next one. The Mac's Local link and the Host Server use the same code.

## Considered Options

- **Wait for the Extension, and show the terminal until then.** Rejected: this is the delay that the user sees.
- **The Extension writes an option at the start of the program.** Rejected: it does not exist before the program runs, and the Extensions are not Muxify's code to change.
- **Read the program from `pane_current_command`.** Rejected: Claude Code shows its version, such as `2.1.337`, and `node` hides Pi and the membr style wrappers. The arguments name the program.
- **Open the Chat View for any process of the Agent's program, with no list.** Rejected: `claude mcp list` and `claude -p` are no session, and a Chat View on them has nothing to show.
- **A client-side start timer instead of a Host's clock.** Rejected: a phone that opens later would show a wrong time, and two clients would disagree.

## Consequences

- A Pane that starts a built-in Agent opens in the Chat View in the next read of tmux and `ps`, on the Mac and on the phone, and an existing conversation shows its Entries at once.
- A Host that cannot run `ps` reads no start. Its Panes behave as in ADR-0115.
- `ps` now runs for every Pane with a terminal and a program that is not a shell, when a Pane starts another program.
- The Host's Warm Tails cost one open file for each running Agent.
- A Codex that waits for an answer before it shows its id has its Send box off, and the hint and its button come after 15 seconds.
- The Agent's start moves from the Extension to the Host. `PaneSummary.AgentState` (the Status of the marks) is a different thing and does not change.
