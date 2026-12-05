# Git View

The Git View shows the git state of the shown Pane's checkout in the Terminal's place. The user reads Changes and diffs, History and Branches, and runs git operations with single keys: checkout, stash, discard, merge, rebase, reset, cherry-pick, fetch, push and pull.

Suites: `git_view_loop` `git_view_remotes` `diagnostics` `perf_redraw`
Guards: `Sources/Muxify/Git/*` `Sources/Muxify/UI/Git*` `Sources/Muxify/UI/HeaderGitButton.swift` `Sources/MuxifyCLI/TopicGit.swift` `scripts/verify/git_view_fixture.py`

## Sub-features

- `open-diff` opens the Git View, shows Changes with their letters, a file's diff, History, and a comparison with a marked base. Swift tests prove it (`GitViewTests`); `e` from a scrolled diff is a step of `git_view_loop`.
- `changes` discards, resets, stashes and pops, with the Agent guard. Swift tests prove it (`GitViewKeysTests`, `GitViewTests`).
- `branches` checks out a branch (a row of the `seam:git` check in `git_view_remotes`) and goes to another Worktree (a step of `topics_worktrees_sidebar`). Swift tests prove the delete menus, the remote delete among them (`GitViewKeysTests`, `GitViewPartsTests`).
- `loop` walks the Git View's journey: a change opened in the editor, also from a scrolled diff, staged and committed, a new branch, and a merge that conflicts and is concluded (`git_view_loop`).
- `remotes` fetches, pushes and pulls, and asks for a passphrase hidden (`git_view_remotes`).
- `redraw` checks that j in Changes and in a diff, a scroll of a diff, and a tab shown again draw only the rows they change (rows of `perf_redraw`).

## How to get to it (user POV)

- Press the Git icon in the header, or its keybind.
- Press `1` for Changes and `2` for History. Use the single-key operations that the Git View lists.

## Driving it with the verify harness

Preconditions:

- The baseline in `README.md` holds.
- `scripts/verify/git_view_fixture.py` makes the repositories and remotes inside the Sandbox. Fixture commits do not use the user's signer (`harness` checks this).

- **Run the journey suite.** Run `make verify SUITE=git_view_loop`. The last lines say `all passed`.
- **Send a key to the Git View in a check.** Call `self.key('<key>')` from the fixture in `git_view_fixture.py`. It runs `sandbox.act('action', 'git-view', '<key>')`, with no real key press. Answer a prompt with `act('set', 'git-prompt-field', text)` and `act('action', 'git-prompt', 'enter')`.
- **Prove a git operation.** Read the repository state with `git` in the fixture's directory, and assert it beside the rows that the Git View shows.

## Gotchas

- `git_view_loop` and `git_view_remotes` share `git_view_fixture.py`. A change there runs both.
- `git_view_remotes` serves its remote from the Sandbox. It needs no network.
- A Git View change that also changes text sizes can break `interface_font_size`, which measures Git View rows at size 18.
