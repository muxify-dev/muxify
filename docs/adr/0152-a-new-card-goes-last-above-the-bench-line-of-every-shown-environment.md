# A new card goes last above the Bench line of every Shown Environment

Decided on 2026-12-28, at Gleb's request.

> Adds to [ADR-0138](0138-the-boards-order-is-a-string-key-on-one-scale-that-every-host-shares.md), [ADR-0139](0139-a-peer-that-declares-sort-keys-gets-the-keys-and-can-put-a-card-at-a-key.md) and [ADR-0141](0141-one-board-shows-the-cards-of-every-shown-environment.md).

New Topic, Unbench and Unpin put the card last above the Bench line of its own machine. The one Board sorts the cards of every machine by their Sort keys. So a new Topic on Local could show in the middle of the list, above the cards of a Host with later keys, and the user had to look for it.

## Decision

- **New Topic, Unbench and Unpin put the card after the last card above the line of any Shown Environment.** The client knows that card, so it sends the card's Sort key as `after` in the `create`, `unbench_topic` or `unpin` command. An own card with a later key wins, so `after` never moves a card up.
- **The machine still chooses the card's key and keeps its own Bench line.** The new key is right after `after`, below the line.
- **When the machine's line is not past `after`, the line goes along.** It moves to right after the new card. Each Benched card that it passed gets a new key after it, in the same order, so no card leaves the Bench. The card, the line and these cards change in one write.
- **A new capability, `place-after`.** The Host Server and the Mac declare it. A server without it would ignore the key, so the client leaves `after` out, and the card goes last above the line of its own machine, as before. A key of more than 64 characters is refused, as for `put_card`, and a client does not send one.
- **With one Shown Environment no `after` is sent.** The `muxify` CLI sends none, because it knows one machine. A new Topic in the place of a Board Session still takes that place.

## Alternatives

- **Create the Topic, then `put_card`.** Rejected: the card would show in one place and then jump, and a break between the two requests would leave it in the wrong one. A `put_card` past the machine's line would also put the card on the Bench.
- **The client sends the exact key.** Rejected: only the machine knows its own cards and line at the time of the write.
- **Refuse a key past the line, or stop at the line.** Rejected: the card would show above the other machine's cards again, which is the fault.
- **One Bench line for all machines.** Rejected: a machine must work alone, and ADR-0141 decided this.

## Consequences

- The place is right on a machine only after its Muxify is updated.
- The keys of a Board that gets many cards this way follow the largest key of all machines. ADR-0138's packing keeps them short.
