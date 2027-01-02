#!/usr/bin/env python3
# local_check.py 4 - a copy of muxify-dev/muxify-mobile scripts/local_check.py @ 37f1525; fix it there, then run scripts/shared-scripts update.
"""Runs a check on this Mac and posts its result to GitHub as a commit status of HEAD.

    python3 -I scripts/local_check.py [--behind] <context> -- <command> [<argument>...]

For a repo whose pull requests get checks from a computer and not from GitHub. A status belongs to one commit, so the
script refuses a checkout whose files differ from HEAD, and a HEAD that is not on GitHub or does not contain the default
branch of origin. --behind takes such a HEAD too, for one who judged that the newer commits cannot change the result;
the status then says it. One check runs at a time on a computer, of all repos with a copy: the others wait.
"""

import fcntl
import os
import pathlib
import shutil
import signal
import subprocess
import sys
import time

LOCK = pathlib.Path(os.environ.get('MUXIFY_LOCAL_CHECK_LOCK') or pathlib.Path.home()/'.cache/muxify-local-check.lock')


class Refused(Exception):
    pass


def git(*args):
    return subprocess.run(['git', *args], check=True, capture_output=True, text=True).stdout.strip()


def only_shown_by_make():
    """make runs a line with $(MAKE) in it also for -n, -q and -t, and the make inside it then checks nothing."""
    options = os.environ.get('MAKEFLAGS', '').split(' ')[0]
    return '=' not in options and not options.startswith('-') and bool(set(options) & set('nqt'))


def commit_to_check(behind):
    """HEAD, when a result for the files of now is a result for HEAD merged into the default branch."""
    if git('status', '--porcelain'):
        raise Refused('the checkout has changes that are not committed')
    git('fetch', '--quiet', 'origin', 'HEAD')
    missing = int(git('rev-list', '--count', 'HEAD..FETCH_HEAD'))
    if missing and not behind:
        raise Refused('HEAD does not contain the default branch of origin: rebase and push first')
    return git('rev-parse', 'HEAD'), missing


def post(sha, context, state, description):
    done = subprocess.run(['gh', 'api', '--silent', 'repos/{owner}/{repo}/statuses/' + sha, '-f', 'context=' + context,
                           '-f', 'state=' + state, '-f', 'description=' + description[:140]],
                          capture_output=True, text=True)
    if done.returncode:
        raise Refused('GitHub did not take the status of %s: push the commit first. %s' % (sha[:9], done.stderr.strip()))


def tools():
    """What the status says about the computer. Everybody can read it, so the name of the computer stays out."""
    # The tests of this script also run on Linux.
    xcode = shutil.which('xcodebuild') and subprocess.run(
        ['xcodebuild', '-version'], capture_output=True, text=True).stdout.split('\n')[0]
    return ' with ' + xcode if xcode else ''


def check(context, command, behind):
    LOCK.parent.mkdir(parents=True, exist_ok=True)
    with open(LOCK, 'w') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print('local check: another check runs on this Mac, waiting for it', flush=True)
            fcntl.flock(lock, fcntl.LOCK_EX)
        sha, missing = commit_to_check(behind)
        post(sha, context, 'pending', 'Runs' + tools())
        started = time.monotonic()
        state, result = 'error', 'Stopped before it ended'
        try:
            passed = subprocess.run(command).returncode == 0
            if git('rev-parse', 'HEAD') != sha or git('status', '--porcelain'):
                result = 'The checkout changed during the run'
            else:
                state, result = ('success', 'Passed') if passed else ('failure', 'Failed')
        finally:
            took = time.monotonic() - started
            post(sha, context, state, '%s in %d min %02d s%s%s' % (
                result, took // 60, took % 60, ', %d commits behind' % missing if missing else '', tools()))
    print('local check: %s is %s for %s. %s' % (context, state, sha[:9], result))
    return state == 'success'


def main(args):
    behind = args[:1] == ['--behind']
    args = args[behind:]
    if len(args) < 3 or args[1] != '--':
        print(__doc__, file=sys.stderr)
        return 2
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    try:
        if only_shown_by_make():
            raise Refused('make runs with -n, -q or -t, so nothing would be checked. No status is posted')
        return 0 if check(args[0], args[2:], behind) else 1
    except Refused as refused:
        print('local check: %s' % refused, file=sys.stderr)
        return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
