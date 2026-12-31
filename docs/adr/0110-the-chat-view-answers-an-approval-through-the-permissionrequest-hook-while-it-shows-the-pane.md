# The Chat View answers an Approval through the PermissionRequest hook, while it shows the Pane

Decided on 2026-11-28, before the build, in the Chat View proposal. A spike ran Claude Code 2.1.332 and Codex 0.170.0 with test hooks to check each point below.

The Chat View must answer an Approval, and the Extensions already install hooks. Of the ways to answer, only the hooks are documented and stable for both Agents. Claude Code's channel relay is a research preview, the Codex app-server is experimental, and keys sent into the Pane are not atomic. So the Extension's `PermissionRequest` hook sends the Approval to the Host Server and waits for the answer. It waits **only while a Chat View shows the Pane**. When no Chat View shows the Pane, the hook returns at once with no decision, and the terminal works as it did before.

- **Only `PermissionRequest` waits, never `PreToolUse`.** In Claude Code, a `PreToolUse` hook that waits hides the question in the terminal. `PermissionRequest` fires for tools, for `AskUserQuestion` and for `ExitPlanMode`.
- **Claude Code:** the terminal dialog stays on screen while the hook waits, so the first answer wins and the Approval's `terminal` is `live`. `allow` and `deny` with a message work. A question is answered with `allow` and `updatedInput` that adds `answers`. **A hook cannot approve a plan**: Claude Code ignored `allow` three ways. So a plan shows "Change the plan…", which sends `deny` with the user's text, and "Approve in Terminal".
- **Claude Code, terminal first:** a terminal answer does not stop the hook, and the hook gets no word of it. The Adapter sees the tool result, sends `approval_closed` with `by: "terminal"`, and makes the hook return.
- **Codex:** while the hook waits, the terminal shows "Running hooks" and no dialog, so `terminal` is `blocked`. Esc there ends the whole turn. Every Terminal View of that Pane, on the Mac or on the phone, shows "Approval open in the Chat View · Answer here". "Answer here" and "Answer in Terminal" make the hook return with no decision, and the dialog shows within about 1 s. `allow` and `deny` work.
- **Codex under Auto-review: the hook does not wait** (2026-12-31). Codex asks its own reviewer once the hook gives no decision, so a card would ask the user for nothing. The hook returns at once and the Agent stays working (ADR 0004).
- **A blocked Agent with no card** gets 2 s for its card. Then the input says "The Approval is in the terminal · Answer in Terminal", which opens the Terminal View (2026-12-31).
- **Codex questions are read-only.** `request_user_input_async` fires only `PreToolUse`, and a hook cannot answer it (`unknown field answers`). The Chat View shows the question with "Answer in Terminal", and its hook does not wait.
- **The hook stops waiting when nobody watches.** When the last Chat View of the Pane closes, or its Connection drops, the hook returns with no decision.
- **The Pane comes from the conversation id.** A Codex hook that runs in the Codex daemon gets the daemon's `TMUX_PANE`, not the Pane of the TUI. So the Host Server finds the Pane from `session_id`, as the Codex Status report already does. Neither Agent puts the call id in the `PermissionRequest` payload. The Adapter takes it from the Claude Code `PreToolUse` that fires just before, or matches the Codex `session_id`, `turn_id` and command.
- **The hook timeout goes up.** The installer gives each hook 5 s now. The waiting hook's timeout is the longest time a Chat View can hold an Approval. After it, the terminal dialog works on both Agents.

## Considered Options

- **Claude Code's channel relay and the Codex app-server.** Both terminals stay live, and the first answer wins. Rejected for now: both are preview or experimental, and the relay covers tool permissions only.
- **Keys into the Pane.** Works with every TUI and no Extension change. Rejected: a key can land on the next prompt. For the same reason, "Approve" for a plan is not sent by keys.
- **Codex Approvals read-only.** Rejected: allow, deny and no decision all worked in the spike, and the block lasts only while a Chat View shows the Pane.
