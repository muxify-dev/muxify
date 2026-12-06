# Test strategy

This document says which kinds of test exist, what each kind catches, and how
to choose one. `docs/testing.md` says how to write and run the Swift tests, and
`scripts/verify/README.md` says how to write and run the e2e checks.

The rules that a machine can check are in the code that checks them, and
`make test` runs that code: `scripts/verify/budget.py`, `scripts/verify/run.py`,
`scripts/known_flakes.py`, `scripts/check-clock.sh`,
`scripts/check-link-contracts.sh` and `scripts/check-test-sleeps.sh`.

## The layers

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

## The rules

1. **Prove each behaviour once, at the cheapest layer that can see it.** A new
   behaviour gets a unit or harness test when one of them can see it.
   Otherwise, it extends the e2e check of its catalogue entry. Only a new kind
   of seam gets a new entry.
2. **Prove the test, not only the code.** When a test replaces an e2e check or
   proves a fix, break the code, see the test fail, and then repair the code.
   For a flake fix, give the counts before and after (for example 1 of 30,
   then 50 of 50).
3. **Make each repeated correction a lint.** When agents break a rule again
   and again, make it a check in `make test`. Its error message names the fix.

## When each layer runs

| When | What runs | Does it block? |
|---|---|---|
| While you edit | The unit and harness tests of the area, and one or two e2e suites | No |
| Each push and PR, in CI | `make test` (`.github/workflows/release.yml`): lints, unit, contract and harness tests | Yes |
| Before the merge | A partial run: the e2e suites that `.claude/skills/verify/scripts/pick-suites.py` picks for the changed files, on the branch rebased onto the current `master` | Yes, by the rule in `AGENTS.md` |

A partial run does not see a break between two features, or a break that
shows only in one order of suites. Only a full run (`make verify`, every
suite) sees those, and only a full run counts for the verify gate
(`scripts/verify/gate.py`).

## The largest open hole

Each push to `master` publishes a Tip Build and `cli-latest`. The app installs
the Host CLI from `cli-latest` when it connects to a Remote Environment. So a
break on `master` gets to users of the Host CLI before a full run can find it.
