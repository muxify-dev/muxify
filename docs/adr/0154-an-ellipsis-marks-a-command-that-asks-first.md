# "…" marks a Command that asks first, and the Config of each machine opens

Decided on 2026-12-29, at Gleb's request.

> Changes one rule of [ADR-0010](0010-app-windows-use-their-environments-config.md): Open Config does not always open the Config of the App Window's machine. Follows [ADR-0014](0014-every-action-runs-in-the-palettes-view.md) and [ADR-0153](0153-a-command-with-no-single-target-acts-on-every-shown-environment.md).

A Command's name did not say if it runs at once or asks something first. With several Environments shown, the Config of a Host opened only after the user visited that Host.

## Decision

- **A name that ends in "…" opens a step**: a list, a field or a confirm step in the palette's view. A Command that runs at once has none. An alert that only reports a result or a failure is not a step.
- **A Command that runs at once on ↩ keeps a plain name**, also when another key asks first. Remove Session from Topic runs on ↩, and only ⌘↩ opens a confirm step.
- **`PaletteCommand.opensStep` answers for every Command**, in an exhaustive switch, and a test compares it with the name. The palette stays open for exactly these Commands.
- **A new title keeps the usage history**, which records the case name. Search finds a Command with and without "…".
- **Open Config on…** shows only while more than one Environment is shown. It asks for the machine.
- **Open Config opens the local Config while more than one Environment is shown**, from Commands and from the menu. With one shown, it opens that machine's. The button of the Config problems banner still opens the Config whose problems it names.
- **A Host's Config opens in the Host's editor, in a new tmux Window**, and the App Window goes there. When it cannot open, a message says why and the App Window stays. When the user moves while the Host opens the Window, the move wins, and a Pill says that the Config is open. A Sessions-only Host that the App Window did not visit has not sent its Config, so its row says to go there first.

## Alternatives

- **A machine picker in Open Config.** Rejected: a Command that runs at once would then ask each time.
- **Open Config follows the App Window's machine.** Rejected: the same Command would open a different file from one moment to the next.
- **Machine buttons in the Commands palette.** Rejected: most Commands have no machine to pick.

## Consequences

- A new Command must answer `opensStep`, so its name cannot forget the "…".
- While more than one Environment is shown, the user opens a Host's Config with Open Config on….
- The Commands for scratch work, when they come, run at once on this Mac, and "Make Scratch on…" asks for the machine.
