# The Board's order is a string key on one scale that every Host shares

Decided on 2026-12-18, at Gleb's request.

> Adds to [ADR-0106](0106-one-movable-bench-line-replaces-in-play-the-guests-and-the-open-places.md). The Bench line stays a place in the order. Step 1 of one list of Topics across Hosts: no change that a user sees.

Each Host numbered its cards with `order REAL`. A move gave a card a number between the numbers of its neighbours, and a renumber kept the spread when no number fitted. The numbers of two Hosts mean nothing together: Host A's `3.5` and Host B's `3.5` are not the same place. A list that holds the cards of several Hosts needs one scale.

## Decision

- **A card's place is a Sort key**: a string of the digits `0-9A-Za-z` that never ends in `0` and sorts by its bytes. The Bench line has one too. `topics`, `board_sessions` and `bench_line` have a `sort_key TEXT` column. A migration adds the three columns.
- **A move gives only the moved cards a key.** Cards that stay keep theirs. The cards that stay are the longest run of cards that is already in order; the others get keys between the nearest staying keys. A renumber of the whole Board never happens.
- **Each new key ends in two random digits**, so two Hosts that put a card in the same gap get two keys. Every new key has them: when the plain key between two bounds is a prefix of the upper bound, so that digits after it would not sort below it, the Host picks another key between the bounds that is not a prefix of the upper one.
- **One import rule, on every open, writes only what changed.** The Host walks each Board in the order that `order` gives (Pinned cards, then `order`, then `created_at` with the newest first, then `id`; the Bench line by its `order`). A card with a valid key keeps it. A Topic with no valid key (none, or text that is not a key) starts from a key of its `created_at`, newest first. A card with no valid key and no time, a Board Session and a Bench line with none start from nothing. Then the shared walk of the gaps runs: the longest strictly increasing run of keys stays, and every other card, with no key or with a key out of order, gets a key between its staying neighbours. A card that an older build moved has a key that is out of order against its new `order`, so it counts as moved, and a card that an older build added lands at the place of its `order`. At the first open of the new build the result sorts as the Board did. The save then mirrors `order` from the keys, so the keys and `order` agree after every open. A Settled Topic has no key.
- **`order` stays as the card's place for an older reader.** On every save the Host keeps `order` in the order of the keys, and changes the number of a card only when its number is out of order, so one move does not write every card. The wire is not changed: the `environment` events and the snapshot carry `order`, and a Mac that reads a remote Host reads a record with no key as `SortKey(legacyOrder: order)`, which keeps the order of the numbers.

## Alternatives

- **Keep `order REAL`, and a Host-wide renumber when two Hosts join.** A Double has only so many halvings before two neighbours meet, and a renumber of a list that two Hosts write is a race.
- **`INTEGER` with a large step.** It meets the same wall after a few moves into a gap and needs a renumber of the other cards. The renumber writes every card and races.
- **A key with no random digits.** Two Hosts that put a card in the same gap get one key, and the cards sort by `id` by chance.

## Consequences

- A key grows by about a digit for each 5 moves into the same gap, and a gap that has had 200 moves in one place has a key of about 40 digits. The first move into a gap gives a key at most 3 digits longer than the longer neighbour (a midpoint digit and the 2 random digits). The import seeds a Board from `created_at` with 7-digit keys, so its first moves give keys of at most 10 digits.
- An older build that moves a card changes `order` only, and its Bench line row has no key. The next open of the new build finds the keys out of order against `order` and fixes them, so the Mac's own UI, which reads `order` only, and the Host's operations, which read the keys, show one Board. Step 2 sends the keys, so an older build stops writing the Board.
- The shared walk of the gaps (`TopicOrder.fillingGaps`) is the one place that decides which cards keep their place. It serves the new keys, the mirror of `order`, and the first import of the Bench line.
