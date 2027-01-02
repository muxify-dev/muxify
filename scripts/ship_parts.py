#!/usr/bin/env python3
# ship_parts.py 2 - a copy of muxify-dev/muxify-mobile scripts/ship_parts.py @ 2ba24c0; fix it there, then run scripts/shared-scripts update.
"""What scripts/good_to_ship.py and scripts/release_risks.py share: the commit status that says that a commit can ship,
and the parts of a repository that ships more than one thing.

Such a repository lists its parts in scripts/ship-parts.ini, one section for each. A repository without the file ships
as a whole.

    [ios]
    folders =
        apps/ios
        packages/core
    # The prompts on the server decide what the app does, and no folder of the app shows that.
    links =
        server/prompts
    full-run = make full-run PART=ios
    tags = ios/

    folders    where the part lives: one path on each line, from the root of the repository. Parts can share a folder
    links      optional: paths of other parts that change what this one does
    full-run   the command of its full run
    tags       optional: what its version tags start with. The release report counts from the newest one when no full run
               passed

Each part has a commit status of its own, good-to-ship/<part>. Its mark stays valid until a commit changes one of its
folders or links, so the newest commit can be good for a part by a mark on an older commit.
"""

import configparser
import pathlib
import re
import subprocess

GOOD = 'good-to-ship'
BY_HAND = 'Set by hand: '
ROOT = pathlib.Path(__file__).resolve().parent.parent
LIST = 'scripts/ship-parts.ini'
KEYS = {'folders', 'links', 'full-run', 'tags'}


class Wrong(Exception):
    """The list of the parts, or the part that a command names, is wrong."""
    code = 2


def git(*args):
    done = subprocess.run(['git', '-C', str(ROOT), *args], capture_output=True, text=True)
    if done.returncode:
        raise Wrong('git %s failed: %s' % (args[0], done.stderr.strip()))
    return done.stdout


def marked(status):
    return bool(status) and status['state'] == 'SUCCESS'


def by_hand(status):
    """A person set the mark. Such a commit can ship too, but the mark tested nothing."""
    return marked(status) and (status['description'] or '').startswith(BY_HAND)


def inside(path, folders):
    return any(path == folder or path.startswith(folder + '/') for folder in folders)


class Version:
    """Commits, newest first, that all hold the same files of a part. So a mark on one of them is a mark on all."""

    def __init__(self, commits, changed=True):
        self.commits, self.newest = commits, commits[0]
        # The commit that made this version, or None when the history that was read ends before it.
        self.change = commits[-1] if changed else None
        self.shas = [commit['sha'] for commit in commits]
        # The newest result decides. A run that goes on, or that did not run to its end, is none.
        self.decides = max(commits, key=lambda commit: (
            bool(commit['status']), (commit['status'] or {}).get('state') in ('SUCCESS', 'FAILURE'),
            (commit['status'] or {}).get('createdAt') or ''))
        self.status = self.decides['status']


class Part:
    """One thing that the repository ships. With no name it is the whole repository."""

    def __init__(self, name=None, folders=(), links=(), full_run=None, tags=''):
        self.name, self.folders, self.links, self.full_run, self.tags = name, folders, links, full_run, tags
        self.paths = [*folders, *links]
        self.context = GOOD + ('/' + name if name else '')
        self.words = ' for ' + name if name else ''

    def count(self, number, word):
        return '%d %s' % (number, 'changes of ' + self.name if self.name else word)

    def pages(self, number):
        """How far back to read for a mark. A quiet part can have its mark behind many commits of the others."""
        return number * 5 if self.name else number

    def versions(self, history):
        """The history, newest first, as versions. Each commit changes the whole repository, but not each part."""
        if not self.name:
            yield from (Version([commit]) for commit in history)
            return
        commits, changed = [], None
        for commit in history:
            if changed is None:
                changed = first_parents(commit['sha'], self)
            # A commit that came in with a merge is not on the line. The merge counts for it.
            if commit['sha'] in changed:
                commits.append(commit)
                if changed[commit['sha']]:
                    yield Version(commits)
                    commits = []
        if commits:
            yield Version(commits, changed=False)


WHOLE = Part()


def first_parents(sha, part):
    """Each commit on the line of first parents of this one, and if it changed the part. A commit from before a change of
    the list counts also by the list of its own time: a folder that moved had another name then."""
    if subprocess.run(['git', '-C', str(ROOT), 'cat-file', '-e', sha + '^{commit}'], capture_output=True).returncode:
        git('fetch', '--quiet', 'origin', 'HEAD')

    def line(*paths):
        return git('rev-list', '--first-parent', sha, '--', *(':(top,literal)' + path for path in paths)).split()
    commits, changed, lists = line(), set(line(*part.paths)), set(line(LIST))
    newer = 0
    for place, commit in enumerate(commits, 1):
        if commit in lists:
            try:
                then = read_list(git('show', '%s:%s' % (commit, LIST)))
                paths = part_of(then, part.name).paths if part.name in then else []
                if paths and paths != part.paths:
                    changed.update(set(line(*paths)).intersection(commits[newer:place]))
            except (Wrong, UnicodeDecodeError):
                # No command works with a wrong list, so no mark came from it.
                pass
            # The older list counts for this commit too: it can change a folder and take it out of the list.
            newer = place - 1
    return {commit: commit in changed for commit in commits}


def tracked():
    return [path for path in git('ls-files', '-z').split('\0') if path]


def read_list(text):
    read = configparser.ConfigParser(interpolation=None, default_section='')
    try:
        read.read_string(text)
    except configparser.Error as error:
        raise Wrong('%s: %s' % (LIST, str(error).replace('\n', ' ')))
    return read


def part_of(read, name):
    section = read[name]

    def paths(key):
        return [line.strip().rstrip('/') for line in section.get(key, '').splitlines() if line.strip()]
    return Part(name, paths('folders'), paths('links'), section.get('full-run', '').strip(), section.get('tags', '').strip())


def parts():
    """The parts that the list names, or none when the repository has no list."""
    file = ROOT/LIST
    if not file.exists():
        return []
    try:
        read = read_list(file.read_text(encoding='utf-8'))
    except UnicodeDecodeError as error:
        raise Wrong('%s: %s' % (LIST, error))
    files, found = tracked(), []
    for name in read.sections():
        part = part_of(read, name)
        wrong = ['the name has other characters than letters, digits, ".", "_" and "-"'] * (not re.fullmatch(r'[\w.-]+', name))
        wrong += ['there is no key ' + key for key in read[name] if key not in KEYS]
        wrong += ['%s is missing' % key for key, value in (('folders', part.folders), ('full-run', part.full_run)) if not value]
        # A wrong path would let the mark of the part stay valid for ever.
        wrong += ['git has no file in ' + path for path in part.paths if not any(inside(file, [path]) for file in files)]
        if wrong:
            raise Wrong('%s, [%s]: %s' % (LIST, name, '; '.join(wrong)))
        found.append(part)
    if not found:
        raise Wrong(LIST + ' names no part')
    return found


def choose(args):
    """The part that "--part <name>" names, or the whole repository when it has no parts, and the other arguments."""
    ends = args.index('--') if '--' in args else len(args)
    name = None
    if '--part' in args[:ends]:
        place = args.index('--part')
        name, args = ' '.join(args[place + 1:place + 2]), args[:place] + args[place + 2:]
    known = {part.name: part for part in parts()}
    if not known:
        if name is not None:
            raise Wrong('this repository has no parts: it has no ' + LIST)
        return WHOLE, args
    if name not in known:
        raise Wrong('%s. Use one of: %s' % (
            'this repository has parts, so name one' if name is None else 'there is no part "%s"' % name,
            ', '.join('--part ' + each for each in known)))
    return known[name], args


def described(known):
    """The parts for a reader, and what is in none of them: a change there takes no mark away."""
    for part in known:
        yield '%s: %s' % (part.name, part.full_run)
        yield '    folders: ' + ', '.join(part.folders)
        if part.links:
            yield '    links: ' + ', '.join(part.links)
    paths = [path for part in known for path in part.paths]
    nowhere = {}
    for file in tracked():
        if not inside(file, paths):
            steps = file.split('/')
            tops = ('/'.join(steps[:end]) for end in range(1, len(steps) + 1))
            nowhere[next(top for top in tops if not any(path.startswith(top + '/') for path in paths))] = None
    yield 'in no part: ' + (', '.join(nowhere) or 'nothing')
