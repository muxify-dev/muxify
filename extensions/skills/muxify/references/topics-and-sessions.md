# Topics and Sessions

A Topic is one thing the user wants to get done. It groups Sessions, and its Sessions can be in different repositories, such as a backend and a client changed for the same fix. Your Session is one of them. Each Session has Windows, and each Window has Panes.

## See every Topic and Session

- `muxify environment show` prints every Session in tmux order and the user's Board in the order that Muxify shows it: the Pinned cards, the In Play places, the Guests and the Bench, then the No Topic Sessions. Each card has its mark, and each Topic has its Note, Tags and state (live, Dormant or Empty). With `--json`, a card names its Sessions by id. It does not give Windows or Panes: use `topic show` for those. Use it to see which Topics are In Play, or which Agent waits for an answer.

## See the whole Topic

- `muxify topic show` prints the Topic's id, label and Tags, and each live Session's name, folder and branch. With `--json`, also its Windows, Panes and Agents.
- `muxify topic status` prints `git status --short --branch` for each Session. Use it before you report work as done, to find changes in the other repositories of the Topic.
- `muxify topic diff` prints one patch of the Topic's work in every Session, since each Session's base. `--stat` gives a summary. Use it to review the full change, not only your repository's part.
- `muxify topic exec -- <command> [<argument>...]` runs the command once in the folder of each Session, all at the same time, and prints each output under a `==> <session> <==` line. It types nothing into a Pane. Use it to run the tests or the build of every repository of the Topic. `--session` runs it in one Session.

## Add to the Topic

- `muxify window new -- <command>` makes a Window in your Session and runs the command there. Use it for a process that must keep running, such as a dev server or a watcher, so the user can see it and stop it. It prints the new Window's id.
- `muxify window new --dir <dir> [-- <command>]` makes a Window in the folder `<dir>`, in this Topic's Session for it. When the Topic has no Session there, it adds one, and the Window is its first. Use it to work in a second folder of the Topic, in one step. A relative `<dir>` starts at your folder.
- `muxify topic add-session <dir>` makes a Session in another folder for this Topic. `--worktree` makes a new Worktree on a new branch named from the Topic, so your work does not change the user's checkout. `-- <command>` types the command into the new Session's shell, so an Agent starts there in one Window: see "Start an agent in a new Session" in [agents.md](agents.md).
- `muxify window move` moves a Window to another Session or Topic.
- `muxify session move --topic <id|label>` moves a whole Session into an open Topic. `muxify session move --new-topic ["title"]` moves it into a new Topic, which is a Guest. A new Topic from a Board Session, a Session in no Topic that has a card on the Board, takes that card's place. `--session <name|id>` names the Session, else your own Session moves.

## Worktrees outside a Topic

- `muxify worktree create <name> --no-open` makes a Muxify Worktree of the repository you are in, on the branch `<name>`, with a No Topic Session `<repository>/<name>` in it. The project's `.worktree.json` copies files into it and runs its postCreate hooks in that Session's first Window. Leave out `--no-open` only when the user wants to see the new Session now.
- `muxify worktree init` writes a `.worktree.json` with every key and commented examples to the top folder of the checkout you are in. It refuses when the file is already there.
- `muxify worktree list` prints the Muxify Worktrees of this repository: name, branch, `clean`, `dirty` or `missing`, path, the Sessions in it and its Topic. `--all` lists every repository's.
- `muxify worktree remove <name>` runs the preDelete hooks and removes the Worktree. The branch stays. Ask the user first, most of all for `--kill` or `--force`.

## Change the Topic

`topic rename`, `topic note`, `topic tag`, `topic pin`, `topic move`, `topic choose-in-play` and the `mark-read` and `mark-unread` verbs change how the user sees their Topics. Run them when the user asks. `topic pin` and `topic unpin` also take a Board Session (`--board-session <id>` or `--session <name>`), and Unpin puts the card at the end of the Guests.

`topic settle` marks the Topic as done. Without flags it keeps the Sessions and Worktrees. With `--kill-sessions` it stops every process in them, and with `--remove-worktrees` it removes the merged Worktrees that the Topic made. Ask the user before you settle.
