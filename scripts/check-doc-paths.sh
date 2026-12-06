#!/bin/sh
# docs/test-strategy.md sends readers to the files that hold each rule. A file that moves or goes away leaves the
# document pointing at nothing, so this fails on each path in backticks that is not in the checkout.
cd "$(dirname "$0")/.." || exit 2

doc=docs/test-strategy.md
[ -f "$doc" ] || { echo "check-doc-paths.sh could not find $doc." >&2; exit 2; }

# A path in backticks: no space, and a slash or a file extension, such as `scripts/verify/run.py` or `AGENTS.md`.
missing=$(grep -o '`[^` ]*`' "$doc" | tr -d '`' | grep -E '/|\.[a-z]+$' | sort -u | while read -r path; do
    [ -e "$path" ] || echo "$path"
done)
if [ -n "$missing" ]; then
    printf '%s\n' "$missing" | sed "s|^|$doc names a path that does not exist: |" >&2
    echo "Give the path from the repository root, or update $doc to the file that holds the rule now." >&2
    exit 1
fi
