# Sidebar, Sessions and Windows

The Sidebar shows the user's Sessions and Windows. The user swipes between the Topics page and the Sessions page, selects and drags Window rows, and reads a hover label on a row whose title is cut off. When a Session's last Window closes, the Terminal opens another Session. The header shows the Session name and the Windows.

Suites: `sidebar_rail` `sidebar_layout` `sidebar_pager_scroll` `sidebar_swipe` `window_order_sidebar` `hover_labels_sidebar` `local_session_end` `header_navigation` `tmux_events` `perf_tmux_refresh` `topics_cards_sidebar`
Guards: `Sources/Muxify/UI/Sidebar*` `Sources/Muxify/UI/HoverLabel.swift` `Sources/Muxify/UI/HeaderWindowSelector.swift` `Sources/Muxify/UI/Environment*` `Sources/Muxify/UI/RowMark.swift` `Sources/Muxify/UI/ScrollDriver.swift` `Sources/Muxify/UI/SwitchPace.swift` `Sources/Muxify/UI/WindowDragArea.swift` `Sources/Muxify/Tmux/*` `Sources/Muxify/Workspace/WindowNavigation.swift` `Sources/Muxify/Workspace/PaneFinder.swift` `Sources/Muxify/Workspace/FocusRule.swift` `Sources/Muxify/Workspace/ObservedCache.swift` `Sources/Muxify/Workspace/ConnectionCleanup.swift` `Sources/MuxifyCLI/Session*`

## Sub-features

- `layout` places the Settled group, an open card's header, the `N more below` pill, the card summaries and the Window and Pane lines (`sidebar_layout`).
- `pager` swipes between the Topics page and the Sessions page, and scrolls the hidden list to rest (`sidebar_swipe`, `sidebar_pager_scroll`). `SidebarPagerTests` proves which recorded swipes switch and which spring back. The App Harness proves the View menu item and the Command that switch the mode (`SidebarModeMenuTests`).
- `window-rows` orders Window rows by drag, and shows the Pane badge and the bell (`window_order_sidebar`; `SidebarViewTests` proves the parts and the bell in a hosted window).
- `hover-labels` opens a label with the whole title over a cut-off Window row, and follows the tooltip policy (`hover_labels_sidebar`).
- `window-close` follows tmux to the Window it chose after the shown Window closes, a row of the `seam:tmux-client` check (`topics_cards_sidebar`).
- `session-end` opens another Session when the last Window of a Local or Remote Session closes, and closes Muxify after the last Session. A detach or a stopped server keeps Muxify open (`local_session_end`, Local and Remote rows).
- `header` shows the Session name and the Window list in the titlebar (`header_navigation`).
- `tmux-events` listens to tmux through one control Client, and a rename, a new or closed Window, a checkout, the active Pane's folder and a Topic option reach the Sidebar and the header (`tmux_events`). How soon a Topic option and a Topic record reach the card is `perf_tmux_refresh`.

## How to get to it (user POV)

- Swipe over the Sidebar, or press the Board or Sessions control.
- Click or drag a Window row. Rest the pointer on a row.
- Close a Window or a Session in the Terminal.
- Read the header over the Terminal.

## Driving it with the verify harness

Preconditions:

- The baseline in `README.md` holds.

- **Run the short suite.** Run `make verify SUITE=header_navigation`. The last lines say `all passed`.
- **Show a Window before a check.** Call `sandbox.show(window)`. It returns when the app shows the Window and the Terminal's Client is in it.
- **Hover a row without the real pointer.** Call `sandbox.act('hover', 'topic-window-<id>')`, then wait for the `hover-label` element in the rows.
- **Prove a close.** Kill the Window through `sandbox.tmux('kill-window', '-t', window)`. Wait for the Client with `wait(...)`, then call `sandbox.wait_shown(window)`.

## Gotchas

- `hover_labels_sidebar` uses a fake hover. A real pointer that moves over the Sandbox's App Window can close the label. Rerun the suite alone before you treat a failure as a regression.
- `wait_shown` can return before tmux moves the Client. Use `sandbox.show(window)` to put the app on a Window.
- While the Sidebar slides between pages, `click`, `drag` and `hover` wait until it comes to rest.
- The Remote rows of `local_session_end` run a Remote Environment on the Sandbox. They need no network.
