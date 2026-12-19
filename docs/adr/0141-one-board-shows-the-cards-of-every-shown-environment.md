# One Board shows the cards of every shown Environment

Decided on 2026-12-19, at Gleb's request.

> Follows [ADR-0140](0140-the-mac-declares-sort-keys-and-sorts-a-hosts-cards-by-the-keys-in-its-events.md) and adds to [ADR-0089](0089-the-mac-app-reaches-every-environment-through-one-environmentlink.md). Step 3 of one Board of the Topics of several Hosts on the Mac. The phone's one list (its ADR 0082) has the same rules.

The Mac shows one Board for one Environment. The user wants the Topics of Local and of each Host in one list, as the phone has. Every Host keeps its cards in the one scale of the Sort key (ADR-0138), and the Mac now gets the keys (ADR-0140), so the cards of two Hosts can go in one order.

## Decision

- **A store has a list of Shown Environments.** The App Window's own Environment keeps its link, its rows and its Location as today. Each other shown Environment is a `ShownEnvironment`: the store holds its link and the Topics, Windows and Agents that the link sends. The link has no Client marker and no attach, so it only reads and sends moves.
- **The merge is a MuxifyCore function, `OneBoard`.** It takes each Environment's cards cut at its own Bench line, and gives one list. The Pinned cards come first, then the cards above each Environment's own line, then the Bench. In each group the cards sort by their Sort key, then by the rank of the Environment (Local first, then the Hosts in the order of the Config), then by card id. A Host that does not send keys (an older Host) has no place in the scale, so its cards are one block at the end of each group, in that Host's own order.
- **The Board's list has a new item, `environmentCard`.** It is a card of another shown Environment. Its id is the card's id and the Environment's name, because a card id is unique only on its Host. The App Window's own cards stay `card` rows, so every Action on them works as before.
- **Each card names its Environment while more than one is shown.** A Host's card shows the Host's name in grey at the start of its details line. A Local card shows no name. VoiceOver reads ", on <Environment>" after the title of every card, Local too.
- **With one Environment shown, the Board is built by the code path of today.** Nothing that a user can see changes until an Environment can be shown.
- **Until the Environment menu can show an Environment, only tests call `show(_:link:)`.** A Host link that is not the App Window's own cannot work yet, because the attach of the App Window makes the SSH master. A defaults key would show a dead Environment, so there is no key and no debug path. The step that adds the menu item calls `show`.
- **Move Up and Move Down step over the cards of every Environment.** A card of an Environment that sends keys gets `put_card` at a new key between the two keyed cards it goes between, in its group, and the request goes to the card's own Environment. The key never goes past the card's own Bench line: where no key fits on its side, the step crosses the line as Bench or Unbench, as from the last card above the line today. A key longer than `SortKey.longestPut` disables the step. A card of a Host without keys moves among its own Host's cards with `move_card`, as the phone does.
- **A press on another Environment's card goes to that Environment's App Window**, until the Location can be on another Environment.
- **Each Shown Environment keeps its Host state**, a `HostState`: connecting, live, unreachable, or Sessions-only with its `HostServerUnavailable`. `ShownEnvironment` sets it from its link, as the App Window's own store reads its link: the first read or a Try Again is connecting, a good read or a `topics` event is live, a failed read or an `unreachable` event is unreachable (a read that finds the link not ready changes nothing), and `serverUnavailable`, or a third `serverStopped` in 60 s, is Sessions-only. The first two stops start the Host Server again. A Sessions-only Environment drops its cards. The App Window's own state comes from its attachment: Local is always live.
- **A card shows its Environment's state.** `CardEnvironment` carries the state, so every card of the one Board reads it in one place. A card of an Environment that is not live is dimmed; ⚠ goes before the Host's name while the state warns (unreachable, Sessions-only); VoiceOver reads the state after the Environment. A card of another Environment that is not live has Try Again in its menu: it reads that Environment again, and starts its Host Server again after a Sessions-only fall back. The App Window's own cards have no Try Again: its attachment reconnects as before.
- **While more than one Environment is shown, the header's Environment badge is a status button.** Its label shows how many Environments are shown, and the count of those that are not live, after ⚠ when one warns or after a spinner while one connects. A connect counts only after 0.5 s, so a quick one shows nothing. Its menu lists each shown Environment in the order of the Environment menu, with the state's words and Try Again, above the Environments to open. With one Environment shown, the badge is as before.

- **The one Board holds the order of the other shown Environments while the user reads it** (step 4). While the modifiers of a card key are down (⌃ with the default keys), while the Sidebar peek is open, and from the press of a drag to the end of its glide, the store keeps each other shown Environment's contents as they were when the hold began, and the Board shows `TopicContents.holdingOrder(of:)`: the held cards, with their held keys, Pins, Settles and Bench line, and everything else, such as a title, from the live contents. A card that came on the Host waits, and a card that left stays, until the hold ends. Why: while ⌃ is held the user reads a Hint such as ⌃3; a remote card that comes in above shifts every Hint below it, and the key would go to another card. A request that this Mac sends to an Environment ends the hold of that Environment's order, so a change made on this Mac applies at once. The App Window's own Environment is not held: its rows drive every Action and the Location, and most of its changes are this Mac's.

## Alternatives

- **Hold the whole Board in its order on the screen.** Rejected: the own rows drive every Action, so an Action on a held row could act on a card that is no longer there. Only the other Environments' cards are read-only on the Board.

- **One row type qualified by the Environment everywhere** (`TopicGroupID` with an Environment). Rejected for now: every Action, the Location and the selection would change at once. The step that lets the Location be on another Environment makes that change.
- **Each Host's cards as a section of their own.** Rejected: the user wants one order, as on the phone.

## Consequences

- Hints, ⌃N, the Sidebar rail and drag still reach only the App Window's own cards. A card of another Environment is a fixed slot for a drag.
- Each shown Environment costs one more link and its subscription.
- When the order hold ends, what came meanwhile applies at once, and the cards above the Location's card can move it on the screen.
- The status button lists only the shown Environments. The show switch of each Environment, with a hidden one listed unchecked, comes with the step that adds the switch.
