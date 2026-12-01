"""Claude Code and Codex Approvals in the Chat View (ADR 0110, ADR 0112): while a Chat View shows a Claude Code Pane, the
Extension's `PermissionRequest` hook holds the Approval (a tool, a question or a plan), the Chat View shows it as a card,
and the card's answer is the hook's decision. The terminal keeps the Approval when no Chat View shows the Pane, when the Chat View goes, and when
the terminal answers first.

The fixture is one Agent Pane, `sleep 600`, which carries the options of a Claude Code Agent and a copy of the Claude
Code fixture as its Transcript. No Agent CLI runs: each check runs the checkout's `extensions/claude/muxify-approval.sh`
itself, with a `PermissionRequest` payload of the Pane's conversation on stdin, as Claude Code runs the hook. The hook
finds the Debug app's own `muxify` on its PATH, with the app's state folder, so it never reaches the user's.

The Codex checks use one more Pane: a copy of `sleep` named `codex`, whose title names a conversation, as the Codex TUI's
does. The branch's `extensions/codex/muxify-status.sh` writes the conversation's report in the sandbox's home, and the
Transcript is a copy of the Codex 0.170.0 fixture. Each hook runs with the `TMUX` and `TMUX_PANE` of another Pane, as a
hook of the Codex daemon does. The other client that holds a Codex Approval while the Mac shows the Terminal View is a
`muxify server` of the Debug app's CLI, as the phone's Host Server is.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.chat_view_approvals
"""

import json
import os
import pathlib
import re
import statistics
import subprocess
import sys
import threading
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
CODEX_FIXTURE = REPO/'Packages/MuxifyCore/Tests/MuxifyCoreTests/Fixtures/codex-0.170.0.jsonl'
CODEX_CONVERSATION = '01a21254-f04b-76e3-9ccf-4dce1499c4e0'
CODEX_HOOK = REPO/'extensions/codex/muxify-approval.sh'
CODEX_STATUS = REPO/'extensions/codex/muxify-status.sh'
CODEX_ALLOW = ALLOW
# The question of the Codex request_user_input call that issue 10's real run recorded.
CODEX_QUESTION = dict(questions=[dict(header='Colour', id='colour', question='Which colour?',
                                      options=[dict(label='Red', description='Choose red.'),
                                               dict(label='Blue', description='Choose blue.')])])
# Where the check keeps its picture of the card, in the checkout's build folder.
SHOTS = REPO/'build/verify/chat_view_approvals'


def payload(command, transcript, cwd):
    """A `PermissionRequest` payload in the shape that Claude Code 2.1 sends, for a Bash command."""
    return dict(session_id=CONVERSATION, transcript_path=str(transcript), cwd=str(cwd), permission_mode='default',
                hook_event_name='PermissionRequest', tool_name='Bash',
                tool_input=dict(command=command, description='Make a file for the check'),
                permission_suggestions=[dict(type='addRules', rules=[dict(toolName='Bash', ruleContent=command)],
                                             behavior='allow', destination='localSettings')])


def question_payload(transcript, cwd, questions):
    """An `AskUserQuestion` payload in the shape that Claude Code 2.1.332 sends. `questions`: (text, labels, multi)."""
    return dict(session_id=CONVERSATION, transcript_path=str(transcript), cwd=str(cwd), permission_mode='default',
                hook_event_name='PermissionRequest', tool_name='AskUserQuestion',
                tool_input=dict(questions=[dict(question=text, header=text.split()[-1].rstrip('?'), multiSelect=multi,
                                                options=[dict(label=label, description=label + ' paint') for label in labels])
                                           for text, labels, multi in questions]))


def plan_payload(transcript, cwd, plan):
    """An `ExitPlanMode` payload in the shape that Claude Code 2.1.332 sends: it puts the plan file's text in."""
    return dict(session_id=CONVERSATION, transcript_path=str(transcript), cwd=str(cwd), permission_mode='plan',
                hook_event_name='PermissionRequest', tool_name='ExitPlanMode',
                tool_input=dict(plan=plan, planFilePath=str(cwd/'plan.md')))


def frame(row):
    """x, y, width and height of a dump row's accessibilityFrame, in screen points."""
    return tuple(map(float, re.findall(r'-?[\d.]+', row['accessibilityFrame'])))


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
        (s.root/'config/muxify/config.yaml').write_text('chat_view:\n  open_agents: true\n')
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

    def hook(self, command=None, body=None):
        command = command or 'touch %s' % (self.s.root/('x-' + uuid.uuid4().hex[:8]))
        process = start_hook(self.hook_env, body or payload(command, self.transcript, self.s.root))
        # A check that fails while the hook waits must not leave its card to the next check.
        self.addCleanup(lambda: process.poll() is None and (process.kill(), process.wait()))
        return process, command

    def card(self, message='the Approval did not show as a card', key='approval-option-allow'):
        return self.s.wait_rows(lambda rs: self.s.has(key, rs), message, seconds=10)

    def snapshot(self, name):
        SHOTS.mkdir(parents=True, exist_ok=True)
        self.s.act('snapshot', 'chat-view', str(SHOTS/name))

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
        self.snapshot('approval-card.png')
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

    def test_always_allow_says_what_the_suggestions_change(self):
        # The suggestions of the Claude Code 2.1.332 payload that issue 07's real run recorded for `touch x3`, with the
        # sandbox's folder in place of the run's project folder.
        folder = str(self.s.root)
        suggestions = [dict(type='addDirectories', directories=[folder], destination='session'),
                       dict(type='setMode', mode='acceptEdits', destination='session')]
        command = 'touch %s' % (self.s.root/('x-' + uuid.uuid4().hex[:8]))
        process, _ = self.hook(body=dict(payload(command, self.transcript, self.s.root), permission_suggestions=suggestions))
        rs = self.card(key='approval-effects-always')
        shown = self.s.row('approval-effects-always', rs)
        text = shown.get('accessibilityLabel', '') + shown.get('accessibilityValue', '')
        for words in ('Allow Claude Code to use %s for this session' % folder, 'Allow edits without asking for this session'):
            self.assertIn(words, text, 'the card does not say what "Always allow…" changes')
        self.snapshot('always-allow-card.png')
        self.s.act('press', 'approval-option-always')
        self.s.act('press', 'approval-confirm-always')
        output, _ = finish(process, 5)
        self.assertEqual(json.loads(output)['hookSpecificOutput']['decision']['updatedPermissions'], suggestions)

    def test_no_suggestions_means_no_always_allow(self):
        command = 'touch %s' % (self.s.root/('x-' + uuid.uuid4().hex[:8]))
        body = payload(command, self.transcript, self.s.root)
        del body['permission_suggestions']
        process, _ = self.hook(body=body)
        rs = self.card()
        self.assertFalse(self.s.has('approval-option-always', rs), '"Always allow…" showed with nothing to allow')
        self.s.act('press', 'approval-option-allow')
        self.assertEqual(finish(process, 5)[0], ALLOW)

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

    # Questions and plans (issue 08).

    def test_question_card_answers_with_its_label(self):
        body = question_payload(self.transcript, self.s.root, [('Which colour?', ['Red', 'Green', 'Blue'], False)])
        process, _ = self.hook(body=body)
        rs = self.card('the question did not show as a card', key='approval-pick-0-1')
        question = self.s.row('approval-question-0', rs)
        self.assertIn('Which colour?', question.get('accessibilityLabel', '') + question.get('accessibilityValue', ''))
        self.assertTrue(self.s.has('approval-option-terminal', rs), '"Answer in Terminal" is missing from the card')
        self.assertFalse(self.s.has('approval-send-answers', rs), 'one question that takes one label waits for Send')
        self.snapshot('question-card.png')
        self.s.act('press', 'approval-pick-0-1')
        output, _ = finish(process, 5)
        self.assertEqual(json.loads(output), dict(hookSpecificOutput=dict(hookEventName='PermissionRequest', decision=dict(
            behavior='allow', updatedInput=dict(body['tool_input'], answers={'Which colour?': 'Green'})))))
        self.s.wait_rows(lambda rs: not self.s.has('approval-card', rs), 'the card stayed after its answer', seconds=5)

    def test_several_questions_send_a_label_each_and_join_the_labels_of_a_multi_question(self):
        body = question_payload(self.transcript, self.s.root, [('Which colour?', ['Red', 'Green', 'Blue'], False),
                                                               ('Which sizes?', ['Small', 'Medium', 'Large'], True)])
        process, _ = self.hook(body=body)
        self.card('the questions did not show as a card', key='approval-send-answers')
        for pick in ('approval-pick-0-0', 'approval-pick-0-2', 'approval-pick-1-2', 'approval-pick-1-0'):
            self.s.act('press', pick)
        rs = self.s.wait_rows(lambda rs: self.s.row('approval-pick-1-0', rs).get('accessibilityValue') == 'on', 'the pick did not show')
        self.assertEqual(self.s.row('approval-pick-0-0', rs).get('accessibilityValue'), 'off', 'a question that takes one label kept two')
        self.assertIsNone(process.poll(), 'a pick answered before Send')
        self.snapshot('questions-card.png')
        self.s.act('press', 'approval-send-answers')
        output, _ = finish(process, 5)
        decision = json.loads(output)['hookSpecificOutput']['decision']
        self.assertEqual(decision['updatedInput']['answers'], {'Which colour?': 'Blue', 'Which sizes?': 'Small, Large'})
        self.assertEqual(decision['updatedInput']['questions'], body['tool_input']['questions'])

    def test_question_card_shows_descriptions_and_sends_typed_answers_in_claude_codes_form(self):
        # The forms that Claude Code 2.1.332 gave its own "Other" in the terminal (issue 08, desktop 08c): a question that
        # takes one answer gets the text as it is; a multi question gets its labels, then the text, in JSON quotes when it
        # holds ", ".
        body = question_payload(self.transcript, self.s.root, [('Which colour?', ['Red', 'Green', 'Blue'], False),
                                                               ('Which fruits?', ['Apple', 'Plum', 'Fig'], True)])
        process, _ = self.hook(body=body)
        rs = self.card('the questions did not show as a card', key='approval-other-0')
        pick = self.s.row('approval-pick-0-0', rs)
        self.assertIn('Red paint', pick.get('accessibilityLabel', '') + pick.get('accessibilityValue', ''),
                      'the option has no description under its label')
        self.assertTrue(self.s.has('approval-other-1', rs), 'the multi question offers no "Other…"')
        self.s.act('press', 'approval-other-0')
        self.s.wait_rows(lambda rs: self.s.has('approval-other-text-0', rs), '"Other…" did not open a text field')
        self.s.act('set', 'approval-other-text-0', 'Purple, dark')
        for key in ('approval-pick-1-0', 'approval-pick-1-1', 'approval-other-1'):
            self.s.act('press', key)
        self.s.wait_rows(lambda rs: self.s.has('approval-other-text-1', rs), '"Other…" did not open a text field')
        self.s.act('set', 'approval-other-text-1', 'Kiwi, gold')
        self.s.wait_rows(lambda rs: self.s.row('approval-other-text-1', rs).get('accessibilityValue') == 'Kiwi, gold',
                         'the field does not hold the text')
        self.assertIsNone(process.poll(), 'a typed answer went before Send')
        self.snapshot('question-other-card.png')
        self.s.act('press', 'approval-send-answers')
        output, _ = finish(process, 5)
        decision = json.loads(output)['hookSpecificOutput']['decision']
        self.assertEqual(decision['updatedInput']['answers'],
                         {'Which colour?': 'Purple, dark', 'Which fruits?': 'Apple, Plum, "Kiwi, gold"'})
        self.assertEqual(decision['updatedInput']['questions'], body['tool_input']['questions'])

    def test_a_long_plan_and_a_second_card_in_a_short_pane_leave_the_list_its_place(self):
        # The Chat View takes the App Window's place for its Pane, so a short App Window makes a short Pane. The plan's box
        # takes at most 40% of the Pane, and the cards at most 60% of the place above the input, so the list keeps a height.
        size = self.s.act('window_size', width=900, height=360)['size']
        self.addCleanup(lambda: self.s.act('window_size', width=size[0], height=size[1]))
        plan = '# A long plan\n\n' + ''.join('- Step %04d: change the parser and test it.\n' % n for n in range(1, 2000))
        process, _ = self.hook(body=plan_payload(self.transcript, self.s.root, plan))
        self.card('the plan did not show as a card', key='approval-option-change')
        second, _ = self.hook()
        rs = self.card('the second card did not show', key='approval-option-allow')
        rs = self.s.wait_rows(lambda rs: frame(self.s.row('chat-view', rs))[3] <= 400 and self.s.has('approval-plan-box', rs),
                              'the Chat View did not get short with its App Window')
        pane, status, cards, box = (frame(self.s.row(key, rs)) for key in ('chat-view', 'chat-status', 'approval-cards', 'approval-plan-box'))
        # Screen points from the bottom: the list is between the Status line's bottom and the cards' top.
        list_height = status[1] - (cards[1] + cards[3])
        print('chat_view_approvals: short Pane %.0f pt; list %.0f pt; cards %.0f pt; plan box %.0f pt'
              % (pane[3], list_height, cards[3], box[3]), file=sys.stderr)
        self.assertGreater(list_height, 40, 'the list has no height under a long plan and a second card in a %.0f point Pane' % pane[3])
        self.assertLessEqual(box[3], pane[3] * .4 + 1, 'the plan box is taller than 40% of the Pane')
        self.snapshot('plan-short-pane.png')
        for hook in (process, second):
            hook.kill()
            hook.wait()
        self.s.wait_rows(lambda rs: not self.s.has('approval-card', rs), 'the cards stayed after their hooks ended', seconds=5)

    def test_plan_card_change_sends_deny_with_the_text(self):
        plan = '# Plan\n\n1. Make the file **x**\n2. Check it with `ls`'
        process, _ = self.hook(body=plan_payload(self.transcript, self.s.root, plan))
        rs = self.card('the plan did not show as a card', key='approval-option-change')
        self.assertTrue(self.s.has('approval-option-terminal', rs), '"Approve in Terminal" is missing from the card')
        self.assertFalse(self.s.has('approval-option-allow', rs), 'the plan card offers an allow')
        shown = self.s.row('approval-body', rs)
        self.assertIn('Make the file x', shown.get('accessibilityLabel', '') + shown.get('accessibilityValue', ''),
                      'the plan text is not on the card, or its markdown shows as marks')
        self.snapshot('plan-card.png')
        self.s.act('press', 'approval-option-change')
        self.s.wait_rows(lambda rs: self.s.has('approval-text', rs), '"Change the plan…" did not open the text field in the card')
        self.s.act('set', 'approval-text', 'add tests')
        self.s.wait_rows(lambda rs: self.s.row('approval-text', rs).get('accessibilityValue') == 'add tests', 'the field does not hold the text')
        self.s.act('press', 'approval-text-send')
        output, _ = finish(process, 5)
        self.assertEqual(output, '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"add tests"}}}')

    def test_plan_card_change_does_not_send_a_blank_text(self):
        process, _ = self.hook(body=plan_payload(self.transcript, self.s.root, '1. Make the file x'))
        self.card('the plan did not show as a card', key='approval-option-change')
        self.s.act('press', 'approval-option-change')
        self.s.wait_rows(lambda rs: self.s.has('approval-text', rs), '"Change the plan…" did not open the text field in the card')
        self.s.act('set', 'approval-text', '  ')
        self.s.wait_rows(lambda rs: self.s.row('approval-text', rs).get('accessibilityValue') == '  ', 'the field does not hold the text')
        self.s.act('press', 'approval-text-send')
        # A press that sent would answer the hook within about 50 ms (test_answer_latency_p95_is_under_500_ms).
        time.sleep(.5)
        self.assertIsNone(process.poll(), 'a blank text changed the plan: %r' % (process.poll() is not None and process.stdout.read()))
        rs = self.s.rows()
        self.assertFalse(self.s.has('approval-failure', rs), 'Send sent the blank text: %r' % self.s.row('approval-failure', rs))
        self.s.act('set', 'approval-text', 'add tests')
        self.s.wait_rows(lambda rs: self.s.row('approval-text', rs).get('accessibilityValue') == 'add tests', 'the field does not hold the text')
        self.s.act('press', 'approval-text-send')
        output, _ = finish(process, 5)
        self.assertIn('"message":"add tests"', output)

    def test_plan_card_approve_in_terminal_returns_no_decision_and_shows_the_terminal(self):
        process, _ = self.hook(body=plan_payload(self.transcript, self.s.root, '1. Make the file x'))
        self.card('the plan did not show as a card', key='approval-option-change')
        self.s.act('press', 'approval-option-terminal')
        output, _ = finish(process, 5)
        self.assertEqual(output, '', '"Approve in Terminal" made a decision')
        self.s.wait_rows(lambda rs: not self.s.has('chat-view', rs), '"Approve in Terminal" did not show the Terminal View')

    def drawn_after_hook_start(self, body, key):
        """Seconds from the hook's start to the first drawn frame of the card, by the driver's `watch`."""
        result = {}
        watcher = threading.Thread(target=lambda: result.update(self.s.driver('dump', watch=['approval-card'], watch_seconds=3, timeout=20)))
        watcher.start()
        # The driver reads its command every 20 ms; the watch must run before the hook starts.
        time.sleep(.3)
        started = time.time()
        process, _ = self.hook(body=body)
        watcher.join()
        appeared = result.get('appeared', {}).get('approval-card')
        self.assertIsNotNone(appeared, 'the card did not draw within the watch')
        self.assertTrue(self.s.has(key, result['rows']), 'the card that drew is not the one of the check')
        process.kill()
        process.wait()
        self.s.wait_rows(lambda rs: not self.s.has('approval-card', rs), 'the card stayed after its hook ended', seconds=5)
        return appeared - started

    def test_a_50_kb_plan_card_costs_less_than_100_ms_more_than_a_tool_card(self):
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
        print('chat_view_approvals: hook start to drawn card, ms; tool: %s, median %.0f; 50 KB plan: %s, median %.0f; '
              '50 KB plan in one line: %s, median %.0f' % (ms(tools), tool * 1000, ms(plans), statistics.median(plans) * 1000,
                                                          ms(one_lines), statistics.median(one_lines) * 1000), file=sys.stderr)
        for name, times in (('plan', plans), ('plan in one line', one_lines)):
            plan_time = statistics.median(times)
            self.assertLess(plan_time, .5, 'the %s card took %.0f ms' % (name, plan_time * 1000))
            self.assertLess(plan_time - tool, .1, 'the %s card took %.0f ms, the tool card %.0f ms' % (name, plan_time * 1000, tool * 1000))



def codex_payload(command, transcript, cwd):
    """A `PermissionRequest` payload in the shape that Codex 0.170.0 sent in the probe of desktop issue 09, for a shell
    command."""
    return dict(session_id=CODEX_CONVERSATION, turn_id=str(uuid.uuid4()), transcript_path=str(transcript), cwd=str(cwd),
                hook_event_name='PermissionRequest', model='gpt-6-luna', permission_mode='default', tool_name='Bash',
                tool_input=dict(command=command, description='May I make a file for the check?'))


class Phone:
    """Another client of the Environment: a `muxify server` of the Debug app's CLI that subscribes to a Pane's
    conversation with `watch`, as the phone does through its Host Server. Its items are kept for the checks."""

    def __init__(self, env, pane):
        self.items = []
        self.process = subprocess.Popen([str(CLI_FOLDER/'muxify'), 'server'], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=subprocess.DEVNULL, env=dict(env, MUXIFY_SERVER_SILENCE='600'))
        for line in self.process.stdout:
            if line.strip() == b'MUXIFY-PROTOCOL':
                break
        hello = json.loads(self.process.stdout.readline())
        assert 'approvals' in hello['hello']['capabilities'], 'the Host Server does not offer approvals: %s' % hello
        self.send(dict(hello=dict(build='verify', capabilities=['conversation', 'approvals'], protocol=2), id=0, kind='hello'))
        self.send(dict(id=1, kind='request', request=dict(subscribe=dict(conversation=dict(pane=pane, watch=True)))))
        self.reader = threading.Thread(target=self.read, daemon=True)
        self.reader.start()

    def send(self, frame):
        self.process.stdin.write((json.dumps(frame) + '\n').encode())
        self.process.stdin.flush()

    def read(self):
        for line in self.process.stdout:
            try:
                self.items.append(json.loads(line).get('item'))
            except json.JSONDecodeError:
                pass

    def closed(self):
        return [item['approval_closed'] for item in self.items if item and 'approval_closed' in item]

    def stop(self):
        if self.process.poll() is None:
            self.process.stdin.close()
            try:
                self.process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()


class CodexChatViewApprovals(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = s = Sandbox(__name__.rsplit('.', 1)[-1] + '_codex')
        cls.addClassCleanup(s.teardown)
        # The tmux server and the app read Codex reports from the home's state folder: the sandbox's, never the user's.
        cls.home = s.root/'home'
        cls.home.mkdir()
        s.env['HOME'] = s.app_env['HOME'] = str(cls.home)
        cls.transcript = cls.home/'.codex/sessions/2026/11/30'/('rollout-2026-11-30T08-00-00-%s.jsonl' % CODEX_CONVERSATION)
        cls.transcript.parent.mkdir(parents=True)
        cls.transcript.write_bytes(CODEX_FIXTURE.read_bytes())
        # tmux names a Pane's command after its process, so the fake TUI is a program built with that name. A copy of
        # /bin/sleep does not run: macOS kills a copied system binary.
        (s.root/'bin').mkdir()
        fake = s.root/'bin/codex'
        subprocess.run(['cc', '-x', 'c', '-o', str(fake), '-'], input=b'#include <unistd.h>\nint main(void) { sleep(600); return 0; }\n',
                       check=True, timeout=60)
        # The Pane whose TMUX_PANE the Codex daemon gives its hooks: another Pane than the conversation's.
        cls.daemon = s.tmux('new-session', '-d', '-P', '-F', '#{pane_id}', '-s', 'daemon', 'sleep 600')
        cls.agent = s.tmux('new-session', '-d', '-P', '-F', '#{pane_id}', '-s', 'codex', '-x', '160', '-y', '40',
                           'exec %s 600' % fake)
        cls.window = s.tmux('display-message', '-p', '-t', cls.agent, '#{window_id}')
        s.tmux('select-pane', '-t', cls.agent, '-T', CODEX_CONVERSATION + ' | codex')
        cls.socket = s.tmux('display-message', '-p', '#{socket_path}')
        cls.hook_env = dict(s.env, PATH=str(CLI_FOLDER) + os.pathsep + s.env.get('PATH', ''),
                            TMUX='%s,1,0' % cls.socket, TMUX_PANE=cls.daemon)
        cls.status('UserPromptSubmit')
        (s.root/'config/muxify/config.yaml').write_text('chat_view:\n  open_agents: true\n')
        s.launch(['-sidebarVisible', 'YES', '-sessionsVisible', 'YES'])
        wait(lambda: '0' in s.tmux('list-clients', '-F', '#{client_control_mode}').split(), 'the app attached no tmux client')

    @classmethod
    def status(cls, event, **more):
        """Runs the branch's Codex status hook as Codex does, so the report names the conversation and its Transcript."""
        body = dict(session_id=CODEX_CONVERSATION, transcript_path=str(cls.transcript), hook_event_name=event, **more)
        subprocess.run(['/bin/sh', str(CODEX_STATUS)], input=json.dumps(body).encode(), env=cls.hook_env, check=True, timeout=10)

    def setUp(self):
        self.s.show(self.window)
        self.s.wait_rows(lambda rs: self.s.has(ICON, rs), 'the Header has no Chat View icon for the Codex Pane', seconds=30)
        self.show_chat_view()
        self.s.wait_rows(lambda rs: not self.s.has('approval-card', rs), 'a card of an earlier check stayed')

    def show_chat_view(self):
        if self.s.row(ICON).get('accessibilityValue') != 'on':
            self.s.act('press', ICON)
        self.s.wait_rows(lambda rs: self.s.has('chat-view', rs) and self.s.has('chat-status', rs), 'the Chat View did not show')
        wait(self.watched, 'the Chat View holds no presence file of the Codex conversation')

    def show_terminal_view(self):
        if self.s.row(ICON).get('accessibilityValue') == 'on':
            self.s.act('press', ICON)
        self.s.wait_rows(lambda rs: not self.s.has('chat-view', rs), 'the Header icon did not switch to the Terminal View')
        wait(lambda: not self.watched(), 'the Terminal View kept the presence file of the conversation')

    def watched(self):
        folder = self.s.root/'run/watching'
        return folder.exists() and any(name.startswith(CODEX_CONVERSATION + '.') for name in os.listdir(folder))

    def append(self, *records):
        with self.transcript.open('a') as file:
            for record in records:
                file.write(json.dumps(dict(timestamp=time.strftime('%Y-%m-%dT%H:%M:%S.000Z', time.gmtime()), **record)) + '\n')

    def call(self, command):
        """The Codex records of a user prompt and the shell call that it asks for, which waits for an Approval."""
        call = 'call_check' + uuid.uuid4().hex[:12]
        self.append(dict(type='event_msg', payload=dict(type='user_message', message='run ' + command)),
                    dict(type='response_item', payload=dict(type='function_call', name='exec_command', call_id=call,
                                                            arguments=json.dumps(dict(cmd=command)))))
        return call

    def output(self, call, text=''):
        self.append(dict(type='response_item', payload=dict(type='function_call_output', call_id=call, output=text)))

    def hook(self):
        """Runs the status hook and then the approval hook for a new command, as Codex runs its PermissionRequest hooks."""
        command = 'touch %s' % (self.s.root/('c-' + uuid.uuid4().hex[:8]))
        call = self.call(command)
        self.addCleanup(self.output, call)
        self.status('PermissionRequest')
        process = subprocess.Popen(['/bin/sh', str(CODEX_HOOK)], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, env=self.hook_env)
        process.stdin.write(json.dumps(codex_payload(command, self.transcript, self.s.root)).encode())
        process.stdin.close()
        self.addCleanup(lambda: process.poll() is None and (process.kill(), process.wait()))
        return process, command

    def snapshot(self, key, name):
        SHOTS.mkdir(parents=True, exist_ok=True)
        self.s.act('snapshot', key, str(SHOTS/name))

    def test_codex_approval_maps_to_the_pane_of_its_conversation(self):
        process, command = self.hook()
        rs = self.s.wait_rows(lambda rs: self.s.has('approval-option-allow', rs), 'the Codex Approval did not show as a card',
                              seconds=10)
        title = self.s.row('approval-title', rs)
        title = title.get('accessibilityLabel', '') + title.get('accessibilityValue', '')
        # The sandbox's path makes the command longer than the 80 characters that a title shows; the body has all of it.
        self.assertTrue(title.startswith('Run `touch ') and title.endswith('…`?'), 'the Codex card\'s title is %r' % title)
        body = self.s.row('approval-body', rs)
        self.assertIn(command, body.get('accessibilityLabel', '') + body.get('accessibilityValue', ''))
        for option in ('approval-option-deny', 'approval-option-terminal'):
            self.assertTrue(self.s.has(option, rs), '%s is missing from the Codex card' % option)
        self.assertFalse(self.s.has('approval-option-always', rs), 'Codex takes no "Always allow"')
        self.snapshot('chat-view', 'codex-tool-card.png')
        self.s.act('press', 'approval-option-terminal')
        output, _ = finish(process, 5)
        self.assertEqual(output, '', '"Answer in Terminal" made a decision')
        self.s.wait_rows(lambda rs: not self.s.has('chat-view', rs), '"Answer in Terminal" did not show the Terminal View')

    def test_codex_allow_answers_the_hook(self):
        process, _ = self.hook()
        self.s.wait_rows(lambda rs: self.s.has('approval-option-allow', rs), 'the Codex Approval did not show as a card', seconds=10)
        self.s.act('press', 'approval-option-allow')
        output, _ = finish(process, 5)
        self.assertEqual(output, CODEX_ALLOW)
        self.s.wait_rows(lambda rs: not self.s.has('approval-card', rs), 'the card stayed after its answer', seconds=5)

    def test_terminal_view_shows_answer_here_and_it_releases_the_hook(self):
        self.show_terminal_view()
        phone = Phone(self.s.env, self.agent)
        self.addCleanup(phone.stop)
        wait(self.watched, 'the other client holds no presence file of the Codex conversation', seconds=10)
        process, _ = self.hook()
        rs = self.s.wait_rows(lambda rs: self.s.has('approval-bar-answer-here', rs),
                              'the Terminal View shows no bar while the other client holds the Approval', seconds=10)
        text = self.s.row('approval-bar-text', rs)
        self.assertIn('Approval open in the Chat View', text.get('accessibilityLabel', '') + text.get('accessibilityValue', ''))
        self.assertIsNone(process.poll(), 'the hook did not wait while the other client held the Approval')
        self.snapshot('approval-bar', 'answer-here-bar.png')
        started = time.monotonic()
        self.s.act('press', 'approval-bar-answer-here')
        output, _ = finish(process, 5)
        elapsed = time.monotonic() - started
        self.assertEqual(output, '', '"Answer here" made a decision')
        print('chat_view_approvals: the hook exited %.0f ms after "Answer here"' % (elapsed * 1000), file=sys.stderr)
        self.s.wait_rows(lambda rs: not self.s.has('approval-bar', rs), 'the bar stayed after "Answer here"', seconds=5)
        wait(lambda: any(closed.get('by') == 'terminal' for closed in phone.closed()),
             lambda: 'the other client got no approval_closed by terminal: %s' % phone.closed(), seconds=5)

    def test_codex_question_is_read_only(self):
        call = 'call_check' + uuid.uuid4().hex[:12]
        self.append(dict(type='event_msg', payload=dict(type='user_message', message='ask me a colour')),
                    dict(type='response_item', payload=dict(type='function_call', name='request_user_input_async', call_id=call,
                                                            arguments=json.dumps(CODEX_QUESTION))))
        self.addCleanup(self.output, call, 'Blue')
        rs = self.s.wait_rows(lambda rs: self.s.has('approval-option-terminal', rs), 'the Codex question did not show as a card',
                              seconds=10)
        options = sorted(key for key in self.s.ids(rs) if key.startswith('approval-option-') or key.startswith('approval-pick-'))
        self.assertEqual(options, ['approval-option-terminal'], 'the Codex question offered more than "Answer in Terminal"')
        body = self.s.row('approval-body', rs)
        self.assertIn('Which colour?', body.get('accessibilityLabel', '') + body.get('accessibilityValue', ''))
        approvals = self.s.root/'run/approvals'
        self.assertEqual(os.listdir(approvals) if approvals.exists() else [], [], 'a hook waits for the read-only question')
        self.snapshot('chat-view', 'codex-question-card.png')
        self.output(call, 'Blue')
        self.s.wait_rows(lambda rs: not self.s.has('approval-card', rs), 'the question card stayed after the terminal answered',
                         seconds=5)


if __name__ == '__main__':
    unittest.main()
