"""Diagnostics: once the Config turns it on, the app logs into the sandbox's logs folder, one Diagnostics log file a day, with a
`minute` record each minute, a `burst` record for each Burst, `digest` records for each sample and `git_view` records for
the Git View (docs/development.md). This suite proves only that the app writes them and that they reach the folder and
`muxify diagnostics summary`. Swift tests prove what each record holds (DiagnosticsRecordTests, BurstTests,
SampleDigestTests, DiagnosticsSummaryTests)."""

import os
import re
import subprocess
import time
import unittest

from scripts.verify.sandbox import DEBUG_APP, Sandbox, wait, e2e, scaled

CONFIG = 'diagnostics:\n  enabled: %s\nsessions:\n  diagnostics_probe: 1\n'
# The app logs it to the system log, which has it for `log show`. The Diagnostics log does not copy it.
SYSTEM_ERROR = 'verify system error'
CLI = DEBUG_APP/'Contents/Resources/bin/muxify'
# The input of a run: the driver acts through the accessibility tree, so it makes no key press and no click. macOS gives a
# scroll to the window under the pointer, also when its app is behind, so the person at the Mac can add scrolls.
DRIVER_INPUT = r'^(idle|keys:0,clicks:0,scrolls:\d+,sidebar_switches:0,palette_opens:0)$'


def records(logs, kind):
    """The fields of every `kind` record in the day files of `logs`, in order."""
    text = ''.join(path.read_text(errors='replace') for path in sorted(logs.glob('muxify-*.log')))
    return [dict(word.split('=', 1) for word in line.split(' ')[3:])
            for line in text.splitlines() if re.match(r'\S+ \S+ %s ' % kind, line)]


def finished_samples(logs, kind):
    """The names of the `kind` samples (burst or freeze) that `sample` has written to their end."""
    return {path.name for path in logs.glob(kind + '-*.txt') if 'Binary Images:' in path.read_text(errors='replace')}


def burst_naming(logs, sample):
    """The `burst` record whose samples name `sample`, or None."""
    return next((fields for fields in records(logs, 'burst') if sample in fields.get('samples', '').split(',')), None)


def samples_digested(logs):
    """True when each sample that the app started has its digest, or a line that says why it has none.

    The app runs one sample at a time, and under load `sample` and its digest take about 20 seconds. While a sample
    runs, the app skips the next one, so a row that ends with a sample still running takes the next row's sample."""
    text = ''.join(path.read_text(errors='replace') for path in sorted(logs.glob('muxify-*.log')))
    for match in re.finditer(r': sampling the process for \d+ s to (\S+)', text):
        after = text[match.end():]
        if match.group(1) not in after and 'cannot run sample' not in after:
            return False
    return True


def summary_burst(test, logs, sample):
    """The lines of the Burst whose digest names `sample` in `muxify diagnostics summary`'s Bursts section."""
    result = subprocess.run([str(CLI), 'diagnostics', 'summary', '--folder', str(logs)], capture_output=True, text=True,
                            timeout=30)
    test.assertEqual(0, result.returncode, result.stdout + result.stderr)
    lines = result.stdout.splitlines()
    test.assertTrue(any(line.startswith('Bursts ') for line in lines), result.stdout)
    section = lines[next(index for index, line in enumerate(lines) if line.startswith('Bursts ')):]
    section = section[:section.index('')] if '' in section else section
    entries, entry = [], None
    for line in section:
        if re.match(r'  \d+\. ', line):
            entry = [line]
            entries.append(entry)
        elif entry is not None:
            entry.append(line)
    found = next((entry for entry in entries if any(line.strip().startswith('digest %s ' % sample) for line in entry)), None)
    test.assertIsNotNone(found, 'the summary lists no Burst with the digest of %s:\n%s' % (sample, '\n'.join(section)))
    return found


class Diagnostics(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = s = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(s.teardown)
        cls.config = s.root/'config/muxify/config.yaml'
        cls.config.write_text(CONFIG % 'true')
        cls.logs = s.root/'logs'
        # A Session keeps the Sandbox's tmux server running, for the minute record's tmux group.
        s.tmux('new-session', '-d', '-s', 'diagnostics', '/bin/sh')
        s.launch()

    def settle_samples(self):
        wait(lambda: samples_digested(self.logs), 'a sample that the app started has no digest in %s' % self.logs, 60)

    @e2e('seam:diagnostics')
    def test_writes_each_kind_of_record_to_the_diagnostics_log(self):
        """Each row makes the event that it needs and waits for its own record, so no row depends on another. The
        freeze row also proves that the display-link probe is off unless the Config turns it on. The minute row is
        last: the first minute record comes a minute after launch, while the rows before it run. The system error is
        logged here, so that it comes before that record."""
        self.s.act('system_error', text=SYSTEM_ERROR)
        for row in [self.launch_is_logged_in_the_sandbox,
                    self.muxify_message_reaches_the_log,
                    self.burst_is_sampled_and_recorded_and_the_summary_lists_it,
                    self.freeze_is_logged_with_a_sample_taken_during_it,
                    self.git_view_open_writes_its_times,
                    self.minute_record_says_what_input_came_what_the_app_showed_and_what_tmux_used]:
            with self.subTest(row.__name__):
                row()

    def launch_is_logged_in_the_sandbox(self):
        today = self.logs/time.strftime('muxify-%Y-%m-%d.log')
        wait(lambda: today.exists() and 'launch: pid %d' % self.s.pid in today.read_text(errors='replace'),
             'no launch line in %s' % today, 10)
        self.assertFalse((self.logs/'muxify.log').exists(), 'the app still writes muxify.log')

    def muxify_message_reaches_the_log(self):
        wait(lambda: 'unknown key "sessions.diagnostics_probe"' in self.s.log_text(), 'no Config problem in the log', 10)

    def burst_is_sampled_and_recorded_and_the_summary_lists_it(self):
        # A busy stall spins a thread off the main thread: a Burst with no freeze. Launch can make a Burst of its own
        # that takes the minute's one Burst sample, so the spin goes on until a Burst's sample is written.
        self.addCleanup(self.settle_samples)
        deadline = time.monotonic() + scaled(70)
        while not finished_samples(self.logs, 'burst') and time.monotonic() < deadline:
            self.s.act('stall', seconds=5, busy=True)
        sample = sorted(wait(lambda: finished_samples(self.logs, 'burst'), 'no finished Burst sample in %s' % self.logs, 10))[0]
        # The Burst ends 3 seconds after the spin.
        fields = wait(lambda: burst_naming(self.logs, sample), 'no burst record names %s' % sample, 20)
        self.assertRegex(fields['input'], DRIVER_INPUT, fields)
        # The App Windows tell Diagnostics what they show.
        self.assertEqual('topics', fields['sidebar'], fields)
        self.assertIn('Thread_', (self.logs/sample).read_text(errors='replace'))
        wait(lambda: any(fields.get('sample') == sample for fields in records(self.logs, 'digest')),
             'no digest record names %s' % sample, 60)
        summary_burst(self, self.logs, sample)

    def freeze_is_logged_with_a_sample_taken_during_it(self):
        self.settle_samples()
        self.addCleanup(self.settle_samples)
        before = finished_samples(self.logs, 'freeze')
        # sample takes about a second to start recording, and the app starts it a second into a freeze.
        self.s.act('stall', seconds=4)
        wait(lambda: 'freeze: main thread busy for 4.' in self.s.log_text(), 'no freeze line in the log', 10)
        # While the display-link probe runs, a freeze line ends with the leaked display links it counted, beside its own
        # `animation #` and `display link` lines (sidebar_pager_scroll). This Config does not turn it on.
        probe = [line for line in self.s.log_text().splitlines() if ' animation #' in line or ' display link' in line]
        self.assertEqual([], probe, 'the display-link probe wrote lines with no diagnostics.display_links')
        # Under load, sample can start recording seconds after the app starts it, when the first stall has ended.
        # Stalling on until the sample is written keeps the main thread in the stall while it records.
        deadline = time.monotonic() + scaled(20)
        while not finished_samples(self.logs, 'freeze') - before and time.monotonic() < deadline:
            self.s.act('stall', seconds=1.5)
        name = sorted(wait(lambda: finished_samples(self.logs, 'freeze') - before,
                           'no finished freeze sample in %s' % self.logs, 5))[0]
        sample = (self.logs/name).read_text(errors='replace')
        # The call graph lists the main thread first.
        main = re.split(r'\n    \d+ Thread_', sample[sample.index('Call graph:'):])[1]
        self.assertIn('sleepForTimeInterval', main, 'the sample does not show the main thread in the stall')
        # The app folds the sample's main thread into three digest records that name the file.
        wait(lambda: len([fields for fields in records(self.logs, 'digest') if fields.get('sample') == name]) == 3,
             'no three digest records name %s in %s' % (name, self.logs), 60)

    def git_view_open_writes_its_times(self):
        repo = self.s.root/'projects/diagnostics-git'
        repo.mkdir(parents=True)
        git = ['/usr/bin/git', '-C', str(repo), '-c', 'user.name=Verifier', '-c', 'user.email=verifier@example.invalid',
               '-c', 'commit.gpgsign=false']
        (repo/'tracked.txt').write_text('one\n')
        for args in [['init', '-q', '-b', 'main'], ['add', '.'], ['commit', '-q', '-m', 'first commit']]:
            subprocess.run(git + args, check=True, capture_output=True)
        (repo/'tracked.txt').write_text('one\ntwo\n')
        # A Window of its own, so its Git View opens for the first time and reads the repository and a diff.
        window = self.s.tmux('new-session', '-d', '-P', '-F', '#{window_id}', '-s', 'diagnostics-git', '-c', str(repo),
                             '/bin/sh')
        self.s.show(window)
        self.addCleanup(lambda: self.s.has('git-view') and self.s.act('action', 'git-view', 'q'))
        self.s.press_menu_item('Show Git View')

        def opened():
            events = {fields['event'] for fields in records(self.logs, 'git_view') if 'open_ms' in fields}
            return {'frame', 'read', 'diff'} <= events
        wait(opened, 'the open wrote no frame, read and diff line with its time from the open', 20)

    def minute_record_says_what_input_came_what_the_app_showed_and_what_tmux_used(self):
        # The first minute ends a minute after Diagnostics starts at launch.
        fields = wait(lambda: records(self.logs, 'minute'), 'no minute record in %s' % self.logs, 90)[0]
        self.assertRegex(fields['input'], DRIVER_INPUT, fields)
        self.assertEqual('topics', fields['sidebar'], fields)
        # Launch draws the Sidebar, so the first minute names the counted views whose bodies ran.
        self.assertNotEqual('none', fields['bodies'], fields)
        # The Sandbox's server is the app's only Local server, so it is the one the tmux group reads.
        self.assertGreater(float(fields['mem.tmux']), 0, fields)
        # Each Pane's numbers follow the minute: the shell's prompt is on its screen since the launch.
        if os.environ.get('MUXIFY_VERIFY_NATIVE_PANES') != '0':
            pane = wait(lambda: records(self.logs, 'pane'), 'no pane record in %s' % self.logs, 10)[0]
            self.assertGreater(int(pane['reads']), 0, pane)
        # absence: an app that copies the system log does so in the seconds after a minute record.
        time.sleep(scaled(10))
        self.assertNotIn(SYSTEM_ERROR, self.s.log_text(), 'the Diagnostics log holds a copy of a system error')

    @e2e('seam:config')
    def test_the_config_turns_it_off_and_on_without_a_restart(self):
        wait(lambda: 'launch: pid %d' % self.s.pid in self.s.log_text(), 'no launch line in the log', 10)
        self.addCleanup(self.config.write_text, CONFIG % 'true')
        self.config.write_text(CONFIG % 'false')
        wait(lambda: self.s.log_text().endswith(' off\n'), 'no off line after the Config turned it off', 10)
        off = len(self.s.log_text())

        self.s.act('stall', seconds=1.5)
        self.config.write_text(CONFIG % 'true')
        wait(lambda: ' on: pid %d' % self.s.pid in self.s.log_text()[off:], 'no on line after the Config turned it on', 10)
        self.assertNotIn('freeze:', self.s.log_text()[off:], 'a freeze was logged while diagnostics was off')


if __name__ == '__main__':
    unittest.main()
