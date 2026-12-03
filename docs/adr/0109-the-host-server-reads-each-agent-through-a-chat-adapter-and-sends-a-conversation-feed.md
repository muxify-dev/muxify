# The Host Server reads each Agent through a Chat Adapter and sends a Conversation Feed

Decided on 2026-11-28, before the build, in the Chat View proposal.

The Mac app and the phone show an Agent's Pane as a Chat View. Both apps need the same conversation, and the phone must not parse vendor formats or load an 11 MB Transcript over SSH. So the Host Server makes the chat, and both apps only draw it.

- **The Host Server parses.** The decoders stay in MuxifyCore, as [ADR-0023](0023-muxify-reads-agent-conversations-from-the-vendors-transcripts.md) chose. An app gets Entries and never sees a vendor format. The Entry gets optional fields for the chat: the vendor's call id, a link to a sub-agent's conversation, image placeholders, the full length of clipped text, and its turn. A new field never changes an Entry's index.
- **A Conversation Feed is a subscription keyed by Entry index.** The app names the last index it has, with `after`, and gets the Entries after it. After a return from the background, the app asks again with its own cursor. The Host Server keeps no queue and replays nothing, as [ADR-0085](0085-the-mac-app-and-the-host-server-speak-newline-json-and-nothing-is-replayed.md) requires. A first open asks only for the last Entries, and scrolling up asks for older ones.
- **Conversation times come from the Transcript.** The Host Server adds times to Markers and sends Turn Spans to clients with `turn-spans`. Each head also carries the Host clock. See [ADR 0124](0124-chat-mode-times-come-only-from-the-transcript.md).
- **Extensions record the Transcript path.** Claude Code, OpenCode and Pi set the Pane option `@muxify_agent_transcript`, and Codex writes the path in its report file. The search by conversation id stays as the fallback for an older Extension.
- **A Chat Adapter turns one kind of Agent into Entries, Status and Approvals.** An Agent gives what it can, in four tiers:
  0. Nothing: the Pane has its Terminal View only.
  1. Status, from an Extension, as [ADR-0004](0004-agents-report-status-through-pane-options.md) says.
  2. A chat to read: an append-only Transcript that MuxifyCore can decode, or Muxify's own `muxify-chat/1` JSONL. The built-in file Adapter reads it, and the Agent's author writes no Adapter.
  3. A chat to answer: an Adapter process that speaks newline JSON on stdio with the Host Server. The Claude Code and Codex Adapters are built in. Any other Agent, such as Membr, names its Adapter command in the Config.
- **Each Approval item carries what the Agent allows.** It has its own `options`, a `terminal` field that says if the terminal can also answer now (`live` or `blocked`), and the `call` of its Entry. `approval_closed` says what closed it: `chat`, `terminal`, `timeout` or `interrupt`. So an app draws every Agent's Approvals with no code per Agent. [ADR-0110](0110-the-chat-view-answers-an-approval-through-the-permissionrequest-hook-while-it-shows-the-pane.md) gives the values for Claude Code and Codex.

## Considered Options

- **The phone parses raw JSONL.** Rejected: each vendor format would be parsed twice, in Swift and in TypeScript, and the phone would load whole Transcripts.
- **A request on open and on each Status change, in place of a subscription.** Rejected: the app misses the Entries written between two Status changes.
- **Only built-in decoders in MuxifyCore, one per Agent.** Rejected: each new Agent, and each Agent's Approvals, would need Swift code and a Muxify release.
- **Only files: every Agent writes `muxify-chat/1`, and answers go through a second file.** Rejected: answers through files race, and Claude Code and Codex would need a converter.

## Consequences

- **The feed sends Entries as plain items, not keyed events.** [ADR-0085](0085-the-mac-app-and-the-host-server-speak-newline-json-and-nothing-is-replayed.md) lets a newer keyed event replace an unsent one, and ends a client that cannot keep up. Under that rule, an Entry of a new conversation could go out before the `head` that tells the client to drop the old one. So each subscription sends its items in order through its own queue, and a slow client makes only its own subscription wait. The frames on the wire are the same.
