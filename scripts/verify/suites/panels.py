"""The header's panel toggles and Pane keybinds: what a Window shows of its Sidebar, Terminal and Browser.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.panels
"""

import re
import time
import unittest

from scripts.verify.sandbox import Sandbox, wait, e2e

SHELL = '/bin/zsh -f'
PAGE = 'data:text/html,panels'
PANELS = {'sidebar-panel': 'sidebar', 'terminal-panel': 'terminal', 'browser-panel': 'browser'}
# The app reads tmux once per second.
SETTLE = 2.0


class Panels(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = s = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(s.teardown)
        cls.session = s.tmux('new-session', '-d', '-P', '-F', '#{session_id}', '-s', 'panels', '-x', '200', '-y', '50', SHELL)
        s.launch(['-sidebarVisible', 'YES', '-sessionsVisible', 'YES'])
        wait(lambda: '0' in s.tmux('list-clients', '-F', '#{client_control_mode}').split(), 'the app attached no tmux client')

    def setUp(self):
        self.window = self.new_window(self.id().rsplit('.', 1)[-1][:24])

    def new_window(self, name, pages=PAGE):
        """A Window that shows its Terminal and its Browser, selected with the Sidebar shown."""
        # One tmux call, so the app never reads the Window without its Browser options.
        options = [arg for option, value in [('@muxify_tabs', pages), ('@muxify_active_tab', '0'), ('@muxify_browser', 'on')]
                   for arg in (';', 'set-option', '-w', '-t', 'panels:' + name, option, value)]
        self.s.tmux('new-window', '-d', '-t', self.session + ':', '-n', name, SHELL, *options)
        window = self.s.tmux('display-message', '-p', '-t', 'panels:' + name, '#{window_id}')
        self.s.show(window)
        if self.s.row('toggle-sidebar').get('accessibilityValue') == 'off':
            self.s.act('press', 'toggle-sidebar')
        self.wait_panels({'sidebar', 'terminal', 'browser'}, 'the new Window %s does not show its panels' % window)
        return window

    def panels(self, rs=None):
        return {name for key, name in PANELS.items() if self.s.has(key, rs)}

    def wait_panels(self, expected, message):
        return self.s.wait_rows(lambda rs: self.panels(rs) == expected,
                                '%s: shows %s, not %s' % (message, sorted(self.panels()), sorted(expected)))

    def option(self, name):
        return self.s.tmux('show-options', '-wqv', '-t', self.window, name)

    def wait_options(self, expected, message):
        """The app writes its state onto the tmux Window a moment after the change."""
        wait(lambda: all(self.option(name) == value for name, value in expected.items()),
             '%s: %s' % (message, {name: self.option(name) for name in expected}))

    def client_width(self):
        widths = self.s.tmux('list-clients', '-F', '#{client_control_mode} #{client_width}').split('\n')
        return [line.split()[1] for line in widths if line.startswith('0 ')]

    def test_terminal_toggle_hides_the_terminal_and_the_browser_fills_its_room(self):
        self.s.act('press', 'toggle-terminal')
        rs = self.wait_panels({'sidebar', 'browser'}, 'the Terminal toggle did not hide the Terminal')
        _, sidebar_right = horizontal(self.s.row('sidebar-panel', rs))
        browser_left, _ = horizontal(self.s.row('browser-panel', rs))
        self.assertLess(abs(browser_left - sidebar_right), 3,
                        'the Browser starts at %.0f, not at the Sidebar edge %.0f' % (browser_left, sidebar_right))
        self.wait_options({'@muxify_browser': 'only'}, 'the tmux Window does not say the Browser is alone')
        self.s.act('press', 'toggle-terminal')
        self.wait_panels({'sidebar', 'terminal', 'browser'}, 'the Terminal toggle did not show the Terminal again')

    def test_the_equalize_panes_command_spreads_the_windows_panes_out_evenly(self):
        # The sandbox's tmux server runs with no config; Muxify runs select-layout -E itself.
        current = self.active_pane()
        self.s.tmux('split-window', '-d', '-h', '-t', current, SHELL)
        self.s.tmux('resize-pane', '-t', current, '-x', '30')
        widths = lambda: [int(n) for n in self.s.tmux('list-panes', '-t', self.window, '-F', '#{pane_width}').split()]
        wait(lambda: len(widths()) == 2 and abs(widths()[0] - widths()[1]) > 20, 'the Panes are not of unequal width: %s' % widths())
        self.s.run_command('Equalize Panes')
        wait(lambda: abs(widths()[0] - widths()[1]) <= 1, 'Equalize Panes did not spread the Panes out evenly: %s' % widths())

    def test_the_toggle_last_window_keybind_goes_back_to_the_last_window_and_forth_again(self):
        # The sandbox's tmux server runs with no config, so no key of tmux's runs last-window; Muxify reads tmux's
        # window_last_flag and selects that Window as any other Window change.
        a = self.window
        b = self.new_window('toggle-last-b')
        last = lambda: self.s.tmux('list-windows', '-t', self.session, '-F', '#{window_id} #{window_last_flag}').split('\n')
        wait(lambda: a + ' 1' in last(), 'tmux does not mark %s as the Last Window: %s' % (a, last()))
        for expected, left in ((a, b), (b, a)):
            time.sleep(SETTLE)  # the app reads the flag with the Windows
            self.assertTrue(self.s.keybind('toggle_last_window'), 'toggle_last_window did not act')
            self.s.wait_shown(expected)
            wait(lambda: left + ' 1' in last(), 'tmux does not mark %s, the Window just left, as the Last Window: %s' % (left, last()))

    def active_pane(self):
        return self.s.tmux('display-message', '-p', '-t', self.window, '#{pane_id}')

    @e2e('seam:terminal')
    def test_the_tmux_client_keeps_its_width_while_the_terminal_is_hidden(self):
        time.sleep(SETTLE)
        before = self.client_width()
        self.s.act('press', 'toggle-terminal')
        self.wait_panels({'sidebar', 'browser'}, 'the Terminal toggle did not hide the Terminal')
        time.sleep(SETTLE)
        self.assertEqual(self.client_width(), before, 'tmux resized the client while the Terminal is hidden')
        self.s.act('press', 'toggle-terminal')
        self.wait_panels({'sidebar', 'terminal', 'browser'}, 'the Terminal toggle did not show the Terminal again')
        time.sleep(SETTLE)
        self.assertEqual(self.client_width(), before, 'tmux resized the client when the Terminal came back')


def horizontal(row):
    """(left, right) of a dump row's accessibilityFrame, in screen points."""
    x, _, width, _ = map(float, re.findall(r'-?[\d.]+', row['accessibilityFrame']))
    return x, x + width


if __name__ == '__main__':
    unittest.main()
