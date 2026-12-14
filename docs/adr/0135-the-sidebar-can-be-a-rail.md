# The Sidebar can be a rail. The full Sidebar peeks over the Terminal and the header shows the Topic's Windows

The full Sidebar stays the default. A user who needs more Terminal columns can select the 44 pt rail in View or bind `toggle_sidebar_rail`. Muxify saves this choice separately from the width of the full Sidebar.

The rail keeps the switch between the Board and Sessions. On the Board it shows a Hint cell for each card above the Bench line, including Pinned cards. The cell keeps the Agent mark and the card's accessibility actions. Pin and Settle stay accessible when the pointer leaves and their icons disappear.

After 0.25 seconds on the rail, the pointer opens a Sidebar peek. Every peek shows its target card, the hovered card or the Location, by one rule, on the Board and in Sessions. A card fully in view does not scroll the list. A card below the view scrolls the list until the card's bottom is at the bottom of the view. A card above the view scrolls it until the card's top is at the top. A card taller than the view shows its top. The list has no extra height below the last card. A dashed border marks the hovered card until the pointer leaves the cell or the user scrolls, wherever the card is. A card that the pointer is on, in the peek or in the full Sidebar, draws the same dashes. The dashes are 1.5 pt of the text colour at 35%, because 1 pt at 8%, the solid border, did not show on a light card. The dashes are those of the drop slot of a list drag. A tinted edge on the card's side doubled the Unread edge on an Unread Topic, so the dashes alone mark the card. The Location keeps its many-coloured border and draws it dashed. A rail cell keeps its own border. The peek starts at the top of the rail, level with the mode switch, so its cards do not line up with the rail cells. The peek closes 0.3 seconds after the pointer leaves both areas.

Hold a card modifier alone for 0.35 seconds on the Board rail to see the cards above the Bench line. The peek starts at the top, even if a hover peek was open. Aligning the Location to the top hid the cards above it, so the first Location does not scroll the list. If the cards do not fit, scroll to see the rest. Press a card key to jump, or step to the next or previous card. The mark moves to the new Location, and the list scrolls by the same rule only when that card is out of view. The peek closes when the user releases the modifier, presses Escape or leaves the App Window. The hold works even when the Config turns off hold Hints.

The `peek_sidebar` Action and the Topic title open a pinned peek. Show Bench also pins the peek. Releasing a modifier leaves a pinned peek open. Use the Action again or press Escape to close it. Each peek starts with the Bench hidden. A Benched Location still shows its own card. The full Sidebar keeps its own Show Bench setting.

The Board in the peek scrolls as one list. In the full Sidebar the top cards stay above the scrolling Bench. Applying this same offset in the peek moved the card that controlled alignment. Each change could pull the list back during a scroll. The peek now scrolls once per target and lets the user scroll away.

Show Next Topic and Show Previous Topic cycle through Pinned cards and the other cards above the Bench line, including Board Sessions. This applies in both Sidebar layouts and in Sessions. From a Benched Topic the keys start at the first and last cards respectively. With no card above the line the keys do nothing. Show Bench still lets the user jump to a Benched card by number. The separate Next Topic rule after Settle, Forget or Bench stays the same.

An AppKit child panel hosts the existing Sidebar without its mode switch. AppKit tracks the rail and the panel separately so the pointer can cross from one to the other. The panel has its final width before the Sidebar measures the cards. This keeps wrapped titles from changing the first alignment. The panel leaves keyboard focus in the App Window. Opening the peek does not resize the Terminal or make tmux redraw its Panes.

With the rail on the Board, the status line shows the Active Topic and its Windows in the order of the Window keys across Sessions. It shows the Pane count for a split Window and marks Zoom. The list folds into a menu before it displaces header buttons. The full Sidebar and Sessions keep the Session header.

## Considered options

Hiding the Sidebar would hide the Agent marks. A popup after each switch would cover Terminal text and disappear before the user could select a Window. The rail and the header keep both controls in view.
