#!/bin/sh
# System Settings lists one "Muxify Session Helper" for each copy that LaunchServices knows, and only the installed
# one holds the grants the Panes use (ADR 0115). Builds, verify runs and worktrees each register more copies, as Xcode
# and each launch register an app. This unregisters every copy of Muxify.app and of its Session Helper outside the
# install folder (first argument, /Applications by default), and prints each. A copy that runs again registers again.
set -eu
keep=${1:-/Applications}
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

"$lsregister" -dump | sed -n 's/^path:  *\(.*\) (0x[0-9a-f]*)$/\1/p' | sort -u | while IFS= read -r path; do
    case "$path" in
    "$keep"/*) continue ;;
    */Muxify.app | */"Muxify Session Helper.app") ;;
    *) continue ;;
    esac
    echo "unregistering $path"
    "$lsregister" -u "$path" 2>/dev/null || true
done
