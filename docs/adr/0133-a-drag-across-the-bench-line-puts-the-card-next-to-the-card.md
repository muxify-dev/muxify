# A drag across the Bench line puts the card next to the card

Decided on 2026-12-12, at Gleb's request.

> Supersedes in part [ADR-0106 One movable Bench line replaces In Play, the Guests and the Open Places](0106-one-movable-bench-line-replaces-in-play-the-guests-and-the-open-places.md): "**Trade and Replace from Bench stay.** A drag across the Bench line that ends on a card on the other side is a Trade: the two cards exchange their positions, and no other card moves. It is the one step that brings a card up from deep in the Bench." Trade goes. Replace from Bench stays, as that ADR says. The same ADR lists `trade` among the `move_card` values that stay, and names a Trade in the list of moves that take a Board Session off the Board. Read both without Trade.

A drag of a card had two rules. On its own side of the Bench line, the card went before or after the card that the pointer passed, and the cards in between moved. Across the line, the card traded: it let go on a card, the two cards exchanged their positions, and no other card moved. A drag across the line and not on a card changed nothing. The Sidebar needed a second landing, a "⇄ Trade" mark, a step-aside scale, a pass of two cards on curves, a ghost of the card that comes to the place, and a `trade` request in the Host Server, the CLI and the phone. Gleb rarely uses a Trade, and the second rule has no UX reason that the first rule cannot meet.

ADR-0106 kept the Trade for one reason: it is "the one step that brings a card up from deep in the Bench". The first rule already does that, in one step. `TopicOrder.moving` works on the whole order with the Bench line in it, so a card that goes before or after a card on the other side crosses the line with the move.

## Decision

- **One rule for a drag.** A lifted card lands before the first card above it whose middle the pointer passed, or after the last card below it whose middle the pointer passed, on either side of the Bench line. The Sidebar shows the place as an outlined slot, and the cards between make room, as they do on one side. The Host does the move with `move_card` `before` or `after`.
- **The line is no place to land.** Superseded by [ADR-0136](0136-a-drop-past-the-middle-of-the-bench-line-crosses-it.md): past the middle of the line, a card lands next to it on the other side. Before: a card never lands next to the Bench line. When the pointer is on the line, the card lands where the cards that the pointer passed put it. A card above the line that is dropped on the line stays above it, and a Benched card that is dropped on the line stays on the Bench. This needs no special case, because the line is not an anchor of a card, as it was not before. A drag of the line itself stays as it was: it lands between cards, also above the first card that is not Pinned, and `move_bench_line` `after` takes it.
- **The line stays among the other cards.** A card that crosses the line changes the number of cards above it by one, as ADR-0106 says of every move across it. A card that goes below the line leaves one card fewer on the Board, and a card that comes up from the Bench shows one card more. A drag of a Benched card onto any card above the line puts it there in one step, and no card goes down in exchange. A Board Session that lands below the line leaves the Board, as before.
- **A hidden Bench still opens for the drag.** A card above the line that the pointer takes past the hidden line shows the Bench until the card lets go. The card that a drop sends to the Bench shows under the line until the Sidebar folds it in.
- **Unbench, Choose Unbenched… and Bench stay.** Each is a step that does not need a drag: Unbench puts a Benched card last above the line, Choose Unbenched… sets all the cards above the line, and Bench puts a card first below it.
- **Replace from Bench stays.** It is a different step: the chosen Benched Topic takes the position of a card above the line, and the replaced card goes to the end of the list. A drag cannot say "the end of the list".
- **The Host Server does not take `trade` in `move_card`.** The values `up`, `down`, `before` and `after` stay. `muxify topic move` loses `--trade-with` and `--trade-with-session`. Use `--before` or `--after` with the card on the other side. Muxify Mobile stopped sending `trade` and sends `before` or `after` across the line (Mobile ADR 0067).
- **The wire rule of ADR-0086 is broken once, on purpose.** Rule 3 says that a removal of an enum value is never allowed within a protocol. `trade` has one sender left that we know of, an older build of the phone, and it cannot work with a Host that does what the user decided. We remove the value in the same release as the Mac's change, and the Host refuses a `move_card` with `trade` as an unknown move. An older phone shows the refusal on a drag across the line until it updates. We accept this. We do not keep a hidden `trade` that no screen offers, because it would be a second rule that only a tool can reach.

## Considered Options

- **Keep the Trade and add the new landing beside it.** Rejected: two rules for one drag, with a mark that says which rule the pointer is on. This is the special case that the user wants gone.
- **Keep the Trade on the Host for the CLI, and remove only the Sidebar's landing.** Rejected: a verb that no screen reaches stays in the CLI, the wire, the tests and the docs, and it keeps the word Trade in the glossary for one flag.
- **Let a card land next to the Bench line.** Rejected: the line is no card, and a card has no rule for "before the line". A drop on the line would need its own meaning: above or below it. The cards that the pointer passed already say it.
- **A drop on the line moves the card across it.** Accepted later by [ADR-0136](0136-a-drop-past-the-middle-of-the-bench-line-crosses-it.md), because the drop slot shows the new place. Rejected here: a drop that the pointer did not take past a card would change the number of cards that show. The user then sees a card go to the Bench, or come up, without a card that it went next to.
- **Keep the animation that passes two cards, for a move across the line.** Rejected: one card moves, and the others make room. The drag has one animation for every landing.

## Consequences

- A drag on either side of the line and across it uses one landing, one slot and one request.
- The Sidebar loses the Trade mark, the ghost, the step-aside scale and the path of two cards. `ListDrag` loses its `trading` phase and its `onTrade` callback.
- A drag that crosses the line changes the number of cards that show. Before, a Trade kept it.
- An older phone that sends `trade` gets a refusal until it updates.
- The word **Trade** leaves the glossary. The old ADRs keep it, as they say what the product did then.
