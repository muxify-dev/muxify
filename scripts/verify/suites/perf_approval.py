"""The speed of a Claude Code Approval in the Chat View (ADR 0110, ADR 0112): how soon the hook gets the answer of a
press on the card, and how much longer a 50 KB plan card takes to draw than a tool card. A perf suite: `make verify` runs
it alone, after every other suite (scripts/verify/README.md).

The fixture is one Agent Pane, `sleep 600`, which carries the options of a Claude Code Agent and a copy of the Claude
Code fixture as its Transcript. No Agent CLI runs: each check runs the checkout's `extensions/claude/muxify-approval.sh`
itself, with a `PermissionRequest` payload of the Pane's conversation on stdin, as Claude Code runs the hook
(`approval_hooks.py`).

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.perf_approval
"""

import os
import statistics
import sys
import threading
import time
import unittest
import uuid

from scripts.verify.approval_hooks import (ALLOW, CLI_FOLDER, CONVERSATION, FIXTURE, finish, payload, plan_payload,
                                           start_hook)
from scripts.verify.sandbox import Sandbox, wait, e2e


class PerfApproval(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = s = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(s.teardown)
        folder = s.root/'transcripts'
        folder.mkdir()
        cls.transcript = folder/(CONVERSATION + '.jsonl')
        cls.transcript.write_bytes(FIXTURE.read_bytes())
        cls.agent = s.tmux('new-session', '-d', '-P', '-F', '#{pane_id}', '-s', 'approvals', '-x', '160', '-y', '40', 'sleep 600')
        cls.window = s.tmux('display-message', '-p', '-t', cls.agent, '#{window_id}')
        for option, value in [('@muxify_agent', 'claude'), ('@muxify_agent_status', 'working'),
                              ('@muxify_agent_conversation', CONVERSATION), ('@muxify_agent_transcript', str(cls.transcript))]:
            s.tmux('set-option', '-p', '-t', cls.agent, option, value)
        # The hook's environment: the app's state folder, and the Debug app's CLI first on the PATH.
        cls.hook_env = dict(s.env, PATH=str(CLI_FOLDER) + os.pathsep + s.env.get('PATH', ''))
        cls.hook_env.pop('TMUX', None)
        cls.hook_env.pop('TMUX_PANE', None)
        (s.root/'config/muxify/config.yaml').write_text('chat_view:\n  open_agents: true\n')
        s.launch(['-sidebarVisible', 'YES', '-sessionsVisible', 'YES'])
        wait(lambda: s.terminal_clients(), 'the app attached no tmux client')

    def setUp(self):
        self.chat_view_with_no_card()

    def chat_view_with_no_card(self):
        self.s.show(self.window)
        self.show_chat_view()
        self.s.wait_rows(lambda rs: not self.s.has('approval-card', rs), 'a card of an earlier check stayed')

    def show_chat_view(self):
        self.s.show_chat_view()
        self.s.wait_rows(lambda rs: self.s.has('chat-view', rs) and self.s.has('chat-status', rs), 'the Chat View did not show')
        # The Chat View holds the hooks once its subscription has a presence file.
        wait(self.watched, 'the Chat View holds no presence file of the conversation')

    def watched(self):
        folder = self.s.root/'run/watching'
        return folder.exists() and any(name.startswith(CONVERSATION + '.') for name in os.listdir(folder))

    def hook(self, command=None, body=None):
        command = command or 'touch %s' % (self.s.root/('x-' + uuid.uuid4().hex[:8]))
        process = start_hook(self.hook_env, body or payload(command, self.transcript, self.s.root))
        # A check that fails while the hook waits must not leave its card to the next check.
        self.addCleanup(lambda: process.poll() is None and (process.kill(), process.wait()))
        return process, command

    def card(self, message='the Approval did not show as a card', key='approval-option-allow'):
        return self.s.wait_rows(lambda rs: self.s.has(key, rs), message, seconds=10)

    @e2e('perf:approval')
    def test_an_approval_answers_within_500_ms_at_p95_and_a_50_kb_plan_card_draws_within_100_ms_of_a_tool_card(self):
        """Each row starts from the Chat View with no card, and its clean-ups run when it ends, so no row depends on
        another row or check."""
        for row in [self.answer_latency_p95_is_under_500_ms,
                    self.a_50_kb_plan_card_costs_less_than_100_ms_more_than_a_tool_card]:
            with self.subTest(row.__name__):
                try:
                    self.chat_view_with_no_card()
                    row()
                finally:
                    self.doCleanups()

    def answer_latency_p95_is_under_500_ms(self):
        # Metric: the time from the press of "Allow once" to the hook's exit. Probe: the driver's press, which answers
        # within about 30 ms, then wait on the hook's process. 20 runs.
        times = []
        for _ in range(20):
            process, _ = self.hook()
            self.card()
            started = time.monotonic()
            self.s.act('press', 'approval-option-allow')
            output, _ = finish(process, 5)
            times.append(time.monotonic() - started)
            self.assertEqual(output, ALLOW)
            self.s.wait_rows(lambda rs: not self.s.has('approval-card', rs), 'the card stayed after its answer', seconds=5)
        p95 = statistics.quantiles(times, n=20, method='inclusive')[18]
        print('perf_approval: answer latency ms: %s; median %.0f, p95 %.0f'
              % (' '.join('%.0f' % (t * 1000) for t in times), statistics.median(times) * 1000, p95 * 1000), file=sys.stderr)
        self.assertLess(p95, .5, 'the p95 answer latency is %.0f ms' % (p95 * 1000))

    # Questions and plans (issue 08).

    def drawn_after_hook_start(self, body, key):
        """Seconds from the hook's start to the first drawn frame of the card, by the driver's `watch`."""
        # The watch must run before the hook starts.
        watch = self.s.send('dump', watch=['approval-card'], watch_seconds=3)
        wait(lambda: self.s.taken(watch), 'the driver did not start the watch')
        started = time.time()
        process, _ = self.hook(body=body)
        ended = []
        threading.Thread(target=lambda: (process.wait(), ended.append(time.time() - started)), daemon=True).start()
        result = self.s.answer(watch, timeout=20)
        appeared = result.get('appeared', {}).get('approval-card')
        self.assertIsNotNone(appeared, 'the card did not draw within the watch: ' + self.why_not_drawn(ended, result['rows']))
        self.assertTrue(self.s.has(key, result['rows']), 'the card that drew is not the one of the check')
        process.kill()
        process.wait()
        self.s.wait_rows(lambda rs: not self.s.has('approval-card', rs), 'the card stayed after its hook ended', seconds=5)
        return appeared - started

    def why_not_drawn(self, ended, rows):
        """Which part failed, for the message: the hook, its watcher in the app, or the drawing of the card."""
        if not ended:
            return 'the hook still waits, so the app has the Approval; the last dump %s the card' % (
                'has' if self.s.has('approval-card', rows) else 'does not have')
        return 'the hook ended after %.2f s (at once: it found no presence file; about 1 s: no watcher joined it); a presence file %s now' % (
            ended[0], 'is there' if self.watched() else 'is not there')

    def a_50_kb_plan_card_costs_less_than_100_ms_more_than_a_tool_card(self):
        # Metric: the time from the hook's start to the first drawn frame of the card. Probe: the driver's `watch` on the
        # card. Baseline: the same probe for a tool card, in the same run. 10 runs each, in turns.
        # The budget is the plan's added time, not a ratio: the tool card's time moves from run to run with the
        # Mac's load, and a ratio to it failed at random on commits that drew the plan no slower.
        line = '- Step %04d: change the parser so that it reads one **more** field, and test it with `make test`.\n'
        plan = '# A long plan\n\n' + ''.join(line % n for n in range(1, 10000))
        plan = plan.encode()[:50 * 1024].decode(errors='ignore')
        # The same plan as one line: a line is laid out whole, so a plan with no line break must not be one long line.
        one_line = plan.replace('\n', ' ')
        tools, plans, one_lines = [], [], []
        for _ in range(10):
            command = 'touch %s' % (self.s.root/('x-' + uuid.uuid4().hex[:8]))
            tools.append(self.drawn_after_hook_start(payload(command, self.transcript, self.s.root), 'approval-option-allow'))
            plans.append(self.drawn_after_hook_start(plan_payload(self.transcript, self.s.root, plan), 'approval-option-change'))
            one_lines.append(self.drawn_after_hook_start(plan_payload(self.transcript, self.s.root, one_line), 'approval-option-change'))
        ms = lambda times: ' '.join('%.0f' % (t * 1000) for t in times)
        tool = statistics.median(tools)
        print('perf_approval: hook start to drawn card, ms; tool: %s, median %.0f; 50 KB plan: %s, median %.0f; '
              '50 KB plan in one line: %s, median %.0f' % (ms(tools), tool * 1000, ms(plans), statistics.median(plans) * 1000,
                                                          ms(one_lines), statistics.median(one_lines) * 1000), file=sys.stderr)
        for name, times in (('plan', plans), ('plan in one line', one_lines)):
            plan_time = statistics.median(times)
            self.assertLess(plan_time, .5, 'the %s card took %.0f ms' % (name, plan_time * 1000))
            self.assertLess(plan_time - tool, .1, 'the %s card took %.0f ms, the tool card %.0f ms' % (name, plan_time * 1000, tool * 1000))


if __name__ == '__main__':
    unittest.main()
