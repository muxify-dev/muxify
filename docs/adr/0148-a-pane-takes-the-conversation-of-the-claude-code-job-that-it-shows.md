# A Pane takes the conversation of the Claude Code job that it shows

Decided on 2026-12-27. Gleb chose the join on the planning page (D1) and confirmed the brief.

Claude Code can run a conversation in the background. Its daemon runs that conversation, a job, in a process of its own. The process in the Pane only shows it, and can show another job a moment later. The job's hook has no `TMUX_PANE`, so it marks no Pane (ADR 0004). A Pane that runs `claude attach` had no Agent in Muxify, and a Pane whose conversation moved to the background kept the marks of the old one.

## Decision

- **The job's hook reports by job.** It writes `~/.local/state/muxify/claude/<job>.json` with the conversation, Transcript, Status and Launcher, as the Codex Extension does by conversation. It never guesses a Pane.
- **The Host joins the Pane to the job when it reads tmux.** `ClaudeJobs` compares the Pane's terminal with `ps`, and reads the job from Claude Code's own files. The snapshot then has the job's conversation and Status in the Pane, so the Chat View, the Sidebar, Reopen and the command line tool need no rule of their own.
- **Muxify writes no pane options for this.** An option would be old as soon as the user opens another job in the Pane.
- **With several jobs on show, the title decides, and else nothing does.** Claude Code's files say which jobs a terminal shows, not which terminal shows which job. One job on show is the answer. With several, the Pane's title is the name of its job, and one Pane and one job that are left belong together.
- **Until its first message, a moved job is the conversation that it was.** Claude Code writes the job's Transcript only at that message, so the job's own conversation would show as an empty chat. `state.json` names the earlier conversation in `movedFromSessionId` until then. The Pane also keeps its Status until the job reports one.
- **Claude Code's list keeps the moved conversation, and Send is off.** The conversation goes on in the background, so the Chat View stays live. A message typed into the list starts another session, so the head carries `send_off` with the reason (D3).
- **A Pane that Muxify cannot join says so.** The Chat View shows "Conversation moved. Open the terminal." and takes no message (D2). A second check does not need Claude Code's files: the Transcript has a `continued-in` record that is newer than `@muxify_agent_started`, which the Extension sets when the conversation starts in the Pane. A resumed conversation has an older record, so it stays usable.
- **The conversation comes from Claude Code's files first.** The report adds the Status when it is about the same conversation. So a Pane has its conversation also with an older Extension, with an empty Status.
- **The Pane keeps its own Launcher.** The daemon gives every job the environment of the Claude Code that started the daemon, which can be another account's wrapper. The report's Launcher counts only for a Pane without one.
- **The last inventory of a remote connection does the same join**, so Reopen after a lost link gets the same conversation.

## Considered Options

- **The hook finds the Pane and marks it.** Rejected: the hook runs in the job, does not know who shows it, and does not run when the user opens another job.
- **Read the job only from the terminal's title or screen.** Rejected: two jobs can have one name, and Claude Code cuts long names.
- **Ask the daemon over its socket.** Rejected: the socket has a secret key and a protocol without documentation, which can change more than the files.

## Consequences

- The names and keys of Claude Code's files have no documentation. The tests use files that Claude Code 2.1.358 wrote. When a later version changes them, a Pane goes back to its own marks. For a moved conversation, the second check then stops the Chat View. The Topic list and Reopen keep the old conversation until Muxify learns the new names.
- A phone app that does not know `send_off` keeps Send on while the list shows, as before.
- The user can open the list between a paste and its Enter. The Mac checks the Send rule again before Enter, but the Host can see the list up to 250 ms late.
- The installed Extension must be updated, on a Remote Environment's host too.
- A read costs one more shell script while a Pane runs Claude Code, and the publisher checks the files of the shown jobs at each tick.
- tmux does not rename the Window of an attached Pane (ADR 0146), because no hook runs in it.
