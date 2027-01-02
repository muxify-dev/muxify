---
# green-main 3 - a copy of muxify-dev/muxify-mobile .agents/skills/green-main/SKILL.md @ 2ba24c0; fix it there, then run scripts/shared-scripts update.
name: green-main
description: "Only when the user types /green-main. Check the whole default branch, repair what is red, and mark the commit that is good to ship."
disable-model-invocation: true
---

# green-main

A landing runs only the checks that its change needs. So the default branch
can be red for a time. This skill runs everything, finds what the landings
missed, and brings the branch back to green, also when its name is `master`. A
**good commit** is one where the **full run** passed. It is the safe one to
release, and the user can still decide to release another. The user can also
mark a commit by hand. Such a mark tested nothing, so it makes no good commit.

The repository tells which full run it has:

- **Its own**: `docs/verify.md` has a "Full run" section, and
  `scripts/good_to_ship.py` exists. You start the run, and the script shows
  its result to everybody as the commit status `good-to-ship`.
- **The CI**: the repository has none of its own, and a CI tests the default
  branch. Read its result. Write no status and no issue, because the branch
  belongs to a team that did not ask for them.

With neither, stop, and tell the user that this repository has no full run.

A full run can **report itself**: the "Full run" section says so when its
command claims the newest commit and writes the status and the issue. Then
start that command in step 1, leave out the other commands of
`good_to_ship.py` in steps 1 to 4, and read its commit and its failures from
its output.

A repository that ships more than one thing has **parts**, listed in
`scripts/ship-parts.ini`. `python3 -I scripts/good_to_ship.py parts` prints
them, with the full run command of each. Each part has its own claim, mark and
issue. Do the steps for the part that the user named, or else for each part
whose `last-good` is missing or has changes behind it, one part after the
other. Give `--part <name>` to every command of `good_to_ship.py` below. In
step 4, only the commits that changed the part can have brought its failure.
A change outside every part takes no mark away, so name such files in the report.

## Steps

1. **Claim the run.** With its own full run, fetch, make a worktree on the
   newest commit of the default branch, and run
   `python3 -I scripts/good_to_ship.py claim` in it. When another run has the
   claim, tell the user who and since when, and stop. With the CI, take the
   newest commit of the default branch where the test jobs ran to their end.
   Checks by bots and skipped jobs are no tests. Say in the report which newer
   commits have no result. When none of the last 20 commits has one, tell the
   user that this CI does not test the default branch, and stop. Done when you
   have one commit, and the claim where there is one.
2. **Do the full run** in that worktree, with
   `python3 -I scripts/good_to_ship.py claim -- <the full run command>`. A
   claim ends after an hour, and this form renews it until the command ends.
   With the CI, read each job. Done when every suite has a result: passed,
   failed, or did not run and why. A suite that did not run is not a pass.
   In your own full run, find out why and run it again, and treat it as red
   when it still does not run. With the CI, report it, and go to step 6 when
   nothing is red.
3. **When all passed**, run `python3 -I scripts/good_to_ship.py good
   <commit>`, close the issue of the last red run when this run shows that all
   in it is repaired, and go to step 6. With the CI, only go to step 6.
4. **When something is red**, list each failure in one issue, new or already
   open, and run `python3 -I scripts/good_to_ship.py red <commit> <issue>`.
   With the CI, the list goes in your report, and you make a worktree only
   when a cause needs a local run. Then find the cause of each: the test, the
   environment, or the landing that brought it. For a landing, test the commits
   between the last good commit and this one. When `last-good` says that its
   mark was set by hand, look for an older commit whose full run passed. With
   no good commit yet, prove
   only whether the newest landing brought it. Done when each failure has a
   cause that you proved with a run.
5. **Bring it back to green.** Each repair and each revert lands with the
   `land-on-main` skill, so the merge policy decides about it too. In a repository
   that does not land once, it goes by its own rules for a PR, or by the
   Definition of done in your instructions.
   - Repair first. When no picked check covered the fault, correct the map of
     `scripts/pick-checks`, where there is one, in the same landing.
   - Revert the landing after two repairs that failed, by you or by others, or
     when a repair needs a new design. A repair failed when the fault
     it was for is still red in the full run. The revert takes those repairs
     out too. This comes before the rule of `land-on-main` to stop for a new design.
   - Ask the user when the repair changes what the product is meant to do. The
     issue, or your report with the CI, then has the cause, the options and
     what you measured.
   - Leave the revert to the author when the landing changed stored data or
     later work builds on it. Tell the user what to ask the author: the user
     writes to people, you do not.

   Then do the full run again from step 1, on the new commit. Done when a full
   run passed, or each failure left waits for a person. When a repair waits for
   the go, say that `/green-main` is due again after the merge.
6. **Report** the last good commit and its age, what was red and which landing
   brought it, what you repaired or reverted, and what waits for whom. Remove
   the worktree you made, unless a PR from it still waits.
