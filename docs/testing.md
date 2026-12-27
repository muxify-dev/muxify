# Testing

`docs/test-strategy.md` says which kinds of test exist, what each one
catches, and when each one runs. This document says how to write and run them.

Run the normal suite with `make test`. It runs the app, MuxifyCore and CLI
tests in one `xcodebuild test`, so MuxifyCore compiles once. Live SSH tests
are skipped unless you provide a destination with working key authentication
and a verified host key.

`swift test` runs only the CLI tests.

`swift test --package-path Packages/MuxifyCore` runs only the tests of the
MuxifyCore package: Topic records and plans, Worktrees, the Config and tmux
parsing. It needs neither Xcode nor libghostty.

`make test-linux` runs both of these on Linux, in Docker (OrbStack on a Mac)
with the Swift image of `make host-cli`, git, tmux built from the release that
Homebrew gives the Mac, and `MUXIFY_REQUIRE_TMUX=1`. It uses the host's
architecture; `TEST_LINUX_PLATFORM=linux/amd64` picks another. When the host's
resolver does not answer for the Ubuntu mirrors, add
`TEST_LINUX_DOCKER_ARGS="--dns 1.1.1.1"`.

## Prove each behaviour once

Prove each behaviour once, at the cheapest layer that can see it. An e2e check
in `scripts/verify/` proves only what needs the running app: drawing, focus,
gestures, and tmux→app wiring. A Swift test proves the rest.

When a Swift test and an e2e check prove the same thing, keep the Swift test
and remove the check. CI runs `make test-linux` on a pull request, and `make test`
too on `master`. `make local-check` runs `make test` for a pull request on your
Mac and posts the result to GitHub (`docs/test-strategy.md`). `make verify` never
runs in CI.

## Which e2e checks exist

Swift tests prove that the code is correct. E2e checks prove only that the
parts are connected: a check assumes that the logic is right, because a Swift
test proves it, and asserts one visible result for each way through.

`scripts/verify/catalogue.json` lists what only the running app can show, each
entry with the most checks it may have:

- **Seams** (`seam:`), where the app meets a program or a file outside its own
  code: tmux, Ghostty, the CLI, a Host, an Agent's hooks, WebKit, Sparkle, git,
  macOS.
- **Journeys** (`journey:`), one user path across many seams for each main
  area, such as the life of a Topic. A journey is also the smoke check of its
  area.
- **Mechanisms**, one way of input (`gesture:`), layout (`drawing:`) or focus
  (`focus:`). One check loops over all the targets of its mechanism, in a table.
- **Speed limits** (`perf:`). Each is a check of a perf suite, which runs
  alone after every other suite, so it measures the app and not the load
  ("Run checks" in `scripts/verify/README.md`).

A new behaviour needs a test:

1. If a Swift test can see it, write a Swift test. Done.
2. Find the catalogue entry that the behaviour uses. If it exists, extend that
   entry's check with a row of its table, or extend its journey.
3. If no entry fits, add one to `catalogue.json` with its limit, in the same
   change. The reviewer then sees a new kind of seam, not one more check.

`make test` enforces this with `scripts/verify/budget.py`. Every e2e check
names its entry (`@e2e('seam:tmux-client')`), with no exception for older
checks, an entry must stay within its limit,
and the number of checks must equal `checks` in `scripts/verify/budget.json`.
See "The budget" in `scripts/verify/README.md`, and ADR 0123.

## Tests run in parallel

All three test bundles are parallelizable, locally and in CI, and xcodebuild
picks the worker count. Test classes run at the same time in separate
processes; the tests of one class run in order, in one process. So every test
owns its state:

- **Its tmux server.** Start it with an explicit socket (`-S`) and a
  `TMUX_TMPDIR` in a unique folder, such as `TestDirectory()` or a
  `/tmp/mx…-<UUID>` folder, and remove `TMUX` and `TMUX_PANE` from the
  environment of every process it starts.
- **Its temporary folder.** Make a new one with a UUID in its name, and remove
  it when the test ends.
- **Its UserDefaults suite.** Give the subject a fresh suite and remove it when
  the test ends, as the `WorkspaceStore` and `AppWindows` tests do with
  `isolatedDefaults()`. Do not save and restore keys of `UserDefaults.standard`:
  another process can read them in between.
- **Its file descriptors.** Close each pipe end it makes, and let go in its
  tearDown of what holds a descriptor, such as servers and clients: XCTest keeps
  every test case to the end of the run, and on Linux a `Process` that nobody
  calls `waitUntilExit()` on is never freed, so a pipe left to deinit stays open.
  `CLIIntegrationTestCase` and the MuxifyCore classes that start a real tmux
  server run `DescriptorCheck` (MuxifyTestSupport), which fails a test that
  ends with more open descriptors than its class started with.

A test never writes a fixed path that another test reads.


## Wait for a signal, with the shared wait

A test waits for what it asserts, never for a fixed time: a busy machine can
overrun any sleep. Wait with the shared waits of `MuxifyTestSupport`, which all
three test bundles import, never with a private polling loop:

- `eventually("the hook did not run") { … }` looks at its condition every
  20 ms for up to 10 s (`timeout:` names another time) and fails the test with
  the message if it never holds. Called on the main thread, the sync form runs
  the main run loop between looks, so main-queue work can happen. An async test
  gets the async form.
- `settled("the subscription did not settle") { recorder.items }` waits until
  no new item has come for a quiet period (1.2 s, `quiet:`), up to a deadline,
  and returns the items it saw.
- `waitForTheMainQueue()` waits until the main queue has run the work queued
  on it before the call, such as the update SwiftUI queued for a change. A view
  test calls it where it would otherwise run the run loop for a short time. It
  works only in synchronous code: an async test or setUp runs in a job of the
  main queue, which runs nothing else until the job ends.

Both report a timeout through `fail:`, which defaults to `XCTFail`; a test of
the waits themselves passes its own. A caller that reports the timeout itself
after the wait, by the wait's result, an assert or an error with more to say,
passes `fail: ignoreTheTimeout`.

### Sleep only before asserting an absence

A test never sleeps for a fixed time before asserting that something happened:
it waits for that thing. A fixed sleep (`Thread.sleep`, `Task.sleep`, `usleep`,
`sleep(`, or a run of the run loop with `run(until:)` or `run(mode:before:)`)
is allowed only before asserting that something did *not* happen, where no
signal can come. Say so with an `// absence:` comment, on the sleep's line or
just above it, that names what does not happen:

```swift
// absence: a stopped watch fires nothing for a write.
Thread.sleep(forTimeInterval: 0.5)
XCTAssertEqual(events, [])
```

`make test` runs `scripts/check-test-sleeps.sh`, which enforces this rule. It
fails on a fixed sleep without the marker in the app, MuxifyCore and CLI test
bundles and in `MuxifyTestSupport`, and prints each one's file, line and the
rule. The shared waits' own poll and the `VirtualScheduler` with its tests
are exempt: a sleep on a `VirtualScheduler` waits for `advance`, not for a
time. A sleep in a shell or Python script that a test hands to tmux or a
shell, such as `exec sleep 600`, is not a Swift sleep and passes.

### Assert on elapsed time only where speed is the behaviour

A test asserts on how long something took only where speed is the behaviour
under test, such as "two 2 s runs at the same time" taking less than the 4 s
they take one after the other. Elsewhere, wait for the result and assert on
it. A bound that stays goes through `scaled(_:)` and is at least 4× what a
correct run takes, so a busy machine cannot miss it and only the bug can. A
lower bound, such as "it waited the whole timeout", cannot fail on a slow
machine and needs neither.

### The time scale

`MUXIFY_TEST_TIME_SCALE` multiplies every deadline and quiet period of the
shared waits. Unset, empty, not a number or below 1 means 1, so a local run
fails fast. CI's test steps set it to 3, as a CI runner is slower and busier
than a Mac. `make test` forwards it to the test process (as
`TEST_RUNNER_MUXIFY_TEST_TIME_SCALE`), and `make test-linux` passes it into
Docker, so `MUXIFY_TEST_TIME_SCALE=3 make test` waits as CI waits. A bound on
elapsed time that a test keeps, where speed is the behaviour under test, goes
through `scaled(_:)` too.

The e2e checks have their own scale, `MUXIFY_VERIFY_TIME_SCALE`, with the same
rules. "Run checks" in `scripts/verify/README.md` says what it scales.

## The app's time goes through its Scheduler

The app reads the time and waits only through a `Scheduler`
(`Sources/Muxify/App/Scheduler.swift`), so a test can run a timer or a delay
at once instead of waiting for it:

- `scheduler.now` in place of `Date()`;
- `scheduler.after(_:_:)` in place of `asyncAfter`, and
  `scheduler.every(_:_:)` in place of a repeating `Timer`. Both return a
  `Scheduled`, whose `cancel()` stops the work;
- `try await scheduler.sleep(for:)` in place of `Task.sleep`.

The app runs on `SystemScheduler.shared`, the real clock. `WorkspaceStore`
takes a `scheduler:` and gives it to the models it makes, such as the Git
View, the palette and the Hint hold. A SwiftUI view reads `\.scheduler` from
its environment; the App Window sets it to the store's. An AppKit view gets it
from its owner.

A test gives the subject a `VirtualScheduler` (`Tests/MuxifyTests`). Its time
moves only with `advance(by:)`, which runs each piece of work that falls due,
in time order and at its own time:

```swift
let clock = VirtualScheduler()
let store = WorkspaceStore(configStore: config, visitStore: visits, scheduler: clock) { _ in link }
clock.advance(by: .seconds(5))
```

`advance` resumes a sleep that falls due but does not run its task: the task
goes on in a later job of the main queue. A synchronous test then calls
`waitForTheMainQueue()` (`MuxifyTestSupport`), which returns after the job that
`advance` queued. An async test awaits the task, or `Task.yield()` when the task
is on the main actor.

`make test` runs `scripts/check-clock.sh`, which enforces this rule. It fails
on `Date()`, `Date.now`, `Date.init` as a value, `Date(timeIntervalSinceNow:)`,
`asyncAfter`, `Timer.scheduledTimer`, `Timer(`, `Task.sleep` and
`makeTimerSource` in `Sources/Muxify`, and prints each one's file and line.
`SystemScheduler.swift` and the Debug-only `App/TestDriver.swift` are exempt.
Elsewhere, keep the real clock only for real wall-clock data, such as a
Diagnostics log stamp, with a `// clock:` comment that says why, on the line
or just above it:

```swift
// clock: a sample file is named by the real time.
let name = "\(reason)-\(stamp.string(from: Date())).txt"
```

JavaScript's `Date.now()` in a page script passes. MuxifyCore is not searched.
`Tests/ReleaseTests/test_check_clock.py` tests the lint.

## The fake link keeps the real link's contracts

Most store tests run on `FakeEnvironmentLink` (`Tests/MuxifyTests`). If the
fake does not do what the real link does, such a test passes on a case that
never happens. So the fake has a model of what it links to, and contract tests
check the model against the real links:

- `FakeTmux` is a tmux server in memory: Sessions, Windows, Panes and Clients,
  with the ids that a new server gives. A view command changes it, and so do
  its verbs for a change from outside the app, such as `newSession` or
  `attachScreen`. Each change comes as the event that `LocalEnvironmentLink`
  sends for it, after the command returns. A command on a target that is gone
  fails with tmux's own error.
- `FakeEnvironmentLink.local(tmux:topics:)` is made as `LocalEnvironmentLink`
  is. `FakeEnvironmentLink.host(tmux:topics:)` is made as `HostEnvironmentLink`
  is, and `serve`, `stopServer` and `serverCannotRun` send what its Host Server
  makes it send. With `topics`, a `TopicStore` in the test's folder, a write of
  the records comes as their `topics` event.

`LinkContractTests` runs each contract as one script on the link interface:
on the fake, and on the real link. The real link is `LocalEnvironmentLink` on
a throwaway tmux server, or `HostEnvironmentLink` through pipes to a Host
Server in the test process. Each run returns what a store would see, and the
two must be equal. When they differ, fix the fake. When the real link looks
wrong, report it.

Each contract test names the `EnvironmentEvent` cases that it proves in its
`covers:` list. `make test` runs `scripts/check-link-contracts.sh`, which
fails when a case is in no `covers:` list and names the case. A new event thus
comes with its contract test in the same change.
`Tests/ReleaseTests/test_check_link_contracts.py` tests the lint.

A fake without `tmux` and `topics` does what the test tells it: its reads fail
`notReady`, and the test sends the events itself with `initial` and `send`.
The contracts do not check events that a test sends this way. For example, no
real link sends `snapshot`: only such a test does.

## A hung test fails on its own

A test that hangs fails by itself instead of using up the CI step, and the
other tests go on:

- `make test` and `make test-stress` run `xcodebuild test` with test timeouts
  on and a default execution time allowance of 120 s. A test that runs longer
  fails with xcodebuild's timeout report (XCTest rounds an allowance up to a
  whole minute).
- `make test-linux` runs each `swift test` call, MuxifyCore and the CLI, under
  `timeout` with 20 minutes. A timeout fails that package, the output names it
  (`swift test for core timed out`), the next package still runs, and the run
  exits non-zero.

A test that needs more than 120 s says why in a comment and raises its own
allowance, with `executionTimeAllowance` in its `setUp`. It does not raise the
default.

## A failed test runs again and is named FLAKY

`make test` and `make test-linux` run a failed test twice more, on your Mac
as in CI, and name every test that passed only on a retry FLAKY. A FLAKY test
fails the run unless its record excuses it, so a flake is fixed, not hidden,
and a local run gives the verdict that CI gives. `MUXIFY_TEST_RETRIES=<n>`
sets another count, and `MUXIFY_TEST_RETRIES=0` turns retries off. A stress
run never retries.

- `make test` runs `xcodebuild test` with `-retry-tests-on-failure` and
  `retries + 1` test iterations.
- `make test-linux` runs each package through `scripts/swift-test-retries.py`.
  After a failed attempt it reruns, `retries` times at most, only the classes
  that failed, with `swift test --filter`. After a crash or a timeout, which
  leave no complete result, it reruns the whole package. It keeps each
  attempt's output and a record of each test's attempts in
  `build/test-linux`.

A test that failed every attempt fails the run. A test that failed and then
passed is FLAKY, and it fails the run too, unless its known-flake record
excuses it (below). With retries on, both targets then run
`scripts/report-flaky-tests.py`, passing or failing: it reads the result
bundle through `xcresulttool` on macOS and the wrapper's record on Linux, and
prints a GitHub `::error` for each FLAKY test with the failure message of its
failed attempt, or a `::warning` when a record excuses it, and a line in a
"Flaky tests" section of the step summary. It exits 1 when a FLAKY test has
no record that excuses it. When no test was FLAKY it prints nothing.

A FLAKY test is a bug to fix, not noise to ignore: stress the test (below)
until it fails on your machine, and fix its cause.

## Known-flake records

When you cannot fix a flake yet, write a known-flake record at the test. A
record is a debt, not a permission. `scripts/known_flakes.py` defines it, and
`make test` lints every record.

- An e2e check gets `@known_flake(...)` from `scripts/verify/sandbox.py`,
  beside its `@e2e(...)`. A failure of the harness that any check can show,
  such as an app launch, gets the decorator on the harness function that
  raises it.
- A Swift test gets a block of `// known-flake <field>: <value>` lines just
  above its `func test...`. XCTest has no place for data that a script reads
  without a build, and a registry beside the tests is a place that the agent
  who opens the test does not look.

Each record has these fields:

- `symptom`: a regular expression that the failure's message matches.
- `cause`: the known or suspected cause. In Swift, write the certainty in
  brackets: `// known-flake cause (likely): ...`.
- `certainty`: `known`, `likely` or `guess`.
- `remedy`: what to check before a rerun, what to do, and when the failure is
  a regression and not the flake.
- `reruns`: 1 or 2, the reruns that it may need.
- `seen`: the date of the last failure and its evidence, such as
  `2026-12-05 run 20261205-121741-ff9e23` or `2026-12-05 CI 47514994524`.

A FLAKY e2e check or Swift test passes the run only when it has a record,
its first failure matches the record's symptom, and it passed within the
record's reruns. Any other FLAKY verdict fails `make verify`, the verify gate,
`make test` and `make test-linux`. When a test with a record fails,
`run.py` and `report-flaky-tests.py` print the record and the `seen` value to
write.

The lint fails a record that misses a field, has a field that is not valid,
is not at a test, or was last seen more than 30 days ago (`STALE_DAYS`). A
flake that has not failed for 30 days of full runs, about 200 runs here, is
gone or too rare to excuse: delete its record.

Before you treat a failure as a regression, read the test's record, if it has
one, and the harness records in `scripts/verify/sandbox.py`. A failure that
does not match the symptom is a new failure.

## Stress a flaky test

A test that passes on a Mac and fails in CI often depends on what CI changes: a
slower, busier machine and another number of test workers. A stress run makes
those differences on purpose, so the test fails on your machine instead of on
master.

`make test-stress` runs `make test`'s `xcodebuild test`, without the lints and
the Python unittests, with:

- the time scale 3, as CI sets it;
- a CPU hog that keeps every core busy for the whole run
  (`scripts/with-cpu-hog.sh`), stopped by PID when the run ends, also when it
  fails or is interrupted;
- twice as many parallel test workers as the Mac has cores;
- 5 iterations that stop at the first failure (`-run-tests-until-failure`).

It never retries, so a pass means no test failed. A failed run prints each
failure's message and line, as `make test` does, and exits with the test run's
status. `STRESS_ITERATIONS` sets the number of iterations, and `STRESS_ONLY`
names one test target, class or test, as `-only-testing` takes it:

```sh
make test-stress STRESS_ONLY=MuxifyCoreTests/EventuallyTests STRESS_ITERATIONS=50
```

`make test-linux STRESS=1` is the same stress run on Linux: the time scale 3,
the CPU hog inside the container, and `STRESS_ITERATIONS` runs of `swift test`
that stop at the first failure. `STRESS_FILTER` passes `swift test --filter`,
and `STRESS_PACKAGE` chooses `core` (MuxifyCore), `cli` or `both` (the
default):

```sh
make test-linux STRESS=1 STRESS_PACKAGE=core STRESS_FILTER=EventuallyTests STRESS_ITERATIONS=50
```

A fix to a flaky test is proven by 50 iterations of its class under stress, on
the platform where it failed. A single pass of `make test` proves nothing about
a flaky test.

### Stress a branch in CI

The `Stress tests` workflow (`.github/workflows/stress.yml`) runs both stress
runs on CI's own runners, where the differences are: `make test-stress` on the
macOS runner of the release workflow's `test` job, and
`make test-linux STRESS=1` on the runner of its `test-linux` job, with the same
setup and caches. It never retries, has read-only permissions and no secrets,
and packages and publishes nothing.

- Before the merge, add the `stress` label to the pull request. The workflow
  runs when the label is added and again on each push while the label is on.
  For another run of the same commit, open the run and choose "Re-run all
  jobs". Remove the label to stop stressing the branch.
- After the merge, run it from the Actions tab: choose `Stress tests`, then
  "Run workflow". GitHub offers this only for a workflow on the default
  branch. The optional inputs are `only` (macOS, as `STRESS_ONLY` takes it),
  `filter` (Linux, as `STRESS_FILTER` takes it) and `iterations` (both, as
  `STRESS_ITERATIONS` takes it; empty means 5).

## Live SSH test

The live tests (`LiveSSHTests` and `LiveHostCLITests`) skip unless
`MUXIFY_SSH_TEST_HOST` and `MUXIFY_SSH_TEST_USER` name a host. A plain
`make test` and CI do not set them, so they skip there.

`make test-live-linux` runs them on OrbStack. It runs `make host-cli`, then for
arm64 and then amd64 (through Rosetta) it creates a throwaway Ubuntu machine with
a unique `muxify-live-…` name, installs tmux, git and curl, runs only the live
tests over SSH as `<machine>@orb`, and deletes the machine, also when a step
fails. It never uses or changes your own machines. Without `orb` on `PATH` it
prints a skip message and exits 0.

For any other host, set the variables yourself (use its actual Linux username):

```sh
TEST_RUNNER_MUXIFY_SSH_TEST_HOST=ubuntu.orb.local \
TEST_RUNNER_MUXIFY_SSH_TEST_USER="<user_name>" \
TEST_RUNNER_MUXIFY_SSH_TEST_IDENTITY="$HOME/.orbstack/ssh/id_ed25519" \
  make test
```

`TEST_RUNNER_` forwards these variables through Xcode to the test process.
`MUXIFY_SSH_TEST_PORT` is optional; without it, SSH config supplies the port
(otherwise 22). The live connection reads normal SSH config and forwards the agent.
Set `TEST_RUNNER_MUXIFY_SSH_TEST_REQUIRE_AGENT=1` to also verify the remote
forwarded socket can reach your agent (requires server support).

The SSH test uses the production SSH attachment, command and event paths.
It checks terminal type/true-color capabilities, client targeting, Window/Pane
mutations, Browser and Agent metadata, detach, connection-loss detection and a
fresh connection with state preserved, and background SSH shutdown that leaves
tmux Sessions and a sibling SSH connection running. Unit tests check cleanup
thread/order and deferred quit replies.
App Window tests check Environment deduplication, focused/originating-window
routing, live ⌘N and Focus Terminal overrides, native window-cycle shortcut
pass-through and isolated Browser views in hidden disposable native windows,
without starting Ghostty or connecting to tmux.
The SSH test creates and removes its own isolated remote tmux server; existing Sessions,
Agent configuration and SSH setup are left alone. It does not exercise Ghostty
rendering or the app's UI reconnect scheduler.

The Host CLI test runs the app's install over the production SSH script lane,
expects `installed <version>` and `~/.local/bin/muxify --version` to print
`build/host-cli/version`, runs the install again and expects `current`, then runs
the phone's commands (`environment show`, `topic new/show/rename/note/
add-session/session-paths/settle/reopen/start-fresh`, `browser open`) with that
`muxify`, each with JSON that names the Topic, and expects `browser tabs` to exit 1.
It gives the remote side its own `HOME` and tmux server under a fresh temporary
directory, and removes both.

The Host CLI test needs `make host-cli` first and fails with "run make host-cli"
without it. It serves `build/host-cli/` from the Mac with `python3 -m http.server`;
the host fetches it from `MUXIFY_SSH_TEST_SERVE_HOST`, by default
`host.orb.internal` (OrbStack's name for the Mac, served on loopback only). For
another host, set it to the Mac's address; the server then listens on every
interface.

## Developer Tools test

Set `TEST_RUNNER_MUXIFY_TEST_WEBKIT=1` when running desktop tests to also check
the real Developer Tools frontend, page-state preservation, docking across Tab
host changes and inspector cleanup. This test opens disposable native windows.
