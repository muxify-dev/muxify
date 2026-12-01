"""The Chat View: an Agent Pane opens in a list of its conversation in the Terminal's place, a Header icon, a keybind and
the View menu switch the Pane to the Terminal View and back, the app keeps the switch for each Pane, and a Pane that runs
a shell has only its Terminal View (ADR 0111). The input under the list sends the user's text to the Agent as a paste
into its Pane, then Enter, and takes the keys typed on the list. The sent text shows at once as a pending row at the end
of the chat, until the user Entry of its turn comes.

The fixture is one tmux Window with two Panes: `sleep 600`, which carries the options of a Claude Code Agent and a copy of
the Claude Code fixture as its Transcript, and a shell. A second Session holds a Pane with an 11 MB Transcript, for the
perf checks. A third Session's Agent Pane runs the Pane recorder, which records what the input sends. No Agent CLI runs: the Agent's options and its Transcript are files and tmux options of the sandbox.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.chat_view
"""

import json
import pathlib
import subprocess
import sys
import time
import unittest
import uuid

from scripts.verify import pane_recorder
from scripts.verify.sandbox import Sandbox, wait

REPO = pathlib.Path(__file__).resolve().parents[3]
FIXTURES = REPO/'Packages/MuxifyCore/Tests/MuxifyCoreTests/Fixtures'
FIXTURE = FIXTURES/'claude-2.1.332.jsonl'
# The Claude Code session that the fixture records: its Transcript is named for it.
CONVERSATION = '6556aa6c-7edd-4a18-9ec2-72926dd97a52'
# The text of the fixture's first user Entry, which its scrubber wrote.
FIRST_USER_TEXT = 'scrubbed 25'
ICON = 'toggle-chat-view'
# Where the check keeps its picture of the Chat View with its input, in the checkout's build folder.
SHOTS = REPO/'build/verify/chat_view'


class ChatView(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = s = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(s.teardown)
        (s.root/'config/muxify/config.yaml').write_text('diagnostics:\n  enabled: true\nchat_view:\n  open_agents: true\n')
        cls.logs = s.root/'logs'
        cls.transcript = cls.transcript_copy(FIXTURE, 'small')
        cls.agent = s.tmux('new-session', '-d', '-P', '-F', '#{pane_id}', '-s', 'chat', '-x', '160', '-y', '40', 'sleep 600')
        cls.window = s.tmux('display-message', '-p', '-t', cls.agent, '#{window_id}')
        cls.shell = s.tmux('split-window', '-d', '-P', '-F', '#{pane_id}', '-t', cls.agent, '/bin/sh')
        cls.mark_agent(cls.agent, cls.transcript)

        # An 11 MB Transcript, which the 3 and 4 perf checks open, in a Session of its own.
        big = s.root/'big-claude.jsonl'
        subprocess.run([sys.executable, '-I', str(REPO/'scripts/make-big-transcript.py'), str(FIXTURE), str(big), '11'],
                       check=True, capture_output=True)
        cls.big_transcript = cls.transcript_copy(big, 'big')
        cls.big_agent = s.tmux('new-session', '-d', '-P', '-F', '#{pane_id}', '-s', 'chat-big', '-x', '160', '-y', '40', 'sleep 600')
        cls.big_window = s.tmux('display-message', '-p', '-t', cls.big_agent, '#{window_id}')
        cls.mark_agent(cls.big_agent, cls.big_transcript)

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

    def test_agent_pane_opens_in_the_chat_view(self):
        rs = self.s.wait_rows(lambda rs: self.rows_with_text(FIRST_USER_TEXT, rs), 'no row shows the first user Entry')
        self.assertTrue(self.s.has('chat-view', rs), 'the dump has no Chat View')
        self.assertEqual(self.s.row(ICON, rs).get('accessibilityValue'), 'on', 'the Header icon does not say the Chat View shows')
        wait(lambda: 'ChatListContainer' in self.s.driver('responder')['responders'],
             lambda: 'the Chat View does not have Focus: %s' % self.s.driver('responder')['responders'])

    def test_header_icon_switches_to_the_terminal_view_and_the_pane_keeps_it(self):
        self.s.act('press', ICON)
        rs = self.s.wait_rows(lambda rs: not self.s.has('chat-view', rs), 'the Header icon did not switch to the Terminal View')
        self.assertEqual(self.s.row(ICON, rs).get('accessibilityValue'), 'off')
        wait(lambda: 'TerminalSurfaceView' in self.s.driver('responder')['responders'],
             lambda: 'the Terminal does not have Focus: %s' % self.s.driver('responder')['responders'])
        # The shell Pane, then the Agent Pane again: the Pane is still in the Terminal View.
        self.s.tmux('select-pane', '-t', self.shell)
        self.s.wait_rows(lambda rs: not self.s.has(ICON, rs), 'the Header icon stays for the shell Pane')
        self.s.tmux('select-pane', '-t', self.agent)
        rs = self.s.wait_rows(lambda rs: self.s.has(ICON, rs), 'the Header icon is missing for the Agent Pane')
        # The app reads tmux once a second: give it time to put the Chat View back, which it must not.
        time.sleep(2)
        rs = self.s.rows()
        self.assertFalse(self.s.has('chat-view', rs), 'the Agent Pane went back to the Chat View after another Pane was active')
        self.assertEqual(self.s.row(ICON, rs).get('accessibilityValue'), 'off')
        self.assertTrue(self.s.has('terminal-panel', rs), 'the Terminal is not in the dump')

    def test_keybind_and_view_menu_switch_the_pane_and_say_what_they_switch_to(self):
        self.assertEqual(self.menu_title(), 'Show Terminal View')
        self.assertTrue(self.s.keybind('toggle_chat_view'), 'the keybind did not act')
        self.s.wait_rows(lambda rs: not self.s.has('chat-view', rs), 'the keybind did not switch to the Terminal View')
        wait(lambda: self.menu_title() == 'Show Chat View', lambda: 'the View menu says %r' % self.menu_title())
        self.s.press_menu_item('Show Chat View')
        self.s.wait_rows(lambda rs: self.s.has('chat-view', rs), 'the View menu did not switch back to the Chat View')

    def menu_title(self):
        view = next(m for m in self.s.act('menus')['menus'] if m.get('title') == 'View')
        return next((i['title'] for i in view['items'] if i.get('title') in ('Show Chat View', 'Show Terminal View')), None)

    def test_new_entry_shows_without_a_switch(self):
        text = 'appended by the check %s' % uuid.uuid4().hex[:8]
        # A user record in the shape of the fixture's own.
        records = [json.loads(line) for line in self.transcript.read_text().splitlines() if line.strip()]
        record = next(r for r in records if r.get('type') == 'user' and not r.get('isSidechain') and 'message' in r)
        record.update(uuid=str(uuid.uuid4()), timestamp=time.strftime('%Y-%m-%dT%H:%M:%S.000Z', time.gmtime()),
                      message=dict(role='user', content=text))
        with self.transcript.open('a') as file:
            file.write(json.dumps(record) + '\n')
        started = time.monotonic()
        self.s.wait_rows(lambda rs: self.rows_with_text(text, rs), 'the appended Entry did not show within 5 s', seconds=5)
        self.assertLess(time.monotonic() - started, 5)

    def test_with_the_setting_off_an_agent_pane_opens_in_the_terminal_view_and_the_switch_still_works(self):
        config = self.s.root/'config/muxify/config.yaml'
        original = config.read_text()
        config.write_text('diagnostics:\n  enabled: true\nchat_view:\n  open_agents: false\n')
        # A Pane that the app has no choice for, so it opens in the view that the setting names.
        pane = self.s.tmux('new-session', '-d', '-P', '-F', '#{pane_id}', '-s', 'chat-off', '-x', '160', '-y', '40', 'sleep 600')
        window = self.s.tmux('display-message', '-p', '-t', pane, '#{window_id}')
        self.addCleanup(lambda: (self.s.tmux('kill-session', '-t', 'chat-off'), config.write_text(original)))
        self.mark_agent(pane, self.transcript_copy(FIXTURE, 'off'))
        self.s.tmux('select-pane', '-t', pane)
        self.s.show(window)
        rs = self.s.wait_rows(lambda rs: self.s.has(ICON, rs), 'the Header has no Chat View icon with the setting off')
        # The app reads tmux once a second: give it time to open a Chat View, which it must not.
        time.sleep(2)
        rs = self.s.rows()
        self.assertFalse(self.s.has('chat-view', rs), 'the Agent Pane opened in the Chat View with the setting off')
        self.assertTrue(self.s.has('terminal-panel', rs), 'the Terminal is not in the dump')
        self.assertEqual(self.s.row(ICON, rs).get('accessibilityValue'), 'off')
        self.assertEqual(self.menu_title(), 'Show Chat View', 'the View menu does not offer the Chat View')
        self.assertTrue(self.s.keybind('toggle_chat_view'), 'the keybind did not act')
        rs = self.s.wait_rows(lambda rs: self.s.has('chat-view', rs), 'the keybind did not switch to the Chat View')
        self.assertEqual(self.s.row(ICON, rs).get('accessibilityValue'), 'on')
        self.s.act('press', ICON)
        self.s.wait_rows(lambda rs: not self.s.has('chat-view', rs), 'the Header icon did not switch back to the Terminal View')

    def test_shell_pane_has_no_chat_view(self):
        self.s.tmux('select-pane', '-t', self.shell)
        self.s.wait_rows(lambda rs: not self.s.has(ICON, rs), 'the Header icon shows for the shell Pane')
        self.assertFalse(self.s.has('chat-view'), 'the shell Pane shows a Chat View')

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

    def test_text_sent_from_the_input_reaches_the_agents_pane_as_one_paste_and_one_enter(self):
        self.show_send_pane()
        text = 'first line %s\nsecond line' % uuid.uuid4().hex[:8]
        self.s.act('set', 'chat-input', text)
        SHOTS.mkdir(parents=True, exist_ok=True)
        self.s.act('snapshot', 'chat-view', str(SHOTS/'chat-view-input.png'))
        self.s.act('press', 'chat-send')
        expected = b'\x1b[200~' + text.encode() + b'\x1b[201~\r'
        wait(lambda: self.sent.read_bytes() == expected, lambda: 'the Pane got %r, not %r' % (self.sent.read_bytes(), expected),
             seconds=10)
        self.s.wait_rows(lambda rs: self.input_text(rs) == '', 'the input kept the text that reached the Pane')
        # Give a second Enter time to come, which must not.
        time.sleep(1)
        self.assertEqual(self.sent.read_bytes(), expected, 'more than one paste and one Enter reached the Pane')

    def pending_rows(self, rs=None):
        return [r for r in (rs if rs is not None else self.s.rows())
                if r.get('accessibilityIdentifier', '').startswith('chat-pending-')]

    def test_a_sent_message_shows_at_once_and_its_queued_entry_replaces_it(self):
        self.show_send_pane()
        before = len(self.pending_rows())
        text = 'pending %s' % uuid.uuid4().hex[:8]
        self.s.act('set', 'chat-input', text)
        self.s.act('press', 'chat-send')
        rs = self.s.wait_rows(lambda rs: any(text in r.get('accessibilityLabel', '') and 'Sent · waiting for Claude Code'
                                             in r.get('accessibilityLabel', '') for r in self.pending_rows(rs)),
                              lambda: 'no pending row says that the message was sent: %s' % self.pending_rows())
        self.assertFalse(self.rows_with_text(text, rs), 'the message showed as an Entry before the Transcript had it')
        SHOTS.mkdir(parents=True, exist_ok=True)
        self.s.act('snapshot', 'chat-view', str(SHOTS/'chat-view-pending.png'))
        # Claude Code writes a prompt that it took from its queue during a turn as this attachment, not as a user record.
        record = dict(type='attachment', isSidechain=False, uuid=str(uuid.uuid4()), sessionId=CONVERSATION,
                      timestamp=time.strftime('%Y-%m-%dT%H:%M:%S.000Z', time.gmtime()),
                      attachment=dict(type='queued_command', prompt=text, commandMode='prompt', origin=dict(kind='human')))
        with self.send_transcript.open('a') as file:
            file.write(json.dumps(record) + '\n')
        self.s.wait_rows(lambda rs: self.rows_with_text(text, rs) and len(self.pending_rows(rs)) == before,
                         lambda: 'the queued Entry did not take a pending row: %s' % self.pending_rows(), seconds=5)

    def test_a_key_typed_on_the_list_goes_into_the_input_not_the_terminal(self):
        self.show_send_pane()
        self.s.act('type', text='ok')
        wait(lambda: 'ChatInputTextView' in self.responders(), lambda: 'the input did not take Focus: %s' % self.responders())
        self.s.wait_rows(lambda rs: self.input_text(rs) == 'ok', lambda: 'the input has %r, not the typed keys' % self.input_text())
        # The keys must not reach the terminal, also later.
        time.sleep(1)
        self.assertEqual(self.sent.read_bytes(), b'', 'a key typed on the list reached the Pane')
        self.assertTrue(self.s.has('chat-view'), 'a typed key switched the Pane to the Terminal View')

    def test_send_is_off_while_the_agent_is_blocked_and_the_text_stays(self):
        self.show_send_pane()
        self.s.tmux('set-option', '-p', '-t', self.send_agent, '@muxify_agent_status', 'blocked')
        try:
            rs = self.s.wait_rows(lambda rs: self.s.has('chat-send-blocked', rs), 'the input does not say that Send is off')
            note = self.s.row('chat-send-blocked', rs)
            self.assertIn('Answer the Approval first', note.get('accessibilityLabel', '') + note.get('accessibilityValue', ''))
            self.s.act('set', 'chat-input', 'not now')
            self.s.driver('press', 'chat-send')
            time.sleep(2)
            self.assertEqual(self.sent.read_bytes(), b'', 'Send sent while the Agent was blocked')
            self.assertEqual(self.input_text(), 'not now', 'the input lost the text it could not send')
        finally:
            self.s.tmux('set-option', '-p', '-t', self.send_agent, '@muxify_agent_status', 'working')
        self.s.wait_rows(lambda rs: not self.s.has('chat-send-blocked', rs), 'Send stayed off after the Agent went on working')

    def last_row(self, rs):
        indexes = [int(r['accessibilityIdentifier'].rsplit('-', 1)[1]) for r in rs
                   if r.get('accessibilityIdentifier', '').startswith('chat-row-')]
        return 'chat-row-%d' % max(indexes) if indexes else None

    def test_an_11_mb_transcript_draws_its_last_row_within_500_ms_of_the_switch_and_freezes_nothing(self):
        # Metric: the time from the switch to the drawn last row. Probe: press the Header icon and poll the dump for the
        # last row, the first frame of which the press's watch also reads. The driver answers within about 30 ms.
        opened = time.monotonic()
        self.s.show(self.big_window)
        rs = self.s.wait_rows(lambda rs: self.s.has('chat-view', rs) and self.last_row(rs), 'the big Transcript did not open', seconds=30)
        last = self.last_row(rs)
        # Not asserted: the first open of the Pane reads the file, which a switch later finds already read.
        print('chat_view: the first open of the 11 MB Transcript drew %s %.0f ms after the Window was asked for'
              % (last, (time.monotonic() - opened) * 1000), file=sys.stderr)
        self.s.act('press', ICON)
        self.s.wait_rows(lambda rs: not self.s.has('chat-view', rs), 'the Header icon did not switch to the Terminal View')
        log = ''.join(p.read_text(errors='replace') for p in sorted(self.logs.glob('muxify-*.log')))
        started = time.monotonic()
        pressed = self.s.act('press', ICON, watch=[last], watch_seconds=.05)
        wait(lambda: self.s.has(last), 'the last row %s did not draw' % last, seconds=10, step=.005)
        elapsed = time.monotonic() - started
        print('chat_view: the 11 MB Transcript drew %s %.0f ms after the switch' % (last, elapsed * 1000), file=sys.stderr)
        self.assertLess(elapsed, .5, 'the last row drew %.0f ms after the switch' % (elapsed * 1000))
        self.assertTrue(pressed['frames'].get(last) or self.s.has(last), 'the last row has no frame')
        after = ''.join(p.read_text(errors='replace') for p in sorted(self.logs.glob('muxify-*.log')))[len(log):]
        self.assertNotIn('freeze:', after, 'the main thread froze while the Chat View opened:\n' + after)


if __name__ == '__main__':
    unittest.main()
