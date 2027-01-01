# Browser

Each Window can show a Browser beside the Terminal, with Tabs. The user finds text with Find in Page, moves with Vim Keys, and gets Suggestions from Browser History in the address field. An Agent in a Pane drives its own Window's Browser with `muxify browser` Browser commands.

Suites: `browser` `browser_history` `browser_agent`
Guards: `Sources/Muxify/Browser/*` `Sources/MuxifyCLI/BrowserAgentInvocation.swift` `Sources/MuxifyCLI/BrowserAvailability.swift`

## Sub-features

- `find-in-page` counts matches, goes to the next, skips hidden matches, and closes with Done. `BrowserPageTests` proves it on a WebKit page in a hosted window (`make test`).
- `vim-keys-paste-reopen` runs Vim Keys (`BrowserPageTests` proves the keys and Escape in a text field), and moves Focus between the Terminal and the Browser, where Paste Path, Reopen Closed Tab, Close Tab and the split keys act only with their side's Focus (`browser`).
- `history` completes a typed host, opens a Suggestion, and clears the last hour (`browser_history`). `BrowserHistoryVisitsTests` proves that a page a Browser command loads is not recorded (`make test`). A click on a Suggestion needs the address field's focus, which only a key window gives, so it stays the `focus:address-field` check.
- `browser-commands` lets a Pane's Agent open, eval and screenshot its Window's active Tab (`browser_agent`). Each Browser command is a row of the one `seam:browser-cli` check.

## How to get to it (user POV)

- Show the Browser with its header toggle. Open a Tab with the new-tab button.
- Press the Find in Page keybind in the Browser.
- Type in the address field.
- Run `muxify browser open|eval|screenshot ...` in a Pane.

## Driving it with the verify harness

Preconditions:

- The baseline in `README.md` holds.
- The suites serve their pages from the Sandbox. They need no network.

- **Run the History suite.** Run `make verify SUITE=browser_history`. It takes about 25 seconds (measured). The last lines say `all passed`.
- **Find in a page.** Call `sandbox.act('set', 'browser-find-field', '<text>')`, then `sandbox.act('press', 'browser-find-next')`. Close with `sandbox.act('press', 'browser-find-done')`.
- **Prove a Browser command.** Run `muxify browser ...` in a Sandbox Pane through `sandbox.tmux_ok(...)` and read its output. Assert the Tab that the app shows.

## Gotchas

- Prove a change to Find in Page or Vim Keys with `BrowserPageTests`, not with `browser`. A page in a window that is not on screen does not scroll for an arrow key, because WebKit waits for display frames. The tests use G and d.
- With `browser.history: true` absent from the Config, the app records no History. `browser_history` sets it.
- A page that a Browser command loads is not recorded in Browser History (`BrowserHistoryVisitsTests`).
