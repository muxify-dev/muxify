# An Agent brings its own Chat Adapter as a process that speaks newline JSON on stdio

> **Partly superseded by [ADR-0121](0121-an-agent-names-its-chat-adapter-in-its-pane-not-in-the-config.md):** the Agent names its Adapter in the Pane option `@muxify_agent_adapter`, and the Config's `agents` section keeps only `name`. The protocol and the lifecycle stay.

Decided on 2026-12-02, at Gleb's request, from the proposal "Membr chats in Muxify's Chat View" (route C, decisions D1 to D7).

[ADR-0109](0109-the-host-server-reads-each-agent-through-a-chat-adapter-and-sends-a-conversation-feed.md) planned tier 3: "a chat to answer", an Adapter process that the Config names. This ADR is its contract. Membr is the first Agent that uses it. Membr ships the Adapter as `membr adapter <agent>`, and Muxify knows only this protocol, so a change on Membr's side needs no Muxify release.

## An Agent names itself, and the Config names its Adapter

- **Any name in `@muxify_agent` is an Agent.** A name is 1 to 32 letters, digits, `_` or `-`. `claude`, `codex`, `opencode` and `pi` stay the built-in Agents. Any other name, such as `membr`, is an Agent with Status (tier 1) and a Terminal View. The rule that a Pane back at a shell runs no Agent applies to every name ([ADR-0004](0004-agents-report-status-through-pane-options.md)).
- **The `agents` section of the Config gives a named Agent its Adapter and its name:**

  ```yaml
  agents:
    membr:
      name: Membr              # optional; the sidebar shows "membr" without it
      adapter: [membr, adapter]
  ```

  `adapter` is the command and its arguments, run with no shell. Muxify adds the conversation id as the last argument: `membr adapter default`. A built-in name cannot take an `adapter`. The section is not app-only: the Host Server reads it from the Host's Config, because the Adapter runs where the Agent runs.
- **The sidebar shows the Config's `name`**, else the name as the Pane wrote it, with the Agent's logo when Muxify has one of that name, else a generic Agent glyph.
- **The Chat View is there for a named Agent only when the Environment's Config names its Adapter and the Pane has a conversation id** (`@muxify_agent_conversation`). Without one, the Pane has its Terminal View only.

## The process

- **One process for each conversation that something follows**, in each place that runs Chat Adapters: the Host Server, and the app for a Local Environment ([ADR-0111](0111-the-chat-view-is-a-per-window-view-in-the-terminals-place.md)). Every subscriber of the conversation, and of its sub-agents' Threads, shares it.
- **Start**: on the first `subscribe { conversation }` of the Pane, or a `conversation_entries` or `answer` for it when none runs. Its working directory is the home folder. Its environment is the server's, without `TMUX` and `TMUX_PANE`.
- **Stop**: 10 s after the last follow and the last request ended, so a quick return to the Pane does not start it again. Muxify closes its stdin. The Adapter must then exit. After 5 s more, Muxify sends SIGTERM, and after 5 s more, SIGKILL.
- **Restart**: when the process exits, or breaks the protocol, while something follows it. Muxify waits 1 s, then 2, 4, 8, 16, and then 30 s between tries. A run that lived 60 s after its `hello` sets the wait back to 1 s. Each follow is sent again, with `after` set to the last Entry that its subscriber got, so the subscriber gets no Entry twice. A request that was open when the process ended fails with `unavailable`.
- **stderr** is plain log lines that Muxify never parses. Muxify keeps the last 20 and quotes the last one when the Adapter fails.

## The wire

Each message is one line of JSON, at most 16 MiB, with snake_case keys, as in [ADR-0085](0085-the-mac-app-and-the-host-server-speak-newline-json-and-nothing-is-replayed.md). A line names its message with its one key. A side ignores a key that it does not know, so either side can add a field. A line that is not JSON, or longer than 16 MiB, is a protocol error: Muxify ends the process and restarts it.

### The first line

The Adapter writes `hello` first, within 10 s of its start:

```json
{"hello":{"protocol":1,"agent":"membr","verbs":["say","answer","threads"]}}
```

- `protocol` is 1. Muxify refuses an Adapter of another version, and shows why.
- `agent` must equal the Pane's name of the Agent.
- `verbs` are the optional requests that the Adapter takes. `follow`, `unfollow` and `entries` are not optional, and every Adapter takes them. An Adapter without `answer` sends no Approval. Without `say`, the Chat View pastes typed text into the Pane, as [ADR-0113](0113-the-chat-view-sends-typed-text-to-the-agent-as-a-paste-into-its-pane.md) says. Without `threads`, an Entry links no Thread.

### Muxify to the Adapter: requests

Each request has an `id`, a whole number that Muxify gives, which grows and is never used again for the life of the process. The Adapter answers each one exactly once with a `reply`, except `follow`, which it answers only when it fails or after an `unfollow`.

| Request | Means |
|---|---|
| `{"id":1,"follow":{"after":null,"count":200}}` | Follow the conversation. Send a `head`, then the last `count` Entries, or only the Entries after index `after`, then each new item as it comes. |
| `{"id":2,"follow":{"thread":"store-reader","after":null,"count":200}}` | The same for the sub-agent Thread with this id. Needs `threads`. |
| `{"id":3,"unfollow":{"follow":2}}` | Stop the follow with id 2. The Adapter replies to 2 with `{}`, then to 3 with `{}`. |
| `{"id":4,"entries":{"from":5012,"to":5111}}` | The Entries from index `from` to `to`, both included: at most 200. A `thread` key reads a Thread. A `to` past the end stops at the last Entry. |
| `{"id":5,"answer":{"approval":"9b1e","option":"once","answers":null,"other":null,"text":null}}` | Answer an open Approval, with the fields of the Host's `answer` request. Needs `answer`. |
| `{"id":6,"say":{"text":"what is on today?"}}` | Give typed text to the Agent as the user's turn. Needs `say`. The Adapter reads the text as the Agent's own input box would, so a command such as `/goal …` works. |

### The Adapter to Muxify: items and replies

Every item names its follow with `of`. The item's body is the same as the Conversation Feed's item of that name ([ADR-0109](0109-the-host-server-reads-each-agent-through-a-chat-adapter-and-sends-a-conversation-feed.md), [ADR-0110](0110-the-chat-view-answers-an-approval-through-the-permissionrequest-hook-while-it-shows-the-pane.md), [ADR-0117](0117-the-chat-view-shows-what-the-agents-program-wrote-on-its-own-as-rows-of-their-own.md), [ADR-0119](0119-the-chat-view-shows-which-sub-agents-still-run-and-what-each-does.md)):

```json
{"of":1,"head":{"id":"default","count":5300,"status":"done","approvals":[]}}
{"of":1,"entry":{"index":5112,"role":"user","text":"please start …","turn":5112}}
{"of":1,"entry":{"index":5320,"role":"tool_call","tool":"spawn","call":"toolu_1","text":"{…}","turn":5112,
                 "threads":[{"id":"store-reader","kind":"membr","title":"store-reader"},{"id":"log-reader","kind":"membr","title":"log-reader"}]}}
{"of":1,"marker":{"before":5301,"kind":"aborted"}}
{"of":1,"approval":{"id":"9b1e","kind":"tool","title":"Bash","body":"git push","call":null,"thread":null,"terminal":"live","options":[…],"questions":[]}}
{"of":1,"approval_closed":{"id":"9b1e","by":"chat"}}
{"of":1,"thread_activity":{"thread":"store-reader","tools":3,"now":{"tool":"Read","summary":"engine.ts"}}}
```

- **`head`** comes first on each follow, and again each time the conversation id, the Status or the open Approvals change. Muxify sets its `agent`. A new `id` makes every subscriber drop what it holds.
- **An Entry's `index` is dense**: the Entries of a conversation have the indexes 0 to `count` − 1, with no gap, and an index never changes. Membr's log index `i` is such an index. The Adapter sends the whole text; Muxify clips it.
- **`threads` is a list**, because one call can start several sub-agents. `kind` is the Agent's name.
- **`approval_closed.by`** is `chat` when this Adapter's `answer` closed it, `terminal` when any other client of the Agent answered, `timeout` and `interrupt` as for the built-in Agents.
- **A reply** is `{"reply":{"id":4,…}}`. For `entries`, it holds `"entries":[…]`. For `answer`, it is `{}` when the answer won, or `"refusal":"answered"`, `"stale"` or `"unknown"`, as the Host's `answer` gives it. For `say`, it holds the `index` of the user Entry that the text became, or no `index` when the Agent does not know it yet. For `unfollow`, it is `{}`.
- **A failed request** is `{"reply":{"id":6,"error":{"code":"failed","message":"the hub is not running"}}}`. The codes are those of [ADR-0085](0085-the-mac-app-and-the-host-server-speak-newline-json-and-nothing-is-replayed.md): `unsupported` for a request that the Adapter does not take, `invalid`, `unavailable` and `failed`. A failed `follow` ends that follow, and Muxify shows the message.

## What changes on Muxify's own wire

- **An Entry carries `threads`.** The Host sends `threads`, and also `thread` with the first of them, for a client from before. A client reads `threads`, else `thread`. The wire stays at version 2.
- **The `head` carries `verbs`**: `["say"]` when the Agent's Adapter takes `say`, else no key. An old Host sends none, so the app pastes.
- **The `head` carries `adapter_failure`** while the Adapter of the conversation cannot run: the reason, with the last line of its stderr. The Chat View shows it in place of the chat, says "Restarting…" while a restart waits, and turns Send off with the reason. An Approval cannot be answered then: `answer` fails with `unavailable`.
- **A new Host request `say { conversation, text }`** gives the text to the Adapter. Its answer is `{ index }` or `{}`. The Chat View sends it in place of the paste when the `head` has `say` in `verbs`.
- **The Pending Message of a `say` with an `index`** ([ADR-0114](0114-the-chat-view-shows-a-sent-message-at-once-as-a-pending-message.md)) is taken by the Entry with that index, not by the next turn. A `say` with no `index` keeps the rule of the turn.

## Considered Options

- **The Config's Adapter makes a name an Agent**, so a Pane with `@muxify_agent membr` is an Agent only when the Config has `agents.membr.adapter`. Rejected: tier 1 of ADR-0109 promises Status to any Agent that has an Extension, and an Agent without an Adapter still has a Status for the sidebar. The sidebar, the CLI and the Host's records read the Panes in places that do not hold the Config, and they would each need it to tell an Agent from a Pane.
- **`chat_view.adapters.membr`**, the draft key. Rejected: `chat_view` is app-only (ADR-0115), and the Adapter must run on the Host. The `agents` section also holds the Agent's name.
- **The Host Server's own envelope** (`id`, `kind`, `item`, `end`) on the Adapter's wire. Rejected: an Adapter's author would write the envelope, the preamble and the `hello` exchange, for one client that never sends events with keys. One key per line, with `of` and `reply`, is enough.
- **A summary item and a zoom request for Membr's summarized past.** Rejected in D7: the Entry index is dense, and the Chat View pages through every message.
- **One process for each subscriber.** Rejected: two Chat Views of the same Pane would start two clients of the Agent, and a Thread follow would start a third.

## Consequences

- An Agent's author writes one program that reads requests on stdin and writes lines on stdout, in any language, and tests it by hand in a terminal.
- A Membr Pane whose hook still writes `claude` gets no Chat View from its Adapter. The hook must write `membr` and the conversation.
- Each SSH client has its own Host Server ([ADR-0088](0088-the-host-clis-server-lives-on-a-channel-of-the-attachments-ssh-master.md)), so the Mac and the phone each start their own Adapter for the same conversation.
- A Host Server or an app from before this change shows a named Agent's Pane as a plain Pane.
