# Agents and the Chat View

An Agent is a coding agent in a Pane, such as Claude Code or Codex. The Sidebar shows Agent rows with their Status, Unread mark and Working mark. The Chat View shows an Agent Pane's conversation as rows in the Terminal's place. The user sends text from its input and answers Approvals on cards.

Suites: `chat_view` `perf_approval` `chat_view_harness` `perf_large_transcript` `agents_unread` `agent_hooks` `perf_redraw`
Guards: `Sources/Muxify/Chat/*` `Sources/Muxify/UI/Chat*` `Sources/Muxify/UI/Approval*` `Sources/Muxify/UI/AgentMarks.swift` `Sources/Muxify/UI/ReadPills.swift` `Sources/Muxify/UI/HeaderChatButton.swift` `Sources/Muxify/UI/TerminalActivityIndicator.swift` `Sources/Muxify/Workspace/ShowAgents.swift` `Sources/MuxifyCLI/AgentInvocation.swift` `Sources/MuxifyCLI/ApprovalInvocation.swift` `scripts/verify/pane_recorder.py` `scripts/verify/approval_hooks.py`

## Sub-features

- `chat-view` opens an Agent Pane in the Chat View, switches to the Terminal view, and sends text from the input (`chat_view`). The App Harness proves the keybind and the View menu item that switch the view (`AppKeysAndVisitsTests`).
- `chat-rows` shows tool calls, threads, compaction, older Entries and the new-entries pill. `ChatViewTests` proves the rows, the pill and that an append draws only the new row (`make test`); `perf_large_transcript` measures the 11 MB conversation.
- `harness-entries` shows slash commands, shell commands, Notices and Tool groups (`chat_view_harness`).
- `approvals` shows Claude Code and Codex Approvals as cards and answers the hook. `ApprovalCardViewTests` presses the card's buttons and field in a hosted window (`make test`); `perf_approval` measures the answer.
- `unread` reads, on a visit, only the Agents that the key App Window's Terminal shows (`agents_unread`, one `focus:read-visit` check). The App Harness proves the remapped keys, Mark Read, and navigation with Manual Read (`AppKeysAndVisitsTests`).
- `agent-rows` lists the Agents section by scope. Swift tests prove the scopes (`AgentsScopeTests`), the custom formats (`SidebarFormatContextTests`) and an Agent's own Chat Adapter (`ChatAdapterTests`).
- `agent-hooks` takes the Status and the held Approvals that Claude Code's and Codex's hooks send, with real Codex TUIs (`agent_hooks`).
- `working-marks` moves Working marks with no CPU in the app (a row of `perf_redraw`).

## How to get to it (user POV)

- Open an Agent Pane. It opens in the Chat View when the setting is on.
- Press the Chat View control at the Pane's top right, or use the View menu or the keybind, to switch views.
- Type in the Chat View input and press Send.
- Read the Agents section of the Sidebar.

## Driving it with the verify harness

Preconditions:

- The baseline in `README.md` holds.
- The suite writes a fake Transcript and the Agent's tmux options. It starts no real Agent.

- **Run the Chat View suite.** Run `make verify SUITE=chat_view`. It takes about 25 seconds (measured). The last lines say `all passed`.
- **Send text from the input.** Call `sandbox.act('set', 'chat-input', '<text>')`, then `sandbox.act('press', 'chat-send')`. The Agent's Pane gets the text as one paste and one Enter.
- **Answer an Approval.** Wait for `approval-card` in the rows, then press `approval-option-allow`. The hook returns the answer.
- **Keep a picture.** Call `sandbox.act('snapshot', 'chat-view', '<run dir>/chat.png')`. Assert on the dump, not on the pixels.

## Gotchas

- `perf_approval`, `perf_large_transcript` and `perf_redraw` are perf suites: `make verify` runs each alone, after every other suite. A FLAKY verdict there is a bug to find, not noise.
- `agent_hooks` takes about 43 seconds (measured), most of it to start two real Codex TUIs. Without the Codex CLI, its Codex TUI rows skip.
- `copy_selection` sends `copy:` to the first responder. Use it after a `drag` over a row to read the selected text.
