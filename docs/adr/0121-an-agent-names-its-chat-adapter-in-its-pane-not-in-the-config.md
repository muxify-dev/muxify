# An Agent names its Chat Adapter in its Pane, not in the Config

Decided on 2026-12-02, at Gleb's request.

> Supersedes in part [ADR-0120](0120-an-agent-brings-its-own-chat-adapter-as-a-process-that-speaks-newline-json-on-stdio.md): the `adapter` key of the Config's `agents` section. The protocol, the lifecycle and the rule that any name is an Agent stay.

> **Changed by [ADR-0129](0129-an-agents-pane-opens-in-the-chat-view-from-the-hosts-agent-phase.md):** a built-in Agent's Pane offers the Chat View from its Agent Phase, before it has a conversation id. The rule here stays for an Agent that is not built in: it needs a conversation id and an Adapter.

ADR-0120 put the Adapter's command in the Config, as `agents.membr.adapter: [membr, adapter]`. The Agent already tells Muxify its name, Status and conversation through Pane options ([ADR-0004](0004-agents-report-status-through-pane-options.md)). Its Adapter is a fact of the same kind. In the Config it had three costs:

- Each machine that runs the Agent needs a Config entry before the Chat View shows, and a missing entry gives no reason.
- The Host Server finds the command on its own `PATH`. A Host Server that SSH starts can have a shorter `PATH` than the shell that runs the Agent.
- The command can name a different version of the program than the one that runs in the Pane.

## The Pane option `@muxify_agent_adapter` names the Adapter

- **The Agent's hook writes the command and its arguments as a JSON array of non-empty strings**, next to `@muxify_agent` and `@muxify_agent_conversation`, and clears it with them when the Agent exits:

  ```sh
  tmux set -p -t "$TMUX_PANE" @muxify_agent_adapter '["/Users/me/.bun/bin/membr","adapter"]'
  ```

- **Muxify runs it as ADR-0120 says**: with no shell, on the machine that runs the Agent, with the conversation id as the last argument.
- **A value that is not such an array names no Adapter.** The Pane then has its Terminal View only, as a Pane with no option has.
- **The Chat View is there for a named Agent** when the Pane has a conversation id and names an Adapter. A built-in Agent's option is ignored: it reads its own Transcript.
- **One process serves each conversation.** When two Panes of one conversation name different commands, the first live Pane in the snapshot starts it. A running process keeps serving until its last subscriber leaves, even when the option changes.
- **The Config's `agents` section keeps only `name`.** `adapter` there is an unknown key.

## Considered Options

- **The Config overrides or turns off the Pane's Adapter.** Rejected: nothing needs it yet. An Agent that should have no Chat View does not write the option.
- **The option holds the whole command, with the conversation in it.** Rejected: the conversation is already in `@muxify_agent_conversation`, and ADR-0120's Adapters take it as the last argument.
- **A shell string in place of a JSON array.** Rejected: Muxify would have to split words the way a shell does, and the Adapter runs with no shell.

## Consequences

- An Agent gets the Chat View with no Config on any machine, the phone's Host Server included.
- A Pane option is something any process of the user's tmux server can write, and Muxify runs it. That process can already run commands in every Pane with `send-keys`, so this gives it nothing new.
- The Host Server and the app no longer read the Config for Adapters. The app reads `agent_adapter` from the Pane on the Environment's wire, so a Remote Environment's Panes need no Config on the Mac.
- Membr's hook `membr-pane-status` writes `@muxify_agent_adapter` on `open` and clears it on `close`. Membr itself does not change.
