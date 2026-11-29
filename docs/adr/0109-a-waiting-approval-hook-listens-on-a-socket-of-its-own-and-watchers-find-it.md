# A waiting Approval hook listens on a socket of its own, and the watchers find it

Decided on 2026-11-29, before the build. A throwaway prototype checked each point below, with stub processes and no Agent or tmux server.

[ADR-0107](0107-the-chat-view-answers-an-approval-through-the-permissionrequest-hook-while-it-shows-the-pane.md) lets the Extension's `PermissionRequest` hook hold an Approval while a Chat View shows the Pane. The hook must learn if any Chat View shows its conversation now, send the Approval to each watcher, take the first answer, and stop when the last watcher goes. A watcher is a process that serves Chat Views or Terminal Views: the Mac app for its Local Environment, or one Host Server. On a Mac Host with Muxify.app, both kinds run on one machine. A Codex hook can run in the Codex daemon, whose `TMUX` and `TMUX_PANE` can belong to another Pane or another tmux server.

We decide that the hook owns the Approval. It runs `muxify agent approval`, a new Host CLI verb, which listens on a Unix socket in an account-wide folder. Each watcher finds the socket through a folder event and connects to it. The hook keeps the Approval, its watchers and its first answer in its own memory, and it ends with its Approval. Nothing else holds that state.

- **The folders.** Both are under `$HOME/.local/state/muxify`, as the Codex reports are ([ADR-0004](0004-agents-report-status-through-pane-options.md)). Neither the hook nor the watchers read `TMUX` or `TMUX_PANE`.
  - `approvals/<tag>.<approval id>` is the hook's socket. The tag is the first 8 hex digits of the SHA-256 of the conversation id, and the Approval id has 8 hex digits. The name stays short, because macOS refuses a socket path of 104 bytes or more. With this name, `$HOME` can have up to 55 bytes.
  - `watching/<conversation id>.<watcher pid>.<token>` is a presence file. The token is 8 random hex digits for each watcher, because one process can have two watchers, and a `flock` of one file conflicts between them. A watcher makes one file for each conversation that it has a `watch: true` subscription for, and it holds an exclusive `flock` on the file while the watch lasts. It makes the file under a hidden name, locks it, and then renames it, so a hook never sees the name without the lock. The kernel releases the lock when the watcher ends, also after SIGKILL, so a reused pid cannot look like a live watcher.
- **Not watched: return at once.** The hook reads `watching/` and tries a shared `flock` on each file of its conversation. When no file is locked, the hook returns with no decision and makes no socket. It also removes each file that it could lock, because its watcher is gone. Before it removes a file, it checks that the name still points to the file that it locked. In the prototype, this path took 3.2 ms for the stub binary alone, and 12.4 ms through the `sh` hook that runs it (median of 200 runs). The launch of today's 14 MB `muxify` binary costs 8.6 ms, about 5 ms more than the stub. So we expect about 18 ms for the real chain, below the 50 ms limit.
- **Watched: offer and wait.** The hook makes its socket and waits. Each watcher watches `approvals/` with `FolderWatcher`. When a socket name has the tag of a conversation that the watcher shows, the watcher connects. The hook writes the offer first, and the watcher compares the conversation id in it, because two conversations can have one tag. The watcher maps the conversation id to its Pane through its own snapshot, the `CodexReports` join for Codex. A watcher that starts later scans the folder when it starts and when a subscription changes. It found the Approval in 5 ms in the prototype.
- **Watch and list.** Each watcher has one connection to each Approval of a conversation that it shows. It sends `watch` while a Chat View of the Pane is open, and `list` while only Terminal Views show it. Only `watch` connections hold the hook. A `list` connection gets the offer, so each Terminal View can show "Approval open in the Chat View · Answer here".
- **Stop when nobody watches.** The hook returns with no decision when its last `watch` connection ends or changes to `list`. A watcher that closes its last Chat View, exits or is killed ends its connection, and the kernel closes a dead watcher's socket at once. In the prototype, the hook returned 1.1 ms after a SIGKILL of its only watcher. When no presence connects within 1 s of the start, the hook also returns. This covers a watcher that died after the check, and a watcher that cannot map the conversation to a Pane. When the hook returns with no decision for any of these reasons, or because a client picked an option that hands the Approval to the terminal, it sends `{"closed": "terminal"}`, and each watcher sends `approval_closed by: terminal`: the terminal has the Approval now. The contract gets no new `by` value.
- **The first answer wins in the hook.** The hook takes the first `answer` line on any connection, from a `watch` or a `list` connection. The hook writes the answer's Request id to the Request ledger, in `applied_requests` ([ADR-0083](0083-a-request-id-makes-a-host-cli-write-apply-one-time.md)), before it replies. It then replies to that watcher, sends `closed` to every other connection, prints the decision and exits. A watcher whose answer came too late refuses its client with `answered`. The other refusals are `stale`, when the Approval closed another way, and `unknown`, when the watcher has no such Approval. In the prototype, the time from a watcher's answer to the hook's exit was 3.3 ms at p50 and 4.4 ms at p95 over 50 runs.
- **A resend after a reconnect.** A Host Server reads the Request ledger first for each `answer` with a Request id, as it does for every Request ([ADR-0093](0093-a-host-server-request-with-a-request-id-may-be-sent-again.md)). A resend that reaches a new Host Server after the hook exited finds the row and gets the first result. A resend that reaches a live hook gets the first result from it. The hook decides once, and it is the only writer of the row, so the record lives where the first answer is decided.
- **The hook decides no vendor format.** The offer carries the hook's payload as the Agent sent it. The watcher's Chat Adapter turns it into the `approval` item of the Conversation Feed. The answer carries the Agent's decision JSON, which the Chat Adapter builds, or no decision. The hook prints the decision as it got it.
- **Terminal first, Claude Code.** A watcher's Chat Adapter sees the tool result in the Transcript and sends `close {by: terminal}`. The hook sends `closed` to every connection and returns with no decision. Each watcher sends `approval_closed by: terminal` to its clients.
- **Timeout and interrupt.** The installer passes the hook its timeout with `--timeout`, the value in the Agent's hook config. The offer carries the deadline. The hook ends itself 1 s before the deadline and sends `closed {by: timeout}`. On SIGTERM it sends `timeout` when the deadline is near, and `interrupt` at other times. The hook also ends in the same way when a process in its line of parents ends, because then nobody can read its decision. A kill of only the `sh` that runs it, or of the Agent, does not end the `muxify` child. The hook checks its line of parents 4 times each second. When the hook is killed, its connections end with no `closed` line. Each watcher then sends `timeout` when the deadline is near, and `interrupt` at other times, for Codex's kill at its timeout or after Esc. In the prototype, each watcher saw the end within 1 ms of a SIGKILL. A watcher that cannot connect to a socket removes it, as Host Servers do with dead sockets ([ADR-0091](0091-host-programs-reach-the-mac-through-a-socket-of-their-own-server.md)).
- **The hook needs the `muxify` binary.** The Extension's `sh` hook runs `muxify agent approval` from `$PATH`, from `~/.local/bin`, or else from the binary inside `Muxify.app` (`Contents/Resources/bin/muxify`). When it finds no binary, it returns with no decision. A failure to make the folder or the socket also returns with no decision. Each failure gives the Approval back to the terminal.

## The socket protocol

The protocol is newline JSON, and the connection stays open until the Approval closes. It is local to one machine, so it is not part of the Host Server protocol and needs no capability ([ADR-0086](0086-the-mac-app-and-the-host-server-agree-on-a-protocol-and-capabilities-never-on-a-build.md)). A Host Server can run while the install chain puts a newer binary in place, so the offer has a version `v`. A watcher ignores an offer with a version it does not know, and the hook then returns at its 1 s join limit.

```
hook → watcher   {"offer": {"v": 1, "id", "agent": "claude"|"codex", "conversation", "payload", "deadline"}}
                 {"answered": {"request"}}                 // to the watcher whose answer won
                 {"closed": "chat"|"terminal"|"timeout"|"interrupt"}
watcher → hook   {"op": "watch"}  {"op": "list"}
                 {"op": "answer", "request"?, "decision"?}  // no decision: back to the terminal
                 {"op": "close", "by": "terminal"}
hook → Agent     the decision JSON on standard output, or nothing
```

Each process owns one part:

| State | Owner |
|---|---|
| The Approval, its connections, the watch count, the first answer | the hook |
| The Request ledger row of the winning answer | the hook writes it, each Host Server reads it |
| A presence file and its lock | the watcher that watches the conversation |
| The map from conversation to Pane, the `approval` item, `approval_closed` | the watcher's Chat Adapter |
| The removal of dead sockets and of presence files with no lock | each watcher, and each hook |

## What this settles in the Conversation Feed contract

- **"Watched" is the subscription's `watch`.** A Host Server holds a presence file for each conversation that it has a `watch: true` subscription for. It connects to that conversation's Approvals with `watch`.
- **A Terminal View learns of a held Approval from its `watch: false` subscription.** The Host Server connects with `list`, and puts the Approval in `head.approvals` and in an `approval` item.
- **The `answer` Request ledger is the Request ledger of ADR-0083.** The hook writes the row, and each Host Server reads it.

## Considered Options

- **The watchers listen, and the hook connects to each.** "Watched now" is a direct question, with no presence files. Rejected: the hook must scan the folder again on a timer to find a watcher that starts later, and a watcher that only lists must still hold a connection.
- **The state database.** The hook adds a row and waits for its answer, and each watcher answers with a conditional update. Rejected: the hook polls, the conditional update breaks the rule that the last write wins ([ADR-0080](0080-writes-take-no-lock-and-the-last-write-to-a-field-wins.md)), and a crashed watcher holds a Codex terminal until its heartbeat expires.
- **Pane options as the bus.** Rejected: a Codex hook in the daemon does not know its tmux server or Pane, and first-answer-wins on options is a race of read, change and write.
- **Only `@muxify_browser_socket`.** Rejected: the option names one Host Server ([ADR-0091](0091-host-programs-reach-the-mac-through-a-socket-of-their-own-server.md)), so the phone's Host Server never gets the Approval.
- **Presence files that the hook checks by pid.** Rejected: a reused pid looks like a live watcher. A held `flock` has no such case.
- **The Request id record beside the socket, in a file that the hook writes.** It works, and the prototype used it as the stand-in for the ledger row. Rejected: it is a second ledger with its own clean-up, and ADR-0093 already sends every Request id to the Request ledger.

## Consequences

- The Host Server protocol gets no new message for the rendezvous. The `approvals` capability of the contract covers what clients see.
- A silent drop of a phone's Connection holds a Codex Approval until the Host Server's 45 s silence timeout ([ADR-0088](0088-the-host-clis-server-lives-on-a-channel-of-the-attachments-ssh-master.md)). For that time, the Codex terminal shows "Running hooks". A clean close, an exit or a kill of the Host Server ends the watch at once.
- A Chat View that opens just after a hook's check does not get that Approval. The terminal keeps it, as it does today.
- When `$HOME` has more than 55 bytes, or the home folder cannot hold a socket or a lock, as on some network homes, the Chat View gets no Approvals. The terminal works as today.
- On a Mac without the Command Line Tool, the hook runs the binary inside `Muxify.app`, so the Chat View of a Local Environment still answers Approvals.
- When a kill comes after the ledger write and before the print, the ledger says that the answer won, but the Agent got no decision. The watchers then send `approval_closed`, so the clients still drop the Approval.
- A crash leaves presence files and sockets on disk, but no process. The next hook or watcher removes them.
