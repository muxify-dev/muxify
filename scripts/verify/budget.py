"""The e2e budget: what keeps the e2e suites small and their waits honest.

    python3 -m scripts.verify.budget

`make test` runs it, so CI fails a change that breaks it. It reads the suites as source, and launches nothing.

1. Every check says why it needs the running app, with `@e2e('<reason>')` from `sandbox.py`. A behaviour that a
   Swift test can see gets a Swift test instead ("Prove each behaviour once" in docs/testing.md).
2. The number of checks equals `checks` in budget.json. A new check past it raises the number in the same change, so
   the reviewer sees each step up. A removed check lowers it, so the room it leaves does not fill again unseen.
3. A fixed `time.sleep` in the harness has an `# absence:` comment on its line or just above it: a sleep is for
   before asserting that something did not happen. A check waits for what it asserts.

4. A check deleted because a Swift test proves the same behaviour is listed in proven.json, with that Swift test. The
   Swift test must still exist, so the behaviour cannot lose its last proof unseen.

The checks and sleeps from before these rules are listed in budget.json (`unreasoned`, `sleeps`). Each list only
shrinks: an entry that is no longer true fails, so the list stays exact.
"""

import ast
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
BUDGET = 'scripts/verify/budget.json'
SUITES = 'scripts/verify/suites'
PROVEN = 'scripts/verify/proven.json'
# The Swift test roots: the app's and the CLI's, and each package's.
TESTS = ('Tests', 'Packages/*/Tests')
# The harness whose sleeps count: the suites and the modules beside them. The test_*.py files beside them check the
# runner, the lint and the sandbox, in `make test`, and launch no app.
HARNESS = 'scripts/verify'

REASONS = {
    'journey': 'a user path across the app, tmux and other processes, that only the whole app proves',
    'gesture': 'a real mouse or trackpad gesture, which an accessibility press skips',
    'drawing': 'what a frame shows: a place, a size, a layout, a colour',
    'focus': 'which window or view has the focus, or is key',
    'wiring': 'a path between tmux, the CLI or a host and the running app, that no Swift test connects',
}
MARKER = '# absence:'


def checks(root):
    """Each check in the suites, by its unittest id, with the reason its @e2e gives or None."""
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


def problems(root):
    budget = json.loads((root/BUDGET).read_text())
    found = checks(root)
    unreasoned = set(budget['unreasoned'])
    out = []
    for check, why in found.items():
        if why is None and check not in unreasoned:
            out.append('%s has no @e2e reason. Prove the behaviour with a Swift test instead; when it needs the '
                       'running app, add @e2e with one of: %s.' % (check, ', '.join(REASONS)))
        elif why is not None and why not in REASONS:
            out.append('%s gives @e2e(%r), which is not a reason. Use one of: %s.' % (check, why, ', '.join(REASONS)))
    for check in sorted(unreasoned):
        if check not in found:
            out.append('%s is in unreasoned in %s but is no longer a check. Remove it from the list.' % (check, BUDGET))
        elif found[check] is not None:
            out.append('%s now has an @e2e reason. Remove it from unreasoned in %s.' % (check, BUDGET))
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
    return out


def main():
    found = problems(ROOT)
    for problem in found:
        print(problem, file=sys.stderr)
    return 1 if found else 0


if __name__ == '__main__':
    sys.exit(main())
