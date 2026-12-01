# A Session Helper owns each local tmux server

macOS gives each process a responsible process: the app that its permissions count as. A child gets its parent's. Muxify ran the first local tmux command, that command forked the tmux server, and so the server, each Pane's shell and each program in a Pane counted as Muxify.

After `make install`, or an update, programs in the Panes of a running server could no longer reach the LAN. `ssh` and `curl` to a machine on the LAN failed with `EHOSTUNREACH`, a Ruby test could not reach its database container, and the same commands worked in Ghostty. Only `tmux kill-server` made them work again. We measured on the Mac on 2026-11-29:

- **A Local Network grant applies only while the responsible app's process runs.** When Muxify quits, a program in a Pane gets `EHOSTUNREACH`, and macOS shows no prompt. When the same build starts again, the old server stays without access: the new process is not the server's owner. A new build's Mach-O UUID is not the cause.
- **Apple's own programs skip the check.** `/usr/bin/nc` and `dns-sd` reach the LAN with no owner. A check must use a third-party program, such as Ruby or Homebrew's `curl`.
- **A process that disclaims responsibility is no app.** It gets the same `EHOSTUNREACH`. So a server that disclaims Muxify, which an earlier version of this ADR decided, never had access. That version also started the Terminal's command through `muxify disclaim`, and the Terminal's Client then kept a wrong size: an exec keeps the signal mask, and the CLI's threads block SIGWINCH.
- **A helper app that the server runs under gets the grant**, once the user allows its prompt, also when the helper is nested in another app and LaunchServices never registered it. The grant is kept by the helper's signature. An ad-hoc signed helper loses it after each change to its code. A helper signed with the team's certificate keeps it after a rebuild. A running helper is not affected when a rebuild replaces it on disk.

We decide that a small app of its own, the **Session Helper**, owns each local tmux server that Muxify or `muxify` starts. It runs exactly as long as its server, so the server's Panes keep Local Network access while Muxify quits, updates or rebuilds.

- **Muxify embeds it.** `Muxify.app/Contents/Helpers/Muxify Session Helper.app`, bundle id `dev.muxify.session-helper`, a C program with no UI (`LSUIElement`). Its executable is `Muxify Session`: it fits the kernel's 15 characters of process name, which the Local Network prompt can show.
- **Every local tmux command runs through it.** `TmuxServer.invocation` makes the line `Muxify Session <socket> <tmux> <server options> -- <command>` when `SessionHelper.current` finds the helper in the bundle of the running program: the app, or the bundled `muxify`, also through a symlink. Elsewhere, as in a unit test or a `muxify` built with `swift test`, the line runs tmux directly, as before. A Remote Environment's `ssh` lines do not change.
- **Only a command that starts a server starts the owner.** For `new-session`, `new`, `start-server`, `start` or no command, in any `;`-separated part, when no server accepts connections on the socket, the helper starts a second copy of itself with `--serve`, waits for the socket, and goes on. Then, and for every other command, it replaces itself with `tmux <server options> <command>`, so the caller gets tmux's output, exit status and pid, as before. A lock file beside the socket (`<socket>.muxify-start`) keeps two commands from starting two servers.
- **The owner is its own responsible process.** It starts with the private `responsibility_spawnattrs_setdisclaim`, in a session of its own, with default signal handling, no blocked signal and only `/dev/null` as stdio. The disclaim makes the owner count as the Session Helper, not as Muxify or as the terminal that ran `muxify`.
- **The owner is the server's parent.** It runs `tmux <server options> -D`, so the server stays in the foreground, and waits for it. `-D` turns `exit-empty` off, so the owner turns it on with `set-option -s exit-empty on` once the first Session exists. The server then ends with its last Session, and the owner ends with the server.
- **Each signing signs the helper first.** `sign-local.sh` and `package-release.sh` sign it with the app's identity before they sign the app, as the app's seal covers it. `make install` with `MUXIFY_SIGN_IDENTITY` signs both through Xcode.

## Considered Options

- **Disclaim each local tmux command** (the earlier version of this ADR). Rejected: a server that no app owns gets no Local Network access at all.
- **A helper that starts the server and exits.** Rejected: the grant lasts only while the owner runs, so the owner must live as long as the server.
- **A LaunchAgent that runs `tmux -D`.** Rejected: launchd is no app, so the server would have no grant either. Muxify would also have to install and replace an agent per socket, and each throwaway server in a test would need one.
- **A 1Password service account.** Rejected: it covers only `op`, not Local Network access, and it puts a long-lived secret in the environment.
- **Keep Muxify as the owner.** Rejected: each quit, update and rebuild of Muxify takes the LAN away from every Pane.

## Consequences

- **The fix starts with the next server.** A server that an older build started keeps its old owner. Run `tmux kill-server` once after installing the change.
- **The user allows one more prompt.** The first program in a Pane that reaches the LAN shows a Local Network prompt for the Session Helper. The first connection after the user allows it can need some seconds of retries.
- **The grant needs a stable signature.** A build that is signed ad hoc gets a new prompt after each change to the helper's code. Sign with the team's certificate.
- **The server's Panes no longer get Muxify's other permissions.** A program in a Pane that needs a privacy permission, such as access to `~/Documents`, gets its own prompt as the Session Helper. ADR 0115 shows these Grants to the user.
- **What a new build does to the grant.** We measured on the Mac on 2026-11-30. A rebuild with the same certificate and a new Mach-O UUID shows no new prompt. Its first connection fails with `EHOSTUNREACH`, and the grant applies about 7 s later. When the user allows the prompt while LaunchServices has not registered the helper copy, the server that is running can stay blocked for minutes. A new server then connects after about 12 s.
- **macOS asks for the Session Helper.** The Local Network prompt names "Muxify Session Helper" and comes some seconds after the first connection has failed. Accessibility shows no prompt for a direct AX call. Through Apple events, `osascript` gets an Automation prompt and then an Accessibility prompt.
- **`exit-empty` is always on.** The owner turns it on after the server starts, also when the user's tmux config turns it off.
- **The disclaim is private API.** Apple can remove or change it. Without the symbol, the owner counts as whatever ran the first command, as before this change.
- **A server that the user starts from another terminal has no Session Helper.** It counts as that terminal, as it always did.
