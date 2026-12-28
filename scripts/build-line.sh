#!/usr/bin/env bash
# Prints the build line of the checked-out commit, `muxify <short-sha> <commit-unix-time>`, or `muxify dev 0` outside
# a Git repository. The id always has 8 characters: `git rev-parse --short` picks a length from the size of the clone,
# so the full clone of one CI job and the shallow clone of another would stamp two lines for one commit.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if sha=$(git -C "$ROOT" rev-parse --verify --quiet HEAD) && time=$(git -C "$ROOT" log -1 --format=%ct); then
  echo "muxify ${sha:0:8} $time"
else
  echo "muxify dev 0"
fi
