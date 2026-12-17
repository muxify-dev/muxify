"""One GitHub issue per flaky check: what scripts/full-run.sh does with a FLAKY check after a full run.

    python3 -I scripts/flaky_issues.py verdict <run.json>
    python3 -I scripts/flaky_issues.py report <run.json> --repo <owner/name> --commit <sha> [--unlimited]

`verdict` prints `fail` when a check of the run failed, or `pass`. A FLAKY check does not fail the run: it goes to its
own issue. `report` keeps the issues. The contract is the same in muxify-mobile (scripts/flaky_issues.py there):

- A flaky check has one issue: label `flaky`, title `Flaky: <check>`, and the marker `<!-- muxify-flaky: <check> -->`
  in its body. The check is the id of run.json without its package: `<suite>.<Class>.<test>`. The issue is found by
  the marker, so a second report never opens a second issue.
- A run that sees the check FLAKY rewrites the issue body: first seen, last seen, times seen, the first failure
  symptom, and the run and the commit. It adds no comment. A run is counted once, however often it is reported.
- A closed issue whose check is FLAKY again is reopened, with one comment that says the flake came back.
- A person closes the issue, with the PR that fixes the flake. A passed check never closes it.
- An unlimited run (--unlimited, and a run.json that ran every suite) closes, with a comment, each open issue whose check is no longer a test in
  scripts/verify/suites/. It closes only the issue of a check id that a run reports, not one that a person wrote for a
  Swift test or for a row of a check.

With MUXIFY_FULL_RUN_DRY_RUN=1 each gh command that writes is printed and not run."""

import ast
import argparse
import json
import os
import pathlib
import re
import shlex
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parents[1]
SUITES = ROOT/'scripts/verify/suites'
PACKAGE = 'scripts.verify.suites.'
LABEL = 'flaky'
MARKER = re.compile(r'<!-- muxify-flaky: (.+?) -->')
STATE = re.compile(r'<!-- muxify-flaky-state: (\{.*?\}) -->')
SYMPTOM_LINES = 12


def run_failed(summary):
    """Whether a check of the run failed. FLAKY checks, slow suites and the gate do not decide it."""
    return bool(summary['failed'])


def flaky_checks(summary):
    """{check: the first failure message of its first FLAKY verdict}, for each check of every round."""
    found = {}
    for one in summary['rounds']:
        for suite in one['suites']:
            for check in suite['checks']:
                if check['verdict'] == 'FLAKY':
                    found.setdefault(check['check'].replace(PACKAGE, ''), (check['first'].get('error') or '').strip())
    return found


def existing_checks(suites=SUITES):
    """Every name that a check id of scripts/verify/suites/ can have: suite, suite.Class and suite.Class.test_name."""
    names = set()
    for path in suites.glob('*.py'):
        names.add(path.stem)
        for cls in ast.walk(ast.parse(path.read_text())):
            if isinstance(cls, ast.ClassDef):
                names.add('%s.%s' % (path.stem, cls.name))
                names |= {'%s.%s.%s' % (path.stem, cls.name, node.name) for node in cls.body
                          if isinstance(node, ast.FunctionDef) and node.name.startswith('test_')}
    return names


def exists(check, names):
    """A fixture error, `setUpClass (suite.Class)`, stands for the class it names."""
    return (check[check.index('(') + 1:-1] if check.endswith(')') else check) in names


# The ids that a run reports: `suite.Class.test_name`, or a fixture error such as `setUpClass (suite.Class)`.
REPORTED = re.compile(r'^(\w+\.\w+\.test_\w+|\w+ \(\w+\.\w+\))$')


def reported(check):
    """Whether a run can report the check. Only such an issue can be closed as gone: a person can write the marker
    for a Swift test or for a row of a check, which no run reports, so their absence says nothing."""
    return bool(REPORTED.match(check))


class Gh:
    """gh on one repository. A read always runs. A write is printed, not run, when dry is true."""

    def __init__(self, repo, dry):
        self.repo, self.dry = repo, dry

    def read(self, *args):
        return subprocess.run(['gh', '-R', self.repo, *args], capture_output=True, text=True, check=True).stdout

    def write(self, *args):
        if self.dry:
            print('would run: gh -R %s' % self.repo + ''.join(' ' + shlex.quote(arg) for arg in args))
        else:
            subprocess.run(['gh', '-R', self.repo, *args], check=True, stdout=subprocess.DEVNULL)


def issues(gh):
    """{check: (number, open, body)} of every issue with the label, found by its marker."""
    found = {}
    for one in json.loads(gh.read('issue', 'list', '--label', LABEL, '--state', 'all', '--limit', '1000',
                                  '--json', 'number,state,body') or '[]'):
        marker = MARKER.search(one['body'] or '')
        if marker:
            found[marker.group(1)] = (one['number'], one['state'].upper() == 'OPEN', one['body'])
    return found


def body_of(check, state):
    symptom = '\n'.join(state['symptom'].splitlines()[:SYMPTOM_LINES]) or '(no message)'
    return '\n'.join([
        '<!-- muxify-flaky: %s -->' % check,
        '<!-- muxify-flaky-state: %s -->' % json.dumps(state, sort_keys=True),
        'The check `%s` failed in a full run of master, and passed on a rerun: it is FLAKY. Find the cause and fix it,'
        ' and close this issue with the PR that fixes it.' % check,
        '',
        '- First seen: %s, run `%s`, commit `%s`' % (state['first']['date'], state['first']['run'], state['first']['commit'][:12]),
        '- Last seen: %s, run `%s`, commit `%s`' % (state['last']['date'], state['last']['run'], state['last']['commit'][:12]),
        '- Times seen: %d' % state['times'],
        '',
        'The first failure symptom, from the first run that saw it:',
        '',
        '```',
        symptom,
        '```',
    ])


def next_state(old, symptom, run):
    """The state after a run. The same run counts once, so a report that runs again changes nothing."""
    seen = dict(date=run['date'], run=run['run'], commit=run['commit'])
    if old is None:
        return dict(first=seen, last=seen, times=1, symptom=symptom)
    if old['last']['run'] == run['run']:
        return old
    return dict(first=old['first'], last=seen, times=old['times'] + 1, symptom=old['symptom'])


def report(gh, flaky, names, run, unlimited):
    """flaky: {check: symptom} of the run. names: what a check can be on master. run: dict(run, commit, date)."""
    known = issues(gh)
    labelled = None
    for check, symptom in sorted(flaky.items()):
        number, is_open, old = known.get(check, (None, False, None))
        match = STATE.search(old or '')
        state = next_state(json.loads(match.group(1)) if match else None, symptom, run)
        body = body_of(check, state)
        if number is None:
            if labelled is None:
                labelled = LABEL in {one['name'] for one in json.loads(gh.read('label', 'list', '--limit', '1000', '--json', 'name'))}
                if not labelled:
                    gh.write('label', 'create', LABEL, '--color', 'FBCA04', '--description', 'A check that fails, then passes on a rerun')
            gh.write('issue', 'create', '--title', 'Flaky: %s' % check, '--label', LABEL, '--body', body)
            continue
        if body != old:
            gh.write('issue', 'edit', str(number), '--body', body)
        if not is_open:
            gh.write('issue', 'reopen', str(number), '--comment',
                     'The flake came back: run `%s` on commit `%s` saw `%s` FLAKY again.' % (run['run'], run['commit'][:12], check))
    if unlimited:
        for check, (number, is_open, _) in sorted(known.items()):
            if is_open and check not in flaky and reported(check) and not exists(check, names):
                gh.write('issue', 'close', str(number), '--comment',
                         '`%s` is no longer a check on master (commit `%s`), so this flake is gone.' % (check, run['commit'][:12]))


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('command', choices=('verdict', 'report'))
    parser.add_argument('run_json')
    parser.add_argument('--repo')
    parser.add_argument('--commit')
    parser.add_argument('--unlimited', action='store_true')
    args = parser.parse_args(argv)
    summary = json.loads(pathlib.Path(args.run_json).read_text())
    if args.command == 'verdict':
        print('fail' if run_failed(summary) else 'pass')
        return 0
    run = dict(run=summary['run'], commit=args.commit, date=time.strftime('%Y-%m-%d', time.gmtime()))
    ran = {suite['suite'] for one in summary['rounds'] for suite in one['suites']}
    every = {path.stem for path in SUITES.glob('*.py')}
    report(Gh(args.repo, os.environ.get('MUXIFY_FULL_RUN_DRY_RUN') == '1'), flaky_checks(summary), existing_checks(), run,
           args.unlimited and ran == every)
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
