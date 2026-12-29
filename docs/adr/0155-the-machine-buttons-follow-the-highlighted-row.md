# The machine buttons follow the highlighted row

Decided on 2026-12-29, at Gleb's request.

> Changes two rules of [ADR-0151](0151-go-to-lists-every-shown-environment.md): what the machine buttons of Go to… show, and which machine gives the one row of a folder name.

The buttons marked the Target, also while the highlight was on a Topic of another machine. They looked live on every row, but only a folder could use them.

## Decision

- **✓ marks the machine of the highlighted row**, which is where ↩ goes.
- **A Topic, a Session, a Window and an Agent lock all the buttons**: each is on one machine. A Command locks them too, with no ✓. With no results the buttons pick the Target, as in New Topic.
- **On a folder row, a button is live where ↩ can start the Session.** A machine that is not connected, or that still reads its folders, also keeps its button, because it cannot say yet what it has.
- **The highlight stays on the folder after a pick**, though its row is then of another machine. It also stays when the row changes machine later, because a machine has read its folders.
- **A lock does not change the pick.** The next folder that the picked machine has shows it again. The pick ends when the palette closes.
- **⌥1–⌥9 on a locked button change nothing, and the note says why** until the next key or move. While the buttons show, Go to… always takes these keys, so they do not reach a Browser Tab behind the palette.
- **A machine that lists the folder's Session gives the folder row to the next machine**: the Target first, then the first live one. So a repository that runs on Local still shows a row to start it on a Host. When the `show` rules keep that Session out of the list, the machine keeps the row.

## Alternatives

- **Hide the buttons on a row that locks them.** Rejected: the list would jump with each move.
- **Every connected machine is live on a folder row.** Rejected: ↩ could then only fail, or go to another machine than the one with ✓.
- **⌥2 on a locked row moves the highlight to a folder.** Rejected: a key that picks a machine must not also pick a row.

## Consequences

- `MachineButtons` is one value for the drawing, the click and the keys.
- The user picks a machine after the folder: type, go to the folder, ⌥2.
- A list with many repositories that run on one machine and are on another too has more rows.
