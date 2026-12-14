# The Pane says how Reopen starts its program again

Decided on 2026-12-01, at Gleb's request.

Reopen started a Pane in one of two ways. An Agent with a conversation got the resume command of its kind, such as `claude --resume '<id>'`. Another program got its `ps` command line typed at the prompt. Two Panes came back wrong after a tmux restart:

- An Agent started through a wrapper, such as `claude-personal`, which runs Claude Code on another subscription, came back on plain `claude`. Nothing reported the wrapper, and the `ps` line shows the program that the wrapper runs, not the wrapper.
- A chat client that marks its Pane as `claude` so that its card shows a Status, such as membr, came back as an empty shell. The mark made Muxify save the Pane as an Agent with no conversation and no command line.

We decide:

- **A Launcher for each Agent.** An Extension writes `@muxify_agent_launcher` from `MUXIFY_AGENT_LAUNCHER`, which a wrapper exports before it runs the Agent. Topic memory saves it with the conversation, and Reopen types `<launcher> --resume '<id>'` (or the kind's own form) in place of the Agent's name. Muxify keeps the resume form of each kind. A Launcher that is not a plain name is quoted. The Claude Code, OpenCode and Pi Extensions report it. Codex cannot: its hooks run in its daemon, which does not have the Pane's environment.
- **A Resume Command for any program.** A program writes `@muxify_resume_command`, the command that starts it again, and `@muxify_resume_pid`, its own pid, on its Pane, and unsets both when it ends. Topic memory saves the command only while that pid leads the Pane's foreground, which `PaneCommandLines` reads from `ps`. A program that crashed leaves the options, and the next program in the Pane does not get its command.
- **Reopen runs a Resume Command**, as it runs an Agent's resume command: it types the command and presses Enter. A `ps` command line stays typed only. Since [ADR 0136](0136-reopen-starts-a-panes-program-once-the-terminal-shows-its-window.md) both wait until the Terminal shows the Pane's Window.
- **The first rule that matches wins:** the Resume Command, then an Agent with a conversation, then the `ps` command line. An Agent with no conversation keeps its command line, so a Pane that only marks itself as an Agent comes back by its command line.
- **The Chat View needs a conversation.** It is offered only on an Agent Pane that names its conversation, so a program that marks itself as `claude` opens in its Terminal View.

## Considered Options

- **The command line only, for an Agent with no conversation.** Rejected as the whole answer: membr came back as `…/bun …/membr`, typed and not run, with the bun path that mise gave, and a program could not name a better start. It stays as the fallback.
- **Each Extension writes the whole Resume Command, the Launcher included.** Rejected: the resume form of each kind would live in four scripts, and a Pane from an Extension that is not updated would lose its resume.
- **Agent kinds that the config adds**, such as `membr` with a resume template. Rejected: the kinds are a closed set, and the logos, the Chat View and every exhaustive switch over them would have to learn a kind from config. It gives membr nothing that a Resume Command does not.
- **Keep a Resume Command while the Pane runs the command it ran when Muxify first saw the value.** Rejected: when Muxify does not read the Pane between a crash and the next program, it first sees the value under the next program and keeps it.

## Consequences

- A wrapper needs one line: `export MUXIFY_AGENT_LAUNCHER=<its name>`. It must pass its arguments on to the Agent.
- A program that writes a Resume Command must write its pid with it. A hook script that the program runs can take the pid of the Pane's foreground from `ps -o tpgid= -p $$`.
- A program that restarts before its hook writes the new pid comes back by its command line until the hook runs.
- A Host Server older than this change sends no Launcher and no pid, so its Panes come back as before.
- Muxify now reads the `ps` line of Agent Panes too, once each time a Pane starts another program or a program writes a new pid.
- One case stays open. When a program crashes and another program of the same name starts before Muxify reads the Pane, the crashed program's pid can still lead the cached `ps` read, so the next program can get its Resume Command until Muxify reads `ps` again.
