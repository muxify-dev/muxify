---
status: accepted
---

# Reopen starts a Pane's program once the Terminal shows its Window

Decided on 2026-12-07, at Ivan's request.

Reopen made each Session detached and typed the Agent's resume command or the Resume Command into the new shells at once ([ADR 0116](0116-the-pane-says-how-reopen-starts-its-program-again.md)). Reopen at launch does this for every Dormant Topic, so twenty Claude Code instances started in Windows that no Client showed. In those Panes a click on a link did nothing, and ⌘-click did nothing either. A Claude Code that the user started again by hand in the same Pane opened links on a click.

Claude Code asks once, at its start, which terminal shows it. Inside tmux the terminal's version reply is tmux's own, so Claude Code reads `#{client_termtype}` with `tmux display-message`. With no Client in the Window the answer is empty, Claude Code does not know that Ghostty shows it, and it opens a link only on a ⌃-click or a ⌥-click. It does not ask again when a Client comes. Other programs can ask tmux about their Client at start too.

## Decision

- **The start waits on its Pane.** For an Agent with a conversation and for a Resume Command, Reopen sets the Pane option `@muxify_pending_start` in place of typing the command. Its value is the built-in Agent that the command starts, or `-`, then the command, such as `claude claude-personal --resume 'abc'`. A command line that Reopen only types, with no Enter, is typed at once as before.
- **The Agent Start is recorded when the command is typed.** `@muxify_agent_starting` ([ADR 0129](0129-an-agents-pane-opens-in-the-chat-view-from-the-hosts-agent-phase.md)) counts for 15 seconds, so Reopen no longer writes it. `start_pending` writes it with the time of the typing, in the same tmux command, before the keys. The kind comes from the waiting value, so an Agent that a Launcher starts is recorded too.
- **The App Window types it when its Terminal shows the Window.** On each read, the App Window types the waiting start of every Pane in the Window that its own Client shows, with Enter (`start_pending`). The same tmux command clears the option, so the start runs once. The App Window also notes each Pane that it is starting until tmux answers, so a read in between does not type it twice.
- **A Remote Environment works the same way.** The Pane's `pending_start` goes over the wire, and the Host Server runs `start_pending`.

## Considered Options

- **Pretend a terminal for the program**, such as an environment variable that names Ghostty. Rejected: Claude Code has no such setting, and it would fix only one program.
- **A tmux hook on the Session, `client-attached` or `client-session-changed`.** Rejected: Muxify's control Clients attach too, and a hook that fires for them starts the program with no terminal again.
- **A shell loop that waits for a Client before it runs the command.** Rejected: it depends on the shell's syntax and stays in the shell's history.
- **Keep the immediate start, and let the user start the Agent again.** Rejected: the Panes that the user did not visit since launch keep a broken Agent, and nothing tells them why.

## Consequences

- After a restart an Agent runs only once the user shows its Window. Its card shows the Window with no Agent until then: the Agent's Extension has not reported it yet.
- The Colour Report before typing ([ADR 0095](0095-the-screen-in-use-writes-the-colour-report-last.md)) now goes only to Panes that get a typed command line. A start that waits is typed while the Client shows the Window, so tmux answers the colours itself.
- A Host Server older than this change types the start at once, as before. An app older than this change on a newer Host Server never types it: the option waits until a newer app shows the Window.
- When two App Windows show the same Window at once, each can send `start_pending` before tmux clears the option, and the command can be typed twice. One App Window shows a Window at a time in practice.
