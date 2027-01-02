---
# land-on-main 8 - a copy of muxify-dev/muxify-mobile .agents/skills/land-on-main/SKILL.md @ 37f1525; fix it there, then run scripts/shared-scripts update.
name: land-on-main
description: "Land finished work in a repository that lands once (its merge policy is `ask`, or it has `.agents/skills/land-on-main`): an agent that did not write the change checks the whole branch, writes its PR, and merges it or asks for the go, as the merge policy says. Use when the work on a branch is built, when the user says to land it, or when they give the go for a PR that waits."
---

# land-on-main

A **landing** brings a whole feature to the default branch, once, in one PR.
The **lander** is the agent that does it, and it did not write the change:
the author reads the code they meant, and the lander reads the code that is
there. The **merge policy** decides if the lander merges, or asks the user for
the **go**, their yes to the merge. `merge-policy` prints it. With no such
command, or no answer from it, the policy is `ask`.

## Steps

1. **Check that the repository lands once**: its policy is `ask`, or it has
   `.agents/skills/land-on-main`. In any other repository, stop, and follow
   its own rules for a PR, or the Definition of done in your instructions. Only
   a user who asks for a landing there by name changes that. When the user gave
   the go for a PR that waits, start at step 7. Otherwise **take the role.**
   When you wrote no part of the change, you are the lander. When you wrote a
   part, start a fresh sub-agent as the lander, not a fork of you. Give it the
   worktree, the request in the user's own words, the decisions the user made,
   the checks you ran, and this file, to follow from step 2 to the end of step
   6, and through [the upload](#the-upload) when it merges. Its report comes to
   you, so pass its question on to the user. With no way to start a sub-agent, land it yourself, write in the PR that its author
   checked it, and ask for the go under every policy. Done when one agent has
   the role.
2. **Read the whole change**, from the merge base with the default branch to
   `HEAD`, against the request. Write down what it can break. When a part
   [lands alone](#what-lands-alone) and the branch has more than that part,
   stop, and say how to split the branch. When the work has a branch in more
   than one repository, read [`SETS.md`](SETS.md) now. Done when each changed
   file belongs to the request, or is on your list of what nobody asked for.
3. **Bring the branch up to date.** With `ask`, always rebase onto the newest
   default branch. With another policy, rebase when git has a conflict, or
   when you judge that the newer commits can change the result of the checks.
   Solve a conflict when the intent of both sides is clear, and ask the user
   when it is not. A rebased branch needs a push with `--force-with-lease`, at
   the time that step 4 gives. When another person has commits on the branch,
   merge the default branch into it instead. Done when git can merge the branch with no conflict.
4. **Run the checks.** [Find them](#the-checks), run them on the last commit,
   and handle each failure [by its cause](#a-failed-check). When you change
   the code, run again each check that the change can affect. Done when each
   required check passed, or its failure is one that the table lets you name
   and leave. Push the commit after the quick checks and before the slow ones,
   so that step 5 can start. A check that posts its result to the commit, such
   as `make local-check`, needs the commit on GitHub first.
   A result that the author has for this same commit counts. While a check of
   the author runs, wait for it before you change a file. When you already know
   that you will change the commit, ask the author to stop that check, and wait
   for the check when you cannot ask.
5. **Open the PR**, or update the one that exists. Open it while the
   slow checks of step 4 still run, so that the CI works at the same time. When
   they take less than about two minutes, or when you already know that you will
   change the commit, finish that first. Write its body with the `pr` skill. You judge this
   PR: steps 2 to 4 are your assessment, so make no debrief for it. Where you
   do not have that skill, say what changed, how to undo it, and what does not
   come back. The evidence names each required check with its result, each
   check you added, and what did not run and why. Where the repository has
   `scripts/ios-testflight`, the body also has the part
   [What we release](#what-we-release). While a check, the CI or a
   judge still works, the verdict is "👀 look first", with that as the reason,
   and the 🔬 verification says what is proven so far and names what still runs.
   Write the final verdict and verification when they are done. Then wait for the CI. A failure
   there goes through the same table. For each failure of the CI, or of a
   `local/` status, that the table lets you leave, give the body this line,
   all on one line. A script can read it there, and a new commit needs a new
   one:
   ``Left red: `<check>` at <commit>: <link to the run or issue that proves it is flaky or known>``.
   It covers a check that failed or timed out. Start one again that was
   cancelled or did not start.
   Done when the body describes the last commit, each check of step 4 is done,
   and the CI is green on it, or the PR names each failure left, or says that the
   repository has no CI.
6. **Merge or ask**, by the policy:

   | Policy | The lander |
   |---|---|
   | `ask` | asks for the go |
   | `ask-on-any-risk` | merges when the verdict is "✅ rather safe", else asks |
   | `ask-on-big-risk` | merges when the 🚪 door and the 🔬 verification are green, else asks |

   When the default branch moved after the checks, `ask` has its own rule in
   step 7. With another policy, look at the newer commits. The results still
   count when git has no conflict and those commits cannot change a result,
   also where the project asks for a rebase before the checks. Name those
   commits in the PR. Otherwise go back to step 3.

   Two rules come before the table. A PR that ends a feature toggle needs the
   go under every policy. When you changed product code in step 4, you are an
   author too, so after step 5 a fresh sub-agent judges the PR (the `debrief`
   skill, "Second judge"). Where you do not have that skill, give it the
   request, the PR and the worktree, and ask what can break and if the verdict
   is right. Product code is every file that the change delivers,
   also a script or a skill, but not a test. When the judge finds only small
   faults that break nothing for a user, name them in the PR and go on to the
   table, with the judge's verdict. When you cannot start a sub-agent,
   end with a report that asks for the judge: the agent that started you starts
   it, and merges or asks by the table.

   To merge, use [the repository's method](#the-merge-method). When your tools
   deny the merge, ask for the go, and name the denial as the reason. To ask,
   give the PR, what changes for its users, what no check covered, each failure
   you left, and the first reason to look. End with `BLOCKED: <PR> — land it?`.
   The go is the user's answer to that question. Their earlier request to land
   the work starts a landing, and is no go. Done when the PR is merged, or the
   question is with the user.
7. **After the go**, any agent can finish, the author too. Look at the default
   branch again. With `ask`, when it moved, rebase, run the required checks
   again, push, and write their results in the PR. Wait until the CI is green,
   where there is one. A failure goes through the table, and when one is left
   that the user did not see, ask again. The go covers the change that the
   user saw, so a rebase with no conflict needs no new judge. When a conflict
   or a repair changes product code, a lander reads it and asks again. Wait
   for each review that the repository requires, then merge. Done when the PR
   is merged.

Right after the merge, [upload the landing](#the-upload), where the repository
has `scripts/ios-testflight`. Then the agent that made the worktree removes it,
with its branch, also on the remote. Before it deletes the remote branch, it
gives each open PR that has this branch as its base the default branch as the new base:
`gh pr list --base <branch>`, then `gh pr edit <PR> --base <default branch>`.
GitHub can close a PR when its base is deleted.
When you rebased or amended the branch, give that agent the old and the new
commit, because a branch on top of it needs them for its own rebase.
Where the repository has `scripts/good_to_ship.py`, run its `last-good` after
the merge. When it names no commit, or one that is more than a day old, propose
`/green-main` to the user in your report, unless they said no to full runs.
Where the repository has `scripts/ship-parts.ini`, do this for each part that
the landing changed: `last-good --part <name>`.

## The checks

Use the first of these that the repository has:

1. **`scripts/pick-checks`.** Run it. Each check it prints is required, also
   one that you are sure cannot fail. Add the checks that it cannot know, such
   as those of a screen that uses a changed component. For an `UNMAPPED` file,
   decide what covers it, and say so in the PR. For a copy of a shared file,
   `scripts/shared-scripts check` covers it: the tests are with the original.
2. **`docs/verify.md`.** Its light check is required. Choose from its suites
   each one that can see what you wrote down in step 2, and say why.
3. **The CI file, the `Makefile` and `AGENTS.md`.** All of the PR's CI is
   required. Before the push, run the quick checks that these files name, so
   that the CI does not fail on a small mistake. With no CI, run every check
   that they name.

When no check covers a changed behaviour, add a test where the repository has
tests of that kind. Otherwise the PR says so.

What the repository's own rules require before a merge is required here too.
One exception: when only the default branch moved, step 6 decides if the results
still count, also where such a rule asks for a new run.
A status whose name starts with `local/` comes from `make local-check`: run
it when the last commit has no result of it. It refuses a branch that is
behind the default branch. When step 3 let you leave the branch behind, run
`make local-check BEHIND=1`, where the repository has that.

## A failed check

First prove the cause. A flaky check passed and failed on the same commit. A
known failure also fails on the default branch, in a run that you can name.
Compare the tests that failed, not only the check: one check can hide a new
failure behind a known one. Then the new one is a failure of its own. Run a
flaky `local/` check again, because that can turn it green.

| Cause | Do |
|---|---|
| The test or the environment is wrong | repair it |
| The product is wrong, and the cause is clear | repair it. A small choice in the repair is yours: list it in the PR as a decision by the agent |
| The product is wrong, and the repair needs a new design | stop, and ask the user |
| Flaky or known, and the change does not touch what it tests | name it in the PR, and go on |
| Flaky or known, and the change touches what it tests | repair it by the rows above, or stop and ask the user |

A fault that you found by reading, and that no check shows, goes through the
same table when the change brought it. When the request does not say what the
product must do there, name the gap in the PR and in your question. A small
fault that you find after the checks passed, and that breaks nothing for a
user, can stay: name it in the PR.

## What lands alone

Some changes cannot be taken back by a later repair. Each one lands in a PR of
its own, before the rest of the feature, after every check that the project
has. A `LANDS-ALONE` line of `scripts/pick-checks` names a file of such a change:

- a migration of stored data,
- a change that deletes or rewrites the data of a user,
- a change of the protocol between programs that people update at different
  times.

The rest of the branch then continues on top of it.

## What we release

Nobody reads a risk report before the upload, so the PR tells the risks. Write
`## What we release` in the body, in the user's words:

- **Changes:** what is different for the user of the app.
- **Can break:** what you wrote down in step 2, each failure you left, and what
  no check covered. Where the repository has `scripts/release_risks.py`, run
  `python3 -I scripts/release_risks.py` on the pushed commit, with
  `--part <the iOS app>` where it has `scripts/ship-parts.ini`. Add what it shows
  that this build also brings: landings with no full run, and failures left red.
- **Check on the iPhone:** the steps that prove the change in the real app, and
  what the user must see.

When the landing changes no file that goes into the iOS app, write only
"Nothing: the iOS app stays the same."

## The upload

A landing that changes the iOS app goes to TestFlight right after its merge. The
agent that merged it uploads it. Do not ask for a yes, and do not show a risk
report: the merge policy decided, and the PR tells the risks. This is only for
the commit of the landing. For every other upload, ask the user first.

1. Check out the merge commit in a worktree with no changes, also when the
   default branch has newer commits: `gh pr view <PR> --json mergeCommit`.
2. Run `make testflight LANDING=<PR>`. It stops when the commit is not that
   merge, or when the PR has no "What we release". It can wait for an approval
   of the key on the user's phone. That is no question about the release.
3. Report the version and the build number, with "Check on the iPhone" from the
   PR. When the upload fails, the landing is still done: repair a cause that is
   clear, or report it. Leave the upload out when the app has no record in App
   Store Connect yet, and say so.

## The merge method

`docs/verify.md` names it. Where it does not, use the method of the last PRs
that people merged in the repository, or squash when there is none. With
"Rebase and merge", each commit stays on the default branch, so first join each
repair with the commit that it repairs.
