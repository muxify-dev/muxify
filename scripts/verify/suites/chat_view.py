"""The Chat View: an Agent Pane opens in a list of its conversation in the Terminal's place, a Header icon switches the
Pane to the Terminal View and back, the app keeps the switch for each Pane, and a Pane that runs
a shell has only its Terminal View (ADR 0111). The input under the list sends the user's text to the Agent as a paste
into its Pane, then Enter, and takes the keys typed on the list. The sent text shows at once as a pending row at the end
of the chat, until the user Entry of its turn comes. A Pane whose process is a known Agent's program opens in the Chat View
as soon as the program starts, before its Extension reports (ADR 0129).

The fixture is one tmux Window with two Panes: `sleep 600`, which carries the options of a Claude Code Agent and a copy of
the Claude Code fixture as its Transcript, and a shell. A second Session's Agent Pane runs the Pane recorder, which
records what the input sends. No Agent CLI runs: the Agent's options and its Transcript are files and tmux options of the
sandbox, and the Agent that starts is `sleep` under the name `claude`.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.chat_view
"""

import json
import pathlib
import re
import time
import unittest
import uuid

from scripts.verify import pane_recorder
from scripts.verify.sandbox import Sandbox, wait, e2e, scaled

REPO = pathlib.Path(__file__).resolve().parents[3]
FIXTURES = REPO/'Packages/MuxifyCore/Tests/MuxifyCoreTests/Fixtures'
FIXTURE = FIXTURES/'claude-2.1.332.jsonl'
# The Claude Code session that the fixture records: its Transcript is named for it.
CONVERSATION = '6556aa6c-7edd-4a18-9ec2-72926dd97a52'
# The text of the fixture's first user Entry, which its scrubber wrote.
FIRST_USER_TEXT = 'scrubbed 25'
ICON = 'toggle-chat-view'


class ChatView(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = s = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(s.teardown)
        (s.root/'config/muxify/config.yaml').write_text('chat_view:\n  open_agents: true\n')
        cls.transcript = cls.transcript_copy(FIXTURE, 'small')
        cls.agent = s.tmux('new-session', '-d', '-P', '-F', '#{pane_id}', '-s', 'chat', '-x', '160', '-y', '40', 'sleep 600')
        cls.window = s.tmux('display-message', '-p', '-t', cls.agent, '#{window_id}')
        cls.shell = s.tmux('split-window', '-d', '-P', '-F', '#{pane_id}', '-t', cls.agent, '/bin/sh')
        cls.mark_agent(cls.agent, cls.transcript)

        # An Agent Pane whose program records what the input sends, in a Session of its own.
        cls.sent = s.root/'sent.input'
        ready = s.root/'sent.ready'
        cls.send_agent = s.tmux('new-session', '-d', '-P', '-F', '#{pane_id}', '-s', 'chat-send', '-x', '160', '-y', '40',
                                pane_recorder.start(s.root, cls.sent, ready))
        wait(ready.exists, 'the Pane recorder did not start')
        cls.send_window = s.tmux('display-message', '-p', '-t', cls.send_agent, '#{window_id}')
        cls.send_transcript = cls.transcript_copy(FIXTURE, 'send')
        cls.mark_agent(cls.send_agent, cls.send_transcript)

        s.launch(['-sidebarVisible', 'YES', '-sessionsVisible', 'YES'])
        wait(lambda: '0' in s.tmux('list-clients', '-F', '#{client_control_mode}').split(), 'the app attached no tmux client')

    @classmethod
    def transcript_copy(cls, source, name):
        """The Transcript as Claude Code names it, `<conversation>.jsonl`, in a folder of the sandbox."""
        folder = cls.s.root/'transcripts'/name
        folder.mkdir(parents=True)
        target = folder/(CONVERSATION + '.jsonl')
        target.write_bytes(source.read_bytes())
        return target

    @classmethod
    def mark_agent(cls, pane, transcript):
        for option, value in [('@muxify_agent', 'claude'), ('@muxify_agent_status', 'working'),
                              ('@muxify_agent_conversation', CONVERSATION), ('@muxify_agent_transcript', str(transcript))]:
            cls.s.tmux('set-option', '-p', '-t', pane, option, value)

    def setUp(self):
        # Each check starts with the Agent Pane active, in the view that the app opens it in.
        self.s.tmux('select-pane', '-t', self.agent)
        self.s.show(self.window)
        self.show_chat_view(self.agent)

    def show_chat_view(self, pane):
        """Leaves the Pane in its Chat View, whatever the app kept for it."""
        self.s.tmux('select-pane', '-t', pane)
        rs = self.s.wait_rows(lambda rs: self.s.has(ICON, rs), 'the Header has no Chat View icon for %s' % pane)
        if self.s.row(ICON, rs).get('accessibilityValue') != 'on':
            self.s.act('press', ICON)
        self.s.wait_rows(lambda rs: self.s.has('chat-view', rs), 'the Chat View did not show for %s' % pane)

    def rows_with_text(self, text, rs=None):
        return [r for r in (rs if rs is not None else self.s.rows())
                if r.get('accessibilityIdentifier', '').startswith('chat-row-') and text in r.get('accessibilityLabel', '')]

    @e2e('seam:conversation')
    def test_the_chat_view_reads_the_conversation_as_it_grows_and_its_input_reaches_the_agents_pane(self):
        """Each row shows the Pane it needs and its clean-ups run when it ends, so no row depends on another row or
        check."""
        for row in [self.the_chat_view_reads_the_transcript_and_the_entries_appended_to_it,
                    self.an_agents_pane_opens_in_the_chat_view_as_its_program_starts_and_shows_the_entries_when_it_reports,
                    self.text_sent_from_the_input_reaches_the_agents_pane_as_one_paste_and_one_enter]:
            with self.subTest(row.__name__):
                try:
                    row()
                finally:
                    self.doCleanups()

    def append_user_entry(self, transcript, text):
        """A user record in the shape of the fixture's own, as Claude Code appends it."""
        record = next(json.loads(line) for line in FIXTURE.read_text().splitlines() if '"type":"user"' in line)
        record.update(uuid=str(uuid.uuid4()), timestamp=time.strftime('%Y-%m-%dT%H:%M:%S.000Z', time.gmtime()),
                      message=dict(role='user', content=text))
        with transcript.open('a') as file:
            file.write(json.dumps(record) + '\n')

    def the_chat_view_reads_the_transcript_and_the_entries_appended_to_it(self):
        self.s.show(self.window)
        self.show_chat_view(self.agent)
        self.s.wait_rows(lambda rs: self.rows_with_text(FIRST_USER_TEXT, rs), 'no row shows the first user Entry')
        text = 'an Entry that the Agent appends %s' % uuid.uuid4().hex[:8]
        self.append_user_entry(self.transcript, text)
        self.s.wait_rows(lambda rs: self.rows_with_text(text, rs), 'no row shows the Entry appended to the Transcript')

    def an_agents_pane_opens_in_the_chat_view_as_its_program_starts_and_shows_the_entries_when_it_reports(self):
        # `ps` shows `<dir>/claude 600`, which is the command line of an interactive Claude Code, and no Extension reports.
        program = self.s.root/'bin/claude'
        program.parent.mkdir()
        program.symlink_to('/bin/sleep')
        pane = self.s.tmux('new-session', '-d', '-P', '-F', '#{pane_id}', '-s', 'chat-start', '-x', '160', '-y', '40',
                           '%s 600' % program)
        self.addCleanup(self.s.tmux_ok, 'kill-session', '-t', 'chat-start')
        self.s.show(self.s.tmux('display-message', '-p', '-t', pane, '#{window_id}'))
        self.show_chat_view(pane)
        rs = self.s.wait_rows(lambda rs: 'Starting Claude Code' in self.shown_text('chat-empty', rs),
                              lambda: 'the Chat View of the starting Agent says %r' % self.s.row('chat-empty'))
        self.assertIn('Agent is starting', self.shown_text('chat-send-blocked', rs))

        self.mark_agent(pane, self.transcript_copy(FIXTURE, 'start'))
        self.s.wait_rows(lambda rs: self.rows_with_text(FIRST_USER_TEXT, rs), 'no row shows the first user Entry of the Agent that reported')
        self.assertFalse(self.s.has('chat-empty'), 'the starting text stays after the Agent reported')

    def text_sent_from_the_input_reaches_the_agents_pane_as_one_paste_and_one_enter(self):
        self.show_send_pane()
        text = 'first line %s\nsecond line' % uuid.uuid4().hex[:8]
        self.s.act('set', 'chat-input', text)
        self.s.press_when_enabled('chat-send')
        expected = b'\x1b[200~' + text.encode() + b'\x1b[201~\r'
        wait(lambda: self.sent.read_bytes() == expected, lambda: 'the Pane got %r, not %r' % (self.sent.read_bytes(), expected),
             seconds=10)
        self.s.wait_rows(lambda rs: self.input_text(rs) == '', 'the input kept the text that reached the Pane')
        # absence: a second Enter must not reach the Pane in this second.
        time.sleep(scaled(1))
        self.assertEqual(self.sent.read_bytes(), expected, 'more than one paste and one Enter reached the Pane')

    def shown_text(self, identifier, rs):
        row = self.s.row(identifier, rs)
        return str(row.get('accessibilityValue') or row.get('accessibilityLabel') or row.get('accessibilityTitle') or '')

    def input_text(self, rs=None):
        return (self.s.row('chat-input', rs if rs is not None else self.s.rows()) or {}).get('accessibilityValue', '')

    def responders(self):
        return self.s.driver('responder')['responders']

    def show_send_pane(self):
        """The recorder's Agent Pane in its Chat View, with an empty input, Focus on the list and nothing recorded."""
        self.s.show(self.send_window)
        self.show_chat_view(self.send_agent)
        self.s.act('set', 'chat-input', '')
        if 'ChatInputTextView' in self.responders():
            self.s.act('type', text='\x1b')
        wait(lambda: 'ChatListContainer' in self.responders(), lambda: 'the list does not have Focus: %s' % self.responders())
        self.sent.write_bytes(b'')

    def pending_rows(self, rs=None):
        return [r for r in (rs if rs is not None else self.s.rows())
                if r.get('accessibilityIdentifier', '').startswith('chat-pending-')]

    @e2e('focus:chat-input')
    def test_a_key_typed_on_the_list_goes_into_the_input_not_the_terminal(self):
        self.show_send_pane()
        self.s.act('type', text='ok')
        wait(lambda: 'ChatInputTextView' in self.responders(), lambda: 'the input did not take Focus: %s' % self.responders())
        self.s.wait_rows(lambda rs: self.input_text(rs) == 'ok', lambda: 'the input has %r, not the typed keys' % self.input_text())
        # absence: the keys do not reach the terminal, also later.
        time.sleep(scaled(1))
        self.assertEqual(self.sent.read_bytes(), b'', 'a key typed on the list reached the Pane')
        self.assertTrue(self.s.has('chat-view'), 'a typed key switched the Pane to the Terminal View')

        self.a_shell_beside_the_chat_view_takes_its_own_keys()

    def chat_view_frame(self, rs=None):
        """(x, y, width, height) of the Chat View, in screen points."""
        row = self.s.row('chat-view', rs if rs is not None else self.s.rows())
        return tuple(map(float, re.findall(r'-?[\d.]+', row['accessibilityFrame']))) if row else (0, 0, 0, 0)

    def a_shell_beside_the_chat_view_takes_its_own_keys(self):
        """tmux's `mouse` is off here, so the click on the shell selects its Pane only because the app does it."""
        _, _, whole, _ = self.chat_view_frame()
        typed, ready = self.s.root/'shell.input', self.s.root/'shell.ready'
        shell = self.s.tmux('split-window', '-d', '-h', '-P', '-F', '#{pane_id}', '-t', self.send_agent,
                            pane_recorder.start(self.s.root, typed, ready))
        self.addCleanup(self.s.tmux_ok, 'kill-pane', '-t', shell)
        wait(ready.exists, 'the recorder of the shell Pane did not start')
        self.s.wait_rows(lambda rs: 0 < self.chat_view_frame(rs)[2] < whole * 0.7,
                         lambda: 'the Chat View did not keep to its own Pane: %r of %r' % (self.chat_view_frame(), whole))
        x, y, width, height = self.chat_view_frame()
        typed.write_bytes(b'')
        self.s.act('click', at=[x + width * 1.5, y + height / 2])
        wait(lambda: self.s.tmux('display-message', '-p', '-t', shell, '#{pane_active}') == '1', 'the click did not select the shell Pane')
        wait(lambda: not {'ChatInputTextView', 'ChatListContainer'} & set(self.responders()),
             lambda: 'the Chat View kept Focus: %s' % self.responders())
        self.s.act('type', text='ls')
        wait(lambda: typed.read_bytes() == b'ls', lambda: 'the shell Pane got %r' % typed.read_bytes())
        self.assertEqual(self.sent.read_bytes(), b'', 'a key for the shell reached the Agent')
        self.assertTrue(self.s.has('chat-view'), 'the Chat View went when its Pane stopped being active')


if __name__ == '__main__':
    unittest.main()
