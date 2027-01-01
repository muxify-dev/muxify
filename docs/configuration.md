# Configuration

Muxify reads `~/.config/muxify/config.yaml` (or
`$XDG_CONFIG_HOME/muxify/config.yaml`). Use **Muxify → Open Config** to edit it.

## The Config of each machine

While one machine is shown, **Open Config**, in Commands and in the Muxify menu,
opens that machine's Config. While more than one is shown, it opens the Config of
this Mac, also while the App Window is on a Host.

The Command **Open Config on…** shows only while more than one machine is shown.
It asks for the machine. A Host's Config opens in that Host's `$VISUAL` or
`$EDITOR`, in a new tmux Window, and the App Window goes there. Muxify says why
when it cannot open it: the Host is not connected, has no Config of its own, or
has no tmux Session for the Window.

## Choose the Config for one launch

Set `MUXIFY_CONFIG` to the path of a Config file to use it in place of the XDG
path. A path that starts with `~/` starts in the home directory. An empty value
is the same as no value. Open Config, the Config problems banner and the reload
on change all use this file. For example, keep one Config with every feature on
for testing, and a personal Config with `sidebar: {sessions: false}`.

The app reads the variable when it starts, so start a new copy of the app with
it:

```sh
open -n --env MUXIFY_CONFIG="$HOME/.config/muxify/personal.yaml" /Applications/Muxify.app
```

To build and start the Debug app with a Config, use `make run`:

```sh
make run CONFIG=path/to/config.yaml
```

## Config Overrides

Keep one Config in git and use it on several machines, with the settings of
one machine in a local file that only that machine has. The Config names that
file under `override`:

```yaml
# ~/.config/muxify/config.yaml, in your dotfiles repository
override: ~/.config/muxify/config.override.yaml
sessions:
  paths:
    - path: ~/Dev/*
ui:
  font_size: 13
```

```yaml
# ~/.config/muxify/config.override.yaml, on this machine only
sessions:
  paths:
    - path: ~/Work/*
ui:
  header_height: 34
```

On this machine Muxify reads `ui` as `font_size: 13` and `header_height: 34`,
and its only Session Path is `~/Work/*`. A machine without the file uses the
Config as it is.

`override` takes one path or a list of paths. A path that starts with `~/`
starts in the home directory, and a relative path starts at the Config's
directory. Muxify merges the files as if one Config had been written:

- A mapping merges key by key.
- A list or a single value in a Config Override replaces the Config's whole.
  `sessions.paths` in an Override replaces the shared list, and
  `keybindings.toggle_sidebar: []` clears that action.
- Config Overrides apply in list order, and a later one wins.
- A Config Override that does not exist is skipped with no problem.
- Only the Config can name Config Overrides. An `override` key inside a Config
  Override is a problem and is ignored.
- A key that only a Config Override adds comes after the Config's keys, so for
  a trigger that two actions list, the Config's action keeps it.
- An Override can't remove a key to bring back Muxify's default. Write the
  default value instead.

A relative path inside a Config Override, such as `ghostty.config_file`, an
`identity_file` or a `sessions.paths` path, starts at that Override's
directory. A problem in a Config Override shows the Override's path and line.
The banner lists problems by file, the Config first and then each Override in
list order, and then by line. A syntax error in a Config Override keeps the last
good Config, like one in the Config.

## Terminal theme

The Terminal follows the App Window's appearance: Ghostty's
`iTerm2 Solarized Light` theme in light appearance and `Dracula` in dark. This
default applies only when no Ghostty config file sets `theme`, so the theme of
your own Ghostty config wins over it.

To choose the theme in the Config, set `ghostty.theme`. It wins over any theme
a Ghostty config file sets. Write one theme name, or a mapping with a theme
name for `light` and one for `dark`:

```yaml
ghostty:
  theme:
    light: Nord Light
    dark: Nord
```

A name is one of Ghostty's themes (`ghostty +list-themes`), a theme file in
`~/.config/ghostty/themes`, or an absolute path, as for Ghostty's own `theme`.
Muxify's own colours, such as the Command Palette's, follow the theme. A
mapping that leaves out `light` or `dark` keeps that side's default. A mapping
with another key, or an empty name, is a Config problem, and the theme stays as
if `ghostty.theme` were left out. A theme name
that Ghostty cannot find leaves Ghostty's built-in colours, and Muxify writes
Ghostty's message to Diagnostics. Changes apply live.

## Terminal environment

Muxify sets `MUXIFY_TERMINAL=1` for its terminal processes, locally and on the
remote host over SSH. It leaves Ghostty's `TERM` and `TERM_PROGRAM` unchanged.

tmux Panes are separate processes: attaching Muxify does not change the
environment of an existing shell. To copy the variable into a Session's
environment on attach (for new Panes), add this to your tmux config:

```tmux
set -ga update-environment ' MUXIFY_TERMINAL'
```

This records the attaching terminal, not which terminal is currently showing a
Pane. tmux's `status` option belongs to the Session; Muxify hides it itself
while the header shows the Session (see [Header](#header)), so a tmux config
needs no hook for that.

## Remote Environments

Manage tmux on Linux or macOS over SSH. The remote needs **tmux 3.2+**, not
Muxify. Add destinations to the Config:

```yaml
remote_environments:
  - name: Macbook Home
    host: macbook-home.example.ts.net
    username: your-user
    # port: 22
    # identity_file: ~/.ssh/id_ed25519
    # forward_agent: false
```

Names must be unique; `Local` is reserved. SSH reads `~/.ssh/config`, including
1Password's `IdentityAgent`. YAML `port` overrides SSH config; `identity_file`
names a local key. Password authentication is disabled.
Agent forwarding (`-A`) is on by default; set `forward_agent: false` for hosts
you don't trust with access to your agent.

Choose an Environment in the header to open its App Window, or focus it if
already open. ⌘N opens another Local App Window. Closing a window leaves tmux
running; dropped connections reconnect automatically. Muxify remembers the last
focused Environment. It starts no Session on the remote machine by itself: see
[Start a Session](#start-a-session).

The Browser stays local: use reachable URLs, such as Tailscale URLs. A Tab with
the Host's `localhost` or a file on it shows "localhost:5173 is on Home" in place
of the page. To give the Tab another address, type it in the address field or run
`muxify browser open --tab <id> <url>` on the Host. There is
no port forwarding or remote dev-server discovery; Reveal in Finder is disabled.
Install [Agent Extensions](../extensions/README.md#install) manually on the remote.

### Paste screenshots and files

Take a screenshot to the Mac's clipboard (for example, ⌃⇧⌘4), then press ⌘V
in the Terminal. Muxify saves the image as a PNG, uploads it over the Environment's
existing SSH connection, and pastes its remote path. You can also drag screenshot
thumbnails or files into the Terminal. Tools such as Claude Code can read the
uploaded image from that path; other tools must support image/file paths as input.

An upload status appears at the bottom of the App Window. The path is pasted
only after the upload succeeds, into the Pane where you started, even if you
switch Windows or Panes while it uploads. Reconnecting cancels pending uploads.
Files remain in private `muxify-paste.*` directories under the remote machine's
temporary directory, subject to that machine's temporary-file cleanup policy.
No remote clipboard helper is needed. Plain text pastes work as usual.

In Local, clipboard images are saved in the Mac's temporary directory and their
paths are pasted directly.

## Session Paths

Session Paths are the folders where you open Sessions. The New Topic and Add Session Path
lists and the Command Palette offer them:

```yaml
sessions:
  paths:
    - path: ~/Dev/*/*
      display_depth: 2
    - path: ~/projects
      depth: 1
    - path: ~/.dotfiles
  aliases:
    - ~/Dev/mixed/obsidian_vaults/glebglazov: My Obsidian
```

`path` is absolute, starts with `~/`, or starts at the directory of the Config.
It may be a glob, and each folder it matches is a root. `depth` defaults to 0,
the root itself; 1 lists its subfolders, and 2 also their subfolders. Hidden
folders are skipped, and so are folders this machine doesn't have, so one
Config can serve several Macs. When two entries find the same folder, the first
names it. Muxify looks for the folders each time a list or palette opens, so a
new folder joins without a Config edit. While it looks, the list shows the
folders it found last, also after Muxify starts again.

A repository is one Session Path, plain or bare. Its Worktrees are rows of it, found
with `git worktree list`, wherever they are. Muxify does not look for Session Paths
inside a repository. In a list, a checkout inside the folder of a bare repository,
such as `game/main`, is a Session Path row. A Worktree outside that folder is a
Worktree row.

A Session Path's name is its last `display_depth` folder names (1 by default), so
`~/Dev/tripledot/game` with `display_depth: 2` is `tripledot/game`. Topic
records and Session names use it, so it does not change when other folders come
and go. In a Session name, `.` and `:` become `_` and spaces go. A Session in a
Worktree is named `<repo>/<folder>`. Launch matching uses the exact Session name,
never its directory: that name elsewhere is reused; another name in the same
folder does not suppress a launch. Duplicate launch names use the first configured
entry and show a warning; increase `display_depth` to distinguish them.

An alias shows in place of a launch row's name, not a running Session's real name.
A Worktree launch row shows `<alias>/<folder>`. The key is the path of a
Session Path, written as in `paths`. An alias can have spaces. It changes only what
Muxify shows: tmux Sessions and Topic records keep the name, so adding or
changing an alias does not rename a Session. Typing the alias or the name finds
the Session Path. An alias for a path that is not a Session Path does nothing.

An entry that cannot apply appears in the Config problems banner. So does the
removed sections. Muxify reports unknown keys and does not read legacy settings.

### Start a Session

Muxify starts no Session by itself. When the local tmux server has no Session
of yours, or no server runs, Muxify opens the palette on **Start a Session**
when it starts: the home folder first, then each Session Path and Worktree. ↩
starts a No Topic Session in the chosen folder, named after it, as Open as
Session does. Escape closes the palette and leaves the "No tmux Sessions" page,
whose **Start a Session…** button opens it again. The `start_session` entry of
[`pick_lists`](#pick-lists) sets which rows it lists; the home folder row always
shows.

A Remote Environment's App Window does the same when the remote server has no
Session of yours: the palette lists the remote home folder and the remote
machine's Session Paths and Worktrees, as Muxify last found them there while
connected, and ↩ connects again and starts the Session on that machine.

### New Folder

Add a Session and Start a Session… end in a **＋ New Folder “name”** row once
you type a name. ↩ on it opens a **Where?** step that lists the folders where a
new folder becomes a Session Path by your `sessions.paths` roots: the parents of
a `dev/*/*` root, the levels above a `depth`, and so on. The parent with the
newest visit inside it comes first, then `sessions.paths` order. ↩ on a parent
makes the folder there and adds its Session to the Topic, or starts a No Topic
Session. A name that a root does not accept, such as one that does not match
`proj-*`, or a Session name that another folder has, blocks the row and says
why. No `git init` runs. The `new_folder` entry of [`pick_lists`](#pick-lists)
sets which rows the step lists.

The same works in a terminal: `muxify session-paths parents` lists the parents
and `muxify session-paths new <dir>` makes the folder. A Host makes the folder
on its own disk.

## Reopen Dormant Topics at launch

```yaml
topics:
  reopen_at_launch: true
```

After a computer restart, tmux comes back with none of your Sessions, so every
open Topic and every Board Session is Dormant until you go to it. With `true`,
Muxify Reopens every Dormant Topic by itself when it launches: Pinned, above
the Bench line and the Bench, and then every Dormant Board Session. It is the same
Reopen as going to the card, so the remembered Sessions, Windows, Panes, Tabs
and Agents are created again, one card after another.
Settled Topics stay Settled, Empty Topics create nothing, and a Topic that
already has a live Session is left as it is. A Topic whose Reopen fails stays
Dormant, shows the failure as a Reopen does, and the others still Reopen.

It happens once per launch: a tmux restart while Muxify runs leaves the Topics
Dormant. The App Window does not go to each Topic in turn; it shows what it
would have shown, and the [Start a Session](#start-a-session) palette does not
open by itself once a Topic is Reopened. A Remote Environment has no Topics
(they stay on this Mac), so the key Reopens nothing there.

`false` (the default) keeps the Topics Dormant until you go to them. A value
that is not a boolean counts as `false` and appears in the Config problems
banner.

## The Bench line

The Board has one movable line, the Bench line. The Pinned cards always show.
Under them is one list of the other open Topics and Board Sessions, with the
Bench line in it. The cards above the line show. The cards below it are the
Bench: they keep their place on the Board, their Sessions and their Agents, but
they hide behind the line until you show them. No number sets the line. It
stays between the same two cards until you move it.

`topics.in_play` is gone. A Config that sets it shows a Config problem, and you
can remove the line. So is `topics.insert_position`. The first time this Muxify
opens its state database, it puts the line where the older sections ended, after
the last Guest of the older Muxify, so every card stays on the side it was on.

- Pinned cards, Topics and Board Sessions, always show. The line never goes
  above them.
- The line reads "Bench" while the Bench is hidden and "Hide Bench" while it
  shows. A click on it, `toggle_bench` (⇧⌘S), View > Show Bench and the Show
  Bench and Hide Bench Commands show or hide the Bench. It shows only while a card is below it, so
  with every card above the line only the Raise and Lower Commands and keys reach
  it. It has no count and no Agent marks.
- Move the line in one of three ways. Drag it and let go between two cards. Raise
  the Bench line (`raise_bench_line`, or the Command "Raise the Bench line", or
  the line's menu) moves it up past one card, so one card fewer shows. Lower the
  Bench line (`lower_bench_line`) moves it down past one card, so one more card
  shows. Neither action has a default key; bind them in `keybindings`. A card that
  is not Pinned has two more moves, Move Bench Line Above and Below
  (`move_bench_line_above`, `move_bench_line_below`, the card's menu and its
  Command Palette actions), which put the line directly above or below that card.
  `muxify board bench-line up`, `down` and `--after <id|label>` make the same
  moves. No card changes its order when the line moves. A drag cannot put the line
  above the first card; Raise does that.
- A card that joins or leaves above the line changes the number of cards that
  show by one, and no card crosses the line by itself. When you Settle, Forget
  or Pin a card above the line, the list above it is one card shorter and no
  Benched card comes up.
- A new Topic goes directly above the line: New Topic, `muxify topic new` and
  Move to a new Topic. One Raise hides it again. A Topic made from a Board
  Session, or from its last Window or Pane, takes the Board Session's position. A
  Settled Topic that Reopen or Start Fresh brings back goes first below the line,
  so it is on the Bench. A Pinned Topic that returns goes last among the Pinned
  cards. A Dormant Topic keeps its position.
- Unbench (Sidebar menu, Command Palette, `muxify topic unbench`) puts a Benched
  Topic or a No Topic Session last above the line, and no other card goes
  below it. A No Topic Session that you unbench becomes a Board Session.
  `muxify topic unbench --session <name>` unbenches one too.
  `muxify topic make-guest` is an older name of `topic unbench`.
- A Board Session is a No Topic Session that has a card on the Board, live or
  Dormant. Its card is Pinned or above the line. Move Topic Up and Move Topic
  Down, a drag and Choose Unbenched work on it as on a Topic. `muxify session
  move up` and `down` move its card, and `--board-session <id>` names it, also a
  Dormant one. Pin and Unpin work on it as on a Topic, and a Pinned one stays
  among the Pinned cards, also Dormant. It is never on the Bench. Settle, Forget,
  the Topic Note is for Topics only. On the Board, its card shows a
  small terminal glyph before its title. A Topic's card has none, and Sessions
  mode does not show the glyph. A Dormant Board Session keeps its position above
  the line, and Reopen and Start Fresh bring it back there.
- Bench (Sidebar menu, Command Palette) takes a card from above the line to the
  Bench. A Topic goes first below the line, as `muxify topic bench` does, and
  keeps its Sessions and Agents. The Bench holds only Topics, so Bench takes the
  card of a Board Session, live or Dormant, off the Board, as `muxify topic bench
  --session <name>` and `--board-session <id>` do. A live Session stays as a No
  Topic Session, and a Dormant one is gone. Each move that sends a Board Session
  below the line does the same: Move Topic Down from the last card above the
  line, Raise the Bench line past it, a drag next to a Benched Topic, Replace from
  Bench on it, and Choose Unbenched when it gets no position above the line.
  Raise can end a Dormant Board Session without an Action on that card.
- Move Topic Up and Move Topic Down have one rule: a card steps past its
  neighbour, and the Bench line counts as a neighbour. Down on the last card above
  the line puts it first below the line, and Up on the first card below the line
  puts it last above. A Pinned card moves only among the Pinned cards. You stay on
  the card. Up on the opened No Topic Session unbenches it, and it has no Down.
- When you Settle, Forget or Bench the card that you are on, Muxify opens the
  next card that shows. After the last card that shows, it opens the first card
  above the line. It never opens a Pinned Topic this way. After Bench, when no
  other card is above the line, you stay on the Benched card.
- A drag puts the card before or after the card that the pointer passed, on
  either side of the line, by one rule. The place where the card will land shows
  as an outlined slot. When the pointer is past the middle of the line, and the
  card passed no card on the other side, the card lands next to the line there:
  a card from below goes last above the line, and a card from above goes first
  on the Bench. The line stays where it is
  among the other cards, so a card that crosses it changes the number of cards
  that show: a card above the line goes to the Bench and one card fewer shows,
  and a card from the Bench goes above the line and one card more shows. A Pinned card
  moves only among the Pinned cards. A Board Session that goes below the line
  leaves the Board.
- A card above the line dragged down past the hidden line shows the Bench until you
  let go. Then the Bench hides again, and the card that went to the Bench goes in
  under the line. The card that you are on, shown alone under the hidden line, goes
  above any card above the line the same way. The line lifted over a
  hidden Bench shows it the same way, so you can drop the line between its cards.
- `muxify topic move --before|--after <id|label>` and `--before-session|--after-session
  <name|id>` make the same move. They do not change the Location.
- Pin puts a Topic or a Board Session last among the Pinned cards. Unpin puts the
  card last above the line.
- Choose Unbenched… (`choose_unbenched`, ⇧⌥⌘S) sets which cards are above the
  line, and in what order. It opens in the palette with a box on each open Topic
  that is not Pinned and on each Board Session, in the order of the Board. The
  cards above the line start checked.
  Space in an empty field, ⇥ or a click checks or unchecks a row, and ⌘A checks
  every row that shows. ↩ goes on with the checked cards, or with the highlighted
  card when none is checked. Then you give each checked card a position: the steps
  are "Position 1", "Position 2" and so on, and each lists the checked cards that
  have none yet, in the order of the Board, so ↩ on each step keeps that order. ⌫
  in the empty field goes back one position, and from Position 1 to the checks.
  ⌘↩ gives the other cards their list order and ends. The last card needs no
  choice. The checked cards are then the cards above the line. The unchecked cards
  that were above it go first below it, in their order, and a Board Session among
  them leaves the Board, because the Bench holds only Topics. The cards that were
  already below the line keep their order. `muxify topic choose-unbenched
  <card>…` does the same, and takes the cards in order. `muxify topic
  choose-in-play` and `topic fill-place` are gone, and their error names the new
  verb.
- Replace from Bench… (`replace_from_bench`, ⌥⌘S) works on the card that you
  are on while it is above the line, a Topic or a Board Session. Choose a Benched
  Topic in the palette. The Topic that
  you choose takes the position, your card goes to the end of the list, and you go
  to the Topic that you chose. A Board Session leaves the Board instead, because
  the Bench holds only Topics. Both Actions show in the Board view and in Sessions
  mode. `muxify topic replace-from-bench` makes the same change, but it does not
  change the Location, as `muxify topic move` does not. Its `--session` and
  `--board-session` options name a Board Session to replace.
- In the full Sidebar the Bench stays as you leave it. Going to a card, by a click, a Hint, a
  Topic step or a Command Palette, does not show or hide it.
- The card that you are on always shows. When it is on the Bench, after a
  Command Palette jump for example, it shows directly under the line: alone
  while the Bench is hidden, and above the other Benched cards while it shows.
  So it does not move when the Bench shows or hides, and its position on the Board
  does not change. The Bench does not show for a jump.
- The No Topic Session that you are on shows directly under the line, above the
  first Benched card.
- Hints and ⌃1 … ⌃9 number only the cards that show, and never the line. To reach a
  hidden Benched card, show the Bench or use a Command Palette. Show Next Topic
  and Show Previous Topic cycle only through Pinned cards and the other cards
  above the Bench line. Move Topic Up and Move Topic Down can cross the line.
- The "N more below" pill counts only the cards that show.

Each App Window shows or hides its own Bench, and a restart hides it. The Bench
line is kept by the machine that has the Topics, so the Mac, a Remote App Window
and the phone show the same split. The Sessions mode and the Settled group have
no Bench.

## New Topic

New Topic needs a title, as `muxify topic new` does. ↩ does nothing while the title has only
spaces, and the note under the field says "Give the Topic a title." Rename Topic
still takes a blank title, which makes an Untitled Topic.

While more than one Environment is shown, New Topic and New Worktree have a button
for each machine. The new thing goes to the selected one, which is Local when the
palette opens. ⌥1–⌥9 select a machine, and the App Window goes to it after ↩. New
Worktree lists the repositories of that machine's `sessions.paths`.

An older Config can still have `topics.tags`. Tags are gone (ADR 0132), so that key is
an unknown key: a Config problem with its line number. The rest of the Config loads.

## Order of a Topic's Sessions

```yaml
topics:
  session_order: oldest_first
```

A Topic card, the Command Palette and the Topic record list a Topic's Sessions by when
tmux created them: `oldest_first`, the default, or `newest_first`. Sessions
created in the same second follow their tmux Session ID.

Move a Session with a drag on its line in an open Topic card: the Session
lifts with its Windows, the other Sessions slide aside, and an outlined
placeholder shows where it lands. Move Up and Move Down in the line's context
menu move it too. The Topic then keeps your
order, in its record, and a new Session goes to the end that `session_order`
gives new Sessions: the bottom for `oldest_first`, the top for `newest_first`.
A change of `session_order` does not change an order you gave. Sort Sessions by
Creation in the context menu goes back to the creation order. No Topic and the
Sessions mode keep the tmux order. Any other value uses the default and appears
in the Config problems banner.

A drag on a Window row moves the Window, with its Pane rows, within its
Session, in any card. The Session keeps its current Window, and tmux keeps the
new order. Topic cards and Board Session cards move the same way among the
cards with their pin.

## Header

```yaml
ui:
  header_height: 30
  status_line:
    enabled: true
    session:
      wrap: true
```

The height is in macOS points at the Interface font size 12, defaults to 30,
and must be a finite number of at least 24 so the buttons fit. It grows with
`ui.font_size`, as the header's text and buttons do: the header is
`header_height` times `font_size / 12`, so the default is 45 points at 18 (see
[Interface font size](#interface-font-size)). Changes apply live. Removing the
setting restores the default; invalid values use the default and appear in the
Config problems banner. A YAML syntax error keeps the last good Config.

`status_line.enabled` replaces tmux's status-line navigation with the current
Session name and its Window selector, inline
when the Window list fits and as a dropdown otherwise. The Window list starts
at the Terminal's left edge with the full Sidebar. On the Board with the
[Sidebar rail](#use-the-sidebar-rail), the header shows the Active Topic
and its Windows across Sessions. The setting defaults to `true`.
Set it to `false` to hide only those two controls; the Git/branch button,
Environment selector and panel controls stay visible. Changes apply live.
Removing the setting restores the default. Invalid values use the default and
appear in the Config problems banner.

While `status_line.enabled` is on, tmux shows no status line of its own in the
Session that the Terminal shows, on this Mac and on a Remote Environment's host,
so the Session and its Windows do not show twice. You need no tmux config for
it. tmux's `status` belongs to a Session, not to a terminal, so the last
terminal to arrive in a Session wins: when another terminal, such as iTerm or
Ghostty.app, attaches to or switches into a Session that Muxify hid the status
line in, that Session gets it back, also after Muxify quits. Muxify only ever
undoes its own change, never a `status` that your tmux config sets. Turning
`status_line.enabled` off gives every such Session its status line back. On tmux
before 3.8, tmux cannot tell a Muxify Terminal from another terminal, so the
status line can flash for a moment when the Terminal moves. A Remote Environment
in Sessions-only mode keeps tmux's status line. See
[ADR 0099](adr/0099-the-header-hides-tmuxs-status-line-where-the-terminal-is.md).

`status_line.session.wrap` keeps the Session name over the sidebar: a name
wider than that room is cut with "…" in the middle, as the branch is, and its
hover label shows the whole name. A wider sidebar shows more of it. It defaults
to `true`. Set it to `false` to show the whole name and let it push the Window
list right; the remaining header width still cuts it in the middle. While the
sidebar is hidden, the name is not cut to fit it, and the Window list follows
it either way. Changes apply live. Invalid values use the default and appear in
the Config problems banner.

## Agent marks

An Agent mark is a Working mark or a Notification. Each kind has one meaning
and one color on every Sidebar card, Pane row, Agents row and Command Palette
result:

| Agent | Mark | Default color |
| --- | --- | --- |
| Working | Working mark: pixels that step around a square on a row, a fading bar on a card | gray |
| Done and Unread | Notification | blue |
| Failed and Unread | Notification | red |
| Blocked, read or Unread | Notification | orange |
| Done or failed and read, or no Status yet | none | — |

A card shows the strongest mark of its Agents: blocked, then failed, then
done, then working.

A terminal bell is not an Agent mark. It shows as a gray bell symbol, and no
Config changes its color.

### Notifications

```yaml
notifications:
  manual_read: false
  done_enabled: true
  failed_enabled: true
  blocked_enabled: true
```

By default, a new visit reads the Panes shown in the Terminal. A normal Window
includes all its Panes. A Zoomed Window includes only its Zoomed Pane. Ending Zoom
reads newly shown Panes. Sidebar expansion and scrolling do not read anything.
Mark Unread stays set during continued viewing. Updates in shown Panes do not
become Unread. Hidden Panes can become Unread. Automatic reading pauses when the
Terminal is hidden or the Git View is open.

Set `manual_read: true` to turn on Manual Read. Visits and Zoom changes then
preserve Unread. A done, failed or blocked update becomes Unread even in a shown Pane.
A visit from Muxify Mobile follows the Config of the machine it visits.

**Mark Read** clears Unread in the current Window, or only its Zoomed Pane when
Zoom is on. Its default shortcut is ⌘⇧R. **Mark Unread**, on ⌘⇧U, uses the same
target. The Command Summary names that target, including when the Terminal is hidden.
Mark Unread applies to done, failed or blocked Agents. Neither Action changes
Status, so a blocked Agent keeps its blocked mark.

When the Mark Read Command or shortcut changes nothing, an Explanation Pill at
the bottom of the App Window tells why. Mark Read on a Zoomed Pane also shows one
when other Panes of the Window stay Unread, because Zoom hides them.

A palette row Action uses the named Topic, Session, Window or Agent. An explicit
Window Action includes all its Panes, even during Zoom. Topic and Session Actions
include their hidden Windows. Working Agents cannot become Unread.

A Topic's Mark Unread Action also saves a separate Topic mark, with or without
Agents. Window visits and Window or Pane Actions preserve this mark. Use the
Topic's Mark Read Action to clear it. On an Empty Topic page, the Commands act
on the Topic mark. A new visit to that page also clears it when Manual Read is off.

The expanded Active Topic shows Agent lines beside Window rows, or beside Pane
rows when they replace a Window. Working has a moving line. A title line shows
explicit Topic Unread separately. The more row shows the strongest hidden Agent
mark. Other cards keep their aggregate line.

**Mark All as Read** clears Unread in the Active Environment, including all Topic marks and Unread
working Agents. This includes hidden, Benched and Settled Topics. It has no default shortcut. Set `keybindings.mark_all_read` to
assign one. Use `keybindings.mark_unread` to change the Mark Unread shortcut.
The palette row Action has no default shortcut. Set
`keybindings.command_palette.mark_unread` to assign one.

Set a `*_enabled` key to `false` to turn off that type of Notification on every surface:
cards, Pane rows, the Agents section, and the Command Palette's marks and
status text.
Each key is `true` by default. A value that is not a boolean, or an unknown
key, appears in the Config problems banner.

### Agent colors

```yaml
ui:
  agent_colors:
    working: gray
    done: blue
    blocked: orange
    failed: red
```

These are the defaults. A value is a macOS system color name (`blue`,
`orange`, `red`, `green`, `yellow`, `purple`, `pink`, `teal` or `gray`), which
adapts to light and dark appearance, or a `#RRGGBB` value, which is the same in
both. Put quotes around a `#RRGGBB` value, because YAML reads an unquoted `#`
as the start of a comment:

```yaml
ui:
  agent_colors:
    done: '#3366ff'
```

To set one color for light appearance and one for dark, write a mapping with
the keys `light` and `dark`. Each one is a system color name or a `#RRGGBB`
value. The color changes when the appearance of the App Window changes:

```yaml
ui:
  agent_colors:
    done: {light: '#3366ff', dark: '#88aaff'}
```

A mapping without `light` or `dark`, with another key, or with an invalid value
in it is a Config problem.

A color applies to the Sidebar and the Command Palette at once. The Command
Palette's terminal theme does not change Agent marks. Leave out a key to keep
its default. An invalid value keeps the default, and it and an unknown key
appear in the Config problems banner. Changes apply live.

### Find colors

```yaml
ui:
  find_colors:
    match: '#FFD54F'
    current: '#FF9600'
```

These are the defaults. `match` is the highlight of every match of
[Find in Pane](keybindings.md#find-in-pane), and `current` is the highlight of
the current match. A value is one color: a color name as in
[Agent colors](#agent-colors), or a quoted `'#RRGGBB'`. It is the same in every
theme, so a mapping with `light` and `dark` is a Config problem. The text on a
highlight is black or white, whichever is easier to read on it.

Muxify gives the searched Pane these colors as its tmux `copy-mode-match-style`
and `copy-mode-current-match-style` while Find in Pane is open, and removes
them when it closes. tmux's own copy mode search keeps your tmux styles. With
[native Panes](#native-panes) they also replace Ghostty's `search-background`,
`search-selected-background` and their `foreground` settings. Leave
out a key to keep its default. An invalid value keeps the default, and it and
an unknown key appear in the Config problems banner. A change applies at the
next step of the search.

### Pulse

```yaml
ui:
  pulse: false
```

Every Working mark moves: on a row its pixels step around a square, and on a
card its bar fades in and out. `pulse: false` keeps every Working mark still,
in the Sidebar and in the Command Palette. The default is `true`. Reduce Motion
in the macOS accessibility settings also keeps them still. A value that is not
a boolean uses the default and appears in the Config problems banner.

### Focus marker

```yaml
ui:
  focus_marker: true
```

A short line in the middle of the top edge of the Terminal or the Browser
shows which of them has Focus. It shows only while both show, and not while a
Command Palette or the Git View has Focus. The default is `false`. Changes
apply live. A value that is not a boolean uses the default and appears in the
Config problems banner.

```yaml
ui:
  focus_marker_color: {light: '#3366ff', dark: '#88aaff'}
  focus_marker_opacity: {light: 0.9, dark: 0.7}
```

`focus_marker_color` is `accent`, the macOS accent color, or a color as in
[Agent colors](#agent-colors): one color, or a mapping with `light` and
`dark`. The default is `accent`. `focus_marker_opacity` is a number above 0
and at most 1, or a mapping with `light` and `dark`. The default is `0.45`.
The Terminal and the Browser each pick the value for their own appearance.
Changes apply live. An invalid value uses the default and appears in the Config
problems banner.

### Pane Controls

```yaml
ui:
  pane_controls: false
```

The Pane under the pointer shows buttons at its top right: Chat View, Zoom,
split right, split down and Close. `pane_controls: false` hides them on every
Pane, for when you use the keys. The same Actions stay in the Commands palette
and on their keybindings. The default is `true`. Changes apply live. A value
that is not a boolean uses the default and appears in the Config problems
banner.

### Native Panes

```yaml
ui:
  native_panes: true
```

By default, the Terminal draws each tmux Pane in its own terminal at the
position that tmux gives it. Set `native_panes: false` to let tmux draw one
screen for the whole Window. A change applies the next time a Terminal
attaches, such as in a new App Window or after you quit Muxify.

With it on:

- When you pick a Window, the Sidebar selects it at once. The previous
  Panes dim. The new Panes, Browser and Header appear together when the
  visible Panes have drawn, or after 250 ms. A Pane still waiting for its
  screen shows the Muxify M in terminal characters. All Panes in a switch
  use the same animation. Once the M appears, it stays for at least 400 ms
  to finish its first pass. A faster switch skips it. Reduce Motion keeps
  the M still and blinks the cursor. A small Pane uses one line. A Terminal
  kept for another Environment can appear at once.
- Keys and paste wait for the new active Pane. A click on the previous
  Panes does nothing. If you pick another Window, the switch fails or
  2 seconds pass, Muxify discards the waiting input and shows only a count.
- tmux owns the layout. A drag of a divider resizes the Pane in tmux.
- The wheel scrolls the lines of the Pane under the pointer, and a drag selects
  in that Pane only. A Pane starts with the last 2,000 lines that tmux keeps.
  Copy mode has the older ones.
- After a Pane changes its size, as when the one beside it closes, Muxify reads
  the Pane from tmux again before it shows more output. The last picture
  stays at its original size at the top left for up to 250 ms. Then the
  loading view replaces it if the new picture is late. The Pane then has the
  last 2,000 lines again and shows the newest ones, and a selection is gone.
- A Pane that waits for its screen for over a second says "Reading the Pane…".
  When tmux could not give the screen, the notice has the reason, and Muxify
  reads again after 1, 2, 4, 8 and 16 seconds, and then every 30. A failed
  layout read on a live link follows the same schedule unless tmux says
  the Window is gone.
- When Muxify waits for an answer and the Client sends nothing for 8 seconds,
  Muxify asks tmux again. After 16 seconds the Terminal says "tmux does not
  answer". After 60 seconds Muxify replaces the Client and checks the input
  queue as it does after a lost link. A new Client that stays silent too gets 2
  minutes, and each one after it 4. A visit to an Environment that you
  saw before asks tmux too. Anything that the Client sends, also the
  output of a Pane, starts the time again. A tmux binding that runs a slow
  script with `run-shell` holds back the answers of its Client: use
  `run-shell -b` for a script that needs longer than a few seconds.
- When the Mac wakes, Muxify asks tmux at once. If the Client sends nothing
  for 8 seconds, Muxify replaces it. SSH checks the link every 5 seconds
  and allows 3 unanswered checks.
- When the link breaks, Muxify tries again at once, then after 1, 2, 5 and
  10 seconds, then every 24 to 36 seconds. After 10 seconds, or as soon as
  you type or select a Pane, the Terminal shows the name of the Environment
  and **Try now**. If SSH refuses a key, automatic tries stop. **Sign in with
  SSH** opens the regular Terminal so you can answer the SSH prompt.
- Muxify checks which input tmux took. Only plain text and arrows less than
  30 seconds old can go again, and only if the entire queue for that Pane
  is safe. For lost keys you see a count. For a missed paste you see a
  request to paste again.
- Find in Pane marks the matches in the Pane itself, and ignores capitals. A Pane
  with more than 2,000 lines, or with a full-screen program over older lines,
  shows them in copy mode instead, so that no match is missed.
- A tmux key binding that opens a prompt, a menu, a popup, a chooser or a list,
  such as `prefix ?`, shows it in a temporary tmux Client over the Panes, which
  takes the keys and ends by itself. Copy mode and tmux's other modes show in
  one too, for as long as the active Pane is in the mode, also when a script
  started it.
- A popup or a menu that a program in a Pane opens itself, such as
  `fzf --tmux` or `tmux display-popup` in a script, does not show. tmux ends the
  command at once with exit status 0, does not run the popup's program, and does
  not tell Muxify. A script can ask first: `tmux display-message -p
  '#{client_control_mode}'` prints `1` with Native Panes. Then use
  `fzf --height`, or open the popup from a tmux key binding.
- tmux shows no status line where the Terminal is, whatever
  `ui.status_line.enabled` says.
- tmux's own mouse bindings do not run: a click selects a Pane, a mouse report
  or the wheel goes to a program that asks for the mouse.
- A program in a Pane can write the Mac's clipboard (OSC 52) only when tmux's
  `set-clipboard` is `on`. tmux's default is `external`, which stops it.
- The App Window stays open when the last Session ends and tmux stops with it,
  as after `tmux kill-server`: tmux tells Muxify the same for both.
- A Host with an older tmux loses what that tmux lacks, and Muxify says so
  once: without `send-keys -K` (before 3.4) your key bindings, before 3.5 the
  theme's colours in answers to programs, and before 3.8 tmux menus and the
  place of floating Panes.
- What a `run-shell` binding prints does not show with tmux 3.5 or later. Use
  `run-shell -t` with a Pane, or a popup, for a script that prints.

A value that is not a boolean uses the default and appears in the Config
problems banner.

```yaml
ui:
  inactive_pane_opacity: {light: 0.8, dark: 0.6}
```

`inactive_pane_opacity` fades every visible Pane but the active one, so that
the active Pane stands out. The value is how much of the Pane stays visible:
a number above 0 and at most 1, or a mapping with `light` and `dark`, which
the Terminal picks for its own appearance. The default is `1`, no fade. A Pane
fades towards the background of the Terminal theme. A Chat View fades with its
Pane, towards its own background; its approval cards stay clear. The
active Pane stays clear while the Browser or a Command Palette has Focus. A
Window's only Pane and a Zoomed Pane never fade. Changes apply live. An invalid
value uses the default and appears in the Config problems banner.

It works only with Native Panes: with `native_panes: false` it does nothing.
Muxify does not read Ghostty's `unfocused-split-opacity` and
`unfocused-split-fill`.

## Agents that bring their own Chat View

Any name in the Pane's `@muxify_agent` option is an Agent with a Status and a
Terminal View. `claude`, `codex`, `opencode` and `pi` are the built-in Agents.
A name is 1 to 32 letters, digits, `_` or `-`.

Any other Agent gets a Chat View when its Pane names a Chat Adapter: a program
that talks newline JSON on its standard input and output. The Agent's hook
writes the Adapter's command and arguments as a JSON array into the Pane option
`@muxify_agent_adapter`, next to its conversation id in
`@muxify_agent_conversation`:

```sh
tmux set -p -t "$TMUX_PANE" @muxify_agent_adapter '["/usr/local/bin/membr","adapter"]'
```

Muxify runs the command with no shell, on the machine that runs the Agent, and
adds the conversation id as the last argument, so this one runs as
`membr adapter default`. Clear the option with the others when the Agent exits.
Nothing in the Config is needed.

The `agents` section only names an Agent:

```yaml
agents:
  membr:
    name: Membr    # the sidebar shows "membr" without it
```

`name` shows in the sidebar and the Command Palette, with the Agent's logo when
Muxify has one of that name.

## Interface font size

```yaml
ui:
  font_size: 12
  sidebar:
    font_family: system
```

`font_size` is the Interface font size: the size, in macOS points like
Ghostty's `font-size`, that all of Muxify's own text in an App Window keeps its
ratio to. It is a number from 9 to 24, and fractions such as `13.5` are
allowed. The default is 12, and at 12 every surface looks as it was designed.

Each text keeps its ratio to 12, so every size grows by `font_size / 12`. At
18, a Session name that is 14 points at 12 is 21 points, and a Window title
that is 12 points is 18. The fixed heights and widths that hold text grow by
the same factor, so larger text has room. Paddings and spacing, logos and app
icons do not grow.

These follow the size:

- The whole Sidebar. That is every text in it: Topic and Session cards with
  their titles, Summaries, Topic Notes, the Pin mark, "N more…", a Settled
  Topic's age and the Settle and Reopen links; the Session headings and the
  idle labels of a Topic; Window, Pane and Agent rows with their
  Summaries and custom parts; remembered Windows; the
  Bench line, the "N more" pills over the list's edges; the Settled group's header and "Show N more"; the Board and Sessions
  buttons; the Agents heading and
  the empty states. The symbols beside that text grow with it: card and row
  icons, chevrons, and the dots of Row marks and Agent marks.
- The fixed heights and widths in the Sidebar that hold text: the corner of a
  card, the "N more…" button, the Bench line, the edge pills, the Settled header and "Show N more", and the least height of the
  Sessions and Agents sections. The Bench works the same at every size: it
  scrolls alone under the cards above the line, and when it shows, the card of the
  Location stays where it was, or moves down only by the height of the "more
  above" pill, which grows with the size.
- The Sidebar's width. Its resize bounds of 180 to 420 points and its default
  width of 260 grow by the factor. A width you dragged stays as you dragged it,
  and is pulled inside the bounds only when it falls outside them.
- The App Window header: the Session name, the Window selector inline and as a
  dropdown, the Git button, the Environment badge and the titlebar buttons, with
  their symbols. Their heights and the most width the Window menu, the Git
  button and the Environment badge take grow by the factor. While the header has
  room, each shows its whole text up to that width. In a narrow App Window the
  Window list and then the Session name give way first, and only then are the
  branch and the Environment's name cut, so no control is pushed off the header.
- The header's height. `ui.header_height` is a length at 12, so the header is
  that height, or the default 30, times the factor (see [Header](#header)).
- The Git View's lists and bars: the toolbar with its tags and the filter field,
  the Git View tabs, the list headers and their counts, and the list rows with
  their file, commit, branch and stash names, hashes, ages, `+`/`−` counts,
  tags and file icons; the History graph's lanes; and the path bars over the
  diff. The symbols beside that text grow with it. So do the heights of the
  toolbar, the filter field, the tabs, the list headers, the rows and the path
  bars, the width of the filter field and of a graph lane, and the List pane's
  width bounds of 240 to 380 points. The List pane takes 30% of the Git View
  between those bounds, but a scaled bound never makes it wider than half the
  Git View, so the diff keeps its room. The keys, the scrolling to the
  selection, and a click select the row you see at every size. The Unified and
  Split switch is a macOS control, which comes in a few sizes: it is regular up
  to 13, large up to 16, and extra large above.
- The Git View's cards, commit box, menus and prompts: the card over a commit,
  branch, stash, folder or comparison, with its title, body, author, hashes and
  tags; the commit box with its summary, description, list of staged files,
  notices, buttons and footer; a Git View menu with its title, its choices and
  their keys; a Git View prompt with its title, field (also a hidden one),
  suggestions and footer; the diff's notes and bars; the "Working tree clean"
  empty state with its symbol; and the banner that says why a stage or commit
  failed. The symbols beside that text grow with it. So do the heights that
  hold it, such as the commit box's summary, description, file rows and footer,
  a menu's choices, the prompt's field and the buttons, and the widths of the
  popups: 620 points for the commit box, 460 for a menu and 520 for a prompt.
  A popup is never wider than the Git View less 48 points, so it stays inside
  the App Window. A menu leaves the keys with the Git View and a prompt gives
  them to its field, at every size.
- Every Command Palette, in each of its steps: the search field with its icon
  the breadcrumb and notes, the section headers, the rows with
  their titles, details, trailing text, status and icons, the boxes
  of a check step, the Source buttons, the Actions panel, the key caps, and the
  footer with its buttons. So do the heights that hold that text: 52 points for
  a row, 24 for a section header, 62 for the search field's row, 26 for the
  Source buttons and 30 for a row of the Actions panel, which is 290 points
  wide. The list still shows six and a half rows before it scrolls. The palette
  is 700 points wide times the factor, but never wider than the App Window less
  48 points, and a Pill takes the same width. The footer's buttons are macOS
  controls, which take the size macOS draws nearest, as the Unified and Split
  switch does. The keys, the scrolling to the highlighted row, and a click
  choose the row you see at every size.
- The overlays over an App Window: a Pill with its title, value and mark, 38
  points high; the Config problems banner with its title, problems, links and
  close button, up to 560 points wide; the find bars, Find in Page over the
  Browser, 30 points high, and Find in Pane over the Terminal, 34 points high
  and up to 420 wide, with their fields, status and buttons; Hints, the key
  badges that a held modifier shows and the keys at rest on cards, Window rows
  and Tabs, a card's key at least 16 points square; hover labels, with their
  title and detail line; Empty Topic pages and the pages in place of the Terminal, with their
  title, symbol, caption and buttons; the Reopen choice, up to 760 points wide;
  and the attachment status. The heights and widths grow by the factor, and a
  width is only a maximum: in a narrower App Window, or over a narrower
  Terminal, the overlay takes the width there is. A hover label opens in its
  own panel, which takes the size of the App Window it labels. The find bars'
  buttons and an Empty Topic page's buttons are macOS controls, which take the
  size macOS draws nearest, as the Unified and Split switch does.
- The Browser's chrome: the tab strip with its Tab titles, globe icons, close
  buttons and New Tab button; the toolbar with its Back, Forward and Reload
  buttons and its "More" menu button; the address field with its icon; the
  Suggestions under it; and the Browser's empty state with its symbol, caption
  and local server buttons. The symbols beside that text grow with it. So do
  the heights that hold it: 36 points for the tab strip, 26 for a Tab, 40 for
  the toolbar, 30 for the address field and 26 for a Suggestion, the 26-point
  squares of the toolbar's buttons and the 16-point close button of a Tab, and
  a Tab's width bounds of 110 to 220 points. The menu that "More" opens is a
  macOS menu, which keeps the size macOS gives it.

The Terminal and the Browser's pages are not changed: set the Terminal's fonts
in the Ghostty config, and a page's zoom in the Browser. A web page keeps its
own zoom at every `ui.font_size`, so its text and layout, and the width of its
viewport in CSS pixels, stay as they were. The Git View's code
and diff text, and the gutters that frame it, follow the Terminal's
`font-size`, not `ui.font_size`. The code is the Terminal's `font-size` less one
point, and at least 11. The line-number and marker columns, the bands behind
the line numbers and the `@@` hunk headers grow with the code, and a
line-number column is as wide as the widest line number the diff shows, and at
least 4 digits, so a large line number shows whole. The Git View takes a new
`font-size` when it next draws its diff.

`ui.sidebar.font_size` is gone. A Config that names it shows the problem
`ui.sidebar.font_size is gone: use ui.font_size`, and its value changes no
size. `ui.sidebar.font_family` stays, for Sidebar text only: `system` for the
native macOS system font, or an installed macOS font family name, such as
`Helvetica`. Names are case-insensitive and surrounding whitespace is ignored.
Use a family name, not a font-file path or an individual face/PostScript name.
A family without an exact medium or semibold weight uses its closest available
weight. An unavailable family is a problem and uses `system`.

Both options apply live to every App Window, without a change to selection,
expansion, the Location or what is open. Each is independent: removing it
restores its default, and an invalid value, such as a `font_size` that is not
a number or is outside 9 to 24, uses its default and appears with its line in
the Config problems banner, while valid sibling settings still apply. A YAML
syntax error keeps the entire last good Config.

`font_size` is a `ui` key, so a Remote Environment's App Window uses the value
in that machine's Config when it has one, as for every `ui` key (see
[A Remote Environment's own Config](#a-remote-environments-own-config)). A
remote Config that leaves `font_size` out gives that App Window 12.

## Git View

The Git View (⌘G, `toggle_git_view`) is a look at the repository of the current
Window's folder, where you can stage, discard and commit changes, or lines of
them, laid out like Xcode's source control navigator and colored with the
Ghostty theme. A toolbar shows the repository, whether this is
a linked worktree, and the commits ahead of and behind the upstream (or `main`
or `master` without one), and a merge, rebase, cherry-pick, revert or bisect in
progress. Below it, the list pane, with four Git View tabs along its bottom, and
the selection's diff:

| Git View tab | Lists | The diff shows |
| --- | --- | --- |
| Changes | Changed files as a folder tree, with lazygit's two letters: the staged change in green, the unstaged one in red (`M `, ` M`, `MM`, `??`). A file's name is green when all of it is staged, red otherwise | The file's unstaged changes, then its staged ones; an untracked file as new. A folder shows every change in it |
| History | The last 300 commits of the branch you're on, with their graph: a lane per line of history, a ring for a merge, and the branches and tags at each commit | The commit's message, author, parents and changes; a merge against its first parent |
| Branches | Local branches, yours first with a check: other worktrees', gone upstreams, and commits ahead of and behind yours | The branch and its latest commits. Clicking a branch, or ↩, goes into its last 300 commits, listed like the History |
| Stashes | `git stash list` | The stash's changes |

When the current Window's folder is in no repository, the header hides its Git
button and the View menu's item is disabled; ⌘G opens nothing and says "Not a
git repository" with the folder. An open Git View stays on its folder when the
Pane `cd`s out of the repository, and its button stays so you can close it.

Under the History, a branch's commits and the Stashes, the Diff files list the
selected commit's or stash's files as a tree. ↩, or a click on a file, goes into
them, and the diff then shows one file, or a folder of them; ⎋ comes back to the
commits. A branch's commits have a back button (or ⎋) to the Branches. The Git
View opens on Changes every time; the other Git View tabs are kept as you left
them, each with its own filter, and clicking the one shown goes back to its own
list. The Git View tabs count the changes and stashes.

W compares two commits, branches or stashes, as lazygit's diffing mode does. W
on a commit (in the History or a branch's commits), a branch (in the Branches)
or a stash marks it as the base: its row shows a "base" mark, and the toolbar
shows "Comparing main", or "main → 1a2b3c4" while another one is selected. Any
other commit, branch or stash you select then shows the diff from the base to it
(`git diff <base> <selection>`, renames found), in any Git View tab: mark `main`
in the Branches and select a commit in the History. A card names both ends and
the totals, and the comparison's Diff files are under the selection, as a
commit's are: ↩ goes into them, also on a branch. A branch is read at the commit
it's at; when it moves, the comparison follows it. Selected, the base shows a
note instead, and Changes show their own diff. W on another one moves the base
there; W on the base ends the comparison, and so do ⎋ where it would close the
Git View, and closing the Git View. When git fails, the diff pane says why.

e opens the file in your editor, in a new tmux Window right after the current
one, and switches to it; the Git View stays open in the Window you left, as you
left it. When the editor's Window closes, tmux returns the Client to its last
Window, the Git View's, and Muxify follows it. With
`editor_in_window: false`, e opens no Window and the Git View keeps Focus. In
the diff, it opens the file of the cursor's line, or of the selection's first
line, at that line's number in the new file; a removed line opens at the new line
beside it. In a list, a change or a file of the Diff files opens at its first
changed line. A folder, a commit, a branch or a stash does nothing. The file is
the one in the working tree, also for a commit's, a stash's or a comparison's
files; when it is no longer there, the Git View says so and opens nothing. tmux
runs the editor, so on a Remote Environment it opens that machine's file.

As in lazygit, space in Changes stages the file or folder, or unstages it once
all of it is staged, and a stages or unstages everything; a click on a file's
letters does the same. d asks, as lazygit does, whether to discard all of a
file's or folder's changes, back to the last commit, or only the unstaged ones,
keeping what's staged. New and untracked files are deleted; it can't be undone.
As in lazygit's file tree, a `/` row holds the whole tree when more than one file
or folder is on top, so space and d on it stage and discard everything; - folds
it too. With one file on top there is no `/` row, and with one folder its row
holds everything.
The Git View asks in a menu, as lazygit does: each choice has its key, j and k
(or ↓ and ↑) move the highlight, ↩ picks the highlighted choice, and ⎋ or q
close the menu and change nothing. While it is open, no other Git View key acts.
When an operation needs one value, such as a message, the Git View asks in a
prompt: a one-line field over the Git View, filled in when the operation has a
suggestion. ↩ submits it and ⎋ cancels with no change; a prompt for a secret,
such as a password, shows dots as you type.

In Changes, s stashes all changes, as `git stash push` does: it asks for the
stash's message, which may be empty (git then names the stash itself), and
leaves untracked files where they are. S opens lazygit's stash options as a
menu: stash all changes (a); all changes including untracked files (U); only
what's staged (s), which needs git 2.35 or newer; only what isn't staged (u),
which keeps what's staged as it is, as lazygit does it, by committing it for a
moment and undoing that commit; or all changes while keeping what's staged in
the working tree too (i). Each asks for the message next. An option with
nothing to take is dimmed, and when there is nothing to stash at all the Git
View says so and opens nothing. Stashing changes the files of the Worktree, so it
asks first while an Agent is working there, as below. The new stash is the first
in Stashes, whose count goes up.

D in Changes opens lazygit's reset options for the whole working tree as a menu:
nuke the working tree (x), which puts tracked files back to the last commit and
deletes new and untracked files, as `git reset --hard HEAD` and `git clean -fd`
do; discard the unstaged changes (u), which puts tracked files back to what's
staged and keeps untracked files; discard the untracked files (c); discard the
staged changes (S), from the index and from the files, by stashing them and
dropping that stash, as lazygit does, which needs git 2.35 or newer; or a soft
(s), mixed (m) or hard (h) reset to the last commit. Ignored files stay. As in
d's menu, a choice runs at once and can't be undone, and the menu names any
Agent working in the Worktree, as below. A choice with nothing to do is dimmed,
and so is everything but u and c before the first commit. When the working tree
is clean, the Git View says so and opens nothing. Unlike lazygit's, the nuke
leaves submodules alone.

In Stashes, the selected stash is applied, popped or dropped as lazygit's Stash
panel does, each after a confirmation menu: space applies it ("Are you sure you
want to apply this stash entry?") and the stash stays; g pops it, which applies
it and drops it; d drops it ("Are you sure you want to drop the selected stash
entry?"). ↩ or y confirms and ⎋ cancels. Apply and pop change the files of the
Worktree, so the same menu names any Agent working there, as below; drop doesn't.
When applying conflicts, the conflicted files show in Changes and the banner
says so; a pop that conflicts keeps the stash, as git does. If the stash list
changed since the stash was selected, nothing is done and the banner says so.
The lists, the Stashes count and Changes update afterwards. In the stash's Diff
files and in other tabs the keys keep their meanings: space folds a folder, and
d discards in Changes.

In Branches, space checks out the selected branch, as in lazygit; on the branch
you're on it does nothing. In History and in a branch's commits, space checks out
the selected commit and leaves a detached HEAD, which the toolbar and the commit
box show. When Changes would be overwritten by the checkout, the Git View asks
"Autostash?" ("You must stash and pop your changes to bring them across. Do this
automatically?"): ↩ or y stashes them, including untracked files, checks out and
pops the stash onto the new HEAD; ⎋ changes nothing. If the pop conflicts, the
conflicted files show in Changes, the banner says so and the stash is kept. Any
other failure shows git's message in the banner. The toolbar, History, Branches and Changes show the new
HEAD afterwards. Every checkout changes the files of the Worktree, so it asks
first while an Agent is working there, as below. In a commit's Diff files, space
still folds a folder.

Four more keys in Branches check out, as lazygit's Local branches do. n asks for a
name ("New branch name (branch is off of 'feature')"; spaces become dashes),
creates the branch off the selected one and checks it out. R asks for a new name,
starting at the current one, and renames the selected branch; elsewhere R still
reads the repository again. - checks out the previous branch, as `git checkout -`
does; elsewhere - still folds. c asks for a name in a prompt that offers the local
and remote branches matching what you type: ↓ / ↑ choose one, and ↩ checks out
the chosen one, else what was typed. A remote branch such as `origin/foo` makes a
local branch `foo` that tracks it, unless `foo` exists, which is then checked out.
Each of these goes the way space does: through Autostash?, the Agent guard and
the offer to go to another Worktree. c now commits only in Changes and in a
change's diff, as in lazygit; in History and Stashes it does nothing. A merge is
still concluded with c in Changes.

d in Branches opens lazygit's delete menu for the selected branch. Its first
choice is c, "Delete local branch", which runs `git branch -d`. A branch with an
upstream also offers r, "Delete remote branch", and b, "Delete local and remote
branch". Each asks first, naming the remote branch: "Are you sure you want to
delete the remote branch 'origin/x'?" The remote delete runs `git push <remote>
--delete <branch>` beside the write queue, with the same credential prompts as
fetch, and the toolbar says "Deleting remote branch…". b then deletes the local
branch under the rules below, including the force question and the Topic note, and
is dimmed on the branch you're on; if the remote delete fails, the local branch
stays. A branch with no upstream, or whose upstream is gone, offers only c. The branch you're
on can't be deleted: the choice is dimmed with "You cannot delete the checked out
branch!". A branch that another Worktree has checked out is refused by git, and
its message shows in the banner; a Worktree is never removed. When git refuses
because the branch is not fully merged, a second menu asks "Force delete branch"
("'X' is not fully merged. Are you sure you want to delete it?"), and y deletes it
with `git branch -D`; ⎋ keeps it. When a Topic's record remembers the branch as the
`branch` of one of its remembered Sessions' Worktrees, in this repository, the
confirmation says so: "Topic 'Fix payments' remembers this branch; Reopen will
start it again from its base." That holds for open, Dormant and Settled Topics,
and the menu names each. The Topic records are on this Mac, so a Git View on a
Remote Environment names none. Deleting a branch changes no files, so the Agent
guard doesn't join the menu. In Changes d still discards, in Stashes it still
drops, and elsewhere it does nothing.

A branch that another Worktree has checked out can't be checked out here, so
space on it asks instead, in a Git View menu: "Branch feature is checked out by
Worktree repo-feature. Go to that Worktree?" ↩ or y goes there. If a Window of
the Environment has a Pane whose folder is that Worktree or inside it, Muxify goes
to the most recent such Window, as Jump To does, with the Pane active when it
wasn't. Windows are ranked by when their Session was visited last, then by the
active Window and the latest Session activity. Folders are compared by real path.
If no Window has a Pane there, Go to… opens searched for that Worktree's Session
Path, with its row under the cursor, so you can start a Session there with ↩; the
Git View starts nothing itself. ⎋ changes nothing: nothing is checked out, and
the Git View of the Window you were in stays as it was. This question changes no
files, so the Agent guard doesn't join it. Every later checkout, such as one from
another key, asks the same way.

f in Changes fetches all remotes, as lazygit's does by default (`git fetch
--all`). The fetch doesn't wait for staging, committing or other writes, and they
don't wait for it: the toolbar shows "Fetching…" until it ends, then the
repository is read again and the counts of commits ahead of and behind the
upstream update. While a fetch runs, f does nothing more. When it fails, the
banner shows git's message, without its progress lines.

The fetch runs on the repository's machine with `LANG`, `LC_ALL` and `LC_MESSAGES`
set to `C`, as lazygit runs it, so git's and ssh's questions are in English. git
and ssh ask them through an askpass helper, `muxify askpass` (`GIT_ASKPASS` and
`SSH_ASKPASS`, with `SSH_ASKPASS_REQUIRE=force`), never on a terminal: locally
the app's bundled `muxify` reaches the app through a socket of the fetch's own,
and on a Host the Host CLI reaches its Host Server, which asks the Mac. Each
question is asked in a Git View prompt whose title is git's or ssh's question;
ssh's question about an unknown host ("Are you sure you want to continue
connecting (yes/no/[fingerprint])?") is shown with the host and fingerprint ssh
named. A username or a host question shows what you type; anything else, such as
a password, passphrase, PIN, token or a question Muxify doesn't know, is hidden
and the prompt says "Hidden". ↩ gives git the answer, ⎋ stops the fetch at once
and the banner says "Fetch cancelled.". The fetch, its questions included, may
take ten minutes. Selecting another Window keeps the question for when you come
back; closing the Git View stops the fetch. Other git commands of the Git View
never ask, and fail with git's message when they would.

P pushes the branch you're on and p pulls it, in every tab of the Git View.
The push runs beside the other writes, as the fetch does, and the toolbar shows
"Pushing…" until it ends. A branch with no upstream asks for one in a Git View
prompt, "Enter upstream as '<remote> <branch>'", starting at `origin <branch>`;
↩ pushes the branch to that remote branch and sets it as the upstream, and an
answer that isn't two words is told how to write it. When the upstream has
commits the branch doesn't, a menu asks "Your branch has diverged from the remote
branch. Press ⎋ to cancel, or ↩ to force push." and only ↩ pushes, with
`--force-with-lease`, which stops when the remote branch has moved since the last
fetch. Any other push is a plain `git push`, so a rejection shows git's message
in the banner. A push changes no files here, so the Agent guard doesn't join it.

The pull is `git pull --no-edit`, so it follows your git config, such as
`pull.rebase`, and a merge doesn't wait for an editor. It waits in the write
queue, behind the writes before it, and the writes after it wait for it; the
toolbar shows "Pulling…" while it runs. It changes files, so it goes through the
Agent guard: with an Agent working in the Worktree, a "Pull" menu names it and
asks for y. A branch with no upstream asks as push does, after which the pull
takes that remote branch and sets it as the upstream. A pull that conflicts
leaves the merge or the rebase in progress, with the conflicted files in
Changes, and the banner says so; any other failure shows git's message, such as
the question of how to reconcile divergent branches. Both ask git's and ssh's
questions as the fetch does, with its "Push cancelled." and "Pull cancelled."
banners. A detached HEAD has no branch to push
or pull, and the banner says so.

m, in every tab, goes on with a merge, rebase, cherry-pick, revert or `git am` that is in progress, as lazygit's
does. It opens a Git View menu of c (continue), s (skip) and a (abort); a merge has no skip, as git has none. Nothing
opens an editor: a continue keeps git's message, and `git rebase --continue` and its kin run with the editor set to
`true`. Each goes through the Agent guard, since each changes files, so with an Agent working in the Worktree the menu
names it. While conflicts remain, git refuses to continue and the banner shows its reason, with a line saying to
resolve them in Changes and stage each file; a continue that reaches new conflicts, as a rebase does at its next
commit, leaves them in Changes, and m continues again. With nothing in progress, m says so; a bisect isn't continued
from the Git View. The toolbar's tag and the banner of c and A point at m.

After you stage the last conflicted file with space or a, the Git View asks lazygit's "All merge conflicts resolved.
Continue the rebase?", naming the operation in progress: ↩ continues and ⎋ leaves it for later, when m still does it.
It asks only after staging in the Git View, not when conflicts were resolved elsewhere.

A in Changes amends the last commit with what's staged, as lazygit does, and keeps its message. It asks first, in a
Git View menu: "Are you sure you want to amend the last commit?". Hooks and signing run as they do for c; when one
fails, the banner shows what it said. With nothing staged, with no commit yet, or while a merge, rebase, cherry-pick,
revert or `git am` is in progress, A changes nothing and the banner says why. A commit that is already pushed can be
amended; the next push then asks to force push.

M in Branches merges the selected branch into the one you're on, as lazygit does. It opens a menu titled "Merge 'X'
into 'Y'" with four choices: a regular merge, which fast-forwards when it can and else makes a merge commit (f); a
regular merge that always makes a merge commit, as `git merge --no-ff` does (n); a squash merge that commits what it took
in one commit, with the message git prepared (s); and a squash merge that leaves the changes staged (u). The merge runs
without an editor and keeps git's message, and it goes through the Agent guard. When it conflicts, the banner says so
and the conflicted files are in Changes. A merge stays in progress as git leaves it: after you stage the files, c
concludes it, and m continues or aborts it (m then c is the same). A squash merge is not a merge to git, so it leaves
only the conflicts: stage them, then c commits, or reset to give it up. On the branch you're on, M changes nothing and
the banner says a branch can't be merged into itself; while a merge, rebase or the like is in progress, the banner asks
you to continue or abort it first. When your uncommitted changes are in the way, git's own message shows.

r in Branches rebases the branch you're on onto the selected one, as lazygit's simple rebase does. It opens a menu
titled "Rebase 'Y'" with one choice, "Simple rebase onto 'X'" (s), which runs `git rebase X` without an editor, and it
goes through the Agent guard. The interactive rebase and the rebase onto a base branch are not offered. When it
conflicts, the banner says so and the rebase stays in progress with the conflicted files in Changes: after you stage the
last one, Muxify asks to continue, and m continues, skips or aborts it. Commits that were already pushed can be rebased;
their hashes change, so the next push asks to force push. On the branch you're on, r changes nothing and the banner says
a branch can't be rebased onto itself; while a merge, rebase or the like is in progress, the banner asks you to continue
or abort it first. When your uncommitted changes are in the way, git's own message shows.

g in History, in a branch's commits and in Branches resets the branch you're on to the selected commit or branch, as
lazygit's Reset menu does. It opens a menu titled "Reset to X" with three choices, each with a note: s, a soft reset
(`git reset --soft`), keeps the changes between the two commits as staged changes; m, a mixed reset, keeps them as
unstaged changes; h, a hard reset, discards them and all current Changes. Soft and mixed run at once. A hard reset that
would discard Changes asks once more, as d does: "Discard N files and reset", with "This can't be undone." beside
Cancel; N counts the files `git reset --hard` puts back, not the untracked files, which stay. That second menu also
carries the Agent guard, naming any Agent working in the Worktree, and a hard reset with no Changes still asks through
the guard. Soft and mixed don't, as they leave the files as they are. Afterwards the lists show the new HEAD. In
Stashes, g still pops the selected stash.

C in History and in a branch's commits copies the selected commit, or takes it out again, as lazygit's cherry-pick
does. Copied commits show a "copied" mark on their rows in every commit list, and the toolbar says "N copied". V in
History asks, in a menu, "Are you sure you want to cherry-pick the N copied commit(s) onto this branch?" and, on y,
cherry-picks them onto the branch you're on, oldest first, whatever order you copied them in; the menu also carries the
Agent guard, naming any Agent working in the Worktree. When the pick succeeds, the Copied commits are cleared. ⌃R
clears them at any time. A pick that conflicts stops with the conflicted files in Changes, and m continues, skips or
aborts it; the Copied commits stay until a paste succeeds. As in git, a cherry-pick wants staged changes committed or
stashed first: when git refuses, its message shows. Copied commits belong to the repository, not to the Window:
they are kept by the repository's common git directory, which every Worktree shares, so you can copy in the Git View of
one Topic's Worktree and paste in the Git View of a Window in another. A different repository has its own. They are
kept while Muxify runs and are not saved.

An operation that changes the files of the Worktree asks first while an Agent is
working there. If a Pane whose folder is the Worktree or inside it runs an Agent
that is working or blocked, the menu names each such Agent, by its Topic, or by
its Session when it has none, and the operation runs only when you confirm; ⎋
changes nothing. Agents that are done, failed or have no Status don't count, and
neither do Agents in other Worktrees of the same repository or in folders
outside it. An operation that asks already, such as Discard changes, shows the
Agents in its own menu instead of asking twice. Discard is the first to ask this
way; the operations that follow use the same guard.

In a change's diff, space stages the line under the cursor, the lines selected
with v, or the hunk selected with a; in its Staged part, it unstages them. d
there discards the selected unstaged lines, after asking. A new file's lines are
staged the same way. A conflicted file is staged whole, and only once it has no
conflict markers left; `git add` in the terminal stages it anyway.

c opens a box for the commit's summary and description: ↩ in the summary or ⌘↩
commits, and ⎋ closes it, keeping what you wrote until the Window's folder is in
another repository. A commit takes only what's staged; with nothing staged, c
does nothing but say so. On a detached HEAD, the box warns that the commit won't
be on any branch. During a merge, c concludes it once its conflicts are staged,
with git's message for it unless you've written one; during a rebase,
cherry-pick, revert or `git am`, c says to continue it with m instead.
Hooks and signing run as they do in a terminal; when one fails, the box shows
what it said.

Diffs have line numbers, syntax highlighting, and the enclosing function in each
hunk's header. A big diff shows once its first screen is highlighted; the lines
below it take their colors a moment later, top first. The toolbar switches them between Unified and Split (side by
side); the choice is remembered. In a changed line, the words that changed are
marked with a stronger band than the line's, on both the removed line and the
added line it pairs with, as GitHub and delta do: a run of removed lines pairs
in order with the added lines right after it. A line with no pair, a pair
rewritten more than it's kept, a line over 1,000 characters and a block of over
100 lines show only the line's band. A change's hunk headers show the whole file.
Long lines wrap at the pane's edge. Drag over code to select words or any
part of it, double-click a word, triple-click or drag the line numbers for whole
lines, or use the keys; ⌘C or y copies the code. The filter field (/) narrows
the list shown.

```yaml
git_view:
  display: popup      # or fullscreen
  width: 80%
  height: 80%
  editor: nvim +{line} {file}   # without it: ${VISUAL:-${EDITOR:-vi}} +{line} {file}
  editor_in_window: true
  services:           # a git host, mapped to <provider>:<web domain>
    github.mycompany.com: github:github.mycompany.com
    github-work: github:github.com                # an ssh Host alias: git@github-work:org/repo.git
    gitlab.mycompany.com: gitlab:gitlab.mycompany.com   # a self-hosted GitLab
    git.internal: github:git.internal:8443        # the web domain may carry a :port
```

The sizes are the defaults. `popup` floats over the whole App Window, Sidebar and
Browser too, like `tmux display-popup -w 80% -h 80%`; `width` and `height` are
its share of the App Window, from 10% to 100% (`80` means `80%`). `fullscreen`
takes the terminal's place, leaving the Sidebar and Browser. `editor` is the
shell command that e runs, in the repository's root folder, such as
`hx {file}:{line}`. It must name `{file}`; `{line}` is the line number. Both are
filled in for you, and `{file}` is the file's absolute path, shell-quoted.
Without `editor`, e runs `${VISUAL:-${EDITOR:-vi}} +{line} {file}`.

`editor_in_window: false` runs `editor` in the background, on the Environment's
machine, with no tmux Window: for a command that hands the file to an editor
that already runs. When it fails or runs over 10 seconds, the Git View says so.
For example, to open the file in a Neovim that listens on a socket:

```yaml
git_view:
  editor: >-
    nvim --server /tmp/nvim.sock --remote {file} &&
    nvim --server /tmp/nvim.sock --remote-send '<C-\><C-N>{line}G'
  editor_in_window: false
```

o in Branches opens the selected branch's "create pull request" page, and o in
History or a branch's commits opens the selected commit's page, as a Tab in
the Window's Browser, as a ⌘-click on a link does, and the page gets Focus. A
popup Git View closes, because it floats over the Browser; a `fullscreen` one
stays open. On GitHub the link is
`https://<web domain>/<owner>/<repo>/compare/<upstream branch>?expand=1`, with
the repository read from the URL of the branch's upstream remote, which may
not be `origin`. On GitHub the commit's link is
`https://<web domain>/<owner>/<repo>/commit/<full hash>`, from the URL of
`origin`, or of the only remote when there is no `origin`; with neither, the
banner says "There is no 'origin' remote". `services` maps a git host to `<provider>:<web domain>`. The
provider is one of `github`, `gitlab`, `bitbucket`, `bitbucketServer`,
`azuredevops`, `gitea` and `codeberg`. These hosts are built in: github.com
(`github`), gitlab.com (`gitlab`), bitbucket.org (`bitbucket`), dev.azure.com
and ssh.dev.azure.com, whose web domain is dev.azure.com (`azuredevops`),
try.gitea.io (`gitea`) and codeberg.org (`codeberg`). Bitbucket Server has no
built-in host, so it needs an entry, and so does a self-hosted GitLab, Gitea or
GitHub, or Azure's `vs-ssh.visualstudio.com`. The link's path is the service's:
GitLab's merge request is `/-/merge_requests/new?...` and its commit
`/-/commit/<hash>`; Bitbucket's `/pull-requests/new?...` and `/commits/<hash>`;
Bitbucket Server's `/projects/<project>/repos/<repo>/pull-requests?create...`;
Azure DevOps' `/<org>/<project>/_git/<repo>/pullrequestcreate?...`; Gitea and
Codeberg's `/compare/<branch>`. A GitLab owner keeps its subgroups. A git host is the host of
the remote's URL, without user or port: `github-work` in
`git@github-work:org/repo.git`. A host matches exactly, and your entries come
before the built-in ones, so `github.company.com` needs an entry of its own. A
branch with no upstream, or a host no service claims, shows a message in the Git
View's banner and opens nothing.

Changes apply live; invalid values use the defaults and appear in the Config
problems banner, as does a `services` entry with no `:` or with an unknown
provider, which is skipped.

The Git View reads the repository when it opens, with R, and after you stage
or commit, reading again only what the command can change: staging reads
Changes, a commit Changes, History and Branches. On this Mac, every 10 seconds
and when Muxify comes to the front, it checks HEAD, the index's time and the
status, and reads the repository again only when one changed. It also reads it
again as soon as the repository changes, such as after a commit typed in a
Pane: it watches the working tree and the git directories, waits for the
changes to settle for a quarter of a second, and reads at most once a second. A
change only in the working tree reads only Changes.
On a Remote Environment, git runs on that machine, and every 2 seconds the
Git View checks HEAD, the index's time and the status there over its ssh
connection, reading the repository again when one changed. It needs only `git`
and `sh` on that machine and leaves nothing running there. Code is sized from the terminal's font
size, in the system's monospaced font. Each Window has its own Git View: select
another Window and it stays open there, as you left it, until you come back; it
isn't read again meanwhile. A Window whose Git View is open shows its icon in the
Sidebar. The Git Views go when Muxify quits. The Git View's keys are in
[Keybindings](keybindings.md#git-view-keys).

## Command Palettes

A Command Palette searches Topics, Sessions, Windows, Agents and Commands.
It acts on the highlighted result or runs the highlighted Command. Each palette has a name, a keybinding that works anywhere
in Muxify, and the sources selected when it opens:

```yaml
command_palettes:
  - name: Commands
    keybinding: cmd+shift+p
    sources: [commands]
  - name: Go to…
    keybinding: cmd+p
    sources: [topics, sessions]
  - name: Agents
    keybinding: cmd+shift+o
    sources: [agents]
```

Without `command_palettes`, Muxify has two palettes. **Commands** opens on
⇧⌘P with only `commands`. **Go to…** opens on ⌘P with `topics` and `sessions`.
`command_palettes: []` removes both. Names must be unique. `sources` accepts:

- `topics`: with no query, other live Topics by most recent visit, then the current
  Topic, then Dormant and Empty Topics. Pins do not override this order; they
  still determine Sidebar order. Activity breaks visit ties using the most active
  member Session. With no query, its Settled Topics come after the
  rows of every other Source. With a query, they rank by their match among the
  open Topics. Only a Local App Window with Topics on has them.
- `sessions`: one row per running Session, including Topic members in either
  Sidebar mode, then [Session Paths](#session-paths) whose exact launch names are not
  running. ↩ selects that Session or launches that exact name. ⌘↩ starts another
  Session in the row's Topic or No Topic scope, with `+2`, `+3`, etc. before its
  Topic suffix. With no query, other running Sessions rank by visits/activity,
  the current Session is last among running rows, then unopened paths follow.
- `windows`, shown with nothing typed only when theirs is the only Source button on.
- `agents`: those that need you (blocked, failed or unread), then working ones,
  then the rest.
- `commands`: Commands such as New Topic…, New Muxify Window, Reload Config
  and Browser commands. A Command acts on no result. The palette lists only the
  Commands that apply now. When it hides one Command of a pair, such as Bench
  and Unbench or Show Bench and Hide Bench, the other one also matches the
  hidden one's title: on a Benched Topic, `bench` finds Unbench first.

They aren't a hard limit: every palette has a Source button for each source, its own
first and on, and ⌘1–⌘5 or a click turn any Source button on or off. The last
Source button that is on stays on. A palette's `keybinding` takes one trigger or a list and
follows the [keybindings](keybindings.md) rules: it is removed from other
actions' defaults, and when two claim the same trigger the first in the file
keeps it. Each palette is also in the View menu. Its own keybinding closes a
palette; another palette's keybinding switches to that one and keeps what you
typed.

While more than one Environment is shown, `topics` and `sessions` list the Topics,
the Sessions and the folders of all of them. A Host's row has the Host's name in a
small block after its title, and you can search for that name. `windows`, `agents` and `commands` stay
with the Environment of the Location. The machine buttons under the field (⌥1–⌥9)
mark the machine of the highlighted row. On a Topic, a Session, a Window, an Agent or
a Command they are locked. On a folder, you can select each machine where ↩ can start
its Session, and one that is not connected or still reads its folders. Your choice
stays until the palette closes. A folder name shows once: on the selected machine when
it has the folder and does not run its Session, else on the first connected machine
that has it so ([ADR 0155](adr/0155-the-machine-buttons-follow-the-highlighted-row.md)).
A row of another machine can only go there, or try to connect again
([ADR 0151](adr/0151-go-to-lists-every-shown-environment.md)).

Results stay in sections, one or more for each source. With `order: ranked` on
a palette, they show in one list without headers, and a query ranks the rows of
every source together. Words match in any order, fzf style, on the name, a type word (`topic`, `dormant`,
`settled`, `session`, `worktree`, `window`), the details under the
name, and the matched letters are marked. A word
must match at least 55% as well as it matches itself, so its letters spread
over a long path do not match. A word of one letter matches anywhere. A word
that starts after a space, `/` or `-` earns the same bonus, as in fzf's history
scheme, so a Topic title does not beat a Session name only for its spaces. With
nothing typed, Topics and Sessions put the current live row last among live rows,
before entries with nothing running. Other live rows are most recently visited first.
Typed queries use fuzzy match quality, without pushing the current row down.
An equal match follows the palette's `tiebreak` rules, in order. The first
rule that differs decides:

- `open`: a row that is not a Settled Topic first.
- `running`: a row with something running first, not a Dormant or Empty Topic or
  a Session Path with no Session.
- `visit`: the most recently visited first. For a Command, the most recently
  run first, as the `command_runs` table of this Mac's `muxify.db` keeps it.
- `activity`: the most recent tmux activity first.
- `length`: the shorter name first, as fzf's default `--tiebreak=length`.
  Commands skip it and keep their Config order.

A rule that is not listed does not count, and the Source order decides last.
The time of each visit is in the `visits` table of `muxify.db` on the machine
that has the Session. The Host CLI reads and writes the same table: `muxify
session-paths [--query <text>]` lists that machine's Session Paths and Worktrees
with the `tiebreak` of the palette named `Go to…`, and `muxify session-paths
visit <dir>` records a visit for a Session that the phone opened
([ADR 0092](adr/0092-the-visit-log-lives-in-the-state-database-and-the-host-cli-ranks-session-paths-as-go-to-does.md)).
`muxify go-to [--query <text>] [--current-session <name>]` lists that machine's
whole Go to… list: the `topics` and `sessions` Sources of the palette named
`Go to…`, with its `show`, `tiebreak` and `order`. It does not list the
`windows`, `agents` and `commands` Sources. `muxify go-to visit <session>`
records a visit to a Session, its Topic and its Session Path
([ADR 0105](adr/0105-the-host-answers-the-whole-go-to-list.md)).
The default is `[open, length, running, visit, activity]`. To rank everything in
one list and prefer the row you used last:

```yaml
command_palettes:
  - name: Go to…
    keybinding: cmd+p
    sources: [topics, sessions]
    order: ranked
    tiebreak: [open, visit, length]
```

`show` gives the kinds of rows that a palette lists. Without `show`, the
palette lists every kind. The [row kinds](#row-kinds) are the words of `show`. A
word that is not a row kind, or an empty list, is a problem, and the palette is
not added. `show` does not change which sources a palette searches: a kind
that the selected sources do not have shows no rows.

To list No Topic Sessions in Go to… but not the Sessions of open Topics:

```yaml
command_palettes:
  - name: Go to…
    keybinding: cmd+p
    sources: [topics, sessions]
    show: [topic, settled, session, session-path, worktree]
```

When a Session runs with the launch name of a Session Path, the palette lists
the Session and not the path. When `show` leaves out the kind of that Session,
the palette lists the path again.

### Row kinds

| Kind | Row |
| --- | --- |
| `topic` | An open Topic |
| `settled` | A Settled Topic |
| `session` | A running Session in no open Topic: a No Topic Session, or a Session of a Settled Topic |
| `topic-session` | A running Session in an open Topic |
| `session-path` | A Session Path, or a checkout inside the folder of a bare repository, with no running Session |
| `worktree` | A Worktree outside the folder of its Session Path, with no running Session |
| `muxify-worktree` | A [Muxify Worktree](#muxify-worktrees), in Remove Worktree |
| `window` | A Window |
| `agent` | An Agent |
| `command` | A Command, or a choice in an Action |

A Window with an Agent is left out while the Agents Source button is on. ⎋ closes the
palette without a change. In an Action, ⌫ in an empty field goes back one step.
A step that kills a process needs ⌘↩ to confirm. The keys inside a palette are
[configurable](keybindings.md#command-palette-keybindings).

| Action | Topic | Session | Window | Agent | Session Path or Worktree |
| --- | --- | --- | --- | --- | --- |
| Jump to (↩) | Go to its Window, Reopen it when Dormant, or show its Reopen choice when Settled | Switch to it | Select it | Select its Window and Pane | Create the Session there, then switch |
| New Session (⌘↩) | — | — | — | — | Start another Session there, then switch |
| Copy Path (⌘C) | — | Its start folder | The active Pane's folder | The Pane's folder | The folder |
| Copy tmux Target (⌘⇧C) | — | Session name | `session:index` | Pane ID | — |
| Paste Path (⌃Y) | — | Its start folder | The Pane's folder | The Pane's folder | The folder |

⌘K opens these actions in a menu by the highlighted row.

## Pick lists

An Action that asks you to choose a row, such as Add a Session, shows a pick
list. `pick_lists` gives a pick list the `show` and `tiebreak` keys of a
[Command Palette](#command-palettes). Each entry has the name of a pick list:

```yaml
pick_lists:
  add_session:
    show: [session-path]    # no running Sessions and no Worktrees
    tiebreak: [visit, length]
```

| Pick list | Action | Kinds for `show` |
| --- | --- | --- |
| `add_session` | Add a Session, also after New Topic | `session`, `topic-session`, `session-path`, `worktree` |
| `move` | Move to…, the Topic step | `topic` |
| `move_session` | Move to…, the step that chooses a Session | `session`, `topic-session` |
| `worktree_start` | Add a Session › New Worktree from, and New Worktree's start | `command` |
| `new_worktree` | New Worktree, the checkout it starts from | `session-path`, `worktree` |
| `remove_worktree` | Remove Worktree | `muxify-worktree` |
| `start_session` | [Start a Session](#start-a-session), when tmux has no Session of yours | `session-path`, `worktree` |
| `new_folder` | The folder where New Folder makes the typed name, from Add a Session or Start a Session… | `session-path` |

A pick list without an entry lists every kind, with the default `tiebreak`. The
rows that a pick list always shows, such as New Topic in Move to… or the home
folder in Start a Session, ignore `show`.
These problems apply to one entry: a name that is not in the table, a key other
than `show` and `tiebreak`, an empty `show`, or a kind that the pick list does
not have. Muxify shows the problem, and that pick list keeps every kind and the
default `tiebreak`.

## Muxify Worktrees

A Muxify Worktree is a Worktree that Muxify made and remembers, in a Topic or not
([ADR 0062](adr/0062-a-muxify-worktree-can-exist-without-a-topic.md)). Add a Session
with New Worktree makes one for a Topic. **New Worktree…** in the Commands palette, or
`muxify worktree create <name>`, makes one with a No Topic Session `<repository>/<name>`
in it: choose the checkout to start from, type the name, then choose the start. HEAD
makes the branch `<name>`, or checks it out when it exists; a ref makes it there; a
branch row checks out that branch. **Remove Worktree…** lists the Muxify Worktrees of
every shown machine; `muxify worktree remove` removes one of its own machine. ↩ removes one that no
Session uses; ⌘↩ also stops the Sessions that use it. The Force row removes it with
changes, or after a failed preDelete hook. The branch always stays, and a Topic
keeps its Sessions in the removed Worktree, so that Reopen makes the Worktree
again. Both Actions work in a Remote
Environment too, where git runs on its machine. `muxify worktree list` lists them.

New Worktrees go in `<root>/<repository>/<name>`:

```yaml
worktrees:
  root_path: ~/worktrees    # default: $XDG_STATE_HOME/muxify/worktrees
  recreate_on_reopen: true  # default
```

`root_path` is absolute or starts with `~/`, the home of the Environment's machine.
Muxify removes only a Worktree it remembers, so a Worktree that it did not make
stays, also inside `root_path`. It remembers each one in a row of the `worktrees` table
of its state database on this Mac, `$XDG_STATE_HOME/muxify/muxify.db`, which also
holds the records of the Worktrees on its Remote Environments. An older Muxify kept one `worktrees/<id>.json` file per Worktree; the
first run after the update imports each file and renames it `<id>.json.migrated`.
The Worktrees' folders stay where they are.

Reopen and Start Fresh make a Worktree again when a Session's folder is gone, for
example after Remove Worktree: they check out the Session's branch at its
`worktree_path`, write a new record and link the Session to it. A branch that is gone
starts again at the Session's base commit. When something else is in the folder, they
use the next free folder, `<path>-2`, `<path>-3` and so on, and move the Session's
folders with it. They stop before any change when git has the branch checked out in
another folder, or when the base commit is gone. `recreate_on_reopen` is the consent
for this change to your repository where no page asks you first. In the app, a Reopen
that needs a Worktree again always shows the Reopen page first, and a click there is the
consent. `true` (the default) lets `muxify topic reopen`, Reopen at launch and a Host's
other clients make the Worktree again, and they name each Worktree that was made.
`false` makes them refuse. `--recreate-worktrees` of `muxify topic reopen` and `muxify
topic start-fresh` gives the consent for that one request. Reopen at launch (`topics.reopen_at_launch`) skips a
Topic that needs a Worktree again, and the Topic stays Dormant. With `true`, it writes
one Diagnostics line for each Worktree it made.

A project sets up its new Worktrees in `.worktree.json`, in the checkout the Worktree
starts from or in the main working tree. `muxify worktree init` writes one to the top
folder of the checkout you are in, with every key and a commented example of each; it
leaves a file that is already there as it is. It is JSON with comments and trailing commas:

```jsonc
{
  "worktreePath": "~/trees/app",   // replaces <root>/<repository>
  "sync": {
    "copyFiles": [".envrc", "docker-compose.override.yml"],
    "symlinkDirs": ["node_modules"],
    "exclude": []
  },
  "hooks": {
    "postCreate": ["direnv allow", "docker compose up -d db"],
    "preDelete": ["docker compose down -v --remove-orphans"]
  }
}
```

`copyFiles` are copied and `symlinkDirs` linked from that checkout; a missing one is
skipped. A file that git does not ignore makes the Worktree unclean, so Remove
Worktree then needs Force. `postCreate` runs in the first Window of the new Session,
each hook in `bash -lc`, and stops at the first that fails. `preDelete` runs before
the removal, and a failed hook keeps the Worktree. Hooks get `MUXIFY_WORKTREE_PATH`,
`MUXIFY_WORKTREE_NAME`, `MUXIFY_WORKTREE_BRANCH` and `MUXIFY_REPOSITORY_PATH`. A file
that is not valid stops the Action before it changes anything.

## A Remote Environment's own Config

A Remote Environment's App Window uses the Config on that machine
(`~/.config/muxify/config.yaml`, or under its `$XDG_CONFIG_HOME`) when there is
one, as if Muxify ran there: its Session Paths, palettes, keybindings and `ui`.
Its `ghostty`, `browser`, `diagnostics`, `update` and `remote_environments` sections are
ignored, because they describe this Mac's app. Without a remote Config, the local Config applies, and
its Session Paths are looked for on the remote. Topics stay on this Mac. The menu shows the focused App
Window's keybindings.

Muxify reads the remote file when it connects, on **Reload Config** (⌘⇧,), and
each time a palette opens; it doesn't watch it. A syntax error keeps the last
good remote Config, and its problems show in that App Window with the host in
front of the path. [Open Config](#the-config-of-each-machine) opens the remote file in the remote's
`$VISUAL` or `$EDITOR` in a new tmux Window.

A remote Config can name [Config Overrides](#config-overrides) too. They are
files on that machine: `~/` is the remote home, and a relative path starts at the
remote Config's folder. Muxify reads them over the same SSH connection each time
it reads the remote Config, and doesn't watch them. A missing one is skipped,
and a syntax error in one keeps the last good remote Config.

## Browser and keybindings

The top-right header toggles the Sidebar, the Git
View, the Terminal and the Browser. ⌘J toggles the current Window's Terminal and
⌘B its Browser; the toggle of the only side shown does nothing. Maximize (⇧⌘↩)
shows the side that has Focus alone, with the Sidebar hidden. Press it again to
Restore the Window. ⌘⇧J and ⌘⇧B move Focus to the Terminal or the Browser and
show that side if it is hidden. Each Window remembers its Browser Tabs, its
toggles and its Maximize state.
Browser-opening requests (`muxify browser open …`, terminal Cmd-click links)
reveal its Browser.

Close Other Tabs closes every Tab of the Window but the active one. Close Tabs…
lists the Tabs of the Active Topic, by Window, with a box on each: check Tabs with
Space, ⇥ or a click, and close them with ↩. Both are in the Command Palette and in
the Browser menu, and have no shortcut. Reopen Closed Tab brings back all the Tabs
that one of them closed in the Window.

[Vim Keys](keybindings.md#vim-keys) scroll a Browser page with h, j, k, l, d,
u, gg and G, and go back and forward with H and L. They are on by default. To turn them off:

```yaml
browser:
  vim_keys: false
```

The change applies to the pages that are open and to the pages that load later.

Browser History records the pages that you load in the Tabs of every Window, so
that the address field suggests them as you type. It is on by default. To turn
it off:

```yaml
browser:
  history: false
```

Muxify keeps Browser History on this Mac, in its state database,
`$XDG_STATE_HOME/muxify/muxify.db`. Two Muxify apps that run at once, such as a
dev build beside the release app, each add their pages to it. It does not record
a page that a Browser command loads, a reload, or a URL whose query or fragment
has a key such as `token`, `code` or `password`. While it is off, Muxify does not
record pages, does not read Browser History, and the address field shows no
Suggestions. On its first launch after the update, Muxify imports the
`browser-history.json` of an older Muxify and renames it to
`browser-history.json.migrated`.

The Command **Clear Browser History…** asks for a time: Last hour, Last 6 hours,
Last day, Last 3 days, Last 7 days, or All time. The row that you choose clears
at once. Browser History then forgets each visit in that time, and a page with
no visit left. All time removes every page. Esc changes nothing.

Configurable [Keybindings](keybindings.md) work throughout the app, including in
Browser pages. The guide lists all actions, defaults, built-in shortcuts and a
complete Config example.

Numbered card and Tab shortcuts show key-only [Hints](keybindings.md#hints) at rest.
Window rows can show them too. A modifier hold shows full triggers.
Hints use the resolved keybindings of the Active Environment's Config, including remaps and disabled actions.

### Check whether a program runs from Muxify

When the Muxify CLI is installed, run `muxify browser available` when the program starts.
It prints `local` or `remote` when Muxify shows the Pane's tmux server, and `no` when it does not.
It exits 0 for `local` or `remote`, and 1 for `no`. When it cannot read tmux, for
example because a sandbox blocks the tmux socket, it prints tmux's reason on stderr
and exits 2. The command uses the same check as the script below and does not start Muxify.

On a machine without the CLI, run this `/bin/sh` check when the program starts. It
needs only `tmux` and shell builtins. It looks for a Muxify Client that is attached to
the server now. It does not matter which Session that Client shows, because Muxify
shows every Window of the server and opens `@muxify_open` on any of them.

```sh
muxify_environment() (
    [ -n "${TMUX_PANE:-}" ] || { printf '%s\n' no; return 1; }
    clients=$(tmux list-clients -F '#{client_control_mode} #{client_pid} #{client_name}') || return 2
    options=$(tmux show-options -s) || return 2
    attached() {
        while read -r control pid name; do
            [ "$control" = "$1" ] && [ "$pid" = "$2" ] && [ "$name" = "$3" ] && return 0
        done <<EOF
$clients
EOF
        return 1
    }
    separator='␟'
    answer=no
    while read -r option rest; do
        case "$option" in
            @muxify_client_*) ;;
            *) continue ;;
        esac
        marker=$(tmux show-options -sqv "$option") || return 2
        control=0
        case "$marker" in
            *"$separator"control) control=1 marker=${marker%"$separator"*} ;;
        esac
        pid=${marker%%"$separator"*}
        name=${marker#*"$separator"}
        name=${name%%"$separator"*}
        attached "$control" "$pid" "$name" || continue
        case "${marker##*"$separator"}" in
            local) answer=local ;;
            remote) [ "$answer" = local ] || answer=remote ;;
        esac
    done <<EOF
$options
EOF
    printf '%s\n' "$answer"
    [ "$answer" != no ]
)
muxify_environment
```

Each Muxify Client has a server option named `@muxify_client_<nonce>`. Its value
has five `␟`-separated fields: Client PID, Client name (its TTY), home directory,
host name, and `local` or `remote`. With `ui.native_panes` a sixth field,
`control`, says that the Client is a control client, which has no TTY. Muxify removes its option when the Client detaches. A stale
option from a crash cannot match a Client that is no longer attached.

When a local and a remote Muxify both show the server, the answer is `local`. The
answer is true at the time of the check. Muxify can quit or attach later.

For `local` and `remote`, a program can use `muxify browser open <url>`. A page
served on a remote machine needs an address that the Mac can reach, such as its
Tailscale address. For `no`, use the program's normal browser behavior.

### Drive the Browser from an Agent

When `muxify browser available` prints `local`, an Agent in a Pane can drive the
Browser of its own tmux Window with Browser commands, one step for each command:

```sh
muxify browser open --json http://localhost:3000   # {"id":"T","url":"…","title":"…"}
muxify browser snapshot --tab T                    # the page as a tree, with a Ref such as e3 on each element
muxify browser fill --tab T e3 'ada@example.com'
muxify browser click --tab T e4
muxify browser wait --tab T --text 'Welcome'
muxify browser eval --tab T 'document.title'       # prints the result as JSON
muxify browser screenshot --tab T --out page.png   # prints the path of the PNG
muxify browser open --tab T http://localhost:3000/settings
muxify browser close --tab T                       # Reopen Closed Tab brings it back
```

`--tab <id>` names a Tab of the Window. A command without `--tab` acts on the
Window's active Tab, the one that the Browser shows, so it follows the Tab that
you select. `muxify browser tabs` lists the Tabs of the Window, their ids, and
which one is active. While no Muxify shows the tmux server, `tabs`, `open` and
`close` read and change the Tabs that the Window stores, and Muxify Mobile and the
next App Window show them. The other commands need a page, so they fail.
`open <url>` opens a new Tab, or goes to a Tab that shows
the URL already. `open --tab <id> <url>` loads the URL in that Tab. A Ref stays
valid until the Tab loads a new document. Run `snapshot` again after a
navigation. When the page shows nothing yet, `snapshot` fails and tells you to run
`wait --load`.

A page has loaded when it is complete and has not gone to another page for 400
ms, so a page that goes on to another page with JavaScript after its load counts
as the next page. `open`, `click` and `press` return when the page has loaded, or
after 10 seconds. While a command runs on a Tab, a `target=_blank` link or
`window.open` of that Tab loads in the same Tab. `wait` waits for one of
`--load`, `--text <text>` or `--selector <css>`, for 10 seconds or for
`--timeout <seconds>`. `press <key> [<ref>]` sends a key, such as
`Enter` or `a`, to the Ref or to the element that has the page's focus. `eval`
runs in the page, so it sees the page's own variables, and it can use `await`.
Write an expression, or statements with `return`.

The commands do not take the focus. A Tab that opens in a Window that you do not
see stays there until you go to that Window. `click`, `fill` and `press` send DOM
events, so a page that accepts only trusted input ignores them. They see only the
main frame of the page, not its iframes.

Muxify serves the commands on a Unix socket next to the tmux server's socket, and
writes its path into the server option `@muxify_browser_socket`. Only the Local
Environment has the socket.

`muxify extensions install` also installs the skill `muxify` for Claude Code and
Codex. When `muxify browser available` exits 0, it tells the Agent to use these
commands for browser work, and teaches the Topic, Window and Agent commands.

## Diagnostics

Diagnostics logs what helps explain a freeze, a crash or too much CPU to
`~/Library/Logs/Muxify/`, one file a day, kept for 7 days. It is on by default.
These are the defaults:

```yaml
diagnostics:
  enabled: true
  # The display-link probe: a line for each AppKit animation.
  display_links: false
  # Keep the last minutes of each native Pane in memory, for Save Pane Recording.
  record_panes: false
```

With `record_panes: true`, the Command **Save Pane Recording** saves what the
active Pane got and showed, to find out why a Pane draws wrong text. A saved
recording holds all that the Pane showed, which can include secrets.

`enabled: false` turns it off. It applies when you save the Config, with no
restart.
[Diagnostics](development.md#diagnostics) lists what the log holds and how to
read it.

## Updates

Muxify checks for a newer build at launch and every 24 hours, and shows it on
the Update Button in the header. A background check never opens the Update
Popover or takes Focus, and shows nothing when it finds nothing or fails; the
Diagnostics log has its result. **Check for Updates…**, in the app menu and in
Commands, works whatever `check` says. These are the defaults:

```yaml
update:
  check: true
  # stable offers Releases; tip offers every Tip Build, a build of each commit
  # on master.
  channel: stable
```

`check: false` stops the background checks. Both keys apply when you save the
Config or run **Reload Config**, with no restart, and a changed `channel` checks
at once. Moving from `tip` to `stable` keeps the Tip Build you have until a
Release has a higher build number: Muxify never offers an older build.

## Hints

All keys are optional. These are the defaults:

```yaml
hints:
  hold_delay: 0.35
  cards: { always: true, hold: true }
  windows: { always: false, hold: true }
  tabs: { always: true, hold: true }
  terminal: { hold: true }
```

`hold_delay` is a finite, nonnegative number of seconds. `0` shows hold Hints at once.
`false` disables hold Hints everywhere. `always` controls key-only Hints at rest.
`hold` controls full trigger Hints while a modifier is held alone.
The Terminal has no rest Hint and accepts only `hold`.

Changes apply live and use the Active Environment's Config.
With both switches off, an item has no Hint. Its shortcuts still work.
Cards use the leading title gutter. Window rows reserve a leading slot when `always` is true.
Tabs use the globe slot, except when a loading spinner is visible.
See [Hints and shortcut positions](keybindings.md#hints) for key remaps and hold behavior.

## Sidebar

`sidebar.board` and `sidebar.sessions` enable the two Sidebar views, the Board and the Sessions. Both default to `true`.
`muxify environment show --json` reports both as `"sidebar":{"topics":true,"sessions":true}`, 
with the defaults when a key is absent. There, `topics` is the Board.
Muxify Mobile reads it to show the same tabs as the Mac.
`sidebar.topics` is the old name of `sidebar.board`. Muxify still reads it, and the Config problems banner shows
"sidebar.topics is now sidebar.board: rename the key". A mapping by view, such as `sidebar.agents`, still reads an old
`topics` key the same way, with the problem "sidebar.agents.topics is now sidebar.agents.board: rename the key".
`sidebar.panes` shows or hides Pane rows. Leave it out to use **View > Show Panes**.
`sidebar.agents` shows or hides the Agents section. Leave it out to use **View > Show Agents**.
A configured value disables the corresponding View menu choice.

`sidebar.agents_scope` selects which Agents appear. It defaults to `active`.

| Value | Agents shown |
| --- | --- |
| `active` | The Active Topic in the Board view, or the selected Window's Session in Sessions mode. |
| `window` | The selected Window, in either mode. |
| `all` | Every Agent. |

Without a selected Window, `active` and `window` show every Agent.
With `all`, the Agents of Benched Topics show their marks too.
`agents` and `agents_scope` accept one value for both modes, or a mapping with `board` and `sessions` values.

```yaml
sidebar:
  panes: true
  agents:
    board: true
    sessions: false
  agents_scope:
    board: window
    sessions: all
```

### Use the Sidebar rail

Select **View > Use Sidebar Rail** to give the Terminal more room. Muxify
remembers the choice for each Sidebar mode, so the Board can use the rail
while Sessions keeps the full Sidebar. Both start with the full Sidebar.
Select it again to restore the full Sidebar at its previous width.

With the rail on the Board, the header shows the whole title of the Active Topic. When the header is too narrow,
the Windows fold into a menu first, and the title is cut in the middle only when it and the menu do not fit.

Rest the pointer on the rail for a quarter of a second to open the Sidebar
peek over the Terminal. The peek scrolls only when the card under the pointer
is out of view, and only as far as it needs to show that card at the bottom
or at the top. Its border turns dashed, and the dashes disappear when you leave the cell or scroll.
A card that the pointer is on has a dashed border too. The current card keeps its solid border,
and while the pointer is on another card, the current card has no coloured border, so only one card has it.

On the rail, in the Board or in Sessions, tap Control and press it again, keeping it down, to look. The
second press opens the peek at once. Press a number
to jump to a card. The peek scrolls only when the new card is out of view. Release Control to close the peek. While the peek is open, press N and P with Control still down to step to the next and previous card (`peek_next_card` and `peek_prev_card`), and B to show or hide the Bench (`peek_toggle_bench`). While the Bench shows, N and P step through the Benched cards too. A key bound to `select_next_topic` or `select_prev_topic` that has modifiers goes to the card at once and opens the same peek, which stays open while you hold those modifiers. If you change the
card bindings, use the exact modifiers of a card binding instead. This
works even with `hints.hold_delay: false`.

A tap is a press of the modifier alone, with no key, other modifier or click, and
it ends within `tap` milliseconds. The second press must start within `gap`
milliseconds after the tap ends. A longer press, such as a finger that rests on
Control, opens nothing. A press of Control with a key that macOS uses itself,
such as ⌃→ for Spaces, is no tap either. `false` turns the double tap off. It
defaults to 200 and 250, apart from `hints.hold_delay`. Make them shorter if
the peek opens while you use Control with other keys. If macOS uses Press Control Key Twice for
Dictation, turn that shortcut off in System Settings.

```yaml
sidebar:
  peek_double_tap:
    tap: 200
    gap: 250
```

The peek of a step key, or of a card key such as ⌃3, shows only after you
hold the modifiers for `peek_hold_delay` seconds. A quick step switches with no
peek. A second step, card or peek key in the same hold shows the peek at once.
In Sessions mode the rail changes to the Board only when the peek shows. While
the peek waits, Escape goes on to the Terminal. The double tap shows the peek
at once. The default is 0.3. `0` shows the peek on the first key.

```yaml
sidebar:
  peek_hold_delay: 0.3
```

To keep the peek open, select **View > Peek Sidebar** or bind
`peek_sidebar`. Show Bench also pins the peek. Press Escape to close it.
The Board scrolls as one list in the peek. Each peek starts with the Bench
hidden except for the card of a Benched Location. In Sessions the peek that Control or a step key opens shows the Board, with `sidebar.board` on, and ⌃1 … ⌃9 go to its cards until it closes. Closing the peek leaves
the full Sidebar's Bench setting unchanged.

With `ui.status_line.enabled` set to `true`, the Board shows the Active
Topic and its Windows in the header. Select the Topic title to open the
peek. Select a Window to go to it. The number after ◫ gives the Pane count.
The ⤢ symbol means that a Pane is Zoomed.

### Switching the Board and Sessions

Switch views with the Board and Sessions buttons or a two-finger horizontal swipe
anywhere over the Sidebar, also over Agents. A swipe over the terminal or the
browser scrolls there and does not switch views. ⌥⌘T
([`toggle_sidebar_mode`](keybindings.md#configurable-actions)), the **Switch to
Sessions** / **Switch to Board** Command and the View menu item of the same
name switch views too, as the other button does. While the Sidebar is hidden,
they show it in the other view. While only one view can show, because
`sidebar.board` or `sidebar.sessions` is `false` or the App Window is on a
Remote Environment, Commands does not offer the switch, the View menu item is
disabled, and the key shows an Explanation Pill that says why. View > Show
Sessions still shows or hides the Sessions section.

`sidebar.animate_switching` defaults to `true`. Set it to `false`
to switch instantly, without the sliding preview, spring, scale or fade. Buttons
and swipes still work, and both lists keep their scroll positions and opened cards.
Changes apply live. macOS Reduce Motion also disables these animations.

```yaml
sidebar:
  animate_switching: false
```

### Card titles

A long Topic or Session card title wraps onto as many lines as it needs, so it always shows whole.
`sidebar.titles.wrap: false` keeps each card title on one line and cuts a long one with `…` at the card's edge.
It defaults to `true`. The cut follows the Sidebar's width, which a Format's `#{=N:…}` cannot see.

```yaml
sidebar:
  titles:
    wrap: false
```


### Card rows

An open Topic or Session card lists its first five Window and Pane rows, then
"N more…", which lists the rest when you press it. A card also lists them all
when the selected Window would be among the hidden rows. `sidebar.card_rows`
sets how many rows a card lists before "N more…": a whole number of 1 or more,
or `all` to list every row and never show "N more…". It defaults to `5`.
Changes apply live. Any other value uses the default and appears in the Config
problems banner.

```yaml
sidebar:
  card_rows: all
```

### Window tooltips

`sidebar.window_tooltips` controls the hover label on Window rows in both Sessions
mode and the Board view, including remembered Windows in Settled Topics.

- `off`: never show the label.
- `truncated`: show it only when the row's formatted title is cut off.
- `always` (default): show it whenever the pointer rests on the row.

The label shows the Window's location and, when cut off, its full title. Changes
apply on Config reload, including to a label that is already open.

```yaml
sidebar:
  window_tooltips: truncated
```

### Session cards

`sidebar.session_cards` sets which Session cards stay open when the
Location moves to another Session. It acts on the Session cards of
Sessions mode and on the No Topic and Board Session cards of the Board view, which
share one list of open cards. Topic cards are not affected: a new Active Topic
always opens alone.

- `any` (default): the Location's card opens, and every card the user opened stays open.
- `one`: the Location's card opens alone. A card opened by hand stays open until
  the Location next moves to another Session.

```yaml
sidebar:
  session_cards: one
```

### Formats

`sidebar.formats` sets the title and Summary of Topic cards, Session cards, Window rows, Pane rows, and Agent rows.
Each `title` or `summary` accepts a string, or a mapping with `board` and `sessions` values.
An empty Summary hides its line. An empty title uses the default title.
Card Summaries appear only when the card is closed.
Session headings within Topics, Settled Topic rows, and Command Palette rows keep their existing text.
A Window, Pane or Agent row's hover label shows the formatted title, in the row's font, when the row cuts it off.
The line under it keeps its existing text.
With `agents_scope: window`, the Agents section header uses the formatted Window title.

```yaml
sidebar:
  formats:
    topic:
      summary: '#{S:#{session_base_name}#{?branch, ⎇ #{branch},}#{?loop_last_flag,, · }}'
    session:
      summary: '#{window_count}w #{pane_count}p'
    window:
      title: '#{window_index}:#{window_title}'
      summary:
        board: '#{?agent_kind,#{agent_kind} · #{agent_status},#{b:pane_current_path}}'
        sessions: ''
    pane:
      summary: '#{pane_current_command}'
    agent:
      title:
        board: '#{?topic_title,#{topic_title},#{window_name}}'
        sessions: '#{window_name}'
      summary: '#{agent_kind} · #{agent_status}'
```

Title and Summary Formats produce plain text. Window `left` and `right` Formats can also produce icons.
Muxify parses each configured Format once, when it reads the Config.
Bad syntax or an unknown variable produces a Config problem with its line number. Only that Format uses its default.
`#[` is reserved for future styles and is a Config problem. Use `##[` for literal text.

Window `left` replaces the app icon. Window `right` replaces the Tab and Pane badges.
Each accepts one Format string or separate `board` and `sessions` values.
An omitted value or `null` keeps the built-in part. An empty string, or an expansion with no output, hides the part.
A custom right part does not change the bell indicator.

```yaml
sidebar:
  formats:
    window:
      left: '#{current_app_icon}'
      right:
        board: '#{symbol:globe} #{tab_count}  #{symbol:rectangle.split.2x1} #{window_panes}'
        sessions: '🌐 #{tab_count}'
```

`#{current_app_icon}` draws the Window's app icon. This remains the row's Window icon inside a loop.
`#{symbol:name}` draws a macOS SF Symbol, such as `globe` or `rectangle.split.2x1`.
The symbol name must be literal and available on the Mac that reads the Config.
An unavailable symbol produces a Config problem for that part and mode. Other valid parts still apply.
Emoji are literal text. Spaces in a Format separate text and icons.

Icons are allowed only in Window `left` and `right` output, including conditional result branches and loop bodies.
Conditions, comparisons, truncation, and basename operations accept text only. An icon anywhere in those operands is a Config problem.
Expanded variable values remain text, even when they contain icon syntax.
Title and Summary Formats reject icon expressions. The Sidebar still sets their font, size and color: the size from the [Interface font size](#interface-font-size), the font from `ui.sidebar.font_family`.
The built-in right part shows a Tab badge only when Tabs exist. It shows a Pane badge for every Window in the Board view, and for multiple Panes in Sessions mode. While one Pane of the Window is Zoomed, the Pane badge is accent-colored on an accent capsule.

| Expression | Result |
| --- | --- |
| `#{name}` | A variable's value. |
| `#{?condition,yes,no}` | `yes` when the condition is neither empty nor `0`; otherwise `no`. A bare condition is a variable name. |
| `#{==:a,b}`, `#{!=:a,b}` | `1` or `0`. Each operand is literal text with optional nested expressions. |
| `#{=N:name}`, `#{=-N:name}` | The first or last N characters of the variable. A nested expression can replace the variable name. |
| `#{b:name}` | The last nonempty part of a path. A nested expression can replace the variable name. |
| `#{S:body}`, `#{W:body}`, `#{P:body}` | Repeat the body for each contained Session, Window, or Pane. |
| `#,`, `##`, `#}` | A literal comma, hash, or closing brace. |

Expressions can nest, up to 64 levels. Both branches of a conditional must be valid.
Inside a loop, `loop_index` starts at `0`. `loop_first_flag` and `loop_last_flag` are `1` on the first and last item.
A nested loop uses its own index and flags. An empty loop produces no text.
A known variable with no value in the current object produces no text.
A loop that the current object does not contain produces no text.

| Object | Variables | Loops |
| --- | --- | --- |
| Topic | `topic_title`, `topic_note`, `topic_pinned_flag`, `topic_dormant_flag`, `session_count`, `window_count`, `pane_count`, `agent_count`, `agents_working`, `agents_unread` | S, W, P |
| Session | `session_name`, `session_base_name`, `branch`, `topic_title`, `window_count`, `pane_count`, `agent_count`, `agents_working`, `agents_unread` | W, P |
| Window | Its Session variables, plus `window_index`, `window_name`, `window_title`, `window_panes`, `window_zoomed_flag`, `pane_current_command`, `pane_current_path`, `tab_count`, `agent_kind`, `agent_status` | P |
| Pane | Its Window and Session variables, plus `pane_index`, `pane_label`, `pane_title`, `pane_current_command`, `pane_current_path`, `pane_active_flag`, `agent_kind`, `agent_status`, `agent_unread_flag`, `agent_group` | None |
| Agent | Its Pane variables, including its own Window, Session, and Topic values | None |

Window Agent counts describe that Window. `agent_kind` and `agent_status` describe its first Agent in Pane order.
Its `pane_current_command` and `pane_current_path` describe the active Pane.
Pane values replace the inherited command, path, branch, Agent kind, and Agent Status.
Agent counts remain those of the Window.
Agent Formats use the Agent's own Pane, even when another Pane is selected.
`agent_group` is the Topic row title, or `No Topic`, in the Board view. It is the Session name in Sessions mode.
It is empty for a Pane without an Agent, or when the Agents section is scoped to one Topic, Session, or Window.
A custom Agent Summary appears whenever its expansion is not empty, including in a scoped section.
Counts include Panes even when Pane rows are hidden. Flags use `1` and `0`.

`session_base_name` is the actual Session name without its managed Topic suffix;
`session_name` is the full tmux name. `branch` comes from the HEAD at the Session or Pane path.
Muxify reads the repository files directly and caches each file read for one refresh. It does not start git.
`branch` is empty on a Remote Environment or a detached HEAD.

`topic_note` is the Topic Note, and it is empty when the Topic has none. Every
card already shows the Note on its own line, so the default Formats do not use
the placeholder.

The default Formats preserve the existing text. Window and Pane Summaries are empty.

| Line | Default Format |
| --- | --- |
| Topic title | `#{topic_title}` |
| Topic Summary | `#{?session_count,#{S:#{session_base_name}#{?loop_last_flag,, · }} · #{window_count} #{?#{==:#{window_count},1},Window,Windows},No Sessions}` |
| Session title | `#{session_name}` |
| Session Summary | `#{window_count} #{?#{==:#{window_count},1},Window,Windows}` |
| Window title | `#{window_title}` |
| Pane title | `#{pane_label}` |
| Agent title | `#{pane_label}` |
| Agent Summary | `#{agent_group}` |
