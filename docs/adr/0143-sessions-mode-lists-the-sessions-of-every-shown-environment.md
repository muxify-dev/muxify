# Sessions mode lists the Sessions of every shown Environment

Decided on 2026-12-19, at Gleb's request.

> **Changed by [ADR-0156](0156-a-block-after-the-title-names-the-host.md):** the Host's name is in a block after the Session's title, not in the details line.

> Follows [ADR-0141](0141-one-board-shows-the-cards-of-every-shown-environment.md) and [ADR-0142](0142-the-terminal-follows-the-locations-environment.md). Step 6 of one Board of the Topics of several Hosts on the Mac. With one Environment shown nothing changes. [ADR-0144](0144-the-environment-menu-shows-and-hides-each-environment-on-this-mac.md) lets the Environment menu show one.

The one Board lists the cards of every shown Environment, but Sessions mode still listed only the Sessions of the Location's Environment. The phone already lists the Sessions of every Host in one list (muxify-mobile ADR-0085). The Mac does the same.

## Decision

- **One list, by activity.** While more than one Environment is shown, Sessions mode lists the Sessions of every shown Environment in one list. The Session with the latest input (tmux's `session_activity`) is first. A tie goes by the Environment's place in the Environment menu, Local first, and then by the Session's name. tmux's own order has no meaning across servers, so the list cannot keep it.
- **The order stays while the list is on screen.** The order is set when the list comes on screen: a switch to Sessions mode, or a return to Muxify. After that, a Session keeps its place when its activity changes, a new Session goes at the end, and a Session that ends leaves. The Sessions of an Environment that comes late go in by activity. A list that moves under the user's eyes moves the Hints and the card keys too. `OneSessionList` in MuxifyCore is the phone's `arrange` and `freeze`, so both apps give the same order.
- **A visit does not move the list.** While an Environment has not listed its Sessions since it was shown or visited, the order is not set again, so a visit keeps the list as it was.
- **Each Session names its Environment as a card does.** A Host's Session shows the Host's name at the start of its details line, and VoiceOver reads ", on <Environment>" after its title, as in ADR-0141.
- **A Session of another Environment is a closed card.** It shows its name and its number of Windows, and it is dimmed while its Environment is not live, with Try Again in its menu. A press, its Hint or its card key visits that Environment, and the Location goes to that Session after the first read that finds the Terminal's Client (ADR-0142). Its Windows show when the Location is on its Environment.
- **The card keys and the Session steps follow the list.** In Sessions mode, card keys and Next Session and Previous Session go through the one list, so they reach the Sessions of every shown Environment.

## Alternatives

- **A section for each Environment.** Rejected: the user looks for the Session they used last, not for its Host. The phone made the same choice.
- **An order that changes at once with activity.** Rejected: the cards and their Hints would move while the user reads or presses them.
- **Open cards with the Windows of other Environments.** Rejected for now: a Window row runs its Actions through the Location's link. A closed card asks for no Action on another Environment except the visit.

## Consequences

- The Sessions list's order differs from tmux's order while several Environments are shown.
- A Session of another Environment has no Window rows until the user visits it.
