# A drop past the middle of the Bench line crosses it

Decided on 2026-12-14, at Gleb's request.

> Supersedes in part [ADR-0133 A drag across the Bench line puts the card next to the card](0133-a-drag-across-the-bench-line-puts-the-card-next-to-the-card.md): "**The line is no place to land.**" and its rejected option "**A drop on the line moves the card across it.**" The other points of ADR-0133 stay.

ADR-0133 made the Bench line no place to land. A card that the user dropped on the line stayed on its own side, because it had passed no card on the other side. To bring the first Benched card up by drag, the user had to take it past the middle of the last card above the line. A drop on the line looked like a move across it, and then nothing moved. ADR-0133 rejected a move across the line because the user would see a card go to the Bench, or come up, without a card that it went next to. The drop slot answers that reason: it shows the new place before the card lets go.

## Decision

- **Past the middle of the line, the card crosses it.** When the pointer is past the middle of the Bench line, and the card has passed no card on the other side, the card lands next to the line on that side. From below, it goes last above the line, and one more card shows. From above, it goes first on the Bench, and one card fewer shows. When the pointer passes the middle of a card on the other side, the card lands next to that card, as ADR-0133 says.
- **The drop slot shows the place.** The outlined slot opens next to the line on the other side before the card lets go, as it does next to a card. A hidden Bench opens for a card from above, as before.
- **The move is a move next to a card when it can be.** Last above the line is after the last card above it, and first on the Bench is before the first Benched card, so the Host does the move with `move_card` `after` or `before`, as for every other drop. With no card that is not Pinned above the line, the move is Unbench. With an empty Bench, the move is Bench. Each of these puts the card in the same place.
- **A Pinned card still moves only among the Pinned cards.** The Bench line is not in their list, so a Pinned card never crosses it.

## Considered Options

- **Only up from the Bench.** Rejected: a card from above that is dropped on the line would still stay above it. The line must work the same from both sides.
- **Keep ADR-0133.** Rejected: a drop on the line looked like a move and did nothing.

## Consequences

- A drop on the line changes the number of cards that show, and the slot shows it before the drop.
- `StackLayout.placement` gives a place next to a divider. The Board turns a place next to the Bench line into Unbench or Bench only when no card is on that side.
