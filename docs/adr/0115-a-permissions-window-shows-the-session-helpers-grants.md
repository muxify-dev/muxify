# A Permissions window shows the Session Helper's Grants

Since ADR 0108, programs in a Pane run under the Session Helper, so macOS checks their privacy permissions against the Session Helper, not Muxify. The user allowed Local Network and Accessibility for Muxify, and then had to find "Muxify Session Helper" in System Settings and allow it there by hand. Nothing told them which Grant was missing or why an `ssh` or `osascript` failed.

We measured on the Mac on 2026-11-30:

- **macOS can ask for the Session Helper.** The Local Network prompt names "Muxify Session Helper", also for a copy that LaunchServices never registered. It comes some seconds after the first connection has failed.
- **No API tells a program that macOS blocked it.** A program in a Pane sees `EHOSTUNREACH` or an AX error. Muxify cannot see that from outside, so it must ask the Session Helper itself.
- **Each Grant has its own way to read it.** A Bonjour browse waits with `kDNSServiceErr_PolicyDenied` when Local Network is missing. `AXIsProcessTrusted()` reads Accessibility with no prompt. An `open()` of `~/Library/Application Support/com.apple.TCC/TCC.db` fails with `EPERM` when Full Disk Access is missing. Full Disk Access never shows a prompt.
- **System Settings showed three "Muxify Session Helper" rows.** LaunchServices knew seven copies of `dev.muxify.session-helper`: the installed one and six in build folders.
- **A purpose string makes a prompt clear.** With no `NSAppleEventsUsageDescription`, the Automation prompt had generic text and a generic icon. Ghostty declares 13 purpose strings for the programs it runs.

We decide that Muxify shows the Session Helper's Grants in a **Permissions window**, and that the Session Helper reads them for Muxify.

- **The Session Helper reads its Grants.** `Muxify Session --check` starts a copy of itself with `--probe` and the same disclaim as the owner, so the copy counts as the Session Helper. It starts the probe from the same copy on disk that the owner runs from (ADR 0108), so the probe gets the owner's answer. The copy prints one line per Grant, `<grant> allowed|missing`, for `local-network`, `accessibility` and `full-disk`. Muxify runs `--check` at launch and when it becomes active, at most once a minute.
- **The owner asks for Local Network early.** When a server has its first Session, the owner browses Bonjour for some seconds. macOS then shows the prompt when the server starts, not after the first `ssh` fails.
- **`--request accessibility` asks for Accessibility.** A disclaimed copy calls `AXIsProcessTrustedWithOptions` with the prompt option. The Permissions window's Request button runs it.
- **Local Network is needed, the others are optional.** Accessibility and Full Disk Access need attention only when the Session Helper lacks them and Muxify itself has them. A user who did not give them to Muxify did not ask for them.
- **A missing Local Network counts after 15 s.** A new build is blocked for about 7 s and then works with no prompt, and the macOS prompt can still be open. Muxify reads it again 15 s later and counts it only when it is still missing.
- **The window opens by itself, and no alert does.** It opens at the first start after an install whose list of Grants is newer than the one the user saw, and when a Grant newly needs attention. It opens once per Grant: the mark clears when a check sees the Grant again, so a Grant lost again opens it again. It opens only while Muxify is active.
- **The user opens it again from three places.** Muxify ▸ Permissions…, the Permissions Command in the palette (ADR 0014: it runs at once), and a Permissions… button in the Settings window. The Settings window still edits only the Config (ADR 0074).
- **It is an AppKit window with SwiftUI content** (ADR 0083), like the Settings window. Each row shows the Grant, whether it is needed, its state, what fails without it, and a button that opens its page in System Settings. For Accessibility and Full Disk Access, the button also shows the Session Helper in Finder, because System Settings lists only apps it knows. Each row has numbered steps under "How to give it", open when the Grant needs attention: what each button does, what the user does in System Settings, and what to do when the Session Helper is not in its list. An allowed row shows no steps and no buttons, and a line at the top says "All good" when the Session Helper has every Grant. Request shows only while Accessibility is missing, because macOS shows its prompt only then. After a late Local Network allow, the steps tell the user to start their Sessions again.
- **The Session Helper looks like Muxify and says why it asks.** It has Muxify's icon and Ghostty's set of 13 purpose strings, each worded "A program running in a Muxify Session would like to…".
- **Only the installed copy stays registered.** After a build and after `make install`, `scripts/unregister-build-copies.sh` removes from LaunchServices every copy of Muxify and the Session Helper outside `/Applications`, so System Settings shows one Session Helper.

## Considered Options

- **An alert for each missing Grant.** Rejected: an alert interrupts, says one thing at a time and is gone when the user comes back. The user wanted one place that lists X, Y and Z.
- **Rely on the macOS prompts only.** Rejected: Full Disk Access has no prompt, a direct AX call has none, and a denied Local Network prompt does not come again. The user cannot tell what is missing.
- **Muxify reads the Grants from its own process.** Rejected: it reads Muxify's Grants, not the Session Helper's.
- **Show every optional Grant as missing.** Rejected: most users never need Full Disk Access in a Pane, and a window that is always red is ignored.

## Consequences

- **The window can open at the first start after this change.** A user who already allowed every Grant sees it once, all green.
- **A Grant that macOS asks for on first use is not listed as a row.** Automation, Camera, Microphone and Files & Folders show their own prompts as the Session Helper. The window says so in one line.
- **The check is a guess for Local Network.** A browse that gets no answer in its time counts as allowed. A missing Grant shows only when macOS answers with `PolicyDenied`.
- **A build folder copy loses its registration.** Running a Debug build from `build/` still works: macOS asks for the copy that runs, as it did for an unregistered copy in our test.
