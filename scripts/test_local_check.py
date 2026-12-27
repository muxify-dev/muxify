"""Tests of local_check.py against real git repositories, with a gh that writes down what it is asked."""

import os
import pathlib
import signal
import subprocess
import sys
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).resolve().with_name('local_check.py')
GH = '''#!/bin/sh
[ -z "$GH_FAILS" ] || { echo "No commit found for SHA" >&2; exit 1; }
echo "$@" >> "$GH_LOG"
'''


class LocalCheckTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        root = pathlib.Path(scratch.name)
        (root/'bin').mkdir()
        (root/'bin/gh').write_text(GH)
        (root/'bin/gh').chmod(0o755)
        self.log = root/'gh.log'
        self.env = {key: value for key, value in os.environ.items() if not key.startswith('GIT_')}
        self.env.update(PATH='%s:%s' % (root/'bin', os.environ['PATH']), GH_LOG=str(self.log),
                        MUXIFY_LOCAL_CHECK_LOCK=str(root/'lock'), GIT_CONFIG_GLOBAL='/dev/null',
                        GIT_AUTHOR_NAME='t', GIT_AUTHOR_EMAIL='t@t', GIT_COMMITTER_NAME='t', GIT_COMMITTER_EMAIL='t@t')
        self.origin, self.work = root/'origin', root/'work'
        self.git(root, 'init', '-q', '-b', 'master', str(self.origin))
        self.commit(self.origin, 'first')
        self.git(root, 'clone', '-q', str(self.origin), str(self.work))
        self.commit(self.work, 'feature')
        self.sha = self.git(self.work, 'rev-parse', 'HEAD')

    def git(self, folder, *args):
        return subprocess.run(['git', *args], cwd=folder, env=self.env, check=True, capture_output=True,
                              text=True).stdout.strip()

    def commit(self, folder, name):
        (folder/name).write_text(name)
        self.git(folder, 'add', name)
        self.git(folder, 'commit', '-qm', name)

    def start(self, command, **env):
        return subprocess.Popen([sys.executable, '-I', str(SCRIPT), 'local/test', '--', 'sh', '-c', command],
                                cwd=self.work, env={**self.env, **env}, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True)

    def run_check(self, command, **env):
        process = self.start(command, **env)
        output = process.communicate(timeout=60)[0]
        return process.returncode, output

    def posted(self):
        """The states that gh was asked to post, each for the commit under test."""
        lines = self.log.read_text().splitlines() if self.log.exists() else []
        for line in lines:
            self.assertIn('statuses/%s -f context=local/test' % self.sha, line)
        return [line.split('state=')[1].split()[0] for line in lines]

    def test_a_pass_is_posted_for_head(self):
        self.assertEqual(self.run_check('true')[0], 0)
        self.assertEqual(self.posted(), ['pending', 'success'])

    def test_a_failure_is_posted_and_fails_the_script(self):
        self.assertEqual(self.run_check('exit 3')[0], 1)
        self.assertEqual(self.posted(), ['pending', 'failure'])

    def test_changes_that_are_not_committed_are_refused(self):
        (self.work/'new').write_text('')
        code, output = self.run_check('true')
        self.assertEqual((code, self.posted()), (2, []))
        self.assertIn('not committed', output)

    def test_a_branch_behind_master_is_refused(self):
        self.commit(self.origin, 'second')
        code, output = self.run_check('true')
        self.assertEqual((code, self.posted()), (2, []))
        self.assertIn('rebase', output)

    def test_a_commit_that_github_does_not_have_is_refused_before_the_run(self):
        code, output = self.run_check('echo ran', GH_FAILS='1')
        self.assertEqual(code, 2)
        self.assertIn('push the commit first', output)
        self.assertNotIn('ran\n', output)

    def test_a_pass_of_files_that_changed_during_the_run_does_not_count(self):
        self.assertEqual(self.run_check('echo more >> feature')[0], 1)
        self.assertEqual(self.posted(), ['pending', 'error'])

    def test_a_stopped_run_does_not_stay_pending(self):
        process = self.start('echo started; exec sleep 30')
        self.assertEqual(process.stdout.readline(), 'started\n')
        process.send_signal(signal.SIGTERM)
        process.communicate(timeout=20)
        self.assertEqual(self.posted(), ['pending', 'error'])

    def test_a_second_check_waits_for_the_first(self):
        first = self.start('echo started; read line < "$FIFO"', FIFO=self.fifo())
        self.assertEqual(first.stdout.readline(), 'started\n')
        second = self.start('true')
        self.assertIn('waiting', second.stdout.readline())
        self.assertEqual(self.posted(), ['pending'])
        pathlib.Path(self.fifo()).write_text('go\n')
        first.communicate(timeout=20)
        second.communicate(timeout=20)
        self.assertEqual(self.posted(), ['pending', 'success', 'pending', 'success'])

    def fifo(self):
        path = self.log.with_name('fifo')
        if not path.exists():
            os.mkfifo(path)
        return str(path)


if __name__ == '__main__':
    unittest.main()
