# The Mac declares sort-keys and sorts a Host's cards by the keys in its events

Decided on 2026-12-19, at Gleb's request.

> Adds to [ADR-0139](0139-a-peer-that-declares-sort-keys-gets-the-keys-and-can-put-a-card-at-a-key.md) and follows [ADR-0086](0086-a-new-request-case-needs-a-capability-and-a-side-sends-only-what-the-peer-declared.md). Step 2 of one Board of the Topics of several Hosts on the Mac: the Mac gets the keys that the Host keeps.

The Mac shows the cards of several Hosts in one Board, sorted by the Sort key (ADR-0138). A Host keeps the keys, but the `environment` events carry `order` only, so the Mac reads each card as `SortKey(legacyOrder: order)`. That is one scale for one Host and not for two. The Mac needs the keys the Host has.

## Decision

- **The Mac declares `sort-keys`.** `macCapabilities` has it, with `bench-line`. A peer that declares both has the board form `sort_keys` (ADR-0139), so the `environment` subscription of the Mac now has that form too. A peer that did not declare `sort-keys` gets the same bytes as before.
- **The `environment` events carry the keys, only for that peer.** A Topic record has `sort_key` in its `value`. Each Board Session of `board_sessions` has `sort_key`. The `bench_line` event has `sort_key` next to `bench_line`. A card with no key, and a Bench line with none, have no `sort_key`. The first item carries them, and so does each later event.
- **A key that does not parse reads as no key.** The decoder does not fail the item: the card sorts by its `order`, as the card of an older Host does. The keys of a peer are not trusted more than its other fields.
- **A change of a key with no change of `order` is an event for that peer.** ADR-0139 leaves such a change out of the events, because the wire had no key to show. For this peer the wire has it, so the event goes out. The other peers still get nothing for it.
- **The Mac keeps the keys in the side table of `EnvironmentState`**, as the Host Server does, and reads its Board from `keyedContents`. `EnvironmentState.topicContents` stays the form with no key. `LocalEnvironmentLink` reads `keyedContents` too, so this Mac's own Board sorts by the keys that its publisher has, and not by their `order`.
- **An older Host** does not declare `sort-keys`, sends no key, and its cards sort by `SortKey(legacyOrder:)` as before. A Host with this build and an older Mac send the older bytes.
- **The snapshot is not changed.** Fixtures `20-environment-sort-keys` pin both forms of the events.

## Alternatives

- **A new subscription for the keys.** The keys belong to the records they place, and a second stream would need its own ordering against the first. The events already carry each record whole.
- **A key in the record for every peer** (rule 1 of ADR-0086: a new optional key needs no capability). A peer that reads a record strictly would see a key it does not know, and the Mac would not know whether the Host sends keys. The capability tells it.
- **Send a Mac the keys through the `snapshot`.** The Mac does not subscribe to it, and it holds no Topic records.

## Consequences

- A Board that shows the cards of two Hosts can sort them with one comparison of keys.
- A record of a Host with this build is a few bytes longer on the wire for the Mac: one short string for each card.
- A Mac that declares `sort-keys` may send `put_card`. The Mac has no request that does so yet.
