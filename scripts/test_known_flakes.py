"""The known-flake records' own tests: the lint of scripts/known_flakes.py, and how scripts/report-flaky-tests.py
judges a FLAKY Swift test by its record. make test runs them.

    python3 -m unittest -v scripts.test_known_flakes
"""

import datetime
import importlib.util
import io
import json
import pathlib
import subprocess
import sys
import tempfile
import textwrap
import unittest
from contextlib import redirect_stdout

from scripts import known_flakes

ROOT = pathlib.Path(__file__).resolve().parents[1]
SCRIPT = ROOT/'scripts/report-flaky-tests.py'
_SPEC = importlib.util.spec_from_file_location('report_flaky_tests', SCRIPT)
REPORT = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(REPORT)

TODAY = datetime.date.today().isoformat()
FIELDS = dict(symptom='no hover label', cause='a probe', certainty='likely', remedy='rerun it', reruns=1,
              seen=TODAY + ' run probe')


class KnownFlakeLint(unittest.TestCase):
    def tree(self, files):
        root = pathlib.Path(self.enterContext(tempfile.TemporaryDirectory(prefix='muxify-flakes-')))
        for name, text in files.items():
            (root/name).parent.mkdir(parents=True, exist_ok=True)
            (root/name).write_text(textwrap.dedent(text))
        return root

    def test_a_record_needs_every_field_valid_and_seen_within_the_window(self):
        old = (datetime.date.today() - datetime.timedelta(days=known_flakes.STALE_DAYS + 1)).isoformat()
        cases = {
            'whole': ({}, []),
            'no remedy': (dict(remedy=''), ['it has no remedy']),
            'a certainty that is not one': (dict(certainty='sure'), ["its certainty is 'sure'"]),
            'too many reruns': (dict(reruns=5), ['its reruns is 5']),
            'a symptom that is no regex': (dict(symptom='(unclosed'), ['its symptom is not a regular expression']),
            'seen with no evidence': (dict(seen=TODAY), ['is not "<YYYY-MM-DD> <evidence>"']),
            'seen too long ago': (dict(seen=old + ' run x'), ['more than %d days ago' % known_flakes.STALE_DAYS]),
            'a field that is not one': (dict(owner='me'), ['owner is not a field']),
        }
        for name, (change, expected) in cases.items():
            with self.subTest(name):
                found = known_flakes.problems_of(dict(FIELDS, **change))
                self.assertEqual(len(found), len(expected), found)
                for text, problem in zip(expected, found):
                    self.assertIn(text, problem)

    def test_an_e2e_record_is_at_a_check_or_at_a_harness_function(self):
        record = 'known_flake(%s)' % ', '.join('%s=%r' % item for item in FIELDS.items())
        root = self.tree({
            'scripts/verify/suites/probe.py': '''
                class Probe:
                    @%s
                    def test_shows_a_label(self): pass

                    @%s
                    def helper(self): pass
            ''' % (record, record),
            'scripts/verify/sandbox.py': '''
                @%s
                def launch(): pass
            ''' % record,
        })
        found = {record['where']: (record['test'], problems) for record, problems in known_flakes.e2e_records(root)}
        self.assertEqual(found['scripts/verify/suites/probe.py:3'], ('probe.Probe.test_shows_a_label', []))
        self.assertEqual(found['scripts/verify/suites/probe.py:6'][1], ['it is on helper, which is not a check'])
        self.assertEqual(found['scripts/verify/sandbox.py:2'], (None, []))

    def test_a_swift_record_is_the_comment_block_just_above_its_test(self):
        root = self.tree({'Tests/AppTests/ProbeTests.swift': '''
            final class ProbeTests: XCTestCase {
                /// Shows a label.
                // known-flake symptom: no hover label
                // known-flake cause (likely): a probe that
                //   goes on in the next line
                // known-flake remedy: rerun it
                // known-flake reruns: 1
                // known-flake seen: %s CI 1
                @MainActor
                func testShowsALabel() async {}

                // known-flake symptom: lost
                func helper() {}
            }
        ''' % TODAY})
        found = known_flakes.swift_records(root)
        self.assertEqual(len(found), 2)
        record, problems = found[0]
        self.assertEqual((record['test'], problems), ('ProbeTests.testShowsALabel', []))
        self.assertEqual(record['cause'], 'a probe that goes on in the next line')
        self.assertEqual((record['certainty'], record['reruns']), ('likely', 1))
        self.assertIn('it is not just above a func test...() of a test class', found[1][1])

    def test_the_records_of_this_checkout_pass_the_lint(self):
        self.assertEqual(known_flakes.problems(), [])


class ReportFlakyTests(unittest.TestCase):
    RECORD = dict(FIELDS, test='ProbeTests.testShowsALabel', where='Tests/ProbeTests.swift:3')

    def judge(self, message, failures, records):
        with redirect_stdout(io.StringIO()) as out:
            unexcused = REPORT.report([('MuxifyTests / ProbeTests / testShowsALabel()', message, failures)], None,
                                      records)
        return unexcused, out.getvalue()

    def test_a_flaky_test_fails_unless_its_record_names_its_symptom_and_enough_reruns(self):
        records = {self.RECORD['test']: self.RECORD}
        cases = [
            ('no record', 'no hover label', 1, {}, True),
            ('a record that excuses it', 'X.swift:9: no hover label', 1, records, False),
            ('a failure without the symptom', 'X.swift:9: a crash', 1, records, True),
            ('more failures than the reruns', 'no hover label', 2, records, True),
        ]
        for name, message, failures, known, fails in cases:
            with self.subTest(name):
                unexcused, out = self.judge(message, failures, known)
                self.assertEqual(bool(unexcused), fails, out)
                self.assertIn('::error' if fails else '::warning', out)
        _, out = self.judge('no hover label', 1, records)
        self.assertIn('remedy: rerun it', out)

    def test_names_of_both_platforms_reach_the_record(self):
        self.assertEqual(REPORT.test_key('MuxifyTests / ProbeTests / testShowsALabel()'), 'ProbeTests.testShowsALabel')
        self.assertEqual(REPORT.test_key('core / ProbeTests.testShowsALabel'), 'ProbeTests.testShowsALabel')

    def test_the_linux_record_counts_each_failed_attempt_and_the_script_exits_1_for_a_flaky_test_with_no_record(self):
        record = dict(name='core', attempts=[
            dict(status=1, log='a.log', tests={'NoRecordTests.testA': dict(result='failed', messages=['boom'])}),
            dict(status=1, log='b.log', tests={'NoRecordTests.testA': dict(result='failed', messages=['boom'])}),
            dict(status=0, log='c.log', tests={'NoRecordTests.testA': dict(result='passed', messages=[])}),
        ])
        self.assertEqual(REPORT.flaky_in_linux_record(record), [('core / NoRecordTests.testA', 'boom', 2)])
        folder = pathlib.Path(self.enterContext(tempfile.TemporaryDirectory(prefix='muxify-flakes-')))
        (folder/'core.json').write_text(json.dumps(record))
        ran = subprocess.run([sys.executable, str(SCRIPT), '--linux', str(folder)], capture_output=True, text=True)
        self.assertEqual(ran.returncode, 1, ran.stdout + ran.stderr)
        self.assertIn('no known-flake record excuses it', ran.stdout)
        record['attempts'] = record['attempts'][2:]
        (folder/'core.json').write_text(json.dumps(record))
        ran = subprocess.run([sys.executable, str(SCRIPT), '--linux', str(folder)], capture_output=True, text=True)
        self.assertEqual((ran.returncode, ran.stdout), (0, ''))


if __name__ == '__main__':
    unittest.main()
