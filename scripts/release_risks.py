#!/usr/bin/env python3
# release_risks.py 7 - a copy of muxify-dev/muxify-mobile scripts/release_risks.py @ 37f1525; fix it there, then run scripts/shared-scripts update.
"""Shows what you risk when you release a commit. It decides nothing: a commit with no full run can go out too.

    python3 -I scripts/release_risks.py [<commit>]         the risks of the commit, HEAD without one
    python3 -I scripts/release_risks.py --ask [<commit>]   the same, then asks if it goes out: exit 0 yes, 5 no or nobody to ask.
                                                           A commit that is good to ship needs no question: one line says why
    python3 -I scripts/release_risks.py --landing <PR> [<commit>]   asks nothing and shows no report: exit 0 when the commit is the
                                                           merge of that pull request, and its text has the part "What we
                                                           release", where the risks are. Else exit 5, and one line says why

    FULL RUN     the commit status good-to-ship, where the repository has one
    CI           the checks of this commit on GitHub, and those of its pull request when both have the same files: a merge makes
                 a new commit, and the checks stay on the old one
    NOT TESTED   what landed after the last commit that passed the full run, or else after the last version tag, or else
                 the last 50 landings
    LEFT RED     the failed checks that those pull requests name
    CAN'T UNDO   those pull requests whose assessment says one-way door
    BUGS, FLAKY  the open issues on GitHub

A repository that ships more than one thing lists its parts in scripts/ship-parts.ini (scripts/ship_parts.py explains
it). There the report is about one: release_risks.py --part <name> [--ask] [<commit>]. It counts only the commits that
change that part, and takes a full run on an older commit when nothing of the part changed since. CI, BUGS and FLAKY
are about the whole repository.

"not known" means that nobody can tell, and never that all is well. RISKS=seen answers yes to --ask, for a release that
has no terminal: show the report to the person who decides, and set it only after their yes. A landing needs no yes, so
scripts/ios-testflight takes --landing in place of --ask for it.
"""

import concurrent.futures
import json
import os
import pathlib
import re
import subprocess
import sys

# A copy of this script runs in repositories that do not ignore __pycache__, and a release wants a clean tree.
sys.dont_write_bytecode = True
sys.path.append(str(pathlib.Path(__file__).resolve().parent))
import ship_parts

PAGES = 3
NO_BASE = 50
SHOWN = 8
HISTORY = """
query($owner: String!, $repo: String!, $oid: GitObjectID!, $context: String!, $after: String) {
  repository(owner: $owner, name: $repo) { object(oid: $oid) { ... on Commit {
    history(first: 100, after: $after) {
      pageInfo { hasNextPage endCursor }
      nodes { oid message status { context(name: $context) { state description createdAt } }
              associatedPullRequests(first: 1) { nodes { number body } } }
    }
  } } }
}"""
CHECKS = """
query($owner: String!, $repo: String!, $oid: GitObjectID!) {
  repository(owner: $owner, name: $repo) { object(oid: $oid) { ... on Commit { ...checked
    associatedPullRequests(first: 1) { nodes { commits(last: 1) { nodes { commit { ...checked } } } } } } } }
}
fragment checked on Commit { tree { oid } statusCheckRollup { contexts(first: 100) {
  nodes { __typename ... on CheckRun { name status conclusion checkSuite { workflowRun { workflow { name } } } }
          ... on StatusContext { context state } } } } }"""


class Unknown(Exception):
    pass


def run(*command):
    try:
        done = subprocess.run(command, capture_output=True, text=True, timeout=60)
    except (OSError, subprocess.TimeoutExpired) as error:
        raise Unknown(str(error).splitlines()[0])
    if done.returncode:
        raise Unknown((done.stderr.strip().splitlines() or ['%s failed' % command[0]])[0])
    return done.stdout.strip()


def results(commit):
    rollup = commit['statusCheckRollup']
    for node in rollup['contexts']['nodes'] if rollup else []:
        if node['__typename'] == 'StatusContext':
            name, result = node['context'], node['state']
        else:
            # Two workflows can have a job of the same name, and one that passed must not hide the other.
            workflow = (node['checkSuite'] or {}).get('workflowRun')
            name = '%s / %s' % (workflow['workflow']['name'], node['name']) if workflow else node['name']
            result = node['conclusion'] or 'PENDING'
        if name.split('/')[0] != ship_parts.GOOD and result not in ('SKIPPED', 'NEUTRAL'):
            yield name, {'SUCCESS': 'passed', 'PENDING': 'running', 'EXPECTED': 'running', 'CANCELLED': 'cancelled'}.get(result, 'failed')


class GitHub:
    def __init__(self, part=ship_parts.WHOLE):
        self.context, self.pages = part.context, part.pages(PAGES)

    def ask(self, query, **values):
        fields = [part for name, value in values.items() for part in ('-f', '%s=%s' % (name, value))]
        answer = json.loads(run('gh', 'api', 'graphql', '-F', 'owner={owner}', '-F', 'repo={repo}', '-f', 'query=' + query, *fields))
        found = answer['data']['repository']['object']
        if not found:
            raise Unknown('GitHub does not have this commit')
        return found

    def history(self, sha):
        """The commit and those before it, newest first."""
        after = {}
        for _ in range(self.pages):
            page = self.ask(HISTORY, oid=sha, context=self.context, **after)['history']
            for node in page['nodes']:
                pulls = node['associatedPullRequests']['nodes']
                yield {'sha': node['oid'], 'title': node['message'].split('\n')[0],
                       'status': (node['status'] or {}).get('context'), 'pull': pulls[0] if pulls else None}
            if not page['pageInfo']['hasNextPage']:
                return
            after = {'after': page['pageInfo']['endCursor']}

    def checks(self, sha):
        """(name, result) of each check that ran on the files of the commit. The result is passed, failed, running or cancelled."""
        commit = self.ask(CHECKS, oid=sha)
        own = list(results(commit))
        # The commit's own result is newer than the pull request's, but a cancelled one is no result: the next merge cancels the run of this one.
        ended = {name for name, result in own if result != 'cancelled'}
        return own + [(name, result) for pull in commit['associatedPullRequests']['nodes'] for node in pull['commits']['nodes']
                      if node['commit']['tree'] == commit['tree']
                      for name, result in results(node['commit']) if name not in ended]

    def issues(self):
        found = json.loads(run('gh', 'issue', 'list', '--state', 'open', '--limit', '200', '--json', 'number,title,labels'))
        return [{'number': issue['number'], 'title': issue['title'], 'labels': [{'name': label['name']} for label in issue['labels']]}
                for issue in found]


class Checkout:
    def __init__(self, part=ship_parts.WHOLE):
        self.part = part

    def full(self, commit):
        return run('git', 'rev-parse', '--verify', commit + '^{commit}')

    def last_tag(self, sha):
        """The newest version tag before the commit, and the commit of the tag. A tag with no number moves: it is no base."""
        if self.part.name and not self.part.tags:
            raise Unknown('the list of the parts does not name its version tags')
        tag = run('git', 'describe', '--tags', '--abbrev=0', '--match', self.part.tags + '*[0-9].[0-9]*', sha + '^')
        return tag, self.full(tag)


def passed(version):
    """The full run passed. A mark that a person set can ship too, but it tested nothing."""
    return ship_parts.marked(version.status) and not ship_parts.by_hand(version.status)


def versions(github, sha, part):
    """The versions of the part, newest first, as far as the last one that passed the full run."""
    found = []
    for version in part.versions(github.history(sha)):
        found.append(version)
        if passed(version):
            break
    if not found:
        raise Unknown('GitHub shows no history of this commit')
    return found


def known(read):
    """What read() gives, or the reason why nobody knows it."""
    try:
        return read(), None
    except (Unknown, ship_parts.Wrong) as unknown:
        return None, 'not known: %s' % unknown
    except (ValueError, LookupError, TypeError, AttributeError):
        # gh can succeed with a page of a proxy, or with data of another shape. That must not stop a release.
        return None, 'not known: GitHub gave an answer that nobody can read'


def some(lines):
    lines = list(lines)
    return lines[:SHOWN] + (['and %d more' % (len(lines) - SHOWN)] if len(lines) > SHOWN else [])


def full_run(history, part):
    newest, mark = history[0].status, history[0].decides['sha']
    where = 'on this commit' if mark == history[0].newest['sha'] else 'on %s, and nothing of %s changed since' % (mark[:9], part.name)
    if passed(history[0]):
        return ['passed ' + where]
    if ship_parts.by_hand(newest):
        newest = {'state': None, 'description': newest['description'][0].lower() + newest['description'][1:]}
    said = {'PENDING': 'runs now ', 'FAILURE': 'FAILED '}.get((newest or {}).get('state'), 'none ') + where
    lines = [said + (': ' + newest['description'] if newest and newest['description'] else '')]
    good = next((place for place, version in enumerate(history) if passed(version)), None)
    lines.append('no commit before it has passed one' if good is None else
                 'the last one that passed is %s, %s back' % (history[good].decides['sha'][:9], part.count(good, 'commits')))
    red = next((version for version in history[1:good] if version.status and version.status['state'] == 'FAILURE'), None)
    if red:
        lines.append('%s FAILED on %s: %s' % ('the last one before it' if good is None else 'a later one', red.decides['sha'][:9], red.status['description']))
    return lines


def not_tested(history, checkout, part):
    """The commits that the full run has not seen, and the line that says which they are."""
    # Only the last version can be without the commit that made it: the history ends before that.
    changes = [version.change for version in history if version.change]
    for place, version in enumerate(history):
        if passed(version):
            return changes[:place], '%s since the last full run that passed' % part.count(place, 'landings')
    tag, _ = known(lambda: checkout.last_tag(history[0].newest['sha']))
    for place, version in enumerate(history):
        if tag and tag[1] in version.shas:
            return changes[:place], '%s since %s. No full run passed' % (part.count(place, 'landings'), tag[0])
    newest = changes[:NO_BASE]
    return newest, 'not known since when: no full run passed, and no version tag is near. The last %s:' % part.count(len(newest), 'landings')


def left_red(commit):
    body = re.sub(r'<!--.*?-->|```.*?```', '', (commit['pull'] or {}).get('body') or '', flags=re.S)
    return ['#%d %s' % (commit['pull']['number'], re.sub(r'[*]+', '', line).strip(' -')) for line in body.splitlines()
            if re.match(r'[\s*-]*Left red:(?![\s*`]*none\b)', line, re.I)]


def door(commit):
    """one-way, two-way, or None when nobody assessed the landing."""
    found = re.search(r'🚪[^·\n]*?(one-way|two-way)', (commit['pull'] or {}).get('body') or '')
    return found and found.group(1)


def landings(history, checkout, part):
    commits, which = not_tested(history, checkout, part)
    yield 'NOT TESTED', [which, *some(commit['title'] for commit in commits)]
    # Each commit of a rebased pull request has the same body.
    yield 'LEFT RED', some(dict.fromkeys(line for commit in commits for line in left_red(commit))) or ['none named']
    one_way = [commit['title'] for commit in commits if door(commit) == 'one-way']
    silent = sum(door(commit) is None for commit in commits)
    yield "CAN'T UNDO", (some(one_way) or ['none named']) + (['not known for %d landings: nobody assessed them' % silent] if silent else [])


def checks(results):
    if not results:
        return ['not known: no check ran on this commit, or on a pull request with the same files']
    # A newer push or a lost machine cancels a run. That tells nothing when the same check came to an end in another run.
    ended = {name for name, result in results if result != 'cancelled'}
    results = [(name, result) for name, result in results if result != 'cancelled' or name not in ended]
    lines = ['%s: %s' % (word, ', '.join(sorted({name for name, each in results if each == result})))
             for result, word in (('failed', 'FAILED'), ('running', 'still running'), ('cancelled', 'not known, cancelled')) if any(each == result for _, each in results)]
    return lines or ['passed: ' + ', '.join(sorted({name for name, _ in results}))]


def report(github, checkout, sha, part=ship_parts.WHOLE):
    reads = (lambda: versions(github, sha, part), lambda: list(github.checks(sha)), github.issues)
    with concurrent.futures.ThreadPoolExecutor() as pool:
        (history, no_history), (results, no_results), (issues, no_issues) = pool.map(known, reads)
    if no_history:
        for name in 'FULL RUN', 'NOT TESTED', 'LEFT RED', "CAN'T UNDO":
            yield name, [no_history]
    else:
        yield 'FULL RUN', full_run(history, part)
        yield from landings(history, checkout, part)
    yield 'CI', [no_results] if no_results else checks(results)
    flaky = [issue for issue in issues or [] if 'flaky' in [label['name'] for label in issue['labels']]]
    yield 'BUGS', [no_issues] if no_issues else some('#%(number)d %(title)s' % issue for issue in issues if issue not in flaky) or ['no open issue']
    yield 'FLAKY', [no_issues] if no_issues else ['%d tests have an open issue' % len(flaky)]


def page(sha, sections, part):
    lines = ['The risks of a release of %s%s' % (part.name + ' at ' if part.name else '', sha[:9]), '']
    for name, said in sections:
        lines += ['  %-12s%s' % (name if not place else '', line) for place, line in enumerate(said)]
    return '\n'.join(lines)


def not_the_landing(number, sha):
    """Why the commit is not the merge of a pull request that tells its risks, or None when it is."""
    def read():
        pull = json.loads(run('gh', 'pr', 'view', number, '--json', 'state,mergeCommit,body'))
        return pull['state'], (pull['mergeCommit'] or {}).get('oid'), pull['body'] or ''
    pull, unknown = known(read)
    if unknown:
        return unknown
    state, merge, body = pull
    if state != 'MERGED':
        return '#%s is not merged' % number
    if merge != sha:
        return '#%s was merged as %s, and this is %s. Check out the merge commit' % (number, merge[:9] if merge else 'an unknown commit', sha[:9])
    if not re.search(r'^#+ *What we release\b', re.sub(r'<!--.*?-->|```.*?```', '', body, flags=re.S), re.I | re.M):
        return '#%s has no part "What we release". Write there what changes, what can break and what to check' % number
    return None


def agreed():
    if os.environ.get('RISKS') == 'seen':
        return True
    if not sys.stdin.isatty():
        print('release_risks: nobody can answer here. Show this to the person who decides, then run it again with RISKS=seen.',
              file=sys.stderr)
        return False
    try:
        return input('\nRelease it? [y/N] ').strip().lower() in ('y', 'yes')
    except (EOFError, KeyboardInterrupt):
        return False


def main(args):
    if any(each.startswith('-') and each not in ('--ask', '--part', '--landing') for each in args):
        print(__doc__, file=sys.stderr)
        return 2
    try:
        part, args = ship_parts.choose(args)
    except ship_parts.Wrong as wrong:
        print('release_risks: %s' % wrong, file=sys.stderr)
        return 2
    ask = args[:1] == ['--ask']
    landing = args[1:2] if args[:1] == ['--landing'] else None
    commits = args[2:] if landing is not None else args[1:] if ask else args
    if len(commits) > 1 or any(commit.startswith('-') for commit in commits) or landing is not None and not re.fullmatch('[1-9][0-9]*', ''.join(landing)):
        print(__doc__, file=sys.stderr)
        return 2
    checkout = Checkout(part)
    try:
        sha = checkout.full(*commits or ['HEAD'])
    except Unknown as unknown:
        print('release_risks: %s' % unknown, file=sys.stderr)
        return 2
    if landing:
        wrong = not_the_landing(landing[0], sha)
        print('release_risks: %s.' % wrong if wrong else '%s is the landing of #%s, which tells its risks.' % (sha[:9], landing[0]),
              file=sys.stderr if wrong else sys.stdout)
        return 5 if wrong else 0
    github = GitHub(part)
    newest = known(lambda: next(part.versions(github.history(sha)), None))[0] if ask else None
    if newest and ship_parts.marked(newest.status):
        mark = newest.decides['sha']
        print('%s is good to ship%s. %s%s.' % (sha[:9], part.words, newest.status['description'],
                                               '' if mark == newest.newest['sha'] else ' on ' + mark[:9]))
        return 0
    print(page(sha, report(github, checkout, sha, part), part), flush=True)
    return 0 if not ask or agreed() else 5


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
