# The Git View reads a repository in parts, draws each as it arrives, and shares the reads per repository

> **Changes [ADR-0072](0072-the-git-view-watches-a-local-repository-and-probes-a-remote-one.md):** the 10-second read and the read on app activation no longer run in full. They run the repository probe and read only when its fingerprint changed. A file-system event in the working tree reads only Changes.

The Git View read a repository with one `/bin/sh` script of about 27 git commands run one after another. It drew only "Reading…" until the last one ended, then started the selected diff's read. With a warm disk cache that read took 0.39 s on Muxify (479 commits), 0.67 s on a 13,000-commit repository with 16,000 files, and 1.5 s on rails (93,000 commits). Lazygit opens at once on the same repositories because it reads each scope on its own and draws each panel as soon as its own data arrives. We decide that the Git View does the same.

- **Parts.** The read is split into four parts: **Changes** (the root, HEAD, what git is in the middle of, the status, and the line counts of staged and unstaged files), **Branches** (local branches with their upstream ahead and behind from `%(upstream:track)`, remote branches, the previous branch, and the toolbar's comparison, with main or master found in one `for-each-ref`), **History** (300 commits in `--topo-order`, and which are unpushed and unmerged) and **Stashes**. Two later reads follow once the lists have drawn: the line counts of untracked files, and each branch's ahead and behind against HEAD, read only while Branches is shown.
- **One read case for each part.** Each part, and each later read, is its own `GitRead` case, behind one Host Server capability (ADR 0086). The Mac sends them in parallel. A Host Server without the capability gets today's single `status` read, and the Mac takes the parts from its answer.
- **The frame draws at once.** The toolbar shows HEAD from the header's read. A pane whose part has not arrived stays blank, and says "Reading…" only after 200 ms, so a fast part never flashes a placeholder.
- **Reads are shared per repository.** Every Git View of a repository in one Environment, in any Window or App Window, shares what any of them read. Branches and Stashes are shared by every Worktree of the repository. Changes and History are kept for each Worktree. Parsed and highlighted diffs are shared too. A Git View opens on what is known, then reads again. The reads live in memory only, at most 8 repositories and about 100 parsed diffs per Environment, and are dropped when the App Window's Environment link changes.
- **What reads again.**
  - Each write reads the parts it can change:
    - stage, unstage and discard read Changes;
    - commit and amend read Changes, History and Branches;
    - stash reads Changes and Stashes;
    - checkout, merge, rebase, reset, cherry-pick, pull and fetch read every part.
  - A file-system event in the working tree, outside the git directory, reads Changes. One in the git directory reads every part. A Host's `repository` subscription carries no paths, so its events read every part.
  - The 10-second timer and app activation run the repository probe and read only when its fingerprint changed.
- **Reads never write to the repository.** They keep `GIT_OPTIONAL_LOCKS=0`, and Muxify writes no commit-graph.

## Considered Options

- **One script with its commands run in parallel inside it.** Rejected: no protocol change, but the Git View still draws nothing until the slowest command ends.
- **One request whose answer streams the parts back in turn.** Rejected: it saves round trips over SSH, but the ordering and the cancelling of parts would live inside one request. Parallel requests on the Host Server's channel already work.
- **Write a commit-graph when a repository has none**, as `git gc` does. Without one, `log --topo-order` and `%(ahead-behind:HEAD)` walk the whole history: 466 ms on rails, against 5 ms with one. Rejected: Muxify does not write to a repository unless the user asks it to. History arrives later on such a repository instead, and no longer delays Changes.
- **Let `git status` write the index**, as lazygit's file refresh does, so the next status is faster. Rejected: it takes `index.lock` while Agents run git, and it wakes the file-system watcher again (ADR 0072).
- **Drop the untracked line counts and the per-branch ahead and behind**, as lazygit does by default. Rejected: they stay, read after the lists have drawn.

## Consequences

- The Git View's reads are MuxifyCore code that runs on both machines, so a Host gets the parts once its server has the capability. The release adds the capability, the fallback for older servers, and protocol fixtures.
- A part can fail on its own. Its pane says why, and the other parts still show.
- The Diagnostics log records the time to the frame, to each part and to the diff, which is how the targets are checked.
