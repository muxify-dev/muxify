# The Host sends the list of every sub-agent and which of them run

Decided on 2026-12-09, at Gleb's request.

> Supersedes in part [ADR-0119](0119-the-chat-view-shows-which-sub-agents-still-run-and-what-each-does.md): the rule of which sub-agents run, and the count of the Status line. The `thread_activity` item stays for clients that do not declare `subagents`. The thread row's words and the Status line's popover stay, and now read the Host's list.

ADR-0119 had one rule, in two copies: `SubagentRun` on the Host and `ChatSubagents.running` in the Mac app. A sub-agent stopped at the first Notice that named its thread. This was wrong in three cases that the user saw:

- **A sub-agent can wake after its Notice.** Claude Code writes a Notice each time a background sub-agent stops. When a sub-agent waits on its own background shell or Monitor, the task's notification wakes it, and it works again. A second Notice comes when it stops again.
- **A sub-agent that waits on its own background task is not done.** Its Notice came, but its shell or Monitor still runs, and the sub-agent continues when the task ends.
- **A sub-agent can start sub-agents.** The Status line counted only the sub-agents of the Pane's Agent, and the chat of a sub-agent showed no thread row for the ones it started.

The apps cannot read a Transcript, so only the Host can see these facts. The phone needs the same answer as the Mac.

## Decision

- **The Host decides which sub-agents run.** For each sub-agent, `SubagentRun.isRunning` in `MuxifyCore` is:

  ```
  running = !stopped
         && (result == nil
             || (isBackgroundLaunch(result) && (lastNotice == nil || lastOwn > lastNotice || waits)))
  ```

  - `result` is the result of the call that started the sub-agent, in its parent's Transcript.
  - `lastNotice` is the time of the latest Notice in the parent's Transcript whose `task_id` is the sub-agent's id.
  - `lastOwn` is the time of the latest user or assistant record of the sub-agent's own Transcript.
  - `waits` is true while a background shell or a Monitor that the sub-agent started has not ended. A task ends at a notification with a `<status>`, at a Monitor's `[Monitor expired` event, or at a `TaskStop`. A task also ends when Claude Code's output file of the task, `<tmp>/claude-<uid>/<project>/<session>/tasks/<task-id>.output`, has `[killed]` or `[exited with code N]` as its last non-empty line, because Claude Code writes no notification for some tasks. While a task is open, the Host reads the end of its file and makes the list again every 5 s. A Monitor that is not `persistent` also ends at its start plus `timeoutMs`, with no record. The Host makes the list again at that time.
  - A Notice with no time cannot be compared. Then only `waits` keeps the sub-agent running.
  - `stopped` is true when the sub-agent, or a sub-agent above it, was stopped or killed, and the sub-agent wrote no record after that. A parent stops a sub-agent with a `TaskStop` whose `task_id` is the sub-agent's id, and a Notice with `<status>killed</status>` says that the sub-agent was killed. Both are in the parent's Transcript. Claude Code ends the stopped sub-agent's own shells, Monitors and sub-agents with it, and writes no notification for them, so `waits` and a Notice cannot end them. A stop with no time cannot be compared, so the sub-agent stays stopped.
- **The Conversation Feed sends the whole list.** A Pane's feed sends the item `subagents` on open and each time any value in the list changes. The latest list replaces the ones before. Each element is `{"thread", "parent"?, "title", "name", "running", "tools", "now"?}`:
  - `parent` is the id of the sub-agent that started it. It is absent for a sub-agent of the Pane's Agent.
  - `name` is the `subagent_type` that the call asked for, else the Agent's name.
  - `tools` and `now` are what ADR-0119's `thread_activity` held. `now` is absent while the sub-agent thinks and when it does not run.
- **The item needs the capability `subagents`.** A client that does not declare it gets no list. The Mac declares it. `Fixtures/Protocol/16-subagents` pins the JSON.
- **The Host keeps `thread_activity` for older clients.** ADR-0086 rule 3 does not let a protocol remove a key, and the released phone app reads `thread_activity`. So the Host sends `thread_activity` to a client that does not declare `subagents`, as ADR-0119 says, until a protocol bump removes it. The Host makes these items from the same facts as the list: one item for each running sub-agent of the Pane's Agent on open, and one each time the activity of such a sub-agent changes. Thus the rule of this ADR also applies to these items. A client that declares `subagents` gets only the list. The Mac app declares `subagents` and does not read `thread_activity`.
- **A Chat Adapter still sends `thread_activity` lines** (ADR-0120). The Host folds them into the list of the Adapter's conversation. It sends each line as it came to a client that does not declare `subagents`.
- **One Host owner follows every sub-agent.** `SubagentLedger` belongs to the tail of the Pane's Transcript. It follows the own Transcript of each sub-agent at every depth, and reads only the bytes after its last read. For each Transcript it keeps only the facts of the rule and the activity (`TranscriptFacts`), not the Entries: one session had 45 MB of sub-agent Transcripts, against 7 MB for the Pane. It reads the sub-agents after the tail sends the Pane's Entries, so a long first read does not delay the chat.
- **Claude Code keeps every sub-agent of a session in one folder.** `<session>/subagents/` holds `agent-<id>.jsonl` and `agent-<id>.meta.json` for every depth. A nested one's meta has `parentAgentId`. The Host finds a sub-agent's thread rows in the same folder when it follows a sub-agent's own Transcript, so the chat of a sub-agent shows the thread rows of the ones it started.
- **The apps only draw the list.** The Mac app has no rule of its own:
  - The Status line counts the elements with `running` at every depth.
  - Its popover shows each running sub-agent under its parent. A parent that does not run shows dimmed when a running one is under it.
  - A thread row says "working" or what the sub-agent uses when the list says it runs, else the usage of its Notice.
  - In a sub-agent's chat, the rows read the Pane's list. That list has every depth, and the Pane's subscription stays open under the sub-agent's chat. The Host sends no list on a sub-agent's feed.
- **A nested sub-agent's chat opens with the Pane's conversation as its parent.** The Host finds every sub-agent of a session from the session's Transcript.
- **An old Host gives no count.** With no list, the Mac shows no count and no running row. It has no rule to fall back on.

## Considered Options

- **Keep the rule in each app.** Rejected: the apps cannot read a sub-agent's own Transcript, so they cannot know that it woke or that it waits.
- **Send a list on each thread's feed too.** Rejected: the Pane's list already has every depth, and the Pane's subscription is open under every sub-agent's chat. A second list could only disagree with it.
- **Keep the Entries of each sub-agent on the Host.** Rejected: the rule needs only some times and some task ids, and the Entries cost memory for each finished sub-agent.
- **Send `thread_activity` beside the list to every client.** Rejected: two items would say how one sub-agent stands, and a client could show both. Each client gets one of the two.
- **Remove `thread_activity` now.** Rejected: ADR-0086 rule 3 does not let a protocol remove a key, and each phone app in use would stop showing what its sub-agents do.

## Consequences

- A new client with an old Host shows no count, as the decision says. An old client with a new Host gets `thread_activity` as before. There is no protocol bump. The bump that removes `thread_activity` also removes this second form.
- The first read of a session reads every sub-agent Transcript once. On a session with 34 sub-agents and 45 MB of their Transcripts, that read takes about 1 s after the Pane's Entries show. Then a look at unchanged files costs about 3 ms.
- A sub-agent that the parent's Transcript does not show yet, because its meta file came first, is not in the list until its call is written.
- Codex sub-agents of the Pane's Agent go through the same list. Codex's own limit keeps them at one depth.
