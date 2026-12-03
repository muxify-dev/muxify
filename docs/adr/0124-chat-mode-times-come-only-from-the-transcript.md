# Chat Mode times come only from the Transcript

Muxify gets the Agent's Status through its existing tmux and Extension reports. The Transcript supplies the time of each Entry and Marker. While the Agent works, the Chat View counts from the current Turn Span's start. For the other Status values, it counts from the last activity held by the client.

The proposal measured 329 Claude Code turns. The time between the last message and the turn end was 0.08 seconds at the median and 0.5 seconds at the 99th percentile. The Transcript survives gaps in the Host Server's lifetime. That makes its times sufficient for the Status line, which counts in minutes. A separate Status time in tmux would require another time source and a change to each Extension.

## Conversation Feed

- A Marker can carry `at`, the time of its Transcript record. Each Host Server `head` carries `now`, the Host's clock when it sends the head. All times use UTC ISO 8601 strings with milliseconds. Clients can use `now` to correct for the difference between their clock and the Host's clock.
- A client with `turn-spans` gets `{"turn":{"turn":3,"started":"2026-12-03T18:27:20.289Z","ended":null,"duration_ms":null,"end":null}}`. The outcome is `done`, `failed`, or `aborted` when the Transcript gives one. The latest item for each turn number replaces the earlier item.
- On open, the Host sends the head and then the Turn Spans for the last 200 Entries. It also sends a running Turn Span if the Agent has started a turn before it writes an Entry. A resume can get an updated Turn Span even when the client holds all the Entries.
- The live feed sends Turn Spans when the Transcript records a start or an end. A Claude Code assistant record with `end_turn` supplies the end until a `turn_duration` record supplies the measured end and duration. A `conversation_entries` range reply includes `turns` for the Entries in that reply. A client without `turn-spans` gets the existing item kinds and range reply, with the optional time keys on heads and Markers.

The timing data follows the rules for new keys and item kinds in [ADR 0086](0086-the-mac-app-and-the-host-server-agree-on-a-protocol-and-capabilities-never-on-a-build.md). The Host Server reads the Transcript and the apps format the result, as in [ADR 0109](0109-the-host-server-reads-each-agent-through-a-chat-adapter-and-sends-a-conversation-feed.md).
