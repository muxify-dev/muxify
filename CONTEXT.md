# Muxify

A personal macOS front end for tmux with a Sidebar, Terminal and Browser.

## Language

### Environments

**Environment**:
The context whose Sessions, Windows, Panes and Agents Muxify presents. Local is the Environment on the machine running Muxify.
`muxify environment show` lists its Sessions and its Board, and also the No Topic Sessions, in `no_topic`, which have no card on the Mac.
_Avoid_: workspace, project

**Remote Environment**:
An Environment on another machine, presented in the local Muxify app. Its Topics are that machine's own, kept by its Host CLI; the Mac app shows them and keeps no copy. When the Host CLI cannot run there, it shows only Sessions.
_Avoid_: remote Session, SSH session (when you mean the Environment)

**Shown Environment**:
An Environment whose Topic cards the App Window's Board shows. Each App Window has its own Shown Environments: a show switch in its Environment menu shows or hides the Environment in that App Window only. Local can be hidden too, but the last Shown Environment of an App Window stays shown. This Mac keeps the switches of the App Window that was focused last, and the Config does not. With no switch kept, only the Environment that the app opened at launch is shown. The Active Environment is always shown. See ADR-0144 and ADR-0158. While more than one is shown, the cards of all of them are in one Board, sorted by their Sort keys, and each card names its Environment: a Host's card shows the Host's name in a small block after its title, and VoiceOver reads ", on <Environment>" after each card's title. See ADR-0141. Hiding a Shown Environment closes the Terminal the App Window kept for it.
_Avoid_: merged board, multi-host view, attached Environment (when you mean shown)

**Target**:
The Environment where a placing Action puts the new thing. It is Local when the Command Palette opens, also while the Location is on a Host, and the user can pick another Shown Environment in the Action's first step. The pick lasts until the Command Palette closes. In Go to… it is the machine that a folder row prefers: a folder name that several machines have shows once, on the Target when the Target has the folder and does not list its Session. The machine buttons mark the machine of the highlighted row, and only a folder row or an empty list lets the user pick another one. See ADR-0150, ADR-0151 and ADR-0155.
_Avoid_: destination, default machine, Active Environment (when you mean where the new thing goes)

**Placing Action**:
An Action that makes a new thing on the Target: New Topic… and New Worktree…. After the Action, the App Window visits the Target. New Session in This Folder is not one, because it starts beside the selected Window. See ADR-0150.
_Avoid_: create Action, remote Action

**Order hold**:
While more than one Environment is shown, the one Board keeps the order of the other Shown Environments while the user holds the modifiers of the card keys, while the Sidebar peek is open, and while a drag runs. A Host's order change then waits until they end: a card that comes, leaves or moves on a Host would shift the Hints and the cards under the user's eyes. A card's name, note and marks apply at once, and so does a change that the user makes on this Mac. See ADR-0141.
_Avoid_: freeze, pause updates

**One list of Sessions**:
While more than one Environment is shown, the Sidebar's Sessions mode lists the Sessions of every Shown Environment in one list, by activity: the Session with the latest input first, and on a tie, Local, then the Environment menu's order, then the name. The order is set when the list comes on screen (a switch to Sessions mode, or a return to Muxify) and stays while it is on screen: a new Session goes at the end, a Session that ends leaves, and the Sessions of an Environment that comes late go in by activity. Each Session names its Environment as a card does. A Session of another Environment is a closed card: a press, its Hint or its card key goes to that Session in the same App Window, as for a card (ADR-0142). See ADR-0143. With one Environment shown, Sessions mode lists its Sessions in tmux's order, as before.
_Avoid_: merged sessions, frozen order (say the order stays)

**Host state**:
A Shown Environment can be connecting, live, reconnecting, refused, unreachable or Sessions-only. While the Board shows several Environments, the header names the Active Environment, counts the others, such as "Hetzner +2", and counts those that are not live. An initial connection counts after 0.5 s. A broken link has 10 s to recover quietly, unless you act. The cards then dim and their menu offers Try now. The Environment menu shows each Host state and a repair action for a refusal. A Sessions-only Host has no cards. See ADR-0141 and ADR-0142.
_Avoid_: connection status, online/offline

**Host**:
The machine of a Remote Environment. The Mac is never a Host of its own Local Environment.
_Avoid_: remote, server, box, host (for the Mac)

**Host CLI**:
The `muxify` on a Remote Environment's machine, which Muxify installs and keeps up to date in `~/.local/bin`. The Mac app, the phone and the Agents on that machine use it, and it keeps that machine's Topics.
_Avoid_: remote helper, agent binary, remote CLI

**Request**:
One Host CLI write that its caller names with a **Request id**, a UUID, as `muxify --request <uuid> <verb> …` or as the `request` of a Host Server request. The Host applies it one time: a second send with the same id, verb and arguments gives the first answer and changes nothing. A verb that changes nothing refuses the option. A `say` to an Agent takes a Request id too, when the client declares `say-request`: a second send gives the first answer and the Agent hears the text once (ADR 0145).
_Avoid_: idempotency key, transaction, operation id

**Request ledger**:
The Host's record of the Requests of the last 24 hours, in the state database. A Request is _started_ when it changed the Topic records, and _done_ when it has its answer. A second send of a started Request runs again only when its verb gives the same end state; else it fails as in doubt.
_Avoid_: outbox, request log, dedupe table

**Host Server**:
The Host CLI serving one Remote App Window, or one phone, over that client's SSH connection, from the moment the connection is ready until it closes. Through it the Mac app and the phone show the Host's Topics and see the Host's changes as they happen. When it cannot run, the client shows only Sessions and says why.
_Avoid_: daemon, agent, remote server, helper

**Active Environment**:
The Environment of the App Window's Location, which its Terminal shows. Each App Window has one Active Environment, and it is always a Shown Environment. When the Location goes to a card of another Shown Environment, that Environment becomes the Active Environment, and the App Window keeps the old one's Terminal for the next visit.
_Avoid_: current host, active workspace

### tmux

**Session**:
A tmux session. Sessions group Windows in the Sidebar and can belong to a Topic.
_Avoid_: project, workspace

**Session base name**:
A Session's name without its managed Topic suffix, such as `debug` in `debug/fix-payments`. It comes from the Session's own name, not its repository or folder, and can itself contain slashes.
_Avoid_: Session Path name, repository name (when you mean the Session's name)

**Window**:
A tmux window: the item you pick in the sidebar. Opening it shows all of its Panes.
_Avoid_: tab, workspace

**Last Window**:
On the Board, the Topic Window that the App Window showed before its current one in the Active Topic. Muxify keeps one for each Topic. In Sessions mode and for a No Topic Session, it is the Window its Session showed before its current one, as tmux's `last-window` means it.
_Avoid_: previous Window, back, last-visited Window

**Pane**:
One split of a Window, laid out by tmux.
_Avoid_: split, terminal

**Chat View**:
The view of one Pane that shows its Agent's conversation as a chat, in the Pane's place, where the Terminal View of the Pane shows its terminal. Each Pane has its own, so several can show at once; the active Pane's takes the keys.
_Avoid_: chat panel, chat window

**Pane Controls**:
The buttons at the top right of the Pane under the pointer: Chat View, Zoom, split right, split down and Close. Each one acts on its own Pane, active or not. On a Pane that shows its Chat View they lie below the Chat View's top line, and the first one shows the Terminal View. `ui.pane_controls: false` hides them.
_Avoid_: Pane toolbar, Pane header, hover menu

**Client**:
A terminal attached to a tmux server, showing one of its Sessions. Each App Window's Terminal is one Client; Ghostty.app or another terminal attached to the same server is another. With Native Panes the Terminal's Client is a control-mode one, which has no terminal of its own.
_Avoid_: attachment, connection, viewer

**Native Panes**:
The Terminal drawing each Pane in a terminal of its own, at the place that tmux's layout gives it, in place of the one screen that tmux draws. On with `ui.native_panes`.
_Avoid_: control mode, native splits

**Pane fade**:
With Native Panes, every visible Pane but the active one drawn weaker, towards its own background, so that the active Pane stands out. It follows tmux's active Pane and not Focus, so the active Pane stays clear while the Browser has Focus. The Config turns it on with `ui.inactive_pane_opacity`.
_Avoid_: dimming (a Dormant card and the Panes of a Window switch are dimmed), unfocused split, inactive style

**Temporary Client**:
A tmux Client over Native Panes that draws the screen a key binding opened, such as a prompt, a menu or a chooser, and ends once that screen is gone.
_Avoid_: overlay client, popup client

**Listener**:
Muxify's control-mode Client. It hears every change on a tmux server and writes the Colour Reports of Muxify's Terminal. It sits in the Session that Muxify's Terminal shows and moves with it, on this Mac and on a Remote Environment's host; before the Terminal attaches, it sits in the Session that tmux picks. Each App Window has one.
_Avoid_: watch Client, observer, control connection

**Server binary**:
The tmux program that a running tmux server was started from. Muxify and the `muxify` command run it for every command on that server, because a tmux of another release can fail on the server. With no server, they run the first tmux on `$PATH`, then one in the usual folders.
_Avoid_: tmux path, tmux version setting

**Session Helper**:
The small app inside Muxify that owns each local tmux server that Muxify or `muxify` starts. Every local tmux command runs through it, and a command that starts a server starts it under the Session Helper, which runs as long as the server. macOS gives the server's Panes the Session Helper's Local Network grant, so they keep it while Muxify quits, updates or rebuilds (ADR 0108). The helper starts the server through LaunchServices, so the server is in the user's GUI login and its Panes can read the login keychain, also when the command came over SSH. macOS checks every Grant of the Panes' programs against the Session Helper, not Muxify (ADR 0115).
_Avoid_: tmux host, server owner, responsible process

**Grant**:
A macOS privacy permission that the Session Helper holds for the programs in its Panes: Local Network, Accessibility or Full Disk Access. Local Network is needed. Accessibility and Full Disk Access are optional, and a missing one needs attention only when Muxify itself has it (ADR 0115).
_Avoid_: permission (alone), entitlement, TCC entry, access

**Permissions window**:
The window that shows each Grant of the Session Helper, what fails without it, and how to give it. It opens by itself at the first start after an install that changes the list of Grants, and when a Grant newly needs attention. Muxify ▸ Permissions…, the Permissions Command and the Settings window open it again (ADR 0115).
_Avoid_: permissions alert, permissions popup, onboarding

**Colour Report**:
The background and foreground colours that a screen tells tmux it paints a Pane with. A program in the Pane that asks for its background or foreground gets the last Colour Report that any screen wrote, before any other answer. The Listener of the key App Window writes the colours of its Terminal when the Terminal shows another Session, when its user changes the focus or types first after another screen took the Window, and when another screen leaves the server, on this Mac and on a Remote Environment's host, so the screen in use writes last. Muxify Mobile writes its theme's colours.
_Avoid_: theme report, colour override, OSC report

**Find in Pane**:
Searching the history of the current Window's active Pane, from a find bar over the Terminal, with every match highlighted. It never searches the other Panes, the Browser or a Command Palette.
_Avoid_: terminal search, scrollback search, Find (alone)

### Topics

**Topic**:
One thing the user wants to get done, such as "Fix reward drop bug in GS". It groups Sessions without a per-repository or per-folder limit, and it is open or Settled.
_Avoid_: task, project, workspace, thread, active Topics (when you mean the open Topics; the Active Topic is the one an App Window shows)

**Topic slug**:
A Topic's short name used as the suffix of its Sessions' names. It follows Topic renames and stays reserved while the Topic's record exists, including while Settled.
_Avoid_: Session base name, branch name (when you mean the Topic's slug)

**Session Path**:
A folder offered as a place to start a Session, found through `sessions.paths` or Git's Worktrees. It is a launch folder, not a running Session or a group of Sessions.
`muxify session-paths` reads the Session Paths and Worktrees of its machine with no Topic, in the order of Go to…, for a caller such as the phone. It answers from the discovery cache and then finds the folders again.
`muxify go-to` reads the whole Go to… list of its machine, as the Mac app gives it: the Topics, the Sessions and the Session Paths, with the `show`, `tiebreak` and `order` of the Go to… palette. A Session Path whose launch name has a running Session is not a row. The Host Server answers the same list to `go_to`.
`muxify topic session-paths` reads the Add a Session rows for a Topic. It uses the app's matching discovery cache, else discovers the folders. `in_this_topic` means that a live or Remembered Session uses that exact folder. `also_in` keeps the other open Topics whose live Sessions use the folder or a folder below it.
_Avoid_: Session Path, workspace, Session (when you mean the folder)

**Topic Window**:
A Window as an open Topic shows it: a name, a Folder label and its Panes, in one list with no Session headings. It is a tmux Window of one of the Topic's Sessions. The list follows the order of the Sessions, then the tmux Window index in each. On the Board, ⌘1…⌘9, Next Window, Previous Window and Last Window count the Topic Windows of the Active Topic.
_Avoid_: Session Window, tab, workspace

**Folder label**:
The short name on a Topic Window's row: the Session base name of its Session, such as `gs`, `client` or a Worktree's launch name. It names the folder where the Session started, and a `cd` in the Window does not change it. A second Session of the Topic with the same base name shows as `gs 2`.
_Avoid_: Session name (on a row), path, current folder

**New Window in…**:
The Action that opens a Topic Window in a folder that the user chooses: the folders of the Topic first, then the other checkouts of its repositories, the other Session Paths and `~`. It uses the Topic's Session for that folder, and adds one when the Topic has none there. One folder is one Session here. ⌥W gives a new Worktree. `muxify window new --dir <path>` does the same from the CLI.
_Avoid_: New Session, Add a Session (when you mean a new Window in a folder)

**Last visit**:
The time when the user last looked at a Topic, a Session or a Session Path. Go to… and the other lists rank by it. It is kept in the state database of the machine that has the Session, so the Mac app and the Host CLI read one record. `muxify go-to visit <session>` records one for a Session that the phone shows: to the Session, its Topic and its Session Path, as a look in the app does. `muxify session-paths visit <dir>` records one to a folder alone. A Remote App Window keeps the Last visits of its Remote Environment on the Mac, apart from the Mac's own.
_Avoid_: recent, last opened, visit (alone, which is also a Browser History visit), last used

**Worktree**:
One checkout of a repository at its own path, such as a folder inside a bare repository's folder. Several Sessions, in the same Topic or different Topics, can use the same Worktree.
_Avoid_: checkout, clone, Session Path (when you mean one checkout)

**Muxify Worktree**:
A Worktree that Muxify made and remembers, so it can list and remove it. Its record is on the machine that has the Worktree: a Remote Environment's are kept by its Host CLI. A Topic may own it, or none. When the user removes it, the Topic keeps its Remembered Sessions, and Reopen makes the Worktree again from its branch, when `worktrees.recreate_on_reopen` or the request allows it.
_Avoid_: managed worktree, created worktree

**Worktree setup**:
A project's `.worktree.json`: the files Muxify copies or links into a new Muxify Worktree, the hooks it runs after making it, and the hooks it runs before removing it.
_Avoid_: worktree config, sync config

**Untitled Topic**:
A Topic that has no title yet. A rename gives it one. New Topic… does not make one: it needs a title, as `topic new` does.
_Avoid_: draft, scratch, temp Topic

**Active Topic**:
The Topic of the App Window's Location: the Topic of its Window or of its Empty Topic page, or No Topic.
_Avoid_: current Topic, selected Topic, focused Topic

**Next Topic**:
The Topic or Board Session that Muxify opens when the card that the user is on leaves the Sidebar by Settle, Forget or Bench: the nearest card below it that the Sidebar shows. With no such card, the first card above the Bench line, also when the Bench is empty. Else the nearest row below it on the Board that stays, else the nearest such row above it, else No Topic. It is never a Pinned card, and never the Bench line. The separate Commands Show Next Topic and Show Previous Topic cycle through all cards above the line, including Pinned cards and Board Sessions.
_Avoid_: following Topic, previous Topic, last Topic

**Topic Note**:
An optional line of text on a Topic that tells the user what they were doing there, such as "Repro with seed 4411, then bisect". The user sets it, changes it or clears it. It stays through Dormant and Settle, so a Reopened Topic still shows it. Every card shows all of it on its own line, and a closed card shows it softer than the card of the Location.
_Avoid_: next step, comment, description, memo, Summary (when you mean the Note)

**Settle**:
To mark a Topic as done. It leaves the Sidebar, its Sessions are killed or leave the Topic, and its record stays so that it can be reopened. A Topic above the Bench line leaves no gap: the cards above get one card fewer, and no Benched card comes up.
_Avoid_: close, archive, resolve, complete

**Reopen**:
To bring a Settled or Dormant Topic, or a Dormant Board Session, back and create its remembered Sessions again, with their Windows, Panes, Tabs and Agents. When a Remembered Session's Muxify Worktree is gone, Reopen and Start Fresh make it again first, at its folder or at the next free one, and report it.
_Avoid_: restore (also for bringing back every Topic after a restart, which is Reopen done by Muxify at launch; it never Reopens a Settled Topic), unsettle, resume

**Remembered Session**:
A Topic's saved Session identity, name, launch directory and restoration details, retained so it can be Reopened. Several Remembered Sessions can have the same launch directory.
_Avoid_: Session Path, Home Session, Home Session Path

**Start Fresh**:
To bring a Dormant or Settled Topic, or a Dormant Board Session, back with one new Session for each Session it remembers, each with one shell Window. Its remembered Windows, Tabs and Agents are not created again.
_Avoid_: start anew, reset, new Topic, fresh start (when tmux has no Session of the user's, the user chooses where to start)

**Forget**:
To remove a Topic for good, at any time, so that it can never be Reopened. Its live Sessions are killed or kept with no Topic, as in Settle, and the clean Worktrees it made can be removed with it.
_Avoid_: archive, delete, purge

**Forget Settled Older Than…**:
A Command that Forgets, in one step, every Settled Topic that was Settled more than a number of days ago, in every Shown Environment (ADR-0153). The confirm step lists the Topics, and each machine forgets the Topics of that list and no others. The user types the number; `topics.forget_settled_older_than` gives the first value, 14 when not set. A Topic whose card says "14 days ago" stays and one that says "15 days ago" goes. The Worktrees of these Topics stay. Muxify never runs it by itself.
_Avoid_: prune, clean up, auto-forget

**Dormant**:
An open Topic that has no live Sessions but remembers Sessions, or a Board Session that has no live Session, for example after a tmux restart. Its card stays at its position on the Board, dimmed, until the user goes to it, which Reopens it. A Dormant Topic can also be Settled. Bench on a Dormant Board Session takes its card off the Board, and the Board Session is gone. With `topics.reopen_at_launch`, Muxify Reopens every Dormant Topic and Dormant Board Session by itself when it launches.
_Avoid_: inactive, sleeping, suspended

**Empty**:
An open Topic that has no live Session and remembers no Session: the user stopped, removed or moved away its last Session or Window. Going to it offers Add a Session; nothing is Reopened.
_Avoid_: Dormant (when it remembers no Session), blank, cleared

**Sort key**:
The text that places one card of the Board, or the Bench line, in the order: a short string of the digits `0-9A-Za-z` that sorts by its bytes. Every Host keeps the cards of its Board in this one scale, so cards from two Hosts can go in one list. A move gives only the moved card a new key, between the keys of its neighbours, so a card that does not move keeps its key. Each new key ends in two random digits, so two Hosts that put a card in the same gap do not get the same key. The record also keeps `order`, the number that an older Muxify reads, in step with the keys. A peer that declares the capability `sort-keys` gets the key of each card and of the Bench line in the `snapshot` and in the `environment` events, and can put a card at a key with `put_card`. The Mac declares it, so its Board sorts a Host's cards by the Host's keys. See ADR-0138, ADR-0139 and ADR-0140.
_Avoid_: rank, position number, fractional index (the word is for the technique, not for the key)

**Bench line**:
The one line in the Board's list of the cards that are not Pinned. The cards above it show, and the cards below it are the Bench. It is a position in the order, so it stays between the same two cards until the user moves it: a card that joins or leaves above it changes the number of cards that show, and no card crosses it by itself. Raise the Bench line, Lower the Bench line, a drag of the line and Choose Unbenched… move it. A card dropped past the middle of the line, with no card passed on the other side, lands next to the line there: last above it, or first on the Bench. It can go up to the Pinned cards, so no other card shows, and down to the end of the list. A new Topic goes directly above it, after the last card above the line of every Shown Environment; so do Unbench and Unpin. When that takes the new card past the line of its own machine, the line and the Benched cards it passes go along, and no card leaves the Bench. A new Topic from a Board Session, or from its last Window or Pane, takes the Board Session's position. The Bench line is not a card: it has no Hint, and ⌃N and the Next Topic never go to it. It shows no count and no Agent marks. Each Environment has one Bench line, kept on its machine, so the Mac and the phone show the same split.
_Avoid_: Fold, cut, In Play, In Play limit, Guests line, WIP limit

**Bench**:
The open Topics on the Board below the Bench line. The Sidebar hides them until the user shows the Bench with Show Bench; then they scroll in an area of their own. While the Bench is hidden, the card of the Location shows alone, directly under the Bench line. A Benched Topic keeps its position on the Board, its Sessions and its Agents. A Topic that Reopen or Start Fresh brings back goes first below the Bench line. The Bench holds only Topics: a Board Session that crosses the Bench line leaves the Board.
_Avoid_: backlog, queue, hidden Topics, overflow, Snooze (when you mean the Bench)

**Choose Unbenched…**:
A Command that sets which open Topics and Board Sessions are above the Bench line, and in what order. Its Check step lists every open card that is not Pinned, in Board order, with the cards above the Bench line checked. Then the user gives each checked card a position, "Position 1", "Position 2" and so on: ↩ keeps the list order, and ⌘↩ gives the other cards their list order and ends. The checked cards are then the cards above the Bench line. The unchecked cards that were above it go first below it, in their order, and a Board Session among them leaves the Board. The cards below keep their order. `muxify topic choose-unbenched <card>…` does the same. While more than one Environment is shown, the Check step lists the cards of every shown Environment in the order of the one Board, with the cards above each Environment's own line checked, and each Host gets its own chosen cards in the chosen order. The Mac then gives the chosen cards of the Hosts that send keys new keys, so the one Board shows the chosen order.
_Avoid_: Choose In Play, picker, prioritise, reorder, Zen

**Replace from Bench**:
An Action on a card above the Bench line. A Benched Topic that the user chooses takes its position, and the replaced card goes to the end of the Bench. A replaced Board Session leaves the Board, because the Bench holds only Topics.
_Avoid_: Done, Switch Topic Places, swap, Snooze

**Pin**:
To keep a card, a Topic or a Board Session, above every card that is not Pinned, in each list of Topics, until you Unpin it. A Pinned card always shows: the Bench line never goes above it. It is never Benched, and the Next Topic is never a Pinned card. Unpin puts the card last above the Bench line.
_Avoid_: favorite, star, sticky, keep on top

**Unbench**:
An Action on a Benched Topic or on a No Topic Session that has no card. The card goes last above the Bench line. No other card goes below the Bench line. The Session becomes a Board Session. `muxify topic make-guest` is an older name of `muxify topic unbench`.
_Avoid_: Make a Guest, put In Play, promote, Lock Session

**Bench (the Action)**:
The Action that takes a card above the Bench line to the Bench: a Topic or a Board Session, live or Dormant. A Topic goes first below the Bench line and keeps its Sessions and Agents. The Bench holds only Topics, so Bench takes a Board Session's card off the Board: a live Session stays as a No Topic Session, and a Dormant one is gone. Each move that takes a Board Session below the Bench line does the same. When the user is on the card, the Next Topic opens if the Sidebar shows it.
_Avoid_: End Guest, Bench Topic, Snooze, hide, demote, Unlock, Remove from Board

**Raise / Lower the Bench line**:
Moving the Bench line past one card: Raise the Bench line shows one card fewer, and Lower the Bench line shows one card more. The keybinding actions are `raise_bench_line` and `lower_bench_line`, with no default keys, and the CLI verb is `muxify board bench-line up|down`. A drag of the line, or `muxify board bench-line --after <card>`, puts it between two cards. Move Bench Line Above and Move Bench Line Below, on a card that is not Pinned, put it directly above or below that card (`move_bench_line_above`, `move_bench_line_below`, no default keys), and show only where the line is not there already. No card changes its order. While more than one Environment is shown, each Environment keeps its own line: Raise moves the line of the last card above the line on the one Board, so that card goes to the Bench on its own Host, and Lower moves the line of the first card below it. A drag of the line and Move Bench Line Above and Below go then (ADR-0141). A Board Session that Raise passes leaves the Board: a live Session stays as a No Topic Session, and a Dormant one is gone.
_Avoid_: Fold, Unfold, move the cut, change the In Play limit

**Move Up / Move Down**:
A key step of one card on the Board: Move Topic Up and Move Topic Down, the Move buttons of a card, and `muxify topic move up|down`. The card steps past its neighbour, and the Bench line counts as a neighbour. Down from the last card above the Bench line puts the card first below it, and Up from the first card below puts it last above. A Board Session that steps below the Bench line leaves the Board. A Pinned card moves only among the Pinned cards. The user stays on the card, also on a hidden Bench. Up on the opened No Topic Session, which has no card, is Unbench: it becomes a Board Session last above the Bench line. It has no Down. The CLI uses the same rule. Presses of the key made while a step runs each make one more step, and stop silently at the end.
_Avoid_: shift, nudge

**Board**:
The cards of an Environment's open Topics and Board Sessions in one order, and the Sidebar view that shows them: the Pinned cards, then one list with the Bench line in it. The cards above the Bench line show, and the cards below it are the Bench. Switch to Board shows it, and `muxify environment show` lists it.
_Avoid_: Topics list, Topics view, Topics mode, list of Topics

**Board Session**:
A No Topic Session that has a card on the Board, live or Dormant. Its card is Pinned or above the Bench line, by the rules of a Topic's card, but it is never on the Bench, and it cannot be Settled, Forgotten, Noted or Tagged. Unbench of a No Topic Session makes one. Bench, and each move that takes its card below the Bench line, takes its card off the Board. The state database keeps its position and its Remembered Session, and the live Session points at it with `@muxify_session_id`, so a tmux restart does not end it: it is Dormant until the user opens it. When its Session goes into a Topic or ends while Muxify watches, its card leaves the Board.
_Avoid_: Lock, Locked Session, Guest Session, Session card (the Config key `sidebar.session_cards`), `@muxify_lock` (the tmux option of an older Muxify)

### Browser

**Browser**:
The web browsing view beside the Terminal. Each Window has its own Browser and Tabs; switching Windows switches the Browser too.
_Avoid_: webview, inspector, sidebar browser

**Tab**:
One page in a Window's Browser. The Window's Tabs are one list that every client of the Window shares: a Tab that one client opens, closes or moves changes on all of them. The Window keeps the id, URL and title of each Tab in tmux. It also keeps its last closed Tabs, so any client can bring them back. Each client has its own page, scroll position and back/forward history of the Tab, and its own active Tab. An empty Tab is only on the Mac that made it. "Tab" never means a tmux Window or a Git View tab.
_Avoid_: page (when you mean the Tab itself), browser window

**Browser History**:
The pages that the user loaded in the Tabs of every Window, one History entry for each, kept on the Mac. It is on by default; the Config key `browser.history: false` turns it off. It never records a page that a Browser command loads.
_Avoid_: history (alone, which is also a Tab's back/forward history and Find in Pane's), visits

**History entry**:
One page in Browser History: its URL, title, its visits of the last 7 days, one score for its older visits, and the Topics where the user visited it. The score grows with each visit and halves each 14 days.
_Avoid_: page (when you mean the entry), visit, bookmark

**Suggestion**:
One row in the list under the address field: a History entry, a host or path of Browser History, an open Tab, a dev server port of the Window, or the search row. The list shows only while Browser History is on.
_Avoid_: autocomplete, result, completion (when you mean the row)

**Inline completion**:
The text that the address field adds after the typed text, selected, when the first Suggestion is a host or path that starts with it.
_Avoid_: autofill, autocomplete

**Find in Page**:
Searching the text of the active Tab's page, its iframes included, from a find bar in the Browser, with every match highlighted. It never searches the Terminal, which has Find in Pane, or a Command Palette.
_Avoid_: search (when you mean the page text), Find (alone)

**Vim Keys**:
The letter keys h, j, k, l, d, u, gg and G, which scroll the active Tab's page as the arrow keys, Page Down, Page Up, Home and End do, and H and L, which go back and forward as the Back and Forward buttons do, when the Browser has Focus and the page does not use the key itself. They are on by default and the Config can turn them off.
_Avoid_: vim mode, keyboard navigation

**Browser command**:
A `muxify browser` command that an Agent uses to drive a Tab of its own Window, one step for each command: `tabs`, `open`, `snapshot`, `click`, `fill`, `press`, `wait`, `eval`, `screenshot` and `close`. It acts on the Tab that `--tab` names, else on the Window's active Tab. Muxify does each command in its own Browser, not in another browser. While Muxify does not run, only `tabs` works: it lists the Tabs that tmux stores for the Window.
_Avoid_: automation, Playwright (when you mean Muxify's commands), browser tool, Agent Tab

**Ref**:
The short name, such as `e3`, that `muxify browser snapshot` gives to an element of the page. `click`, `fill` and `press` take it. A Ref stays valid until the Tab loads a new document.
_Avoid_: handle, selector (when you mean the Ref), node id

### Agents

**Agent**:
A coding-agent CLI (Claude Code, Codex, OpenCode or Pi) running in a Pane, which reports its Status to Muxify through its Extension. The agent's own conversation is a "conversation", never a Session.
_Avoid_: bot, assistant, agent session

**Status**:
What an Agent is doing: working (a turn is running), blocked (a person must answer a permission prompt or question now, also one of a sub-agent; a request that the Agent's own reviewer answers is working), done (the last turn ended, including by Esc) or failed (the last turn ended with an error). An Agent that has not run a turn yet has no Status.
_Avoid_: state, idle

**Agent Start**:
An Agent whose program runs in a Pane, or that Muxify has just typed there, before its Extension reports a conversation. The Host reads it from the Pane's foreground processes, and from `@muxify_agent_starting`, which Muxify writes before it types an Agent's command. It has the kind, the time that the Host first saw it and the conversation that `--resume` names. A print run, such as `claude -p`, and a subcommand, such as `claude mcp list`, are no Agent Start (ADR 0129).
_Avoid_: launch, boot

**Agent Phase**:
What a Pane shows of its Agent, as one rule for every client: none, starting (an Agent Start, Send is off) or running (the Extension reported, or Codex shows its id in its title). A client opens the Chat View when the phase is not none. It is not the Status, and it is not `PaneSummary.AgentState`, which is the Agent as the command line tool reports it: its kind, Status, Unread mark and conversation.
_Avoid_: Agent state, Status (when you mean the phase)

**Warm Tail**:
The tail of a Transcript file that the Conversation Feed holds for a Pane whose Agent runs a conversation, before any client opens the Chat View. A client that opens later gets its head and last Entries with no read of the file.
_Avoid_: cache, preload

**Unread**:
A separate mark saved on a Topic, or a done, failed or blocked Agent update that the user has not read. Automatic visits read shown Terminal Panes only and preserve Topic Unread except on a new Empty Topic page visit.
_Avoid_: unseen, new

**Manual Read**:
A Config behavior that preserves Unread during visits and Zoom changes. Agent updates become Unread even in shown Panes.

**Mark Read**:
An Action that clears Unread in its named target without changing Agent Status. Its Command and direct shortcut target the current Window or its Zoomed Pane, or the Topic mark on an Empty Topic page. When they change nothing, or leave Unread Agents in Panes that Zoom hides, they show an Explanation Pill. `topic mark-read --topic-only` clears the Topic mark only, and the Agents in the Topic keep their Unread.
_Avoid_: dismiss Status

**Mark Unread**:
An Action that marks a Topic or eligible Agents in its named target Unread. Its Command and shortcut target the current Window or its Zoomed Pane, or the Topic mark on an Empty Topic page.

**Mark All as Read**:
A Command that clears Unread for all Topics and Agents in every Shown Environment, including hidden, Benched and Settled Topics. A machine that is not connected is left out, and a Pill says so. With one Shown Environment, it acts on that one. See ADR-0153.

**Notification**:
A mark that Muxify shows because an Agent is Unread, or is blocked, such as the mark on its Topic. Its type is the Status: done, failed or blocked.
_Avoid_: alert, badge, Unread (when you mean the mark)

**Working mark**:
The gray, moving mark that shows an Agent is working. It is not a Notification, and it is never Unread.
_Avoid_: spinner, activity indicator, working dot, pulse

**Agent mark**:
A Working mark or a Notification. Each kind has one meaning, one shape family and one colour on every card, row and Command Palette result.
_Avoid_: indicator, status dot, status color, marker

**Extension**:
The file or plugin folder installed into an Agent's own plugin or hook system that reports the Agent and its Status to Muxify.
_Avoid_: integration, hook (when you mean the whole file), plugin (when you mean ours)

**Outdated Extension**:
An Extension installed on this Mac that differs from the copy bundled in the app: a file with other bytes, a missing part, or a missing hook entry. Muxify finds it with `install.sh --check`. An Agent with no Muxify part at all is not outdated; it has no Extension installed.
_Avoid_: stale Extension, old hook, broken Extension

**Extensions Button**:
The button in the header of every App Window, left of the Update Button, that shows while an Outdated Extension exists. A click opens the Extensions Popover. "Not now" hides it until a later check finds other outdated lines.
_Avoid_: extensions badge, extensions banner, Notification (when you mean the Extensions Button)

**Extensions Popover**:
The popover that the Extensions Button opens in its own App Window, with each outdated Agent and its parts, and two choices: Not now, and Update Extensions. Muxify never opens it by itself.
_Avoid_: extensions dialog, extensions sheet

**Launcher**:
The command that started an Agent in place of the Agent's own name, such as a wrapper `claude-personal`. A wrapper names it in `MUXIFY_AGENT_LAUNCHER`, its Extension reports it, and Reopen resumes the conversation through it.
_Avoid_: alias (a shell alias is not seen by the Extension), wrapper (when you mean the name that Reopen types)

**Resume Command**:
The command that a program in a Pane writes on the Pane so that Reopen runs it to start the program again, such as `membr default`. It holds only while the process that wrote it leads the Pane. It is not an Agent's resume, which Muxify builds from the conversation.

**Waiting Start**:
The command that Reopen leaves on a Pane, an Agent's resume or a Resume Command, with the Agent that it starts, until the App Window's Terminal shows the Pane's Window. Then the App Window records the Agent Start and types the command with Enter, once. A program started while no Client shows its Window cannot ask tmux which terminal shows it.
_Avoid_: restore command, start command (tmux's `pane_start_command` is the command the Pane was created with)

**Transcript**:
The file in which an Agent's own CLI stores one conversation. Muxify reads it and never writes it.
_Avoid_: log, history, session file

**Entry**:
One message, tool call or tool result in an Agent's conversation, with an index that never changes. A turn holds many Entries. Each message that a person sent opens a turn, also one sent while the Agent works.
_Avoid_: line, record, event, turn, message (when you mean the Entry)

**Pending Message**:
A message that the user sent from a Chat View, which the Agent's Transcript does not have yet. It shows at the end of the chat until the user Entry of its turn takes its place.
_Avoid_: draft (that is the unsent text), queued message, optimistic row

**Harness Entry**:
An Entry that the Agent's program wrote on its own, not the user or the model: a slash command (role `command`), the output of a command (`command_output`), or a finished background task (`notice`). A command opens a turn. Its output and a Notice open none.
_Avoid_: system message, meta message

**Notice**:
The Harness Entry for a finished background task, such as a sub-agent. It carries the task's status, summary, tool count and run time, and its text is the task's result. For a sub-agent that handed back a report, the text is that report. The Chat View shows it as one line that opens to the result.
_Avoid_: notification, task message

**Tool group**:
One row of the Chat View that stands for a run of two or more tool calls with no other row between them. It shows how many tools ran and, while the last call has no result, the tool in use. The user opens it to see the tool rows. The Chat View keeps each group open or closed for the conversation.
_Avoid_: tool run, tool batch, fold

**Thread activity**:
What a running sub-agent does now, read from the sub-agent's own Transcript or sent by its Chat Adapter: how many tool calls finished and the call that has no result yet. It is part of each element of the Host's `subagents` list. A client that does not declare `subagents` gets it as a `thread_activity` item for each running sub-agent of the Pane's Agent. A thread row shows it in the words of a Tool group.
_Avoid_: sub-agent progress, thread status

**Active sub-agent**:
A sub-agent of the conversation, at any depth, that the Host's list says runs. Its call has no result. Or its result is the launch of a background sub-agent, and no Notice named it yet, or it wrote after its latest Notice, or it waits on its own background shell or Monitor. The Host sends the list of every sub-agent as the `subagents` item of the Conversation Feed. The Status line of the Chat View counts the active sub-agents and lists them, each under its parent. An app holds no rule of its own (ADR 0131).
_Avoid_: running agent, live thread

**Background task**:
A background shell or a Monitor of a Claude Code Agent that runs now. It belongs to the Pane's Agent or to a sub-agent, its owner. The Host sends the list of every one that runs as the `tasks` item of the Conversation Feed, each with its id, owner, kind and title. The Status line of the Chat View counts them apart from the active sub-agents, and its popover lists each under its owner. A task that ended, or whose owner was stopped or killed, is not in the list. An app holds no rule of its own (ADR 0137).
_Avoid_: job, process, running command

### Layout

**App Window**:
A native macOS Muxify window, with its own Shown Environments, Active Environment, Location, terminal and Browser. A new App Window starts with the Shown Environments of the focused one, and opens on Local while Local is shown, else on the first Shown Environment. See ADR-0158.
_Avoid_: instance, Window (without "App", when you mean the native window)

**Location**:
What an App Window shows in the Terminal's place: a Window or an Empty Topic page. Each App Window has one Location, and the Active Topic comes from it. The Location is always on the Active Environment. A press on a card of another Shown Environment moves the Location there, in the same App Window. See ADR-0142.
_Avoid_: place, focus, selection, current Window (when an Empty Topic page shows)

**Empty Topic page**:
The page in the Terminal's place for a Topic with no live Session, whether Empty, Dormant or Settled, for a Dormant Board Session, or for No Topic when it has no Window. It offers Add a Session, or Reopen and Start Fresh.
_Avoid_: Topic page, empty view, Empty (when you mean the page of a Dormant or Settled Topic)

**Intent**:
A move to a Location that the Terminal does not show yet, such as a click on a Window row before tmux switches the Client. An App Window has at most one Intent, and a new one replaces it.
_Avoid_: pending selection, navigation, transition

**Sidebar rail**:
The optional 44 pt Sidebar. Each card above the Bench line has a cell with its Hint, the cards of every shown Environment in the one Board's order. Under the line, a Benched Location and the opened No Topic Session have a cell with the first letter of the title. In Sessions, each Session card has a cell. A click on a cell goes to its card. While more than one Environment is shown, the cell of a Host's card has at most two letters of the Host's name in its corner: the first two characters of one word, such as M2, or the initials of the first two words, such as HW for Hetzner Workbench. When two Hosts of the Config have the same letters, the second letter is their first character that is different, such as Hz and Hm for Hetzner and Hetman. See ADR-0157. A Local card's cell has none. Pin and Settle are in the cell's right-click menu and on the card in the peek.

**Sidebar peek**:
The full Sidebar beside the rail, over the Terminal. Hover over a Board cell to see its card: the peek scrolls only when the card is out of view, and then only as far as needed. The last cell or card that the pointer was on keeps its mark until the pointer goes to another one or the peek closes. The peek starts at its top. Double tap a card modifier on the rail (tap, then press it again and keep it down) to see the cards above the Bench line from the top. A jump or a step in it (a card key, or the peek keys N and P) changes the Location mark, and scrolls the list only when the Location is out of view. A key that steps to the next or previous Topic opens the same peek and keeps it open while the user holds its modifiers. On the Board a card key (⌃3) does too, so the peek shows where the jump went. The key switches at once, and this peek shows only after `sidebar.peek_hold_delay`, so a quick step shows no peek. Until it shows, it is a waiting peek: open for its keys, but not on the screen. A second step, card or peek key in the same hold shows it at once. In Sessions mode this peek shows the Board, and the card keys go to its cards. The held peek has its own peek keys, pressed over the held modifiers: N and P step, and B shows or hides the Bench. While the Bench shows, N and P step through the Benched cards too. A pinned peek stays open until the user closes it. Only Peek Sidebar and the title in the header, the Topic name or with the rail the Session name, pin a peek: Show Bench keeps a hover peek a hover peek. While a peek is pinned, the header title shows it filled. The Board scrolls as one list in the peek. Each peek starts with the Bench hidden.

**Topic strip**:
The status line on the Board with the Sidebar rail. It shows the Active Topic and its Topic Windows in the order of the Window keys. While more than one Environment is shown, a Host's Topic has the Host's name after its title.

**Sidebar**:
The panel on the left of the Muxify window that lists Sessions, Windows and Agents. The Git View's left pane is its List pane, never a sidebar.
_Avoid_: left sidebar, left panel, collapse other sessions (the Config key `sidebar.session_cards: one` makes a Session card, like a Topic card, the only open one when the Location moves to its Session), toggle Board/Sessions (say Switch to Board / Switch to Sessions; Show Sessions stays the View menu's toggle for the Sessions section)

**Focus**:
Where keyboard input goes in an App Window: the Terminal, the Browser, the Git View or a Command Palette. One of them has Focus at a time, and a keybind for one of them acts only while it has Focus.
_Avoid_: the keyboard (when you mean where input goes), active side, first responder, context (when you mean Focus)

**Focus marker**:
A short line on the top edge of the Terminal or the Browser, whichever has Focus. It shows only while both show, and the Config turns it on.
_Avoid_: focus ring, focus indicator, grabber

**Maximize**:
Showing one of a Window's Terminal and Browser alone, with the Sidebar hidden, until the user restores the Window; it never changes the toggles.
_Avoid_: focus, zoom (tmux zooms a Pane), solo, full screen, fill or zoom (when you mean macOS filling or zooming the App Window)

**Zoom**:
tmux showing one Pane of a Window alone, until the user zooms it again. It never changes the Window's layout of Panes.
_Avoid_: Maximize (when you mean a Pane), full screen

**Hint**:
The key that Muxify shows on a Topic or Session card, a Window row, a Tab or the Terminal while the user holds a modifier alone, such as ⌃2, or at all times on the cards, Window rows and Tabs where the Config turns that on. When it shows at all times, it is the key alone, such as 2. Pressing that key goes to what the Hint is on. A card of another shown Environment has one too, and its key goes to that card in the same App Window. The Bench line has no Hint, and ⌃N counts only the cards that show.
_Avoid_: badge, number, label, Notification (when you mean the key mark)

**Summary**:
The line under the title of a closed Topic or Session card, or under the title of a Window or Pane row. It shows only when its Format gives text.
_Avoid_: subtitle, details, description, second line

**Interface font size**:
The size, in points, that all of Muxify's own text in an App Window keeps its ratio to: everything except the Terminal and the Browser's pages. At 12, text is as designed. Code text in the Git View follows the Terminal's font size instead.
_Avoid_: UI scale, zoom (Zoom is tmux's), text size, Sidebar font size

**Sidebar font family**:
The font family of the Sidebar's text, independent of the Terminal's fonts. Its size comes from the Interface font size.
_Avoid_: UI font, Sidebar typography, terminal font (when you mean Sidebar text)

**Action**:
Something the user does to one Topic, Session, Window, Pane, Agent or Tab, such as Jump To, Rename, Replace from Bench or Settle. Every Action runs in the palette's view, whichever way the user starts it.
_Avoid_: command (when you mean an Action on a thing), operation, menu item

**Pill**:
A short message at the bottom of an App Window that goes away after some seconds. A Confirmation Pill tells that a change ran, such as "Copied Path" or "Merged". An Explanation Pill tells why an Action changed nothing, or less than the user could expect. A Pill never takes Focus or clicks.
_Avoid_: toast, banner, alert, Notification (when you mean the Pill)

**Update Button**:
The button in every App Window's header that shows an available update, or a check, download or install in progress, and opens the Update Popover. It shows nothing while Muxify is up to date, except for a few seconds after a check the user started. It is not a Pill.
_Avoid_: update pill, badge, banner, Notification (when you mean the Update Button)

**Update Popover**:
The popover that the Update Button opens in its own App Window, with the update's version, size and release date and its choices: Skip, Later, and Install and Relaunch. Muxify never opens it by itself.
_Avoid_: update dialog, update alert, update sheet

**Command**:
An entry in the Commands Source that starts an app operation or an Action on the current Pane, Window, Session, Topic or Tab. It uses the current item without requiring a search result first. A name that ends in "…" opens a step that asks something first. A name without it runs at once. See ADR-0154.
_Avoid_: Action (when nothing is acted on), menu item, operation

**Partner**:
The other Command of a pair that the state switches between, such as Bench and Unbench, Pin and Unpin, Show Bench and Hide Bench, or Maximize and Restore. Only one of them applies at a time. While the palette hides one, the other also matches the hidden one's title, so the user finds the Command by either word.
_Avoid_: opposite, toggle, alias (when you mean the Command)

### Command Palette

**Command Palette**:
A named search, opened by its own keybinding, over the Sources selected in it, whose highlighted result the user acts on or, for a Command, runs. Each palette opens with its own Sources selected; the others can be selected too.
_Avoid_: switcher, launcher, finder, sessionizer, Go to Topic

**Source**:
One kind of thing a Command Palette searches: Topics, Sessions, Windows, Agents or Commands. Sessions offers every running Session and Session Paths for Sessions that are not running yet, regardless of Sidebar mode.
_Avoid_: provider, category, section

**Row kind**:
What one row of a Command Palette or of an Action's list is: `topic`, `settled`, `session`, `topic-session`, `session-path`, `worktree`, `muxify-worktree`, `window`, `agent` or `command`. A list's `show` names the Row kinds that it lists. A running Session is a `topic-session` when its Topic is not Settled, and a `session` in all other cases. A checkout is a `worktree` when its folder is outside the folder of its Session Path, and a `session-path` in all other cases, so the checkouts inside a bare repository's folder are `session-path` rows. A `muxify-worktree` row is a Muxify Worktree, wherever its folder is.
_Avoid_: type, category, Source (when you mean one kind of row)

**Pick list**:
The ranked list of an Action's step, such as Add a Session or Move. Each has a name in `pick_lists` and takes `show` and `tiebreak`, as a Command Palette does.
_Avoid_: picker, dropdown, menu

**Check step**:
A palette step that lists Topics and Board Sessions, or Tabs, with a box on each, before an Action on the checked ones. Choose Unbenched… and Close Tabs… start with it.
_Avoid_: pick step, mark, multi-select, selection

### Git

**Git View**:
A view of the repository in its Window's folder: its Changes, history, branches and stashes in Git View tabs, with the selected one's diff. From it, the user stages, discards and commits Changes, or lines of them, and runs lazygit's git operations on branches, commits and stashes, such as push, checkout, merge and cherry-pick. A branch goes into its commits, and a selected commit or stash shows its Diff files under them. It opens as a popup over the App Window or in the terminal's place. Each Window has its own, which shows only while that Window is the Location and is kept as it was left meanwhile. It reads the repository again by itself when the repository changes, and opens on what any Git View of that repository in its Environment last read. It does not open in a Window whose folder is in no repository, nor on an Empty Topic page; one already open stays on its folder when the Pane moves out of the repository.
_Avoid_: lazygit (when you mean ours), git panel, diff viewer

**Git View tab**:
One of the Git View's four lists: Changes, History, Branches and Stashes. Always qualified; a plain Tab is a Browser's.
_Avoid_: Tab (alone), panel, section

**Git View menu**:
A list of choices that a key opens in the Git View, each choice with its own key, such as Discard changes or Reset. A confirmation is a Git View menu with one choice.
_Avoid_: popup, dialog, sheet, palette step

**Git View prompt**:
A one-line field inside the Git View that asks for one value, as for the message of a stash. ↩ submits it and ⎋ cancels with no change. It can start with text filled in, and it can hide what is typed, as for a password. Like the Git View menu, it keeps the keyboard in the Git View.
_Avoid_: dialog, sheet, alert

**Copied commits**:
The commits that `C` copied in the Git View, for `V` to cherry-pick onto the branch you're on. They belong to the repository, not to one Window: every Git View in any Worktree of it shows and pastes them. Kept while Muxify runs, not saved.
_Avoid_: clipboard, copied commit list

**List pane**:
The Git View's left pane, holding its Git View tabs; the diff pane beside it shows the selection's diff.
_Avoid_: sidebar, Git View sidebar

**Changes**:
The files that differ from the last commit, staged or not, as the Git View lists them.
_Avoid_: working copy, status, modified files

**Diff files**:
The files the selected commit or stash changed, shown under it in the Git View; while comparing, the files that differ from the Base.
_Avoid_: commit files, changed files

**Base**:
The commit, branch or stash that W marks in the Git View. Every other commit, branch or stash selected then shows the diff from the Base to it, as lazygit's diffing mode; Changes don't.
_Avoid_: diff base, compare target, marked commit

### Configuration

**Config**:
The Muxify config file on a machine, with the Config Overrides it names merged on top: settings, in YAML sections, that control how Muxify itself behaves. An App Window uses the Config of its Active Environment's machine, or the local one when that machine has none. While more than one Environment is shown, it uses the local one, with the folders of the Active Environment's machine (Session Paths, Pick lists, the Muxify Worktrees' folder) from that machine's Config. A placing Action takes the folders of the Target's machine. It never holds what is open or shown now.
_Avoid_: settings, preferences, Muxify settings

**Config Override**:
A file that the Config names under `override`, whose settings apply on top of the Config's. A mapping merges key by key, and a list or a single value replaces the Config's whole. A later Config Override wins over an earlier one. A Config Override that does not exist is skipped, so one Config can serve every machine and each machine adds its own.
_Avoid_: include, local config, machine config, override config

**Format**:
A Config string with #{…} placeholders that sets a Sidebar line or a Window row part from the Topic, Session, Window or Pane that the row shows. Muxify expands it, not tmux. Titles and Summaries give plain text. Window left and right parts can also give the current app icon or macOS SF Symbols.
_Avoid_: template, pattern, label string, tmux format (when you mean ours)

**Ghostty config**:
The Ghostty config files that control the terminal: its fonts, theme and terminal keybinds.
_Avoid_: terminal config

**Diagnostics**:
Muxify's record of its own health on the Local machine: CPU and memory, freezes, Bursts, what the user did and what was moving at the time. It is off unless the Local Config turns it on.
_Avoid_: performance log, telemetry, metrics, profiling (when you mean Diagnostics)

**Diagnostics log**:
The files Diagnostics writes to `~/Library/Logs/Muxify/`: one log per day, and the samples taken during freezes and Bursts.
_Avoid_: performance log, muxify.log (when you mean all of it), log (alone)

**Burst**:
A stretch of at least a few seconds in which the app uses a large share of a core. The Diagnostics log records each one with what the user did and what was moving during it.
_Avoid_: spike, CPU spike, hot spot

**Update Channel**:
The feed that Muxify's updater reads: stable, which offers only Releases, or tip, which offers Tip Builds. The local Config sets it under `update.channel`; without it, a Tip Build reads tip and a Release reads stable. A beta is part of a Release's version name only, never an Update Channel.
_Avoid_: beta channel, nightly, track, ring

**Release**:
A build of Muxify that CI publishes from a `v*` tag on master, for the stable Update Channel. Its version is the tag's, such as `0.1.0-beta.7` or `1.0.0`. Not every GitHub release is a Release: `tip`, `appcast` and `cli-latest` are not.
_Avoid_: stable build, version (when you mean the build), beta (when you mean the channel)

**Tip Build**:
A build of Muxify that CI publishes from a commit of master that is good to ship, or that a person chose, for the tip Update Channel. Its version is the commit and its date, such as `a1b2c3d (2026-11-11)`.
_Avoid_: nightly, dev build, canary, snapshot
