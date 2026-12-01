# The Chat View sends typed text to the Agent as a paste into its Pane

> **Changed by [ADR-0114](0114-the-chat-view-shows-a-sent-message-at-once-as-a-pending-message.md):** a sent message shows at once as a Pending Message at the end of the chat, until the Entry of its turn takes its place.

Decided on 2026-11-29, in the review of the first desktop Chat View.

The first Chat View was read-only. A key typed in it switched the Pane to the Terminal View and went to the terminal. In review, Gleb asked for the opposite: the user chats in the Chat View all the way, in a native input that has the platform's text editing, such as autocomplete on the phone. The Chat View is a compose mode that sends the user's turn to the real Agent session.

We decide:

- **An input under the list.** It is a native multi-line text view. ↩ sends, and ⇧↩ or ⌥↩ makes a new line, as in a chat. Text that is empty or only white space does not send. Each Pane keeps the text in its input while the App Window lives.
- **The text goes into the Pane as a paste, then Enter.** The App Window puts the text in a tmux buffer and pastes it into the Agent's Pane with `paste-buffer -p -r`, then sends Enter 150 ms later. `-p` brackets the paste for an Agent that asked for bracketed paste, as Claude Code and Codex do, so the Agent takes the text as one paste and a line break as a new line, not as Enter. `-r` keeps each line break a line feed. The pause stops an Agent from taking the Enter as part of the paste. The phone's Composer Send uses the same route.
- **One route for a Local and a Remote App Window.** The paste and the Enter are the `paste` and `send_keys` view commands, which the Window's link already sends: to the tmux of this Mac, or to the Host Server. So a Host needs no new request and no new capability.
- **A send keeps the link it began on.** Pane ids belong to one tmux server, so when the Window's link changes during a send, as on an Environment switch or the fall back to Sessions only, the rest of the send does not go, and the input keeps the text and says why.
- **The rule is asked again before Enter.** A dialog that opens in the pause would take the Enter as its answer. So when the rule turns Send off in the pause, or the Chat View leaves the Pane, the Enter does not go: the text is then in the Agent's prompt, and the input keeps it and says so.
- **A paste of any length.** tmux refuses a command line past about 16 KiB. The paste puts its text in the buffer in parts of at most 2048 Unicode scalars, then pastes the buffer once.
- **A paste drops control characters** but tab, line feed and carriage return. An escape in the text could end the bracketed paste early on a tmux that passes it on, such as 3.2a, and a ^C could stop the Agent. The paste steps drop them, not the input, so every paste gets the rule: the Chat View's, a file drop's and the phone Composer's.
- **The chat shows only what the Agent got.** The input adds no row of its own. The user's text shows as a row when the Agent writes it to its Transcript. The input clears when the paste and the Enter reached the Pane. When they fail, the text stays and the input says why.
- **One rule says when Send is off**, with the reason under the input: while an Approval is open ("Answer the Approval first"), while no Agent runs in the Pane, and while the feed has not said which Agent runs. Until the Chat Adapters read Approvals, the Agent's `blocked` Status stands for an open Approval: the Agent waits on a dialog in its terminal, and the text would go into that dialog. The open Approvals of the `head` already count in the rule, so the Approvals work extends the rule and adds no second one.
- **A key that types text, typed on the list, goes to the input.** The input takes Focus and the key. ↩ on the list only moves Focus, so it never sends the text by surprise. ⎋ in the input gives Focus back to the list. The Pane stays in the Chat View. ⌥⌘C still switches to the Terminal View.
- **The input is AppKit, hosted in the SwiftUI panel.** The list hands it a key event that it must take at once, with Focus and with its caret where the user left it. A SwiftUI field gets Focus a turn later and selects all of its text when it gets it, so the second key would replace the text.

## Considered Options

- **An Adapter `say` verb**, in which each Chat Adapter sends the text in its Agent's own way. Rejected: a paste into the Pane works for every Agent that has a terminal, needs no new Host request, and is the route the phone already uses. A `say` verb can come later for an Agent that has a better way in.
- **`send-keys -l` with the text, then Enter.** Rejected: an Agent that asked for bracketed paste takes each line break of unbracketed keys as Enter, so a text of several lines would send several turns.
- **One new view command that pastes and sends Enter in one tmux call.** Rejected: a Host Server from before it would not know it, so it needs a capability and a fallback to the two commands anyway.
- **Show the user's row at once, before the Agent writes it.** Rejected: the chat would show a message that the Agent might not have got, such as one that a dialog in the terminal took.
- **A typed key switches the Pane to the Terminal View**, as the read-only Chat View did. Rejected in review: the Chat View is where the user chats.

## Consequences

- The Chat View is no longer read-only. The Terminal View stays for what the input cannot do, such as a key that answers a dialog in the terminal.
- A Host Server from before this change pastes in one part and without `-r`: a text past 16 KiB fails there with the reason under the input, and a line break arrives as a carriage return. The Host runs the paste steps, so a Host Server from before the paste kept a `;` that ends a part and dropped control characters still loses that `;` and passes them on.
- If the paste reaches the Pane and the Enter does not, the text is in the Agent's prompt without Enter, and the input keeps it. A second Send pastes it again.
