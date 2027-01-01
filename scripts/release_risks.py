#!/usr/bin/env python3
# release_risks.py 4 - a copy of muxify-dev/muxify-mobile scripts/release_risks.py @ 7d0ab27; fix it there, then run scripts/shared-scripts update.
"""Shows what you risk when you release a commit. It decides nothing: a commit with no full run can go out too.

    python3 -I scripts/release_risks.py [<commit>]         the risks of the commit, HEAD without one
    python3 -I scripts/release_risks.py --ask [<commit>]   the same, then asks if it goes out: exit 0 yes, 5 no or nobody to ask.
                                                           A commit that is good to ship needs no question: one line says why

    FULL RUN     the commit status good-to-ship, where the repository has one
    CI           the checks of this commit on GitHub, and those of its pull request when both have the same files: a merge makes
                 a new commit, and the checks stay on the old one
    NOT TESTED   what landed after the last commit that passed the full run, or else after the last version tag, or else
                 the last 50 landings
    LEFT RED     the failed checks that those pull requests name
    CAN'T UNDO   those pull requests whose assessment says one-way door
    BUGS, FLAKY  the open issues on GitHub

"not known" means that nobody can tell, and never that all is well. RISKS=seen answers yes to --ask, for a release that
has no terminal: show the report to the person who decides, and set it only after their yes.
"""

import concurrent.futures
import json
import os
import re
import subprocess
import sys

GOOD = 'good-to-ship'
BY_HAND = 'Set by hand: '
PAGES = 3
NO_BASE = 50
SHOWN = 8
HISTORY = """
query($owner: String!, $repo: String!, $oid: GitObjectID!, $context: String!, $after: String) {
  repository(owner: $owner, name: $repo) { object(oid: $oid) { ... on Commit {
    history(first: 100, after: $after) {
      pageInfo { hasNextPage endCursor }
      nodes { oid message status { context(name: $context) { state description } }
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
        if name != GOOD and result not in ('SKIPPED', 'NEUTRAL'):
            yield name, {'SUCCESS': 'passed', 'PENDING': 'running', 'EXPECTED': 'running', 'CANCELLED': 'cancelled'}.get(result, 'failed')


class GitHub:
    def ask(self, query, **values):
        fields = [part for name, value in values.items() for part in ('-f', '%s=%s' % (name, value))]
        answer = json.loads(run('gh', 'api', 'graphql', '-F', 'owner={owner}', '-F', 'repo={repo}', '-f', 'query=' + query, *fields))
        found = answer['data']['repository']['object']
        if not found:
            raise Unknown('GitHub does not have this commit')
        return found

    def history(self, sha):
        """The commit and those before it, newest first, as far as the last one that passed the full run."""
        found, after = [], {}
        for _ in range(PAGES):
            page = self.ask(HISTORY, oid=sha, context=GOOD, **after)['history']
            for node in page['nodes']:
                pulls = node['associatedPullRequests']['nodes']
                found.append({'sha': node['oid'], 'title': node['message'].split('\n')[0],
                              'full_run': (node['status'] or {}).get('context'), 'pull': pulls[0] if pulls else None})
                if passed(found[-1]):
                    return found
            if not page['pageInfo']['hasNextPage']:
                break
            after = {'after': page['pageInfo']['endCursor']}
        if not found:
            raise Unknown('GitHub shows no history of this commit')
        return found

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
    def full(self, commit):
        return run('git', 'rev-parse', '--verify', commit + '^{commit}')

    def last_tag(self, sha):
        """The newest version tag before the commit, and the commit of the tag. A tag with no number moves: it is no base."""
        tag = run('git', 'describe', '--tags', '--abbrev=0', '--match', '*[0-9].[0-9]*', sha + '^')
        return tag, self.full(tag)


def marked(commit):
    return bool(commit['full_run']) and commit['full_run']['state'] == 'SUCCESS'


def by_hand(commit):
    return marked(commit) and (commit['full_run']['description'] or '').startswith(BY_HAND)


def passed(commit):
    """The full run passed. A mark that a person set can ship too, but it tested nothing."""
    return marked(commit) and not by_hand(commit)


def known(read):
    """What read() gives, or the reason why nobody knows it."""
    try:
        return read(), None
    except Unknown as unknown:
        return None, 'not known: %s' % unknown
    except (ValueError, LookupError, TypeError, AttributeError):
        # gh can succeed with a page of a proxy, or with data of another shape. That must not stop a release.
        return None, 'not known: GitHub gave an answer that nobody can read'


def some(lines):
    lines = list(lines)
    return lines[:SHOWN] + (['and %d more' % (len(lines) - SHOWN)] if len(lines) > SHOWN else [])


def full_run(history):
    newest = history[0]['full_run']
    if passed(history[0]):
        return ['passed on this commit']
    if by_hand(history[0]):
        newest = {'state': None, 'description': newest['description'][0].lower() + newest['description'][1:]}
    said = {'PENDING': 'runs now on this commit', 'FAILURE': 'FAILED on this commit'}.get((newest or {}).get('state'), 'none on this commit')
    lines = [said + (': ' + newest['description'] if newest and newest['description'] else '')]
    good = next((place for place, commit in enumerate(history) if passed(commit)), None)
    lines.append('no commit before it has passed one' if good is None else
                 'the last one that passed is %s, %d commits back' % (history[good]['sha'][:9], good))
    red = next((commit for commit in history[1:good] if commit['full_run'] and commit['full_run']['state'] == 'FAILURE'), None)
    if red:
        lines.append('%s FAILED on %s: %s' % ('the last one before it' if good is None else 'a later one', red['sha'][:9], red['full_run']['description']))
    return lines


def not_tested(history, checkout):
    """The commits that the full run has not seen, and the line that says which they are."""
    for place, commit in enumerate(history):
        if passed(commit):
            return history[:place], '%d landings since the last full run that passed' % place
    tag, _ = known(lambda: checkout.last_tag(history[0]['sha']))
    for place, commit in enumerate(history):
        if tag and commit['sha'] == tag[1]:
            return history[:place], '%d landings since %s. No full run passed' % (place, tag[0])
    newest = history[:NO_BASE]
    return newest, 'not known since when: no full run passed, and no version tag is near. The last %d landings:' % len(newest)


def left_red(commit):
    body = re.sub(r'<!--.*?-->|```.*?```', '', (commit['pull'] or {}).get('body') or '', flags=re.S)
    return ['#%d %s' % (commit['pull']['number'], re.sub(r'[*]+', '', line).strip(' -')) for line in body.splitlines()
            if re.match(r'[\s*-]*Left red:(?![\s*`]*none\b)', line, re.I)]


def door(commit):
    """one-way, two-way, or None when nobody assessed the landing."""
    found = re.search(r'🚪[^·\n]*?(one-way|two-way)', (commit['pull'] or {}).get('body') or '')
    return found and found.group(1)


def landings(history, checkout):
    commits, which = not_tested(history, checkout)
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


def report(github, checkout, sha):
    reads = (lambda: github.history(sha), lambda: list(github.checks(sha)), github.issues)
    with concurrent.futures.ThreadPoolExecutor() as pool:
        (history, no_history), (results, no_results), (issues, no_issues) = pool.map(known, reads)
    if no_history:
        for name in 'FULL RUN', 'NOT TESTED', 'LEFT RED', "CAN'T UNDO":
            yield name, [no_history]
    else:
        yield 'FULL RUN', full_run(history)
        yield from landings(history, checkout)
    yield 'CI', [no_results] if no_results else checks(results)
    flaky = [issue for issue in issues or [] if 'flaky' in [label['name'] for label in issue['labels']]]
    yield 'BUGS', [no_issues] if no_issues else some('#%(number)d %(title)s' % issue for issue in issues if issue not in flaky) or ['no open issue']
    yield 'FLAKY', [no_issues] if no_issues else ['%d tests have an open issue' % len(flaky)]


def page(sha, parts):
    lines = ['The risks of a release of %s' % sha[:9], '']
    for name, said in parts:
        lines += ['  %-12s%s' % (name if not place else '', line) for place, line in enumerate(said)]
    return '\n'.join(lines)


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
    ask = args[:1] == ['--ask']
    commits = args[1:] if ask else args
    if len(commits) > 1 or any(commit.startswith('-') for commit in commits):
        print(__doc__, file=sys.stderr)
        return 2
    checkout = Checkout()
    try:
        sha = checkout.full(*commits or ['HEAD'])
    except Unknown as unknown:
        print('release_risks: %s' % unknown, file=sys.stderr)
        return 2
    github = GitHub()
    history = known(lambda: github.history(sha))[0] if ask else None
    if history and marked(history[0]):
        print('%s is good to ship. %s.' % (sha[:9], history[0]['full_run']['description']))
        return 0
    print(page(sha, report(github, checkout, sha)), flush=True)
    return 0 if not ask or agreed() else 5


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
