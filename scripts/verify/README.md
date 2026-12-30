# End-to-end checks

These checks drive a Debug build of Muxify in a sandbox. Each suite is one file in `suites/`. Each check is one `test_` method.

## Run checks

Run every suite except the perf suites. This is the run before a merge, and it counts for the verify gate:

```sh
make verify
```

Run every suite, the perf suites too. This is what the full run of `master` (`make full-run`, `scripts/full-run.sh`) runs, and it counts for the gate too:

```sh
make verify-all
```

Run one suite, or a list of suites:

```sh
make verify SUITE=topics_cards_sidebar
make verify SUITE="topics_cards_sidebar command_palette"
```

`make verify` runs each suite in its own process, and 6 suites at the same time (`run.py`). Set `MUXIFY_VERIFY_JOBS` to change the number. With all suites at the same time, the Mac starts processes so slowly that checks fail by chance. It writes one line when a suite ends. The full output of a suite goes to `build/verify/runs/<run-id>/<suite>/output.log` in the checkout, so runs in two checkouts at the same time do not overwrite each other's logs. When a suite fails, `make verify` also writes that output.

`MUXIFY_VERIFY_TIME_SCALE` multiplies every deadline and quiet period of the harness, as `MUXIFY_TEST_TIME_SCALE` does for the Swift tests (see "The time scale" in `docs/testing.md`). Unset, empty, not a number or below 1 means 1. It scales `wait`, `wait_rows` and the other waits of the sandbox, the driver's timeouts and its own waits in the app, the `tmux_ok` timeouts, the absence sleeps, the bounds on elapsed time, and the runner's progress timeout. On a busy Mac, run `MUXIFY_VERIFY_TIME_SCALE=3 make verify`. In a check, put each deadline, quiet period or bound on elapsed time that the sandbox does not scale for you through `scaled(seconds)` from `sandbox.py`.

The checks that fail run again, in `<suite>.rerun`. A rerun starts when the parallel pass has started every suite and at most 2 suites still run. When a check fails in a rerun that ran beside another suite, it runs once more, alone, after everything else, in `<suite>.alone`. When it passes in a rerun, the last lines name it as FLAKY. `make verify` fails when a check also fails in its last rerun, and that run was alone. It also fails when a check is FLAKY, unless a known-flake record excuses it: the check's first failure matches the record's symptom, and the check passed within the record's reruns, 1 for the rerun and 2 for the alone run too. A full run with a FLAKY check that no record excuses fails the verify gate. A FLAKY check depends on timing: find the cause, do not ignore it.

## Flaky issues

`make full-run` keeps one GitHub issue for each FLAKY check (`scripts/flaky_issues.py`). The issue is the work item of a person who fixes the flake. The same rules hold in muxify-mobile.

- The issue has the label `flaky` (the run makes the label when it is missing), the title `Flaky: <check>`, and the marker `<!-- muxify-flaky: <check> -->` in its body. The `<check>` is the check of `run.json` without its package: `<suite>.<Class>.<test_name>`. The run finds the issue by the marker, so a check never has two issues.
- Each full run that sees the check FLAKY rewrites the issue body: first seen, last seen, times seen, the first failure symptom, and the run and the master commit. It adds no comment. A run counts once.
- When the issue is closed and the check is FLAKY again, the run reopens it with one comment that says the flake came back.
- A person closes the issue with the PR that fixes the flake. The full run never closes an issue because the check passed.
- A full run of every suite closes an open issue, with a comment, when its check is no longer a test in `scripts/verify/suites/`. It closes only an issue whose marker is a check id that a run reports, so an issue that a person wrote for a Swift test or for a row of a check stays open. A run that `MUXIFY_FULL_RUN_SUITES` or `SUITE=` limits closes none.
- A FLAKY check goes to its own issue only. The issue "Full verify failed on master" is for a failed check only: the full run decides pass or fail from the failed checks of `run.json`, not from the exit status of `make verify-all`, which also fails on a FLAKY check that no known-flake record excuses.
- `MUXIFY_FULL_RUN_DRY_RUN=1 make full-run` prints each `gh` command that writes and runs none.

## Known flakes

A flake that no fix has ended yet has a known-flake record, `@known_flake(...)` from `sandbox.py`, beside the check's `@e2e(...)`. A failure of the harness that any check can show, such as an app that does not report ready, has its record on the harness function that raises it, such as `Sandbox.launch`. "Known-flake records" in `docs/testing.md` gives the fields and the rules. Before you treat a failed or FLAKY check as a regression, read its record. `run.py` prints each record that applies under the check's FAILED or FLAKY line, with the cause, the remedy, the reruns it may need and the `seen` value to write when it failed again. A failure that does not match the symptom is a new failure. Fix the flake when you can, and then delete its record.

Every run checks the checks of each suite in a random order, because a check must pass in any order. The first line names the run's seed, and `run.json` keeps it. With `--repeat N`, round n uses the seed plus n - 1. To run the same orders again, give the seed: `make verify ARGS="--seed 123456"`. A rerun and an alone run use the seed of their round, and run each failed check again after the checks of its class that ran before it. So a check that fails only after another check fails again, alone too, and the run fails: it is an order bug, not a FLAKY check. Find the check that leaves its state behind, and fix that check or its Sandbox reset, not the order.

A suite whose name starts with `perf_` is a perf suite. It holds the speed limits, the `perf:` entries of `catalogue.json`, and only them. `make verify` leaves the perf suites out, and `make verify-all` holds them. A run that holds a perf suite runs it alone, after every other suite and rerun has ended, and runs its rerun alone too. Beside 5 other suites, a speed limit measures the load of the Mac as much as the app, and fails with no bug. `run.py` decides this by the name alone (`alone` in `run.py`), and `test_run.py` proves that a perf suite never starts while another suite runs.

While it runs, `make verify` wakes the display and holds it awake with `caffeinate -u`. While the display sleeps, the app draws no frames, and checks fail that have no bug. The screen can stay locked: a locked screen turns the display off about ten seconds after a wake, and the held `-u` assertion stops that. A single check run with `python3 -m unittest` holds no assertion, so wake the display, or run it under `caffeinate -d -u`.

The runner stops a suite after 120 seconds, times the time scale, without a check starting or ending. Import, discovery, and class fixtures have the same limit. Output does not extend it. A suite can take longer than 120 seconds while its checks make progress. After a timeout, the suite has 60 seconds to clean up before the runner kills its process group. The last completed checks and the active timeout remain in the results even if cleanup cannot finish. Previous suite times set the run order, not the timeout. A SIGTERM that the runner did not send, for example when the terminal of the run closes, also stops the suite. Then `output.log` says `STOPPED`, not `TIMEOUT`, and the check that ran gets the status `stopped`: it did not wait too long.

The runner's own tests are in `test_run.py`, beside `run.py` and not in `suites/`, because they never launch the app: they run probe suites through `run.py` and check its timeouts, reruns and FLAKY and alone verdicts. `make test` runs them, and `make verify` does not. Run them alone, from the repo root:

```sh
python3 -m unittest -v scripts.verify.test_run
```

Run one check. Build the app first, because this command does not build it:

```sh
make build
python3 -m unittest -v scripts.verify.suites.topics_worktrees_sidebar -k badge
```

Run these commands from the repo root. `-k` selects every check whose name contains the text.

Each run of a suite keeps its files in `/tmp/muxify-verify/<suite>/<run-id>/`. The app log is `logs/app.log` in that directory. The directory stays after the run, so you can read the log. The next run of any suite deletes it.

When a driver command times out, read `logs/app.log` and `driver/stall-<n>.txt` in that directory. The driver logs a command that took over a second, and writes a `sample` of the app each time its main thread has not reached the driver for two seconds.

## Add a suite

1. Make a file `suites/<feature>_<surface>.py`. Do not add `__init__.py`.
2. Import the sandbox with `from scripts.verify.sandbox import Sandbox, wait`.
3. Write one `unittest.TestCase` class.
4. In `setUpClass`, make the sandbox with the module name: `Sandbox(__name__.rsplit('.', 1)[-1])`. Two suites with different names can run at the same time.
5. Call `cls.addClassCleanup(sandbox.teardown)` on the next line. `tearDownClass` does not run when `setUpClass` fails.
6. Make the fixture that all checks share, for example the Config and the Session Paths. Then launch the app once.

A check of a `perf:` entry goes in a perf suite, `suites/perf_<subject>.py`, and a perf suite has no other check. When a check proves a behaviour and also bounds its time, keep the behaviour in its suite without the bound, and put the bound in a perf suite. `make test` fails a `perf:` check outside a perf suite, and any other check in one. Each perf suite runs alone, so it adds its whole time to `make verify-all`: keep it short.

`make verify` waits for the slowest suite, so keep each suite under about a minute. When a suite grows past that, split it by feature. If the parts share a fixture, put it in a `TestCase` without checks in a module beside `sandbox.py`, not in `suites/`, and make the Sandbox with `Sandbox(cls.__module__.rsplit('.', 1)[-1])`. Example: `topics_sidebar.py` and the `topics_*_sidebar` suites.

`make verify` finds the new file. You do not change the Makefile.

## Add a check

- Before you add a check, ask whether a Swift test can prove the behavior. If it can, write the Swift test instead. See "Prove each behaviour once" in `docs/testing.md`.
- Mark each check with the entry of `catalogue.json` that it proves, such as `@e2e('seam:tmux-client')` or `@e2e('gesture:double-click')`. Import `e2e` from `scripts.verify.sandbox`. When the entry already has its limit of checks, extend its check with a row of its table, not with a new check. See "The budget" below.
- Test one behavior in each check.
- Name the check for that behavior. Use the terms in `CONTEXT.md`. Example: `test_session_with_unknown_topic_stays_under_no_topic`.
- Make the fixture state that the check needs in the check. Use Session and Topic names that no other check uses. The check must pass alone and in any order.
- Assert the end result that the user sees: a row in the Sidebar, a tmux option, a file. Use `self.assert*`. Put the values that explain a failure in the assertion message.
- Send every tmux command through `sandbox.tmux` or `sandbox.tmux_ok`.
- `sandbox.tmux_control(session)` starts a control Client of the check's, as Muxify Mobile is one. Write command lines to its `stdin`. Example: `colour_report_terminal.py` writes another screen's Colour Report with it.
- Find UI elements by their accessibility identifier. If an element has no identifier, add `.accessibilityIdentifier(...)` to the SwiftUI view.
- Use generous time limits. The app reads tmux once per second, so a limit under 2 seconds is not reliable.
- Wait on the UI with `sandbox.wait_rows(predicate, message)`. The app holds each dump until it differs from the one that the wait saw last, so the check reads a dump only when the UI changed. `sandbox.rows_until(predicate, seconds)` is the same wait, and returns how long it took, for a check that bounds that time. A plain `wait` reads its predicate every 0.1 s: use it for tmux, a file or a driver command other than `dump`.
- Do not sleep for a fixed time to let the app see a change. Wait for what the app shows: `sandbox.wait_shown(window)` after you move the client, or `sandbox.wait_rows(...)`. Sleep only before you assert that something did not happen, put an `# absence:` comment on the sleep's line or just above it that names what does not happen, and scale it: `time.sleep(scaled(2))`.
- To make the app show a Window before a check, use `sandbox.show(window)`. It asks the app, as `muxify window open` does, and waits until the app has taken the link, shows the Window and the Terminal's Client is in it. When the app shows the Window already, only the taken link tells that the link came: a link that comes later brings the focused App Window to the front in a later step. The app shows the Window before tmux moves the Client, so `wait_shown` alone can return while tmux still has the Window before. A `switch-client` to the Window that the client is already on does not move the client, so the app stays on an Empty Topic page.
- `sandbox.select(window)` sends the same `muxify://select` link and does not wait, for a check of what the link does with the App Windows. It returns the link. `sandbox.driver('links')['links']` has the links that the app took, latest last.
- Reach the app's menus, palettes and Sidebar modes through the sandbox, not a copy in the suite: `sandbox.press_menu_item(title)` chooses a menu item once it is enabled, `sandbox.press_when_enabled(identifier)` presses a control once the app has drawn it enabled, `sandbox.open_palette(name, query)` opens a palette such as Commands or Go to… and types the query, `sandbox.type_query(query)` types in the open palette, `sandbox.run_command(title)` runs a Command from Commands, and `sandbox.show_sidebar_mode(mode)` shows the Board or the Sessions.
- If a check fails because of a known app bug, mark it `@unittest.expectedFailure`. Write a one-line comment above it that names the bug. When the bug is fixed, the run reports "unexpected success". Then remove the mark.

## The budget

`make test` runs `python3 -m scripts.verify.budget`, also in CI. It reads the suites as source and launches nothing. It fails when:

- a check names no entry of `catalogue.json`, or an entry that is not there;
- an entry has more checks than its `limit` in `catalogue.json`. A new kind of seam, journey or mechanism is a new entry with its limit, in the same change, so the reviewer sees it;
- the number of checks is not `checks` in `budget.json`. When you add a check, raise the number in the same change. When you remove a check, lower it;
- a file of the harness has a `time.sleep` without an `# absence:` comment, past the count in `sleeps`;
- a `perf:` check is outside a perf suite, or another check is in one.

Every check names an entry: there is no list of old checks without one. The unmarked sleeps that were there before the sleep rule are counted in `sleeps` in `budget.json`. These counts only get smaller: when you remove a sleep, lower its count. The lint names each count that is no longer true. The limits in `catalogue.json` add up to 58 checks. "Which e2e checks exist" in `docs/testing.md` says what goes in the catalogue.

## The time limits

`timing.json` gives each suite a time limit in seconds. A suite that becomes slower than its limit gets a warning, so a slow change does not go into the gate unseen.

- When a suite passes in the parallel pass and takes longer than its limit, `run.py` writes `SLOW` after the suite's line and at the end of the run. `run.json` keeps it in `slow`, with the suite, its seconds, its limit, the load average and the round. The limit is multiplied by `MUXIFY_VERIFY_TIME_SCALE`.
- `run.py` judges only a suite that passed, and not its reruns: a failed check waits for its deadlines, and a rerun runs only some checks.
- `run.py` reads the 1-minute load average when the suite starts and when it ends. When one of the two is above 3 times the number of CPU cores (`JUDGE_LOAD`), work outside the run loads the Mac, and the time shows that work, not the suite. The 6 jobs of a full run load the Mac to about 1 to 2 times its cores by themselves, and the limits hold that load, so a suite of a full run is judged up to that bar. Then `run.py` writes `load too high to judge` and does not judge the time. Each suite in `run.json` keeps its `pace`: the verdict (`within`, `SLOW` or `busy`), the limit and the two loads. The perf suites are judged too.
- While a suite runs and the load is above `BUSY_LOAD`, `run.py` holds the next suite until the load falls, for up to 90 seconds times the time scale, and writes `load … waits up to … to start`. Work outside the run then shares the Mac with fewer suites. Each suite in `run.json` keeps `waited`, its seconds of waiting, and `load`, the load at its start and end. `MUXIFY_VERIFY_ADMISSION=0` starts each suite at once, for a run that stresses the app on purpose.
- A limit is about 1.5 times the median seconds of the suite, rounded up to a whole number. The medians come from the passed suites of the 7 full runs on 2026-12-05 with all 40 suites and 6 jobs: for example, `diagnostics` took 76.0 s (limit 114), `browser` 62.5 s (limit 94), `perf_tmux_refresh` 8.1 s (limit 13). These runs had other suites beside each suite, so the load of a full run is in the limits.
- `make test` fails when a suite has no limit, when `timing.json` names a suite that does not exist, or when a limit is not a whole number above 0 (`budget.py`). When you add a suite, run it a few times and give it 1.5 times its median.

Now a slow suite is only a warning: the run does not fail. Later, `SLOW` will fail the run. Then a change that makes a suite slower than its limit must make the suite faster again, or raise its limit in `timing.json` and give the reason in the PR.

## Topic records

The sandbox's Topic records are rows in `state/muxify/muxify.db`, the state database. Read and seed them through `TopicRecords` in `topic_records.py`, which uses Python's `sqlite3` and takes no lock of Muxify's own: `put`, `remove`, `get`, `ids`, `bench_line`, `set_bench_line` and `place_bench_line` (the Bench line, one number among the cards' `order`), and `held()` to hold the database's write lock for a block, as another process in a long transaction does. A record is a dict in the shape of the old `topics.json` entry. The first open of the database imports an old `state/muxify/topics.json` and renames it to `topics.json.migrated`; `StateDatabaseTests` proves that import.

## Do not take focus

Checks run while the user works. A check must not take the keyboard focus, the mouse or the front position from the user.

- `Sandbox.launch` starts the app in the background through LaunchServices (`open -g`). Do not start the app in a different way.
- The app copy is an agent app: it has no Dock icon, and a window manager such as AeroSpace leaves its windows where they are. AppKit does not save or restore the windows of an agent app, so a check of that sets `sandbox.regular_app = True` before the launch. A window manager can move the windows of that app, so do not compare their places.
- `sandbox.send(...)` gives the driver a command and returns at once, `sandbox.taken(nonce)` tells when the app has started it, and `sandbox.answer(nonce)` waits for its result. Use them to act while a command runs, as a check that starts a `watch` and then the change that it watches does (`perf_approval.py`).
- Use the driver commands: `dump`, `press`, `set`, `focus`, `key`, `type`, `action`, `click`, `drag`, `hover`, `snapshot`, `responder`, `copy_selection`, `scroll`, `stall`, `system_error`, `git_delay`, `binding`, `keybind`, `counts`, `links`, `menus` and `menu`. `action` performs a named accessibility action of an element: `sandbox.act('action', '<identifier>', '<action name>')`. A `press` on a control that the last drawn frame shows disabled does nothing and answers `pressed: false`. The app draws a change some time after it, so a press just after a `set` that enables the control can come before that frame: use `sandbox.press_when_enabled`. `press` acts on each element that has the identifier, in every App Window. With `window=<n>` it acts only in the App Window whose AXWindow row has `windowNumber` n: `sandbox.act('press', 'traffic-light-close', window=n)` closes that App Window, whichever window is in front.
- `hover` puts the pointer on an element for the app's hover tracking, without moving the real pointer: `sandbox.act('hover', '<identifier>')`, or `sandbox.act('hover', at=[x, y])` for a screen point inside a view, such as a Pane of the Terminal. A later `hover` on another element moves it there. It reaches the App Window's views also while other windows cover the App Window whole, because the App Window is an AppKit window that hosts its SwiftUI views (ADR 0083). A SwiftUI scene's window got no hover then.
- The real pointer never reaches the app under the driver: each mouse event that the driver did not make is dropped, so the user's mouse, and windows of other suites that open and close under it, cannot end a `hover` or press a row. A window drag (`performDrag`) follows the real pointer in the window server, past that filter, so a press of the driver starts none: check by hand that a drag moves the App Window. The app logs `virtual pointer on` at launch, and `counts` answers `dropped_pointer_events`. `MUXIFY_VERIFY_REAL_POINTER=1` lets the real pointer through, for a check by hand.
- `snapshot` draws the App Window into a PNG, without a screen capture, so it needs no screen recording permission: `sandbox.act('snapshot', '<identifier>', '<path>.png')` keeps only that element, and an empty identifier keeps the whole App Window. Use it for a picture of a visual change; a check asserts on the dump, not on pixels.
- `set` replaces the text of a field: `sandbox.act('set', '<identifier>', '<text>')`. `paste=True` puts the text in at the caret and moves the caret after it, as ⌘V does: `sandbox.act('set', 'palette-search', 'a line\n', paste=True)`.
- `type` types text into the first App Window as keys, one key down for each character, at the view that has Focus there, without a key window: `sandbox.act('type', text='hello')`. Use it for what a view does with a typed key. It passes no keybind, as no key monitor sees it.
- `responder` gives the class name of the first responder of each visible App Window, such as `TerminalSurfaceView` or `WKWebView`. Use it to find which view has Focus: `sandbox.driver('responder')['responders']`. When the first responder is a field editor, `editors` has its `frame`, its `visible` part and the `field` it edits, in the field's points; an editor taller than its field draws text that the field cuts off.
- `copy_selection` gives the text that the first App Window's first responder has selected (`selected`) and the text that Copy puts on the pasteboard (`copied`). It sends `copy:` to the first responder, as ⌘C does, because the app stays in the background and has no key window; the pasteboard has what it had again after. Use it after a `drag` over a Chat View row: `sandbox.act('copy_selection')`.
- `scroll` scrolls the scroll view under an element so that the end of its content is `from_end` points below the bottom edge, without the pointer: `sandbox.act('scroll', 'topics-list', from_end=10)`. Use it to put a list in one exact place near its end. With `by`, it scrolls down by that many points in `steps` equal moves, one each tick of the driver, so the app draws a frame between two moves as under a wheel: `sandbox.act('scroll', 'topics-list', by=600, steps=20)`. The result's `seconds` is how long the moves took, which grows with the frames' lag.
- `counts` reads how often each counted view's body ran since the last reset (`BodyCount` in `App/BodyCount.swift`), as `{'TopicCard': 41, ...}` in the result's `counts`; `reset=True` resets them after the read: `sandbox.driver('counts', reset=True)`. Use it to prove that a scroll or a change does not draw a list's cards again. The counter is in every build and counts only while Diagnostics is on, so a suite that reads it sets `diagnostics.enabled: true` in its Config; the `minute` and `burst` records carry what it counted as `bodies=`, and a reset never makes them negative. To count a view, add `BodyCount.tick("<name>")` at the top of its body.
- `stall` blocks the app's main thread for `seconds`, a freeze for Diagnostics to catch: `sandbox.act('stall', seconds=1.6)`. With `busy=True` a thread off the main thread spins for `seconds` instead, and the command answers when it ends: a Burst of CPU for Diagnostics to catch, with no freeze: `sandbox.act('stall', seconds=5, busy=True)`.
- `system_error` logs `text` as an error to the system log, `count` times (1 by default), as a system framework does in the app: `sandbox.act('system_error', text='probe', count=60000)`. The Diagnostics log must not hold it.
- `git_delay` holds the Local link's Git View read of one case, such as `history`, back for `seconds` before it runs, so a check sees the Git View while that part is still read: `sandbox.act('git_delay', text='history', seconds=6)`. `seconds=0` lets it run at once again. Keep it under the Git View's 10-second read, which starts the reads again and drops the held one's answer.
- `key` tells the App Window that it became key, as macOS does when the user brings it to the front: `sandbox.act('key')`. The app stays behind. Use it for what the App Window does on focus, such as its Colour Report (ADR 0095).
- `window_size` sets the size of the first App Window and keeps its top left corner, as a drag of its corner does: `sandbox.act('window_size', width=900, height=360)`. The result's `size` is the size before, so a check can put it back in a cleanup.
- `binding` performs a Ghostty keybind action on the first Terminal, as its key does, without a key: `sandbox.act('binding', text='quit')`.
- `keybind` performs a Muxify keybind action by its Config name on the first App Window, as its key does, without a key: `sandbox.keybind('split_pane_right')`. It honours the action's required Focus (ADR 0042), so a Terminal action does nothing while the Browser has Focus. It answers `pressed: true` only when the action exists and acted under the current Focus; an unknown name or an action that the Focus does not allow answers `pressed: false`. Use it for an action that has no palette Command.
- `menus` reads the menu bar as data, without opening a menu: `sandbox.act('menus')['menus']` is the list of the menu bar's items, in order. Each item has its `title`, its `key` equivalent and `modifiers`, `enabled`, `state` (`on`, `off` or `mixed`), `hidden`, `alternate`, and its submenu's items in `items`; a separator has `separator`. It has each menu as it is before it opens: AppKit adds some items, such as View › Enter Full Screen, only while a menu opens in the active app.
- `menu` chooses a menu item by its title path, without opening the menu: `sandbox.act('menu', path=['File', 'New Muxify Window'])`. A disabled item is not chosen. The app stays in the background, so it has no main window: an item that acts on the main window, such as Window › Zoom, acts on the first App Window, as when that window is main. `press` finds a menu item by its title alone.
- `restart_app` stops the app with SIGTERM, which leaves no saved windows. To check what comes back after a quit, `sandbox.quit()` sends a quit Apple event to the app's bundle id, as ⌘Q quits it, and does not bring the app to the front. Then `sandbox.launch(fresh=False)` starts it and lets macOS restore the windows it saved, when the app's defaults keep windows (`NSQuitAlwaysKeepsWindows`). `launch` drops them by default.
- `click` sends a mouse down and a mouse up to the centre of an element, without the pointer: `sandbox.act('click', '<identifier>')`. Use it to test a gesture, because `press` performs the element's accessibility action and skips the gesture. `command_key=True` holds ⌘ through the click. `count=2` sends a whole double-click: a mouse down and up with a click count of 1, then a mouse down and up with a click count of 2, as the mouse sends them. It never sends the second pair alone, which would skip what the first click does. `at=[x, y]` aims at that point in screen points, the space of `accessibilityFrame`, in place of the element's centre: `sandbox.act('click', count=2, at=[x, y])`. Derive the point from dumped frames, such as the gap between two controls. The click goes to the front window at the point. The same first-click rule as for `drag` applies.
- `drag` drags an element to another element without the pointer: `sandbox.act('drag', '<source>', '<destination>')` releases in the upper quarter of the destination, and `edge='bottom'` releases in its lower quarter. `inset=10` releases 10 points from that edge of the destination in place of its quarter. `hold=1.5` rests at the destination for 1.5 seconds, with no mouse event, before it releases, as a user who holds a card at the edge of a list. `via='<identifier>'` moves to the same quarter of that element first, then to the destination. The drag rests at `via` for half a second, so a Bench that it opens comes to rest. A destination that does not show when the drag starts, such as a Benched card that the drag shows, is found at `via`: the drag waits there until the destination shows, for at most 5 seconds. The result's `held` has the rows just before the drag lets go, after `hold`: use it to assert what the user sees while the card is still in the hand. The app stays in the background, so the source's gesture must take the first click (`takesFirstClick` in `UI/SidebarView.swift`). A system drag session follows the real pointer, so `drag` cannot drive it.
- `click`, `drag` and `hover` aim at the centre of an element's frame. While the Sidebar slides between Topics and Sessions, that frame moves, so these commands wait until the Sidebar comes to rest.
- `watch=['<identifier>', …]` on any driver command reads the frames of these elements after each frame that the app draws, for `watch_seconds` (1 by default) after the command. The result has `frames`: for each identifier, its frames `[x, y, width, height]` in screen points, in order, each once until it changes. Use it to check that a view never shows in a wrong place, also for one frame: `sandbox.act('press', '<identifier>', watch=['<card>'])`. The result's `appeared` gives, for each identifier, the Unix time of the first drawn frame that had it.
- The Sidebar lists build only the rows they show, so a row far down is not in a dump. `sandbox.reveal('<identifier>')` scrolls the row to the top of its list, without the mouse or the keyboard, and returns the rows; every driver command takes the same `reveal=True` option.
- The driver has no command that types keys or opens a context menu, because these take the keyboard and the mouse. Do not add one.
- If a behavior is only available through a context menu, give the view an accessibility action with `.accessibilityActions` or an identifier. Then use `action` or `press`. In the suite, write which view you changed and why. Example: `topicMembershipActions` in `UI/TopicMembershipMenu.swift`.

## What to keep

Commit a check that must stay true with the feature that it checks. Keep a one-off probe in the run directory. Do not commit it.

## Accessibility tree

SwiftUI makes the accessibility tree of an App Window only after an accessibility client asks the app for something. Before that, the driver sees an App Window with no elements. So at launch the Debug-only `TestDriver` asks its own app for its role, as a client, from another thread (`TestDriver.wakeAccessibility`). It does this only when `MUXIFY_TEST_DRIVER` is set. `Sandbox.launch` then waits until the driver sees the elements, and otherwise stops with the message "the driver sees no SwiftUI elements" and the `app.log` tail.

The checks need no Accessibility permission: a request to its own process needs none. An earlier helper outside the app needed one, and under heavy load macOS answered "not trusted" to it although the user had allowed it.

Do not set `AXEnhancedUserInterface` to get the tree. VoiceOver sets it, and with it WebKit moves a caret for an arrow key and does not scroll. Then `j` does not scroll the page in the `browser` suite, and the checks drive an app that a user without VoiceOver never sees.

## Sandbox guarantees

A `Sandbox` gives each run its own root, tmux server, Config, state and app copy. `Sandbox.tmux` always names the sandbox socket with `-S`, so it cannot reach the default tmux server. The app copy has the bundle id of a slot of its suite, `dev.muxify.verify.<suite>.<slot>`, that no other live run holds. macOS keeps records for each bundle id and never deletes them, so runs reuse a few ids. Each run starts its id with no defaults and no `Caches`, `HTTPStorages` or `WebKit` folder. The Debug-only `TestDriver` (`Sources/Muxify/App/TestDriver.swift`) refuses to start if `TMUX` is set or if `TMUX_TMPDIR` is outside the sandbox. Under the `TestDriver` the app starts its tmux server with `-f /dev/null`, so the user's tmux config and its hooks do not act on the sandbox server. `teardown` stops only the processes that the sandbox started, by PID: the app, its tmux clients, the tmux server and each process whose command line or environment names the sandbox directory.

A Debug app serves a remote Host from its checkout's `build/host-cli/` whenever that build's `version` matches the app's sha (`DebugHostCLI`), so a fixture's own Host `muxify` would never run after `make host-cli`. A suite whose Host `muxify` must serve, or must fail to, sets `sandbox.debug_host_cli = False` before `launch`: the app copy then has no `MuxifySourceRoot`, as a Release app has none. Example: `remote_host_topics.py`.

## Clean-up of dead runs

Each root has the file `owner.json`. It holds the PID and the start time of the process that owns the `Sandbox`. Before a new `Sandbox` makes its root, it sweeps `/tmp/muxify-verify/*/<run-id>/`:

- If the owner process runs and has the same start time, the run is live. The sweep does not touch it.
- If the owner process is gone, or its PID now belongs to a later process, the run is dead. The sweep runs `teardown` for that root and checks that the tmux socket is inside the root before `kill-server`. Then it deletes the app's defaults and LaunchServices entry, and deletes the root. It deletes `owner.json` last, so the next sweep finishes a sweep that stopped halfway.
- If a root has no `owner.json`, the sweep deletes it only when the root is older than 60 seconds (`OWNERLESS_GRACE`). A run writes its owner file immediately after it makes its root, so a run that is starting is never swept.
- If processes of a dead run do not stop, the sweep keeps the root and writes a warning. The next sweep tries again.

`test_sandbox.py` checks this in `make test`: a run whose owner is killed with `-9` is swept, and a live run is not.
