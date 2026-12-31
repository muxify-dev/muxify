# Extensions

An Extension is the small piece installed into a coding Agent's own hook or
plugin system that tells Muxify which Agent runs in a Pane and what it is
doing. There is one folder per Agent:

| Folder      | Agent       | Extension                                   |
| ----------- | ----------- | ------------------------------------------- |
| `claude/`   | Claude Code | `muxify-status.sh` and `muxify-approval.sh`, hook scripts |
| `codex/`    | Codex CLI   | `muxify-status.sh` and `muxify-approval.sh`, hook scripts |
| `opencode/` | OpenCode 2  | `muxify-status/`, a TUI plugin directory    |
| `pi/`       | Pi          | `muxify-status.ts`, an extension file       |

`skills/muxify/` is not an Extension. It is a skill that teaches an Agent the
`muxify` commands when `muxify browser available` exits 0: the Browser of its
Window, the Sessions of its Topic, and other Agents. `SKILL.md` stays short and
points to one file in `references/` for each task. The installer puts it in the
skills folder of Claude Code and of Codex.

## What an Extension does

Claude Code, OpenCode and Pi write these tmux pane options on the Agent's own Pane
([ADR 0004](../docs/adr/0004-agents-report-status-through-pane-options.md)):

| Option                | Values                                  |
| --------------------- | --------------------------------------- |
| `@muxify_agent`       | `claude`, `codex`, `opencode` or `pi`   |
| `@muxify_agent_conversation` | The Agent's conversation id |
| `@muxify_agent_transcript` | Claude Code only: the path of the conversation's Transcript file, from `transcript_path` in the hook payload |
| `@muxify_agent_status`| `working`, `blocked`, `done` or `failed`; unset = no Status yet |
| `@muxify_agent_launcher` | The command that started the Agent, from `MUXIFY_AGENT_LAUNCHER`; empty when the Agent ran as itself |
| `@muxify_agent_started` | Claude Code only: when the conversation started or resumed in this Pane, in seconds since 1970 |
| `@muxify_agent_event` | Claude Code only: the hook event that set the Status |
| `@muxify_agent_askers` | Claude Code only: the sub-agents that wait for a person, after the Status of the main conversation |

- The Claude Code Extension also makes the Agent's Window follow the title of the
  conversation: it sets `automatic-rename-format` on the Window, and tmux renames
  the Window when the title changes, as after `/rename`. A Window that somebody
  named keeps its name. `tmux set -wu automatic-rename` in that Window makes it
  follow the title again
  ([ADR 0146](../docs/adr/0146-a-window-follows-the-title-of-its-claude-code-conversation.md)).
- Every other write targets the Agent's own Pane: `tmux set -p -t "$TMUX_PANE" …`.
- Before it writes, an Extension compares the server pid in `$TMUX`
  (`socket,pid,session`) with `#{pid}` of the server that answers, and writes
  nothing when they differ. A new tmux server can take the socket path while
  the old server still runs the Agent. On the new server `$TMUX_PANE` can name
  another Agent's Pane, and the Chat View then shows that Agent the wrong
  conversation.
- Status reporting also names the Agent and its conversation, so an Extension
  installed during a conversation can report it.
- When the Agent exits normally, every option is unset (`set -p -u`).
- Outside tmux (`TMUX_PANE` empty) an Extension does nothing, except in a
  [background session](#background-sessions) of Claude Code. It never fails the
  Agent's hook: tmux errors are ignored.

Codex writes conversation reports instead. See [Codex](#codex).

### A wrapper: the Launcher

A wrapper that starts an Agent in its own way, such as on another account,
exports its own name before it runs the Agent, so that Reopen resumes the
conversation through the wrapper and not through the Agent itself:

```sh
export MUXIFY_AGENT_LAUNCHER=claude-personal
exec claude "$@"
```

Reopen then types `claude-personal --resume '<id>'`, so the wrapper must pass
its arguments on. Codex cannot report a Launcher: its hooks run in its daemon,
which does not have the Pane's environment.

### Any program: the Resume Command

A program that is not an Agent, or that marks its Pane as an Agent with no
conversation, can tell Reopen how to start it again. It writes both options on
its own Pane when it starts, and unsets both when it ends:

| Option                   | Value                                                   |
| ------------------------ | ------------------------------------------------------- |
| `@muxify_resume_command` | The shell line that starts it again, such as `membr default` |
| `@muxify_resume_pid`     | The pid of the program, the leader of the Pane's foreground |

Muxify keeps the command only while that pid leads the Pane, so a program that
crashed does not give its command to the next one. A hook that the program runs
can take the pid with `ps -o tpgid= -p $$`. Reopen types the command and
presses Enter.

Muxify reads these options in its once-a-second tmux poll and lists the Agent in
the sidebar's Agents section. An Agent whose Pane is back at a plain shell is
hidden, which covers options left behind by a crash. Muxify itself sets a fourth
option, `@muxify_agent_unread`, when the Agent reaches done, failed or blocked
while you aren't looking at its Window (see Unread in
[CONTEXT.md](../CONTEXT.md)); Extensions never touch it.

## Install

Choose **Muxify ▸ Install Extensions**. It runs `install.sh` from the copy of
this folder bundled inside the app, which, for every Agent whose config
directory exists under your home directory, installs the Extension (or updates
it if it is already there) and prints one line per Agent, such as
`claude: installed`, `opencode: updated` or `pi: not found` (or
`claude: failed (<reason>)`). After a `codex: installed` or `codex: updated`
line it adds reminders. When the run added or changed a Codex hook entry or a
hook script, it says to trust the hooks again through `/hooks` in Codex: Codex
does not run a new or changed hook until you trust it. Restart existing Codex
TUIs to load the conversation title setting.
Running it again changes nothing but the Extension files themselves, so it is
also how you update.

With the existing macOS command line tool installed, the same installer is
available without launching the app:

```sh
muxify extensions install
```

It resolves the command's app-bundle symlink and uses the bundled reporter
files. Run it on the Mac whose Agent configuration you want to update. Remote
installation is manual; selecting a Remote Environment never provisions it,
and the app's Install Extensions action is disabled while a remote is selected.
No Linux CLI package is provided. The existing `install.sh` and its adjacent
reporter folders can still be used directly on a remote host from a copy of
this folder. Reporters talk to tmux, not to the Muxify CLI or GUI.

For Claude Code (detected by `~/.claude`), the installer:

- copies `claude/muxify-status.sh` to `~/.claude/hooks/muxify-status.sh`
  (a copy, not a symlink);
- copies `claude/muxify-approval.sh` to `~/.claude/hooks/muxify-approval.sh`;
- adds one hook entry per event below to `~/.claude/settings.json`, each
  running `sh "$HOME/.claude/hooks/muxify-status.sh"` synchronously (so events
  stay in order) with a 5 second timeout. The `PreToolUse` entry has the
  matcher `AskUserQuestion|ExitPlanMode`;
- adds one more `PermissionRequest` entry that runs
  `sh "$HOME/.claude/hooks/muxify-approval.sh"` with the timeout from the
  `timeout=` line of that script (see [Approval hook](#approval-hook));
- copies `settings.json` to `settings.json.bak` before changing it, adds an
  entry only when that event has no hook with the identical command yet, never
  touches or reorders other entries (Raycast, herdr, lavish …) or other keys,
  and leaves both files alone when nothing is missing. A hook that already runs
  one of these commands gets the timeout of the new entry, so a changed timeout
  reaches installed copies. The same holds for Codex;
- needs `jq`; without it, it prints `claude: failed (jq not found)` and changes
  nothing;
- replaces `~/.claude/skills/muxify/` with a copy of `skills/muxify/`, and
  removes `muxify-browser/`, the old name of the skill.

For Codex, the installer uses `$CODEX_HOME` when set, else `~/.codex`:

- counts Codex as found only when that folder exists and `codex` is on
  PATH. The ChatGPT app makes `~/.codex` without the CLI, and the install
  runs the CLI, so without it Codex is `not found`, in the check too;
- requires `jq` and `python3` on PATH;
- uses Codex's config editor to put `thread-id` first in `tui.terminal_title`,
  while it preserves the other title items and unrelated settings. When the
  setting is absent, it preserves Codex's default title items. An empty list
  becomes `["thread-id"]`. A changed config gets a `config.toml.bak` backup;
- copies `codex/muxify-status.sh` and `codex/muxify-approval.sh` to the Codex
  home with the same names. An existing symlink is replaced;
- adds one hook entry per event in the [Codex](#codex) table to
  `~/.codex/hooks.json` (creating it if missing), each
  `{"hooks": [{"type": "command", "command": "sh \"$HOME/.codex/muxify-status.sh\"", "timeout": 5}]}`:
  no matcher, so it runs for every tool, and synchronous. Codex runs hook
  commands through your login shell (fish here), so the command is a plain
  line that fish, zsh and bash all read the same way;
- adds a second `PermissionRequest` entry after the status entry, which runs
  `sh "$HOME/.codex/muxify-approval.sh"` with the timeout from the `timeout=`
  line of that script (see [Codex Approvals](#codex-approvals));
- follows the same rules as for Claude Code: `hooks.json.bak` before changing
  it, an entry only when that event has no hook with the identical command yet,
  other entries and keys left alone, and nothing written when nothing is missing;
- replaces `skills/muxify/` in the Codex home with a copy of `skills/muxify/`,
  and removes `skills/muxify-browser/`.

For OpenCode 2 (detected by `~/.config/opencode`), the installer replaces
`~/.config/opencode/plugins/muxify-status/` with a copy of
`opencode/muxify-status/`. OpenCode discovers the plugin there by itself, so no
config file is edited. Restart running OpenCode TUIs to load it.

For Pi (detected by `~/.pi/agent`), the installer copies `pi/muxify-status.ts`
to `~/.pi/agent/extensions/muxify-status.ts` (creating `extensions/` if needed;
a copy, not a symlink, and a symlink already there is replaced). Pi loads every
`.ts` file in that folder by itself, so no config file is edited. Restart
running Pi sessions (or run `/reload` in them) to load it.

To try the installer without touching your real setup, point it at a scratch
home: `HOME=$(mktemp -d) sh extensions/install.sh`.

### Check

An installed Extension can differ from the bundled one. Old hook scripts, for
example, may lack the Launcher lines. `install.sh --check` is a dry run of the
installer. It writes nothing: no copy, no `.bak`, no hooks file. For each Agent
it compares, byte for byte, every file that the install would copy, and it runs
the same hook merge in memory and compares the result with `settings.json` or
`hooks.json`. The Codex title setting is not checked. The check needs `jq` only,
and `python3` when `CODEX_HOME` is set.

It prints one line per Agent:

| Line                                | Meaning                                              |
| ----------------------------------- | ---------------------------------------------------- |
| `<agent>: current`                  | Every part equals the bundled one                    |
| `<agent>: outdated (<part>, ...)`   | Each part named differs or is missing                |
| `<agent>: not installed`            | The config directory has no Muxify part at all       |
| `<agent>: not found`                | The Agent has no config directory, or no `codex` CLI |
| `<agent>: failed (<reason>)`        | The check could not read something                   |

The parts are `status hook`, `approval hook`, `settings.json entries`,
`hooks.json entries`, `muxify skill`, `plugin` and `extension`. The skill is
not an Extension, but the installer installs it, so it is a part. A part that is missing from an installed
Extension is `outdated`.

The exit status is 0 when no Agent is outdated or failed, 3 when one is
outdated and none failed, and 1 when one failed. With the command line tool
installed, `muxify extensions check` runs the bundled `install.sh --check`,
prints its lines and exits with its status.

Muxify runs the check at launch and each time the app becomes active, at most
once a minute. When an Agent is outdated or not installed, the Extensions
Button shows in the header of every App Window, left of the Update Button. A
click opens the Extensions Popover with the Agents and parts. **Install
Extensions**, or **Update Extensions** when one is outdated, runs the same
installer as **Muxify ▸ Install Extensions**, then checks again. **Not
now** hides the button until a later check gives different lines. Muxify never
opens the popover by itself.

## Claude Code

`claude/muxify-status.sh` is a POSIX `sh` script that handles every hook event.
Claude Code passes the event as JSON on stdin; the script reads
`hook_event_name` with `jq`, prints nothing and always exits 0. A payload with an
`agent_id` comes from a sub-agent, see [Sub-agents](#sub-agents).

| Hook event                                        | Status                          |
| ------------------------------------------------- | ------------------------------- |
| `SessionStart`                                    | sets the Agent and conversation id       |
| `UserPromptSubmit`, `PostToolUse`, `ElicitationResult` | working                    |
| `PermissionDenied` (auto mode denied a tool)      | working                         |
| `PermissionRequest`, `Elicitation`                | blocked                         |
| `PreToolUse` (`AskUserQuestion`, `ExitPlanMode`)  | blocked                         |
| `Stop`, `Interrupt`                               | done                            |
| `StopFailure`                                     | failed                          |
| `SessionEnd`                                      | unsets all the options               |
| anything else                                     | nothing                         |

`@muxify_agent_event` holds the event that set the Status, for the Diagnostics
log ([ADR 0081](../docs/adr/0081-diagnostics-is-off-until-the-config-turns-it-on.md)).

Known gap: Claude Code fires no hook when you deny a permission prompt and the
turn goes on, so the Status stays blocked until the next event.

### Sub-agents

An Agent is blocked also while one of its sub-agents waits for a person. The
sub-agent's `PermissionRequest` makes it blocked. The same sub-agent's
`PostToolUse`, `PermissionDenied` or `SubagentStop` gives it back the Status of
the main conversation. It stays blocked while another sub-agent waits, and while
the main conversation uses its own tools. A new prompt and the end of the turn
forget the sub-agents. `@muxify_agent_askers` keeps who waits. All other events
of a sub-agent change nothing.

### Background sessions

Claude Code runs a background session, a job, under its own daemon. The job has
no Pane, so its hook cannot write pane options. When `TMUX_PANE` is empty and
`CLAUDE_JOB_DIR` names a job, `claude/muxify-status.sh` writes a report by
atomic rename to `$HOME/.local/state/muxify/claude/<job>.json`:

| Key | Value |
| --- | --- |
| `version` | `1` |
| `job` | The job's id, the last part of `CLAUDE_JOB_DIR` |
| `conversation`, `transcript` | As the pane options above |
| `status` | The Status of the table above, or `null` before the first turn |
| `launcher` | `MUXIFY_AGENT_LAUNCHER` of the first Claude Code that started the daemon |
| `event` | The event that set the Status |
| `askers` | The sub-agents that wait for a person, when one does |

`SessionEnd` removes the report. After `/clear` the job goes on with another
conversation, so that `SessionEnd` keeps the report until the next
`SessionStart` replaces it. A `SessionStart` with the source `startup` writes
nothing: Claude Code keeps spare jobs that no one has written in.

Muxify joins the report to each Pane that shows the job. The join reads the
files of Claude Code that say which job a Pane shows
([ADR 0148](../docs/adr/0148-a-pane-takes-the-conversation-of-the-claude-code-job-that-it-shows.md)).
It does this for a Pane that runs `claude attach <job>`, which is also what
`claude --resume` of a running job becomes, and for a Pane whose conversation
the user moved to the background with `←`. tmux does not name the Window of an
attached Pane by its conversation (ADR 0146), because no hook runs in the Pane.

When Muxify cannot tell which job a Pane shows, the Chat View says
"Conversation moved. Open the terminal." It also says so when the Transcript
says that the conversation went on elsewhere after `@muxify_agent_started`.

### Approval hook

`claude/muxify-approval.sh` is a POSIX `sh` script that Claude Code runs for
`PermissionRequest` only, next to the status hook. It lets a Chat View answer
a tool permission. The script passes the payload on stdin to
`muxify agent approval --agent claude --timeout 600` and prints what that
prints: the hook's JSON decision. It prints it only when `muxify` exits 0.

When no Chat View shows the Pane, `muxify` returns at once with no decision.
The script then prints nothing and exits 0, and the terminal dialog works as
before. The same holds when `muxify` is not found or exits non-zero. The script
always exits 0 and never reads `TMUX` or `TMUX_PANE`.

The hook timeout is 600 seconds. The `timeout=600` line at the top of the script
is its one source: the installer reads it. After 600 seconds Claude Code ends
the hook, and the terminal dialog still works.

The script looks for `muxify` on `PATH`, then at `~/.local/bin/muxify`, then at
`/Applications/Muxify.app/Contents/Resources/bin/muxify`. Claude Code does not
always give hooks the PATH of your shell, so the two fixed places matter.

The hook and Muxify meet in `/tmp/muxify-<uid>/`, as tmux does in
`/tmp/tmux-<uid>/`. Muxify makes the folder with mode 0700. When another user
owns it, or it is a link or open to other users, the Chat View gets no
Approvals and the terminal keeps each one. The Mac app's Diagnostics log and
the Host Server's log say "approvals off" with the reason.
`MUXIFY_RUNTIME_DIR` names another folder, for tests.

## Codex

Codex works in its default shared-daemon mode. Its Extension records Status by
conversation ID. The Codex TUI puts that ID in its own terminal title. Muxify
joins the two during its normal poll, so a daemon's inherited `TMUX_PANE`
cannot send Status to the wrong Pane.

The installer adds `thread-id` to Codex's title settings. Muxify hides the ID
from its normal Sidebar labels. Restart existing Codex TUIs after installation
to load this setting. Run `/hooks` in Codex and trust the Muxify entries.
A project or profile that overrides `tui.terminal_title` must also include
`thread-id`.

`codex/muxify-status.sh` receives JSON on stdin. It ignores invalid conversation
IDs. It writes one small JSON report, by atomic rename,
to `$HOME/.local/state/muxify/codex/<conversation-id>.json`. This fixed location
is independent of `CODEX_HOME` and `XDG_STATE_HOME`, which can differ between
the daemon and the app. A report has these keys. All but the first three are
optional, so the version stays 1.

| Key | Value |
| --- | --- |
| `version`, `conversation`, `status` | `1`, the conversation ID and the Status |
| `transcript` | The path of the Transcript file (`transcript_path`) |
| `event`, `at` | The event that set the Status, and the time of the last event |
| `review` | `true` after a `PermissionRequest` that Codex's own reviewer answers |
| `askers`, `own` | The sub-agents that wait for a person, and the Status of the main conversation |

The Extension needs no tmux environment and writes no tmux options.

| Hook event | Status |
| --- | --- |
| `SessionStart`, `SessionEnd` | no Status |
| `UserPromptSubmit`, `PostToolUse` | working |
| `PreToolUse`, tool `request_user_input` | blocked |
| `PreToolUse`, any other tool | working |
| `PermissionRequest` | blocked, or working under Auto-review |
| `Stop`, `Interrupt` | done |

**Auto-review.** With `approvals_reviewer = "auto_review"`, Codex asks its own
reviewer, so no person must answer and the Agent is working. The payload does not
name the reviewer. The hook reads it from the last `turn_context` record of the
Transcript. With the approval policy `untrusted` Codex still asks you, so the
Agent is blocked.

**Sub-agents.** The rule is the one of [Claude Code](#sub-agents). The next
`PreToolUse` or `PostToolUse` of the sub-agent ends its wait.

**The end of a turn.** Codex runs no `Stop` hook after some turns, for example
when a command removed the conversation's folder. Muxify also reads the end of the
Transcript. A `task_complete` or `turn_aborted` record that is newer than `at`
makes a working or blocked Agent done.

Muxify detects a foreground `codex` command even before its first report.
A report supplies Status and the full conversation ID only when it matches the
Pane title without ambiguity. Codex 0.162.1 truncates the title ID, so Muxify
accepts a prefix only when it matches one report. Two Panes can show the same
conversation. A shell or another program does not become an Agent from a stale
title. Old Codex pane options do not override these reports and are ignored after
Codex exits. Other Agents continue to use their pane options.

### Codex Approvals

`codex/muxify-approval.sh` works as the [Approval hook](#approval-hook) of
Claude Code does, with `--agent codex`. Codex runs it for `PermissionRequest`
after the status hook. The hook can run in the Codex daemon, whose Pane is not
the conversation's Pane, so `muxify` finds the Pane from the conversation ID in
the payload. While the hook waits, the Codex terminal shows "Running hooks" and
no dialog: the terminal is blocked. A Terminal View of that Pane then shows
"Approval open in the Chat View · Answer here". "Answer here" makes the hook
return with no decision, and Codex shows its own dialog.

Under Auto-review the hook returns at once with no decision, so no card shows and
Codex's own reviewer decides.

The Chat View can allow or deny a command. Codex takes no changed input and no
"Always allow" from a hook. A `request_user_input` question is shown read-only,
with one option, "Answer in Terminal": no hook can answer it.

The hook timeout is 600 seconds, from the `timeout=600` line of the script.

An older `muxify` takes only `--agent claude` and refuses `codex` with exit
status 2. When the first `muxify` the script finds does that, the script tries
the next one: `~/.local/bin/muxify`, then the app's own. Any other failure gives
the Approval to the Codex terminal.

The app and CLI read reports on the Environment's machine through the selected
tmux server. Normal polls read only reports for current title prefixes. Reports
remain after `SessionEnd` with no Status, because another TUI can still show the
same conversation. The foreground command determines whether an Agent runs.

Known gaps:

- Codex has no turn-failure hook, so it cannot report failed Status.
- After approval, Status changes from blocked to working at `PostToolUse`.
- A managed `requirements.toml` can make Codex ask a person for a request also
  under Auto-review. The Agent then shows working, and the request is only in
  its terminal.
- Before a matching report arrives, the Agent has no Status or full conversation ID.
- Identity matching depends on Codex's terminal title format. This is verified
  against Codex 0.162.1. A changed format requires a matching parser update.

## OpenCode 2

`opencode/muxify-status/tui.js` is an OpenCode 2 TUI plugin (an ES module
exporting `{ id: "muxify.agent-status", setup(api) }`). Each OpenCode TUI loads
its own copy, so it reports on the Pane that TUI runs in. It listens to every
event with `api.data.listen` and writes synchronously, so the writes follow
event order.

All TUIs share one OpenCode server and see the events of every session on it,
so the plugin counts only events from the session open in its own TUI
(`api.ui.router.current()`) and that session's subagents: an event counts when
walking `parentID` up from its session reaches the same root session as the
open one. Events from other sessions, or while no session is open, write
nothing.

| Event                                                   | Status                          |
| ------------------------------------------------------- | ------------------------------- |
| plugin setup (TUI start)                                | sets the Agent and conversation id       |
| `session.execution.started` (root session)              | working                         |
| `session.execution.succeeded` (root session)            | done                            |
| `session.execution.interrupted` (root session, e.g. Esc) | done                            |
| `session.execution.failed` (root session)               | failed                          |
| `permission.asked`, `form.created` (any session in the tree) | blocked until answered     |
| `permission.replied`, `form.replied`, `form.cancelled`  | back to the last execution Status |
| cleanup (plugin unloaded) or process exit               | unsets all three options             |

While any permission or form in the tree is pending the Status is blocked;
once none is, it is the root session's last execution Status (unset if no
execution has been seen yet). Subagent sessions' own executions are ignored. A
Status is written only when it changes.

Known gap: the plugin reads which session is open only when an event arrives,
so after you switch to another session inside one TUI the Status still shows
the previous session's until the new session's next event (for example its
next execution starting). Requests that were pending in the previous session
are forgotten on the switch.

## Pi

`pi/muxify-status.ts` is a Pi extension (Pi 0.85, `@earendil-works/pi-coding-agent`):
a single TypeScript file whose default export is `function (pi)`, registering
its handlers with `pi.on`. It reports only when `ctx.mode` is `"tui"`: Pi
processes started in `json`, `print` or `rpc` mode (subagents, scripts) inherit
the Pane's `TMUX_PANE` and stay silent. It writes synchronously, so the writes
follow event order. It uses only TypeScript that Node can run by stripping
types (no enums, namespaces or parameter properties), so plain Node 24 can load
it too.

| Pi event                                   | Status                                    |
| ------------------------------------------ | ----------------------------------------- |
| `session_start`                            | sets the Agent and conversation id                 |
| `agent_start`                              | working                                   |
| `ui_prompt_start` (a dialog opens)         | blocked                                   |
| `ui_prompt_end` (the dialog closes)        | back to the run's Status (unset if no run yet) |
| `agent_end`                                | remembers the last assistant message's `stopReason` |
| `agent_settled`, when `ctx.isIdle()`       | failed if that `stopReason` is `error`, otherwise done (Esc, `aborted`, counts as done) |
| `session_shutdown` with reason `quit`      | unsets all three options                       |
| anything else                              | nothing                                   |

`agent_start` can fire more than once for one prompt (retries, compaction,
queued messages); the run ends only at `agent_settled`, which Pi fires once when
nothing more will run. A `session_shutdown` for `reload`, `new`, `resume` or
`fork` writes nothing, since Pi keeps running and the reloaded extension names
the Agent again. A Status is written only when it changes.

Blocked only appears while a dialog is open: `ui_prompt_start` and
`ui_prompt_end` (Pi ≥ 0.84.4) wrap every `select`, `confirm`, `input`, `editor`
or custom dialog that any extension opens. Pi has no permission prompts of its
own, so a run without such a dialog goes straight from working to done or
failed.

Known gap: a `/new`, `/resume` or `/fork` session keeps the previous session's
last Status until its first run starts.
