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

## Alternatives

- **One row type qualified by the Environment everywhere** (`TopicGroupID` with an Environment). Rejected for now: every Action, the Location and the selection would change at once. The step that lets the Location be on another Environment makes that change.
- **Each Host's cards as a section of their own.** Rejected: the user wants one order, as on the phone.

## Consequences

- Hints, ⌃N, the Sidebar rail and drag still reach only the App Window's own cards. A card of another Environment is a fixed slot for a drag.
- Each shown Environment costs one more link and its subscription.
