---
status: accepted
---

# An open Topic shows one list of Topic Windows, and the Window keys count them

A Topic that works in two folders has two Sessions, such as `gs/fix-reward-drop` and `client/fix-reward-drop` ([ADR 0047](0047-topics-group-sessions-not-repositories.md)). The open card showed a Session heading above the Windows of each Session. ⌘1…⌘9, Next Window, Previous Window and Last Window stayed in the current Session, so two Windows of one card had ⌘1, and a key did not go from a gs Window to a client Window. A New Window opened in the current Session, in the active Pane's folder: no step asked for a folder. `muxify window new --topic` failed when the Topic had more than one live Session. The user had to think about Sessions to work in two folders, though the Sessions only hold the folders.

## Decision

- **Topic Window.** A Window as an open Topic shows it: a name, a Folder label and its Panes. It is a tmux Window of one of the Topic's Sessions. tmux, the state database, the Remembered Sessions and the Host Server's `session` events do not change. [ADR 0001](0001-tmux-is-the-source-of-truth.md), [ADR 0028](0028-topic-records-live-outside-tmux.md) and [ADR 0044](0044-an-app-window-has-one-location-and-an-intent-changes-it.md) stay.
- **One flat list.** The open card of a Topic on the Board lists its Topic Windows with no Session headings. The order is the order of the Sessions (`topics.session_order`), and in each Session the tmux Window index. It is the order that `select_next_topic_window` uses already. A new Window in an earlier folder moves the keys of the Windows after it.
- **Folder label.** Each row shows the Session base name of its Session, such as `gs`, `client` or a Worktree's launch name. The label names the folder where the Session started. A `cd` in the Window does not change it: the Window's Summary shows where the shell is. When two Sessions of the Topic have the same base name in one folder, the second one's rows show `gs 2`.
- **The Window keys count Topic Windows.** On the Board, ⌘1…⌘9, Next Window and Previous Window go through the Topic Windows of the Active Topic. Last Window is the Topic Window that the App Window showed before the current one, kept by Muxify per Topic, because tmux keeps `last-window` per Session. In Sessions mode and for a No Topic Session, the keys count the Windows of the current Session, as before.
- **New Window in….** A new Action, `new_window_in`, with one choose-a-row step ([ADR 0014](0014-every-action-runs-in-the-palettes-view.md)). The rows are the Add a Session rows ([ADR 0045](0045-add-a-session-ranks-one-list.md)). With an empty field they come in tiers: the folders of this Topic in card order, then the other checkouts of the Topic's repositories, then the other Session Paths by Last visit, then `~`. When the user types, the score ranks them, and "in this Topic" is the first tiebreak. ↩ opens a Window in the Topic's Session for that folder. When the Topic has no Session there, Muxify adds one, as Add a Session does, and the Window is its first Window. ⌥W, New Worktree, gives the "New Worktree from" step of Add a Session. New Window (`new_window`) still opens a Window in the current Session.
- **One folder is one Session.** New Window in… does not offer a second Session in a folder that the Topic has. When the Topic has two Sessions there, the row uses the Session of the current Window, else the Session that was added first. Add a Session, `muxify topic add-session` and `muxify window move --new-session` can still make a second Session in a folder.
- **The CLI.** `muxify window new --dir <path>` finds or adds the Topic's Session for `<path>`, with the same rule. With `--dir`, `--topic` does not fail for a Topic with several Sessions. Without `--dir`, `window new` does what it did.

[ADR 0047](0047-topics-group-sessions-not-repositories.md) is amended: in a Topic, the user adds folders, and Muxify adds the Sessions for them.

## Considered Options

- **One tmux Session for each Topic, and each Window keeps its own folder.** Rejected: tmux keeps the current Window and the Zoom per Session, so the Mac and the phone on one Topic would show the same Window. The Sessions and the Remembered Sessions would have to merge, and ADR 0047 and ADR 0073 would go.
- **One tmux Session for each Topic Window.** Rejected: `prefix s` would list one Session for each Window, and `prefix c` in another terminal makes a second Window that Muxify must hide or break out.
- **Muxify owns the layout, and tmux only keeps each Pane's process.** Rejected: it overturns ADR 0001, and Ghostty attached to tmux loses the Panes and the split keys.
- **Keep the Session headings, and make only the keys cross Sessions.** Rejected: a key would go to a row under another heading, and the headings would still ask the user to think about Sessions.
- **New Window in… offers a second Session in a folder of the Topic (⌘↩).** Rejected: a second Window in the folder does the same, and two Sessions in one folder give two labels for one folder.
- **The Folder label follows the shell's current folder.** Rejected: the label would change on each `cd`, and it would differ from the folder that `topic exec`, `topic status` and the Worktree use.
- **A setting that keeps the per-Session keys.** Not added. In a Topic with one Session the keys do the same as before.

## Consequences

- In a Topic with several Sessions, ⌘3 can open another Window than before. This is the one change that the user feels, and the release notes name it.
- The Session still shows in Sessions mode, in the palette's Sessions Source, in Rename Session, Kill Session and Move Session, and in `prefix s` of another terminal. A Window row has Close Window and Move Window, as before.
- When the last Window of a folder closes, tmux ends its Session, and the folder leaves the card, as ADR 0047 says for a closed last Window.
- Muxify Mobile and the Host Server's `new_window` request with a folder come in later work, behind the capability `topic-windows` ([ADR 0086](0086-the-mac-app-and-the-host-server-agree-on-a-protocol-and-capabilities-never-on-a-build.md)). Until then the phone shows Session headings, and the Mac and the phone look different.
- **The capability `topic-windows`.** It covers the `directory` key of the `new_window` command of an `environment` request. The Mac declares it. A server that did not get it from the client answers `unsupported` to a `new_window` with `directory`, because an older Host Server would ignore the key and open the Window in the current Session with no word. The Mac sends the key only to a server that declared it, and hides New Window in… on a Remote App Window whose Host Server did not. The CLI has no remote path: `muxify window new --dir` runs the service in its own process on its Host.
