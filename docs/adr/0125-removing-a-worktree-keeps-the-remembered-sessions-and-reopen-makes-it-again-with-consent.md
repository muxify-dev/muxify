---
status: accepted
---

# Removing a Worktree keeps the Remembered Sessions, and Reopen makes it again with consent

Remove Worktree used to delete the Remembered Sessions of the Topics that used the Worktree. The user lost the layout, the Windows and the Agents of a Topic only because the branch was done for now. A Worktree is a checkout of a branch, and Muxify can make it again from the branch. So removal now keeps the Sessions, and Reopen and Start Fresh make the Worktree again.

## Removal drops only `worktree_id`

`worktree remove` drops `worktree_id` from each Session of each Topic that used the Worktree, and keeps the rest: `worktree_path`, `worktree_branch`, the base, the directory, the Windows and the Panes. The Session then holds all that Reopen needs to make the Worktree again. The record of the Worktree is deleted, as before ([ADR 0062](0062-a-muxify-worktree-can-exist-without-a-topic.md)).

## Reopen makes the Worktree again from the branch

When Reopen or Start Fresh finds a Session whose Worktree folder is gone, the plan adds a step that makes the Worktree before it makes the Session. The plan reads the disk through an injected value, so it stays a pure function, and the executor does all the changes. A Session is one of four cases:

- **The folder is free.** The step checks out the branch at `worktree_path`. A Session whose directory is below the Worktree folder gets its directory made there.
- **Another checkout, or a folder that is not a checkout, has the path.** The step uses the next free folder, `<path>-2`, `<path>-3`, and so on. It rewrites `worktree_path`, and each directory below the old folder, in the Session, its Windows and its Panes. The report says that the Worktree moved and why.
- **The branch is checked out in another folder.** git allows one checkout of a branch, so the plan fails before any change, with an error that names the branch and the folder. The user removes that checkout or switches its branch, then tries again.
- **The branch is gone.** The step starts a new branch at the base commit of the Session. When the base is missing too, the plan fails before any change.

The executor writes a new record for the Worktree and gives its id to the Session. It runs the Worktree setup and postCreate of the project, as for any Muxify Worktree. Sessions that the user made and that have no `worktree_created` mark are never moved: they are made again only when their folder is missing. Sessions that share a `worktree_path` share the one Worktree that Reopen makes.

## Consent

Making a Worktree is a change on disk that the user did not ask for in so many words, so Reopen needs consent. It has it when `worktrees.recreate_on_reopen` is true, which is the default, or when the request says so.

- The Reopen page tells the user, for each Session, which branch it checks out and at which folder. A click on a button of the page is the request, and it always consents.
- In the app, every other way to Reopen a Topic that needs a Worktree again shows the Reopen page first: a click on a Dormant card, the palette and the Sidebar. So the app never makes a Worktree that the user was not told of, whatever the setting. The setting decides only where no page shows: the CLI, Reopen at launch and the requests of a Host's other clients.
- `muxify topic reopen` and `muxify topic start-fresh` take `--recreate-worktrees` to consent for one command.
- Without consent, the plan fails before any change, with the paths and the branches in the message and how to allow it. The failure is `worktree_recreation_refused`. It changes nothing.
- Reopen at launch has only the setting. With the setting false it skips a Topic that needs a Worktree and says nothing: the Topic stays Dormant, and the user gets it on the Reopen page, with the warning. With the setting true it writes one Diagnostics line for each Worktree it made.

## The report

The change that a request returns carries the Worktrees it made: their path and branch, and the folder they left when they moved. The CLI prints "Made the Worktree <path> again on <branch>" after the id, and `--json` has the same data.

## Protocol

The request has the optional key `recreate_worktrees`, written only when true. The reply has the optional key `made_worktrees`. The failure kind is a new value of an open set. Under [ADR 0086](0086-the-mac-app-and-the-host-server-agree-on-a-protocol-and-capabilities-never-on-a-build.md), no capability is needed: an old Host ignores the key and an old app ignores the key of the reply. The key counts in the fingerprint of the request only when true, so the fingerprints of old requests do not change.
