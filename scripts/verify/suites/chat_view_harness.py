"""The Chat View's rows for what Claude Code writes on its own: a slash command is a bubble with its output dim under it, a
finished background task is one Notice line that opens to its result, and a run of tool calls is one Tool group row. The
Status line counts the sub-agents that still run, and a click on it lists them.

The fixture is one Session with a `sleep 600` Pane that carries the options of a Claude Code Agent, and a Transcript that
this suite writes: records in the shape Claude Code writes them, with no Agent CLI running.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.chat_view_harness
"""

import json
import os
import pathlib
import time
import unittest
import uuid

from scripts.verify.sandbox import Sandbox, wait

CONVERSATION = '0b7c1a4e-5d62-4f0a-9a34-6c1d2e8f7a90'
ICON = 'toggle-chat-view'

NOTICE_TEXT = ('<task-notification>\n<task-id>af742d5c</task-id>\n<tool-use-id>toolu_01Y3X</tool-use-id>\n'
               '<status>completed</status>\n<summary>Agent "Find callers" completed</summary>\n'
               '<result>Parse is called from 3 files.</result>\n'
               '<usage><subagent_tokens>100674</subagent_tokens><tool_uses>33</tool_uses><duration_ms>555586</duration_ms></usage>\n'
               '</task-notification>')
OUTPUT = '\n'.join('line %d of the output' % n for n in range(1, 6))


def user(text, **extra):
    return dict(type='user', message=dict(role='user', content=text), **extra)


def assistant(*parts):
    return dict(type='assistant', message=dict(role='assistant', content=list(parts)))


def tool_use(id, name, **input):
    return dict(type='tool_use', id=id, name=name, input=input)


def tool_result(id, content):
    return user([dict(type='tool_result', tool_use_id=id, content=content)])


# One record gives one Entry, so the index of an Entry is the index of its record.
RECORDS = [
    user('Run the checks'),                                                                       # 0
    assistant(dict(type='text', text='I run them now.')),                                         # 1
    user('<command-name>/cost</command-name>\n<command-message>cost</command-message>\n<command-args></command-args>'),  # 2
    user('<local-command-stdout>\x1b[1mTotal\x1b[22m cost\n%s</local-command-stdout>' % OUTPUT),  # 3
    user(NOTICE_TEXT, origin=dict(kind='task-notification')),                                     # 4
    user('<bash-input>git status -sb</bash-input>'),                                              # 5
    user('<bash-stdout>## master</bash-stdout><bash-stderr></bash-stderr>'),                      # 6
    user('<local-command-stdout></local-command-stdout>'),                                        # 7
    assistant(dict(type='text', text='All is well.\nalpha\nbravo\ncharlie\ndelta\necho')),                 # 8
    assistant(tool_use('r1', 'Read', file_path='/tmp/a.txt')),                                    # 9
    tool_result('r1', 'contents'),                                                                # 10
    assistant(tool_use('g1', 'Grep', pattern='needle')),                                          # 11
    tool_result('g1', 'a.txt:1'),                                                                 # 12
    assistant(tool_use('e1', 'Edit', file_path='/tmp/b.txt')),                                    # 13, no result yet
]


class ChatViewHarness(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = s = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(s.teardown)
        (s.root/'config/muxify/config.yaml').write_text('diagnostics:\n  enabled: true\nchat_view:\n  open_agents: true\n')
        folder = s.root/'transcripts'
        folder.mkdir()
        cls.transcript = folder/(CONVERSATION + '.jsonl')
        cls.transcript.write_text(''.join(json.dumps(r) + '\n' for r in cls.stamped(RECORDS)))
        cls.pane = s.tmux('new-session', '-d', '-P', '-F', '#{pane_id}', '-s', 'harness', '-x', '160', '-y', '40', 'sleep 600')
        for option, value in [('@muxify_agent', 'claude'), ('@muxify_agent_status', 'working'),
                              ('@muxify_agent_conversation', CONVERSATION), ('@muxify_agent_transcript', str(cls.transcript))]:
            s.tmux('set-option', '-p', '-t', cls.pane, option, value)
        cls.window = s.tmux('display-message', '-p', '-t', cls.pane, '#{window_id}')
        s.launch(['-sidebarVisible', 'YES', '-sessionsVisible', 'YES'])
        wait(lambda: '0' in s.tmux('list-clients', '-F', '#{client_control_mode}').split(), 'the app attached no tmux client')
        cls.show_chat_view()

    @staticmethod
    def stamped(records):
        now = time.time()
        return [dict(r, uuid=str(uuid.uuid4()), timestamp=time.strftime('%Y-%m-%dT%H:%M:%S.000Z', time.gmtime(now + n)))
                for n, r in enumerate(records)]

    @classmethod
    def show_chat_view(cls):
        s = cls.s
        s.show(cls.window)
        s.tmux('select-pane', '-t', cls.pane)
        rs = s.wait_rows(lambda rs: s.has(ICON, rs), 'the Header has no Chat View icon')
        if s.row(ICON, rs).get('accessibilityValue') != 'on':
            s.act('press', ICON)
        s.wait_rows(lambda rs: s.has('chat-group-9', rs), 'the Chat View shows no Tool group', seconds=30)

    def label(self, row_id, rs=None):
        return self.s.row(row_id, rs).get('accessibilityLabel', '')

    def words(self, row_id, rs=None):
        """What a row says: a button has it as its label, a Text as its value."""
        row = self.s.row(row_id, rs)
        return row.get('accessibilityLabel') or row.get('accessibilityValue') or ''

    def test_slash_command_is_a_bubble_and_its_output_a_dim_row_closed_after_three_lines(self):
        rs = self.s.wait_rows(lambda rs: self.s.has('chat-row-3', rs), 'the command output did not show')
        self.assertEqual(self.label('chat-row-2', rs), '/cost', 'the command row shows the XML')
        row = self.s.row('chat-row-3', rs)
        self.assertEqual(row.get('accessibilityValue'), 'closed')
        self.assertTrue(self.label('chat-row-3', rs).startswith('Total cost\nline 1'), 'ANSI escapes show: %r' % self.label('chat-row-3', rs))
        self.assertNotIn('line 4 of the output', self.label('chat-row-3', rs), 'a closed output shows more than 3 lines')
        self.s.act('press', 'chat-row-3')
        rs = self.s.wait_rows(lambda rs: self.s.row('chat-row-3', rs).get('accessibilityValue') == 'open', 'the output did not open')
        self.assertIn('line 5 of the output', self.label('chat-row-3', rs))
        self.s.act('press', 'chat-row-3')

    def test_a_shell_command_shows_with_its_bang_and_an_empty_output_has_no_row(self):
        rs = self.s.wait_rows(lambda rs: self.s.has('chat-row-6', rs), 'the shell output did not show')
        self.assertEqual(self.label('chat-row-5', rs), '! git status -sb')
        self.assertEqual(self.label('chat-row-6', rs), '## master')
        self.assertFalse(self.s.has('chat-row-7', rs), 'an empty output has a row')

    def test_a_task_notification_is_one_line_that_opens_to_its_result(self):
        rs = self.s.wait_rows(lambda rs: self.s.has('chat-row-4', rs), 'the notice did not show')
        label = self.label('chat-row-4', rs)
        self.assertIn('Agent "Find callers" completed', label)
        self.assertIn('33 tools · 9 min', label)
        self.assertNotIn('<task-notification>', label, 'the notice shows the XML')
        self.assertNotIn('Parse is called from 3 files.', label, 'a closed notice shows its result')
        self.s.act('press', 'chat-row-4')
        rs = self.s.wait_rows(lambda rs: self.s.row('chat-row-4', rs).get('accessibilityValue') == 'open', 'the notice did not open')
        self.assertIn('Parse is called from 3 files.', self.label('chat-row-4', rs))
        self.s.act('press', 'chat-row-4')

    def test_a_run_of_tool_calls_is_one_group_that_opens_and_stays_open_as_it_grows(self):
        rs = self.s.wait_rows(lambda rs: self.s.has('chat-group-9', rs), 'the Tool group did not show')
        self.assertEqual(self.s.row('chat-group-9', rs).get('accessibilityValue'), 'closed')
        label = self.label('chat-group-9', rs)
        self.assertIn('Used 2 tools, now using Edit', label)
        self.assertIn('/tmp/b.txt', label, "the label has no summary of the running call")
        for member in ('chat-row-9', 'chat-row-11', 'chat-row-13'):
            self.assertFalse(self.s.has(member, rs), 'a closed group shows %s' % member)

        self.s.act('press', 'chat-group-9')
        rs = self.s.wait_rows(lambda rs: self.s.has('chat-row-13', rs), 'the group did not open to its tool rows')
        self.assertEqual([self.s.row(m, rs).get('accessibilityValue') for m in ('chat-row-9', 'chat-row-11', 'chat-row-13')],
                         ['closed'] * 3, 'a member of an open group is not a closed tool row of its own')
        ids = [r['accessibilityIdentifier'] for r in rs if r.get('accessibilityIdentifier', '').startswith(('chat-row-', 'chat-group-'))]
        self.assertEqual(ids[ids.index('chat-group-9'):][:4], ['chat-group-9', 'chat-row-9', 'chat-row-11', 'chat-row-13'])

        with self.transcript.open('a') as file:
            file.write(json.dumps(dict(self.stamped([tool_result('e1', 'done')])[0])) + '\n')
        rs = self.s.wait_rows(lambda rs: 'Used 3 tools' in self.label('chat-group-9', rs), 'the group did not count the finished call')
        self.assertIn('Read · Grep · Edit', self.label('chat-group-9', rs))
        self.assertEqual(self.s.row('chat-group-9', rs).get('accessibilityValue'), 'open', 'the group closed as it grew')
        self.assertTrue(self.s.has('chat-row-13', rs))

        self.s.act('press', 'chat-group-9')
        self.s.wait_rows(lambda rs: not self.s.has('chat-row-13', rs), 'the group did not close')


    def append_records(self, records):
        with self.transcript.open('a') as file:
            file.write(''.join(json.dumps(r) + '\n' for r in self.stamped(records)))

    def start_subagent(self, thread, call, title):
        """A background sub-agent: its call and the launch result in the parent's Transcript, and its own files."""
        folder = self.transcript.with_suffix('') / 'subagents'
        folder.mkdir(parents=True, exist_ok=True)
        (folder/('agent-%s.meta.json' % thread)).write_text(json.dumps(dict(toolUseId=call, description=title)))
        (folder/('agent-%s.jsonl' % thread)).write_text(''.join(json.dumps(r) + '\n' for r in self.stamped(
            [user('look'), assistant(tool_use('t1', 'Bash', command='make test'))])))
        self.append_records([assistant(tool_use(call, 'Agent', description=title, subagent_type='Explore')),
                             tool_result(call, 'Async agent launched successfully.\nagentId: ' + thread)])

    def end_subagent(self, thread):
        text = NOTICE_TEXT.replace('af742d5c', thread)
        self.append_records([user(text, origin=dict(kind='task-notification'))])

    def test_the_status_line_counts_the_running_sub_agents_and_its_list_opens_one(self):
        s = self.s
        rs = s.wait_rows(lambda rs: s.has('chat-status', rs), 'the Status line did not show')
        self.assertEqual(self.words('chat-status', rs), 'Claude Code · working')
        self.assertEqual(s.row('chat-status', rs).get('accessibilityRole'), 'AXStaticText', 'the Status line is a button with no sub-agent')

        self.start_subagent('ca11e7', 'sa-1', 'Find callers')
        self.start_subagent('f1d0c4', 'sa-2', 'Check the docs')
        rs = s.wait_rows(lambda rs: '2 sub-agents active' in self.words('chat-status', rs), 'the Status line did not count 2 sub-agents', seconds=30)
        self.assertEqual(self.words('chat-status', rs), 'Claude Code · working · 2 sub-agents active')
        self.assertEqual(s.row('chat-status', rs).get('accessibilityRole'), 'AXButton', 'the Status line is no button with sub-agents')
        # The thread row says what the Host sent of the sub-agent's Transcript: the running tool and its summary.
        rs = s.wait_rows(lambda rs: 'now using Bash' in ''.join(self.label(r['accessibilityIdentifier'], rs) for r in rs
                                                              if r.get('accessibilityIdentifier', '').startswith('chat-row-')),
                         'no thread row says what its sub-agent uses')

        s.act('press', 'chat-status')
        rs = s.wait_rows(lambda rs: s.has('chat-subagent-ca11e7', rs) and s.has('chat-subagent-f1d0c4', rs), 'the list shows no sub-agent')
        first = self.label('chat-subagent-ca11e7', rs)
        self.assertIn('Explore', first)
        self.assertIn('Find callers', first)
        self.assertIn('now using Bash', first)

        s.act('press', 'chat-subagent-ca11e7')
        rs = s.wait_rows(lambda rs: s.has('chat-thread-title', rs), 'a pick in the list did not open the sub-agent')
        self.assertIn('Find callers', self.words('chat-thread-title', rs))
        s.act('press', 'chat-thread-back')
        s.wait_rows(lambda rs: s.has('chat-status', rs), 'the Status line did not come back')

        self.end_subagent('ca11e7')
        rs = s.wait_rows(lambda rs: '1 sub-agent active' in self.words('chat-status', rs), 'the notice did not end the sub-agent', seconds=30)
        self.assertEqual(self.words('chat-status', rs), 'Claude Code · working · 1 sub-agent active')
        self.end_subagent('f1d0c4')
        rs = s.wait_rows(lambda rs: 'sub-agent' not in self.words('chat-status', rs), 'the Status line still counts a sub-agent', seconds=30)
        self.assertEqual(s.row('chat-status', rs).get('accessibilityRole'), 'AXStaticText', 'the Status line is a button with no sub-agent')

    def test_a_drag_in_a_row_selects_its_text_and_copy_puts_it_on_the_pasteboard(self):
        rs = self.s.wait_rows(lambda rs: self.s.has('chat-row-8', rs), 'the assistant row did not show')
        before = self.s.act('counts')['counts'].get('ChatRow', 0)
        # From the middle of the row to its upper quarter, past the end of the lines there: a range that spans a line break.
        self.s.act('drag', 'chat-row-8', 'chat-row-8')
        result = self.s.act('copy_selection')
        self.assertEqual(result['responder'], 'ChatTextView', 'the drag left Focus at %s' % result['responder'])
        selected = result['selected']
        self.assertIn('\n', selected, 'the selection does not span lines: %r' % selected)
        self.assertIn(selected, 'All is well.\nalpha\nbravo\ncharlie\ndelta\necho')
        self.assertTrue(result['sent'], 'Copy found no responder')
        self.assertEqual(result['copied'], selected, 'Copy put other text on the pasteboard')
        self.assertEqual(self.s.act('counts')['counts'].get('ChatRow', 0), before, 'a selection made or laid out rows again')
        self.assertTrue(self.s.has('chat-row-8'), 'the row is gone after the selection')

    def test_split_keys_act_while_the_chat_view_has_focus_and_a_terminal_key_does_not(self):
        # A drag in a row gives Focus to the list, as a click on it does.
        self.s.act('drag', 'chat-row-8', 'chat-row-8')
        self.assertIn('ChatTextView', self.s.driver('responder')['responders'])
        self.assertFalse(self.s.keybind('find_in_pane'), 'a Terminal key acted in the Chat View')
        self.assertFalse(self.s.keybind('toggle_zoom_pane'), 'a Terminal key acted in the Chat View')
        before = set(self.s.tmux('list-panes', '-t', self.window, '-F', '#{pane_id}').split())
        self.assertTrue(self.s.keybind('split_pane_right'), 'split_pane_right did not act in the Chat View')
        after = wait(lambda: set(self.s.tmux('list-panes', '-t', self.window, '-F', '#{pane_id}').split()) - before or None,
                     'the split made no Pane')
        self.assertEqual(len(after), 1)
        # Leave the Window as the other checks need it: the new Pane goes, and the Agent's Pane is the active one again.
        for pane in after:
            self.s.tmux('kill-pane', '-t', pane)
        self.s.tmux('select-pane', '-t', self.pane)
        self.s.wait_rows(lambda rs: self.s.has('chat-row-8', rs), 'the Chat View did not come back')


if __name__ == '__main__':
    unittest.main()
