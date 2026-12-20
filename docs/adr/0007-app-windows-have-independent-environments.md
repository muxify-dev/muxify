# App Windows have independent Environments

> **Superseded by [ADR-0144](0144-the-environment-menu-shows-and-hides-each-environment-on-this-mac.md):** the Environment menu shows and hides each Environment in every App Window, and opens no App Window. App Windows still share one process and Config and own their terminals and Browser views.

Choosing an Environment opens or focuses its App Window instead of replacing the current connection; New App Window always opens Local and has a configurable shortcut. App Windows share one process and Config but own their terminals, connections and Browser views, with actions routed to the originating or focused window; this keeps Local and remote work visible together without the duplicated runtimes and coordination required by separate processes. Closing retires only that window's connection, and app termination waits asynchronously for all cleanup, including cleanup already in flight, without killing tmux Sessions.
