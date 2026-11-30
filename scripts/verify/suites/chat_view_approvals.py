"""Claude Code Approvals in the Chat View (ADR 0107, ADR 0109): while a Chat View shows a Claude Code Pane, the
Extension's `PermissionRequest` hook holds the Approval (a tool, a question or a plan), the Chat View shows it as a card,
and the card's answer is the hook's decision. The terminal keeps the Approval when no Chat View shows the Pane, when the Chat View goes, and when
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


if __name__ == '__main__':
    unittest.main()
