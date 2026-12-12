# Tags are removed from the app, the Host CLI and the Host Server

Decided on 2026-12-12, at Gleb's request.

The user does not use Tags. A Tag was a short name on a Topic (`#backend`), defined in the Config under `topics.tags`. It had chips in New Topic and Edit Tags, marks on cards, a filter in Go to…, `muxify topic tag`, and variables in the Sidebar Formats. This code costs a part of the palette, the Config, the CLI and the Host Server protocol, and no one uses it. Muxify Mobile only read Tags: it showed them, and it never made one.

## Decision

- **Tags are gone.** The glossary entries Tag and Tag Mark are removed. So are `Tag`, `ConfigTags` and `TopicTagChange`, the field `tags` of a Topic record, the Edit Tags action, the chip field of New Topic, the Tag filter and Tag rows of Go to…, `muxify topic tag`, and the options `--tag` of `topic new` and `go-to`. New Topic takes the whole text as the title, so `#` is plain text.
- **Mobile goes first.** The Host makes Tags, and Mobile only reads them. The Mobile change, which stops reading Tags, is released before this one. Then no phone in use waits for a key that the Host no longer fills.
- **The column `topics.tags` stays, unused, with no migration.** `outcome`, `topics.guest` and `open_places` stay the same way (the schema never drops a column). An older build opens the same file and still reads the column. Its default `'[]'` keeps each new insert valid. A new build does not read it and does not write it, so a Tag set by an older build stays in the file and is not shown.
- **An old Config gets the normal problem.** The keys `topics.tags`, `sidebar.tag_placement`, `sidebar.formats.topic.tags`, `pick_lists.tags` and the keybinding `edit_tags` are unknown keys: each gives one Config problem with its line, and the rest of the Config loads, as `topics.insert_position` does. A Format that uses `#{topic_tags}`, `#{tag}`, `#{tag_count}` or the `T` loop gives the problem for an unknown variable, and that Format keeps its default. There is no special handling.

## The protocol

[ADR 0086](0086-the-mac-app-and-the-host-server-agree-on-a-protocol-and-capabilities-never-on-a-build.md) rule 3 does not let a protocol remove or rename a message key. A bump of the protocol would cut off every phone that is out, and Tags are not worth it. So the protocol stays at its number, and:

- **The `tags` key stays on every message that had it, and it is always `[]`.** This is the Topic of the environment snapshot, the `TopicSummary`, the `TopicDetail`, the Board's snapshot and a Go to… row. `RetiredTags` in `MuxifyCore` writes the empty array, and reads any value or no key. An older reader that needs the key finds it, and finds no Tag. The fixtures of earlier releases still decode.
- **The request keys are removed.** `create` has no `tags`, `go_to` has no `tag`, and there is no `tags` request. A decoder ignores an unknown optional key (rule 1), so a request from an older Mac or phone still decodes: the Host ignores its `tags` in `create` and its `tag` in `go_to`. An older Mac that sends the `tags` request gets a decode failure, and only the Tag edit is lost.
- **Not handled: a new Mac with an older server that has Tags.** Such a server can send a Go to… row whose target is `{"tag": ...}`. The new `GoToTarget` has no such case, so the Mac fails that answer. This needs an older Host that has `topics.tags` in its Config. The Host CLI install updates the Host with the Mac, so the case is rare, and the fix is to update the Host.
- **The text of the CLI changes.** `topic list` and `topic show` print `id`, a tab, and the label. The Tags column is gone, and so is the Tags field of each topic line of `environment show`.

## Consequences

- `pick_lists.tags` and the row kind `tag` do not exist, and the `show` list of a Command Palette cannot name them.
- The test files `PaletteTagsTests`, `PaletteChipsTests` and `TagTests`, and the e2e checks that only proved Tags, are removed with the code.
- Old ADRs that talk about Tags stay as they are, as history.
