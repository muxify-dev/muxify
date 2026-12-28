"""The verify runner's own checks: its progress timeout, its check order, its reruns and its FLAKY and alone verdicts
(run.py, run_suite.py, gate.py).
Each check runs probe suites that never launch the app, so make test runs them, not make verify.

Run from the repo root:
    python3 -m unittest -v scripts.verify.test_run
"""

import os
import pathlib
import tempfile
import textwrap
import time
import unittest
from unittest.mock import patch

from scripts.verify import gate
from scripts.verify import run
from scripts.verify.run import Job, counts_for_gate, guidance, pace, parse, results, run_round, run_suites, unexcused
from scripts.verify.run_suite import shuffled


class VerifyRunner(unittest.TestCase):
    def setUp(self):
        # The order of starts that a test asserts holds on a quiet Mac. A busy CI runner must not make admission hold
        # a suite back, so the load the runner reads is 0 unless a test gives its own.
        self.enterContext(patch('os.getloadavg', return_value=(0.0, 0.0, 0.0)))

    def run_probe(self, source, *, timeout=1.5):
        root = pathlib.Path(self.enterContext(tempfile.TemporaryDirectory(prefix='muxify-runner-')))
        module = root/'scripts/verify/suites/timeout_probe.py'
        module.parent.mkdir(parents=True)
        module.write_text('import os, signal, time, unittest\n' + textwrap.dedent(source))
        out = root/'evidence'
        environment = dict(os.environ, PYTHONPATH=str(root) + os.pathsep + os.environ.get('PYTHONPATH', ''))
        for key in ('TMUX', 'TMUX_PANE'):
            environment.pop(key, None)
        with patch.dict(os.environ, environment, clear=True):
            outcome = run_suites([Job('timeout_probe', out, [], None, 0)], time.monotonic(),
                                 timeout=timeout, stop_grace=.5)[out]
            status = outcome['status'], outcome['seconds'], outcome['timeout']
        return status, results(out), out

    def run_pair(self, load):
        """Two quick suites that may run side by side, started with the load that `load` gives."""
        root = pathlib.Path(self.enterContext(tempfile.TemporaryDirectory(prefix='muxify-runner-')))
        module = root/'scripts/verify/suites/admission_probe.py'
        module.parent.mkdir(parents=True)
        module.write_text('import time, unittest\nclass Checks(unittest.TestCase):\n    def test_a(self): time.sleep(.3)\n')
        environment = dict(os.environ, PYTHONPATH=str(root) + os.pathsep + os.environ.get('PYTHONPATH', ''))
        for key in ('TMUX', 'TMUX_PANE'):
            environment.pop(key, None)
        outs = [root/'first', root/'second']
        with patch.dict(os.environ, environment, clear=True):
            ended = run_suites([Job('admission_probe', out, [], None, 1) for out in outs], time.monotonic(),
                               load=load, admit_wait=.6)
        return [ended[out] for out in outs]

    def test_a_busy_mac_holds_the_next_suite_until_the_wait_ends(self):
        first, second = self.run_pair(lambda: 1000)
        self.assertEqual(first['waited'], 0, 'the first suite has nothing to wait for')
        self.assertGreaterEqual(second['waited'], .6)
        self.assertEqual([first['status'], second['status']], ['ok', 'ok'])

    def test_a_quiet_mac_starts_suites_side_by_side_at_once(self):
        first, second = self.run_pair(lambda: 0)
        self.assertEqual([first['waited'], second['waited']], [0, 0])
        self.assertEqual(second['crowd'], 1)

    def test_runner_allows_a_suite_to_outlive_the_progress_deadline(self):
        status, records, _ = self.run_probe('''
            class Checks(unittest.TestCase):
                def test_a(self): time.sleep(.6)
                def test_b(self): time.sleep(.6)
                def test_c(self): time.sleep(.6)
                def test_d(self): time.sleep(.6)
                def test_e(self): time.sleep(.6)
                def test_f(self): time.sleep(.6)
        ''')
        self.assertEqual(status[0], 'ok')
        self.assertGreater(status[1], status[2])
        self.assertEqual([record['status'] for record in records], ['pass'] * 6)

    def test_runner_keeps_completed_checks_and_times_only_the_stuck_check(self):
        status, records, out = self.run_probe('''
            from pathlib import Path
            class Checks(unittest.TestCase):
                def test_a(self): time.sleep(.6)
                def test_b(self):
                    self.addClassCleanup(lambda: Path(os.environ['MUXIFY_VERIFY_EVIDENCE'], 'cleaned').touch())
                    while True:
                        print('still running', flush=True)
                        time.sleep(.05)
                def test_c(self): pass
        ''')
        self.assertEqual(status[0], 'timeout')
        self.assertEqual([record['status'] for record in records], ['pass', 'timeout', 'not-run'])
        self.assertLess(records[1]['seconds'], status[1] - .4)
        self.assertIn('test_b', records[1]['error'])
        self.assertTrue((out/'cleaned').is_file())

    def test_a_check_with_a_skipped_subtest_passes_only_when_another_subtest_passed_and_none_failed(self):
        status, records, _ = self.run_probe('''
            class Checks(unittest.TestCase):
                def rows(self, *rows):
                    for row in rows:
                        with self.subTest(row):
                            if row == 'skip': self.skipTest('no CLI')
                            self.assertEqual(row, 'pass')
                def test_a(self): self.rows('pass', 'skip')
                def test_b(self): self.rows('skip', 'skip')
                def test_c(self): self.rows('skip', 'fail', 'pass')
                def test_d(self):
                    self.rows('pass', 'skip')
                    self.fail('after the rows')
        ''')
        self.assertEqual(status[0], 'failed')
        self.assertEqual([record['status'] for record in records if '[' not in record['check'] and '(' not in record['check']],
                         ['pass', 'skip', 'fail', 'fail'])

    def test_a_check_that_hangs_after_a_skipped_subtest_is_a_timeout(self):
        status, records, _ = self.run_probe('''
            class Checks(unittest.TestCase):
                def test_a(self):
                    with self.subTest('passes'): pass
                    with self.subTest('skips'): self.skipTest('no CLI')
                    time.sleep(30)
        ''')
        self.assertEqual(status[0], 'timeout')
        self.assertEqual(records[0]['status'], 'timeout')

    def test_a_sigterm_that_run_py_did_not_send_stops_the_check_and_is_no_timeout(self):
        status, records, out = self.run_probe('''
            class Checks(unittest.TestCase):
                def test_a(self): pass
                def test_b(self):
                    os.kill(os.getpid(), signal.SIGTERM)
                    time.sleep(30)
                def test_c(self): pass
        ''', timeout=30)
        self.assertEqual(status[0], 'failed')
        self.assertEqual([record['status'] for record in records], ['pass', 'stopped', 'not-run'])
        self.assertIn('a SIGTERM that run.py did not send', records[1]['error'])
        self.assertIn('STOPPED in', (out/'output.log').read_text())
        self.assertNotIn('TIMEOUT', (out/'output.log').read_text())

    def test_runner_bounds_import_discovery_and_class_fixtures(self):
        cases = {
            'import': 'time.sleep(30)\n',
            'discovery': 'def load_tests(*args): time.sleep(30)\n',
            'setup': '''
                class Checks(unittest.TestCase):
                    @classmethod
                    def setUpClass(cls): time.sleep(30)
                    def test_a(self): pass
            ''',
            'teardown': '''
                class Checks(unittest.TestCase):
                    @classmethod
                    def tearDownClass(cls): time.sleep(30)
                    def test_a(self): pass
            ''',
            'cleanup': '''
                class Checks(unittest.TestCase):
                    @classmethod
                    def setUpClass(cls): cls.addClassCleanup(time.sleep, 30)
                    def test_a(self): pass
            ''',
        }
        for phase, source in cases.items():
            with self.subTest(phase=phase):
                status, records, _ = self.run_probe(source)
                self.assertEqual(status[0], 'timeout')
                timeout = [record for record in records if record['status'] == 'timeout']
                self.assertEqual([record['check'] for record in timeout], ['scripts.verify.suites.timeout_probe'])

    def test_runner_keeps_results_when_a_check_cannot_handle_signals(self):
        status, records, _ = self.run_probe('''
            class Checks(unittest.TestCase):
                def test_a(self): pass
                def test_b(self): os.kill(os.getpid(), signal.SIGSTOP)
                def test_c(self): pass
        ''')
        self.assertEqual(status[0], 'timeout')
        self.assertEqual([record['status'] for record in records], ['pass', 'timeout', 'not-run'])

    def test_runner_keeps_timeout_when_cleanup_blocks_or_the_check_returns_late(self):
        for action in ('self.addClassCleanup(time.sleep, 30); raise', 'return'):
            with self.subTest(action=action):
                status, records, out = self.run_probe('''
                    class Checks(unittest.TestCase):
                        def test_a(self): pass
                        def test_b(self):
                            try:
                                time.sleep(30)
                            except KeyboardInterrupt:
                                %s
                        def test_c(self): pass
                ''' % action)
                self.assertEqual(status[0], 'timeout')
                self.assertEqual([record['status'] for record in records], ['pass', 'timeout', 'not-run'])
                if action == 'return':
                    self.assertIn('OK', (out/'output.log').read_text())
                else:
                    self.assertIn('test_b', records[1]['error'])

    def run_round_of(self, probes, seed=None, limits={}):
        """Runs the probe suites as one round of make verify, with the seed of the round. A probe is the name of a
        suite to the body of its one check, or to a dict of its checks' names to their bodies. A check can call
        log(text), reads `busy`, a file the probe `slow` removes when it ends, and `state`, a list that the checks of
        one suite process share. limits are the suites' time limits, as in timing.json. Returns the verdict of each check and the logged lines."""
        root = pathlib.Path(self.enterContext(tempfile.TemporaryDirectory(prefix='muxify-runner-')))
        suites = root/'scripts/verify/suites'
        suites.mkdir(parents=True)
        events, busy = root/'events', root/'busy'
        busy.touch()
        for name, body in probes.items():
            bodies = body if isinstance(body, dict) else {name: body}
            (suites/(name + '.py')).write_text(
                'import pathlib, time, unittest\nbusy = pathlib.Path(%r)\nstate = []\n'
                'def log(text):\n    with open(%r, "a") as file: file.write(text + "\\n")\n'
                'class Checks(unittest.TestCase):\n' % (str(busy), str(events))
                + ''.join('    def test_%s(self):\n%s' % (check, textwrap.indent(textwrap.dedent(source), ' ' * 8))
                          for check, source in bodies.items()))
        environment = dict(os.environ, PYTHONPATH=str(root) + os.pathsep + os.environ.get('PYTHONPATH', ''))
        for key in ('TMUX', 'TMUX_PANE'):
            environment.pop(key, None)
        with patch.dict(os.environ, environment, clear=True), patch.object(gate, 'EVIDENCE', root):
            summaries = run_round(sorted(probes), root/'evidence', 10, seed, {}, limits)
        self.paces = {suite['suite']: suite['pace'] for suite in summaries}
        self.checks = {check['check'].rsplit('.', 1)[-1]: check for suite in summaries for check in suite['checks']}
        verdicts = {check['check'].rsplit('.', 1)[-1]: check['verdict'] for suite in summaries for check in suite['checks']}
        return verdicts, events.read_text().splitlines() if events.exists() else []

    def test_every_run_takes_a_new_seed_and_a_seed_runs_the_same_check_order_again(self):
        self.assertNotEqual(parse([])[1], parse([])[1], 'two runs took the same seed')
        self.assertEqual(parse(['--seed', '7', '--repeat', '2', 'browser']), (2, 7, ['browser']))
        checks = {'c%d' % n: 'log("c%d")\n' % n for n in range(6)}
        orders = [self.run_round_of({'ordered': checks}, seed)[1] for seed in (1, 1, 2, 3)]
        self.assertEqual(orders[0], orders[1], 'one seed ran two orders')
        self.assertEqual(sorted(orders[0]), sorted(checks), orders[0])
        self.assertGreater(len({tuple(order) for order in orders}), 1, 'three seeds ran one order: %s' % orders)

    def test_a_check_that_fails_only_after_another_check_fails_again_in_its_rerun_and_alone(self):
        names = ['test_leak', 'test_victim']
        after = next(seed for seed in range(100) if shuffled(names, seed) == names)
        before = next(seed for seed in range(100) if shuffled(names, seed) == names[::-1])
        probes = {
            'slow': 'time.sleep(4)\n',
            'order': {
                'leak': 'log("leak runs")\nstate.append("left behind")\n',
                'victim': 'log("victim runs")\nself.assertEqual(state, [], "an earlier check left its state")\n',
            },
        }
        verdicts, events = self.run_round_of(probes, before)
        self.assertEqual(verdicts, dict(test_slow='pass', test_leak='pass', test_victim='pass'))
        verdicts, events = self.run_round_of(probes, after)
        self.assertEqual(verdicts, dict(test_slow='pass', test_leak='pass', test_victim='failed'),
                         'a rerun did not keep the order that failed: %s' % events)
        self.assertEqual(events, ['leak runs', 'victim runs'] * 3, 'the pass, the rerun and the alone run: %s' % events)

    def test_a_rerun_starts_once_two_suites_still_run_and_a_check_that_passes_there_is_flaky(self):
        verdicts, events = self.run_round_of({
            **{'slow_%d' % n: 'time.sleep(%g)\nlog("slow %d ends")\n' % (seconds, n) for n, seconds in [(1, 1.5), (2, 4), (3, 6.5)]},
            'flaky': '''
                ran = busy.with_name('flaky-ran')
                first = not ran.exists()
                ran.touch()
                log('flaky runs')
                self.assertFalse(first, 'the first run fails')
            ''',
        })
        self.assertEqual(verdicts, dict(test_slow_1='pass', test_slow_2='pass', test_slow_3='pass', test_flaky='FLAKY'))
        self.assertEqual(events, ['flaky runs', 'slow 1 ends', 'flaky runs', 'slow 2 ends', 'slow 3 ends'],
                         'the rerun did not start beside the last two suites, or ran more than once')

    def test_a_check_that_fails_beside_another_suite_runs_once_more_alone_and_only_that_run_fails_it(self):
        verdicts, events = self.run_round_of({
            'slow': 'time.sleep(4)\nbusy.unlink()\nlog("slow ends")\n',
            'shy': 'log("shy runs")\nself.assertFalse(busy.exists(), "another suite runs")\n',
            'broken': 'log("broken runs")\nself.fail("always")\n',
        })
        self.assertEqual(verdicts, dict(test_slow='pass', test_shy='FLAKY', test_broken='failed'))
        self.assertEqual(events[events.index('slow ends'):].count('shy runs'), 1, events)
        self.assertEqual(events.count('shy runs'), 3, 'shy did not run in the pass, beside slow, and alone: %s' % events)
        self.assertEqual(events.count('broken runs'), 3, events)

    def test_a_perf_suite_and_its_rerun_never_start_while_another_suite_runs(self):
        verdicts, events = self.run_round_of({
            'slow': 'log("slow starts")\ntime.sleep(2)\nlog("slow ends")\n',
            'broken': 'log("broken starts")\nlog("broken ends")\nself.fail("always")\n',
            'perf_shy': '''
                log("perf_shy starts")
                ran = busy.with_name('perf-shy-ran')
                first = not ran.exists()
                ran.touch()
                log("perf_shy ends")
                self.assertFalse(first, 'the first run fails')
            ''',
            'perf_steady': 'log("perf_steady starts")\nlog("perf_steady ends")\n',
        })
        self.assertEqual(verdicts, dict(test_slow='pass', test_broken='failed', test_perf_shy='FLAKY', test_perf_steady='pass'))
        perf = [index for index, event in enumerate(events) if event.startswith('perf_')]
        others = [index for index, event in enumerate(events) if not event.startswith('perf_')]
        self.assertLess(max(others), min(perf), 'a perf suite ran before every other suite and rerun had ended: %s' % events)
        runs = [events[index] for index in perf]
        self.assertEqual(runs[0::2], [event.replace('ends', 'starts') for event in runs[1::2]],
                         'two perf runs overlapped: %s' % events)
        self.assertEqual(events.count('perf_shy starts'), 2, 'the perf rerun ran beside another suite: %s' % events)
        self.assertEqual(events.count('broken starts'), 3, events)

    def test_a_run_counts_for_the_gate_when_it_holds_every_suite_but_the_perf_suites(self):
        every = ['alpha', 'beta', 'perf_speed']
        self.assertTrue(counts_for_gate(['alpha', 'beta'], every), 'the run before a merge leaves the perf suites out')
        self.assertTrue(counts_for_gate(every, every), 'the full run of master holds them')
        self.assertFalse(counts_for_gate(['alpha', 'perf_speed'], every), 'beta is missing')
        self.assertFalse(counts_for_gate(['alpha'], every))

    def test_a_flaky_check_fails_the_run_unless_its_known_flake_record_names_its_symptom_and_its_reruns(self):
        verdicts, _ = self.run_round_of({
            'slow': 'time.sleep(4)\nbusy.unlink()\n',
            'shy': 'self.assertFalse(busy.exists(), "another suite runs")\n',
            'flaky': """
                ran = busy.with_name('flaky-ran')
                first = not ran.exists()
                ran.touch()
                self.assertFalse(first, 'the first run fails')
            """,
        })
        self.assertEqual(verdicts, dict(test_slow='pass', test_shy='FLAKY', test_flaky='FLAKY'))
        checks = [self.checks['test_shy'], self.checks['test_flaky']]
        self.assertEqual([check['reruns'] for check in checks], [2, 1], 'shy passed alone, flaky in its rerun')

        def record(test, symptom, reruns):
            return dict(test=test, symptom=symptom, cause='a probe', certainty='known', remedy='rerun it',
                        reruns=reruns, seen='2026-12-05 run probe', where='probe.py:1')
        shy, flaky = 'shy.Checks.test_shy', 'flaky.Checks.test_flaky'
        ids = [check['check'] for check in checks]
        cases = [
            ('no record', [], ids),
            ('records that name each symptom and enough reruns', [record(shy, 'another suite', 2),
                                                                   record(flaky, 'first run fails', 1)], []),
            ('a record whose symptom the failure does not show', [record(shy, 'another suite', 2),
                                                                  record(flaky, 'some other text', 1)], ids[1:]),
            ('a record with fewer reruns than the check took', [record(shy, 'another suite', 1),
                                                                record(flaky, 'first run fails', 1)], ids[:1]),
            ('a record of another check', [record(shy + '_other', 'another suite', 2),
                                           record(flaky, 'first run fails', 1)], ids[:1]),
            ('a harness record whose symptom the failure shows', [record(None, 'another suite|first run', 2)], []),
        ]
        for name, records, failing in cases:
            with self.subTest(name):
                self.assertEqual(unexcused(checks, records), sorted(failing))
        lines = guidance(checks[1], [record(flaky, 'first run fails', 1)], 'probe-run')
        self.assertTrue(any('remedy: rerun it' in line for line in lines), lines)
        self.assertTrue(any("set seen=" in line and 'run probe-run' in line for line in lines), lines)

    def test_a_suite_over_its_time_limit_is_slow_only_when_the_load_is_low(self):
        cases = [('within the limit', 10, [2, 3], 'within'), ('over the limit', 40, [2, 3], 'SLOW'),
                 ('over the limit, busy at the start', 40, [13, 3], 'busy'),
                 ('over the limit, busy at the end', 40, [2, 13], 'busy'),
                 ('within the limit, busy', 10, [13, 13], 'busy'), ('no limit', 40, [2, 3], None)]
        for name, seconds, load, verdict in cases:
            with self.subTest(name):
                self.assertEqual(pace(seconds, None if verdict is None else 30, load, 12), verdict)

    def test_a_slow_suite_is_a_warning_in_the_summary_and_its_checks_still_pass(self):
        probes = {'slow': 'time.sleep(1.5)\n', 'quick': 'pass\n', 'broken': 'time.sleep(1.5)\nself.fail("always")\n'}
        limits = dict(slow=1, quick=30, broken=1)
        # The admission bar holds the next suite on a loaded Mac, and it does not decide whether a time is judged.
        with patch.object(run, 'BUSY_LOAD', -1), patch.object(run, 'JUDGE_LOAD', 1000):
            verdicts, _ = self.run_round_of(probes, limits=limits)
        self.assertEqual(verdicts, dict(test_slow='pass', test_quick='pass', test_broken='failed'))
        self.assertEqual({suite: pace and pace['verdict'] for suite, pace in self.paces.items()},
                         dict(slow='SLOW', quick='within', broken=None), 'a failed suite is not judged')
        self.assertEqual(self.paces['slow']['limit'], 1)
        with patch.object(run, 'JUDGE_LOAD', -1):
            self.run_round_of(probes, limits=limits)
        self.assertEqual(self.paces['slow']['verdict'], 'busy')


if __name__ == '__main__':
    unittest.main()
