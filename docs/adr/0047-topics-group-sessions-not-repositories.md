# Topics group Sessions, not repositories

A Topic can contain several Sessions in the same repository, across its main checkout and other Worktrees or in the same folder. Membership is about Sessions, so repository or folder identity must not limit it; this supersedes the one-Session-per-repository restriction in [ADR 0030](0030-a-repository-is-one-project.md).

Topic-associated Sessions retain the naming shape `<session_name>/<topic-slug>`. Adding an existing Session uses its real name as the base: `debug` becomes `debug/fix-payments`, regardless of its folder. Moving between Topics replaces the Topic suffix instead of stacking suffixes. Duplicate names are disambiguated before the slash with the first available number starting at 2: `debug+2/fix-payments`, `debug+3/fix-payments`; existing Sessions are not renumbered.

Moving a Window or Pane into a Topic chooses the Topic and then its destination Session, with an option to create another Session. Skip the Session picker when there is exactly one suitable destination; repository or folder identity must not silently choose among several Sessions.

Moving a Window or Pane out of a Topic explicitly chooses a No Topic destination Session or creates a new one; it does not infer a destination from the repository. A new destination starts in the source Window or Pane's current directory and uses its Session's base name, adding the destination Topic suffix when applicable and `+x` on collision.

Add a Session offers running Sessions and Session Paths. Picking a running Session moves it into the Topic; picking a Session Path creates a new member there, even when another member already uses that folder. Creating a new Worktree remains explicit opt-in, never a side effect of grouping Sessions.

> **Update 2026-12-06:** [ADR 0128](0128-an-open-topic-shows-one-list-of-topic-windows-and-the-window-keys-count-them.md) amends this. In a Topic, the user adds folders with New Window in…, and Muxify adds a Session for a folder only when the Topic has none there. Add a Session can still add a second Session in a folder.

Removing membership restores the Session's base name, including Keep during Settle or Forget, with the first available `+x` on collision. A Worktree Session takes its Worktree's launch name instead, as [ADR 0073](0073-a-worktree-session-leaves-its-topic-under-the-worktrees-launch-name.md) amends. Reopen preserves remembered names when available, including existing numeric suffixes, and allocates `+x` when occupied; it never adopts an unrelated Session with the same name.

Keep leaves the original Session's identity intact. If Reopen creates a new Session while that original is still running, the recreated Session gets a fresh identity rather than aliasing the original.

A Topic has no Home Project or replacement Home Session. Each remembered Session has its own identity, name, launch directory and restoration details; an empty Topic stays empty instead of creating a fallback Session from a home folder.

Rename Topic changes its slug and the managed suffix of its live and remembered Sessions, preserving their base names. A slug stays reserved while its Topic record exists, including while Settled. Renaming does not rename Git branches or Worktree folders. Rename Session inside a Topic edits the base name, not the suffix. External tmux renames remain authoritative and do not end membership; Muxify does not enforce its naming convention through background renames.

Settle and Forget default every live Session to Kill, also when an Agent works in it. The confirm step lists each working Agent under its Session as "will stop", and the kill still needs ⌘↩. Keep is an explicit choice per Session; it removes membership and restores its base name as described above. Kill is the palette's preset, not the request's: a request that names no choice for a Session keeps it, so a `muxify://topic/settle` URL never stops a process, and the CLI stops one only with `--kill-sessions`, as ADR 0039 requires.

> **Update 2026-10-25:** The default was Keep. Kept Sessions lose their Topic and their suffix, so after a few Settles the user had many No Topic Sessions and could not tell which Topic each came from. Kill loses nothing that Reopen needs, because Settle saves the layout first.

Stopping a Session or closing a Window updates the Topic's saved layout to the state the user left. Reopen must not resurrect individually stopped Sessions or closed Windows by retaining an older layout. The proposed policy of remembering every missing Session until an explicit Remove was rejected.

An observed, confirmed stop of the last individual Session makes the Topic Empty. Losing the tmux server or its connection is different: keep the last successfully saved layout instead of replacing it with an empty one. Settle also deliberately preserves the layout before executing its explicit Kill choices, so the Settled Topic can be Reopened.

Use the simplest conservative boundary: confirmed Muxify Kill actions and removals observed through a complete inventory from the same running server update the saved layout; unavailable or absent servers do not prove closure. Unknown disappearances preserve the last saved layout. Do not add durable server-side instrumentation to distinguish an unobserved external last-Session kill from server loss. Never reconcile old layouts against a different server incarnation or an initial reconnect inventory as if absence proved the user closed them.

> **Update 2026-10-27:** This boundary applies to Sessions, not to the Windows of a live Session. Windows were kept the same way, and that made copies. After a tmux restart, Reopen made each remembered Window under a new id. The first save then found no live Window with the old ids, kept the old entries and added the new ones. Each restart doubled the Windows of a Topic. Now a live Session's Windows are the Windows that tmux lists for it. When a Session is live, tmux lists all of its Windows, so an absent Window does not come from a server loss. Records that have copies from earlier restarts correct themselves at the next save of the live Session.

The beta does not retain legacy terminology as compatibility aliases. `scripts/migrate-topic-sessions.sh` converts local Topic records instead of a legacy reader in the app. It supports dry-run and backups, reads tmux inventory without changing live Sessions to recover running members' names, and explicitly reports folder-derived name fallbacks for remembered Sessions that are no longer running. See [Topic records](../topic-records.md).
