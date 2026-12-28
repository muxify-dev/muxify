# The Environment menu shows and hides each Environment on this Mac

> **Changed by [ADR-0149](0149-each-app-window-has-its-own-shown-environments.md):** each App Window has its own show switches, and a switch changes only its App Window. This Mac keeps those of the App Window that was focused last.

Decided on 2026-12-19, at Gleb's request.

> Follows [ADR-0141](0141-one-board-shows-the-cards-of-every-shown-environment.md), [ADR-0142](0142-the-terminal-follows-the-locations-environment.md) and [ADR-0143](0143-sessions-mode-lists-the-sessions-of-every-shown-environment.md). Step 7, the last step of one Board of the Topics of several Hosts on the Mac. Supersedes [ADR-0007](0007-app-windows-have-independent-environments.md), and changes [ADR-0010](0010-app-windows-use-their-environments-config.md), [ADR-0044](0044-an-app-window-has-one-location-and-an-intent-changes-it.md) and [ADR-0089](0089-the-mac-app-reaches-every-environment-through-one-environmentlink.md).

Steps 3 to 6 let one App Window show the cards of several Environments, but only tests could show one. The Environment menu still opened or focused one App Window per Environment (ADR-0007). The user wants one window with the cards of every Environment that they choose.

## Decision

- **The Environment menu has a show switch for each Environment.** It lists Local, then each Remote Environment of the Config in its order. A row is a switch with a check mark, and its words are the Host state while the Environment is shown ("Hetzner: Could not reach Hetzner"), or "Hidden". ⚠ goes before a state that warns, a clock before a connect. A shown Environment that is not live has Try Again under its row.
- **The switches are this Mac's state, and every App Window shares them.** A switch shows or hides the Environment in every App Window at once, and opens no window. The Mac keeps them in its defaults (`shownLocalEnvironment`, `shownRemoteEnvironments`), not in the Config: the Config is the same on every machine, and what one Mac shows is not.
- **Local can be hidden too.** The last shown Environment stays shown: its switch is off. A muxify:// URL acts on Local, so it shows a hidden Local first.
- **By default nothing changes.** With no switch kept, only the Environment that the app opened at launch is shown: Local, or the Remote Environment of `selectedEnvironment`. So a user who never turns a switch sees one Environment, as before.
- **The Location is always on a shown Environment.** A new App Window opens on Local while Local is shown, else on the first shown Environment. Hiding the Location's Environment moves the Location to the first other shown Environment (ADR-0142).
- **A switch is kept by name.** A Remote Environment that the Config removes is not shown, and it is shown again when the Config has it again. When the Config edits a shown Host's address, its link is made again. With no shown Environment left in the Config, Local is shown.
- **A Local shown beside a Host looks for its SessionPaths.** A request to Local carries Local's SessionPaths (ADR-0142). When the App Window shows Local but its Location is on a Host, it looks for them through Local's link and gives them to the Config store, as a Local App Window does.
- **The switch has no Command.** The menu is the only place: a switch has no value to type, and the status button is where the user sees the states.

## Alternatives

- **The switches in the Config** (`remote_environments[].shown`). Rejected: a Config is shared between machines, and what a Mac shows is that Mac's choice.
- **One switch per App Window.** Rejected: the user wants one Board; two windows with different Environments are what ADR-0007 gave.
- **Show every Remote Environment by default.** Rejected: an unreachable Host would warn on the Board of each user who has one in the Config.
- **Keep opening an App Window per Environment from the menu, beside the switches.** Rejected: two ways to reach a Host, and a window per Environment is what one Board replaces.

## Consequences

- The window per Environment goes. New App Window still opens an App Window, on the first shown Environment.
- The header's status button is visible as soon as two Environments are shown.
- A shown Host opens its own SSH master to list its cards (ADR-0142, "a shown Host opens an SSH master of its own").
- **Open:** a Sessions-only Host that no App Window attached to lists no Sessions. A Local shown beside a Host's Location looks for its SessionPaths when it is shown, not again after a Config edit.
