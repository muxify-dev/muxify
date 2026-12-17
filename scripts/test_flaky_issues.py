"""Tests of scripts/flaky_issues.py: python3 -m unittest scripts.test_flaky_issues. gh is a stub on PATH. It answers
`issue list` and `label list` from files, and logs every call."""

import contextlib
import io
import json
import os
import pathlib
import subprocess
import tempfile
import textwrap
import unittest

from scripts import flaky_issues

MODULE = pathlib.Path(flaky_issues.__file__)
GH = '''#!/bin/sh
echo "gh $*" >>"$TMP/calls.txt"
case "$*" in
  *"issue list"*) cat "$TMP/issues.json";;
  *"label list"*) cat "$TMP/labels.json";;
esac
'''
SYMPTOM = 'AssertionError: the tab did not open'


def run_json(flaky=(), failed=(), suites=('browser',)):
    checks = [dict(check='scripts.verify.suites.' + id, verdict='FLAKY', first=dict(error=SYMPTOM)) for id in flaky]
    return dict(run='r1', failed=list(failed), rounds=[dict(suites=[dict(suite=name, checks=checks) for name in suites])])


def marker(check, **state):
    seen = dict(date='2026-12-01', run='r0', commit='a' * 40)
    state = dict(dict(first=seen, last=seen, times=1, symptom='old symptom'), **state)
    return flaky_issues.body_of(check, state)


class FlakyIssueTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.tmp = pathlib.Path(self.temp.name)
        bin = self.tmp/'bin'
        bin.mkdir()
        (bin/'gh').write_text(GH)
        (bin/'gh').chmod(0o755)
        self.suites = self.tmp/'suites'
        self.suites.mkdir()
        (self.suites/'browser.py').write_text(textwrap.dedent('''
            class Browser:
                def test_opens(self): pass
                def test_closes(self): pass
        '''))
        self.names = flaky_issues.existing_checks(self.suites)
        self.env = {**os.environ, 'PATH': '%s:%s' % (bin, os.environ['PATH']), 'TMP': str(self.tmp)}
        self.issues([])
        (self.tmp/'labels.json').write_text('[{"name": "flaky"}]')

    def issues(self, rows):
        (self.tmp/'issues.json').write_text(json.dumps(rows))

    def report(self, flaky, unlimited=False, dry=True):
        env = {**self.env, 'MUXIFY_FULL_RUN_DRY_RUN': '1' if dry else '0'}
        old = os.environ.copy()
        os.environ.update(env)
        self.addCleanup(lambda: (os.environ.clear(), os.environ.update(old)))
        buffer = io.StringIO()
        with contextlib.redirect_stdout(buffer):
            flaky_issues.report(flaky_issues.Gh('x/y', dry), flaky, self.names,
                                dict(run='r1', commit='b' * 40, date='2026-12-08'), unlimited)
        return buffer.getvalue()

    def calls(self):
        path = self.tmp/'calls.txt'
        return path.read_text() if path.exists() else ''

    def test_the_check_id_has_no_package_and_the_symptom_is_the_first(self):
        self.assertEqual(flaky_issues.flaky_checks(run_json(['browser.Browser.test_opens'])),
                         {'browser.Browser.test_opens': SYMPTOM})

    def test_a_flaky_check_without_an_issue_opens_one(self):
        out = self.report({'browser.Browser.test_opens': SYMPTOM})
        self.assertIn('would run: gh -R x/y issue create --title \'Flaky: browser.Browser.test_opens\' --label flaky', out)
        self.assertIn('<!-- muxify-flaky: browser.Browser.test_opens -->', out)
        self.assertIn('Times seen: 1', out)
        self.assertNotIn('label create', out)
        self.assertNotIn('issue create', self.calls())

    def test_the_label_is_created_when_missing(self):
        (self.tmp/'labels.json').write_text('[]')
        out = self.report({'browser.Browser.test_opens': SYMPTOM})
        self.assertLess(out.index('label create flaky'), out.index('issue create'))

    def test_an_open_issue_gets_a_new_body_and_no_comment(self):
        check = 'browser.Browser.test_opens'
        self.issues([dict(number=7, state='OPEN', body=marker(check))])
        out = self.report({check: 'a new symptom'})
        self.assertIn('issue edit 7 --body', out)
        self.assertIn('Times seen: 2', out)
        self.assertIn('First seen: 2026-12-01, run `r0`', out)
        self.assertIn('Last seen: 2026-12-08, run `r1`', out)
        self.assertIn('old symptom', out)
        self.assertNotIn('a new symptom', out)
        for word in ('--comment', 'reopen', 'issue create', 'issue close'):
            self.assertNotIn(word, out)

    def test_the_same_run_counts_once(self):
        check = 'browser.Browser.test_opens'
        seen = dict(date='2026-12-08', run='r1', commit='b' * 40)
        self.issues([dict(number=7, state='OPEN', body=marker(check, last=seen, times=3))])
        self.assertEqual(self.report({check: SYMPTOM}), '')

    def test_a_closed_issue_is_reopened_with_one_comment(self):
        check = 'browser.Browser.test_opens'
        self.issues([dict(number=7, state='CLOSED', body=marker(check))])
        out = self.report({check: SYMPTOM})
        self.assertIn('issue edit 7', out)
        self.assertIn('issue reopen 7 --comment', out)
        self.assertIn('came back', out)
        self.assertEqual(out.count('--comment'), 1)

    def test_a_passed_check_closes_nothing(self):
        check = 'browser.Browser.test_opens'
        self.issues([dict(number=7, state='OPEN', body=marker(check))])
        self.assertEqual(self.report({}, unlimited=True), '')

    def test_a_gone_check_closes_its_issue_only_in_an_unlimited_run(self):
        gone = 'browser.Browser.test_removed'
        self.issues([dict(number=8, state='OPEN', body=marker(gone)), dict(number=9, state='CLOSED', body=marker(gone + '2'))])
        self.assertEqual(self.report({}), '')
        out = self.report({}, unlimited=True)
        self.assertIn('issue close 8 --comment', out)
        self.assertNotIn('close 9', out)

    def test_an_issue_of_a_name_that_no_run_reports_stays_open(self):
        # A Swift test, and a row of a check, have issues that a person wrote with the marker. No run reports them, so
        # no run can tell that they are gone.
        self.issues([dict(number=4, state='OPEN', body=marker('EnvironmentPublisherTests.testTheFirstItem')),
                     dict(number=5, state='OPEN', body=marker('browser.Browser.a_row_of_a_check'))])
        self.assertEqual(self.report({}, unlimited=True), '')

    def test_a_fixture_error_stands_for_its_class(self):
        self.assertTrue(flaky_issues.exists('setUpClass (browser.Browser)', self.names))
        self.assertFalse(flaky_issues.exists('setUpClass (browser.Gone)', self.names))

    def test_an_issue_without_a_marker_is_not_ours(self):
        self.issues([dict(number=3, state='OPEN', body='no marker')])
        self.assertEqual(self.report({}, unlimited=True), '')

    def test_only_a_failed_check_fails_the_run(self):
        self.assertFalse(flaky_issues.run_failed(run_json(['browser.Browser.test_opens'])))
        self.assertTrue(flaky_issues.run_failed(run_json(failed=['browser.Browser.test_closes'])))

    def test_a_real_run_calls_gh_for_writes(self):
        self.report({'browser.Browser.test_opens': SYMPTOM}, dry=False)
        self.assertIn('issue create --title Flaky: browser.Browser.test_opens --label flaky --body', self.calls())


if __name__ == '__main__':
    unittest.main()
