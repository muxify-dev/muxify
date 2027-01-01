"""Tests of scripts/full-run.sh and scripts/full_run_status.py: python3 -m unittest scripts.test_full_run. The
script runs in a temporary state folder, with a bare repository as origin, stubs of gh and make, and no real suite."""

import json
import os
import pathlib
import subprocess
import tempfile
import textwrap
import time
import unittest

from scripts import full_run_status

SCRIPT = pathlib.Path(__file__).resolve().parent/'full-run.sh'
# Without the user's git config, whose commit signing can ask a program that does not answer.
PROCESS = {**os.environ, 'GIT_CONFIG_GLOBAL': os.devnull, 'GIT_AUTHOR_NAME': 't', 'GIT_AUTHOR_EMAIL': 't@t',
           'GIT_COMMITTER_NAME': 't', 'GIT_COMMITTER_EMAIL': 't@t'}
# make verify-all in the stub Makefile writes a run folder, and fails when build/fail exists.
MAKEFILE = '''setup:
\t@true
verify-all:
\t@mkdir -p build/verify/runs/run1
\t@echo '{"run": "run1", "seed": 1, "seconds": 2, "failed": ["suite.check"], "unknown_flaky": [], "slow": [], "gate": {"problems": []}}' > build/verify/runs/run1/run.json
\t@test ! -e fail
'''


def git(cwd, *args):
    return subprocess.run(['git', *args], cwd=cwd, env=PROCESS, capture_output=True, text=True, check=True).stdout


class FullRunTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        tmp = pathlib.Path(self.temp.name).resolve()
        self.tmp, self.state = tmp, tmp/'state'
        self.origin = tmp/'origin.git'
        git(tmp, 'init', '-q', '--bare', '-b', 'master', str(self.origin))
        self.work = tmp/'work'
        git(tmp, 'clone', '-q', str(self.origin), str(self.work))
        git(self.work, 'checkout', '-q', '-b', 'master')
        (self.work/'scripts').mkdir()
        (self.work/'scripts/full-run.sh').write_text(SCRIPT.read_text())
        (self.work/'scripts/flaky_issues.py').write_text((SCRIPT.parent/'flaky_issues.py').read_text())
        (self.work/'Makefile').write_text(MAKEFILE)
        self.push('first')
        # The running copy: the script of this checkout, outside the clone.
        self.copy = tmp/'copy.sh'
        self.copy.write_text(SCRIPT.read_text())
        bin = tmp/'bin'
        bin.mkdir()
        (bin/'gh').write_text('#!/bin/sh\necho "gh $*" >>"$TMP_CALLS"\ncase "$*" in *--label*|*"label list"*) echo "[]";; "-R x/y issue list"*) echo 12;; esac\nexit 0\n')
        (bin/'gh').chmod(0o755)
        # Only the decoy that this test starts can make its full run wait. A real verify in
        # another checkout must not stop the fixture before it writes last-run.json.
        (bin/'pgrep').write_text('#!/bin/sh\nexec /usr/bin/pgrep -P %d "$@"\n' % os.getpid())
        (bin/'pgrep').chmod(0o755)
        self.env = {**PROCESS, 'PATH': '%s:%s' % (bin, os.environ['PATH']), 'MUXIFY_FULL_RUN_DIR': str(self.state),
                    'MUXIFY_FULL_RUN_GH_REPO': 'x/y', 'MUXIFY_FULL_RUN_CLONE_URL': str(self.origin),
                    'MUXIFY_FULL_RUN_DRY_RUN': '1', 'MUXIFY_FULL_RUN_SUITES': '', 'SUITE': '', 'MUXIFY_FULL_RUN_POLL': '1', 'MUXIFY_FULL_RUN_WAIT': '0',
                    'TMP_CALLS': str(tmp/'calls.txt')}

    def push(self, message, files=None):
        for name, text in (files or {}).items():
            (self.work/name).write_text(text)
        git(self.work, 'add', '-A')
        git(self.work, 'commit', '-q', '-m', message)
        git(self.work, 'push', '-q', 'origin', 'master')

    def run_script(self, **env):
        return subprocess.run(['bash', str(self.copy)], capture_output=True, text=True, env={**self.env, **env})

    def test_failed_run_writes_the_record_and_would_open_the_issue(self):
        self.push('fail', {'fail': ''})
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        record = json.loads((self.state/'last-run.json').read_text())
        self.assertEqual((record['passed'], record['run']), (False, 'run1'))
        self.assertEqual(record['commit'], git(self.work, 'rev-parse', 'HEAD').strip())
        self.assertIn('would run: gh -R x/y issue comment 12 --body', result.stdout)
        self.assertIn('FAILED `suite.check`', result.stdout)

    def test_a_flaky_check_alone_does_not_fail_the_run(self):
        # make fails, as it does for an unexcused FLAKY check, but run.json has no failed check.
        makefile = MAKEFILE.replace('"failed": ["suite.check"]', '"failed": []').replace('@test ! -e fail', '@false')
        self.push('flaky only', {'Makefile': makefile})
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(json.loads((self.state/'last-run.json').read_text())['passed'])
        self.assertNotIn('Full verify failed on master', result.stdout)

    def test_master_with_another_script_runs_its_own_copy_once(self):
        self.push('new script', {'scripts/full-run.sh': '#!/bin/bash\necho "master copy, updated=$MUXIFY_FULL_RUN_UPDATED"\n'})
        result = self.run_script()
        self.assertIn('master copy, updated=1', result.stdout, result.stdout + result.stderr)
        self.assertEqual(result.returncode, 0)

    def test_the_guard_stops_a_second_update(self):
        self.push('new script', {'scripts/full-run.sh': '#!/bin/bash\necho "master copy"\n'})
        result = self.run_script(MUXIFY_FULL_RUN_UPDATED='1')
        self.assertNotIn('master copy', result.stdout)
        self.assertIn('full run of master at', result.stdout)

    def test_an_identical_script_does_not_update(self):
        result = self.run_script()
        self.assertNotIn('master\'s copy', result.stdout)
        self.assertIn('full run of master at', result.stdout, result.stdout + result.stderr)

    def test_a_running_make_verify_makes_it_skip_with_75(self):
        decoy = subprocess.Popen(['python3', '-c', 'import time; time.sleep(30)', 'scripts.verify.run'])
        self.addCleanup(lambda: (decoy.kill(), decoy.wait()))
        result = self.run_script()
        self.assertEqual(result.returncode, 75, result.stdout + result.stderr)
        self.assertFalse((self.state/'last-run.json').exists())

    def claimed_run(self, claim_exit=0, makefile=MAKEFILE, **env):
        """A run that is not dry, and the calls of good_to_ship.py that it made."""
        calls = self.tmp/'good_to_ship.txt'
        self.push('claim', {'Makefile': makefile, 'scripts/good_to_ship.py':
                            'import sys\nopen(%r, "a").write(" ".join(sys.argv[1:]) + "\\n")\n'
                            'sys.exit(%d if sys.argv[1] == "claim" else 0)\n' % (str(calls), claim_exit)})
        result = self.run_script(MUXIFY_FULL_RUN_DRY_RUN='', **env)
        return result, calls.read_text().splitlines() if calls.exists() else []

    def head(self):
        return git(self.work, 'rev-parse', 'HEAD').strip()

    def test_a_pass_marks_the_commit_good(self):
        result, calls = self.claimed_run(makefile=MAKEFILE.replace('"failed": ["suite.check"]', '"failed": []'))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(calls, ['claim', 'good ' + self.head()])

    def test_a_failure_marks_the_commit_red_with_the_issue(self):
        result, calls = self.claimed_run()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertEqual(calls, ['claim', 'red %s 12' % self.head()])

    def test_a_claim_of_another_computer_stops_the_run_before_the_suites(self):
        result, calls = self.claimed_run(claim_exit=3)
        self.assertEqual((result.returncode, calls), (75, ['claim']), result.stdout + result.stderr)
        self.assertFalse((self.state/'last-run.json').exists())

    def test_a_run_that_cannot_claim_goes_on_without_a_status(self):
        result, calls = self.claimed_run(claim_exit=2)
        self.assertEqual(calls, ['claim'])
        self.assertTrue((self.state/'last-run.json').exists(), result.stdout + result.stderr)

    def test_a_limited_run_claims_nothing(self):
        self.assertEqual(self.claimed_run(MUXIFY_FULL_RUN_SUITES='browser')[1], [])


class StatusTests(unittest.TestCase):
    def record(self, hours_ago, passed=True):
        stamp = time.strftime(full_run_status.TIME, time.gmtime(time.time() - hours_ago * 3600))
        return dict(time=stamp, commit='a' * 40, passed=passed, run='r1')

    def test_no_run_proposes(self):
        self.assertEqual(full_run_status.lines(None, time.time(), None)[-1], full_run_status.PROPOSE)

    def test_an_old_run_proposes(self):
        out = full_run_status.lines(self.record(30), time.time(), 4)
        self.assertEqual(out[-1], full_run_status.PROPOSE)
        self.assertIn('4', out[2])

    def test_a_young_failed_run_does_not_propose(self):
        out = full_run_status.lines(self.record(2, passed=False), time.time(), 0)
        self.assertNotIn(full_run_status.PROPOSE, out)
        self.assertIn('FAILED', out[0])
        self.assertIn('2.0 h ago', out[0])


if __name__ == '__main__':
    unittest.main()
