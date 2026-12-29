# Each place names the Host of what it shows

Decided on 2026-12-28, at Gleb's request.

> **Changed by [ADR-0157](0157-the-rail-has-two-letters-of-a-host.md):** a cell of the Sidebar rail has at most two letters of the Host's name, not only the first one.

> **Changed by [ADR-0156](0156-a-block-after-the-title-names-the-host.md):** on a card, the Host's name is in a block after the title. It is not plain text in the details line.

> Changes the status button's label of [ADR-0141](0141-one-board-shows-the-cards-of-every-shown-environment.md). The other parts of ADR-0141 stay. [ADR-0153](0153-a-command-with-no-single-target-acts-on-every-shown-environment.md) changes the path of the steps that cover every shown Environment.

With several Environments shown, one App Window goes from machine to machine ([ADR-0142](0142-the-terminal-follows-the-locations-environment.md)). A card named its Host, but the header said only "3 Environments". The Sidebar rail, the Topic strip and the steps of the Command Palette named no machine. So the user could not see where a new Session or a Rename would go.

## Decision

These rules apply while more than one Environment is shown. With one, every place looks as before.

- **A Host's name is text, and no name means Local.** This is the rule of the cards. The Topic strip shows the name after the title. A palette step that acts in the Active Environment starts its path with it: "Hetzner · Fix login › Rename". Choose Unbenched names no Host in its path, because its rows are the cards of every shown Environment and each row names its own. Clear Browser History has no Host.
- **The status button names the Active Environment, then counts the others:** "Hetzner Workbench +2". It is blue on a Host and plain on Local, as the Environment badge is with one Environment. The ⚠, the spinner and the count of those that are not live stay. A long name is cut before the counts.
- **A cell of the Sidebar rail has the first letter of the Host's name in its corner.** Hosts with the same first letter also show the first character that is different: He and Ho, or H1 and H2. Every Host of the Config counts, so a show switch changes no letter. The letters are grey, because a colour in the rail is the state of an Agent. VoiceOver reads the whole name, and Local too, as on the cards.
- **New tmux Session is now New Session in This Folder.** It starts beside the selected Window: the same folder, Topic and machine. The old name did not say so. The keybinding action, the CLI verb and the saved time of the last run keep their names.

## Alternatives

- **"Local" on each row.** Rejected: most rows would say it.
- **A short name of each Host in the Config.** Rejected: one more key to set, for a mark that the name already gives.
- **A cloud in the rail.** Rejected: with two Hosts it does not tell which one.
- **The Host's name before the title in the header, with the count as before.** Rejected: the title is cut sooner.
