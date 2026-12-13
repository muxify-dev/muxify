# The Sidebar can be a rail. The full Sidebar peeks over the Terminal and the header shows the Topic's Windows

The full Sidebar stays the default. A user who needs more Terminal columns can select the 44 pt rail in View or bind `toggle_sidebar_rail`. Muxify saves this choice separately from the width of the full Sidebar.

The rail keeps the switch between the Board and Sessions. On the Board it shows a Hint cell for each card above the Bench line, including Pinned cards. The cell keeps the Agent mark and the card's accessibility actions. Pin and Settle stay accessible when the pointer leaves and their icons disappear.

After 0.25 seconds on the rail, the pointer opens a peek. The card under the pointer lines up with its cell where space permits. The peek closes 0.3 seconds after the pointer leaves both areas. The `peek_sidebar` Action opens a pinned peek at the Location. Show Bench also pins the peek. The key again or Escape closes it. This lets the user drag cards and manage Settled Topics.

An AppKit child panel hosts the existing Sidebar without its mode switch. The panel leaves keyboard focus in the App Window. Opening the peek does not resize the Terminal or make tmux redraw its Panes.

With the rail on the Board, the status line shows the Active Topic and its Windows in the order of the Window keys across Sessions. It shows the Pane count for a split Window and marks Zoom. The list folds into a menu before it displaces header buttons. The full Sidebar and Sessions keep the Session header.

## Considered options

Hiding the Sidebar would hide the Agent marks. A popup after each switch would cover Terminal text and disappear before the user could select a Window. The rail and the header keep both controls in view.
