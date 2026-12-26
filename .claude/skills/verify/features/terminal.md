# Terminal

The Terminal is a tmux control Client of the shown Session, with a Ghostty surface for each Pane. The user searches a Pane's history with Find in Pane, pastes images, and quits with Ghostty's `quit` keybind. Programs in a Session get Muxify's colours through a Colour Report.

Suites: `client_terminal` `attachments_terminal` `colour_report_terminal` `terminal_theme` `app_window` `browser`
Guards: `Sources/Muxify/Ghostty/*` `Sources/Muxify/UI/FindBar.swift` `Sources/Muxify/UI/ClientVerification.swift` `scripts/verify/fixtures/colour_probe.py`

## Sub-features

- `client` identifies the Terminal's Client, moves its marker on Reattach and detach, uses the bundled CLI in a new Pane, types a Paste Path at the prompt, keeps the Client's width while the Terminal is hidden, and attaches again after a Local Inventory read timed out (`client_terminal`).
- `attachments` uploads a pasted or dropped image, then pastes its path (`attachments_terminal`).
- `colour-report` answers with Muxify's colours on a switch that Muxify starts (a row of the `seam:tmux-client` check in `topics_cards_sidebar`) and after the Terminal takes a Window back from another screen (`colour_report_terminal`).
- `find-in-pane` searches the active Pane through tmux copy mode. `PaneSearchTests` proves the tmux search, and `FindInPaneKeysTests` the keys of the find field and Esc in the Terminal, on the App Harness (`make test`). Find in Pane keeps and gives back the Terminal's Focus (a row in `browser`).
- `theme` takes the theme of the Config, then of a Ghostty config file, then Muxify's default (`terminal_theme`, one `seam:ghostty-config` check).
- `quit` quits the app on Ghostty's `quit` keybind with no hang (`app_window`).

## How to get to it (user POV)

- Type in the Terminal of an App Window.
- Press the Find in Pane keybind.
- Paste or drop an image into the Terminal.

## Driving it with the verify harness

Preconditions:

- The baseline in `README.md` holds.

- **Run the short suite.** Run `make verify SUITE=attachments_terminal`. It takes about 10 seconds (measured). The last lines say `all passed`.
- **Find in a Pane.** Call `sandbox.act('set', 'terminal-find-field', '<text>')`, then `sandbox.act('press', 'terminal-find-next')`. Close with `sandbox.act('press', 'terminal-find-done')`.
- **Run a Ghostty action.** Call `sandbox.act('binding', text='quit')`. It performs the keybind action with no key.
- **Read a Colour Report.** Start a control Client with `sandbox.tmux_control(session)` and write command lines to its `stdin`, as `colour_report_terminal.py` does.

## Gotchas

- `type` sends keys to the view that has Focus in the first App Window. It passes no keybind. Use `binding` or `keybind` for an action.
- `responder` tells which view has Focus: `sandbox.driver('responder')['responders']`.
