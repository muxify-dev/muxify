# Test strategy

This document says which tests exist, what each kind catches, and when each
kind runs. `docs/testing.md` says how to write and run the Swift tests, and
`scripts/verify/README.md` says how to write and run the e2e checks.

Sections 1 to 5 are general. Another product, such as Muxify Mobile, can use
them as they are. Section 6 maps them to the files of this repository, and
section 7 tells how to bring the strategy to a product that has none of it.

## 1. The goal

- **A PR waits only for fast proof.** It waits for CI and for a partial e2e
  run of the suites that its changed files map to. It does not wait for a
  full e2e run.
- **Layers with different holes.** Each kind of test catches a class of bug
  that the cheaper kinds cannot see. A bug reaches `master` or a user only
  when it goes through a hole in each layer (the Swiss cheese model).
- **Few e2e checks, each with a reason.** Prove each behaviour once, at the
  cheapest layer that can see it (the test pyramid). An e2e check exists
  only for what only the running app can show.
- **Each miss is measured.** A bug that went through all the layers is an
  escape. Each escape has a record that names the layer that should have
  caught it, so we know which layer to make better.

## 2. The layers

From the cheapest to the most expensive:

| Layer | It catches | Its holes |
|---|---|---|
| Lints | A broken rule of the test system itself: a direct clock read, a fixed sleep, an e2e check with no catalogue entry, a bad record | Everything about behaviour |
| Unit tests | A wrong result of one type or function, with fakes and a virtual clock | Wiring between parts; the real other side |
| Contract tests | A fake that does not behave like the real thing it replaces: the same script runs on both | A part of the real side that no contract covers |
| Harness tests | A wrong behaviour of many parts together, in the process, with fakes at the edges | Real drawing, focus, gestures, other programs |
| e2e checks | A wrong behaviour that only the running app shows: a seam with another program, a user journey, a gesture, drawing, focus, speed | Paths no check walks; bugs that need a real remote system |
| Live tests | A wrong behaviour against a real remote system (for desktop: SSH to a real Linux Host) | Run only when someone starts them |

## 3. The rules

1. **Prove each behaviour once, at the cheapest layer.** A new behaviour gets
   a unit or harness test when one can see it. Otherwise it extends the e2e
   check of its catalogue entry. Only a new kind of seam gets a new entry.
2. **Each e2e check names one catalogue entry.** The catalogue lists what only
   the running app can show, with a limit of checks for each entry. The kinds
   are `seam` (the app meets another program or system), `journey` (one user
   path across many seams), `gesture`, `drawing`, `focus` and `perf` (speed
   limits).
3. **A file fixes the number of e2e checks.** A lint fails when the count
   differs from the budget file, or when an entry has more checks than its
   limit. So a new check is a decision that a reviewer sees.
4. **Time goes through one clock seam.** App code reads time and starts delays
   and timers only through the clock interface. A lint fails a direct read.
   Tests use a virtual clock and do not wait.
5. **The fake of the other side keeps the real side's contract.** The same
   script runs on the fake and on the real side. When the fake lies, a
   contract test fails.
6. **An e2e check waits for the app, never for the clock.** It waits until the
   UI changes, and one time scale sets all its deadlines. A fixed sleep is
   permitted only to prove that something does *not* happen, with an
   `# absence:` comment. A lint fails any other fixed sleep.
7. **Checks run in a random order, with a printed seed.** A rerun with the
   same seed gives the same order, so a check that fails only after another
   check is an order bug, not a flake.
8. **Speed limits run alone, at the end.** A speed check that runs beside other
   suites measures the load, not the app.
9. **FLAKY fails the run.** A test that fails and then passes in a rerun fails
   the run, unless a known-flake record at the test excuses it.
10. **A known-flake record is a debt, not a permission.** Its fields are
    `symptom` (a regex of the failure message), `cause`, `certainty` (`known`,
    `likely` or `guess`), `remedy`, `reruns` (1 or 2) and `seen` (a date and
    the evidence). It excuses only a failure that matches its symptom and
    passes within its reruns. A lint fails a record that has no value for a
    field, or that nobody saw for 30 days. Then fix the flake or delete the
    record.
11. **Each e2e suite has a time limit.** The limit is about 1.5 times the
    suite's median time on a quiet machine. A suite above its limit gets a
    `SLOW` warning, but only when the load is low enough to judge. Later a
    slow suite fails the run, unless the PR makes the suite faster or raises
    its limit with a reason.
12. **Each escape has a record at a test.** See section 5.
13. **Prove the test, not only the code.** When a test replaces an e2e check or
    proves a fix, break the code, see the test fail, and then repair the
    code. For a flake fix, give the counts before and after (for example
    1 of 30, then 50 of 50).
14. **Make each repeated correction a lint.** When agents break a rule again
    and again, make it a check in the fast test command. Its error message
    names the fix.

## 4. When each layer runs

| When | What runs | Does it block? |
|---|---|---|
| While you edit | The unit and harness tests of the area, and one or two e2e suites | No |
| Each push and PR, in CI | Lints, unit tests, contract tests, harness tests | Yes: a red CI stops the merge |
| Before the merge | A partial run: the e2e suites that the changed files map to, on the branch rebased onto the current `master` | Yes, by the rule in `AGENTS.md` |
| After each merge | A full run on the new `master`, started by the agent that merged | No: it reports |
| When a full run fails | One GitHub issue, "Full verify failed on master", is opened or updated with the run id, the seed, the failed checks and the commits since the last pass. The next full run that passes closes it | No |
| Before a release | Nothing more | No |

- **A partial run** runs the suites that a script picks from the changed
  files. **A full run** runs every suite. Only a full run counts for the
  verify gate.
- **The partial run is on the rebased branch.** A branch that passes alone
  can still break `master` when another branch merged first.
- **The full run after a merge has a lock, and only the newest run waits.**
  While a full run is busy, a new merge does not start a second one. When the
  busy run ends, one full run starts on the newest `master`. So the machine
  runs one full run at a time, and each merge is in a full run soon after it.
- **What partial runs cost.** A break between two features, or one that shows
  only in an order of suites, waits for the next full run. The issue above
  makes that break visible.
- **A pre-push hook warns, and does not block,** when the pushed files have no
  passing partial run of the suites that the script names for them.
- **Releases do not wait for a full run yet.** Look at this again after two
  weeks of full runs show how often `master` is red.

## 5. The records at the tests

Each fact about a test lives at that test, as a record that a script can read.
So a reader sees it where the test is, a lint can check it, and a report can
list all of one kind.

| Record | It says | Who reads it |
|---|---|---|
| Catalogue entry, named by the e2e check | What only the running app can show here | The budget lint |
| Known-flake record | Why this test sometimes fails, and what to do | The runner (it excuses a matching failure), the lint (fields, age) |
| Time limit, for each e2e suite | How long the suite may take | The runner (`SLOW`), the lint (each suite has a limit) |
| Escape record | A bug that went through the layers, and the layer that should have caught it | The report of escapes, the lint (fields) |

**Escape records** (to build). An escape is a bug that a full run, a review or
a user found after its change merged. Its record is at the test that now
reproduces it, and its fields are: the date, the bug, how it was found (full
run, review, user), and the layer that should have caught it. It has two
states:

- **Open:** the bug is not fixed yet. The test is an expected failure, not a
  skip. A skip hides the test. An expected failure fails the run when the
  test starts to pass, so the fix must also change the record.
- **Fixed:** the test passes. The record stays, as the history of that layer's
  holes.

A report lists all the escape records, grouped by the layer that should have
caught them. A lint fails a record that has no value for a field.

Some escapes have no test that can reproduce them, because their layer has no
seam yet (for desktop: the SSH transport has no fake). Write each of these as
a line in the "Escapes with no seam" list of `docs/testing.md`. The line names
the seam that is missing, so the list also shows which seams to build next.

## 6. This strategy in this repository

| Part | File | State |
|---|---|---|
| How to write tests: waits, the Scheduler, contracts, flakes, live SSH tests | `docs/testing.md` | Built |
| The e2e harness: waits, order, speed checks, known flakes, budget, time limits | `scripts/verify/README.md` | Built |
| Catalogue, budget and budget lint (with the `# absence:` lint) | `scripts/verify/catalogue.json`, `budget.json`, `budget.py` | Built: 50 entries, 58 checks, 40 suites |
| Time limits | `scripts/verify/timing.json`, `run.py` (`SLOW`) | Built, warn-only |
| Runner: reruns, alone runs, seeds, FLAKY verdicts | `scripts/verify/run.py`, `run_suite.py`, `test_run.py` | Built |
| Verify gate: the files tree of the last full run | `scripts/verify/gate.py` | Built |
| Known-flake records | `scripts/known_flakes.py`, `scripts/report-flaky-tests.py` | Built |
| Clock, contract and Swift sleep lints | `scripts/check-clock.sh`, `scripts/check-link-contracts.sh`, `scripts/check-test-sleeps.sh` | Built |
| Suite picker for partial runs | `.claude/skills/verify/scripts/pick-suites.py`, `.claude/skills/verify/features/` | Built |
| CI: `make test`, `make test-linux` | `.github/workflows/release.yml` | Built, about 15 minutes |
| The partial-run rule before a merge | `AGENTS.md`, `.claude/skills/verify/SKILL.md` | To write |
| Full run after each merge, with a lock and an issue on failure | — | To build |
| Pre-push hook on the partial run | — | To build |
| Escape records and their report | — | To build |
| Fake SSH transport with contract tests | — | Later. Until then, the live SSH tests run when someone starts them (`make test-live-linux`) |
| `SLOW` fails the run | `scripts/verify/run.py` | Later, after two weeks of warnings |

Every push to `master` publishes a Tip Build and `cli-latest`, and the app
installs the Host CLI from `cli-latest` when it connects to a Remote
Environment. So a break on `master` reaches users of the Host CLI before a
full run can find it. This is the largest hole that the strategy leaves open
for now.

## 7. Bring this strategy to another product

Do these steps in this order. Each step ends in a state that you can check.
Steps 1 and 2 do not need a green e2e run, so do them first.

1. **CI on each PR.** Run the lints, the unit tests and the type check on each
   push. Keep it fast: a few minutes.
2. **Stop the inflow.** Add the catalogue, the budget file and the budget lint
   (rules 2 and 3), so the number of e2e checks stops growing.
3. **Make the e2e run tell the truth.** Fix each failing suite, or give it a
   known-flake record or an open escape record. A red run that everyone
   ignores proves nothing.
4. **Delete and fold e2e checks.** Remove each e2e step that a cheaper test
   already proves, and name that test in the commit. Fold the steps of one
   mechanism into one table-driven check.
5. **Build the lower layers.** Contract tests for each fake of another side
   (rule 5), the clock lint (rule 4), and a harness test that mounts the
   whole app with fakes at its edges, so a behaviour across screens needs no
   e2e check.
6. **Remove the causes of flakes.** Waits on a change, one time scale, no
   fixed sleeps without `# absence:`, a random order with a seed, speed checks
   alone, known-flake records, and FLAKY fails the run (rules 6 to 10).
7. **Time limits for each suite,** warn-only first (rule 11).
8. **The run points** of section 4: the partial-run rule in `AGENTS.md`, then
   the full run after each merge, then the hook.
9. **Escape records** (section 5).
