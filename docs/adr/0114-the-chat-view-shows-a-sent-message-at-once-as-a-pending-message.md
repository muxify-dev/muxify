# The Chat View shows a sent message at once, as a Pending Message

> Changes the point "The chat shows only what the Agent got" of [ADR-0113](0113-the-chat-view-sends-typed-text-to-the-agent-as-a-paste-into-its-pane.md).

Decided on 2026-12-01, at Gleb's request. The phone's Chat View has the same rule.

After a Send, the input cleared, and the message showed again only when the Agent wrote it to its Transcript. While the Agent worked, that took a full turn, or it did not occur. Claude Code queues a prompt that the user sends while it works. When it gives the prompt to the model during the turn, it writes the prompt only as a `queued_command` attachment, and the decoder read only user records. Gleb asked to see his message in the chat at once.

We decide:

- **A Pending Message at the end of the chat.** The text that the user sent shows at once, after the rows of the Entries, as the user's bubble, dimmed. One line under it tells what became of it: "Sending…" while the paste or its Enter is on its way, then "Sent · waiting for <Agent>" when both reached the Pane. It shows in the Pane's own chat only, not in a sub-agent's.
- **A send that fails shows no Pending Message.** The text stays in the input with the reason, as before, so it is in one place only. This includes "Enter not sent".
- **The Entry of the message's turn takes its place.** Each user Entry that opens a turn after the last turn that the view held at the send takes the oldest Pending Message. The rule does not compare the text, because an Agent can change it, as Claude Code does with a path to an image. A user Entry that opens no turn, such as a task notification, takes none. A new conversation of the Pane, as after `/clear`, or an Agent that ended takes them all. A message sent before the Agent had a conversation belongs to the first one that comes.
- **No time limit.** A queued message can wait a full turn. A message that the Agent never writes, such as one that a dialog in the terminal took, stays until the next turn takes it.
- **In memory, for each Pane.** The App Window keeps the Pending Messages of each Pane while it lives, also for the Panes it left. They do not survive a quit.
- **The decoder reads a queued prompt.** A Claude Code `queued_command` attachment whose `commandMode` is `prompt`, and whose origin is a person or is not written, is a user Entry that opens a turn. Queued text that no person sent, such as a task notification or a sub-agent's hand-back, gives no Entry.

## Considered Options

- **Keep the chat to what the Agent got**, as ADR-0113 decided. Rejected at Gleb's request: the message went out of sight for a full turn, and a message queued during a turn never showed.
- **Match a Pending Message by its text.** Rejected: the Agent can change the text, and the same text sent twice takes the wrong one.
- **Keep a failed send as a "Not sent" bubble.** Rejected: the text then shows twice, in the bubble and in the input.
- **Take a Pending Message away after a time.** Rejected: a queued message can wait longer than any time limit, and its row would go while it is still on its way.

## Consequences

- The chat can show a message that the Agent did not get, until the next turn takes it.
- The Entries of a Claude Code Transcript that has queued prompts get new indexes after the first one. A Transcript without them keeps its indexes.
- A Host Server from before this change does not read a queued prompt. The Pending Message then stays until the next turn that the Host sends.
