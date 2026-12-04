# Muxify verification map

This directory maps each user feature of Muxify to the verify suites that prove it and to the source files that those suites guard. Use it to go from changed files to the suites to run. `../scripts/pick-suites.py` reads it for you.

Suites: `header_navigation`
Guards: `scripts/verify/*`

The two lines above are for the harness itself. `make test` checks the runner, the budget and the sandbox with `scripts/verify/test_run.py`, `test_budget.py` and `test_sandbox.py`, with no app. `header_navigation` is one short suite that launches the app, so a harness change also runs it.

## Baseline preconditions

- `make build` passes. `make verify` builds the Debug app first. `python3 -m unittest` does not.
- The Accessibility permission is given to the `ax-wake-<hash>` helper. Without it, `run.py` stops with `nothing ran:` before a suite starts.
- `TMUX` and `TMUX_PANE` are not in the environment. `TestDriver` refuses to start when `TMUX` is set.
- Every suite makes its own `Sandbox`: a throwaway tmux server, Config, state database and app copy. Use no other tmux server and no other copy of Muxify.

## Driving conventions

- Drive a feature by running its suite: `make verify SUITE=<suite>`. To run one check: `make build`, then `python3 -m unittest -v scripts.verify.suites.<suite> -k <text>`.
- Inside a check, reach the app only through `Sandbox`: `sandbox.act(...)`, `sandbox.tmux_ok(...)`, `sandbox.open_palette(...)`, `sandbox.run_command(...)`, `sandbox.show(window)`, `sandbox.wait_rows(...)`.
- Find a UI element by its accessibility identifier, for example `palette-search` or `chat-input`.
- Wait for what the app shows. Sleep only before you assert that something did not happen.
- Use the terms in `CONTEXT.md` for check names, Session names and Topic names.

## Proof and skip reporting

- The proof of a run is `build/verify/runs/<run-id>/`: per suite `output.log`, `results.json` and `app-logs/<sandbox-id>/`, and `run.json` for the run. The page `build/verify/reports/<run-id>.html` shows each check. Nothing deletes them.
- Report the run id, the suites, and the verdict of each check: `pass`, `FLAKY` or `failed`.
- A check asserts what the user sees: a row in a dump, a tmux option, a file. For a picture, use `sandbox.act('snapshot', '<identifier>', '<path>.png')`.
- A check that cannot run because a precondition is missing fails. Write the missing precondition in the feature's `Gotchas`. Do not make the check weaker.

## Feature entry contract

Each feature file starts with an H1, one paragraph, a `Suites:` line and a `Guards:` line. `Guards:` lists fnmatch globs from the repo root; `*` also matches `/`. Then come exactly four H2s in this order: `Sub-features`, `How to get to it (user POV)`, `Driving it with the verify harness`, `Gotchas`. Run `../scripts/pick-suites.py --check` after you add or rename a suite: it fails when a suite is in no feature file.

## Features

- [Topics on the Board](./topics-board.md): Topic cards, the Bench, the Settled group, Tags, Worktrees, Reopen.
- [Sidebar, Sessions and Windows](./sidebar-sessions-windows.md): the Sidebar pages, Window rows, hover labels, the end of a Session, tmux events.
- [Palettes and Commands](./palette.md): Go to…, Commands, the check step, Session Paths, Quick Switch Hints.
- [Agents and the Chat View](./agents-chat.md): the Chat View, Approvals, Unread, Agent rows, Working marks.
- [Git View](./git-view.md): Changes, diffs, History, branches, merges, rebases, resets, remotes.
- [Browser](./browser.md): Find in Page, Vim Keys, Browser History, Browser commands.
- [Terminal](./terminal.md): the Ghostty Terminal, Find in Pane, Colour Reports, the theme, image paste, quit.
- [App Window and settings](./app-window.md): the menu bar, panels, Interface font size, Permissions window, Update, Diagnostics, Remote App Window.
