# tmux is the source of truth for Sessions, Windows and Panes

Muxify is a tmux client, not a terminal multiplexer of its own. It has no model of Panes or splits. The terminal is one `tmux attach` client rendered by libghostty, and tmux draws every Window with its splits. Without a tmux server, Muxify starts one.

We chose this over native splits (as in Ghostty or cmux) because the workflow this serves is already tmux-native. tmux gives persistence, detach and existing keybindings for free, and a second pane model would double the state to keep in sync.

With native Panes (`ui.native_panes`), on trial, the Terminal is a control client instead, and Muxify draws each Pane in a Ghostty Surface of its own, at the place that tmux's layout gives it. tmux still owns the Panes and their layout: Muxify keeps no model of its own.
