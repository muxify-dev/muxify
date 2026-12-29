"""The shell of the App Window: the menu bar, the frames of the App Window's parts, and the behaviours of the windows.

The menu bar and the frames are records of the SwiftUI shell: `fixtures/app_window_menu_bar.txt` and PARTS. Another
shell must match them. The driver reads the menu bar while the app stays in the background, so the record has what
each menu holds before it opens: AppKit adds some items, such as View › Enter Full Screen, only while a menu opens in
the active app.

The focused App Window changes only through a choice of Environment while the app is in the background, so the Show
Panes check opens a Remote App Window. Its SSH fixture runs remote commands locally, so the Remote Environment's tmux
server is the Sandbox server.
"""

import difflib
import os
import re
import shlex
import signal
import subprocess
import time
import unittest

from scripts.verify.sandbox import REPO, Sandbox, alive, wait, e2e, scaled

MENU_BAR = REPO/'scripts/verify/fixtures/app_window_menu_bar.txt'
LAUNCH_ARGS = ['-sidebarVisible', 'YES']
# The App Window's size at launch, at which PARTS were recorded.
WINDOW_SIZE = (1500, 920)
# The frame of each part with the Browser shown: x, y, width and height in points from the App Window's top left corner.
PARTS = {
    'traffic-light-close': (8, 8, 16, 16),
    'traffic-light-minimize': (31, 8, 16, 16),
    'traffic-light-zoom': (54, 8, 16, 16),
    'header-bar': (0, 0, 1500, 30),
    'sidebar-panel': (0, 0, 260, 920),
    'terminal-panel': (261, 30, 681, 890),
    'browser-panel': (943, 0, 558, 920),
}
KEYS = {'\r': '↩', '\t': '⇥', '\x1b': '⎋', ' ': 'Space', '\x08': '⌫', '\x7f': '⌫', '': '↑', '': '↓',
        '': '←', '': '→', '': '⌦'}
MODIFIERS = [('function', 'fn'), ('control', '⌃'), ('option', '⌥'), ('shift', '⇧'), ('command', '⌘')]
# Items that AppKit adds to the Edit menu only when an OS setting is on, such as Apple Intelligence for Writing Tools.
# Their titles and states follow that setting too, as Start Dictation becomes Start Dictation… when Dictation is on.
SYSTEM_ITEMS = [('Edit', 'Writing Tools'), ('Edit', 'Start Dictation')]
# Items of the app whose enabled state AppKit sets: Show All is enabled only while an app is hidden, and Hide only in a
# regular app, which the Sandbox's app is not.
SYSTEM_STATE = [('Muxify', 'Show All'), ('Muxify', 'Hide Muxify')]
# The grants that macOS checks for the Session Helper (ADR 0108), each a row of the Permissions window.
GRANTS = ['local-network', 'accessibility', 'full-disk']


def shortcut(item):
    """The key equivalent as the menu shows it, such as ⇧⌘N. AppKit reads an upper-case letter as the letter with ⇧."""
    key, modifiers = item['key'], set(item['modifiers'])
    if not key:
        return ''
    if key.isalpha() and key.isupper():
        key, modifiers = key.lower(), modifiers | {'shift'}
    code = ord(key[0])
    name = 'F%d' % (code - 0xF703) if 0xF704 <= code <= 0xF726 else KEYS.get(key, key.upper())
    return ''.join(symbol for flag, symbol in MODIFIERS if flag in modifiers) + name


def menu_lines(items, path=()):
    """A line for each item that the user sees, in order, named by its title path, such as
    `File › New Muxify Window | ⇧⌘N`, with `disabled`, `checked`, `mixed` or `alternate` after it. A separator is `---`.
    The items and states that the OS sets, SYSTEM_ITEMS and SYSTEM_STATE, have no line and no `disabled`."""
    lines = []
    # AppKit adds Writing Tools with a separator after it, which is not in the record either.
    after_system_item = False
    for item in items:
        if item.get('hidden'):
            continue
        if item.get('separator'):
            if not after_system_item:
                lines.append(' › '.join(path + ('---',)))
            after_system_item = False
            continue
        here = path + (item['title'],)
        if any(here[:-1] == system[:-1] and here[-1].startswith(system[-1]) for system in SYSTEM_ITEMS):
            after_system_item = True
            continue
        after_system_item = False
        enabled = item['enabled'] or here in SYSTEM_STATE
        words = [' › '.join(here), shortcut(item), '' if enabled else 'disabled',
                 {'on': 'checked', 'mixed': 'mixed'}.get(item['state'], ''), 'alternate' if item['alternate'] else '']
        lines.append(' | '.join(word for word in words if word))
        # macOS fills Services with the services of the apps on this Mac.
        if 'items' in item and here[1:] != ('Services',):
            lines += menu_lines(item['items'], here)
    return lines


def rect(row):
    """x, y, width and height of a dump row's accessibilityFrame, in screen points from the bottom left."""
    return tuple(map(float, re.findall(r'-?[\d.]+', row['accessibilityFrame'])))


class AppWindow(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = s = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(s.teardown)
        home = s.root/'remote-home'
        home.mkdir()
        remote_tmp = s.root/'remote-tmp'
        remote_tmp.mkdir()
        (s.root/'config/muxify/config.yaml').write_text(
            'command_palettes:\n'
            '  - name: Commands\n    keybinding: cmd+shift+p\n    sources: [commands]\n'
            '  - name: Go to…\n    keybinding: cmd+p\n    sources: [topics, sessions]\n'
            'remote_environments:\n  - name: Fixture\n    host: unused\n    username: unused\n')
        fake = s.root/'ssh'
        fake.write_text('''#!/bin/bash
unset TMUX TMUX_PANE XDG_CONFIG_HOME XDG_STATE_HOME
export TMUX_TMPDIR=%s TMPDIR=%s HOME=%s
for arg do
    if [ "$arg" = -O ]; then exit 0; fi
    if [ "$arg" = -tt ]; then exec 2>&1; fi
    command=$arg
done
exec /bin/sh -c "$command"
''' % tuple(shlex.quote(str(p)) for p in [s.root/'tmux', remote_tmp, home]))
        fake.chmod(0o755)
        s.app_env['MUXIFY_TEST_SSH'] = str(fake)
        cls.window = s.tmux('new-session', '-d', '-P', '-F', '#{window_id}', '-s', 'app-window', '-c', str(s.root), '/bin/sh')
        s.launch(LAUNCH_ARGS)

    def setUp(self):
        # Checks open App Windows, a Remote App Window and Settings, or quit: each check starts from one Local App Window.
        windows = self.windows() if alive(self.s.pid) else []
        if len(windows) != 1 or self.environment(windows[0]) != 'Local':
            self.relaunch()
            windows = self.windows()
            self.assertEqual([self.environment(window) for window in windows], ['Local'], 'the app did not start on one Local App Window')

    def relaunch(self):
        if alive(self.s.pid):
            self.s.restart_app(LAUNCH_ARGS)
        else:
            self.s.launch(LAUNCH_ARGS)

    def windows(self, rows=None):
        """The rows of each window: its AXWindow row and the rows after it in the dump, up to the next window's."""
        windows = []
        for row in self.s.rows() if rows is None else rows:
            if row.get('accessibilityRole') == 'AXWindow':
                windows.append([])
            if windows:
                windows[-1].append(row)
        return windows

    def app_windows(self, rows=None):
        return [window for window in self.windows(rows) if self.s.has('header-bar', window)]

    def environment(self, window):
        return self.s.row('header-environment-selector', window).get('accessibilityValue')

    def item(self, *path):
        """The menu bar item at the title path, or None."""
        item = {'items': self.s.act('menus')['menus']}
        for title in path:
            item = next((each for each in item.get('items', []) if each.get('title') == title), None)
            if item is None:
                return None
        return item

    def choose_if_shown(self, *path):
        """Chooses the menu item when the app runs and the menu has it, as a clean-up that puts a toggle back."""
        if alive(self.s.pid) and self.item(*path):
            self.s.act('menu', path=list(path))

    @e2e('drawing:shell')
    def test_the_window_parts_are_where_the_swiftui_shell_put_them(self):
        self.addCleanup(self.choose_if_shown, 'Browser', 'Hide Browser')
        # The item is enabled once the App Window has its current Window, which can come after the launch returns.
        wait(lambda: (self.item('Browser', 'Show Browser') or {}).get('enabled'), 'Browser › Show Browser is not enabled', seconds=10)
        self.s.act('menu', path=['Browser', 'Show Browser'])
        for name, row in [
            ('with the Browser shown, each part is where it was recorded', self.parts_are_where_they_were_recorded),
            ('with the Terminal hidden, the Browser starts at the Sidebar edge', self.the_browser_alone_starts_at_the_sidebar_edge),
        ]:
            with self.subTest(name):
                row()

    def the_browser_alone_starts_at_the_sidebar_edge(self):
        self.s.act('press', 'toggle-terminal')
        self.addCleanup(lambda: alive(self.s.pid) and not self.s.has('terminal-panel') and self.s.act('press', 'toggle-terminal'))
        rs = self.s.wait_rows(lambda rs: self.s.has('browser-panel', rs) and not self.s.has('terminal-panel', rs),
                              'the Terminal toggle did not hide the Terminal')
        sidebar_x, _, sidebar_width, _ = rect(self.s.row('sidebar-panel', rs))
        browser_x = rect(self.s.row('browser-panel', rs))[0]
        self.assertLess(abs(browser_x - (sidebar_x + sidebar_width)), 3, 'the Browser starts at %.0f, not at the Sidebar edge %.0f'
                        % (browser_x, sidebar_x + sidebar_width))
        self.s.act('press', 'toggle-terminal')
        self.s.wait_rows(lambda rs: self.s.has('terminal-panel', rs), 'the Terminal toggle did not show the Terminal again')

    def parts_are_where_they_were_recorded(self):
        recorded = dict(PARTS, **{'App Window size': WINDOW_SIZE})
        shown = {}
        differences = lambda: [key for key, value in recorded.items()
                               if key not in shown or any(abs(a - b) > .5 for a, b in zip(shown[key], value))]

        def placed():
            window = self.app_windows()[0]
            x, y, width, height = rect(window[0])
            shown.clear()
            shown['App Window size'] = (width, height)
            for key in PARTS:
                if self.s.has(key, window):
                    left, bottom, part_width, part_height = rect(self.s.row(key, window))
                    shown[key] = (left - x, y + height - bottom - part_height, part_width, part_height)
            return not differences()
        wait(placed, lambda: 'the App Window parts are not where they were recorded:\n' + '\n'.join(
            '%s: recorded %s, shown %s' % (key, recorded[key], shown.get(key, 'nothing')) for key in differences()), seconds=10)

    @e2e('seam:macos')
    def test_the_menu_bar_matches_its_record_and_each_item_that_opens_a_window_opens_it_once(self):
        for name, row in [
            ('the menu bar matches the record of the SwiftUI shell', self.menu_bar_matches_its_record),
            ('File › New Muxify Window opens a second App Window', self.new_muxify_window_opens_an_app_window),
            ('Muxify › Settings… opens one Settings window on two presses', self.settings_opens_one_window),
            ('Muxify › Permissions… opens a row for each grant', self.permissions_opens_a_row_for_each_grant),
        ]:
            with self.subTest(name):
                row()

    def menu_bar_matches_its_record(self):
        self.s.show(self.window)
        record = MENU_BAR.read_text().splitlines()
        shown = []

        def matches():
            shown[:] = menu_lines(self.s.act('menus')['menus'])
            return shown == record
        wait(matches, lambda: 'the menu bar differs from %s in each item below:\n%s' % (MENU_BAR.name, '\n'.join(
            difflib.unified_diff(record, shown, 'record', 'menu bar', lineterm='', n=0))), seconds=10)

    def new_muxify_window_opens_an_app_window(self):
        before = len(self.app_windows())
        self.s.act('menu', path=['File', 'New Muxify Window'])

        def close_new():
            # Either App Window can be in front, so a click at the close button could land on the other one: the press
            # goes to this App Window's own button.
            for window in self.app_windows()[before:]:
                self.s.act('press', 'traffic-light-close', window=int(window[0]['windowNumber']))
            wait(lambda: len(self.app_windows()) == before, 'the new App Window did not close')
        self.addCleanup(close_new)
        wait(lambda: len(self.app_windows()) == before + 1,
             lambda: 'New Muxify Window left %d App Windows, not %d' % (len(self.app_windows()), before + 1))

    def settings_windows(self):
        return [window[0].get('accessibilityTitle') for window in self.windows()
                if not self.s.has('header-bar', window) and not self.s.has('permissions-header', window)]

    def settings_opens_one_window(self):
        # The row counts the Settings windows from none, so a Settings window that is open already starts the app again.
        if self.settings_windows():
            self.relaunch()
        self.s.act('menu', path=['Muxify', 'Settings…'])
        wait(lambda: len(self.settings_windows()) == 1, lambda: 'Settings… opened %s' % self.settings_windows())
        self.s.act('menu', path=['Muxify', 'Settings…'])
        # absence: the second Settings… opens no second window.
        time.sleep(scaled(2))
        self.assertEqual(len(self.settings_windows()), 1, 'a second Settings… opened another window: %s' % self.settings_windows())

    def permissions_opens_a_row_for_each_grant(self):
        # A verify run never checks the grants itself, which would prompt for the Session Helper's own grant: the row
        # reads the window only. SessionHelperTests.testCheckPrintsOneLineForEachGrant proves the helper's check.
        self.s.act('menu', path=['Muxify', 'Permissions…'])
        rows = self.s.wait_rows(lambda rs: self.s.has('permissions-header', rs), 'Permissions… opened no window')
        missing = [grant for grant in GRANTS if not self.s.has('permissions-row-' + grant, rows)
                   or not self.s.has('permissions-open-settings-' + grant, rows)]
        self.assertEqual(missing, [], 'no row or no Open System Settings button for these grants')
        for key in ['permissions-request-accessibility', 'permissions-check-again', 'permissions-on-first-use']:
            self.assertTrue(self.s.has(key, rows), key + ' is missing')

    @e2e('seam:macos')
    def test_each_way_to_quit_ends_the_app_and_a_quit_keeps_the_app_windows_for_the_relaunch(self):
        for name, row in [
            ('closing the last App Window quits the app', self.closing_the_last_app_window_quits),
            ('the quit keybind in the Terminal quits the app and detaches its Client', self.quit_keybind_quits),
            ('a quit keeps the App Windows and their sizes for the relaunch', self.quit_keeps_the_app_windows),
        ]:
            with self.subTest(name):
                self.setUp()
                row()

    def closing_the_last_app_window_quits(self):
        app = self.s.pid
        self.s.act('press', 'traffic-light-close')
        wait(lambda: not alive(app), 'the app still runs after its last App Window closed', 20)

    def quit_keybind_quits(self):
        # The Client attaches first, and its Pane gets a Terminal when tmux has told it the layout.
        self.s.wait_rows(lambda rows: self.s.has('native-pane', rows), 'the app shows no Pane')
        # The driver performs the keybind on the Terminal itself, as its key does, so libghostty calls back inside it.
        self.s.act('binding', text='quit')
        wait(lambda: not alive(self.s.pid), 'the app did not quit in 15 s; see driver/stall-*.txt for its main thread', 15)
        self.assertEqual(self.s.tmux('list-clients').strip(), '', 'the quit left the Terminal\'s Client attached')

    def quit_keeps_the_app_windows(self):
        """Each App Window comes back with its size and its own show switches (ADR 0158)."""
        subprocess.run(['defaults', 'write', self.s.bundle_id, 'NSQuitAlwaysKeepsWindows', '-bool', 'YES'], check=True)
        self.addCleanup(self.forget_the_app_windows)
        self.s.regular_app = True
        self.addCleanup(setattr, self.s, 'regular_app', False)
        # The app reads the setting when it starts.
        self.relaunch()
        # Sizes, not places: a window manager can move the windows of a regular app.
        shown = lambda: sorted((rect(window[0])[2:], self.environment(window)) for window in self.app_windows())
        self.s.act('menu', path=['File', 'New Muxify Window'])
        wait(lambda: len(shown()) == 2, 'New Muxify Window opened no second App Window')
        # A new App Window has WINDOW_SIZE, so only a restored one has another size.
        self.s.act('window_size', width=1300, height=700)
        both_local = [((1300, 700), 'Local'), (WINDOW_SIZE, 'Local')]
        wait(lambda: shown() == both_local, lambda: 'the App Windows are %s, not %s' % (shown(), both_local))
        resized = next(window[0] for window in self.app_windows() if rect(window[0])[2:] == (1300, 700))
        self.s.act('action', 'header-environment-selector', 'Show Fixture', window=int(resized['windowNumber']))
        self.wait_for_fixture_in_the_resized_window(shown, 'after Show Fixture')
        # A SIGTERM leaves no saved windows; a quit through AppKit saves them.
        self.s.quit()
        self.s.launch(LAUNCH_ARGS, fresh=False)
        self.wait_for_fixture_in_the_resized_window(shown, 'after the relaunch')

    def wait_for_fixture_in_the_resized_window(self, shown, when):
        """The resized App Window shows Local and Fixture, whose count its selector says, and the other only Local."""
        def kept():
            windows = shown()
            return ([size for size, _ in windows] == [(1300, 700), WINDOW_SIZE]
                    and re.match(r'(.+, )?2 Environments\b', windows[0][1]) and windows[1][1] == 'Local')
        wait(kept, lambda: '%s the App Windows are %s: not the 1300 x 700 one on 2 Environments and the other on Local' % (when, shown()))

    def forget_the_app_windows(self):
        """Stops the app and deletes what it kept, so that the next check starts on one App Window that shows Local."""
        if alive(self.s.pid):
            os.kill(self.s.pid, signal.SIGKILL)
            wait(lambda: not alive(self.s.pid), 'the app still runs after SIGKILL', seconds=5)
        for key in ('NSQuitAlwaysKeepsWindows', 'shownLocalEnvironment', 'shownRemoteEnvironments', 'selectedEnvironment'):
            # A key that the app did not write is not there to delete.
            subprocess.run(['defaults', 'delete', self.s.bundle_id, key], capture_output=True)
