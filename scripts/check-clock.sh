#!/bin/sh
# The app reads the time and waits only through its Scheduler (Sources/Muxify/App/Scheduler.swift, docs/testing.md,
# "The app's time goes through its Scheduler"), so a test with a VirtualScheduler runs every timer and delay at once.
# This fails on a read of the clock or a timer of its own in Sources/Muxify: Date(), Date.now, Date.init as a value,
# Date(timeIntervalSinceNow:), asyncAfter, Timer.scheduledTimer, Timer(, Task.sleep and makeTimerSource.
#
# Two files are exempt: SystemScheduler.swift, the real clock behind the Scheduler, and the Debug-only TestDriver.swift,
# which a verify run drives in real time. Elsewhere a line may keep the real clock only with a `// clock:` comment that
# says why, such as a Diagnostics log stamp: on the line itself or in the comment lines just above it. A commented-out
# call is not a call. JavaScript's Date.now() in a page script is the page's clock, not the app's, so `Date.now(` passes.
cd "$(dirname "$0")/.." || exit 2

found=$(rg -n --no-heading --with-filename --type swift \
    -e '\bDate\(\)' \
    -e '\bDate\.now([^(\w]|$)' \
    -e '\bDate\.init([^(\w]|$)' \
    -e '\bDate\(timeIntervalSinceNow:' \
    -e '\basyncAfter\b' \
    -e '\bTimer\.scheduledTimer\b' \
    -e '\bTimer\(' \
    -e '\bTask\.sleep\b' \
    -e '\bmakeTimerSource\b' \
    -g '!SystemScheduler.swift' -g '!**/App/TestDriver.swift' \
    Sources/Muxify)
# rg exits 1 when it finds nothing. Any other failure, such as no rg (127), must not pass as a clean tree.
case $? in
0) ;;
1) exit 0 ;;
*)
    echo "check-clock.sh could not search the sources. It needs ripgrep (rg)." >&2
    exit 2 ;;
esac

files=$(printf '%s\n' "$found" | cut -d: -f1 | sort -u)
# The first input is rg's file:line:text matches; each source file with a match follows, to read its markers.
IFS='
'
# shellcheck disable=SC2086 # one file per line, split on newlines only
offending=$(printf '%s\n' "$found" | awk '
    NR == FNR {
        file = $0; sub(/:.*/, "", file)
        rest = substr($0, length(file) + 2); line = rest; sub(/:.*/, "", line)
        match_at[file ":" line] = 1
        next
    }
    FNR == 1 { above_marked = 0 }
    {
        comment = $0 ~ /^[ \t]*(\/\/|\/\*|\*)/
        marked = index($0, "// clock:") > 0
        if (!comment && (FILENAME ":" FNR) in match_at && !marked && !above_marked) {
            code = $0; sub(/^[ \t]+/, "", code)
            printf "%s:%d: the real clock without a \"// clock:\" marker: %s\n", FILENAME, FNR, code
        }
        # A marker counts for the line after a run of comment lines that holds it.
        above_marked = comment ? (above_marked || marked) : 0
    }' - $files)
status=$?
[ $status -eq 0 ] || { echo "check-clock.sh could not read the sources." >&2; exit 2; }

if [ -n "$offending" ]; then
    printf '%s\n' "$offending"
    echo "Read the time and wait through the Scheduler (scheduler.now, after, every, sleep), not the system clock, so a test can run the time at once. Keep the real clock only for real wall-clock data, with a \"// clock:\" comment that says why. See docs/testing.md." >&2
    exit 1
fi
