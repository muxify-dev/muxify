# App Window and settings

The App Window is the AppKit window that holds the Sidebar, the Terminal and the Browser (ADR 0083). The user opens a second App Window, hides and shows panels, sets the Interface font size, reads the Permissions window, and installs an Update. Diagnostics logs the app's costs when the Config turns it on. A Remote App Window shows a Host's Topics through the Host Server.

Suites: `app_window` `gesture_double_click` `interface_font_size` `update` `diagnostics` `remote_host_topics`
Guards: `Sources/Muxify/App/*` `Sources/Muxify/UI/AppWindowView.swift` `Sources/Muxify/UI/ContentView.swift` `Sources/Muxify/UI/PanelDivider.swift` `Sources/Muxify/UI/InterfaceFontSizeEnvironment.swift` `Sources/Muxify/UI/PermissionsView.swift` `Sources/Muxify/UI/SettingsView.swift` `Sources/Muxify/UI/UpdateButton.swift` `Sources/Muxify/UI/ToolbarIconButton.swift` `Sources/Muxify/Updates/*` `Sources/Muxify/Diagnostics/*` `Sources/Muxify/Config/*` `Sources/MuxifySessionHelper/*` `Sources/Muxify/Workspace/*EnvironmentLink.swift` `Sources/Muxify/Workspace/Host*` `Sources/Muxify/Workspace/RemoteConfigFile.swift` `Sources/MuxifyCLI/DiagnosticsSummary.swift` `Sources/MuxifyCLI/RequestInvocation.swift`

## Sub-features

- `shell` keeps the menu bar, the frames of the window parts, a second App Window, Settings, the Permissions window, each way to quit and the App Windows after a relaunch (`app_window`).
- `double-click` proves a double-click on each header part, Tab and button, and the macOS title bar setting (`gesture_double_click`).
- `panels` toggles the Sidebar, Terminal and Browser. The App Harness proves the toggles and what they write onto the tmux Window, Equalize Panes and `toggle_last_window` (`AppKeysAndVisitsTests`), and the menu bar items from `MenuBarItems` (`SidebarModeMenuTests`). Where the Browser goes with the Terminal hidden is a row of the `drawing:shell` check in `app_window`.
- `font-size` scales Muxify's own text with `ui.font_size` (`interface_font_size`).
- `update` shows the Update Button and the Update Popover from a feed (`update`).
- `diagnostics` writes minute records, Bursts, Freezes and the Git View's times to the Diagnostics log (`diagnostics`).
- `remote-host` shows a Host's Topics and Config in a Remote App Window (`remote_host_topics`), New Topic puts a Topic on the Host that its machine button picks, and Go to… starts a Session in a folder that only the Host has.

## How to get to it (user POV)

- Choose File › New Muxify Window, or Muxify › Permissions… in the menu bar.
- Press the panel toggles in the header.
- Set `ui.font_size` or `diagnostics.enabled` in the Config.
- Press the Update Button when it shows.

## Driving it with the verify harness

Preconditions:

- The baseline in `README.md` holds.
- `update` serves its feed over http from its run directory. It needs no network.

- **Run one suite.** Run `make verify SUITE=app_window`. The last lines say `all passed`.
- **Choose a menu item.** Call `sandbox.act('menu', path=['Muxify', 'Permissions…'])`, then wait for `permissions-header` in the rows. Read the menu bar as data with `sandbox.act('menus')['menus']`.
- **Toggle a panel.** Call `sandbox.act('press', 'toggle-terminal')`, then assert the frames of `sidebar-panel` and the Browser in the dump.
- **Read the Diagnostics log.** Set `diagnostics.enabled: true` in the Sandbox Config. The log is in `app-logs/<sandbox-id>/` of the suite's evidence.

## Gotchas

- `app_window` never checks the Grants itself, because that prompts for the helper's own Grant. It reads the rows of the Permissions window only.
- `interface_font_size` uses a fake hover on a Window row. A real pointer that moves over the Sandbox's App Window can close the hover label, so the check hovers again until the row's own label opens.
- The `app_window` menu bar check compares with `scripts/verify/fixtures/app_window_menu_bar.txt`. A menu change updates that file in the same commit.
- `remote_host_topics` sets `sandbox.debug_host_cli = False` so its Host `muxify` serves. Read "Sandbox guarantees" in `scripts/verify/README.md` before you copy that.
- `diagnostics` is long, about 72 seconds (measured). Run one check with `-k` while you edit.
