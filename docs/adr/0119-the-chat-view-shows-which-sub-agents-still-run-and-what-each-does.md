# The Chat View shows which sub-agents still run and what each does

Decided on 2026-12-01, at Gleb's request, in the review of the Chat View's display ([ADR-0117](0117-the-chat-view-shows-what-the-agents-program-wrote-on-its-own-as-rows-of-their-own.md)).

> **Changed by [ADR-0131](0131-the-host-sends-the-list-of-every-sub-agent-and-which-of-them-run.md):** the Host decides which sub-agents run, at every depth, and sends the whole list as the `subagents` item. The app's copy of the rule is gone. The Host sends `thread_activity` only to a client that does not declare `subagents`. A sub-agent runs again when it writes after its Notice, and while it waits on its own background task.

A thread row said "working" only while its call had no result. A sub-agent that runs in the background gets a result at once ("Async agent launched…"), so its row looked finished while it worked, and nothing said what it did. The user asked for the bottom line to say how many are still active, and to see which.

We decide:

- **The Notice names its task.** A `notice` Entry's `notice` object gets an optional `task_id`, from the `<task-id>` of the task notification. It equals the id of the sub-agent's thread, which is the name of its `agent-<id>.meta.json`.
- **The Host sends the thread's activity.** A new Conversation Feed item `thread_activity` is `{"thread": <id>, "tools": <finished calls>, "now": {"tool", "summary"}}`, and `now` is absent when no call runs. The Host sends one for each running thread of a conversation when it opens and again each time the thread's Transcript grows, and it stops when a Notice names the thread. The latest item for a thread wins. `summary` is the one that the Tool group shows (`ToolSummary`). It needs no capability and no new protocol version, as the Entry roles of ADR-0117 needed none: a client that does not know the item drops it, and an old Host sends none.
- **One rule says which sub-agents run.** A thread runs until its call has a result that is not a background launch, or until a Notice with `task_id` equal to the thread's id comes. `SubagentRun` in `MuxifyCore` holds the rule for the Host, and `ChatSubagents.running` holds it for the rows. The Status line's count, its list and each thread row's words come from that one function, so they cannot disagree. An old Host sends no `task_id`, so a background launch then stays running; the Status line shows it and the row keeps "working".
- **A thread row says what the sub-agent does.** A running row shows "Used N tools, now using X · summary", the words of a Tool group, and "working" until the first activity comes. A row that a Notice ended shows "N tools · M min" from the Notice.
- **The Status line counts and lists.** It adds "· 3 sub-agents active" ("1 sub-agent active", nothing with none). The count covers every Entry that the view holds, also a row that is out of sight. With one or more, the line is a button, and a click opens a popover that lists each one with its kind, its title and "now using X". A pick opens that sub-agent's chat in place, as a click on its row does. With none, the line is plain text.

## Considered Options

- **Count the thread rows that the list draws.** Rejected: a row out of sight would not count, and the list and the count could differ.
- **The app reads the sub-agent's Transcript.** Rejected: the Host owns Transcripts, and the phone cannot read them. The Host already reads the thread's folder to find its threads.
- **A capability for `thread_activity`.** Rejected: a client that drops an unknown item loses only the live words, as it did for a new Entry role.

## Consequences

- The Host reads each running sub-agent's Transcript as it grows, once for all subscribers of a conversation.
- A sub-agent that ends without a Notice stays active until its call gets a result that is not a launch.
