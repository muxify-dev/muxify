"""An Agent that brings its own Chat Adapter in the Chat View (ADR 0120, 0121): a Pane whose `@muxify_agent` names an Agent and
whose `@muxify_agent_adapter` names its Adapter shows that Adapter's Entries, and the input's text goes to the Adapter as a Say, not
as a paste, and the Entry that the Adapter makes of it takes the pending message's place.

The fixture is one Pane, `sleep 600`, with the options of an Agent named `fakeagent` and a conversation id. No Agent CLI
runs: the Adapter is `fake_adapter.py` of the Core tests' fixtures, which keeps 3 Entries, takes `say`, and logs each request
line that it gets to a file of the sandbox.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.chat_view_adapter
"""

import json
import pathlib
import sys
import unittest
import uuid

from scripts.verify.sandbox import Sandbox, wait

REPO = pathlib.Path(__file__).resolve().parents[3]
ADAPTER = REPO/'Packages/MuxifyCore/Tests/MuxifyCoreTests/Fixtures/ChatAdapter/fake_adapter.py'
CONVERSATION = 'fake-conversation-1'
ICON = 'toggle-chat-view'


class ChatViewAdapter(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = s = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(s.teardown)
        cls.requests = s.root/'adapter-requests.log'
        state = s.root/'adapter-state'
        state.mkdir()
        adapter = [sys.executable, '-I', str(ADAPTER), '--state', str(state), '--log', str(cls.requests)]
        (s.root/'config/muxify/config.yaml').write_text(
            'chat_view:\n  open_agents: true\nagents:\n  fakeagent:\n    name: Fake Agent\n')
        cls.agent = s.tmux('new-session', '-d', '-P', '-F', '#{pane_id}', '-s', 'adapter', '-x', '160', '-y', '40', 'sleep 600')
        cls.window = s.tmux('display-message', '-p', '-t', cls.agent, '#{window_id}')
        for option, value in [('@muxify_agent', 'fakeagent'), ('@muxify_agent_status', 'working'),
                              ('@muxify_agent_conversation', CONVERSATION), ('@muxify_agent_adapter', json.dumps(adapter))]:
            s.tmux('set-option', '-p', '-t', cls.agent, option, value)
        s.launch(['-sidebarVisible', 'YES', '-sessionsVisible', 'YES'])
        wait(lambda: '0' in s.tmux('list-clients', '-F', '#{client_control_mode}').split(), 'the app attached no tmux client')

    def rows_with_text(self, text, rs=None):
        return [r for r in (rs if rs is not None else self.s.rows())
                if r.get('accessibilityIdentifier', '').startswith('chat-row-') and text in r.get('accessibilityLabel', '')]

    def pending_rows(self, rs=None):
        return [r for r in (rs if rs is not None else self.s.rows())
                if r.get('accessibilityIdentifier', '').startswith('chat-pending-')]

    def show_chat_view(self):
        self.s.tmux('select-pane', '-t', self.agent)
        self.s.show(self.window)
        rs = self.s.wait_rows(lambda rs: self.s.has(ICON, rs), 'the Header has no Chat View icon for the fake Agent')
        if self.s.row(ICON, rs).get('accessibilityValue') != 'on':
            self.s.act('press', ICON)
        self.s.wait_rows(lambda rs: self.s.has('chat-view', rs), 'the Chat View did not show for the fake Agent')

    def test_the_adapters_entries_show_and_a_say_replaces_the_pending_message(self):
        self.show_chat_view()
        self.s.wait_rows(lambda rs: all(self.rows_with_text('entry %d' % i, rs) for i in range(3)),
                         lambda: 'the Adapter\'s 3 Entries did not show: %s' % [r.get('accessibilityLabel') for r in self.s.rows()
                                                                              if r.get('accessibilityIdentifier', '').startswith('chat-row-')])
        text = 'say %s' % uuid.uuid4().hex[:8]
        self.s.act('set', 'chat-input', text)
        self.s.press_when_enabled('chat-send')
        # The Adapter got the text as a `say` request, which is no paste into the Pane.
        wait(lambda: any(json.loads(line).get('say', {}).get('text') == text for line in self.requests.read_text().splitlines()),
             lambda: 'the Adapter got no say: %s' % self.requests.read_text())
        self.s.wait_rows(lambda rs: self.rows_with_text(text, rs) and not self.pending_rows(rs),
                         lambda: 'the Entry of the Say did not take the pending message: %s' % self.pending_rows(), seconds=10)
        self.assertEqual(len(self.rows_with_text(text)), 1, 'the message shows more than once')
        self.s.wait_rows(lambda rs: (self.s.row('chat-input', rs) or {}).get('accessibilityValue', '') == '', 'the input kept the text')
        self.assertNotIn(text, self.s.tmux('capture-pane', '-p', '-t', self.agent), 'the text was pasted into the Pane')


if __name__ == '__main__':
    unittest.main()
