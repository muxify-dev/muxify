# A Command also matches its hidden Partner's title, and ties rank by the last run

Decided on 2026-12-02, at Gleb's request.

On a Benched Topic, "bench" in the Commands palette listed Unbench fifth of six. Muxify already hid Bench there, so the order was the only problem. The ranker scored only the letters: "bench" starts a word in "Hide Bench" and scores 128, but it is inside the word "Unbench" and scores 96. "pin" on a Pinned Topic put Unpin third, behind Set Topic Note and Clear Topic Note. "read" with nothing to Mark Read put Mark Unread last. Rows with an equal score kept the order of the cases in code, which no state or habit changed.

## A Command also matches its hidden Partner's title

- Each Command names its Partner, or none, in one exhaustive switch, as it names its CLI verb. The pairs are Bench and Unbench, Pin and Unpin, Mark Read and Mark Unread, Show and Hide of the Bench, Sidebar, Terminal and Browser, Maximize and Restore, and Switch to Sessions and Switch to Board.
- While the palette hides a Command's Partner, the Command also matches the Partner's title. When both show, as Mark Read and Mark Unread can, neither gets it.
- The Partner's title is a search field that matches and never shows. A row that matched only through it has no marked letters and no detail line.
- Show and Hide pairs get it too. So "show bench" finds Hide Bench while the Bench shows, and "show" lists the Hide Commands of what shows before Show Next Session.

## The last run orders Commands with an equal score

- The `visit` tiebreak, already in the default `tiebreak`, ranks a Command by its last run. It orders only rows with an equal score: a better match always comes first.
- The `command_runs` table of the state database keeps one time per Command, by its name in code, so a new title keeps its runs. It has no `environment`: a Command is the user's, so a run in one App Window ranks in each other App Window when its palette opens.

## Considered Options

- **A hand-kept list of extra words per Command.** Not chosen: each word must be kept by hand, and it lifts rows in states where the user does not want them. "bench" on Choose Unbenched… put it third above the Bench line.
- **The Partner's title only for the "Un" pairs.** Not chosen: Show and Hide pairs then cannot be found by the word of their hidden Partner.
- **The Partner's title in the detail line.** Not chosen: the row then reads as two Commands.
- **Commands that act on the current card first on a tie.** Not chosen: "move" on a Topic then puts Move Topic Up before Move Pane, also for a user who moves Panes more often.
- **A weight per Command, or a boost while the card is in a state, added to the score.** Rejected, as in the weighted sum that ranking by score rejected: the order is hard to predict, and the numbers need tuning.
- **The runs as visits, in the `visits` table.** Not chosen: a run is not a visit to a place, and that table keeps each Environment apart.
