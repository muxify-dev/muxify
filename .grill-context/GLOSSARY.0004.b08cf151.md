---
fragment: b08cf151
generation: 0004
branch: muxify-host-turn-spans
---

+ Marker
  A point between Entries that records an event such as compaction or an interruption. Its time, `at`, is the time of the Transcript record that made it.
  under: Agents

+ Turn Span
  The start, end, and outcome of one turn, with its duration when the Transcript gives enough information.
  under: Agents

+ Last activity
  The most recent time of an Entry or Marker that the Chat View holds.
  under: Agents

~ Conversation Feed
  The Host Server's live stream of one Agent conversation. It carries the Entries after an index the app names, the Markers, the Status, the open Approvals, and the Turn Spans.
  was: The Host Server's live stream of one Agent conversation: its Entries after an index the app names, its Status, and its open Approvals.
  under: Agents
