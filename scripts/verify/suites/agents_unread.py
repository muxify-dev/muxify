"""With manual_read off, a visit reads the Agents that the Terminal of the key App Window shows, and no others.

Only the running app has a key App Window, so these rows prove the visit. AppKeysAndVisitsTests proves Mark Read and
the Read keys on the headless app.
"""

import subprocess
import time
import unittest

from scripts.verify.sandbox import e2e, wait, scaled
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
        # absence: no mark flips at the app's next reads of tmux.
        time.sleep(scaled(2.2))
        self.assertEqual([self.unread(pane) for pane in [*read, *unread]], [False] * len(read) + [True] * len(unread))

    def search(self, palette, query, key):
        self.s.open_palette(palette, query)
        return self.s.wait_rows(lambda rs: self.s.has(key, rs), 'No palette row ' + key)

    def pill(self, title, value):
        """The Pill lives 3.5 seconds, so it is read as soon as it shows."""
        return self.s.wait_rows(lambda rs: self.s.row('pill', rs).get('accessibilityLabel') == title
                                and value in self.s.row('pill', rs).get('accessibilityValue', ''),
                                lambda: 'no Pill %r with %r: %r' % (title, value, self.s.row('pill')), seconds=10)

    @e2e('focus:read-visit')
    def test_a_visit_reads_only_what_the_key_app_window_shows_in_its_terminal(self):
        for name, row in [
            ('a visit with the Terminal hidden keeps Unread, and Mark Read still reads',
             self.a_visit_with_the_terminal_hidden_keeps_unread),
            ('a visit with the Git View open keeps Unread', self.a_visit_with_the_git_view_open_keeps_unread),
        ]:
            with self.subTest(name):
                row()

    def a_visit_with_the_terminal_hidden_keeps_unread(self):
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

    def a_visit_with_the_git_view_open_keeps_unread(self):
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
