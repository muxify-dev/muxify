# A placing Action puts the new thing on the Target

Decided on 2026-12-28, at Gleb's request.

> Changes one rule of [ADR-0142](0142-the-terminal-follows-the-locations-environment.md): a placing Action does not always go through the Active Environment's link. Follows [ADR-0149](0149-each-place-names-the-host-of-what-it-shows.md).

> **Changed by [ADR-0154](0154-an-ellipsis-marks-a-command-that-asks-first.md):** the two Commands are named New Topic… and New Worktree….

With several Environments shown, New Topic and New Worktree made the new thing on the machine of the Location. The user looks at a Host's Topic, thinks of new work, and gets a Topic on that Host. Most new work starts on this Mac, and the step gave no choice.

## Decision

- **A placing Action has a Target**, the Environment where it puts the new thing. New Topic and New Worktree are placing Actions. New Session in This Folder is not one: it starts beside the selected Window.
- **The Target is Local when the Command Palette opens**, also while the Location is on a Host. With Local hidden, it is the first Shown Environment of the Environment menu.
- **The first step has a button for each Shown Environment**, in the Environment menu's order, and ✓ marks the Target. ⌥1 to ⌥9 press them. These keys are fixed, as ⌘1 to ⌘9 are, and while the buttons show, a key with no button does nothing. The step's path names a Host, as each step does.
- **A pick lasts until the Command Palette closes.**
- **What names folders comes from the Target's machine**: its Session Paths, their aliases and the Muxify Worktrees' folder. A Shown Environment looks for its Session Paths through its own link, with no visit. The last saved look shows until the new one ends.
- **The request runs first, then the App Window visits the Target.** A new Topic then opens Add a Session there. A request that fails leaves the App Window where it is, and the step says why. When the user closes the palette before the answer, the thing is made and the App Window stays.
- **A machine that is not live makes nothing.** Its button shows ⚠ when it cannot be reached or runs no Host Server, and the note says why. Muxify uses no other machine in its place.
- **With one Shown Environment nothing changes**: no buttons, and no names.

## Alternatives

- **The Target is the Location's machine.** Rejected: that is the rule that put work on the wrong machine.
- **Muxify remembers the last pick.** Rejected: the same keys would then put a Topic on a different machine from one day to the next.
- **Visit the Target first, then ask it.** Rejected: a request that fails would leave the App Window on another machine with nothing made.
- **One list of the folders of every machine in New Worktree.** Rejected: two machines often have the same repository, and the rows would differ only by a name in grey.

## Consequences

- Each Shown Environment keeps its Host's Config and Session Paths, so a Host gets a look for folders when New Worktree opens, not only after a visit.
- A Host with no tmux Session can get its first one from New Worktree, because its Host Server makes the Session with no Client attached.
