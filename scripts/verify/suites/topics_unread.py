"""Topic Unread persists without Agents. Palette actions use the existing background driver."""

import json
import os
from pathlib import Path
import subprocess
import time
import unittest
import uuid

from scripts.verify.sandbox import wait, e2e
from scripts.verify.suites.chat_view_approvals import ALLOW, CLI_FOLDER, CONVERSATION, FIXTURE, ICON, finish, payload, start_hook
from scripts.verify.topics_sidebar import TopicsSidebar

# The Claude Code Extension's status hook, which reports the Agent's Status on its Pane.
STATUS_HOOK = Path(__file__).resolve().parents[3]/'extensions/claude/muxify-status.sh'


class TopicsUnread(TopicsSidebar):
    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        cls.config_text += '''command_palettes:
  - name: Commands
    keybinding: cmd+shift+p
    sources: [commands]
  - name: Read targets
    keybinding: cmd+p
    sources: [topics, sessions, windows, agents]
notifications:
  manual_read: true
'''
        cls.config.write_text(cls.config_text)
        cls.s.press_menu_item('Reload Config')

    def read_automatically(self):
        """Sets manual_read: false for this check only."""
        self.config.write_text(self.config_text.replace('manual_read: true', 'manual_read: false'))
        self.s.press_menu_item('Reload Config')
        self.addCleanup(self.s.press_menu_item, 'Reload Config')
        self.addCleanup(self.config.write_text, self.config_text)

    def search(self, palette, query, key):
        self.s.open_palette(palette, query)
        return self.s.wait_rows(lambda rs: self.s.has(key, rs), 'No row ' + key)

    def mark_row(self, topic, action):
        key = 'palette-row-topic-' + topic
        self.search('Read targets', topic, key)
        wait(lambda: self.s.driver('action', key, action)['pressed'], 'Action unavailable ' + action)

    def assert_unread(self, topic, unread):
        wait(lambda: self.records().get(topic, {}).get('unread', False) == unread, 'Topic mark did not persist')
        self.assertEqual(self.records()[topic].get('unread', False), unread)

    def write_empty_topic(self, topic, **fields):
        self.write_topic(topic, topic, **fields)

    def enter_empty(self, topic):
        self.enter(topic)
        self.s.wait_rows(lambda rs: topic in self.describe('empty-topic-title', rs), 'Empty Topic view did not appear')

    def enter(self, topic):
        self.find('topic-' + topic)
        self.s.act('action', 'topic-' + topic, 'Go to Topic')

    @e2e('journey:agent-loop')
    def test_an_agent_works_its_topic_gets_a_mark_the_chat_view_shows_it_and_the_user_approves(self):
        topic = 'agent-loop'
        self.write_topic(topic, topic)
        sid = self.new_session(topic, self.beta, command='sleep 600', topic=topic)
        window, pane = self.s.tmux('display-message', '-p', '-t', sid, '#{window_id} #{pane_id}').split()
        transcript = self.s.root/'transcripts'/topic/(CONVERSATION + '.jsonl')
        transcript.parent.mkdir(parents=True, exist_ok=True)
        transcript.write_bytes(FIXTURE.read_bytes())
        socket = self.s.tmux('display-message', '-p', '#{socket_path}')
        status_env = dict(self.s.env, TMUX='%s,1,0' % socket, TMUX_PANE=pane)
        def status(event):
            """Runs the Extension's status hook in the Agent's Pane, as Claude Code runs it for the event."""
            body = dict(session_id=CONVERSATION, transcript_path=str(transcript), hook_event_name=event)
            subprocess.run(['/bin/sh', str(STATUS_HOOK)], input=json.dumps(body).encode(), env=status_env, check=True, timeout=10)
        card = 'topic-' + topic

        # The Agent works while the user is in another Topic.
        status('UserPromptSubmit')
        self.find(card)
        self.s.wait_rows(lambda rs: 'working' in self.describe(card, rs), 'the Topic card does not show the working Agent')

        # Its turn ends: the Agent gets the Unread mark, and its Topic card the mark of the done Agent.
        status('Stop')
        wait(lambda: self.s.tmux('show-options', '-pqv', '-t', pane, '@muxify_agent_unread') == '1',
             'the done Agent did not get the Unread mark')
        # A done Agent shows its mark on the card only while it is unread.
        self.s.wait_rows(lambda rs: 'done' in self.describe(card, rs),
                         lambda: 'the Topic card shows no mark: ' + self.describe(card, self.s.rows()))

        # The user goes to the Topic, and the Chat View shows the conversation.
        self.enter(topic)
        self.s.wait_shown(window)
        rs = self.s.wait_rows(lambda rs: self.s.has(ICON, rs), 'the Header has no Chat View icon for the Agent')
        if self.s.row(ICON, rs).get('accessibilityValue') != 'on':
            self.s.act('press', ICON)
        self.s.wait_rows(lambda rs: self.s.has('chat-view', rs) and self.s.has('chat-status', rs), 'the Chat View did not show')
        watching = self.s.root/'run/watching'
        wait(lambda: watching.exists() and any(name.startswith(CONVERSATION + '.') for name in os.listdir(watching)),
             'the Chat View holds no presence file of the conversation')

        # The Agent asks for an Approval, and the user allows it on the card.
        status('PermissionRequest')
        command = 'touch %s' % (self.s.root/('x-' + uuid.uuid4().hex[:8]))
        hook_env = dict(self.s.env, PATH=str(CLI_FOLDER) + os.pathsep + self.s.env.get('PATH', ''))
        hook_env.pop('TMUX', None)
        hook_env.pop('TMUX_PANE', None)
        process = start_hook(hook_env, payload(command, transcript, self.s.root))
        self.addCleanup(lambda: process.poll() is None and (process.kill(), process.wait()))
        self.s.wait_rows(lambda rs: self.s.has('approval-option-allow', rs), 'the Approval did not show as a card', seconds=10)
        self.s.act('press', 'approval-option-allow')
        output, _ = finish(process, 5)
        self.assertEqual(output, ALLOW)
        self.s.wait_rows(lambda rs: not self.s.has('approval-card', rs), 'the card stayed after its answer', seconds=5)

        # Manual Read keeps the mark until the user reads it with its shortcut.
        self.assertEqual(self.s.tmux('show-options', '-pqv', '-t', pane, '@muxify_agent_unread'), '1',
                         'the visit read the Agent with Manual Read on')
        self.press_shortcut('⇧⌘R')
        wait(lambda: self.s.tmux('show-options', '-pqv', '-t', pane, '@muxify_agent_unread') == '',
             'Mark Read did not read the Agent')
        self.s.wait_rows(lambda rs: self.s.has(card, rs) and 'done' not in self.describe(card, rs),
                         lambda: 'the read Agent kept its mark: ' + self.describe(card, self.s.rows()))

        # A Topic mark from the Read targets palette stays after its Agent exits, until the user reads it.
        self.mark_row(topic, 'Mark Unread')
        self.assert_unread(topic, True)
        self.end_session(sid)
        self.s.wait_rows(lambda rs: not self.s.has('agent-' + pane, rs), 'the Agent did not leave')
        self.s.wait_rows(lambda rs: 'unread' in self.describe(card, rs), 'the Topic lost its Unread mark with its Agent')
        self.assert_unread(topic, True)
        self.mark_row(topic, 'Mark Read')
        self.assert_unread(topic, False)

    def test_hidden_agent_rows_keep_a_summary_line_until_shown(self):
        topic = 'notification-overflow'
        self.write_topic(topic, topic)
        sid, first, pane = self.agent_session(topic, topic=topic, status='done', unread=True)
        for _ in range(5):
            self.s.tmux('new-window', '-d', '-t', sid + ':', '/bin/zsh -f')
        last, blocked = self.s.tmux('new-window', '-d', '-P', '-F', '#{window_id} #{pane_id}',
                                   '-t', sid + ':', 'sleep 600').split()
        for key, value in [('agent', 'claude'), ('agent_status', 'blocked')]:
            self.s.tmux('set-option', '-p', '-t', blocked, '@muxify_' + key, value)
        self.open_card('topic-' + topic)
        self.s.wait_rows(lambda rs: self.s.has('topic-window-' + first, rs), 'the first Window did not appear')
        self.enter(topic)
        self.s.wait_shown(first)
        self.s.wait_rows(lambda rs: self.s.has('topic-' + topic + '-more', rs)
                         and 'blocked' in self.describe('topic-' + topic, rs), 'the overflow fixture is incomplete')
        self.assertTrue(self.s.has('topic-agent-mark-' + first), 'the visible Agent line disappeared')
        self.s.wait_rows(lambda rs: 'blocked' in self.describe('topic-' + topic + '-more', rs), 'hidden Agents have no summary line')
        self.s.act('press', 'topic-' + topic + '-more')
        self.s.wait_rows(lambda rs: self.s.has('topic-agent-mark-' + first, rs) and self.s.has('topic-agent-mark-' + last, rs),
                         'the full list did not replace the full spine with Window lines')

    def test_empty_topic_view_stays_when_the_tmux_server_stops(self):
        topic = 'offline-stays-target'
        self.write_empty_topic(topic)
        for button in ['Reattach', 'Reconnect']:
            self.s.driver('press', button)
        window = self.s.tmux('display-message', '-p', '-t', 'base:', '#{window_id}')
        self.s.show(window)
        self.enter_empty(topic)
        socket = self.s.tmux('display-message', '-p', '#{socket_path}')
        self.assertTrue(Path(socket).resolve().is_relative_to(self.s.root.resolve()))
        self.addCleanup(self.s.tmux, 'new-session', '-d', '-s', 'base', '-c', str(self.beta), '/bin/zsh -f')
        self.s.tmux('kill-server')
        # The app reads tmux once per second; after two reads it has seen that the server stopped.
        time.sleep(2.2)
        self.assertIn(topic, self.describe('empty-topic-title', self.s.rows()), 'the Empty Topic view closed with the server')

    def test_automatic_empty_topic_reads_only_on_next_visit(self):
        self.read_automatically()
        for topic in ['empty-auto-target', 'empty-auto-away']:
            self.write_empty_topic(topic)
        self.enter_empty('empty-auto-target')
        self.s.run_command('Mark Unread')
        self.assert_unread('empty-auto-target', True)
        self.enter_empty('empty-auto-target')
        time.sleep(2.2)
        self.assert_unread('empty-auto-target', True)
        self.enter_empty('empty-auto-away')
        self.enter_empty('empty-auto-target')
        self.assert_unread('empty-auto-target', False)

    def test_automatic_live_topic_preserves_its_record_on_next_visit(self):
        self.read_automatically()
        topic = 'live-auto-target'
        self.write_topic(topic, topic)
        _, window, _ = self.agent_session(topic, topic=topic, status='working')
        self.write_empty_topic('live-auto-away')
        # Go to Topic shows the Empty Topic view while the app has not yet read the new Window.
        self.open_card('topic-' + topic)
        self.s.wait_rows(lambda rs: self.s.has('topic-window-' + window, rs), 'the Topic card does not list ' + window)
        self.enter(topic)
        self.s.wait_shown(window)
        self.mark_row(topic, 'Mark Unread')
        self.assert_unread(topic, True)
        time.sleep(2.2)
        self.assert_unread(topic, True)
        self.enter('live-auto-away')
        self.enter(topic)
        self.assert_unread(topic, True)


if __name__ == '__main__':
    unittest.main()
