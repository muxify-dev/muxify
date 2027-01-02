#!/usr/bin/env python3
# good_to_ship.py 3 - a copy of muxify-dev/muxify-mobile scripts/good_to_ship.py @ 2ba24c0; fix it there, then run scripts/shared-scripts update.
"""Says which commit of the default branch is good, as the commit status "good-to-ship" on GitHub.

    python3 -I scripts/good_to_ship.py claim                  takes the full run of HEAD, or renews it; exit 3 when
                                                              another run has it
    python3 -I scripts/good_to_ship.py claim -- <command>     the same, then runs the command and renews the claim
                                                              while it runs; exits with the result of the command
    python3 -I scripts/good_to_ship.py good <commit>          the full run passed: this commit can ship
    python3 -I scripts/good_to_ship.py red <commit> <issue>   the full run failed; the issue lists the failures
    python3 -I scripts/good_to_ship.py release <commit>       the full run did not run to its end: others can claim
    python3 -I scripts/good_to_ship.py last-good              the newest good commit, its age, and how far behind it is

    python3 -I scripts/good_to_ship.py mark <commit> <reason>     a person decides that this commit can ship, with no full
                                                                  run or after a red one
    python3 -I scripts/good_to_ship.py unmark <commit> <reason>   a person takes the status away, whoever set it

A repository that ships more than one thing lists its parts in scripts/ship-parts.ini (scripts/ship_parts.py explains
it). There each command takes --part <name>, such as: claim --part ios -- make full-run PART=ios. Each part has a
status of its own, good-to-ship/<part>, and its mark stays valid until a commit changes that part.

    python3 -I scripts/good_to_ship.py parts                  the parts, the command of the full run of each, and the
                                                              folders in no part

An agent runs mark and unmark only when a person told it to for that commit. The status then says that it was set by
hand, so nobody takes it for a full run that passed. No full run writes over a mark that was set by hand.

Two people can start a full run at the same time on two computers. The claim, a pending status with the name of the run,
lets only one go on. It ends with good or red, or one hour after its last renewal, so a run that died blocks nobody.
"""

import datetime
import json
import pathlib
import platform
import re
import secrets
import subprocess
import sys
import time

# A copy of this script runs in repositories that do not ignore __pycache__, and a release wants a clean tree.
sys.dont_write_bytecode = True
sys.path.append(str(pathlib.Path(__file__).resolve().parent))
import ship_parts

CLAIM_ENDS = datetime.timedelta(hours=1)
RENEW_SECONDS = 20 * 60
SETTLE_SECONDS = 4
PAGES = 5
HISTORY = """
query($owner: String!, $repo: String!, $context: String!, $after: String) {
  repository(owner: $owner, name: $repo) { defaultBranchRef { target { ... on Commit {
    history(first: 100, after: $after) {
      pageInfo { hasNextPage endCursor }
      nodes { oid committedDate status { context(name: $context) { state description createdAt } } }
    }
  } } } }
}"""


class Refused(Exception):
    def __init__(self, message, code=2):
        super().__init__(message)
        self.code = code


def run(*command):
    done = subprocess.run(command, capture_output=True, text=True)
    if done.returncode:
        raise Refused('%s failed: %s' % (' '.join(command[:3]), done.stderr.strip()))
    return done.stdout.strip()


def moment(text):
    return datetime.datetime.fromisoformat(text.replace('Z', '+00:00'))


class GitHub:
    def __init__(self, part=ship_parts.WHOLE):
        self.context, self.pages = part.context, part.pages(PAGES)

    def history(self):
        """The commits of the default branch, newest first, each with its newest good-to-ship status or None."""
        after = []
        for _ in range(self.pages):
            answer = json.loads(run('gh', 'api', 'graphql', '-F', 'owner={owner}', '-F', 'repo={repo}',
                                    '-f', 'context=' + self.context, '-f', 'query=' + HISTORY, *after))
            page = answer['data']['repository']['defaultBranchRef']['target']['history']
            for node in page['nodes']:
                yield {'sha': node['oid'], 'date': moment(node['committedDate']),
                       'status': (node['status'] or {}).get('context')}
            if not page['pageInfo']['hasNextPage']:
                return
            after = ['-f', 'after=' + page['pageInfo']['endCursor']]

    def post(self, sha, state, description, link=None):
        run('gh', 'api', '--silent', 'repos/{owner}/{repo}/statuses/' + sha, '-f', 'context=' + self.context,
            '-f', 'state=' + state, '-f', 'description=' + description[:140],
            *(['-f', 'target_url=' + link] if link else []))

    def issue_link(self, issue):
        return run('gh', 'issue', 'view', issue, '--json', 'url', '--jq', '.url')


class Checkout:
    def head(self):
        return run('git', 'rev-parse', 'HEAD')

    def full(self, commit):
        return run('git', 'rev-parse', '--verify', commit + '^{commit}')

    def run_name(self):
        """The same for each call from this worktree, so that a later call can renew the claim."""
        file = pathlib.Path(run('git', 'rev-parse', '--absolute-git-dir'))/'full-run-id'
        if not file.exists():
            file.write_text(secrets.token_hex(4))
        return file.read_text()


def run_of(status):
    found = re.search(r'\(run ([0-9a-f]+)\)', status['description'] or '')
    return found and found.group(1)


def live_claims(history, now):
    return [(moment(commit['status']['createdAt']), run_of(commit['status']) or '', commit) for commit in history
            if commit['status'] and commit['status']['state'] == 'PENDING'
            and now - moment(commit['status']['createdAt']) < CLAIM_ENDS]


def held(claim):
    started, _, commit = claim
    return Refused('another full run has the claim on %s: %s, last sign of life %s UTC. It ends one hour after that.' % (
        commit['sha'][:9], commit['status']['description'], started.strftime('%H:%M')), 3)


def version_of(part, history, sha):
    return next((version for version in part.versions(history) if sha in version.shas), None)


def claim(github, checkout, now, sleep=time.sleep, part=ship_parts.WHOLE):
    sha, mine = checkout.head(), checkout.run_name()
    history = list(github.history())
    version = version_of(part, history, sha)
    if not version:
        raise Refused('HEAD is not a new commit of the default branch: check out origin/HEAD first')
    if ship_parts.by_hand(version.status):
        raise Refused('a person marked %s as good%s by hand, and a full run does not write over that. Use unmark first' % (
            version.decides['sha'][:9], part.words))
    for other in live_claims(history, now()):
        if other[1] != mine:
            raise held(other)
    github.post(sha, 'pending', 'A full run is in progress on %s (run %s)' % (platform.node().split('.')[0], mine))
    # Two runs that saw no claim both post one. After a moment both see both, and the newest one goes on.
    sleep(SETTLE_SECONDS)
    claims = live_claims(github.history(), now())
    winner = max(claims, key=lambda each: each[:2], default=None)
    if winner and winner[1] != mine:
        if winner[2]['sha'] != sha:
            github.post(sha, 'error', 'Another full run is in progress on ' + winner[2]['sha'][:9])
        raise held(winner)
    return 'good_to_ship: you have the claim on %s%s. Renew it within an hour with the same command.' % (sha[:9], part.words)


def run_with_claim(command, renew, every=RENEW_SECONDS):
    """The result of the command. A full run can outlast the claim, and an agent that waits for it cannot renew."""
    running = subprocess.Popen(command)
    try:
        while True:
            try:
                return running.wait(every)
            except subprocess.TimeoutExpired:
                try:
                    renew()
                except (Refused, ship_parts.Wrong) as refused:
                    # The run goes on: GitHub can be away for a moment, and good or red needs the claim anyway.
                    print('good_to_ship: the claim is not renewed: %s' % refused, file=sys.stderr, flush=True)
    finally:
        if running.poll() is None:
            running.terminate()
            running.wait()


def finish(github, checkout, commit, state, description, link=None, part=ship_parts.WHOLE):
    sha = checkout.full(commit)
    version = version_of(part, github.history(), sha)
    status = next((each['status'] for each in version.commits if each['sha'] == sha), None) if version else None
    if not status or status['state'] != 'PENDING' or run_of(status) != checkout.run_name():
        raise Refused('you do not have the claim on %s: run claim, then the full run' % sha[:9])
    if state != 'error' and ship_parts.by_hand(version.status):
        raise Refused('a person marked %s as good%s by hand during the run, and a full run does not write over that. '
                      'Use release to end the claim' % (version.decides['sha'][:9], part.words))
    github.post(sha, state, description, link)
    return 'good_to_ship: %s is %s%s' % (
        sha[:9], {'success': 'good', 'failure': 'red', 'error': 'free again'}[state], part.words)


def decide(github, checkout, commit, state, reason, part=ship_parts.WHOLE):
    if not reason.strip():
        raise Refused('say why: the reason is all that others see')
    sha = checkout.full(commit)
    commits = [sha]
    if state == 'error' and part.name:
        # The mark that makes this commit good can be on another commit with the same files of the part.
        version = version_of(part, github.history(), sha)
        commits += [each['sha'] for each in version.commits if ship_parts.marked(each['status']) and each['sha'] != sha] if version else []
    for each in commits:
        github.post(each, state, (ship_parts.BY_HAND if state == 'success' else 'Taken away by hand: ') + reason.strip())
    return 'good_to_ship: %s is %s by hand' % (
        ' and '.join(each[:9] for each in commits), ('marked as good%s' if state == 'success' else 'free again%s,') % part.words)


def last_good(github, now, part=ship_parts.WHOLE):
    for behind, version in enumerate(part.versions(github.history())):
        if ship_parts.marked(version.status):
            newest, mark = version.newest, version.decides['sha']
            hours = (now() - newest['date']).total_seconds() / 3600
            return '%s is good%s: %d h old, %s behind the newest. %s%s' % (
                newest['sha'], part.words, hours, part.count(behind, 'commits'), version.status['description'],
                '' if mark == newest['sha'] else '. The mark is on %s, and nothing of %s changed since' % (mark[:9], part.name))
    raise Refused('no good commit%s in the last %d commits of the default branch' % (part.words, part.pages(PAGES) * 100), 1)


def main(args):
    if args[:1] in ([], ['-h'], ['--help']):
        print(__doc__, file=sys.stderr)
        return 2
    now = lambda: datetime.datetime.now(datetime.timezone.utc)
    try:
        if args == ['parts']:
            known = ship_parts.parts()
            print('\n'.join(ship_parts.described(known)) if known else 'this repository has no parts: it ships as a whole')
            return 0
        part, args = ship_parts.choose(args)
        github, checkout = GitHub(part), Checkout()
        if args == ['claim']:
            said = claim(github, checkout, now, part=part)
        elif args[:2] == ['claim', '--'] and len(args) > 2:
            print(claim(github, checkout, now, part=part), flush=True)
            return run_with_claim(args[2:], lambda: claim(github, checkout, now, part=part))
        elif args[:1] == ['good'] and len(args) == 2:
            said = finish(github, checkout, args[1], 'success', 'The full run passed', part=part)
        elif args[:1] == ['red'] and len(args) == 3:
            link = github.issue_link(args[2])
            said = finish(github, checkout, args[1], 'failure', 'Red: see issue #' + link.rsplit('/', 1)[1], link, part=part)
        elif args[:1] == ['release'] and len(args) == 2:
            said = finish(github, checkout, args[1], 'error', 'The full run did not run to its end', part=part)
        elif args[:1] == ['mark'] and len(args) == 3:
            said = decide(github, checkout, args[1], 'success', args[2], part=part)
        elif args[:1] == ['unmark'] and len(args) == 3:
            said = decide(github, checkout, args[1], 'error', args[2], part=part)
        elif args == ['last-good']:
            said = last_good(github, now, part=part)
        else:
            print(__doc__, file=sys.stderr)
            return 2
    except (Refused, ship_parts.Wrong) as refused:
        print('good_to_ship: %s' % refused, file=sys.stderr)
        return refused.code
    print(said)
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
