# The Terminal follows the Location's Environment

Decided on 2026-12-19, at Gleb's request.

> Follows [ADR-0141](0141-one-board-shows-the-cards-of-every-shown-environment.md) and changes [ADR-0010](0010-app-windows-use-their-environments-config.md), [ADR-0044](0044-an-app-window-has-one-location-and-an-intent-changes-it.md) and [ADR-0089](0089-the-mac-app-reaches-every-environment-through-one-environmentlink.md). Step 5 of one Board of the Topics of several Hosts on the Mac. [ADR-0150](0150-a-placing-action-puts-the-new-thing-on-the-target.md) lets New Topic and New Worktree act on another Environment than the Active one. [ADR-0153](0153-a-command-with-no-single-target-acts-on-every-shown-environment.md) lets a Command with no single target act on every shown one. With one Environment shown nothing changes. [ADR-0144](0144-the-environment-menu-shows-and-hides-each-environment-on-this-mac.md) lets the Environment menu show one.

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
- The App Window's Environment badge and the Environment menu name the Active Environment, so they change on a visit. The menu shows and hides Environments (ADR-0144).
- A Host's read-only link opens an SSH master of its own: see the change below.

## Changed on 2026-12-19: a shown Host opens an SSH master of its own

A Host that the Board lists before the App Window visits it has no attach, so it had no SSH master for its Host Server's channel. Now a Shown Environment opens its link to list it (`EnvironmentLink.openForListing`). On a Host, the link starts an SSH master with no Terminal (`RemoteSSH.masterInvocation`): `-M -T` with `BatchMode=yes`, whose remote command reads the app's input, so the master ends when the app ends. When the master answers, the Host CLI install chain starts the Host Server on a channel of it, as after an attach.

- **The attach uses the master that runs.** The attach has `ControlMaster=auto`: on a visit it is a session of the link's master, and it asks nothing. With no master, it is the master, as before, and its Terminal asks for the passphrase and the host key.
- **A master with no Terminal asks nothing.** A sign-in that needs a passphrase or a new host key fails, and the Host is unreachable on the Board. A visit then attaches in the Terminal, which asks.
- **A failed or ended master makes the Host unreachable.** Try Again opens it again.
- **A link that only lists needs no Client.** Until an App Window asks it for the attach command, the Host link's reads come from its Host Server with no Client marker. After that, a read waits for the App Window's Client, as before.
- **Open:** a Sessions-only Host that no App Window attached to still lists no Sessions: each tmux command over SSH checks the Client marker of an attach.

## Changed on 2026-12-27. The Board reconnects a shown Host

A transport failure starts the same Link Watch as native Panes. The Board keeps the last cards while the Host is away. It opens the link at once, then after 1, 2, 5 and 10 seconds. Further attempts wait about 30 seconds each. Hiding or visiting the Host stops the Board's timer.

For the first 10 seconds the Board stays quiet. A change to a card ends that wait. The Environment menu then says which Host is reconnecting and offers Try now. An SSH refusal stops the attempts at once. The menu shows the reason and offers Sign in with SSH for a key or authentication problem, or Open Config for other setup failures. Sign in with SSH uses a normal Terminal so SSH itself can ask its questions.

When the Mac wakes, the Board asks the Host Server for the active Pane of a Window. With no Window it pings the server. An unanswered check ends the channel after 8 seconds. The Host Server's existing Sessions-only fallback still applies when the server cannot run.
