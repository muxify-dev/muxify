# tmux is the source of truth for Sessions, Windows and Panes

Muxify is a tmux client, not a terminal multiplexer of its own. tmux owns the Sessions, the Windows, the Panes and their layout, and Muxify keeps no model of its own. Without a tmux server, Muxify starts one.

The Terminal is a control-mode Client, and Muxify draws each Pane in a Ghostty Surface of its own (native Panes), at the place that tmux's layout gives it. A split, a resize or a close is a tmux command, and Muxify draws what tmux then reports.

We chose this over native splits (as in Ghostty or cmux) because the workflow this serves is already tmux-native. tmux gives persistence, detach and existing keybindings for free, and a second pane model would double the state to keep in sync.

Until the native Panes, the Terminal was one `tmux attach` Client rendered by libghostty, and tmux drew every Window with its splits. That gave no selection, scroll or search of one Pane. What tmux still draws itself, such as a prompt, a menu or a chooser, shows in a temporary Client over the Panes.
