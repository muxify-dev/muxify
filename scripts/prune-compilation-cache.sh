#!/usr/bin/env bash
# Removes the unused generations of Xcode's compilation cache in build/CompilationCache.noindex, before CI saves it.
#
# The store keeps two generations: the primary, which a build writes to, and the upstream before it, from which the
# primary copies each entry that the build reads. With COMPILATION_CACHE_LIMIT_SIZE under one build's data, each
# build ends with a new, empty primary: its own data becomes the upstream, and the upstream before it is unused. Xcode
# removes unused generations only when the next build starts, so without this the saved cache holds two builds.
# Without a limit, the one generation grows with every build, and in December 2026 it held 7 GB.
set -euo pipefail

cas=build/CompilationCache.noindex/builtin
if [ ! -d "$cas" ]; then
  echo "No compilation cache at $cas"
  exit 0
fi
"$(xcrun --find llvm-cas)" -cas "$cas" --prune
du -sh "$cas"/* 2>/dev/null || true
