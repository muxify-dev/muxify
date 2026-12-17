# The Host sends the background shells and Monitors that run

Decided on 2026-12-17, at Gleb's request.

> Adds to [ADR-0131](0131-the-host-sends-the-list-of-every-sub-agent-and-which-of-them-run.md). The list of sub-agents and its rule stay as they are.

The Claude Code footer counts the background shells and the Monitors that run, apart from the sub-agents. The Chat View showed them nowhere. A user saw "1 sub-agent active", or nothing, while two shells and a Monitor still ran. The Host already follows each task for ADR-0131's `waits`, but it used the tasks only to decide whether a sub-agent runs.

Gleb chose to count them apart, as the footer does: "1 sub-agent · 2 shells · 1 monitor active".

## Decision

- **The Host sends the list of the tasks that run.** A Pane's feed sends the item `tasks` on open and each time the list changes. The latest list replaces the ones before. Each element is `{"id", "owner"?, "kind", "title"}`:
  - `id` is Claude Code's id of the task.
  - `owner` is the id of the sub-agent that started it (`subagents[].thread`). It is absent for a task of the Pane's Agent.
  - `kind` is `shell` or `monitor`.
  - `title` is the `description` of the call that started the task when it has one, else the call's command in a few words (`ToolSummary`).
  - The list holds only the tasks that run now, in the order they started. An element has no `running` key.
- **A task runs from its launch until one of these ends it:**
  - a task notification with a `<status>`;
  - a Monitor's `[Monitor expired` event, or its deadline: its start plus `timeoutMs`, when it is not `persistent`;
  - a `TaskStop` of the task;
  - the stop or the kill of its owner, or of a sub-agent above its owner. Claude Code ends the tasks of a stopped sub-agent with it and writes no notification. A task that started before the stop stays out when the sub-agent wakes, and a task that it starts after the stop shows;
  - Claude Code's output file of the task ending with `[killed]` or `[exited with code N]` as its last non-empty line (ADR-0131).
- **The Host reads the launch from two records.** The result of the call names the task. The title is in the call, which is an earlier record, so the decoder keeps the title of each Bash and Monitor call until its result. Newer Claude Code writes `run_in_background` as the string `"true"`, and a Bash call that Claude Code moved to the background has none, so the Host does not read that field: a result with a `backgroundTaskId` is a shell.
- **The item needs the capability `tasks`.** A client that does not declare it gets no list. The Mac declares it. Only a Pane's feed sends the item, as with `subagents`: the Pane's list has every owner. A Chat Adapter runs no Claude Code tasks and sends none. `Fixtures/Protocol/17-tasks` pins the JSON.
- **The apps only draw the list.**
  - The Status line says the count of each part that is not 0, in this order: sub-agents, shells, monitors. They are joined by " · " and followed by "active": "1 sub-agent · 2 shells · 1 monitor active". It says nothing when all three are 0.
  - The popover opens when any count is not 0. It lists the running sub-agents as before, and under each of them its tasks, one level deeper. The tasks of the Pane's Agent come first, at the top level. A task row reads "shell · <title>" or "monitor · <title>".
  - The popover closes when both lists are empty.
- **An old Host gives no count of tasks.** With no list, the Status line says what it said before.

## Considered Options

- **A: Do not show them.** Rejected: the footer shows them, and a user cannot tell why an Agent that said it was done still has work.
- **C: Show them only as the reason that a sub-agent is active.** Rejected: a task of the Pane's Agent has no sub-agent, and the user would see a sub-agent count that the footer does not show.
- **Count shells and Monitors as sub-agents.** Rejected: the footer counts them apart, and a sub-agent has a conversation that a task has not.
- **Add a `running` key and send the ended tasks.** Rejected: the apps would need a rule for how long to show an ended task. The list says what runs, and the Host is the only reader of the Transcripts.

## Consequences

- A new client with an old Host shows no tasks. An old client with a new Host gets no `tasks` item, as it did not declare the capability. There is no protocol bump.
- A Monitor of the Pane's Agent that ends at its deadline leaves the list within 5 s, with the poll that ADR-0131 has for an open task.
- A sub-agent that ended without a stop and left a shell open keeps the shell in the list until the shell's notification or its output file's end line.
