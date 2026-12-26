> **Changed by [ADR-0115](0115-a-setting-says-which-view-an-agents-pane-opens-in-and-the-switch-is-always-there.md):** an Agent's Pane opens in the Chat View only when `chat_view.open_agents` is on, and the switch is there for every Agent's Pane, with the setting on or off.

> **Update 2026-12-25:** the Chat View is per Pane, and it takes the place of its own Pane only. The first paragraph below held while the app did not know where tmux draws each Pane. Now the app reads that from tmux and draws each Chat View over its Pane's part of the Terminal. Two Agents beside each other show two Chat Views, and a shell beside an Agent stays visible and takes its own keys. Each Pane has its own Chat View, which keeps its state until the Pane is gone, also when the Pane moves to another Window. The active Pane's Chat View takes the keys. A click in a Pane that is not active selects it, also with tmux's `mouse off`, because a key must not reach the program under a Chat View. A Zoomed Pane shows alone. While the places of the Panes are not known, the active Pane's Chat View covers the whole terminal area. After a resize, the Chat Views first keep their old places, for at most one second after the last change of size, because tmux lays the Window out a moment later. A Chat View that overlaps the active Pane, as with a floating Pane, does not show, because it would cover the Pane that takes the keys. An open Approval of a Chat View that goes off the screen goes back to its Pane's terminal. A look at the Terminal reads the Agents of the Panes in their Terminal View only.

# The Chat View takes the place of its own Pane

Decided on 2026-11-28, before the build, in the Chat View proposal.

The Mac app has one terminal surface per App Window, and tmux draws every Pane in it. So a single Pane cannot be drawn as a chat in its own place. The Chat View takes the place of the whole terminal area and shows the active Pane's conversation, and it follows the active Pane when it changes. This is how the Git View works now: it is per Window and in the terminal's place, with its own Focus and state. The phone uses the same model, "this Pane as a chat or as a terminal", so the user learns it once.

Every Pane where an Agent runs opens in the Chat View, and the app keeps the user's switch per Pane. A Local Environment runs the Chat Adapters in the app. A Remote App Window uses the Conversation Feed of [ADR-0109](0109-the-host-server-reads-each-agent-through-a-chat-adapter-and-sends-a-conversation-feed.md), as the phone does, and answers Approvals the same way.

## Considered Options

- **The Chat View in the side panel, beside the terminal.** It shows chat and terminal at once. Rejected: it is a second model from the phone's, and the side panel already holds the Browser.
- **Mobile first, and the protocol only on the desktop.** Rejected: the desktop pattern already exists, in the Git View.
