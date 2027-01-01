# The app installs the Host CLI from a rolling GitHub prerelease

> **Changed by [ADR-0160](0160-ci-publishes-a-commit-that-is-good-to-ship.md):** a push to `master` publishes nothing. CI publishes a commit that is good to ship, or that a person chose.

> **Changed by [ADR-0088](0088-the-host-clis-server-lives-on-a-channel-of-the-attachments-ssh-master.md):** the app runs one Host Server per attachment on a Host, bound to that attachment's channel, and nothing else. Its Consequence "the app still runs no long-lived process on a Host" no longer holds.

The phone reads and changes a Host's Topics only through a `muxify` on that Host, and a Linux Host, or a Mac without Muxify.app, has none. We decide that the Mac app puts one there. Each time a Remote Environment connects, one script runs over the owned SSH connection (ADR 0006). It looks `muxify` up as the phone does: `command -v muxify`, then `~/.local/bin/muxify`, then, on a Mac only, `/Applications/Muxify.app/Contents/Resources/bin/muxify` (a Linux machine in OrbStack sees the Mac's own there, and it does not run). It leaves a `muxify` inside a Muxify.app alone, because that Host's own app owns it; a link into the bundle, such as the one Install Command Line Tool puts in `~/.local/bin`, counts as the bundle. Otherwise it compares the found `muxify --version` with the published `version` asset, and downloads `muxify-<uname -s, lowercased>-<uname -m>` into `~/.local/bin/muxify` when `muxify` is missing, when `--version` fails, or when the published commit time is later than the installed one. The Host downloads it itself with `curl`, else `wget`, from the hardcoded `https://github.com/muxify-dev/muxify/releases/download/cli-latest/`. The outcome goes to the Diagnostics log. A failure never blocks the Remote Environment, and there is no Action for it.

- **The contract** is shared with the phone, which will run the same install later. It consists of the tag `cli-latest`; the assets `muxify-linux-aarch64`, `muxify-linux-x86_64`, `muxify-darwin-arm64`, `version` and `install.sh`; the line `muxify <short-sha> <commit-unix-time>` that `muxify --version` prints and the `version` asset holds; and the folder `~/.local/bin`.
- **One script.** `install.sh` is the install itself, kept once in MuxifyCore as `host-cli-install.sh`. The app runs that file's text, and `make host-cli` copies it into `build/host-cli/install.sh` beside the binaries. The phone fetches it with `curl -fsSL <base>install.sh`, else `wget -qO- <base>install.sh`, and pipes it to `sh -s -- <base>`, so it installs exactly as the Mac does.
- **Concurrent installs** each download to a temp file of their own, `~/.local/bin/muxify.new.<pid>`, check it with `--version` and `mv` it over `muxify`. When the Mac and the phone install on one Host at once, both end with a valid binary. A trap removes the temp file when a run fails; a run ignores another's, and removes one older than a day.
- **CI** republishes `cli-latest` as a prerelease on every push to `master`. The Linux binaries are static (musl), so they run on any distribution.
- **A newer build is never replaced by an older one**, so a CLI that a test or a developer installed from a branch stays. A local `swift build` with no stamp prints `muxify dev 0`, which every published build replaces.
- `MUXIFY_CLI_BASE_URL` overrides the base URL, so the Live SSH test can serve a local build to an OrbStack machine. It is not a setting.

## Considered Options

- **The user installs it.** Rejected: every new Host would need a manual step, and the phone would show "No Topics on this Host" until it was done.
- **The app's own release tag, pinned.** Rejected: betas are prereleases, so `releases/latest` does not reach them, and a Debug build has no tag at all.
- **The Mac downloads and sends the bytes over SSH.** Rejected: it needs an upload path in the app and sends about 2× the bytes. A Host with no internet gets no CLI; the Diagnostics log says so.
- **An "Update Muxify CLI on Host" Action.** Rejected: the version check runs at every connect, so the Action would have nothing to do.
- **A ghcr.io package.** Rejected: a Host would need `oras` or a registry token, where `curl` is enough for a Release asset.

## Consequences

- This changes ADR 0006's "requires no remote Muxify helper". The app still runs no long-lived process on a Host; the Host CLI is a file that the phone and the Host's Agents run.
- The Mac app does not read the Host's Topics. A Remote Environment keeps `topicsAvailable: false`, and the Host's `topics.json` belongs to the Host CLI.
- `muxify-dev/muxify` must stay public, or a plain `curl` gets a 404.
