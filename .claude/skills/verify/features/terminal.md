# Terminal

The Terminal is a Ghostty surface with a tmux Client of the shown Session. The user searches a Pane's history with Find in Pane, pastes images, and quits with Ghostty's `quit` keybind. Programs in a Session get Muxify's colours through a Colour Report.

Suites: `client_terminal` `attachments_terminal` `colour_report_terminal` `colour_report_reopen` `colour_report_switch_terminal` `find_in_pane_terminal` `terminal_theme` `quit_terminal`
Guards: `Sources/Muxify/Ghostty/*` `Sources/Muxify/UI/FindBar.swift` `Sources/Muxify/UI/ClientVerification.swift` `scripts/verify/fixtures/colour_probe.py`

## Sub-features

- `client` identifies the Terminal's Client and uses the bundled CLI in a new Pane (`client_terminal`).
- `attachments` uploads a pasted or dropped image, then pastes its path (`attachments_terminal`).
- `colour-report` answers with Muxify's colours on a switch, on focus, and after Reopen, and never delays a switch (`colour_report_terminal`, `colour_report_reopen`, `colour_report_switch_terminal`).
- `find-in-pane` searches the active Pane through tmux copy mode (`find_in_pane_terminal`).
- `theme` uses Muxify's default theme under a Ghostty config theme (`terminal_theme`).
- `quit` quits the app on Ghostty's `quit` keybind with no hang (`quit_terminal`).

## How to get to it (user POV)

- Type in the Terminal of an App Window.
- Press the Find in Pane keybind.
- Paste or drop an image into the Terminal.

## Driving it with the verify harness

Preconditions:

- The baseline in `README.md` holds.

- **Run the short suite.** Run `make verify SUITE=quit_terminal`. It takes about 7 seconds (measured). The last lines say `all passed`.
- **Find in a Pane.** Call `sandbox.act('set', 'terminal-find-field', '<text>')`, then `sandbox.act('press', 'terminal-find-next')`. Close with `sandbox.act('press', 'terminal-find-done')`.
- **Run a Ghostty action.** Call `sandbox.act('binding', text='quit')`. It performs the keybind action with no key.
- **Read a Colour Report.** Start a control Client with `sandbox.tmux_control(session)` and write command lines to its `stdin`, as `colour_report_terminal.py` does.

## Gotchas

- `type` sends keys to the view that has Focus in the first App Window. It passes no keybind. Use `binding` or `keybind` for an action.
- `responder` tells which view has Focus: `sandbox.driver('responder')['responders']`.
- `colour_report_switch_terminal` measures the wait of twelve switches. It depends on load. Run it alone after a failure in a full run.
