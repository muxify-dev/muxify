---
name: verify
description: Prove a change in the running Muxify app with the e2e harness in scripts/verify/, and pick the suites for the changed files. Use after you change app behaviour, when a verify check fails, or before merge to run the verify gate.
---

# Verify Muxify

Muxify is a macOS app. The harness in `scripts/verify/` drives a Debug build in a `Sandbox`: a throwaway tmux server, Config, state database and app copy for each suite. It drives the app through accessibility and the Debug-only `TestDriver`, and it never takes focus from the user. This skill tells you which suites to run, and when. `scripts/verify/README.md` is the source of truth for the harness. Read it before you add or change a check. Use the harness for every proof, and write no harness of your own.

The terms in this skill are from `CONTEXT.md`: Topic, Session, Window, Pane, App Window, Board, Bench.

## The loop

The full gate takes 7 to 19 minutes and loads the whole Mac. Run focused suites while you edit, and run the full gate once, at the end.

1. Pick the suites. Run `.claude/skills/verify/scripts/pick-suites.py`. It reads the changed files against `master` and prints each matched feature with its suites. From these, choose the one or two suites whose subject your change touches. When it prints `no feature guards <path>`, grep `scripts/verify/suites/` for the feature's terms.
2. While you edit, run only those suites: `make verify SUITE=<suite>`, one or two at a time.
3. When a check fails, read the evidence in `build/verify/runs/<run-id>/<suite>/` before you change code: `output.log`, `results.json`, and `app-logs/<sandbox-id>/app.log`. Then rerun only that suite.
4. Treat a FLAKY verdict as a bug. A FLAKY check passed only in a rerun, so it depends on timing. Find the cause. Do not rerun until it shows green.
5. At the end, before merge, run the full gate once: `make verify`. Keep the default of 6 jobs: on an idle Mac, 10 jobs took longer and gave more flaky checks.
6. When the full gate fails, go back to step 2 for the failed suites only. Then run the full gate again. Between two full gates, always change code.

A check that uses a fake hover (`sandbox.act('hover', ...)`) can fail while the user moves the real pointer over the Sandbox's App Window. `interface_font_size` and `hover_labels_sidebar` have such checks. When one of them fails, rerun that suite alone before you treat the failure as a regression, and say so in your report.

AGENTS.md also requires `make build` and `make test` to pass when a feature is done, and again after a rebase onto `master`.

## Launch

Run every command from the repo root, without `TMUX` and `TMUX_PANE`:

```sh
env -u TMUX -u TMUX_PANE make verify SUITE=header_navigation
```

`make verify` builds the Debug app (`make build`), then `scripts/verify/run.py` runs each suite in its own process. Each suite's `setUpClass` makes a `Sandbox` and calls `sandbox.launch()`. That starts the app copy in the background with `open -g`, and returns when the driver sees the App Window's accessibility elements. The suite is ready then. Teardown is automatic: each suite calls `cls.addClassCleanup(sandbox.teardown)`.

To run one check while you edit, build once, then:

```sh
env -u TMUX -u TMUX_PANE caffeinate -d -u python3 -m unittest -v scripts.verify.suites.<suite> -k <text>
```

This writes no run directory in `build/verify/runs/`. Its files stay in `/tmp/muxify-verify/<suite>/<sandbox-id>/` until the next run of any suite.

## Doctor

Run `.claude/skills/verify/scripts/doctor.sh` first, and again whenever a run looks wrong. It is read-only. It checks that `TMUX` and `TMUX_PANE` are not set, that no other verify run is busy, and it shows the Debug app, the Accessibility helper, the latest run id and the gate status. Exit 1 means do not start a run yet.

When `run.py` prints `nothing ran:` or `launch` says `the driver sees no SwiftUI elements`, the Accessibility helper needs the permission. Tell the user the helper path from the message. Only the user can allow it, in System Settings.

## Drive

Each feature file in `features/` names its suites, the source files that they guard, and the `Sandbox` calls that drive it. Start from `features/README.md`. Prove a behaviour with a Swift test when you can. An e2e check proves one entry of `scripts/verify/catalogue.json` and names it, `@e2e('seam:tmux-client')`; when the entry has its limit of checks, extend its check ("The budget" in `scripts/verify/README.md`). In a new check, reach the app only through `Sandbox` (`act`, `tmux_ok`, `open_palette`, `run_command`, `show`, `wait_rows`) and accessibility identifiers. Follow "Add a check" and "Do not take focus" in `scripts/verify/README.md`.

## Evidence

- A run through `make verify` keeps its proof in `build/verify/runs/<run-id>/`: `run.json`, and per suite `output.log`, `results.json` and `app-logs/<sandbox-id>/`. Reruns go to `<suite>.rerun/` and `<suite>.alone/`. The page `build/verify/reports/<run-id>.html` shows each check. Nothing deletes these.
- The first output line names the run id: `run <run-id>: N suites, J jobs, evidence in ...`. The last lines give the verdicts and `report: <path>`.
- In your report, give the run id, the suites, the verdict of each failed or FLAKY check, and the evidence path.
- Prove what the user sees: rows in a dump, tmux state, a file the app wrote. A screen picture comes from `sandbox.act('snapshot', ...)`, never from a screen capture.
- Only a full run counts for the gate. `make verify-gate` passes when the last full run passed on exactly the files of now. Docs, agent files and tool scratch folders do not count (`UNREAD` in `scripts/verify/gate.py`).

## Cleanup

Each suite tears down its own Sandbox: the app, its tmux clients and its tmux server, by PID. The next `Sandbox` sweeps the roots of dead runs in `/tmp/muxify-verify/`. `make verify` then unregisters the build copies. Cleanup keeps `build/verify/runs/` and `build/verify/reports/`.

When you start a process outside `Sandbox`, stop it by its PID. Before any `kill-server` or other destructive tmux step, run `tmux display -p '#{socket_path}'` in the same environment, and continue only when the path is inside your run directory. The user's default tmux server and `/Applications/Muxify.app` are the user's live work: leave them as they are.

## Helpers

- `.claude/skills/verify/scripts/pick-suites.py [PATH ...]` prints the features and suites that guard the changed files, or the paths you give.
- `.claude/skills/verify/scripts/pick-suites.py --check` fails when a suite in `scripts/verify/suites/` is in no feature file. Run it after you add or rename a suite, and add the suite to its feature file.
- `.claude/skills/verify/scripts/doctor.sh` is the read-only readiness check.

Keep the map true to the app with `/maintain-verification-skill`.
