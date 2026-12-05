#!/bin/sh
# Each case of EnvironmentEvent has a link contract test (docs/testing.md, "The fake link keeps the real link's
# contracts"). A contract test in Tests/MuxifyTests/LinkContractTests.swift runs one script on FakeEnvironmentLink and on
# the real link, and names the cases it proves in its `covers:` list. This fails when a case is in no such list, so a new
# event that only the fake sends, or that the fake sends otherwise than the real link, cannot come in unseen.
#
# A `covers:` list in a comment does not count.
cd "$(dirname "$0")/.." || exit 2

events=Sources/Muxify/Workspace/EnvironmentLink.swift
contracts=Tests/MuxifyTests/LinkContractTests.swift
for file in "$events" "$contracts"; do
    [ -f "$file" ] || { echo "check-link-contracts.sh could not find $file." >&2; exit 2; }
done

# The case names between `enum EnvironmentEvent {` and its closing brace: the part of each `case` line before its
# associated values, split at commas.
cases=$(awk '
    /^enum EnvironmentEvent[ {]/ { inside = 1; next }
    inside && /^}/ { exit }
    inside && /^[ \t]*case[ \t]/ {
        line = $0
        sub(/^[ \t]*case[ \t]+/, "", line)
        sub(/\(.*/, "", line)
        n = split(line, names, /[ \t]*,[ \t]*/)
        for (i = 1; i <= n; i++) if (names[i] != "") print names[i]
    }' "$events")
[ -n "$cases" ] || { echo "check-link-contracts.sh found no case of EnvironmentEvent in $events." >&2; exit 2; }

covered=$(grep -v '^[[:space:]]*//' "$contracts" | grep -o 'covers: *\[[^]]*\]' | grep -o '\.[A-Za-z_][A-Za-z0-9_]*' | sed 's/^\.//' | sort -u)

missing=
for name in $cases; do
    printf '%s\n' "$covered" | grep -qx "$name" || missing="$missing $name"
done

if [ -n "$missing" ]; then
    for name in $missing; do
        echo "$events: EnvironmentEvent.$name has no link contract test"
    done
    echo "Add a test to $contracts that runs one script on FakeEnvironmentLink and on the real link, and name the case in its covers: list. See docs/testing.md." >&2
    exit 1
fi
