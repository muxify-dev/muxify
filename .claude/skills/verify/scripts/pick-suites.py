#!/usr/bin/env python3
"""Names the verify suites that guard the changed files, from the feature map in ../features/.

    pick-suites.py              suites for the files changed against master, committed or not
    pick-suites.py PATH ...     suites for these repo-relative paths
    pick-suites.py --check      fails when a suite in scripts/verify/suites/ is in no feature file

Each feature file has one `Suites:` line and one `Guards:` line, each a list of backticked values.
A Guards value is an fnmatch glob from the repo root; `*` also matches `/`.
Output: one line per matched feature with its suites; run the one or two whose subject the change
touches. Only paths under Sources/ and scripts/verify/ count. Paths that no feature guards go to
stderr: grep scripts/verify/suites/ for their terms.
The README's Suites: and Guards: lines stand for the harness itself.
"""

import fnmatch
import pathlib
import re
import subprocess
import sys

SKILL = pathlib.Path(__file__).resolve().parents[1]
REPO = SKILL.parents[2]
FEATURES = SKILL/'features'
SUITES = REPO/'scripts/verify/suites'


def values(text, label):
    line = next((line for line in text.splitlines() if line.startswith(label + ':')), '')
    return re.findall(r'`([^`]+)`', line)


def feature_map():
    found = {}
    for path in sorted(FEATURES.glob('*.md')):
        text = path.read_text()
        # The README's lines cover the harness itself, which is no user feature.
        found['harness' if path.name == 'README.md' else path.stem] = dict(suites=values(text, 'Suites'), guards=values(text, 'Guards'))
    return found


def changed_files():
    def lines(*args):
        return subprocess.run(['git', *args], cwd=REPO, capture_output=True, text=True, check=True).stdout.splitlines()
    base = lines('merge-base', 'master', 'HEAD')[0]
    files = set(lines('diff', '--name-only', base))
    files |= set(lines('ls-files', '--others', '--exclude-standard'))
    return sorted(files)


def check(features):
    every = {path.stem for path in SUITES.glob('*.py')}
    named = {suite for feature in features.values() for suite in feature['suites']}
    missing, unknown = sorted(every - named), sorted(named - every)
    for suite in missing:
        print('no feature file names suite %s' % suite)
    for suite in unknown:
        print('a feature file names %s, which is not in %s' % (suite, SUITES.relative_to(REPO)))
    for name, feature in features.items():
        if not feature['suites'] or not feature['guards']:
            print('%s.md has no Suites: or no Guards: line' % name)
    return 1 if missing or unknown else 0


def main(args):
    features = feature_map()
    if args == ['--check']:
        return check(features)
    # Only app code and the harness change what the app does; a doc or a skill needs no suite.
    paths = [path for path in args or changed_files() if path.startswith(('Sources/', 'scripts/verify/'))]
    if not paths:
        print('no changed file under Sources/ or scripts/verify/: no suite to run')
        return 0
    picked, unguarded = [], []
    for path in paths:
        hits = [name for name, feature in features.items()
                if any(fnmatch.fnmatch(path, glob) for glob in feature['guards'])]
        if not hits:
            unguarded.append(path)
        picked += [name for name in hits if name not in picked]
    for name in picked:
        print('%-18s %s' % (name, ' '.join(features[name]['suites'])))
    for path in unguarded:
        print('no feature guards %s' % path, file=sys.stderr)
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
