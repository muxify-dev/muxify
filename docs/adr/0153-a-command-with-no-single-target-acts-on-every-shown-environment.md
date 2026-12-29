# A Command with no single target acts on every shown Environment

Decided on 2026-12-29, at Gleb's request.

> **Changed by [ADR-0156](0156-a-block-after-the-title-names-the-host.md):** the Host's name is in a block after the row's title. It is not in grey in the details.

> Changes one rule of [ADR-0142](0142-the-terminal-follows-the-locations-environment.md): not every Action of the store goes through the Active Environment's link. Changes one rule of [ADR-0149](0149-each-place-names-the-host-of-what-it-shows.md): the path of a step that covers every shown Environment names no Host. Follows [ADR-0150](0150-a-placing-action-puts-the-new-thing-on-the-target.md).

With several Environments shown, Mark All as Read, Forget Settled Older Than… and Remove Worktree reached only the Active Environment. The one Board shows the cards of every machine, so the user read "All" as all of them, and had to visit each machine to finish one job.

## Decision

These rules apply to Mark All as Read, Forget Settled Older Than… and Remove Worktree while more than one Environment is shown. With one, each Command looks and says what it did before, and Forget Settled still sends its list, so the machine forgets exactly the Topics that the user reviewed.

- **The Command acts on every Shown Environment**, with no picker. An Environment that is hidden in the Environment menu gets nothing.
- **A machine that is not live, or does not serve the Command, is left out.** The Command acts on the others and names the one it left out, with the reason. A left-out machine gets no request, now or later.
- **Each machine gets a request of its own**, all at the same time. A failure on one stops no other, and one alert names each machine that failed.
- **A Command shows when any machine has something to do**, and the Active Environment runs no other edit.
- **Forget Settled has one list**, the oldest first over all machines. The request carries the id and the Settled time of each listed Topic, and the machine forgets only a Topic that has both. So a Topic that was Reopened and Settled again after the list was read stays. A Host counts days in its own time zone, so it must not choose the Topics again. An older Host ignores the list and counts the days, as before.
- **Remove Worktree has one list.** Each machine loads alone, so a slow one does not hold the others. The removal goes to the machine of the Worktree only, and the confirm step's path names it.
- **A row of a Host shows the Host's name in grey**, and a Local row shows none.

## Alternatives

- **A machine picker in each Command.** Rejected: the user asks for all, and would run each Command one time for each machine.
- **Wait until all machines are connected.** Rejected: one sleeping Host would stop the Command for every machine.
- **Send the request later, when the machine connects.** Rejected: a delete that runs at a time that the user does not see can remove what the user did not review.

## Consequences

- The user runs the Command again for a machine that was left out or that failed.
- A new Command with no single target uses the same reach and the same run, so the rules stay the same.
- The `muxify` command line and the phone app still act on one machine.
