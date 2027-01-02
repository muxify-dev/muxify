# Agents

Muxify knows each Agent that runs in a Pane: Claude Code, Codex, Pi or OpenCode. It shows each Agent's Status (`working`, `blocked`, `done` or `failed`) and marks it Unread when it has news for the user.

## Start a helper

1. Write the full task to a file, such as `/tmp/<task>.md`. The helper gets its task only from its start command, because its Pane takes input from the user.
2. Start it in a new Window of your Session: `muxify window new -- claude "Read /tmp/<task>.md"`. Use the command of the Agent you want. It prints the new Window's id, such as `@14`.
3. Find its Pane: `tmux list-panes -t @14 -F '#{pane_id}'`.

This recipe is for a helper beside your own work. For an Agent in a Session of its own, use the next recipe.

## Start an agent in a new Session

1. Write the full task to a file, such as `/tmp/<task>.md`.
2. Make the Session and start the Agent in one step. Use `muxify topic add-session <dir> --topic <id> -- claude "Read /tmp/<task>.md"`, or `muxify session new <dir> -- claude "Read /tmp/<task>.md"` for a Session in no Topic. Muxify types the command into the shell of the Session's only Window. With `--worktree`, the command runs after the Worktree's postCreate. The shell stays when the Agent stops.
3. Do not follow it with `muxify window new -- <command>`. That makes a second Window beside an idle shell.

With `--name`, a second run finds the Session and does not start a second Agent.

## Follow other Agents

- `muxify agent list` prints each Agent: its Pane, kind, Status, Unread, Topic and Session. `--topic`, `--status` and `--unread` filter the list.
- `muxify agent conversation <pane>` prints the last 20 user and assistant Entries of that Agent's conversation, each with an index that does not change. Read only new Entries with `--after <index>`, the tool calls with `--tools`, or matches with `--grep <regex>`.
- With `--json`, each Entry also has `turn`, the number of user turns that began up to it. A tool call and its tool result share `call`, the vendor's call id. A tool call that starts a sub-agent has `thread`, `{id, kind, title}`: the id of the sub-agent's conversation, so `--conversation <id> --kind <kind>` can read it. `meta` is `compact_summary` or `interrupt` on a user Entry that the CLI wrote and the person did not. `call`, `thread` and `meta` are absent when they have no value.
- `muxify agent send <pane> -- <text>` types the text into that Agent and submits it, for a follow-up message. Only send to an Agent that the user or you started for this work, because the user can type in the same Pane. With `--conversation <id>`, it sends only while the Agent has that conversation. It exits with 1 and types nothing when the Agent is `blocked`, when its prompt holds a draft that the user did not send, or when Muxify cannot read the prompt (it reads Claude Code, Codex, OpenCode and Pi). Do not clear the draft: wait, or tell the user. Status 3 means that the text is in the prompt without Enter, so do not send it again.
- To wait for a helper, run `muxify agent list --json` until its Status is `done`, `blocked` or `failed`, then read its conversation.

A helper that is `blocked` waits for an answer. Tell the user which Pane needs them.
