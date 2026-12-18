# A peer that declares sort-keys gets the keys and can put a card at a key

Decided on 2026-12-18, at Gleb's request.

> Adds to [ADR-0138](0138-the-boards-order-is-a-string-key-on-one-scale-that-every-host-shares.md) and follows [ADR-0086](0086-a-new-request-case-needs-a-capability-and-a-side-sends-only-what-the-peer-declared.md). Step 2 of one list of Topics across Hosts: the Host shows its keys and takes a key.

The phone shows one list of the Topics of every Host, sorted by the Sort key. A Host keeps the keys, but the wire carries `order` only. The phone cannot sort cards of two Hosts with `order`, and it cannot put a dropped card at a place that every Host understands.

## Decision

- **A new capability, `sort-keys`.** The Host Server declares it. `macCapabilities` is not changed. A peer that declares `sort-keys` and `bench-line` has the board form `sort_keys`. A peer with `bench-line` only has the `bench_line` form, as before. `sort-keys` with no `bench-line` has no effect, because a put needs the line.
- **The `snapshot` carries the keys, only for that peer.** Each card of `pinned`, `unpinned.above` and `unpinned.below` has `sort_key`. `unpinned` has `sort_key` for the Bench line, `null` when the Board has no line. A Pinned card has its key too. A card that is not on the Board (a Session with no Topic) has no key. Without the capability the frame is the same bytes as before.
- **The keys come from the events the Host Server builds its state from.** `EnvironmentState` reads `order` only for the Mac, so it keeps a side table of the keys that these events carry. The `.benchLine` event has an optional `key`. The `environment` events on the wire are not changed. A change of a key with no change of `order` is a change of the state too, so the peer gets a new `snapshot`. No peer gets an `environment` event for it: the wire has no key, so the event would repeat what the peer has. The `environment_show` answer and the CLI carry no keys.
- **A new request, `put_card`**, in `environment`: `{"put_card":{"key":"2V"}}`, with the same `target` as `move_card` (a Topic or a Board Session). It needs `sort-keys` (and `bench-line`); a peer without them gets `unsupported`, as for any other capability command.
- **The Host parses the key at the boundary.** `SortKey` decodes only a valid key, so a text that is not a key fails at the decode, before any work, with the error that every bad request has. A key is never repaired.
- **The card takes the key, and its side of the Bench line follows from the key.** A key that sorts at or before the line's key puts the card above the line, a key after it puts the card on the Bench: the rule of ADR-0106. A Board Session put on the Bench leaves the Board, as it does for Bench. A Pinned card stays Pinned, and its key orders it among the Pinned cards only.
- **A key that another card has is not kept.** The card gets a key right after that card: between the key and the next greater key. A card that has such a key already keeps it. A key equal to the line's key puts an unpinned card last above the line. Keys are unique within each group (the Pinned cards; the other cards and the line), so two keys of a group never tie. A Pinned card and an unpinned card may have one key, as they never sort together.
- **The write goes through `TopicTransaction`**, so `order` is mirrored as for every other move.
- **The request is idempotent and last write wins.** It has the policy `rerun` (ADR-0093): the same key sent twice writes nothing the second time, and the answer is the same. Two peers that put one card at two keys leave the key that the Host wrote last (ADR-0080). The exception is a Board Session that the first put sent to the Bench: it is gone, so the second put fails as a missing card, unless a Request id replays the first answer. A peer that sends `put_card` without a Request id, and sends it again after a retry, treats that missing-card error as success.
- **A key has at most 64 characters.** A longer key is `invalid` at the decode, as a text that is not a key is. The Host's own keys stay far shorter.
- **A Settled or a missing card gives the error of `move_card`** (`TopicFailure` of the same kind and message).

## Alternatives

- **Put the keys in `order`.** `order` is a number, and older peers read it. A key in it would break them.
- **One key field on every `snapshot`.** A peer that did not declare the capability would get a field it does not know (ADR-0086, rule 1).
- **A move "after this card" with the key that the Host chooses.** The phone cannot show the result before the Host answers, and two Hosts could not agree on one place. The phone chooses the key, and every Host takes it.

## Consequences

- The phone can sort the cards of all Hosts with one comparison and put a dropped card at any key it chooses.
- A Host with this build keeps the keys of the Board Sessions in memory too, so the side table grows with the Board: one short string for each card.
- The CLI has no verb for `put_card` (`.noMirror`): it moves a card next to another card, and the key is for a peer.
- Fixtures `19-sort-keys` pin both forms of the `snapshot` and the request. The phone's `scripts/sync-protocol-fixtures.sh` copies them.
