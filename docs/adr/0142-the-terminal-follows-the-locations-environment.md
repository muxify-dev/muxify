# The Terminal follows the Location's Environment

Decided on 2026-12-19, at Gleb's request.

> Follows [ADR-0141](0141-one-board-shows-the-cards-of-every-shown-environment.md) and changes [ADR-0010](0010-app-windows-use-their-environments-config.md), [ADR-0044](0044-an-app-window-has-one-location-and-an-intent-changes-it.md) and [ADR-0089](0089-the-mac-app-reaches-every-environment-through-one-environmentlink.md). Step 5 of one Board of the Topics of several Hosts on the Mac. Until the Environment menu can show an Environment (step 7), only tests call `show`, and with one Environment shown nothing changes.

The one Board lists the cards of every shown Environment, but a press on another Environment's card opened that Environment's App Window. The user wants one window: a press goes to that card in the same window, and the Terminal shows that Environment's Session.

## Decision

- **The Location's Environment is the store's Active Environment.** The store keeps one Active Environment with its link, its rows, its Router and its Terminal, as before. The Location names no Environment of its own: it is always on the Active Environment. Every Action of the store goes through the Active Environment's link. A card of another shown Environment stays an `environmentCard` and runs its Actions through that Environment's link, as in ADR-0141.
- **A visit swaps the Active Environment with a Shown Environment.** A press on another Environment's card, its Hint, its card key, Next Topic or a peek key visits that Environment. The Active Environment becomes a `ShownEnvironment` that keeps its link and its Terminal. The visited Environment's link becomes the store's own, and the store subscribes to it again; the link sends its whole state to the new subscriber, so the rows come at once. The Location goes to the card after the first read that finds the Terminal's Client. The Board's order does not change: the one Board ranks the cards by their keys, not by which Environment is active.
- **One Terminal per visited Environment.** The first visit attaches a Terminal through the visited link: Local by its attach, a Host by its bootstrap, which writes the Client marker of the App Window. Later visits show the kept Terminal again, with no new attach. When a kept Terminal's Client ended while it waited, the next visit attaches again; for a Host whose link is gone, the store's reconnect makes a new link, as for an App Window today.
- **Hide closes an Environment's Terminal.** Hiding a Shown Environment retires its link and closes its kept Terminal. Hiding the Active Environment first visits the first other shown Environment, where its Client is, and then retires the hidden one. With no other shown Environment, the App Window keeps its Environment.
- **An unreachable or Sessions-only Environment keeps its state across a visit.** The visit carries the reason a Host Server cannot run, and the store falls back to the Sessions-only link on arrival, as on a first connect. A dimmed, unreachable Host's card visits like any other: the store's reconnect then runs.
- **While several Environments are shown, the App Window runs with the local Config.** Keybindings, Command Palettes, `ui` and `sidebar` are the local Config's, so they do not change under the user when the Location changes Environment. What names folders on a Host comes from the Host's Config: `sessions.paths`, `sessions.aliases`, `pick_lists` and the Muxify Worktrees' folder (`Config.withFolders(of:)`). A request to another shown Environment carries that Environment's own folders, never the Location's: Local's from the local Config, where every Local App Window keeps the SessionPaths it found, and none to a Host, whose Host Server reads the Host's Config. With one Environment shown, ADR-0010 applies as before.
- **Next Topic, Previous Topic and the peek keys step through the cards of every shown Environment.** A step onto another Environment's card visits it.

## Alternatives

- **One attachment per App Window, moved between Environments.** Rejected: every visit back would attach again, a Host's over SSH, and the Terminal would lose its scroll-back.
- **A Location that names its Environment, with one store per Environment behind it.** Rejected: every Action, every view and the Router would need the Environment as a parameter, for a state that the swap already gives.
- **The Host's whole Config while the Location is on the Host.** Rejected: the keybindings and the Sidebar would change under the user on each visit.

## Consequences

- Each visited Environment costs one kept Terminal and its Client until it is hidden.
- The App Window's Environment badge and the Environment menu name the Active Environment, so they change on a visit. Step 7 makes the menu show and hide Environments.
- A Host's read-only link cannot attach alone until step 7: its SSH master comes from the attach. Only tests visit a Host until then.
