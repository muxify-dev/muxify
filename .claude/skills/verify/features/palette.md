# Palettes and Commands

Every Action runs in the palette's view (ADR 0014). Go to… finds Topics, Sessions, Windows and Tags. Commands runs an Action on the current item through steps: run at once, choose a row, check Topics, type one value, or confirm. Quick Switch Hints show the shortcuts to cards and Windows while the user holds the modifier.

Suites: `command_palette` `focus_palette` `session_paths_palette`
Guards: `Sources/Muxify/UI/Palette*` `Sources/Muxify/UI/CommandPalette*` `Sources/Muxify/UI/SearchableSelect.swift` `Sources/Muxify/UI/Hint*` `Sources/Muxify/UI/KeyTrigger+AppKit.swift` `Sources/Muxify/UI/ReopenChoiceView.swift` `Sources/Muxify/Workspace/QuickSwitchTargets.swift` `Sources/Muxify/Workspace/HintHold.swift` `Sources/MuxifyCLI/GoToInvocation.swift` `Sources/MuxifyCLI/*SessionPaths*` `scripts/verify/palette_fixture.py`

## Sub-features

- `go-to` lists Topics and Sessions, and runs ↩ and the row actions (`command_palette`).
- `steps` moves through the steps of an Action, with Back and Cancel. The App Harness proves it (`Tests/MuxifyTests/PaletteActionsTests.swift`, `PaletteTopicTests.swift`); no suite runs it.
- `unbenched` chooses which cards stay above the Bench line, with the check step. The App Harness proves it (`Tests/MuxifyTests/PaletteBoardTests.swift`); no suite runs it.
- `tags` adds Tags in New Topic and Edit Tags, and filters Go to… by a Tag. The App Harness proves it (`Tests/MuxifyTests/PaletteTagsTests.swift`). That a pasted line break keeps the AppKit field one line is a step of the palette row of the `drawing:font-size` check in `interface_font_size`.
- `settle` shows the Next Topic after Settle, in the life of a Topic (`topics_cards_sidebar`).
- `focus` gives Focus back to the side that had it after a Command (`focus_palette`).
- `session-paths` lists Session Paths before discovery finishes, and starts a Session (`session_paths_palette`).
- `hints` shows Quick Switch Hints while the modifier is held, and runs their keys. The App Harness proves it through the key monitor's path (`Tests/MuxifyTests/QuickSwitchKeysTests.swift`); no suite runs it.

## How to get to it (user POV)

- Open Go to… or Commands with its keybind, or from the menu bar.
- Type a query, choose a row, press ↩, or choose a row action.
- Hold the Quick Switch modifier.

## Driving it with the verify harness

Preconditions:

- The baseline in `README.md` holds.

- **Run one palette suite.** Run `make verify SUITE=focus_palette`. The last lines say `all passed`.
- **Open a palette in a check.** Call `sandbox.open_palette(name, query)`. Then type more with `sandbox.type_query(query)`, or set the field with `sandbox.act('set', 'palette-search', '<text>')`.
- **Run a Command.** Call `sandbox.run_command(title)`. Accept a step with `sandbox.act('press', 'palette-accept')`, or cancel it with `sandbox.act('press', 'palette-cancel')`.
- **Prove the end state.** Assert the tmux state through `sandbox.tmux_ok(...)` and the rows of the Sidebar, not only that the palette closed.

## Gotchas

- An Action on several Topics uses the check step in `Sources/Muxify/UI/PaletteCheck.swift` (ADR 0035). Read the ADR before you change it.
- A sheet or an alert that takes input needs its own ADR first (AGENTS.md).
- `palette_fixture.py` is used by `focus_palette`. A change there runs it.
- A new palette behaviour gets a test on the App Harness (`Tests/MuxifyTests/AppHarness.swift`), not a new check. `app.keys` presses a key through the key monitor's path and holds a modifier for the Hints; `app.menu` reads and chooses the menu bar items from `MenuBarItems`.
