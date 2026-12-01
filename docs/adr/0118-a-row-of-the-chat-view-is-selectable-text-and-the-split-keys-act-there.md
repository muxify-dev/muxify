# A row of the Chat View is selectable text, and the split keys act there

Decided on 2026-12-01, at Gleb's request, in the review of the Chat View's display.

A row of the Chat View drew its text itself, so the user could not select it or copy it, and a click on any row pressed it. The split keys, `split_pane_right` and the others, acted only with Terminal Focus ([ADR-0042](0042-pane-and-browser-keybinds-act-only-while-their-side-has-focus.md)), so they did nothing in a Chat View that shows the Pane in place of the Terminal.

We decide:

- **A block of lines is text that the user selects.** The row still draws all its text, and keeps its frames, its reuse and its count in `BodyCount` ([ADR-0083](0083-appkit-owns-the-app-its-windows-and-its-long-lists.md)). A press on a block of lines puts a read-only text view over that block, and hands the press to it, so a drag selects, ⌘C copies and a link opens. A list of many rows holds only the text views that the user used. A selection ends when Focus goes to another row or to the input.
- **A row's press acts only on what is not a block of lines.** A header, a Tool group, a card and a Marker press as before. A click on the text of a message or an output that selects nothing still opens its whole text, as it did. A click on the open text of a tool call does nothing.
- **A key that types text still goes to the input**, also while a text view has Focus. The Chat View counts the text view as part of the list for Focus.
- **The split keys act with Chat View Focus too.** `split_pane_*` and `split_window_*` act while the Terminal or the Chat View has Focus, and they split the Pane that the Chat View shows. The other Pane keys, Zoom, resize, select and Find, still act only with Terminal Focus. A keybind now names what has Focus as the Terminal, the Browser or the Chat View.

## Considered Options

- **A text view for every block of every row.** Rejected: a long conversation would hold thousands of text views, and each would lay out its text twice.
- **One text view for the whole list.** Rejected: the list is laid out by hand and reuses its rows, and one text storage for all the rows would need a second layout of them.
- **Select by drawing.** Rejected: it needs its own hit test, its own highlight and its own copy, and it gives no links and no accessibility.

## Consequences

- ⌘A selects the text of one block, not of the whole conversation.
- A selection is lost when its row is made again, as when a tool call gets its result.
- The Chat View's text views are not accessibility elements. The row keeps its label.
