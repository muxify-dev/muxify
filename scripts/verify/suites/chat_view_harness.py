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

from scripts.verify.sandbox import Sandbox, wait, e2e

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

    def rows_built_at_rest(self):
        """How many rows the Chat View has laid out, once that stays the same for three looks. After the rows first
        show, the Pane can still get its final width, which lays each row out again."""
        seen = []

        def rest():
            seen.append(self.s.act('counts')['counts'].get('ChatRow', 0))
            return seen[-3:] == [seen[-1]] * 3
        wait(rest, lambda: 'the rows never came to rest: %s' % seen, step=.3)
        return seen[-1]

    @e2e('gesture:text-select')
    def test_a_drag_in_a_row_selects_its_text_and_copy_puts_it_on_the_pasteboard(self):
        rs = self.s.wait_rows(lambda rs: self.s.has('chat-row-8', rs), 'the assistant row did not show')
        before = self.rows_built_at_rest()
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


if __name__ == '__main__':
    unittest.main()
