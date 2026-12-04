"""Topics/Sessions switching in the Sidebar, driven without taking focus.

SidebarPager exposes a Debug-only `sidebar-swipe-input` element while the sandbox's TestDriver runs. Its actions feed
the real gesture recognizer and release path; no check needs to move the pointer or use the user's tmux server. The
pages slide as Core Animation layers, which leave every row's accessibility frame at rest, so a check reads where the
pages show from the element's label, "Sidebar swipe input animated|instant <position>", never from a row's frame.
The driver cannot type keys, so the `toggle_sidebar_mode` checks press its View menu item ("Switch to Sessions" /
"Switch to Board") without opening the menu, or run its Command from the palette's search field.
"""

import subprocess
import time
import unittest

from scripts.verify.sandbox import Sandbox, e2e
from scripts.verify.topic_records import TopicRecords


class SwipeSteps:
    """The steps every Sidebar swipe check takes through the Debug `sidebar-swipe-input` element of `self.s`."""

    def wait_mode(self, mode):
        position = '0.000' if mode == 'board' else '1.000'
        return self.s.wait_rows(lambda rs: self.s.row('sidebar-view-' + mode, rs).get('accessibilityValue') == 'selected'
                                and self.s.row('sidebar-swipe-input', rs).get('accessibilityLabel', '').endswith(' ' + position),
                                'the Sidebar did not settle on ' + mode)

    def require_motion(self):
        """The Sidebar follows a swipe only while it animates. Reduce Motion in System Settings stops that for every app."""
        if self.s.row('sidebar-swipe-input').get('accessibilityLabel', '').startswith('Sidebar swipe input instant'):
            self.skipTest('Reduce Motion is on, so the Sidebar does not follow a swipe')

    def sample(self, name):
        self.s.act('action', 'sidebar-swipe-input', name)


class SidebarSwipe(SwipeSteps, unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = s = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(s.teardown)
        project = s.root/'project'
        project.mkdir()
        # The header shows its Git View button only in a repository.
        subprocess.run(['/usr/bin/git', 'init', '-q', '-b', 'main', str(project)], check=True)
        cls.config = s.root/'config/muxify/config.yaml'
        cls.config.write_text('sidebar:\n  agents: false\n')
        store = TopicRecords(s.root/'state/muxify')
        store.put(dict(id='swipe', title='Sidebar swipe', slug='swipe'))
        cls.session = s.tmux('new-session', '-d', '-P', '-F', '#{session_id}', '-s', 'sidebar-swipe',
                             '-c', str(project), '/bin/zsh -f')
        s.tmux('set-option', '-t', cls.session, '@muxify_topic', 'swipe')
        s.launch(['-sidebarVisible', 'YES', '-sessionsVisible', 'YES', '-sidebarWorkView', 'Topics'])
        s.wait_shown(cls.session + ':')

    def setUp(self):
        self.show_board()

    def show_board(self):
        self.s.wait_rows(lambda rs: self.s.has('sidebar-view-board', rs), 'the two Sidebar views did not return')
        self.s.act('press', 'sidebar-view-board')
        self.wait_mode('board')

    @e2e('gesture:swipe')
    def test_a_swipe_switches_the_sidebar_mode_where_it_should_and_only_there(self):
        rows = [
            ('over the Sidebar, to Sessions and back, with the Window and Focus kept', self.swipe_over_the_sidebar),
            ('over the Sidebar after the Git View closes', self.swipe_after_the_git_view_closes),
            ('over the Agents section', self.swipe_over_the_agents_section),
            ('beside the Sidebar, which switches nothing', self.swipe_beside_the_sidebar),
        ]
        for name, row in rows:
            with self.subTest(name):
                try:
                    self.show_board()
                    row()
                finally:
                    self.doCleanups()

    def swipe_over_the_sidebar(self):
        before = self.s.tmux('list-clients', '-F', '#{client_tty}|#{window_id}')
        responder = self.s.driver('responder')['responders']
        self.sample('Swipe left')
        rs = self.wait_mode('sessions')
        self.assertTrue(self.s.has('session-' + self.session, rs), 'Sessions has no Session card')
        self.assertFalse(self.s.has('topic-swipe', rs), 'the offscreen Topics page is accessible')
        self.sample('Swipe right')
        rs = self.wait_mode('board')
        self.assertTrue(self.s.has('topic-swipe', rs), 'Topics has no Topic card')
        self.assertFalse(self.s.has('session-' + self.session, rs), 'the offscreen Sessions page is accessible')
        self.assertEqual(self.s.tmux('list-clients', '-F', '#{client_tty}|#{window_id}'), before)
        self.assertEqual(self.s.driver('responder')['responders'], responder)

    def swipe_after_the_git_view_closes(self):
        self.s.wait_rows(lambda rs: self.s.has('toggle-git-view', rs), 'the header has no Git View button')
        self.s.act('press', 'toggle-git-view')
        self.s.wait_rows(lambda rs: self.s.row('toggle-git-view', rs).get('accessibilityValue') == 'on', 'the Git View did not open')
        self.s.act('press', 'toggle-git-view')
        self.s.wait_rows(lambda rs: self.s.row('toggle-git-view', rs).get('accessibilityValue') == 'off', 'the Git View did not close')
        self.sample('Swipe left')
        self.wait_mode('sessions')
        self.sample('Swipe right')
        self.wait_mode('board')

    def swipe_over_the_agents_section(self):
        def hide_agents():
            self.config.write_text('sidebar:\n  agents: false\n')
            self.s.wait_rows(lambda rs: not self.s.has('agents-header', rs), 'the Sidebar kept Agents')
        self.addCleanup(hide_agents)
        self.config.write_text('sidebar:\n  agents: true\n')
        self.s.wait_rows(lambda rs: self.s.has('agents-header', rs), 'the Sidebar did not show Agents')
        self.sample('Swipe left below the Sidebar views')
        rs = self.wait_mode('sessions')
        self.assertTrue(self.s.has('agents-header', rs), 'Sessions did not keep the Agents section')

    def swipe_beside_the_sidebar(self):
        self.sample('Swipe left beside the Sidebar')
        time.sleep(1)  # absence: the Sidebar does not slide to Sessions after a swipe over the Terminal.
        rs = self.wait_mode('board')
        self.assertTrue(self.s.has('topic-swipe', rs), 'a swipe over the terminal switched the Sidebar to Sessions')

    def test_short_and_cancelled_swipes_spring_back(self):
        for name in ['Short swipe left', 'Cancel swipe left']:
            with self.subTest(sample=name):
                self.sample(name)
                self.wait_mode('board')
        self.sample('Swipe left')
        self.wait_mode('sessions')
        for name in ['Short swipe right', 'Cancel swipe right']:
            with self.subTest(sample=name):
                self.sample(name)
                self.wait_mode('sessions')

    def test_a_short_quick_flick_switches_views(self):
        self.sample('Flick left')
        self.wait_mode('sessions')
        self.sample('Flick right')
        self.wait_mode('board')

    def test_vertical_scrolling_stays_in_its_list_even_if_it_turns_horizontal(self):
        for name in ['Vertical scroll', 'Vertical then horizontal']:
            with self.subTest(sample=name):
                self.sample(name)
                self.wait_mode('board')

    def test_the_view_menu_item_switches_modes_without_changing_the_window_or_focus(self):
        before = self.s.tmux('list-clients', '-F', '#{client_tty}|#{window_id}')
        responder = self.s.driver('responder')['responders']
        self.s.press_menu_item('Switch to Sessions')
        rs = self.wait_mode('sessions')
        self.assertTrue(self.s.has('session-' + self.session, rs), 'Sessions has no Session card')
        self.s.press_menu_item('Switch to Board')
        rs = self.wait_mode('board')
        self.assertTrue(self.s.has('topic-swipe', rs), 'Topics has no Topic card')
        self.assertEqual(self.s.tmux('list-clients', '-F', '#{client_tty}|#{window_id}'), before)
        self.assertEqual(self.s.driver('responder')['responders'], responder)

    def test_the_switch_command_runs_at_once_from_commands(self):
        def close_palette():
            if self.s.has('palette-search'):
                self.s.act('action', 'palette-search', 'Close')
        self.addCleanup(close_palette)
        self.s.open_palette('Commands', 'Switch to')
        key = 'palette-row-command-Switch to Sessions'
        rs = self.s.wait_rows(lambda rs: self.s.has(key, rs), 'Switch to Sessions was missing from Commands')
        self.assertFalse(self.s.has('palette-row-command-Switch to Board', rs), 'Topics shows, yet Commands offers Switch to Board')
        self.s.act('press', key)
        self.s.wait_rows(lambda rs: not self.s.has('palette-search', rs), 'the Command did not close the palette')
        self.wait_mode('sessions')

    def test_with_one_mode_off_the_switch_is_not_offered(self):
        def restore():
            self.config.write_text('sidebar:\n  agents: false\n')
            self.s.wait_rows(lambda rs: self.s.has('sidebar-view-board', rs), 'the two Sidebar views did not return')
            if self.s.has('palette-search'):
                self.s.act('action', 'palette-search', 'Close')
        self.addCleanup(restore)
        self.config.write_text('sidebar:\n  agents: false\n  sessions: false\n')
        rs = self.s.wait_rows(lambda rs: self.s.has('topic-swipe', rs) and not self.s.has('sidebar-view-sessions', rs),
                              'the single Topics view kept its mode selector')
        self.assertFalse(self.s.has('sidebar-swipe-input', rs), 'a disabled Sessions view can still be swiped to')
        time.sleep(1)
        self.assertFalse(self.s.driver('press', 'Switch to Sessions')['pressed'], 'the View menu item is enabled with Sessions off')
        self.s.open_palette('Commands', 'Switch to')
        time.sleep(1)
        rs = self.s.wait_rows(lambda rs: self.s.row('palette-search', rs).get('accessibilityValue') == 'Switch to',
                              'Commands did not keep the query')
        self.assertFalse(self.s.has('palette-row-command-Switch to Sessions', rs), 'Commands offers a switch with Sessions off')
        self.assertFalse(self.s.has('palette-row-command-Switch to Board', rs), 'Commands offers a switch with Sessions off')
