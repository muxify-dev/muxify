# Each App Window has its own Shown Environments

> Supersedes one part of [ADR-0144](0144-the-environment-menu-shows-and-hides-each-environment-on-this-mac.md): that every App Window shares the show switches. The rest of ADR-0144 stays.

The show switches of the Environment menu belonged to the Mac, so a switch in one App Window changed them all. The user wants one App Window on Local and another on a Host at the same time. So each App Window now has its own switches. One App Window can still show several Environments on one Board ([ADR-0141](0141-one-board-shows-the-cards-of-every-shown-environment.md)), and a user with one App Window sees no change.

## Decision

- **A switch changes only its own App Window.** The last Shown Environment of each App Window stays shown.
- **A new App Window starts with a copy of the focused one's switches.** After that the two are independent. With no focused App Window, it starts with the switches that this Mac keeps.
- **The restore state of an App Window holds its switches**, beside its Active Environment. The macOS setting still decides whether the App Windows come back at launch ([ADR-0083](0083-appkit-owns-the-app-its-windows-and-its-long-lists.md)).
- **This Mac keeps the switches of the App Window that was focused last**, in the same defaults as before (`shownLocalEnvironment`, `shownRemoteEnvironments`), as it does for `selectedEnvironment`. They start the first App Window when macOS restores none. An App Window whose restore state is from an older version takes them as they were at launch, whichever window is restored or focused before it.

ADR-0144's rules for the Config now apply to each App Window's own switches, which it keeps by name. A Remote Environment that the Config removes is not shown, but its switch is not forgotten: when the Config has the name again, each App Window has its own choice back. When the Config edits a shown Host's address, its link is made again. An App Window with no Shown Environment left in the Config shows Local.

## Alternatives

- **Keep one set of switches for the Mac** (ADR-0144). Rejected: two App Windows cannot then show different Environments.
- **Muxify's own record of every open App Window and its switches.** Rejected: ADR-0083 leaves that to macOS.

## Consequences

- A `muxify://` `select`, `open` or `topic` URL no longer shows a hidden Local in every App Window, because no switch reaches every App Window. As before, it goes to an App Window whose Location is on Local, else to a new one there. The new one copies the focused App Window's switches when they show Local, else it shows only Local. A `select` URL with a `host` does the same for the Environment on that machine, and an unknown machine gives an alert.
- When macOS restores no App Windows, one opens, with the switches of the App Window that was focused last. The user sets up the second one again.
