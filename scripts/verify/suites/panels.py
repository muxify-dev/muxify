"""The header's panel toggles, Maximize and Focus: what a Window shows of its Sidebar, Terminal and Browser.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.panels
"""

import os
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

    def test_the_zoom_pane_command_zooms_the_current_pane(self):
        target = 'panels:' + self.id().rsplit('.', 1)[-1][:24]
        self.s.tmux('split-window', '-d', '-t', target, SHELL)
        self.s.run_command('Zoom Pane')
        wait(lambda: self.s.tmux('display-message', '-p', '-t', target, '#{window_zoomed_flag}') == '1',
             'the Zoom Pane Command did not zoom the current Pane')
        self.s.run_command('Zoom Pane')
        wait(lambda: self.s.tmux('display-message', '-p', '-t', target, '#{window_zoomed_flag}') == '0',
             'the Zoom Pane Command did not show all the Panes again')

    @e2e('focus:terminal-browser')
    def test_the_split_pane_commands_split_the_current_pane_with_no_tmux_binding(self):
        # The sandbox's tmux server runs with no config, so no key of tmux's splits; Muxify runs split-window itself.
        target = 'panels:' + self.id().rsplit('.', 1)[-1][:24]
        panes = lambda: self.s.tmux('list-panes', '-t', target, '-F', '#{pane_left} #{pane_top}').splitlines()
        self.s.run_command('Split Pane Right')
        wait(lambda: len(panes()) == 2, 'the Split Pane Right Command did not split the current Pane')
        self.assertEqual(len({pane.split()[0] for pane in panes()}), 2, 'the new Pane is not beside the current one: %s' % panes())
        self.s.run_command('Split Pane Down')
        wait(lambda: len(panes()) == 3, 'the Split Pane Down Command did not split the current Pane')
        self.assertEqual(len({pane.split()[1] for pane in panes()}), 2, 'no new Pane is below the current one: %s' % panes())

    def test_the_split_pane_left_and_up_commands_put_the_new_pane_on_their_side_in_its_folder(self):
        # The sandbox's tmux server runs with no config, so no key of tmux's splits; Muxify runs split-window itself.
        geometry = lambda pane: [int(n) for n in self.s.tmux('display-message', '-p', '-t', pane, '#{pane_left} #{pane_top}').split()]
        folder = lambda pane: self.s.tmux('display-message', '-p', '-t', pane, '#{pane_current_path}')
        for command, side in [('Split Pane Left', 'left'), ('Split Pane Up', 'up')]:
            current = self.active_pane()
            path = os.path.realpath(self.s.root/('split-' + side))
            os.makedirs(path, exist_ok=True)
            self.s.tmux('respawn-pane', '-k', '-c', path, '-t', current, SHELL)
            wait(lambda: folder(current) == path, 'the current Pane is not in %s: %s' % (path, folder(current)))
            count = len(self.s.tmux('list-panes', '-t', self.window, '-F', '#{pane_id}').splitlines())
            self.s.run_command(command)
            wait(lambda: self.active_pane() != current, 'the %s Command did not split the current Pane' % command)
            new = self.active_pane()
            self.assertEqual(len(self.s.tmux('list-panes', '-t', self.window, '-F', '#{pane_id}').splitlines()), count + 1)
            (new_left, new_top), (left, top) = geometry(new), geometry(current)
            if side == 'left':
                self.assertTrue(new_left < left and new_top == top, 'the new Pane %s is not left of %s' % ((new_left, new_top), (left, top)))
            else:
                self.assertTrue(new_top < top and new_left == left, 'the new Pane %s is not above %s' % ((new_left, new_top), (left, top)))
            wait(lambda: folder(new) == path, 'the new Pane started in %s, not in %s' % (folder(new), path))

    def test_the_split_window_commands_add_a_pane_along_the_windows_whole_edge(self):
        # The sandbox's tmux server runs with no config; Muxify runs split-window -f itself. A normal split of the
        # current Pane would span only that Pane's width or height, not the Window's.
        fields = lambda target, format: [int(n) for n in self.s.tmux('display-message', '-p', '-t', target, format).split()]
        folder = lambda pane: self.s.tmux('display-message', '-p', '-t', pane, '#{pane_current_path}')
        for command, existing in [('Split Window Down', '-h'), ('Split Window Right', '-v')]:
            if command == 'Split Window Right':
                self.window = self.new_window('split-window-right')
            window = self.window
            current = self.active_pane()
            path = os.path.realpath(self.s.root/command.lower().replace(' ', '-'))
            os.makedirs(path, exist_ok=True)
            self.s.tmux('respawn-pane', '-k', '-c', path, '-t', current, SHELL)
            self.s.tmux('split-window', '-d', existing, '-t', current, SHELL)
            wait(lambda: folder(current) == path, 'the current Pane is not in %s: %s' % (path, folder(current)))
            self.s.run_command(command)
            wait(lambda: self.active_pane() != current, 'the %s Command did not split the Window' % command)
            new = self.active_pane()
            self.assertEqual(len(self.s.tmux('list-panes', '-t', window, '-F', '#{pane_id}').splitlines()), 3)
            width, height = fields(window, '#{window_width} #{window_height}')
            left, top, pane_width, pane_height = fields(new, '#{pane_left} #{pane_top} #{pane_width} #{pane_height}')
            if command == 'Split Window Down':
                self.assertTrue(left == 0 and pane_width == width and top + pane_height == height,
                                'the new Pane %s does not span the bottom of the %dx%d Window' % ((left, top, pane_width, pane_height), width, height))
            else:
                self.assertTrue(top == 0 and pane_height == height and left + pane_width == width,
                                'the new Pane %s does not span the right of the %dx%d Window' % ((left, top, pane_width, pane_height), width, height))
            wait(lambda: folder(new) == path, 'the new Pane started in %s, not in %s' % (folder(new), path))

    def test_the_equalize_panes_command_spreads_the_windows_panes_out_evenly(self):
        # The sandbox's tmux server runs with no config; Muxify runs select-layout -E itself.
        current = self.active_pane()
        self.s.tmux('split-window', '-d', '-h', '-t', current, SHELL)
        self.s.tmux('resize-pane', '-t', current, '-x', '30')
        widths = lambda: [int(n) for n in self.s.tmux('list-panes', '-t', self.window, '-F', '#{pane_width}').split()]
        wait(lambda: len(widths()) == 2 and abs(widths()[0] - widths()[1]) > 20, 'the Panes are not of unequal width: %s' % widths())
        self.s.run_command('Equalize Panes')
        wait(lambda: abs(widths()[0] - widths()[1]) <= 1, 'Equalize Panes did not spread the Panes out evenly: %s' % widths())

    @e2e('focus:terminal-browser')
    def test_keybind_splits_the_current_pane_only_while_the_terminal_has_focus(self):
        # split_pane_right acts only while the Terminal has Focus (ADR 0042); the driver performs it with no key.
        target = 'panels:' + self.id().rsplit('.', 1)[-1][:24]
        panes = lambda: self.s.tmux('list-panes', '-t', target, '-F', '#{pane_left} #{pane_top} #{pane_width} #{pane_height}').splitlines()
        self.assertFalse(self.s.keybind('no_such_action'), 'keybind acted on an unknown action name')
        self.s.act('press', 'Focus Browser')
        self.wait_focus('browser', 'Focus Browser did not give the Browser Focus')
        before = panes()
        self.assertFalse(self.s.keybind('split_pane_right'), 'split_pane_right acted while the Browser has Focus')
        time.sleep(SETTLE)
        self.assertEqual(panes(), before, 'split_pane_right changed the Panes while the Browser has Focus')
        self.s.act('press', 'Focus Terminal')
        self.wait_focus('terminal', 'Focus Terminal did not give the Terminal Focus')
        self.assertTrue(self.s.keybind('split_pane_right'), 'split_pane_right did not act while the Terminal has Focus')
        wait(lambda: len(panes()) == 2, 'split_pane_right did not split the current Pane')
        self.assertEqual(len({pane.split()[0] for pane in panes()}), 2, 'the new Pane is not beside the current one: %s' % panes())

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

    def surround_the_current_pane(self):
        """Splits the Window's Pane so that a Pane is left, right, above and below it, and keeps it active. Returns its
        id, the id of the Pane on each side, and the Window's Pane ids in tmux's order."""
        current = self.active_pane()
        sides = {side: self.s.tmux('split-window', '-d', '-P', '-F', '#{pane_id}', *flags, '-t', current, SHELL)
                 for side, flags in [('right', ['-h']), ('left', ['-h', '-b']), ('down', ['-v']), ('up', ['-v', '-b'])]}
        order = self.s.tmux('list-panes', '-t', self.window, '-F', '#{pane_id}').splitlines()
        self.assertEqual(len(order), 5, 'the Window does not have five Panes: %s' % order)
        return current, sides, order

    def active_pane(self):
        return self.s.tmux('display-message', '-p', '-t', self.window, '#{pane_id}')

    def test_the_select_pane_keybinds_select_the_pane_in_each_direction_with_no_tmux_binding(self):
        # The sandbox's tmux server runs with no config, so no key of tmux's selects a Pane; Muxify runs select-pane.
        current, sides, order = self.surround_the_current_pane()
        index = order.index(current)
        expected = {'select_pane_' + side: pane for side, pane in sides.items()}
        expected['select_pane_previous'] = order[(index - 1) % len(order)]
        expected['select_pane_next'] = order[(index + 1) % len(order)]
        self.s.act('press', 'Focus Terminal')
        self.wait_focus('terminal', 'Focus Terminal did not give the Terminal Focus')
        for action, pane in expected.items():
            self.s.tmux('select-pane', '-t', current)
            self.assertEqual(self.active_pane(), current)
            self.assertTrue(self.s.keybind(action), '%s did not act while the Terminal has Focus' % action)
            wait(lambda: self.active_pane() == pane,
                 '%s made %s active, not %s' % (action, self.active_pane(), pane))

    @e2e('focus:terminal-browser')
    def test_a_select_pane_keybind_leaves_the_active_pane_while_the_browser_has_focus(self):
        current, _, _ = self.surround_the_current_pane()
        self.s.act('press', 'Focus Browser')
        self.wait_focus('browser', 'Focus Browser did not give the Browser Focus')
        for action in ('select_pane_left', 'select_pane_next'):
            self.assertFalse(self.s.keybind(action), '%s acted while the Browser has Focus' % action)
        time.sleep(SETTLE)
        self.assertEqual(self.active_pane(), current, 'a select_pane action changed the active Pane while the Browser has Focus')
        self.s.act('press', 'Focus Terminal')
        self.wait_focus('terminal', 'Focus Terminal did not give the Terminal Focus')

    def wait_toggles(self, expected, message):
        values = lambda rs: {key: self.s.row(key, rs).get('accessibilityValue') for key in expected}
        return self.s.wait_rows(lambda rs: values(rs) == expected, '%s: %s' % (message, values(self.s.rows())))

    def test_maximize_marks_the_toggles_hides_the_rest_and_restore_shows_both_sides(self):
        self.s.act('press', 'Maximize Browser')
        self.wait_panels({'browser'}, 'Maximize Browser did not show the Browser alone')
        self.wait_toggles({'toggle-browser': 'maximized', 'toggle-terminal': 'hidden'},
                          'the toggles do not mark the Maximized Browser and the hidden Terminal')
        self.wait_options({'@muxify_maximize': 'browser', '@muxify_browser': 'on'},
                          'the tmux Window does not keep the toggles with the Browser Maximized')
        self.s.act('press', 'toggle-maximize')
        self.wait_panels({'sidebar', 'terminal', 'browser'}, 'Restore did not show what the toggles say')
        self.wait_toggles({'toggle-terminal': 'on', 'toggle-browser': 'on'}, 'the toggles kept a Maximize mark after Restore')
        self.wait_options({'@muxify_maximize': ''}, 'Maximize stayed on the tmux Window')

    @e2e('focus:terminal-browser')
    def test_maximize_belongs_to_its_window(self):
        other = self.new_window('maximize-other')
        self.s.show(self.window)
        self.s.act('press', 'Maximize Terminal')
        self.wait_panels({'terminal'}, 'Maximize Terminal did not hide the Sidebar')
        self.s.show(other)
        self.wait_panels({'sidebar', 'terminal', 'browser'}, 'a Window without Maximize does not show the Sidebar')
        self.s.show(self.window)
        self.wait_panels({'terminal'}, 'the Maximized Window did not hide the Sidebar again')
        self.s.act('press', 'toggle-maximize')
        self.wait_panels({'sidebar', 'terminal', 'browser'}, 'Restore did not show what the toggles say')

    @e2e('focus:terminal-browser')
    def test_focus_terminal_shows_a_hidden_terminal(self):
        self.s.act('press', 'toggle-terminal')
        self.wait_panels({'sidebar', 'browser'}, 'the Terminal toggle did not hide the Terminal')
        self.s.act('press', 'Focus Terminal')
        self.wait_panels({'sidebar', 'terminal', 'browser'}, 'Focus Terminal did not show the hidden Terminal')
        self.wait_options({'@muxify_browser': 'on'}, 'Focus Terminal did not turn the Terminal toggle on')
        self.wait_focus('terminal', 'Focus Terminal did not give the Terminal Focus')

    @e2e('focus:terminal-browser')
    def test_focus_browser_restores_a_maximized_terminal(self):
        self.s.act('press', 'Maximize Terminal')
        self.wait_panels({'terminal'}, 'Maximize Terminal did not show the Terminal alone')
        self.s.act('press', 'Focus Browser')
        self.wait_panels({'sidebar', 'terminal', 'browser'}, 'Focus Browser did not restore the Maximized Terminal')
        self.wait_options({'@muxify_maximize': '', '@muxify_browser': 'on'},
                          'Focus Browser did not restore the toggles on the tmux Window')
        self.wait_focus('browser', 'Focus Browser did not give the Browser Focus')

    @e2e('focus:terminal-browser')
    def test_toggle_focus_moves_focus_between_the_terminal_and_the_browser(self):
        self.s.act('press', 'Focus Terminal')
        self.wait_focus('terminal', 'Focus Terminal did not give the Terminal Focus')
        self.s.act('press', 'Toggle Focus')
        self.wait_focus('browser', 'Toggle Focus did not move Focus from the Terminal to the Browser')
        self.s.act('press', 'Toggle Focus')
        self.wait_focus('terminal', 'Toggle Focus did not move Focus from the Browser to the Terminal')

    def wait_focus(self, side, message):
        def has_focus():
            responders = self.s.driver('responder')['responders']
            return any(name.startswith(FOCUS_CLASSES[side]) for name in responders)
        wait(has_focus, message)

    @e2e('focus:terminal-browser')
    def test_the_focus_marker_follows_focus_while_both_sides_show(self):
        markers = lambda rs: {side for side in ('terminal', 'browser') if self.s.has('focus-marker-' + side, rs)}
        self.s.act('press', 'Focus Terminal')
        self.wait_focus('terminal', 'Focus Terminal did not give the Terminal Focus')
        time.sleep(SETTLE)
        self.assertEqual(markers(None), set(), 'the Focus marker shows without ui.focus_marker')
        config = self.s.root/'config/muxify/config.yaml'
        self.addCleanup(config.unlink, missing_ok=True)
        config.write_text('ui:\n  focus_marker: true\n')
        self.s.wait_rows(lambda rs: markers(rs) == {'terminal'}, 'the Focus marker is not on the Terminal: %s' % markers(None))
        self.s.act('press', 'Focus Browser')
        self.wait_focus('browser', 'Focus Browser did not give the Browser Focus')
        self.s.wait_rows(lambda rs: markers(rs) == {'browser'}, 'the Focus marker did not move to the Browser: %s' % markers(None))
        self.s.act('press', 'Focus Terminal')
        self.s.wait_rows(lambda rs: markers(rs) == {'terminal'}, 'the Focus marker did not move back to the Terminal: %s' % markers(None))
        tab = next(key for key in self.s.ids(self.s.rows()) if key.startswith('browser-tab-title-'))
        self.s.act('click', tab)
        self.wait_focus('browser', 'a click on a Browser Tab did not give the Browser Focus')
        self.s.wait_rows(lambda rs: markers(rs) == {'browser'}, 'the Focus marker did not follow a click on a Tab: %s' % markers(None))
        self.s.act('press', 'Focus Terminal')
        self.s.wait_rows(lambda rs: markers(rs) == {'terminal'}, 'the Focus marker did not move back to the Terminal: %s' % markers(None))
        self.s.act('press', 'toggle-browser')
        self.wait_panels({'sidebar', 'terminal'}, 'the Browser toggle did not hide the Browser')
        self.s.act('press', 'toggle-browser')
        seen = []
        wait(lambda: seen.append(markers(self.s.rows())) or seen[-1] == {'browser'},
             'the Focus marker did not reach the opened Browser: %s' % seen)
        self.assertNotIn({'terminal'}, seen, 'the Focus marker showed the Terminal while Focus moved to the opened Browser')
        self.s.act('press', 'toggle-terminal')
        self.wait_panels({'sidebar', 'browser'}, 'the Terminal toggle did not hide the Terminal')
        self.s.wait_rows(lambda rs: markers(rs) == set(), 'the Focus marker shows on the Browser alone: %s' % markers(None))
        self.s.act('press', 'toggle-terminal')
        self.wait_panels({'sidebar', 'terminal', 'browser'}, 'the Terminal toggle did not show the Terminal again')

    @e2e('focus:terminal-browser')
    def test_closing_a_tab_gives_the_browser_focus(self):
        self.new_window('close-tab', pages=PAGE + ' ' + PAGE + '-second')
        self.s.act('press', 'Focus Terminal')
        self.wait_focus('terminal', 'Focus Terminal did not give the Terminal Focus')
        titles = lambda rs: [key for key in self.s.ids(rs) if key.startswith('browser-tab-title-')]
        self.assertEqual(len(titles(None)), 2, 'the Browser does not show its two Tabs: %s' % titles(None))
        # Only the active Tab shows its close button.
        self.s.act('press', next(key for key in self.s.ids(self.s.rows()) if key.startswith('browser-tab-close-')))
        self.s.wait_rows(lambda rs: len(titles(rs)) == 1, 'the close button did not close its Tab')
        self.wait_focus('browser', 'closing a Tab did not give the Browser Focus')

    @e2e('focus:terminal-browser')
    def test_showing_another_tab_keeps_the_browser_focus(self):
        self.new_window('switch-tab', pages=PAGE + ' ' + PAGE + '-2 ' + PAGE + '-3')
        self.s.act('press', 'Focus Browser')
        self.wait_focus('browser', 'Focus Browser did not give the Browser Focus')
        self.s.act('press', 'Show Next Tab')
        self.wait_focus('browser', 'Show Next Tab took Focus from the Browser')
        self.s.act('press', 'Close Tab')
        self.wait_focus('browser', 'Close Tab took Focus from the Browser')

    @e2e('focus:terminal-browser')
    def test_clicking_a_toolbar_button_gives_the_browser_focus(self):
        self.new_window('reload-click')
        self.s.act('press', 'Focus Terminal')
        self.wait_focus('terminal', 'Focus Terminal did not give the Terminal Focus')
        self.s.act('click', 'browser-reload')
        self.wait_focus('browser', 'a click on Reload left Focus in the Terminal')

    @e2e('focus:terminal-browser')
    def test_clicking_the_address_field_keeps_focus_in_it(self):
        self.new_window('address-click')
        self.s.act('press', 'Focus Terminal')
        self.wait_focus('terminal', 'Focus Terminal did not give the Terminal Focus')
        self.s.act('click', 'browser-address')
        in_field = lambda: [name for name in self.s.driver('responder')['responders'] if name.endswith('FieldEditor')]
        wait(in_field, 'a click on the address field did not give it Focus: %s' % self.s.driver('responder')['responders'])
        time.sleep(SETTLE)
        self.assertTrue(in_field(), 'the page took Focus from the address field: %s' % self.s.driver('responder')['responders'])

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


FOCUS_CLASSES = {'terminal': ('TerminalSurfaceView',), 'browser': ('WKWebView', 'WKContentView', 'NSTextView')}


def horizontal(row):
    """(left, right) of a dump row's accessibilityFrame, in screen points."""
    x, _, width, _ = map(float, re.findall(r'-?[\d.]+', row['accessibilityFrame']))
    return x, x + width


if __name__ == '__main__':
    unittest.main()
