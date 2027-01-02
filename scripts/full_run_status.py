"""How old the last full run is: `make full-run-status`. It informs and never fails. scripts/full-run.sh writes the
record, last-run.json in its state folder, at the end of each run that started suites.

    python3 -I scripts/full_run_status.py [state folder]

It prints the age of the last full run, its commit, how many commits origin/master has after it (after a fetch), and
passed or failed. When the run is more than 24 hours old, or there is none, it ends with one line that tells an agent
to propose `/green-main` to the human: it does the full run and repairs what is red. The human decides."""

import json
import os
import pathlib
import subprocess
import sys
import time

DEFAULT_STATE = pathlib.Path.home()/'.local/state/muxify/full-run'
TIME = '%Y-%m-%dT%H:%M:%SZ'
STALE = 24 * 3600
PROPOSE = 'propose `/green-main` to the human'


def age_text(seconds):
    if seconds < 3600:
        return '%d min' % (seconds // 60)
    if seconds < 2 * 86400:
        return '%.1f h' % (seconds / 3600)
    return '%d days' % (seconds // 86400)


def lines(record, now, commits_after):
    """The text for a record (None when there is no run) at epoch second `now`. `commits_after` is the number of
    commits of origin/master after the record's commit, or None when it cannot be told."""
    if record is None:
        return ['no full run recorded', PROPOSE]
    age = now - time.mktime(time.strptime(record['time'], TIME)) + time.timezone
    out = ['last full run: %s ago, %s, run %s' % (age_text(age), 'passed' if record['passed'] else 'FAILED', record['run']),
           'its commit: %s' % record['commit'][:12],
           'commits on origin/master after it: %s' % ('unknown' if commits_after is None else commits_after)]
    if age > STALE:
        out.append(PROPOSE)
    return out


def read_record(state):
    try:
        return json.loads((state/'last-run.json').read_text())
    except (OSError, ValueError, KeyError):
        return None


def commits_after(commit):
    """After a fetch, the commits of origin/master that the commit does not have; None when git cannot tell."""
    git = lambda *args: subprocess.run(['git', *args], capture_output=True, text=True)
    if git('fetch', '-q', 'origin', 'master').returncode:
        return None
    counted = git('rev-list', '--count', '%s..origin/master' % commit)
    return int(counted.stdout) if counted.returncode == 0 else None


def main(argv):
    state = pathlib.Path(argv[1] if len(argv) > 1 else os.environ.get('MUXIFY_FULL_RUN_DIR', DEFAULT_STATE))
    record = read_record(state)
    print('\n'.join(lines(record, time.time(), commits_after(record['commit']) if record else None)))


if __name__ == '__main__':
    main(sys.argv)
