# A setting says which view an Agent's Pane opens in, and the switch is always there

> Changes the point "Every Pane where an Agent runs opens in the Chat View" of [ADR-0111](0111-the-chat-view-is-a-per-window-view-in-the-terminals-place.md).

> **Changed by [ADR-0129](0129-an-agents-pane-opens-in-the-chat-view-from-the-hosts-agent-phase.md):** a Pane offers the Chat View from its Agent Phase, which the Host reads from the Pane's processes, not when the Extension has reported. A Pane whose built-in Agent's program starts offers it at once.

> **Changed on 2026-12-26:** the Header has no icon for the switch. Each Pane has its own at its top right, and the View menu item and `toggle_chat_view` stay.

Decided on 2026-12-01, at Gleb's request. The phone made the same choice in its ADR 0049.

The Chat View is in development. Until now, `chat_view.enabled` turned the whole Chat View on or off: off, no Pane offered it, so the Header icon, the View menu item and the `toggle_chat_view` keybind were not there. Gleb wants to try the Chat View on any Agent's Pane while Agents still open in the terminal, and to make the Chat View the start view when he is ready.

- **`chat_view.open_agents` says which view an Agent's Pane opens in.** It is off by default. On, every Pane where an Agent runs opens in the Chat View. Off, it opens in the Terminal View.
- **The switch is always there.** For every Pane where an Agent runs and the Environment can read the conversation, the Header icon, the View menu item and `toggle_chat_view` switch the view, with the setting on or off. A Pane where no Agent runs has only its Terminal View.
- **Every kind of Agent offers it.** The Conversation Feed reads the Transcripts of Claude Code, Codex, Pi and OpenCode, so the Chat View is not limited to the first two. Approvals still come only from Claude Code and Codex.
- **The user's switch for a Pane wins over the setting**, and stays in memory, as before.
- **A Config from before keeps its choice.** The old `chat_view.enabled` key reads as `chat_view.open_agents`, with no problem reported.

## Considered Options

- **Keep one setting that turns the Chat View on or off.** Rejected: to try the Chat View on one Pane, the user had to make it the view of every Agent.
- **Two settings: one to offer the Chat View, one for the start view.** Rejected: the switch costs nothing when the user does not use it, so there is nothing to turn off.

## Consequences

- With the setting off, the Chat View shows only after a switch. Until then, no Chat View holds the Pane's Approvals, so they show in the terminal.
- The View menu and Keyboard Shortcuts always list the Chat View's switch.
