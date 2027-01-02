# Verify Muxify

Muxify is a macOS app. The harness in `scripts/verify/` drives a Debug build in a `Sandbox`: a throwaway tmux server, Config, state database and app copy for each suite. It drives the app through accessibility and the Debug-only `TestDriver`, and it never takes focus from the user. This document tells you which suites to run, and when. `scripts/verify/README.md` is the source of truth for the harness. Read it before you add or change a check. Use the harness for every proof, and write no harness of your own.

The terms in this document are from `CONTEXT.md`: Topic, Session, Window, Pane, App Window, Board, Bench.

## The loop

A merge waits for the run of every suite except the perf suites: `make verify`. The full run of `master`, every suite and the perf suites too, is `make full-run`. The human starts it by hand, and a failed check opens the issue "Full verify failed on master". A FLAKY check never fails the full run: it gets one issue of its own, `Flaky: <check>`, with the label `flaky`. A person fixes the flake and closes the issue with the PR that fixes it (`scripts/verify/README.md`, "Flaky issues"). At the end of a feature, run `make full-run-status`; when it says to, propose `/green-main` to the human: it does the full run and repairs what is red. While you edit, the partial run that `pick-suites.py` picks is a tool, not the merge gate. `docs/test-strategy.md` says what runs when, and why.

1. Pick the suites. Run `scripts/verify/pick-suites.py`. It reads the changed files against `master` and prints each matched feature with its suites. From these, choose the one or two suites whose subject your change touches. When it prints `no feature guards <path>`, grep `scripts/verify/suites/` for the feature's terms.
2. While you edit, run only those suites: `make verify SUITE=<suite>`, one or two at a time.
3. When a check fails, read the evidence in `build/verify/runs/<run-id>/<suite>/` before you change code: `output.log`, `results.json`, and `app-logs/<sandbox-id>/app.log`. Then rerun only that suite.
4. Treat a FLAKY verdict as a bug. A FLAKY check passed only in a rerun, so it depends on timing. Find the cause. Do not rerun until it shows green. Before you treat a failed or FLAKY check as a regression, read its known-flake record: `@known_flake(...)` beside its `@e2e(...)`, or a harness record in `scripts/verify/sandbox.py`. `run.py` prints it under the check's line. A FLAKY check with no record that excuses it fails the run and the gate ("Known flakes" in `scripts/verify/README.md`). When it is a known flake, follow its remedy, and write the `seen` value that `run.py` prints into the record.
5. Before the landing, run `scripts/pick-checks`: it prints each check that the branch needs. Unless the branch changes only documents, rebase onto the current `master`, and run `make verify` with no `SUITE`: every suite except the perf suites (`perf_*`). All must pass, and `make verify-gate` must pass. Keep the default of 6 jobs: on an idle Mac, 10 jobs took longer and gave more flaky checks.
6. When `make verify` fails, tell the user the run id and the failed checks. Between two runs of a failed suite, always change code. When the issue "Full verify failed on master" is open, read it before you start work.

A check that uses a fake hover (`sandbox.act('hover', ...)`) can fail while the user moves the real pointer over the Sandbox's App Window. `interface_font_size` and `hover_labels_sidebar` have such checks. When one of them fails, rerun that suite alone before you treat the failure as a regression, and say so in your report.

AGENTS.md also requires `make build` and `make test` to pass when a feature is done. After the rebase onto `master` and the push, `make local-check` runs `make test` again and posts the status `local/macos` that the PR waits for.

## Lands alone

A change that a later repair cannot take back lands in a PR of its own, before the rest of its feature:

- a new step of the state database, in `StateDatabase.swift`: an older app then meets a file that a newer one migrated.
- a change of the Host Server protocol, which adds a folder to `Fixtures/Protocol` (ADR 0086): the Mac app, the Host CLI and the phone update at different times.

`scripts/pick-checks` names the files of such a change with `LANDS-ALONE`.

## Merge

"Rebase and merge": `gh pr merge --rebase --match-head-commit <sha>`, so that only the commit that was checked can merge. Each commit of the branch stays on `master`, so each one is a change that works.

## Full run

`make full-run` reports itself: it claims the newest commit of `master`, and when it ends it writes the commit status `good-to-ship` and the issue "Full verify failed on master". Run it as a background task, on an idle Mac: it waits up to 3.5 hours while another `make verify` runs. `python3 -I scripts/good_to_ship.py last-good` names the newest commit that passed.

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

Run `scripts/verify/doctor.sh` first, and again whenever a run looks wrong. It is read-only. It checks that `TMUX` and `TMUX_PANE` are not set, that no other verify run is busy, and it shows the Debug app, the latest run id and the gate status. Exit 1 means do not start a run yet.

When `launch` says `the driver sees no SwiftUI elements`, the app copy did not build its accessibility tree. The checks need no Accessibility permission: when `MUXIFY_TEST_DRIVER` is set, the Debug app asks itself for its role as an accessibility client ("Accessibility tree" in `scripts/verify/README.md`). Read the `app.log` tail in the message.

## Drive

Each feature file in `docs/verify/` names its suites, the source files that they guard, and the `Sandbox` calls that drive it. Start from `docs/verify/README.md`. Prove a behaviour with a Swift test when you can. An e2e check proves one entry of `scripts/verify/catalogue.json` and names it, `@e2e('seam:tmux-client')`; when the entry has its limit of checks, extend its check ("The budget" in `scripts/verify/README.md`). In a new check, reach the app only through `Sandbox` (`act`, `tmux_ok`, `open_palette`, `run_command`, `show`, `wait_rows`) and accessibility identifiers. Follow "Add a check" and "Do not take focus" in `scripts/verify/README.md`.

## Evidence

- A run through `make verify` keeps its proof in `build/verify/runs/<run-id>/`: `run.json`, and per suite `output.log`, `results.json` and `app-logs/<sandbox-id>/`. Reruns go to `<suite>.rerun/` and `<suite>.alone/`. The page `build/verify/reports/<run-id>.html` shows each check. Nothing deletes these.
- A suite that passes but takes longer than its limit in `scripts/verify/timing.json` gets a `SLOW` line, and `run.json` keeps it in `slow`. Now this is only a warning. Give each `SLOW` suite in your report ("The time limits" in `scripts/verify/README.md`).
- The first output line names the run id and the seed of its random check order: `run <run-id>: N suites, J jobs, seed S, evidence in ...`. `make verify ARGS="--seed S"` runs the same order again. A check that fails in one order and passes in another is an order bug: fix the check that leaves its state behind. The last lines give the verdicts and `report: <path>`.
- In your report, give the run id, the suites, the verdict of each failed or FLAKY check, and the evidence path.
- Prove what the user sees: rows in a dump, tmux state, a file the app wrote. A screen picture comes from `sandbox.act('snapshot', ...)`, never from a screen capture.
- Only a full run counts for the gate. `make verify-gate` passes when the last full run passed on exactly the files of now. Docs, agent files, tool scratch folders and the shared scripts that check, mark and release a commit do not count (`UNREAD` in `scripts/verify/gate.py`).

## Cleanup

Each suite tears down its own Sandbox: the app, its tmux clients and its tmux server, by PID. The next `Sandbox` sweeps the roots of dead runs in `/tmp/muxify-verify/`. `make verify` then unregisters the build copies. Cleanup keeps `build/verify/runs/` and `build/verify/reports/`.

When you start a process outside `Sandbox`, stop it by its PID. Before any `kill-server` or other destructive tmux step, run `tmux display -p '#{socket_path}'` in the same environment, and continue only when the path is inside your run directory. The user's default tmux server and `/Applications/Muxify.app` are the user's live work: leave them as they are.

## Helpers

- `scripts/verify/pick-suites.py [PATH ...]` prints the features and suites that guard the changed files, or the paths you give.
- `scripts/verify/pick-suites.py --check` fails when a suite in `scripts/verify/suites/` is in no feature file. Run it after you add or rename a suite, and add the suite to its feature file.
- `scripts/verify/doctor.sh` is the read-only readiness check.

Keep the map true to the app: a change of a feature also changes its feature file.
