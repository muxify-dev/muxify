# The Topic records

Every Topic record, the Bench line and the Board Sessions are rows in the state database, the
SQLite file `$XDG_STATE_HOME/muxify/muxify.db`. If `XDG_STATE_HOME` is absent,
use `~/.local/state/muxify/muxify.db`. The Mac and each Host have their own. The
database is in WAL mode; read it with the `sqlite3` command line tool:

```sh
sqlite3 ~/.local/state/muxify/muxify.db 'SELECT id, title, tags FROM topics'
```

## The tables

`topics` holds one row for each Topic, keyed by its `id`. An id must be
nonempty, not `.` or `..`, and have no `/`. Muxify lists the rows in id order by
bytes.

| Column | Type | Holds |
| --- | --- | --- |
| `id` | text | The Topic id. |
| `title` | text or NULL | The Topic's title. |
| `slug` | text or NULL | The slug of its Session names. Not unique. |
| `outcome` | text or NULL | No build writes it now. Settle once recorded a note here. It stays because the schema never drops a column. |
| `order` | real or NULL | Its position on the Board. |
| `created_at`, `settled_at` | text or NULL | ISO 8601 times. |
| `session_order` | text or NULL | `manual`, or NULL. |
| `pinned`, `unread` | integer | 1 or 0. |
| `guest` | integer | 1 or 0. No build reads or writes it now. It stays because the schema never drops a column. |
| `note` | text or NULL | The Topic Note. |
| `sessions` | JSON text | The remembered Sessions, an array. |
| `tags` | JSON text | The Tags, an array of names. |

`bench_line` holds one row, the Bench line of the Board: its `order`, in the
scale of the records' `order`. The cards that are not Pinned and have a smaller
`order` are above the line and show; the others are the Bench. The line is not a
card: it has no record and no Hint.

`board_sessions` holds one row for each Board Session: its `id`, its `order` in
the scale of the records' `order`, its Pin in `pinned`, and its Remembered Session
in `session`, JSON text in the shape of one entry of a record's `sessions`. Its
`guest` column is not read or written now, as in `topics`. See
[Board Sessions](#board-sessions).

`open_places` is the table of an older Muxify, which kept an Open Place for each
free In Play place. No build reads or writes it now, and the Board has no Open
Place. It stays because the schema never drops a table, so that an older build can
open the same file.

`sessions` and `tags` are JSON, and Muxify writes each one whole. A remembered
Session and its Windows are open JSON: Muxify keeps a key that it does not know.
In JSON, a record reads as one object with these columns as keys, as `muxify`
prints it and as the old `topics.json` held it:

```json
{
  "id": "reward-drop",
  "title": "Fix reward drop",
  "slug": "reward-drop",
  "created_at": "2026-10-06T20:00:00Z",
  "settled_at": null,
  "order": 0,
  "session_order": "manual",
  "tags": ["backend", "release"],
  "note": "Repro with seed 4411, then bisect",
  "sessions": [
    {
      "id": "78199a21-e769-41c6-97e0-70843149f16f",
      "name": "debug/reward-drop",
      "base_name": "debug",
      "directory": "/worktrees/game_server/reward-drop",
      "repository_path": "/work/game_server",
      "worktree_path": "/worktrees/game_server/reward-drop",
      "worktree_created": true,
      "base": "full-starting-commit-id",
      "branch": "reward-drop",
      "windows": [
        {
          "window_id": "@12",
          "directory": "/worktrees/game_server/reward-drop",
          "name": "investigate",
          "pane_count": 2,
          "start_command": "",
          "agent": "claude",
          "agent_conversation": "conversation-id",
          "browser_tabs": ["https://example.com/issue/123"],
          "browser_active_tab": 0,
          "browser_open": true,
          "terminal_open": false
        }
      ]
    }
  ]
}
```

Only `id` is required. A new column is always nullable or has a default, so an
older Muxify that opens a database a newer one changed keeps working.

An absent or null `title` gives an Untitled Topic. A slug such as `untitled-3`
gives the label `Untitled 3`. Without that slug, the view assigns a free number
in Topic id order. Manual display order does not change those numbers.
A non-null `settled_at` removes the Topic from the Board.

`tags` holds the Topic's Tags, without `#`, A→Z. A Tag has only lower case
letters `a` to `z`, digits and `-`, and it is not empty. Muxify reads an entry
as the user types a Tag: it makes upper case lower case and removes one `#` at
the start, so `Backend` and `#backend` are the Tag `backend`. Muxify reads an
entry that is still not a Tag as no Tag, and a `tags` value that is not an
array as no Tags. A Topic without Tags has an empty array. The Config's
`topics.tags` says which Tags exist
(see [Tags](configuration.md#tags)), so `tags` may hold a name that the Config
no longer defines, such as a Tag the user removed or renamed there. Muxify
keeps that name in the record and shows it dimmed. A Tag change can remove it,
but cannot add it again.
Edit Tags in the app and `muxify topic tag` change the field through the Topic
service. They change only the `tags` column, and only for an open Topic. A change
that adds a Tag the Config does not define fails with the kind `tag_undefined`
and writes nothing.

`note` holds the Topic Note: one line of text that tells the user what they
were doing in the Topic. A Topic without a Note has a NULL `note`. Set Topic
Note and Clear Topic Note in the app, and `muxify topic note`, change the field
through the Topic service. They change only the `note` column, and only for an
open Topic. The service removes spaces at the two ends, joins lines with one
space, and clears the Note for text with no words. Settle clears the Note, so
a Reopened Topic starts without a Note.

## The visits

`visits` holds the Last visit of each Topic, Session and Session Path, for the
ranking of Go to…, of `muxify go-to` and of `muxify session-paths`. It is not part of a Topic
record.

| Column | Type | Holds |
| --- | --- | --- |
| `environment` | text or NULL | NULL for this machine. On the Mac, the name of the Remote Environment whose App Window recorded the visit. |
| `place` | text | `topic:<id>`, `topic:-` for No Topic, `session:<name>` or `path:<real path>`. |
| `visited_at` | real | The time of the visit, in seconds since 1970. |

A write changes a row only when its time is newer, and each machine keeps its
2000 newest rows.

## Writes

The app and `muxify` both write the tables. A write is one SQLite transaction.
It inserts a new Topic's row and deletes a removed one, and for a changed Topic
it updates only the columns whose values the write changed. So a Topic edit
keeps a column that another writer changed while the edit ran, and when two
writers change the same column, the last write wins. A write that changes
nothing commits nothing. A writer waits up to 10 seconds for another
connection's transaction, then fails with the kind `store_busy`. No writer takes
a lock of its own (ADR 0080): a program that changes the records writes a
transaction that changes only its own columns.

The app polls `PRAGMA data_version` on its own connection every 0.25 seconds,
and reads the records again when another connection committed a change.

## Import from topics.json

An older Muxify kept every record in `$XDG_STATE_HOME/muxify/topics.json`, an
object with a `records` array and an `open_places` array. When Muxify opens the
database and that file is there, it moves the valid records
into the tables in one transaction, then renames the file to
`topics.json.migrated`. It never reads the file again. An entry that is not a
valid record, such as a record with a field of the wrong type or a value that
is not an object, and a second record with the id of an earlier one, stays
behind, and a problem line in the Diagnostics log names it. The CLI writes the
lines to standard error. A `topics.json` that is not an object with a `records`
array stays in place, Muxify moves nothing from it, and a problem line names
it. Unknown keys of a record are not moved: the `.migrated` file keeps them.
An older Muxify, from before this change, finds no `topics.json` and shows no
Topics until it updates.

Live membership comes only from the tmux Session option. For example:

```sh
tmux set-option -t my-session @muxify_topic reward-drop
```

Remembered Sessions have independent `id`, `name`, `base_name` and `directory` fields.
Folders do not identify Sessions: several members can use the same directory.
Muxify-created, restored and moved members carry their remembered `id` in the Session
option `@muxify_session_id`. An existing unmarked Session initially uses a key made
from the server incarnation, tmux Session ID and creation time. External renames keep
that identity and membership. The Sidebar shows the actual name, stripping only the
known Topic suffix for `#{session_base_name}`. There is no home folder or home Session.
If a kept original still uses a remembered identity, Reopen gives the recreated Session
a fresh identity; two live Sessions must never share it.

The order of `sessions` is the Topic's order of its Sessions. Without
`session_order`, Muxify lists the Sessions by their tmux creation time in the
order that the Config's `topics.session_order` names, and records them oldest
first, so Reopen creates them in their old order. `"session_order": "manual"`
means the user moved a Session: Muxify then lists the Sessions in the order of
`sessions`, matched by `id`, and puts a live Session that `sessions`
does not name at the end that `topics.session_order` gives new Sessions. Sort
Sessions by Creation removes the field. Another value counts as absent.

Muxify records the live Sessions after a 0.3 second write delay. The write is a
plain update of `sessions`: it does not check what another writer put there
since the snapshot, so the last write wins, and the next change to the Topic's
Windows writes again (ADR 0080). An unchanged snapshot writes nothing. Confirmed Muxify closures and removals observed
between complete inventories of the same running server remove the stopped Session
or Window. A confirmed last closure leaves an Empty Topic. An absent server,
failed read, initial reconnect inventory or a different server incarnation does not
prove closure: unknown disappearances preserve the last saved layout of a
Session that is not live. A live Session is different. Its saved Windows are
the Windows that tmux lists for it, because that list is complete. A Window
saved on an earlier server stays only until Reopen makes it again under a new
id, and then the new Window replaces it. Settle saves
the layout before its explicit Kill choices, so Reopen can restore it.

Remove from Topic, Remove from Topic and Kill, and a Move of a Session take
the Session out of the record's `sessions` in the same edit that changes tmux.
Removing or moving the last Window of a Session does the same, because tmux ends
the Session. A Topic whose `sessions` is then empty is Empty: going to it
offers Add a Session and creates nothing. A Topic with a saved layout but no live
members is Dormant; Reopen preserves each remembered name, allocating `+2`, `+3`, etc.
before its Topic suffix only when occupied. It never adopts an unrelated Session. When
another writer changed `sessions` while the app's write delay ran, the app drops
that pending write, so it cannot put a removed Session back. Plain Remove from
Topic keeps the Worktree for the Session that now has no Topic. Remove from
Topic and Kill removes the clean Worktree that the Topic made for the Session
when the request names it, as Forget does: Git removes it without force and
keeps its branch.

A remembered Session always stores its launch `directory`. Worktree launches also store
`repository_path`, `worktree_path` and `branch`, and `worktree_created` is true when Muxify made
the Worktree. A Worktree that the Topic made also stores `base`, the full id of
the commit that its branch started at. Muxify reads this commit before it makes
the Worktree, so a branch that moves later does not change `base`. A record from
before this field has no `base`. When Reopen makes a Worktree again because its
folder is gone, it checks out the branch if the branch still exists. If the
branch is gone too, the new branch starts at `base`, so `base` stays true. If
the repository no longer has that commit, Reopen fails and changes nothing.
Without `base`, the new branch starts at the repository's HEAD. `muxify topic diff`
shows a Worktree Session's work since `base`, and since the merge base with the
default branch when there is no `base`. Settle removes only a Worktree that the Topic made inside
`$XDG_STATE_HOME/muxify/worktrees/`. If a Worktree that Settle would remove
has modified or untracked files, an explicit cleanup request fails and changes nothing: the Topic
stays open and its Sessions stay live. Each Window stores its active Pane's `directory`
and `start_command`, its tmux `name`, its Browser Tab URLs
in `browser_tabs` and the active Tab's index in `browser_active_tab`. `browser_open` and `terminal_open` hold the
Window's Browser and Terminal toggles; Reopen shows the Browser alone when `browser_open` is true and `terminal_open` is
false. Maximize is not stored. `start_command` holds the active Pane's start arguments as serialized by tmux's
`pane_start_command` format. An empty string means the default shell. Reopen
must parse this tmux argument format before execution. It must not send the
stored string directly to a shell. If the
active Pane runs an Agent, `agent` names its kind and `agent_conversation`
holds its conversation id when available.

Each Window also stores `layout`, tmux's `#{window_layout}`, and `panes`, one
object for each Pane in tmux order. A Pane stores its tmux `index`, its
`directory`, and `active`, which is true for the Window's active Pane. An Agent
Pane stores `agent` and `agent_conversation` as the Window does. A Pane that runs
another program, not a shell, stores its full command line in `command`. Muxify
reads it with `ps` on the Environment's machine, because tmux gives only the
program's name. A zoomed Pane is not stored as zoomed.

Reopen makes each Pane again in its folder, then sets `layout`, and makes the
remembered active Pane active. It resumes each Agent Pane. It types each
`command` at the Pane's shell prompt but does not run it: the user presses ↩.
A Window without `panes`, from an older record, gets one Pane with the Window's
`directory` and Agent.
`window_id` matches a live Window to its record so that renaming or reordering
Windows retains unknown fields. It is not a target for Reopen after a restart.

Start Fresh keeps the identity, name, directory and Worktree provenance of each
remembered Session. It makes one shell Window there, with no Tabs and no Agent.
When the new Sessions are live, the record remembers them in place of the old
Windows.

## Board Sessions

A Board Session has no Topic record. It is a No Topic Session with a card on the
Board: a row of the `board_sessions` table. The live Session points at its row
with the tmux Session option `@muxify_session_id`, whose value is the row's `id`:

```sh
sqlite3 ~/.local/state/muxify/muxify.db 'SELECT id, "order", pinned, guest, session FROM board_sessions'
```

Only a No Topic Session can be a Board Session: a Session whose `@muxify_topic`
names an open Topic is not one, whatever its `@muxify_session_id`. A Board
Session is never on the Bench. With `pinned` 1, its card is Pinned, as a Pinned
Topic's is. With `pinned` 0, its card is above the Bench line, at its `order`. A
new row goes last above the line. Its `id` is
the Session's `@muxify_session_id`, or an id that tmux gives the Session when it
has none, which Muxify then writes to the option. Each read of the server writes
the live Session's Windows, Panes, Tabs and Agents to `session`, as it does for
a Topic's Remembered Sessions.

When tmux has no Session for a Board Session, as after a tmux restart, the Board
Session is Dormant: its card stays at its position above the line, dimmed. Going to it Reopens it: Muxify creates the Session again in its folder,
with its Windows, Panes, Tabs and Agents, and sets `@muxify_session_id` on it.
Start Fresh creates the Session in its folder with one shell Window, and sets
the same option, so the card also keeps its place. When the Session is live,
`session` remembers it in place of the old Windows. The row ends, and the card
leaves the Board, when the user Benches the Board Session, live or Dormant, when
Muxify kills it, when it goes into a Topic, and when it ends on the same tmux
server while Muxify watches. Each move that would send the Board Session to the
Bench ends the row too, because the Bench holds only Topics: a move of the line
that passes it, such as Raise the Bench line, does the same. A tmux restart and a Muxify launch
do not end the row. A Topic that the user makes from a Board Session takes the
row's `order`, so it takes the same position.

`muxify topic unbench --session <name>` and `muxify topic bench --session
<name>` write and end a row through the Topic service. `muxify topic reopen
--board-session <id>`, `muxify topic start-fresh --board-session <id>` and
`muxify topic bench --board-session <id>` take a Board Session by its id, also a
Dormant one, which `muxify environment show` gives on its `dormant session`
line. `muxify session move`, `muxify topic replace-from-bench` and `muxify topic
choose-unbenched` take `--board-session <id>` too. `muxify board bench-line
up|down|--after <card>` moves the Bench line, and `--after-board-session <id>`
names a Board Session for it. `muxify topic make-guest` is an alias of `topic
unbench`, and `topic fill-place` and `topic choose-in-play` are gone: their error
names the new verb. `muxify session lock`, `muxify session unlock` and the URLs
`muxify://topic/lock` and `muxify://topic/unlock` are gone.

An older Muxify kept the card of a No Topic Session in the tmux Session option
`@muxify_lock`. When Muxify reads a Session that still has the option, it makes
a Board Session above the Bench line with the option's value as its `order`, points
the Session at it, and removes the option.

An older Muxify kept such a card among the Topics while the Config did not set
`topics.in_play`. When the app starts, it writes the Board again in one order, so
each such card is above the Bench line. A Board that is already in this order does
not change.

The first time a Muxify with the Bench line opens a database that has no
`bench_line` row, it puts the line after the last card of the older sections, from
`topics.in_play` of the Config and the `guest` columns, and drops the Open Places.
No card changes its order. Every card stays on the side it was on. A second open
finds the row and does nothing.

## Forget

Forget removes the Topic's record after it kills or detaches the Topic's live Sessions.
The Topic cannot be Reopened. Forget applies to open, Dormant and Settled Topics.
Each live Session uses the same Kill or Keep with no Topic choice as Settle.
The palette presets every Session to Kill. A request that names no choice for a Session, such as a URL or the CLI without `--kill-sessions`, keeps it. Keeping restores its base name, with `+x` on collision. A Session whose base name is still its Session Path's name, with or without `+x`, takes the launch name of its folder instead, such as `app/fix-login` for a Worktree, because the bare name launches the Session Path's own folder.
Every Worktree defaults to Keep. Missing `worktree_created` is not permission to delete.
Cleanup checks all live Sessions and all Panes, not just active Panes, and never deletes branches.

Forget can remove each clean Worktree that the Topic made inside
`$XDG_STATE_HOME/muxify/worktrees/`, even if its branch is not merged.
It keeps modified or untracked files, Worktrees outside that folder, and Worktrees used by a kept Session.
The confirmation names the Worktrees that stay. Git removes the Worktree without force and keeps its branch.

`muxify topic forget --topic <id|label>` uses the default Session choices.
Add `--remove-worktrees` to remove eligible Worktrees. The URL forms are
`muxify://topic/forget?topic=<id>` and `muxify://topic/forget?pane=<pane-id>`.
Both use the Topic service. They keep Worktrees unless the request selects them.

A stale record update or remembered-Session write cannot create the removed Topic again.
Only an explicit creation with no previous record can create a Topic record.
