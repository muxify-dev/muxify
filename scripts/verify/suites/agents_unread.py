"""Manual Read through palette row actions, Commands, navigation and configured shortcuts.

HintVerification exposes Mark Read through the existing configured-shortcut action.
This uses the normal keybinding path without taking keyboard focus from the user.
"""

import subprocess
import time
import unittest

from scripts.verify.sandbox import wait
from scripts.verify.topics_sidebar import TopicsSidebar


class AgentsUnread(TopicsSidebar):
    def setUp(self):
        super().setUp()
        self.configure()
        self.addCleanup(self.config.write_text, self.config_text)

    def configure(self, extra='', manual_read=True):
        self.config.write_text(self.config_text + '''command_palettes:
  - name: Commands
    keybinding: cmd+shift+p
    sources: [commands]
  - name: Read targets
    keybinding: cmd+p
    sources: [topics, sessions, windows, agents]
  - name: Read windows
    keybinding: cmd+alt+p
    sources: [windows]
''' + 'notifications:\n  manual_read: ' + ('true' if manual_read else 'false') + '\n' + extra)
        self.s.press_menu_item('Reload Config')

    def unread(self, pane):
        return self.s.tmux('display-message', '-p', '-t', pane, '#{@muxify_agent_unread}') == '1'

    def assert_read(self, *panes):
        wait(lambda: all(not self.unread(pane) for pane in panes), 'Agents stayed Unread')

    def assert_unread(self, *panes):
        wait(lambda: all(self.unread(pane) for pane in panes), 'Agents stayed read')

    def assert_stays(self, read=(), unread=()):
        """With manual_read off, a visit reads the Agents it shows, so a mark that shows can still flip after the
        app's next reads of tmux."""
        self.assert_read(*read)
        self.assert_unread(*unread)
        time.sleep(2.2)
        self.assertEqual([self.unread(pane) for pane in [*read, *unread]], [False] * len(read) + [True] * len(unread))

    def search(self, palette, query, key):
        self.s.open_palette(palette, query)
        return self.s.wait_rows(lambda rs: self.s.has(key, rs), 'No palette row ' + key)

    def mark_row(self, query, key, palette='Read targets', action='Mark Read'):
        self.search(palette, query, key)
        wait(lambda: self.s.driver('action', key, action)['pressed'], action + ' did not become available for ' + key)
        self.s.wait_rows(lambda rs: not self.s.has('palette-search', rs), action + ' did not close the palette')

    def test_navigation_keeps_unread_and_command_reads_only_its_window_in_sessions_mode(self):
        self.write_topic('manual-topic', 'Manual topic')
        _, first, one = self.agent_session('manual-one', topic='manual-topic', status='done', unread=True)
        _, _, two = self.agent_session('manual-two', topic='manual-topic', status='failed', unread=True)
        _, _, other = self.agent_session('manual-other', status='done', unread=True)
        self.select_window(first)
        self.s.wait_shown(first)
        self.find('topic-manual-topic')
        self.s.act('action', 'topic-manual-topic', 'Go to Topic')
        self.s.wait_shown(first)
        time.sleep(2.2)
        self.assertTrue(self.unread(one))
        self.assertTrue(self.unread(two))
        self.s.show_sidebar_mode('sessions')
        key = 'palette-row-command-Mark Read'
        rows = self.search('Commands', 'Mark Read', key)
        self.assertIn('⇧⌘R', self.describe(key, rows))
        self.s.act('press', key)
        self.assert_read(one)
        self.assertTrue(self.unread(two))
        self.assertTrue(self.unread(other))

    def test_row_targets_clear_only_their_agents_and_keep_the_blocked_mark(self):
        self.write_topic('manual-rows', 'Manual rows')
        _, window, one = self.agent_session('manual-row-one', topic='manual-rows', status='blocked', unread=True)
        _, _, other = self.agent_session('manual-row-other', topic='manual-rows', status='done', unread=True)
        self.select_window(window)
        self.s.wait_shown(window)
        self.mark_row('claude', 'palette-row-agent:' + one)
        self.assert_read(one)
        self.assertTrue(self.unread(other))
        self.s.wait_rows(lambda rs: 'blocked' in self.describe('topic-manual-rows', rs), 'Mark Read hid the blocked mark')
        self.s.tmux('set-option', '-p', '-t', one, '@muxify_agent_unread', '1')
        self.mark_row('manual-row-one', 'palette-row-window:' + window, palette='Read windows')
        self.assert_read(one)
        self.assertTrue(self.unread(other))
        self.mark_row('Manual rows', 'palette-row-topic-manual-rows')
        self.assert_read(other)

    def test_remapped_read_unread_and_all_read_shortcuts_use_session_and_environment(self):
        self.configure('keybindings:\n  mark_read: ctrl+alt+r\n  mark_unread: ctrl+alt+u\n  mark_all_read: ctrl+alt+a\n')
        _, window, pane = self.agent_session('unread-remap', status='done', unread=True)
        _, _, other = self.agent_session('unread-remap-other', status='working', unread=True)
        self.select_window(window)
        self.s.wait_shown(window)
        self.s.wait_rows(lambda rs: self.s.has('agent-' + pane, rs), 'No Agent for the remapped shortcuts')
        self.press_shortcut('⌃⌥R')
        self.assert_read(pane)
        self.press_shortcut('⌃⌥U')
        self.assert_unread(pane)
        self.press_shortcut('⌃⌥A')
        self.assert_read(pane, other)

    def split_agent(self, window, status='blocked', unread=True):
        pane = self.s.tmux('split-window', '-d', '-P', '-F', '#{pane_id}', '-t', window, 'sleep 600')
        wait(lambda: self.s.tmux('display-message', '-p', '-t', pane, '#{pane_current_command}') == 'sleep',
             'The split Agent did not start')
        self.s.tmux('set-option', '-p', '-t', pane, '@muxify_agent', 'claude',
                    ';', 'set-option', '-p', '-t', pane, '@muxify_agent_status', status,
                    ';', 'set-option', '-p', '-t', pane, '@muxify_agent_unread', '1' if unread else '0')
        return pane

    def test_zoom_shortcuts_and_command_summary_use_only_the_shown_pane(self):
        _, window, one = self.agent_session('zoom-read-target', status='done', unread=True)
        two = self.split_agent(window)
        self.s.show(window)
        self.s.wait_shown(window)
        self.zoom_and_wait_for_the_zoomed_target('Mark Read')
        self.press_shortcut('⇧⌘R')
        self.pill('Marked Read', 'explanation: Zoomed Pane · 1 hidden Pane is still Unread')
        self.assert_read(one)
        self.assert_unread(two)
        key = 'palette-row-command-Mark Unread'
        rows = self.search('Commands', 'Mark Unread', key)
        self.assertIn('Zoomed Pane:', self.describe(key, rows))
        self.s.act('press', key)
        self.assert_unread(one, two)
        self.mark_row('zoom-read-target', 'palette-row-window:' + window, palette='Read windows')
        self.assert_read(one, two)
        self.s.run_command('Zoom Pane')
        self.press_shortcut('⇧⌘U')
        self.assert_unread(one, two)
        key = 'palette-row-command-Mark Read'
        rows = self.search('Commands', 'Mark Read', key)
        self.assertIn('Window:', self.describe(key, rows))
        self.s.act('press', key)
        self.assert_read(one, two)

    def zoom_and_wait_for_the_zoomed_target(self, command):
        """The Command Summary of Mark Read or Mark Unread, whichever the Zoomed Pane's Agent takes, names the Zoomed
        Pane only after the app reads the Zoom from tmux. Before that, the current target is the whole Window."""
        self.s.run_command('Zoom Pane')
        key = 'palette-row-command-' + command
        self.search('Commands', command, key)
        self.s.wait_rows(lambda rs: 'Zoomed Pane:' in self.describe(key, rs), 'the app did not see the Zoom')
        self.s.act('action', 'palette-search', 'Close')

    def pill(self, title, value):
        """The Pill lives 3.5 seconds, so it is read as soon as it shows."""
        return self.s.wait_rows(lambda rs: self.s.row('pill', rs).get('accessibilityLabel') == title
                                and value in self.s.row('pill', rs).get('accessibilityValue', ''),
                                lambda: 'no Pill %r with %r: %r' % (title, value, self.s.row('pill')), seconds=10)

    def test_hidden_terminal_visit_preserves_unread_and_explicit_command_still_reads(self):
        self.configure(manual_read=False)
        _, window, pane = self.agent_session('hidden-read-target', status='done', unread=True)
        self.s.show(window)
        self.s.wait_shown(window)
        self.assert_read(pane)
        self.s.tmux('set-option', '-w', '-t', window, '@muxify_open', 'about:blank')
        self.s.wait_rows(lambda rs: self.s.has('browser-panel', rs), 'Browser did not open')
        self.s.press_menu_item('Maximize Browser')
        self.s.wait_rows(lambda rs: not self.s.has('terminal-panel', rs), 'Terminal stayed visible')
        self.s.tmux('set-option', '-p', '-t', pane, '@muxify_agent_unread', '1')
        self.s.show(window)
        self.s.wait_shown(window)
        self.assert_stays(unread=[pane])
        self.press_shortcut('⇧⌘R')
        self.assert_read(pane)
        self.s.press_menu_item('Restore')

    def test_git_view_visit_preserves_unread(self):
        self.configure(manual_read=False)
        # Show Git View is disabled for a Window outside a repository (218dfa6), so the Agent runs in one.
        repository = self.s.root/'git-read-target'
        subprocess.run(['/usr/bin/git', 'init', '-q', '-b', 'main', str(repository)], check=True)
        _, window, pane = self.agent_session('git-read-target', status='done', unread=True, directory=repository)
        self.s.show(window)
        self.s.wait_shown(window)
        self.assert_read(pane)
        self.s.press_menu_item('Show Git View')
        self.s.wait_rows(lambda rs: self.s.has('git-view', rs), 'Git View did not open')
        self.s.tmux('set-option', '-p', '-t', pane, '@muxify_agent_unread', '1')
        self.s.show(window)
        self.s.wait_shown(window)
        self.assert_stays(unread=[pane])
        self.s.act('action', 'git-view', 'q')


if __name__ == '__main__':
    unittest.main()
