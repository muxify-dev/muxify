# A Pane recording stays in memory until the user saves it

Decided on 2026-12-31, after `34G)` showed in an Agent's prompt, went away by itself and left nothing to find its cause with.

With `diagnostics.record_panes`, the app keeps the last minutes of each native Pane: the bytes that tmux sent and the bytes that Ghostty got. A Pane can show secrets, so this follows [ADR 0081](0081-diagnostics-is-off-until-the-config-turns-it-on.md) and adds rules of its own.

## Decision

- **It is off by default**, and runs only while `diagnostics.enabled` is on too.
- **The recording stays in memory.** Only the Command Save Pane Recording writes it to files. Turning the setting off empties the memory at once.
- **A saved recording is for this user only**: folder mode 700, file mode 600, deleted after a week. Muxify sends it nowhere.
- **It holds no typed key**, only the time of one. What a program prints back is output, so it is in the recording.
- **Saving compares the text of tmux and of Ghostty at the same point of the output**, through the control client that also brings the output. A read through another client could be older or newer than the Surface.

## Alternatives

- **Write the bytes to the Diagnostics log all the time.** Rejected: every secret that a Pane shows would go to the disk.
- **Save a recording by itself when the two texts differ.** Rejected: it needs a read of each Pane again and again, and it writes to the disk without the user.

## Consequences

- The setting must be on before the fault happens.
- A recording goes away with its Surface, so it must be saved before the user changes the Window.
