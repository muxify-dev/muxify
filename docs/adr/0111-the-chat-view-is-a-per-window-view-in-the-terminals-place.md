> **Changed by [ADR-0115](0115-a-setting-says-which-view-an-agents-pane-opens-in-and-the-switch-is-always-there.md):** an Agent's Pane opens in the Chat View only when `chat_view.open_agents` is on, and the switch is there for every Agent's Pane, with the setting on or off.

# The Chat View is a per-Window view in the Terminal's place

Decided on 2026-11-28, before the build, in the Chat View proposal.

The Mac app has one terminal surface per App Window, and tmux draws every Pane in it. So a single Pane cannot be drawn as a chat in its own place. The Chat View takes the place of the whole terminal area and shows the active Pane's conversation, and it follows the active Pane when it changes. This is how the Git View works now: it is per Window and in the terminal's place, with its own Focus and state. The phone uses the same model, "this Pane as a chat or as a terminal", so the user learns it once.

Every Pane where an Agent runs opens in the Chat View, and the app keeps the user's switch per Pane. A Local Environment runs the Chat Adapters in the app. A Remote App Window uses the Conversation Feed of [ADR-0109](0109-the-host-server-reads-each-agent-through-a-chat-adapter-and-sends-a-conversation-feed.md), as the phone does, and answers Approvals the same way.

## Considered Options

- **The Chat View in the side panel, beside the terminal.** It shows chat and terminal at once. Rejected: it is a second model from the phone's, and the side panel already holds the Browser.
- **Mobile first, and the protocol only on the desktop.** Rejected: the desktop pattern already exists, in the Git View.
