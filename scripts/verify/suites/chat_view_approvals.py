"""Claude Code tool Approvals in the Chat View (ADR 0107, ADR 0109): while a Chat View shows a Claude Code Pane, the
Extension's `PermissionRequest` hook holds the Approval, the Chat View shows it as a card, and the card's answer is the
hook's decision. The terminal keeps the Approval when no Chat View shows the Pane, when the Chat View goes, and when
the terminal answers first.

The fixture is one Agent Pane, `sleep 600`, which carries the options of a Claude Code Agent and a copy of the Claude
Code fixture as its Transcript. No Agent CLI runs: each check runs the checkout's `extensions/claude/muxify-approval.sh`
itself, with a `PermissionRequest` payload of the Pane's conversation on stdin, as Claude Code runs the hook. The hook
finds the Debug app's own `muxify` on its PATH, with the app's state folder, so it never reaches the user's.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.chat_view_approvals
"""

import json
import os
import pathlib
import statistics
import subprocess
import sys
import time
import unittest
import uuid

from scripts.verify.sandbox import DEBUG_APP, Sandbox, wait

REPO = pathlib.Path(__file__).resolve().parents[3]
FIXTURE = REPO/'Packages/MuxifyCore/Tests/MuxifyCoreTests/Fixtures/claude-2.1.332.jsonl'
CONVERSATION = '6556aa6c-7edd-4a18-9ec2-72926dd97a52'
HOOK = REPO/'extensions/claude/muxify-approval.sh'
CLI_FOLDER = DEBUG_APP/'Contents/Resources/bin'
ICON = 'toggle-chat-view'
ALLOW = '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}'
# Where the check keeps its picture of the card, in the checkout's build folder.
SHOTS = REPO/'build/verify/chat_view_approvals'


def payload(command, transcript, cwd):
    """A `PermissionRequest` payload in the shape that Claude Code 2.1 sends, for a Bash command."""
    return dict(session_id=CONVERSATION, transcript_path=str(transcript), cwd=str(cwd), permission_mode='default',
                hook_event_name='PermissionRequest', tool_name='Bash',
                tool_input=dict(command=command, description='Make a file for the check'),
                permission_suggestions=[dict(type='addRules', rules=[dict(toolName='Bash', ruleContent=command)],
                                             behavior='allow', destination='localSettings')])


def start_hook(env, body):
    """Runs the Extension's hook as Claude Code does: the payload on stdin, then stdin closes."""
    process = subprocess.Popen(['/bin/sh', str(HOOK)], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                               stderr=subprocess.PIPE, env=env)
    process.stdin.write(json.dumps(body).encode())
    process.stdin.close()
    return process


def finish(process, seconds):
    """The hook's output and how long it took to exit from now. Fails when it runs past `seconds`."""
    started = time.monotonic()
    try:
        process.wait(timeout=seconds)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait()
        raise AssertionError('the hook did not exit within %.1f s' % seconds)
    return process.stdout.read().decode(), time.monotonic() - started


class ChatViewApprovals(unittest.TestCase):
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
        s.launch(['-sidebarVisible', 'YES', '-sessionsVisible', 'YES'])
        wait(lambda: '0' in s.tmux('list-clients', '-F', '#{client_control_mode}').split(), 'the app attached no tmux client')

    def setUp(self):
        self.s.show(self.window)
        self.show_chat_view()
        self.s.wait_rows(lambda rs: not self.s.has('approval-card', rs), 'a card of an earlier check stayed')

    def show_chat_view(self):
        rs = self.s.wait_rows(lambda rs: self.s.has(ICON, rs), 'the Header has no Chat View icon')
        if self.s.row(ICON, rs).get('accessibilityValue') != 'on':
            self.s.act('press', ICON)
        self.s.wait_rows(lambda rs: self.s.has('chat-view', rs) and self.s.has('chat-status', rs), 'the Chat View did not show')
        # The Chat View holds the hooks once its subscription has a presence file.
        wait(self.watched, 'the Chat View holds no presence file of the conversation')

    def show_terminal_view(self):
        self.s.act('press', ICON)
        self.s.wait_rows(lambda rs: not self.s.has('chat-view', rs), 'the Header icon did not switch to the Terminal View')

    def watched(self):
        folder = self.s.root/'run/watching'
        return folder.exists() and any(name.startswith(CONVERSATION + '.') for name in os.listdir(folder))

    def hook(self, command=None):
        command = command or 'touch %s' % (self.s.root/('x-' + uuid.uuid4().hex[:8]))
        process = start_hook(self.hook_env, payload(command, self.transcript, self.s.root))
        # A check that fails while the hook waits must not leave its card to the next check.
        self.addCleanup(lambda: process.poll() is None and (process.kill(), process.wait()))
        return process, command

    def card(self, message='the Approval did not show as a card'):
        return self.s.wait_rows(lambda rs: self.s.has('approval-option-allow', rs), message, seconds=10)

    def append(self, record):
        with self.transcript.open('a') as file:
            file.write(json.dumps(record) + '\n')

    def tool_records(self, command):
        """An assistant record that calls Bash with `command`, and the user record of its result, in the fixture's shape."""
        call = 'toolu_check' + uuid.uuid4().hex[:12]
        stamp = time.strftime('%Y-%m-%dT%H:%M:%S.000Z', time.gmtime())
        use = dict(type='assistant', isSidechain=False, uuid=str(uuid.uuid4()), timestamp=stamp, sessionId=CONVERSATION,
                   message=dict(role='assistant', type='message', id='msg_' + uuid.uuid4().hex,
                                content=[dict(type='tool_use', id=call, name='Bash',
                                              input=dict(command=command, description='Make a file for the check'))]))
        result = dict(type='user', isSidechain=False, uuid=str(uuid.uuid4()), timestamp=stamp, sessionId=CONVERSATION,
                      message=dict(role='user', content=[dict(type='tool_result', tool_use_id=call, content='', is_error=False)]))
        return use, result

    def test_tool_approval_shows_as_a_card_and_allow_answers_the_hook(self):
        process, command = self.hook()
        rs = self.card()
        title = self.s.row('approval-title', rs)
        self.assertIn('Allow Bash: ' + command, title.get('accessibilityLabel', '') + title.get('accessibilityValue', ''))
        for option in ('approval-option-always', 'approval-option-deny', 'approval-option-terminal'):
            self.assertTrue(self.s.has(option, rs), '%s is missing from the card' % option)
        note = self.s.row('chat-send-blocked', rs)
        self.assertIn('Answer the Approval first', note.get('accessibilityLabel', '') + note.get('accessibilityValue', ''),
                      'Send was on while a card was open')
        SHOTS.mkdir(parents=True, exist_ok=True)
        self.s.act('snapshot', 'chat-view', str(SHOTS/'approval-card.png'))
        self.s.act('press', 'approval-option-allow')
        output, _ = finish(process, 5)
        self.assertEqual(output, ALLOW)
        self.s.wait_rows(lambda rs: not self.s.has('approval-card', rs), 'the card stayed after its answer', seconds=5)

    def test_always_allow_takes_a_second_tap_and_sends_the_suggested_rule(self):
        process, command = self.hook()
        self.card()
        self.s.act('press', 'approval-option-always')
        self.s.wait_rows(lambda rs: self.s.has('approval-confirm-always', rs), '"Always allow…" did not ask for a second tap')
        self.assertIsNone(process.poll(), 'one tap on "Always allow…" answered the hook')
        self.s.act('press', 'approval-confirm-always')
        output, _ = finish(process, 5)
        rule = dict(type='addRules', rules=[dict(toolName='Bash', ruleContent=command)], behavior='allow', destination='localSettings')
        self.assertEqual(json.loads(output), dict(hookSpecificOutput=dict(
            hookEventName='PermissionRequest', decision=dict(behavior='allow', updatedPermissions=[rule]))))

    def test_deny_sends_the_text(self):
        process, _ = self.hook()
        self.card()
        self.s.act('press', 'approval-option-deny')
        self.s.wait_rows(lambda rs: self.s.has('approval-text', rs), '"Deny…" did not open the text field in the card')
        text = 'Not in this folder, "please" %s' % uuid.uuid4().hex[:6]
        self.s.act('set', 'approval-text', text)
        self.s.wait_rows(lambda rs: self.s.row('approval-text', rs).get('accessibilityValue') == text,
                         lambda: 'the field does not hold the text: %r, focus %r' % (self.s.row('approval-text'), self.s.driver('responder')))
        self.s.act('press', 'approval-text-send')
        output, _ = finish(process, 5)
        self.assertEqual(output, '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":'
                         + json.dumps(text) + '}}}')

    def test_hook_returns_at_once_when_the_pane_shows_its_terminal_view(self):
        self.show_terminal_view()
        wait(lambda: not self.watched(), 'the Terminal View kept the presence file of the conversation')
        process, _ = self.hook()
        output, elapsed = finish(process, 5)
        self.assertEqual(output, '', 'the hook decided while no Chat View showed the Pane')
        self.assertLess(elapsed, 1, 'the hook took %.2f s with no Chat View' % elapsed)

    def test_terminal_answer_closes_the_card(self):
        command = 'touch %s' % (self.s.root/('x-' + uuid.uuid4().hex[:8]))
        use, result = self.tool_records(command)
        # The call is in the Transcript before the hook starts, so the Approval names it at once. Claude Code 2.1.332 writes
        # it about 0.1 s after the hook starts; the core tests cover a call that comes after the Approval.
        self.append(use)
        process, _ = self.hook(command)
        self.card()
        self.append(result)
        started = time.monotonic()
        self.s.wait_rows(lambda rs: not self.s.has('approval-card', rs), 'the card stayed after the terminal answered', seconds=5)
        print('chat_view_approvals: the card went %.0f ms after the result' % ((time.monotonic() - started) * 1000), file=sys.stderr)
        output, _ = finish(process, 5)
        self.assertEqual(output, '', 'the hook decided after the terminal answered')

    def test_closing_the_chat_view_releases_the_hook(self):
        process, _ = self.hook()
        self.card()
        started = time.monotonic()
        self.show_terminal_view()
        output, _ = finish(process, 2)
        elapsed = time.monotonic() - started
        self.assertEqual(output, '', 'the hook decided after the Chat View went')
        self.assertLess(elapsed, 2, 'the hook exited %.2f s after the switch' % elapsed)
        print('chat_view_approvals: the hook exited %.0f ms after the press that switched' % (elapsed * 1000), file=sys.stderr)

    def test_answer_in_terminal_gives_the_approval_back_and_shows_the_terminal_view(self):
        process, _ = self.hook()
        self.card()
        self.s.act('press', 'approval-option-terminal')
        output, _ = finish(process, 5)
        self.assertEqual(output, '', '"Answer in Terminal" made a decision')
        self.s.wait_rows(lambda rs: not self.s.has('chat-view', rs), '"Answer in Terminal" did not show the Terminal View')

    def test_answer_latency_p95_is_under_500_ms(self):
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
        print('chat_view_approvals: answer latency ms: %s; median %.0f, p95 %.0f'
              % (' '.join('%.0f' % (t * 1000) for t in times), statistics.median(times) * 1000, p95 * 1000), file=sys.stderr)
        self.assertLess(p95, .5, 'the p95 answer latency is %.0f ms' % (p95 * 1000))


if __name__ == '__main__':
    unittest.main()
