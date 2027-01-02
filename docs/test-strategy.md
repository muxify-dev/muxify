# Test strategy

This document says which kinds of test exist, what each kind catches, and how
to choose one. `docs/testing.md` says how to write and run the Swift tests, and
`scripts/verify/README.md` says how to write and run the e2e checks.

The rules that a machine can check are in the code that checks them, and
`make test` runs that code: `scripts/verify/budget.py`, `scripts/verify/run.py`,
`scripts/known_flakes.py`, `scripts/check-clock.sh`,
`scripts/check-link-contracts.sh` and `scripts/check-test-sleeps.sh`.

## Rules for both apps

These rules hold in this repo and in
[Muxify Mobile](https://github.com/muxify-dev/muxify-mobile). Its
[test strategy](https://github.com/muxify-dev/muxify-mobile/blob/master/docs/test-strategy.md)
links here and adds only what is particular to the phone. Change a shared rule here, not there.

1. **Prove each behaviour once, at the cheapest layer that can see it.** A new
   behaviour gets a unit or harness test when one of them can see it.
   Otherwise, it extends the e2e check of its catalogue entry. Only a new kind
   of seam gets a new entry.
2. **Prove the test, not only the code.** When a test replaces an e2e check or
   proves a fix, break the code, see the test fail, and then repair the code.
   For a flake fix, give the counts before and after (for example 1 of 30,
   then 50 of 50).
3. **Make each repeated correction a lint.** When agents break a rule again
   and again, make it a check in the fast test command (`make test` here, `pnpm
   lint` on the phone). Its error message names the fix.
4. **Fix a flake at its root cause.** A flaky check is a bug in the app, the
   check or the environment. Find the first place where the run went wrong,
   in the evidence that the run kept, and fix it there. A retry, a longer
   wait or a sleep that only hides the flake is not a fix.
5. **Ask whether a flake needs a test seam.** When the cause is a dependency
   that the check does not test (a signal from the OS, the pointer, the
   pasteboard, the load of the Mac), the check can fail for a reason that has
   nothing to do with what it proves. Then make a test seam: in Debug builds
   only, the run gives a fixed value at the one place where that dependency
   enters the app, and the app's log says that the test seam is on. The checks
   that test that dependency on purpose keep the real one. Record each test
   seam in an ADR. A test seam is not the catalogue kind `seam:` of rule 1,
   which is a place where the app meets another program.
6. **A time limit holds the load that the run itself makes.** A suite's
   limit is about 1.5 times its median time in full runs, so the load of the
   suites that run beside it is in the limit. The run does not judge a suite's
   time only when work outside the run loads the Mac. Each app sets that bar
   from its own full runs: here, 3 times the CPU cores, because 6 suites at the
   same time load the Mac to 1 to 2 times its cores (`JUDGE_LOAD` in
   `scripts/verify/run.py`); on the phone, the CPU cores, because its suites run
   one at a time on each simulator
   ([e2e/timing.py](https://github.com/muxify-dev/muxify-mobile/blob/master/e2e/timing.py)).

## Desktop

The rest of this document is about this repo.

### The layers

From the cheapest to the most expensive. Each layer catches a class of bug
that the cheaper layers cannot see. A bug gets to `master` only when it goes
through a hole in each layer.

| Layer | It catches | Its holes |
|---|---|---|
| Lints | A broken rule of the test system itself | Everything about behaviour |
| Unit tests | A wrong result of one type or function, with fakes and a virtual clock | Wiring between parts; the real other side |
| Contract tests | A fake that does not behave like the real thing it replaces: the same script runs on both | A part of the real side that no contract covers |
| Harness tests | A wrong behaviour of many parts together, in the process, with fakes at the edges | Real drawing, focus, gestures, other programs |
| e2e checks | A wrong behaviour that only the running app shows: a seam with another program, a user journey, a gesture, drawing, focus, speed | Paths that no check walks; bugs that need a real remote system |
| Live tests | A wrong behaviour against a real remote system (SSH to a real Linux Host, `make test-live-linux`) | They run only when someone starts them |

### When each layer runs

| When | What runs | Does it block? |
|---|---|---|
| While you edit | The unit and harness tests of the area, and one or two e2e suites | No |
| Each PR, in CI | `make test-linux`: the CLI and MuxifyCore on Linux (`.github/workflows/release.yml`) | Yes |
| Each PR, on a Mac | `make local-check`: `make test` and `make test-release`. It posts the result as the commit status "local/macos", which CI leaves pending until then. For a PR from a fork, or with the label `macos-ci`, CI runs these tests on GitHub's macOS runners | Yes |
| Each push to `master`, in CI | The same macOS tests on GitHub's macOS runners, as two parallel jobs: `make test-scripts` (lints and the scripts' tests) and `make test-swift` (unit, contract and harness tests), and `make test-linux`. They run again on the commit of each publish | The publish jobs wait for them |
| Each Tip Build, in CI, before `cli-latest` | The phone's Host Server contract: the `host-server-contract` job runs [e2e/host-server-contract.test.ts](https://github.com/muxify-dev/muxify-mobile/blob/master/e2e/host-server-contract.test.ts) of muxify-mobile `master` against the Linux Host CLI of its commit | Yes, `publish-cli` waits for it |
| Before the merge | Every suite except the perf suites: `make verify`, on the branch rebased onto the current `master`. The verify gate must pass. `scripts/pick-checks` leaves it out for a branch that changes only documents | Yes, by the rule in `AGENTS.md` |
| When the human starts it, on `master` | The full run, every suite and the perf suites too: `make full-run` (`scripts/full-run.sh`, which runs `make verify-all`). It shows its result on the commit as the status `good-to-ship`. A failed check opens the issue "Full verify failed on master". A FLAKY check goes to its own issue (`Flaky: <check>`, see `scripts/verify/README.md`). At the end of a feature, `make full-run-status` says how old the last full run is. When it is more than 1 day old, the agent proposes the `green-main` skill to the human, and the human decides | No, it opens an issue. A commit that passed is published |

A partial run (the suites that `scripts/verify/pick-suites.py`
picks) does not see a break between two features, or a break that shows only
in one order of suites. So it is a tool while you edit, not the merge gate.
Only a run of every suite that is not a perf suite counts for the verify gate
(`scripts/verify/gate.py`). The perf suites run alone and measure speed, so
they run in the full run of `master` on an idle Mac, not before each merge.

### Why a Mac runs the macOS tests of a PR

GitHub often has no macOS runner: from 2026-11-20 to 2026-12-27, 21% of the
macOS jobs of both apps got none, and GitHub cancelled them, mostly after 15
minutes. So `make local-check` runs them on a Mac. It refuses a checkout with
changes that are not committed, and a branch that is behind
`master` on GitHub. One check runs at a time on a Mac.

The status is as honest as the person or agent who runs it, as `make verify`
is. A Mac also does not show what a clean checkout and the Xcode of the
releases (`DEVELOPER_DIR` in `.github/workflows/release.yml`) show. The run on `master` does,
before anything is published.

### The largest open hole

A person can publish a commit of `master` that no full run has passed. The app
installs the Host CLI from `cli-latest` when it connects to a Remote
Environment, so a break in that commit gets to users of the Host CLI too.
`make publish` shows what the full run has not seen before it asks. `make verify`
before the merge closes this hole for a break that the suites see. The perf
suites wait for the full run.

The phone (muxify-mobile) installs the Host CLI from `cli-latest` too, and no
suite here runs the phone's client. So the `host-server-contract` job runs the
phone's contract against the Host CLI of each Tip Build, and
`publish-cli` waits for it. A change of the protocol that the phone does not
understand stops the publish, not the merge: phones keep the last `cli-latest`
that passed. When you change the protocol on purpose, merge the change here,
then change the contract, the fake and the pinned desktop commit
([src/ssh/__fixtures__/host-server.commit](https://github.com/muxify-dev/muxify-mobile/blob/master/src/ssh/__fixtures__/host-server.commit)) on muxify-mobile `master`, and then
run the failed `host-server-contract` job again: the job checks out the newest
muxify-mobile `master` each time.
