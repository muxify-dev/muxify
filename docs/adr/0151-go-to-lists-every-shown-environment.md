# Go to… lists every Shown Environment

Decided on 2026-12-28, at Gleb's request.

> **Changed by [ADR-0156](0156-a-block-after-the-title-names-the-host.md):** the Host's name is in a block after the row's title, not in its details.

> Follows [ADR-0150](0150-a-placing-action-puts-the-new-thing-on-the-target.md), whose Target it uses. Changed by [ADR-0155](0155-the-machine-buttons-follow-the-highlighted-row.md): the machine buttons follow the highlighted row, and a folder row shows beside the folder's Session on another machine.

Go to… listed the Topics, the Sessions and the folders of the Location's machine only. To reach a Topic on another machine, the user had to find its card on the Board. New Topic had buttons for the machine and Go to… had none, so two palettes that both make things worked in two ways.

## Decision

- **Each palette with the `topics` or `sessions` Source lists those of every Shown Environment**, in the same sections and ranked together. A Host's row has the Host's name first in its details, and the name is searchable. A Local row has no name. The `windows`, `agents` and `commands` Sources stay with the Active Environment.
- **A folder name shows once.** The row is the Target's when the Target has a folder of that name. Else it is the first live machine's in the Environment menu's order. A name that one machine has twice keeps the rows that the machine gives it.
- **While the `sessions` Source is on, the palette has the machine buttons of New Topic**, with the same keys, and Local selected. A button says where ↩ on a folder starts the Session. It hides no Topic and no Session.
- **↩ goes to the row's machine.** A folder first starts its Session there, and then the App Window visits it. A request that fails keeps the palette open, and the note says why. This is now so on the Active Environment too, where a failure was an alert.
- **A machine that is not live keeps its Topics and Sessions in the list, and starts nothing.** Its folders show only while it is the Target. ↩ on one does nothing, and the note says why.
- **A row of another machine has one action, to go there**, and Try now while its machine is not live. The other actions show after the visit.
- **With one Shown Environment nothing changes.**

## Alternatives

- **The buttons filter the list.** Rejected: the user would have to know the machine of a Topic before the search.
- **One row for each machine that has the folder.** Rejected: most repositories are on two machines, so half of the list would differ only by a grey name.
- **A second step asks for the machine.** Rejected: it adds a key press to each new Session, and most start on Local.
- **Every action on every row.** Rejected: Settle, Rename and the others would each need a second path to a machine that the App Window does not show.

## Consequences

- `GoToMachines` in the core joins the lists. `muxify go-to` and the phone still ask one machine for its own list, through the same code.
- Visits of the other machines are read from this Mac's state database when the palette opens, so the order does not depend on the Location.
