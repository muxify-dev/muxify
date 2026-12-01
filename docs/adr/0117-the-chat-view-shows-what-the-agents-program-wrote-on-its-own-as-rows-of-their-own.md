# The Chat View shows what the Agent's program wrote on its own as rows of their own

Decided on 2026-12-01, at Gleb's request, in the review of the Chat View's display. The phone's Chat View has the same rules.

Claude Code writes more than the user's and the model's messages to its Transcript. A slash command came out as raw XML in a user bubble. The output of a command came out as a second bubble of the user. A finished background task came out as a user bubble with the task's XML, and it opened a turn, so it took a Pending Message ([ADR-0114](0114-the-chat-view-shows-a-sent-message-at-once-as-a-pending-message.md)). A run of 30 tool calls made 30 rows.

We decide:

- **Three new Entry roles, `command`, `command_output` and `notice`.** The decoder reads the leading tag of a user record and no other part of its text: `<command-name>` or `<command-message>` is a `command` with the text `/name args`; `<bash-input>` is a `command` with the text `! cmd`; `<local-command-stdout>` and `<bash-stdout>` with `<bash-stderr>` are a `command_output`, with ANSI escapes removed; a `<task-notification>` is a `notice`. Text that names a tag in its middle stays a plain user Entry. One record is still one Entry, so no index shifts, and an empty output is an Entry that the apps draw no row for.
- **Only a command opens a turn.** Its output and a Notice open none, so they cannot take a Pending Message. A task notification with no `origin`, as an older Claude Code wrote it, is a Notice too.
- **A Notice has its own object on the wire.** `notice` has `summary` (with XML entities decoded), and `status`, `tool_uses` and `duration_ms` when the task's usage has them. The Entry's text is the task's result.
- **The wire stays at version 2.** The change only adds. A phone that does not know a role draws no row for it.
- **A command is the user's mono bubble. Its output is dim text under it**, closed after 3 lines, and a click opens it. A Notice is one line: ✓, ✗ or • for the status, the summary, and "33 tools · 9 min". A click opens its result.
- **A Tool group is made in one pure pass over the rows.** Each run of two or more tool rows, with no other row between them, is one group. A thread row ends a run. A single tool row stays a tool row. The group's key is `group <index of its first tool row>`, so it stays while the run grows. The header says "Used N tools", with the names of the tools in order of first use, or "Used N tools, now using X" while the last call has no result. A second pure function lists the rows with the members of the open groups, so the list has one rule for what it shows.
- **The Chat View keeps each group open or closed for the conversation**, closed by default, and keeps it as the run grows. An open group shows its tool rows as they are, indented, and each opens on its own.

## Considered Options

- **Decode on the phone and the desktop each.** Rejected: two decoders would drift, and the Host already reads the Transcript.
- **A `meta` on the Entry in place of new roles.** Rejected: a role makes an old phone draw no row, where a `meta` it does not know would draw the XML as a user bubble.
- **Drop the Harness Entries.** Rejected: the user wants to see that a command ran and that a task finished.
- **Fold only the tool calls that finished.** Rejected: the group would split and join as calls finish. The running call is part of the group, and the header says so.

## Consequences

- The `--info` roles of the CLI list the three new roles, and its note on hidden Entries says "tool and harness" when both kinds are hidden.
- A phone from before this change draws no row for a command, an output or a Notice.
