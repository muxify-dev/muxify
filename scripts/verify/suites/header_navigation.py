"""Session identity, Git entry point and adaptive tmux Window navigation in the titlebar."""

import re
import shlex
import subprocess
import unittest

from scripts.verify.sandbox import Sandbox, wait, e2e

SHELL = '/bin/zsh -f'


class HeaderNavigation(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = s = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(s.teardown)
        s.tmux('new-session', '-d', '-s', 'header-bootstrap', SHELL)
        s.tmux('set-option', '-g', 'base-index', '1')
        s.launch()
        wait(lambda: '0' in s.tmux('list-clients', '-F', '#{client_control_mode}').split(),
             'the app attached no tmux client')

    def setUp(self):
        self.name = self.id().rsplit('.', 1)[-1]
        self.repo = self.s.root/self.name
        self.repo.mkdir()
        self.git('init', '-b', 'header-main')
        self.git('-c', 'user.name=Verify', '-c', 'user.email=verify@example.test',
                 '-c', 'commit.gpgsign=false', 'commit', '--allow-empty', '-m', 'Fixture')
        self.window = self.s.tmux('new-session', '-d', '-P', '-F', '#{window_id}',
                                  '-s', self.name, '-n', 'fish', '-c', str(self.repo), SHELL)
        self.select_window(self.window)

    def git(self, *args):
        return subprocess.check_output(['git', '-C', str(self.repo), *args],
                                       env=self.s.env, text=True, stderr=subprocess.DEVNULL).strip()

    def select_window(self, window):
        for client in self.s.tmux('list-clients', '-F', '#{client_tty} #{client_control_mode}').splitlines():
            if client.endswith(' 0'):
                self.s.tmux('switch-client', '-c', client.split()[0], '-t', window)
        self.s.wait_shown(window)

    def wait_head(self, expected):
        rs = self.s.wait_rows(lambda rs: self.s.row('toggle-git-view', rs).get('accessibilityLabel') == expected,
                              'header did not show Git HEAD ' + expected)
        self.assertEqual(self.s.row('toggle-git-view', rs)['accessibilityLabel'], expected)

    def status(self):
        """The `status` that the check's Session sets itself; empty when it takes tmux's global one."""
        return self.s.tmux('show-options', '-qv', '-t', '=' + self.name + ':', 'status')

    @e2e('seam:status-line')
    def test_the_terminals_session_has_no_tmux_status_line_while_the_header_shows_it(self):
        wait(lambda: self.status() == 'off', lambda: 'tmux still shows its status line under the header: %r' % self.status())

    @e2e('seam:status-line')
    def test_turning_the_header_status_line_off_gives_tmux_its_status_line_back(self):
        wait(lambda: self.status() == 'off', 'tmux still shows its status line under the header')
        config = self.s.root/'config/muxify/config.yaml'
        self.addCleanup(config.unlink, missing_ok=True)
        config.write_text('ui:\n  status_line:\n    enabled: false\n')
        wait(lambda: self.status() == '', lambda: 'tmux did not get its status line back: %r' % self.status())

    @e2e('seam:tmux-read')
    def test_session_name_follows_tmux_rename(self):
        self.s.tmux('rename-session', '-t', self.name, 'header-renamed')
        rs = self.s.wait_rows(lambda rs: self.s.row('header-session-name', rs).get('accessibilityValue') == 'header-renamed',
                              'header did not follow Session rename')
        self.assertEqual(self.s.row('header-session-name', rs)['accessibilityValue'], 'header-renamed')

    @e2e('seam:status-line')
    def test_status_line_can_be_disabled_live_without_hiding_git_or_controls(self):
        self.wait_head('header-main')
        config = self.s.root/'config/muxify/config.yaml'
        self.addCleanup(config.unlink, missing_ok=True)
        config.write_text('ui:\n  status_line:\n    enabled: false\n')
        rs = self.s.wait_rows(lambda rs: not self.s.has('header-session-name', rs)
                             and not any(key.startswith('header-window-') for key in self.s.ids(rs)),
                             'status_line.enabled: false did not hide Session and Window navigation')
        for key in ['toggle-git-view', 'header-environment-selector', 'toggle-sidebar',
                    'toggle-terminal', 'toggle-browser', 'toggle-maximize']:
            self.assertTrue(self.s.has(key, rs), key + ' disappeared with status_line.enabled: false')
        self.assertEqual(self.s.row('toggle-git-view', rs)['accessibilityLabel'], 'header-main')
        self.s.act('click', 'toggle-git-view')
        self.s.wait_rows(lambda rs: self.s.has('git-view', rs), 'Git View stopped opening with the Session header hidden')
        self.s.act('press', 'toggle-git-view')
        config.write_text('')
        rs = self.s.wait_rows(lambda rs: self.s.has('header-session-name', rs)
                             and self.s.has('header-window-' + self.window, rs),
                             'removing status_line.enabled did not restore Session and Window navigation')
        self.assertEqual(self.s.row('header-window-' + self.window, rs)['accessibilityValue'], 'selected')

    @e2e('seam:tmux-read')
    def test_branch_follows_checkout_without_opening_git_view(self):
        self.wait_head('header-main')
        self.git('checkout', '-b', 'header-feature')
        self.wait_head('header-feature')
        self.assertEqual(self.s.row('toggle-git-view')['accessibilityValue'], 'off')

    def new_window(self, name):
        return self.s.tmux('new-window', '-d', '-P', '-F', '#{window_id}', '-t', self.name + ':',
                           '-n', name, '-c', str(self.repo), SHELL)

    @e2e('seam:tmux-client')
    def test_window_click_switches_and_highlights_it_and_follows_tmux(self):
        second = self.new_window('opencode')
        other = self.s.tmux('new-session', '-d', '-P', '-F', '#{window_id}', '-s', 'other-header-session', SHELL)
        rs = self.s.wait_rows(lambda rs: self.s.has('header-window-' + second, rs),
                              'second Window did not appear in header')
        self.assertFalse(self.s.has('header-window-' + other, rs), 'header lists another Session\'s Windows')
        keys = [key for key in self.s.ids(rs) if key.startswith('header-window-')]
        self.assertEqual(keys, ['header-window-' + self.window, 'header-window-' + second])
        self.s.act('click', 'header-window-' + second)
        self.s.wait_shown(second)
        rs = self.s.wait_rows(lambda rs: self.s.row('header-window-' + second, rs).get('accessibilityValue') == 'selected',
                              'clicked Window was not highlighted')
        self.assertNotEqual(self.s.row('header-window-' + self.window, rs).get('accessibilityValue'), 'selected')
        self.select_window(self.window)
        rs = self.s.wait_rows(lambda rs: self.s.row('header-window-' + self.window, rs).get('accessibilityValue') == 'selected',
                              'header did not follow tmux Window selection')
        self.assertNotEqual(self.s.row('header-window-' + second, rs).get('accessibilityValue'), 'selected')

    def leave_repository(self):
        """Splits the Window with a Pane outside any repository, which becomes the active Pane."""
        second = self.s.tmux('split-window', '-P', '-F', '#{pane_id}', '-t', self.window,
                             '-c', str(self.s.root), SHELL)
        self.assertEqual(self.s.tmux('display-message', '-p', '-t', self.window, '#{pane_id}'), second)
        return second

    @e2e('drawing:header-layout')
    def test_header_lays_out_the_session_name_window_list_and_buttons_in_each_case(self):
        """Each row sets the Config, the sidebar and the Session name that it needs, so no row depends on another."""
        self.session = self.s.tmux('display-message', '-p', '-t', self.window, '#{session_id}')
        self.config = self.s.root/'config/muxify/config.yaml'
        self.addCleanup(self.config.unlink, missing_ok=True)
        self.addCleanup(self.show_sidebar, True)
        for row in [self.short_name_leaves_the_window_list_at_the_terminal_edge,
                    self.long_name_is_cut_to_stay_over_the_sidebar,
                    self.whole_long_name_uses_the_space_and_pushes_the_window_list_right,
                    self.oversized_name_shrinks_and_keeps_every_button_in_the_app_window,
                    self.window_list_follows_the_name_while_the_sidebar_is_hidden,
                    self.git_button_sits_between_the_window_list_and_the_environment,
                    self.window_list_collapses_when_it_cannot_fit_and_expands_when_it_can]:
            with self.subTest(row.__name__):
                row()

    def prepare(self, wrap, sidebar):
        """Sets ui.status_line.session.wrap and shows or hides the sidebar for one row."""
        self.config.write_text('' if wrap else 'ui:\n  status_line:\n    session:\n      wrap: false\n')
        self.show_sidebar(sidebar)

    def show_sidebar(self, shown):
        if self.s.has('sidebar-panel') != shown:
            self.s.act('press', 'toggle-sidebar')
        self.s.wait_rows(lambda rs: self.s.has('sidebar-panel', rs) == shown,
                         'the sidebar did not ' + ('show' if shown else 'hide'))

    def measure(self, name, until=lambda rs: True):
        """Renames the row's Session by its id; gives the frames of the Session name and the first Window, and the Terminal's left edge."""
        self.s.tmux('rename-session', '-t', self.session, name)
        rs = self.s.wait_rows(lambda rs: self.s.row('header-session-name', rs).get('accessibilityValue') == name
                              and self.s.has('header-window-' + self.window, rs) and until(rs),
                              'header did not show the Session ' + name)
        terminal_x = bounds(self.s.row('terminal-panel', rs))[0]
        return bounds(self.s.row('header-session-name', rs)), bounds(self.s.row('header-window-' + self.window, rs)), terminal_x, rs

    def name_end_past_terminal(self, rs):
        name = bounds(self.s.row('header-session-name', rs))
        return name[0] + name[2] > bounds(self.s.row('terminal-panel', rs))[0]

    def short_name_leaves_the_window_list_at_the_terminal_edge(self):
        self.prepare(wrap=True, sidebar=True)
        name, window, terminal_x, _ = self.measure('edge')
        self.assertAlmostEqual(window[0], terminal_x, delta=1,
                               msg='Window list starts at %s, not at the Terminal edge %s' % (window[0], terminal_x))
        self.assertLess(name[0] + name[2], terminal_x, 'short Session name reaches past the sidebar')

    def long_name_is_cut_to_stay_over_the_sidebar(self):
        self.prepare(wrap=True, sidebar=True)
        whole = 'a-session-name-that-is-much-longer-than-the-sidebar-is-wide-and-cut-in-the-middle'
        name, window, terminal_x, rs = self.measure(whole, until=lambda rs: not self.name_end_past_terminal(rs))
        self.assertLess(name[0] + name[2], terminal_x,
                        'Session name ends at %s, past the Terminal edge %s' % (name[0] + name[2], terminal_x))
        self.assertAlmostEqual(window[0], terminal_x, delta=1,
                               msg='Window list starts at %s, not at the Terminal edge %s' % (window[0], terminal_x))
        self.assertEqual(self.s.row('header-session-name', rs)['accessibilityValue'], whole,
                         'the cut Session name no longer names the whole Session')

    def whole_long_name_uses_the_space_and_pushes_the_window_list_right(self):
        self.prepare(wrap=False, sidebar=True)
        name, window, terminal_x, _ = self.measure(
            'session-name-long-enough-to-use-more-than-two-hundred-points',
            until=lambda rs: self.name_end_past_terminal(rs) and bounds(self.s.row('header-session-name', rs))[2] > 300)
        self.assertGreater(name[2], 300, 'Session name is still limited to a fixed width: %s' % name[2])
        self.assertGreater(name[0] + name[2], terminal_x, 'the Session name fits the sidebar, so it tests nothing')
        self.assertGreaterEqual(window[0], name[0] + name[2],
                                'Window list at %s overlaps the Session name ending at %s' % (window[0], name[0] + name[2]))

    def oversized_name_shrinks_and_keeps_every_button_in_the_app_window(self):
        self.prepare(wrap=False, sidebar=True)
        name, _, _, rs = self.measure('a-very-long-session-name-' * 40,
                                      until=lambda rs: bounds(self.s.row('header-session-name', rs))[2] > 200)
        left, _, window_width, _ = bounds(next(row for row in rs if row.get('accessibilityRole') == 'AXWindow'))
        git_x = bounds(self.s.row('toggle-git-view', rs))[0]
        self.assertGreater(name[2], 200, 'Session name did not use the available width')
        self.assertLessEqual(name[0] + name[2], git_x, 'Session name overlaps the Git button')
        for key in ['toggle-git-view', 'header-environment-selector', 'toggle-maximize',
                    'toggle-sidebar', 'toggle-terminal', 'toggle-browser']:
            x, _, width, _ = bounds(self.s.row(key, rs))
            self.assertGreaterEqual(x, left, key + ' moved before the App Window')
            self.assertLessEqual(x + width, left + window_width + 1, key + ' overflowed the App Window')

    def window_list_follows_the_name_while_the_sidebar_is_hidden(self):
        self.prepare(wrap=True, sidebar=False)
        name, window, _, _ = self.measure('edge-hidden')
        gap = window[0] - (name[0] + name[2])
        self.assertTrue(0 <= gap <= 12, 'Window list is %s points after the Session name, not beside it' % gap)

    def git_button_sits_between_the_window_list_and_the_environment(self):
        self.prepare(wrap=True, sidebar=True)
        self.wait_head('header-main')
        _, window, _, rs = self.measure('buttons')
        buttons = [r for r in rs if r.get('accessibilityIdentifier') == 'toggle-git-view']
        self.assertEqual(len(buttons), 1, 'the right header still has a duplicate Git button')
        git_x = bounds(buttons[0])[0]
        self.assertLess(window[0], git_x, 'Git button is not after the Window strip')
        self.assertLess(git_x, bounds(self.s.row('header-environment-selector', rs))[0],
                        'Git button is not before the Environment selector')

    def window_list_collapses_when_it_cannot_fit_and_expands_when_it_can(self):
        # Two Windows still need a dropdown when their full names cannot fit. This tests actual
        # available space, rather than a fixed Window-count threshold.
        self.prepare(wrap=True, sidebar=True)
        self.measure('overflow')
        long_name = 'wide-window-' * 40
        second = self.s.tmux('new-window', '-d', '-P', '-F', '#{window_id}', '-t', self.session + ':',
                             '-n', long_name, '-c', str(self.repo), SHELL)
        self.addCleanup(self.s.tmux, 'kill-window', '-t', second)
        self.addCleanup(self.select_window, self.window)
        self.s.wait_rows(lambda rs: self.s.has('header-window-menu', rs), 'overflow did not become a dropdown')
        index = self.s.tmux('display-message', '-p', '-t', second, '#{window_index}')
        # HeaderWindowSelector exposes each dropdown choice as an accessibility action, so the
        # check switches through the dropdown without opening a native menu and taking focus.
        self.s.act('action', 'header-window-menu', 'Select %s: %s' % (index, long_name))
        self.s.wait_shown(second)
        rs = self.s.wait_rows(lambda rs: self.s.row('header-window-menu', rs).get('accessibilityValue') == index + ': ' + long_name,
                              'dropdown did not follow its selected Window')
        self.assertEqual(self.s.row('header-window-menu', rs)['accessibilityValue'], index + ': ' + long_name)
        self.s.tmux('rename-window', '-t', second, 'opencode')
        rs = self.s.wait_rows(lambda rs: self.s.has('header-window-' + second, rs),
                              'Window list did not expand once it fit')
        self.assertFalse(self.s.has('header-window-menu', rs), 'dropdown stayed after the list fit inline')
        self.assertEqual(self.s.row('header-window-' + second, rs)['accessibilityValue'], 'selected')

    @e2e('seam:tmux-read')
    def test_git_button_hides_when_active_pane_leaves_repository_and_returns_in_one(self):
        self.wait_head('header-main')
        second = self.leave_repository()
        rs = self.s.wait_rows(lambda rs: not self.s.has('toggle-git-view', rs),
                              'the Git button stayed for a folder in no repository')
        self.assertTrue(self.s.has('header-environment-selector', rs), 'the rest of the header went with it')
        self.s.tmux('send-keys', '-t', second, 'cd ' + shlex.quote(str(self.repo)), 'Enter')
        self.wait_head('header-main')


def bounds(row):
    return tuple(map(float, re.findall(r'-?[\d.]+', row['accessibilityFrame'])))


if __name__ == '__main__':
    unittest.main()
