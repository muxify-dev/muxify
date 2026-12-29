# A block after the title names the Host

Decided on 2026-12-29, at Gleb's request.

> Changes where [ADR-0141](0141-one-board-shows-the-cards-of-every-shown-environment.md), [ADR-0143](0143-sessions-mode-lists-the-sessions-of-every-shown-environment.md), [ADR-0149](0149-each-place-names-the-host-of-what-it-shows.md), [ADR-0151](0151-go-to-lists-every-shown-environment.md) and [ADR-0153](0153-a-command-with-no-single-target-acts-on-every-shown-environment.md) put the Host's name.

A card had the Host's name in grey at the start of its details line. Most cards have nothing else on that line, so the name made the card one line higher, and it was hard to see.

## Decision

- **The Host's name is in a small grey block with bold text, right after the title**, on the cards of the Board and of Sessions mode, and on the rows of the Command Palette that name a Host: Go to…, Choose Unbenched…, Forget Settled Older Than… and Remove Worktree….
- **Local has no block.** As before, the block shows only while more than one Environment is shown.
- **The block has the full name, and the title gets the room first.** A long name is cut at its end. Next to a long title the block keeps room for a few letters. When the title wraps, the block is on its first line. When the card is too narrow for a word of the title beside the block, as on a Settled card in a narrow Sidebar, the block goes under the title.
- **⚠ is in the block of a card** while the Host state warns.
- **The name stays searchable.** The query marks its letters in the block. VoiceOver reads it after the title.

## Alternatives

- **A short label from the Config.** Rejected by Gleb: one more thing to set up.
- **A block for Local too.** Rejected: most cards are Local, and a name on each of them says nothing.
- **The name as text in the title.** Rejected: a title can hold the same word, and a copy or a completion of the title would take the name with it.

## Consequences

- `PickCandidate.machine` holds the name, so no caller puts it in the details.
- The block adds no line to a card with room for it. A title can wrap a little sooner than on a Local card.
