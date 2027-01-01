#!/bin/bash
#
# The full run of master: every e2e suite, the perf suites too (make verify-all), on the newest origin/master.
# Start it by hand, as a background task, with `make full-run`. A run takes about 15 minutes, more the first time.
# `make full-run-status` says how old the last full run is.
#
# The run before a merge leaves the perf suites out (make verify), so this run is the one that finds a speed limit
# that a change broke. A failed check opens the GitHub issue "Full verify failed on master", or adds a comment to it
# when it is open. A pass closes it. A FLAKY check never fails the run: it goes to its own issue, "Flaky: <check>",
# which scripts/flaky_issues.py keeps (one issue for each flaky check; its docstring has the whole contract).
# Whether the run failed comes from the failed checks of its run.json, not from the exit status of make.
#
# It runs in a checkout of its own, a clone that nothing else uses, so no checkout of yours changes. The first run
# builds vendor/ghostty there (make setup, about as long as a fresh build of Ghostty). Later runs keep vendor/ and
# build/, so they only build what changed.
#
# Self-update: it fetches origin/master, and when master's copy of this script differs from the running copy, it
# runs master's copy instead, once. So an old checkout does not run an old script. MUXIFY_FULL_RUN_UPDATED guards
# against a loop.
#
# An agent at work: the suites measure speed, so they need an idle Mac. While another `make verify` runs (a process
# of scripts.verify.run), this script waits. After MUXIFY_FULL_RUN_WAIT seconds it gives up and exits with 75: no
# full run now.
#
# At the end of every run that started suites, it writes last-run.json in its state folder: the time, the master
# commit, passed or failed, and the run id. `make full-run-status` reads it.
#
# It shows its result to everybody as the commit status "good-to-ship" (scripts/good_to_ship.py): pending while it
# runs, success after a pass, failure with a link to the issue. When a run on another computer has the claim, this one
# exits with 75. A limited or a dry run writes no status, and a run that cannot reach GitHub goes on without it.
#
# tmux: the suites talk to a throwaway tmux server of their own (Sandbox). This script also removes TMUX and
# TMUX_PANE, so no command can reach the server of the user.
#
#   MUXIFY_FULL_RUN_DIR       its lock, checkout, logs and last-run.json (default ~/.local/state/muxify/full-run)
#   MUXIFY_FULL_RUN_GH_REPO   the GitHub repository for the issue (default muxify-dev/muxify)
#   MUXIFY_FULL_RUN_CLONE_URL where the checkout clones from (default git@github.com:<GH_REPO>.git)
#   MUXIFY_FULL_RUN_WAIT      seconds to wait for another `make verify` to end (default 12600)
#   MUXIFY_FULL_RUN_POLL      seconds between two looks at that wait (default 120)
#   MUXIFY_FULL_RUN_DRY_RUN=1 print each gh command and run no gh command that writes
#   MUXIFY_FULL_RUN_SUITES    a limit that a run by hand sets: the run then closes no flaky issue (as SUITE= does)
#   MUXIFY_FULL_RUN_FROM_RUN  a run folder of build/verify/runs: skip the update and the run, and report that run

set -uo pipefail

STATE=${MUXIFY_FULL_RUN_DIR:-$HOME/.local/state/muxify/full-run}
GH_REPO=${MUXIFY_FULL_RUN_GH_REPO:-muxify-dev/muxify}
CLONE_URL=${MUXIFY_FULL_RUN_CLONE_URL:-git@github.com:$GH_REPO.git}
WAIT=${MUXIFY_FULL_RUN_WAIT:-12600}
POLL=${MUXIFY_FULL_RUN_POLL:-120}
TREE=$STATE/checkout
TITLE='Full verify failed on master'
mkdir -p "$STATE"
unset TMUX TMUX_PANE
# launchd's PATH has no /usr/sbin or /opt/homebrew/bin (gh, xcodegen).
export PATH="$PATH:/opt/homebrew/bin:/usr/sbin:/sbin"

say() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*"; }

update_checkout() {
  [ -d "$TREE/.git" ] || git clone -q "$CLONE_URL" "$TREE" || return 1
  git -C "$TREE" fetch -q origin master
}

# Runs master's copy of this script when it differs from this one. The copy has a name of its own, from its blob
# id, and is never written twice: bash reads a script while it runs, so a rewrite would break a run that uses it.
self_update() {
  local blob copy
  [ -z "${MUXIFY_FULL_RUN_UPDATED:-}" ] && [ -z "${MUXIFY_FULL_RUN_FROM_RUN:-}" ] || return 0
  update_checkout || { say "could not fetch origin/master of $TREE: this copy runs."; return 0; }
  blob=$(git -C "$TREE" rev-parse -q --verify origin/master:scripts/full-run.sh) || return 0
  [ "$blob" != "$(git hash-object "$0")" ] || return 0
  mkdir -p "$STATE/self"
  copy=$STATE/self/full-run-$blob.sh
  [ -e "$copy" ] || git -C "$TREE" cat-file blob "$blob" >"$copy" || return 0
  say "origin/master has another scripts/full-run.sh: this run uses master's copy."
  MUXIFY_FULL_RUN_UPDATED=1 exec bash "$copy"
}
self_update

# With MUXIFY_FULL_RUN_DRY_RUN=1 this prints the gh command and runs nothing that writes.
gh_write() {
  if [ "${MUXIFY_FULL_RUN_DRY_RUN:-}" = 1 ]; then
    printf 'would run: gh -R %s' "$GH_REPO"; printf ' %q' "$@"; printf '\n'
  else
    gh -R "$GH_REPO" "$@"
  fi
}
open_issue() {
  gh -R "$GH_REPO" issue list --state open --search "in:title \"$TITLE\"" --json number,title \
    --jq "map(select(.title == \"$TITLE\"))[0].number // empty" 2>/dev/null
}

good_to_ship() { (cd "$TREE" && python3 -I scripts/good_to_ship.py "$@"); }

# Takes the claim on the commit and keeps it while this script lives: a claim ends an hour after its last renewal.
# 75 when another run has the claim.
claimed=
heartbeat=
take_claim() {
  local result
  [ -z "${MUXIFY_FULL_RUN_SUITES:-}${SUITE:-}${MUXIFY_FULL_RUN_DRY_RUN:-}" ] || return 0
  good_to_ship claim
  result=$?
  [ "$result" != 3 ] || return 75
  [ "$result" = 0 ] || { say "No claim, so this run writes no good-to-ship status."; return 0; }
  claimed=$1
  (while sleep 1200 && kill -0 $$ 2>/dev/null; do good_to_ship claim >/dev/null; done) &
  heartbeat=$!
}

# good, release, or red <issue>: ends the claim, when this run has one.
end_claim() {
  [ -n "$claimed" ] || return 0
  pkill -P "$heartbeat"
  kill "$heartbeat" 2>/dev/null
  good_to_ship "$1" "$claimed" "${@:2}" || say "The good-to-ship status of ${claimed:0:12} is not written."
  claimed=
}

# The lock is a folder: mkdir makes it, or fails when it is there, in one step.
# A lock whose process is gone is from a run that a crash stopped.
if [ -z "${MUXIFY_FULL_RUN_FROM_RUN:-}" ]; then
  if ! mkdir "$STATE/lock" 2>/dev/null; then
    holder=$(cat "$STATE/lock/pid" 2>/dev/null)
    if [ -n "$holder" ] && kill -0 "$holder" 2>/dev/null; then
      echo "A full run is busy (pid $holder)."
      exit 0
    fi
    rm -rf "$STATE/lock"
    mkdir "$STATE/lock" || exit 1
  fi
  echo $$ >"$STATE/lock/pid"
  trap 'end_claim release; rm -rf "$STATE/lock"' EXIT
fi

# Returns when no `make verify` of an agent runs; 75 after WAIT seconds.
wait_for_idle() {
  local deadline=$((SECONDS + WAIT)) pid
  while pid=$(pgrep -f 'scripts\.verify\.run' | head -1); [ -n "$pid" ]; do
    if [ "$SECONDS" -ge "$deadline" ]; then
      say "A make verify (pid $pid) still runs after ${WAIT}s: no full run now."
      return 75
    fi
    say "A make verify (pid $pid) runs: wait ${POLL}s."
    sleep "$POLL"
  done
}

prepare() {
  wait_for_idle || return $?
  update_checkout || return 1
  git -C "$TREE" checkout -q -f --detach origin/master || return 1
  (cd "$TREE" && make setup)
}

# The newest folder in build/verify/runs of the checkout, or nothing.
newest_run() { ls -1 "$TREE/build/verify/runs" 2>/dev/null | sort | tail -1; }

# $1 the commit, $2 the exit status of make, $3 the run folder or "none", $4 the log.
body() {
  python3 -I - "$TREE" "$1" "$2" "$3" "$4" "$(cat "$STATE/last-pass" 2>/dev/null)" <<'PY'
import json, pathlib, subprocess, sys
tree, commit, status, run, log, since = sys.argv[1:]
lines = ['The full run on `%s` failed (exit %s).' % (commit[:12], status), '']
try:
    summary = json.loads(pathlib.Path(tree, 'build/verify/runs', run, 'run.json').read_text())
except (OSError, ValueError):
    lines.append('No run.json: `make verify-all` stopped before the suites ran, for example in the build. Log: `%s`.' % log)
else:
    lines.append('Run `%s`, seed %s, %s s, evidence in `build/verify/runs/%s/` of the full-run checkout.'
                 % (summary['run'], summary['seed'], summary['seconds'], summary['run']))
    lines += ['- FAILED `%s`' % check for check in summary['failed']]
    lines += ['- SLOW `%s` %s s of %s s' % (one['suite'], one['seconds'], one['limit']) for one in summary['slow']]
    lines += ['- gate: ' + problem for problem in summary['gate']['problems']]
    lines += ['', 'Report: `build/verify/reports/%s.html`. Log: `%s`.' % (summary['run'], log)]
if since:
    out = subprocess.run(['git', '-C', tree, 'log', '--oneline', '%s..%s' % (since, commit)], capture_output=True,
                         text=True).stdout.strip()
    lines += ['', 'Commits since the last pass (`%s`):' % since[:12], '', '```', out or '(none)', '```']
print('\n'.join(lines))
PY
}

# $1 the commit, $2 the exit status of make, $3 the run id or "none". The record that `make full-run-status` reads.
write_record() {
  python3 -I - "$STATE/last-run.json" "$1" "$2" "$3" <<'PY'
import json, sys, time
path, commit, status, run = sys.argv[1:]
record = dict(time=time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime()), commit=commit, passed=status == '0', run=run)
open(path, 'w').write(json.dumps(record, indent=2) + '\n')
PY
}

# Sets $issue to the number of the issue.
report_failure() {
  local url
  issue=$(open_issue)
  if [ -n "$issue" ]; then
    gh_write issue comment "$issue" --body "$(body "$@")"
  else
    url=$(gh_write issue create --title "$TITLE" --body "$(body "$@")")
    echo "$url"
    issue=${url##*/}
  fi
}

report_pass() {
  local number
  echo "$1" >"$STATE/last-pass"
  number=$(open_issue)
  [ -z "$number" ] || gh_write issue close "$number" --comment "The full run on \`${1:0:12}\` passed."
}

# $1 the commit, $2 the run id or "none". One issue for each FLAKY check, and the close of the issue of a check that
# master no longer has. A full run limited by hand, or by SUITE=, closes none.
report_flaky() {
  local json=$TREE/build/verify/runs/$2/run.json unlimited=--unlimited
  [ "$2" != none ] && [ -e "$json" ] || return 0
  [ -z "${MUXIFY_FULL_RUN_SUITES:-}" ] && [ -z "${SUITE:-}" ] || unlimited=
  python3 -I "$TREE/scripts/flaky_issues.py" report "$json" --repo "$GH_REPO" --commit "$1" $unlimited \
    || say "scripts/flaky_issues.py failed: the flaky issues are not up to date."
}

if [ -n "${MUXIFY_FULL_RUN_FROM_RUN:-}" ]; then
  run=$MUXIFY_FULL_RUN_FROM_RUN
  status=$([ "$(python3 -I "$TREE/scripts/flaky_issues.py" verdict "$TREE/build/verify/runs/$run/run.json")" = fail ] && echo 1 || echo 0)
else
  prepare
  status=$?
  [ "$status" = 0 ] || { echo "no full run now: exit $status"; exit "$status"; }
  take_claim "$(git -C "$TREE" rev-parse HEAD)" || exit $?
  before=$(newest_run)
  (cd "$TREE" && make verify-all) >"$STATE/last.log" 2>&1
  status=$?
  run=$(newest_run)
  [ "$run" != "$before" ] || run=none
  # A FLAKY check makes make fail, and it is not a failure of the run: the failed checks of run.json decide.
  if [ "$run" != none ] && [ -e "$TREE/build/verify/runs/$run/run.json" ]; then
    [ "$(python3 -I "$TREE/scripts/flaky_issues.py" verdict "$TREE/build/verify/runs/$run/run.json")" = fail ] && status=1 || status=0
  fi
fi
commit=$(git -C "$TREE" rev-parse HEAD)
echo "full run of master at ${commit:0:12}: exit $status, run $run"
write_record "$commit" "$status" "$run"
report_flaky "$commit" "$run"
if [ "$status" = 0 ]; then
  report_pass "$commit"
  end_claim good
else
  report_failure "$commit" "$status" "$run" "$STATE/last.log"
  if [ -n "$issue" ]; then end_claim red "$issue"; else end_claim release; fi
fi
exit "$status"
