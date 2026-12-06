"""Known-flake records: a flake that no fix has ended yet, written at the test that it belongs to.

    python3 -m scripts.known_flakes        the lint of every record, which `make test` runs

A record is a debt, not a permission. It tells an agent who reads a failure that this failure is known, what causes
it, and how to make the test pass. A FLAKY verdict fails `make verify`, `make test` and `make test-linux`,
unless the test has a record whose symptom the failure matches and the test passed within the record's reruns.

Every record has these fields, and each is required:

    symptom    a regular expression that the failure's message matches (re.search): the assertion text it fails with
    cause      the known or suspected cause of the failure
    certainty  how sure the cause is: known (reproduced and explained), likely (the evidence points at it) or guess
    remedy     how to make it pass: what to check before a rerun, what to do, and when it is a regression, not the flake
    reruns     how many reruns it may need: 1 or 2. An e2e check gets a rerun and an alone run (run.py); a Swift test
               gets MUXIFY_TEST_RETRIES retries, 2 when it is unset
    seen       the date of the last failure and its evidence: '2026-12-05 run 20261205-121741-ff9e23' or
               '2026-12-05 CI 47514994524'

Where a record is:

- An e2e check: `@known_flake(...)` from scripts/verify/sandbox.py, beside its `@e2e(...)`.
- A failure of the harness that any check can show, such as an app launch: `@known_flake(...)` on the harness function
  that raises it, in a module of scripts/verify/ outside suites/. It applies to every check whose failure matches it.
- A Swift test: a block of `// known-flake <field>: <value>` comment lines just above its `func test...`, after its
  doc comment. A field's value can go on in the next comment lines that start with `//   `. XCTest has no place for
  data that a script can read without a build, and a registry beside the tests would put the record where the agent
  who opens the test does not look.

The lint fails a record that misses a field, has a field that is not valid, is not at a test (or, for the harness, at a
function outside suites/), or was last seen more than STALE_DAYS days ago. A flake that has not failed for that long is
gone or too rare to excuse: delete the record. When it fails again, run.py and scripts/report-flaky-tests.py print the
`seen` value to write.
"""

import ast
import datetime
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
FIELDS = ('symptom', 'cause', 'certainty', 'remedy', 'reruns', 'seen')
CERTAINTY = ('known', 'likely', 'guess')
# run.py runs a failed check again beside at most two suites, then alone; make test retries a failed Swift test twice.
RERUNS = (1, 2)
# A full verify run happens about 7 times a day here (33 runs from Dec 1 to Dec 5, 2026), and CI tests each push.
# The rarest flake in that history failed once in 33 runs. Over 30 days of such runs it would show with a probability
# of 1 - (32/33)**200, over 99.8%: a record not seen for 30 days names a flake that is gone, or one too rare to excuse.
STALE_DAYS = 30
SEEN = re.compile(r'^(\d{4}-\d{2}-\d{2}) \S.*$')
SUITES = 'scripts/verify/suites'
HARNESS = 'scripts/verify'
SWIFT_TESTS = ('Tests', 'Packages/*/Tests')
SWIFT_FIELD = re.compile(r'^\s*// known-flake (\w+)(?: \((\w+)\))?: (.*)$')
SWIFT_MORE = re.compile(r'^\s*//   \s*(\S.*)$')
SWIFT_CASE = re.compile(r'^(?:@\w+\s+)*(?:final\s+)?class\s+(\w+)\s*:|^extension\s+(\w+)')
SWIFT_TEST = re.compile(r'^\s+(?:@\w+\s+)*func\s+(test\w+)\s*\(')


def problems_of(fields, today=None):
    """What is wrong with one record's fields; empty when it is valid."""
    today = today or datetime.date.today()
    out = ['it has no %s' % name for name in FIELDS if fields.get(name) in (None, '')]
    out += ['%s is not a field' % name for name in fields if name not in FIELDS]
    if fields.get('symptom'):
        try:
            re.compile(fields['symptom'])
        except re.error as error:
            out.append('its symptom is not a regular expression: %s' % error)
    if fields.get('certainty') and fields['certainty'] not in CERTAINTY:
        out.append('its certainty is %r, not one of %s' % (fields['certainty'], ', '.join(CERTAINTY)))
    if fields.get('reruns') is not None and fields['reruns'] not in RERUNS:
        out.append('its reruns is %r, not one of %s' % (fields['reruns'], ', '.join(map(str, RERUNS))))
    if fields.get('seen'):
        match = SEEN.match(str(fields['seen']))
        date = None
        if match:
            try:
                date = datetime.date.fromisoformat(match.group(1))
            except ValueError:
                pass
        if date is None:
            out.append('its seen %r is not "<YYYY-MM-DD> <evidence>"' % fields['seen'])
        elif date > today:
            out.append('it was seen on %s, after today' % date)
        elif (today - date).days > STALE_DAYS:
            out.append('it was last seen on %s, more than %d days ago. The flake is gone or too rare to excuse: delete '
                       'the record. If it failed since, set seen to the date and the evidence of that failure'
                       % (date, STALE_DAYS))
    return out


def matches(record, message):
    """Whether a failure's message shows the record's symptom."""
    return bool(message) and re.search(record['symptom'], message) is not None


def seen_now(evidence):
    """The seen value that a record gets when its flake fails today."""
    return '%s %s' % (datetime.date.today().isoformat(), evidence)


# The e2e checks and the harness: @known_flake(...) calls, read from the source.

def _decorator_fields(node):
    if not (isinstance(node, ast.Call) and getattr(node.func, 'id', None) == 'known_flake'):
        return None
    fields = {}
    for keyword in node.keywords:
        try:
            fields[keyword.arg] = ast.literal_eval(keyword.value)
        except ValueError:
            fields[keyword.arg] = None
    return fields


def e2e_records(root=ROOT):
    """Every @known_flake record of the verify harness, as (record, problems). A record has `test`, the check's id
    without its package ('suite.Class.test_name'), or None for a record of the harness, and `where`, file:line."""
    found = []
    for path in sorted((root/HARNESS).rglob('*.py')):
        relative = path.relative_to(root).as_posix()
        in_suites = relative.startswith(SUITES + '/')
        tree = ast.parse(path.read_text(), str(path))
        classes = {id(method): cls.name for cls in ast.walk(tree) if isinstance(cls, ast.ClassDef)
                   for method in cls.body}
        for node in ast.walk(tree):
            if not isinstance(node, ast.FunctionDef):
                continue
            for decorator in node.decorator_list:
                fields = _decorator_fields(decorator)
                if fields is None:
                    continue
                where = '%s:%d' % (relative, decorator.lineno)
                problems = problems_of(fields)
                test = None
                if in_suites:
                    if not node.name.startswith('test_') or id(node) not in classes:
                        problems.append('it is on %s, which is not a check' % node.name)
                    else:
                        test = '%s.%s.%s' % (path.stem, classes[id(node)], node.name)
                elif node.name.startswith('test_'):
                    problems.append('it is on %s, a test of the harness, not on a check or a harness function'
                                    % node.name)
                found.append((dict(fields, test=test, where=where), problems))
    return found


# The Swift tests: `// known-flake <field>: <value>` blocks just above a test function.

def swift_records(root=ROOT):
    """Every record of a Swift test, as (record, problems). `test` is 'TestClass.testMethod', as the CI reports name
    it without the bundle."""
    found = []
    for path in sorted(path for folder in SWIFT_TESTS for path in root.glob(folder + '/**/*.swift')):
        relative = path.relative_to(root).as_posix()
        case = None
        fields, start, last = None, None, None
        for number, line in enumerate(path.read_text().splitlines(), 1):
            head = SWIFT_CASE.match(line)
            if head:
                case = head.group(1) or head.group(2)
            field = SWIFT_FIELD.match(line)
            if field:
                if fields is None:
                    fields, start = {}, number
                name, certainty, value = field.groups()
                last = name
                fields[name] = value.strip()
                if certainty:
                    fields['certainty'] = certainty
                continue
            if fields is None:
                continue
            more = SWIFT_MORE.match(line)
            if more and last:
                fields[last] += ' ' + more.group(1)
                continue
            if line.strip().startswith('@'):
                continue
            test = SWIFT_TEST.match(line)
            where = '%s:%d' % (relative, start)
            if 'reruns' in fields:
                fields['reruns'] = int(fields['reruns']) if fields['reruns'].isdigit() else fields['reruns']
            problems = problems_of(fields)
            if not (test and case):
                problems.append('it is not just above a func test...() of a test class')
            found.append((dict(fields, test='%s.%s' % (case, test.group(1)) if test and case else None, where=where),
                          problems))
            fields, start, last = None, None, None
    return found


def by_test(records):
    return {record['test']: record for record, _ in records if record['test']}


def problems(root=ROOT):
    out = []
    for kind, records in (('e2e', e2e_records(root)), ('Swift', swift_records(root))):
        seen = {}
        for record, found in records:
            for problem in found:
                out.append('The known-flake record at %s: %s.' % (record['where'], problem))
            if record['test'] in seen:
                out.append('%s has two known-flake records, at %s and %s. Keep one.'
                           % (record['test'], seen[record['test']], record['where']))
            elif record['test']:
                seen[record['test']] = record['where']
    return out


def describe(record, message=None, evidence=None):
    """The guidance lines of a record, for a failure with `message`."""
    lines = ['  known flake (%s): %s' % (record['where'], record['symptom'])]
    if message is not None and not matches(record, message):
        lines.append('  this failure does not show the symptom of the record: treat it as a new failure')
    lines += ['  cause (%s): %s' % (record['certainty'], record['cause']),
              '  remedy: %s' % record['remedy'],
              '  reruns: it may need %d; last seen %s' % (record['reruns'], record['seen'])]
    if evidence and message is not None and matches(record, message):
        lines.append('  it failed again: set seen=%r in the record' % seen_now(evidence))
    return lines


def main():
    found = problems()
    for problem in found:
        print(problem, file=sys.stderr)
    return 1 if found else 0


if __name__ == '__main__':
    sys.exit(main())
