# Topics on the Board

The user groups Sessions into Topics. Each Topic is a card in the Sidebar. Cards above the Bench line are on the Board; cards below it wait on the Bench. Settled Topics go to the Settled group, and Reopen brings them back with their Windows.

Suites: `topics_cards_sidebar` `sidebar_layout` `topics_bench_sidebar` `perf_redraw` `topics_board_journey` `topics_option_sidebar` `tmux_events` `perf_tmux_refresh` `window_order_sidebar` `topics_worktrees_sidebar` `topics_unread`
Guards: `Sources/Muxify/Topics/*` `Sources/Muxify/UI/Bench*` `Sources/Muxify/UI/Board*` `Sources/Muxify/UI/SidebarCard*` `Sources/Muxify/UI/CardTags.swift` `Sources/Muxify/UI/TopicGroupBlock.swift` `Sources/Muxify/UI/TopicMembershipMenu.swift` `Sources/Muxify/UI/DropPlacement+Topics.swift` `Sources/Muxify/UI/ListDrag.swift` `Sources/Muxify/UI/Pill.swift` `Sources/Muxify/Workspace/WorkspaceStore*` `Sources/MuxifyCLI/Topic*` `scripts/verify/topics_sidebar.py` `scripts/verify/topic_records.py`

## Sub-features

- `topic-cards` follows the life of a Topic from New Topic to Forget, opens and closes a card, goes to a Topic's Last Window, and moves the Terminal's Client from the header, a Pane row, a Topic card and a Session card and follows tmux after a close (`topics_cards_sidebar`).
- `bench` keeps cards below the Bench line, Unbench and Bench, the `more above` control, a smooth Bench scroll (`topics_bench_sidebar`, a row of `perf_redraw`, and Bench in `topics_board_journey`).
- `board-sessions` puts a Session with no Topic on the Board as a Board Session, and keeps it Dormant at its position after a tmux restart (`topics_board_journey`).
- `settled` lists Settled Topics in the Settled group with a Reopen link. The App Harness proves the group (`TopicGroupsTests`), and `SidebarViewTests` proves its header, its action and the age above Reopen in a hosted window.
- `topic-option` reads the tmux Topic option and the Topic records in the state database (`topics_option_sidebar`, and the Topic option row of `tmux_events`). `perf_tmux_refresh` bounds how soon a record or the option moves the Session, alone after the other suites.
- `overflow` shows the `N more below` pill when the Board does not fit (`sidebar_layout`).
- `reopen-at-launch` Reopens Dormant Topics at launch with `topics.reopen_at_launch` (`topics_board_journey`).
- `session-order` orders a Topic's Sessions by creation or as the user moved them (a row of the `gesture:row-drag` check in `window_order_sidebar`).
- `tags` shows Tag Marks and Tag chips on cards. `SidebarViewTests` proves each placement in a hosted window.
- `worktrees` makes a Worktree Topic and adds Session Paths in Worktrees (`topics_worktrees_sidebar`).
- `topic-unread` keeps a Topic's Unread mark without Agents (`topics_unread`). The App Harness proves the reads on a visit and the Empty Topic page, the Sessions mode list, the Bench line and Go to Session (`AppKeysAndVisitsTests`).

## How to get to it (user POV)

- Look at the Topics page of the Sidebar.
- Press a card's header, or drag a card or a Window row.
- Run New Topic, Bench, Unbench, Settle or Forget from Commands, or from a row action in Go to….
- Run `muxify topic ...` in a Pane, or set the tmux Topic option on a Session.

## Driving it with the verify harness

Preconditions:

- The baseline in `README.md` holds.
- The suite makes its own Topic records through `TopicRecords` (`scripts/verify/topic_records.py`) or through the tmux Topic option.

- **Run the cards suite.** Run `make verify SUITE=topics_cards_sidebar`. The last lines say `all passed`, and `build/verify/runs/<run-id>/topics_cards_sidebar/results.json` has `pass` for each check.
- **Run one Bench check.** Run `make build`, then `python3 -m unittest -v scripts.verify.suites.topics_bench_sidebar -k dragged_bench_line`. unittest prints `OK`.
- **Act on a card in a new check.** Find the card by its identifier `topic-<slug>`, then act: `sandbox.act('action', 'topic-<slug>', '<action name>')`. The Bench controls have identifiers such as `bench-line-end`, `bench-raise` and `topics-more-above`.
- **Prove the end state.** Wait for the rows with `sandbox.wait_rows(...)`. Assert the card's place in the dump and the Topic record through `TopicRecords.get(...)`.

## Gotchas

- The Sidebar lists build only the rows they show. Call `sandbox.reveal('<identifier>')` before you assert on a card far down.
- The app reads tmux once per second. A wait shorter than 2 seconds is not reliable.
- `topics_bench_sidebar` is the longest suite here, about 140 seconds (measured in `build/verify/timings.json`). Run one check with `-k` while you edit.
- The shared fixture of the `topics_*_sidebar` suites is `scripts/verify/topics_sidebar.py`. A change there can break all of them.
