"""The e2e budget: what keeps the e2e suites to the catalogue and their waits honest.

    python3 -m scripts.verify.budget

`make test` runs it, so CI fails a change that breaks it. It reads the suites as source, and launches nothing.

1. Every check names the catalogue entry that it proves, with `@e2e('<kind>:<name>')` from `sandbox.py`: a seam, a
   journey, a gesture, drawing or focus mechanism, or a speed limit of catalogue.json. A behaviour that a Swift test
   can see gets a Swift test instead ("Which e2e checks exist" in docs/testing.md).
2. An entry has at most its `limit` of checks. A new behaviour of an entry extends the entry's check; a new kind of
   seam is a new entry in catalogue.json, in the same change, so the reviewer sees it.
3. The number of checks equals `checks` in budget.json. A new check raises the number in the same change, and a
   removed check lowers it, so the room it leaves does not fill again unseen.
4. A fixed `time.sleep` in the harness has an `# absence:` comment on its line or just above it: a sleep is for
   before asserting that something did not happen. A check waits for what it asserts.
5. A check deleted because a Swift test proves the same behaviour is listed in proven.json, with that Swift test. The
   Swift test must still exist, so the behaviour cannot lose its last proof unseen.
6. A speed limit (`perf:`) is a check of a perf suite, a suite whose name starts with PERF, and a perf suite has only
   speed limits. run.py runs a perf suite alone, after every other suite, so a speed limit measures the app and not
   the load of the suites beside it.
7. Every suite has a time limit in timing.json, a whole number of seconds, and timing.json names only suites that
   exist. run.py warns when a suite takes longer than its limit ("The time limits" in README.md).

The unmarked sleeps that were there before rule 4 are counted in budget.json (`sleeps`). The counts only go down: a
count that is no longer exact fails, so the list stays true.
"""

import ast
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
BUDGET = 'scripts/verify/budget.json'
SUITES = 'scripts/verify/suites'
CATALOGUE = 'scripts/verify/catalogue.json'
PROVEN = 'scripts/verify/proven.json'
TIMING = 'scripts/verify/timing.json'
# The Swift test roots: the app's and the CLI's, and each package's.
TESTS = ('Tests', 'Packages/*/Tests')
# The harness whose sleeps count: the suites and the modules beside them. The test_*.py files beside them check the
# runner, the lint and the sandbox, in `make test`, and launch no app.
HARNESS = 'scripts/verify'

# The part of an entry's id before the colon.
KINDS = {
    'seam': 'where the app meets a program or a file outside its own code',
    'journey': 'one user path across many seams, for one main area',
    'gesture': 'a real mouse or trackpad gesture, which an accessibility press skips',
    'drawing': 'a layout mechanism: where frames go and what size they are',
    'focus': 'which window or view has the focus, or is key',
    'perf': 'a speed limit of the running app',
}
MARKER = '# absence:'
# The name of a perf suite starts with this. run.py runs each one alone.
PERF = 'perf_'


def catalogue(root=ROOT):
    return json.loads((root/CATALOGUE).read_text())


def checks(root):
    """Each check in the suites, by its unittest id, with the catalogue entry its @e2e names or None."""
    found = {}
    for path in sorted((root/SUITES).glob('*.py')):
        tree = ast.parse(path.read_text(), str(path))
        for cls in (node for node in tree.body if isinstance(node, ast.ClassDef)):
            for method in cls.body:
                if isinstance(method, ast.FunctionDef) and method.name.startswith('test_'):
                    found['%s.%s.%s' % (path.stem, cls.name, method.name)] = reason(method)
    return found


def reason(method):
    for decorator in method.decorator_list:
        if (isinstance(decorator, ast.Call) and getattr(decorator.func, 'id', None) == 'e2e' and decorator.args
                and isinstance(decorator.args[0], ast.Constant)):
            return decorator.args[0].value
    return None


SWIFT_CASE = re.compile(r'^(?:@\w+\s+)*(?:final\s+)?class\s+(\w+)\s*:|^extension\s+(\w+)')
SWIFT_TEST = re.compile(r'^\s+(?:@\w+\s+)*func\s+(test\w+)\s*\(')


def swift_tests(root):
    """Each XCTest method, as TestClass.testMethod, from the class or extension that holds it."""
    found = set()
    for path in sorted(path for folder in TESTS for path in root.glob(folder + '/**/*.swift')):
        case = None
        for line in path.read_text().splitlines():
            head = SWIFT_CASE.match(line)
            if head:
                case = head.group(1) or head.group(2)
            test = SWIFT_TEST.match(line)
            if test and case:
                found.add('%s.%s' % (case, test.group(1)))
    return found


def unmarked_sleeps(root):
    """For each harness file, the lines of its fixed sleeps that have no absence marker."""
    found = {}
    for path in sorted((root/HARNESS).rglob('*.py')):
        name = path.relative_to(root).as_posix()
        if path.parent.name == 'verify' and path.name.startswith('test_'):
            continue
        source = path.read_text()
        lines = source.splitlines()
        for node in ast.walk(ast.parse(source, str(path))):
            if isinstance(node, ast.Call) and is_sleep(node.func) and not marked(lines, node.lineno):
                found.setdefault(name, []).append(node.lineno)
    return found


def is_sleep(func):
    return (isinstance(func, ast.Attribute) and func.attr == 'sleep' and getattr(func.value, 'id', None) == 'time'
            or isinstance(func, ast.Name) and func.id == 'sleep')


def marked(lines, lineno):
    """The marker on the sleep's own line, or in the comment lines just above it."""
    if MARKER in lines[lineno - 1]:
        return True
    above = lineno - 2
    while above >= 0 and lines[above].lstrip().startswith('#'):
        if MARKER in lines[above]:
            return True
        above -= 1
    return False


def time_limits(root=ROOT):
    """The time limit in seconds of each suite, by its name."""
    return json.loads((root/TIMING).read_text())


def timing_problems(root):
    suites = {path.stem for path in (root/SUITES).glob('*.py')}
    limits = time_limits(root)
    out = []
    for suite in sorted(suites - set(limits)):
        out.append('%s has no time limit in %s. Add "%s" with about 1.5 times its median seconds in run.json of '
                   'passed runs, rounded up ("The time limits" in scripts/verify/README.md).' % (suite, TIMING, suite))
    for suite in sorted(set(limits) - suites):
        out.append('%s names %s, which is not a suite in %s. Remove its entry, or rename it with the suite.'
                   % (TIMING, suite, SUITES))
    for suite, limit in sorted(limits.items()):
        if suite in suites and not (type(limit) is int and limit > 0):
            out.append('%s gives %s the limit %r. Give a whole number of seconds above 0.' % (TIMING, suite, limit))
    return out


def problems(root):
    budget = json.loads((root/BUDGET).read_text())
    entries = catalogue(root)
    found = checks(root)
    out = []
    for entry in entries:
        if entry.split(':', 1)[0] not in KINDS:
            out.append('%s in %s does not start with a kind. Name it <kind>:<name>, with a kind of: %s.'
                       % (entry, CATALOGUE, ', '.join(KINDS)))
    for check, entry in found.items():
        if entry is None:
            out.append('%s names no catalogue entry. Prove the behaviour with a Swift test instead; when only the '
                       'running app shows it, extend the check of its entry in %s, or mark it @e2e(\'<entry>\').'
                       % (check, CATALOGUE))
        elif entry is not None and entry not in entries:
            out.append('%s names %s, which is not in %s. Use an entry from the catalogue, or add the entry with its '
                       'limit in this change.' % (check, entry, CATALOGUE))
    for check, entry in found.items():
        suite = check.split('.', 1)[0]
        if entry in entries and entry.startswith('perf:') and not suite.startswith(PERF):
            out.append('%s names %s, a speed limit, in a suite that runs beside other suites. Move it to a suite '
                       'whose name starts with %s, which runs alone; keep the behaviour part here, without its time '
                       'bound.' % (check, entry, PERF))
        elif entry in entries and suite.startswith(PERF) and not entry.startswith('perf:'):
            out.append('%s names %s in a perf suite, which runs alone and last. Move it to a suite whose name does '
                       'not start with %s.' % (check, entry, PERF))
    counts = {}
    for entry in found.values():
        if entry in entries:
            counts[entry] = counts.get(entry, 0) + 1
    for entry, have in sorted(counts.items()):
        limit = entries[entry]['limit']
        if have > limit:
            out.append('%s has %d checks and its limit is %d. Extend the existing check with a row, or raise the limit '
                       'in %s in this change.' % (entry, have, limit, CATALOGUE))
    if len(found) > budget['checks']:
        out.append('The suites have %d checks and the budget is %d. Prove the new behaviour with a Swift test, or, '
                   'when it needs the running app, set checks to %d in %s in this change, so the reviewer sees it.'
                   % (len(found), budget['checks'], len(found), BUDGET))
    elif len(found) < budget['checks']:
        out.append('The suites have %d checks and the budget is %d. Set checks to %d in %s, so the room does not '
                   'fill again.' % (len(found), budget['checks'], len(found), BUDGET))
    proven = json.loads((root/PROVEN).read_text()) if (root/PROVEN).exists() else {}
    tests = swift_tests(root) if proven else set()
    for check, entry in sorted(proven.items()):
        if check in found:
            out.append('%s is in %s but is still a check. Delete the check, or remove its entry.' % (check, PROVEN))
        for test in entry['swift']:
            if test not in tests:
                out.append('%s names %s as its proof, which is no longer a Swift test. Name the test that proves %r '
                           'now, or bring the check back.' % (check, test, entry['asserts']))
    sleeps = unmarked_sleeps(root)
    for name in sorted(set(sleeps) | set(budget['sleeps'])):
        have, allowed = len(sleeps.get(name, [])), budget['sleeps'].get(name, 0)
        if have > allowed:
            out.append('%s has a fixed sleep with no %r comment, at line %s. Wait for what the check asserts '
                       '(sandbox.wait, wait_rows, wait_shown). Sleep only before asserting that something did not '
                       'happen, and say what with the marker.' % (name, MARKER, ', '.join(map(str, sleeps[name]))))
        elif have < allowed:
            out.append('%s has %d unmarked sleeps and %s allows %d. Set it to %d in sleeps, or remove the entry at 0.'
                       % (name, have, BUDGET, allowed, have))
    return out + timing_problems(root)


def main():
    found = problems(ROOT)
    for problem in found:
        print(problem, file=sys.stderr)
    return 1 if found else 0


if __name__ == '__main__':
    sys.exit(main())
