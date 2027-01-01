# CI publishes a commit that is good to ship, or that a person chose

Each push to `master` published a Tip Build and the Host CLI ([0076](0076-the-app-installs-the-host-cli-from-a-rolling-github-prerelease.md), [0078](0078-muxify-updates-itself-with-sparkle-from-feeds-in-a-github-release.md)). So a break got to users before the full run could find it. We decide that a push publishes nothing. CI publishes a commit when it gets the status `good-to-ship`: a full run passed on it, or a person set the mark. A person can also publish any other commit of `master`, because the full run informs a release and blocks none.

- **One path.** The mark, `make publish` and **Run workflow** on GitHub all start the same manual run of `release.yml` with a commit. It tests that commit, then publishes the Tip Build and `cli-latest`.
- **The risks come first.** `make publish` shows what the full run and the CI say, what landed since, and the open bugs, and asks. It does not ask for a good commit.
- **Never backwards.** The feed and `cli-latest` hold one build each, so the run refuses a commit that is older than the published one, or that is not on `master`.
- **A Release** still comes from a `v*` tag.

## Consequences

- With no full run and no publish by hand, users get no new build. `make full-run-status` tells when a full run is due.
- The publish takes as long as before, but it starts when the full run ends, not at the merge.

## Considered Options

- **Publish each push, and only warn.** Rejected: the warning comes after the users have the build.
- **Publish only good commits.** Rejected: a person must be able to ship a repair at once.
- **React to the status in `release.yml` itself.** Rejected: GitHub starts a run for each status of each commit, and those empty runs would take the place of waiting publishes.
