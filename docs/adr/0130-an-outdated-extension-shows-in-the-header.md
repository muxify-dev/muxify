# An outdated Extension shows in the header

> Changed on 2026-12-27, at Gleb's request: an Agent with no Extension shows in the header too. See "Not installed is a notice too".

An old `~/.claude/hooks/muxify-status.sh` once lacked the Launcher lines. Reopen then resumed a `claude-personal` Agent as plain `claude`, and nothing said that the Extension was old. Muxify now checks the Extensions installed on this Mac and tells the user when one differs from the bundled copy.

## Decision

- **Detection.** `extensions/install.sh --check` is a dry run of the installer. It writes nothing. For each Agent it compares, byte for byte, every file the install would copy, and it runs the same hook merge in memory and compares the result with `settings.json` or `hooks.json`. The check and the install share their code, so "current" has one definition. The Codex title setting is not checked. It prints one line per Agent: `current`, `outdated (<parts>)`, `not installed`, `not found` or `failed (<reason>)`. It exits 0, 3 when one Agent is outdated, or 1 when one failed. `muxify extensions check` runs it.
- **Codex needs its CLI.** Codex counts as found only when its config directory exists and `codex` is on PATH, in the check and the install alike. The ChatGPT app makes `~/.codex` without the CLI, and the install runs the CLI, so an `outdated` line there could never be fixed and the button would never go away.
- **Not installed is a notice too.** An Agent whose config directory has no Muxify part at all is `not installed`. A missing part of an installed Extension is `outdated`. This ADR first gave `not installed` no notice. On a new Mac nobody had installed the Extensions, so no Agent reported its conversation. Each Claude Code Pane stayed on "Starting Claude Code…" in the Chat View (ADR 0129), on the Mac and on the phone, and nothing said why. The button now says "Extensions not installed" when no Extension is outdated, else "Extensions outdated". `install.sh --check` still exits 0 for `not installed`, so a script that calls it sees no change.
- **When.** Muxify checks at launch, when the app becomes active if the last check is older than 60 s, and after an update ran. The check runs off the main thread, like the Permissions checks ([0115](0115-a-permissions-window-shows-the-session-helpers-grants.md)).
- **Where.** The Extensions Button shows in the header of every App Window, left of the Update Button, also in a window that shows a Remote Environment: the check is about this Mac. A click opens the Extensions Popover. Muxify never opens it by itself. This is the second place outside the palette's view that asks the user to choose, for the reasons of [0077](0077-an-update-shows-in-the-header-not-in-the-palette.md).
- **Choices.** Update Extensions, or Install Extensions when no Extension is outdated, runs the installer of Muxify ▸ Install Extensions, with its result alert, then checks again. The menu and the palette check again in the same way. Not now hides the button until a later check gives other lines. Muxify keeps those lines in UserDefaults.
- **Scope.** This Mac only. No Remote Environment, Host or Muxify Mobile work.

## Consequences

- A change to the installer's steps is a change to the check too. A new part needs a part name.
- The skill is not an Extension, but the installer installs it, so it is a part of the check.
- A user who always taps Not now sees the button again only when the lines change.
- A user who wants no Extension for an Agent taps Not now once. The installer installs every Agent that it finds, so a later update installs that one too.

## Considered Options

- **A Pill at launch.** Rejected: it goes away by itself and takes no clicks, so the user can miss it.
- **A hash or version stamp in each Extension file.** Rejected: it adds a second definition of "current" and misses a hook entry that is gone.
- **Updating without asking.** Rejected: the installer writes to files of other tools, and Codex asks the user to trust changed hooks again.
