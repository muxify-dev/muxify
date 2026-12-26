# A Window follows the title of its Claude Code conversation

Decided on 2026-12-25, at Ivan's request.

tmux names a Window by the command of its active Pane, and Claude Code's command is its version number. The header, the phone and tmux itself showed `2.1.335` where the Sidebar, which reads the Pane's title, showed the conversation. Reopen made it last: `new-window -n` turns `automatic-rename` off, so the Window kept the version of the day it was reopened.

## Decision

- **tmux renames the Window.** The Claude Code Extension sets `automatic-rename-format` on its own Window when the conversation starts and with each prompt, and unsets it when Claude Code ends. The format gives the active Pane's title without Claude Code's glyph. It gives the Pane's command, as tmux does by default, when that Pane shows no Claude Code, is back at a shell, or has only the host name as its title.
- **A name that somebody gave stays.** `rename-window` turns `automatic-rename` off for the Window, and the Extension does not turn it on again. A name that is only a version number or a shell's name is not such a name: the Extension turns `automatic-rename` on for it, which also repairs the Windows that Reopen froze before.
- **Reopen marks a name that tmux chose.** The snapshot says whether a Window has an automatic name, and the Topic remembers it. Reopen still creates the Window with the remembered name, so it reads well before its Agent starts, and writes that name to `@muxify_automatic_name` on the Window. The Extension turns `automatic-rename` on while the Window's name is still the marked one. A rename in between makes them differ, so it wins.

## Considered Options

- **Show the Pane's title in the header.** Rejected: a Window that the user renamed would no longer show its name there, and tmux and the phone would still show the version.
- **Muxify runs `rename-window` when a title changes.** Rejected: `rename-window` marks the name as one that somebody gave, so Muxify would have to track which names are its own, and it would work only while Muxify runs.
- **Set the format on the whole server.** Rejected: it would replace the user's own `automatic-rename-format` for every Window.

## Consequences

- The installed Extension must be updated, on a Remote Environment's host too.
- In a Window where Claude Code runs, the user's own `automatic-rename-format` does not apply. `automatic-rename off` in the user's tmux config still does.
