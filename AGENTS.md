# Agent rules for Muxify

## A feature is done when `master` plus the feature builds

Build a feature on one branch, and land it once with the `land-on-main` skill: one PR for the feature, not one for each part. After each part, run `make build`, `make test` and the one or two suites that can see the part, then push.

`scripts/pick-checks` prints the checks that the landing needs. Rebase onto the current `master` and push before you run them. `make local-check` runs `make test` and the release tests, and posts the result to the PR as the status `local/macos`. GitHub does not run the macOS tests of a PR, so the status stays pending until you do this, and each new commit needs a new run. Do not merge while it is pending, and never post the status by hand. For a change of more than documents, the landing also needs the full e2e run of step 5 in `docs/verify.md`: `make verify`, every suite except the perf suites, and then the verify gate (`make verify-gate`). `docs/test-strategy.md` says which tests run when, and why.

At the end of a feature, run `make full-run-status`. When it says to propose `make full-run` (the last full run is more than 1 day old, or there is none), ask the human whether to run it. The human decides. A FLAKY check in the full run gets its own issue, `Flaky: <check>`: pick one up and fix the flake (`scripts/verify/README.md`, "Flaky issues").

The full run shows its result on the commit as the status `good-to-ship`: only the full run or a person sets that status. When the human tells you to set it or to take it away for a commit, use `python3 -I scripts/good_to_ship.py mark` or `unmark` with their reason. A push to `master` publishes nothing. CI publishes a commit as a Tip Build, with the Host CLI, when it becomes `good-to-ship`. The human can publish any other commit of `master`: `make publish COMMIT=<commit>` first shows its risks (`python3 -I scripts/release_risks.py <commit>`: the full run, the CI, what landed since, open bugs) and asks. Show that report to the human, and publish only after their yes for that commit: then run `RISKS=seen make publish COMMIT=<commit>`. The human starts a full run by hand, or asks for the `green-main` skill, which also repairs what is red.

`scripts/shared-scripts`, `scripts/local_check.py`, `scripts/good_to_ship.py`, `scripts/release_risks.py` and the skills `green-main` and `land-on-main` are copies from muxify-mobile. Change them there, then run `scripts/shared-scripts update local_check.py shared-scripts good_to_ship.py release_risks.py green-main/SKILL.md green-main/agents/openai.yaml land-on-main/SKILL.md land-on-main/SETS.md`: with no names it also adds the iPhone scripts.

A branch that builds alone can still break `master`. The exhaustive switches, such as `mirror` in ADR 0039, make every new case name its answer. If two branches merge without a rebase, one can add a case that the other's switch does not know.

## End-to-end checks

`docs/verify.md` says which suites prove a change, how to run them, and how to read a failure. Read it after you change app behaviour, and when a check fails.

To prove a change in the running app, use the e2e harness in `scripts/verify/`. Do not write your own. Read `scripts/verify/README.md` before you run, add or change a check.

- `make verify` builds the Debug app and runs every suite in `scripts/verify/suites/`. `make verify SUITE=<suite>` runs one suite.
- Prove a new behaviour with a Swift test. An e2e check only proves a seam, a journey or a mechanism of `scripts/verify/catalogue.json`, and names it: `@e2e('seam:tmux-client')`. When its entry already has its limit of checks, extend that check. `make test` fails a check without an entry, an entry past its limit, a number of checks that differs from `scripts/verify/budget.json`, and a new fixed sleep without an `# absence:` comment. Commit the check with its feature. Keep one-off probes in the run directory.
- Checks must not take focus from the user. Follow "Do not take focus" in `scripts/verify/README.md`: reach a context-menu behavior through an accessibility action, not through the menu.

## Views

Before you add or move a view, read `docs/adr/0083-appkit-owns-the-app-its-windows-and-its-long-lists.md`: it says which views are AppKit and which are SwiftUI.

## Actions and Commands

Design every new Action or Command as steps in the palette's view: run at once, choose a row, check Topics, type one value, or confirm. Read `docs/adr/0014-every-action-runs-in-the-palettes-view.md` before you add or change one. For an Action on several Topics, use the check step in `Sources/Muxify/UI/PaletteCheck.swift`, and read `docs/adr/0035-a-check-step-checks-topics-for-snooze-and-unsnooze.md`. A sheet or an alert that takes input needs its own ADR first.

## tmux in tests and verification

The default tmux server (socket `${TMUX_TMPDIR:-/tmp}/tmux-<uid>/default`) and any server the user started with `-L` or `-S` are the user's live work. Every test, script and Muxify copy you start talks to a **throwaway server** only. `Sandbox` does this for you. If you must start tmux some other way:

- Give each run its own directory. Set `TMUX_TMPDIR` to it, and remove `TMUX` and `TMUX_PANE` from the environment of every process you start. tmux uses the socket in `$TMUX` before `TMUX_TMPDIR`, so a leftover `TMUX` sends the command to the user's server.
- Before you run `kill-server`, `kill-session`, `kill-window`, Settle or any other destructive step, run `tmux display -p '#{socket_path}'` with the same environment. Continue only when the path is inside your run directory.
- When you finish, stop your own processes by PID and run `kill-server` on your throwaway server only.

Never kill, Settle or change Sessions on the user's default server, and never stop or restart the user's `/Applications/Muxify.app`. If a check needs the real server, stop and ask the user.
