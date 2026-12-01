"""The shell of the App Window: the menu bar, the frames of the App Window's parts, and the behaviours of the windows.

The menu bar and the frames are records of the SwiftUI shell: `fixtures/app_window_menu_bar.txt` and PARTS. Another
shell must match them. The driver reads the menu bar while the app stays in the background, so the record has what
each menu holds before it opens: AppKit adds some items, such as View › Enter Full Screen, only while a menu opens in
the active app.

The focused App Window changes only through a choice of Environment while the app is in the background, so the Show
Panes check opens a Remote App Window. Its SSH fixture runs remote commands locally, so the Remote Environment's tmux
server is the Sandbox server.

A double-click on the header's empty space, or on the Browser tab strip's, does what the macOS setting of a title bar's double-click says. Each of
those checks launches with the setting as an argument, so none depends on the user's own setting, and relaunches with
the suite's arguments after it.
"""

import difflib
import json
import re
import shlex
import subprocess
import time
import unittest

from scripts.verify.sandbox import REPO, Sandbox, alive, wait

MENU_BAR = REPO/'scripts/verify/fixtures/app_window_menu_bar.txt'
LAUNCH_ARGS = ['-sidebarVisible', 'YES']
# The macOS setting of a title bar's double-click, from the launch, so no check depends on the user's own setting.
DOUBLE_CLICK = '-AppleActionOnDoubleClick'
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
# Items of the app whose enabled state AppKit sets from other apps: Show All is enabled only while an app is hidden.
SYSTEM_STATE = [('Muxify', 'Show All')]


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
    for item in items:
        if item.get('hidden'):
            continue
        if item.get('separator'):
            lines.append(' › '.join(path + ('---',)))
            continue
        here = path + (item['title'],)
        if any(here[:-1] == system[:-1] and here[-1].startswith(system[-1]) for system in SYSTEM_ITEMS):
            continue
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


def visible_frames():
    """x, y, width and height of each screen's visible frame, without the menu bar and the Dock, in the space of
    accessibilityFrame: what a zoomed window fills."""
    script = ('ObjC.import("AppKit"); JSON.stringify(ObjC.unwrap($.NSScreen.screens).map(s => {const f = s.visibleFrame;'
              ' return [f.origin.x, f.origin.y, f.size.width, f.size.height]}))')
    return [tuple(frame) for frame in json.loads(subprocess.run(['osascript', '-l', 'JavaScript', '-e', script],
                                                                check=True, capture_output=True, text=True).stdout)]


def same_frame(a, b):
    return all(abs(x - y) <= 1 for x, y in zip(a, b))


# The controls on the header's right, from the first; the header's empty space ends at the first that shows.
RIGHT_CONTROLS = ['update-button', 'toggle-git-view', 'header-environment-selector', 'toggle-maximize', 'toggle-sidebar',
                  'toggle-terminal', 'toggle-browser']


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

    def relaunch(self, *args):
        if alive(self.s.pid):
            self.s.restart_app(LAUNCH_ARGS + list(args))
        else:
            self.s.launch(LAUNCH_ARGS + list(args))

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

    def test_the_menu_bar_matches_the_record_of_the_swiftui_shell(self):
        self.s.show(self.window)
        record = MENU_BAR.read_text().splitlines()
        shown = []

        def matches():
            shown[:] = menu_lines(self.s.act('menus')['menus'])
            return shown == record
        wait(matches, lambda: 'the menu bar differs from %s in each item below:\n%s' % (MENU_BAR.name, '\n'.join(
            difflib.unified_diff(record, shown, 'record', 'menu bar', lineterm='', n=0))), seconds=10)

    def test_the_sidebar_item_names_what_choosing_it_does(self):
        self.assertIsNotNone(self.item('View', 'Hide Sidebar'), 'the View menu has no Hide Sidebar while the Sidebar shows')
        self.addCleanup(self.choose_if_shown, 'View', 'Show Sidebar')
        titles = lambda: [each.get('title') for each in self.item('View')['items']]
        self.s.act('menu', path=['View', 'Hide Sidebar'])
        wait(lambda: not self.s.has('sidebar-panel') and self.item('View', 'Show Sidebar') and not self.item('View', 'Hide Sidebar'),
             lambda: 'after Hide Sidebar the View menu has %s' % titles())
        self.s.act('menu', path=['View', 'Show Sidebar'])
        wait(lambda: self.s.has('sidebar-panel') and self.item('View', 'Hide Sidebar') and not self.item('View', 'Show Sidebar'),
             lambda: 'after Show Sidebar the View menu has %s' % titles())

    def test_the_show_panes_check_follows_the_focused_app_window(self):
        for key in ['selectedEnvironment', 'panesVisible']:
            self.addCleanup(subprocess.run, ['defaults', 'delete', self.s.bundle_id, key], capture_output=True)
        self.relaunch('-selectedEnvironment', 'Fixture')
        environments = lambda: [self.environment(window) for window in self.app_windows()]
        wait(lambda: len(environments()) == 1 and 'Fixture' in (environments()[0] or ''),
             lambda: 'the app did not start on one Remote App Window: %s' % environments())
        # The Local App Window that the link opens stays behind, and the Remote App Window keeps focus.
        self.s.select(self.window)
        wait(lambda: len(self.app_windows()) == 2, 'the select link opened no Local App Window')
        self.assertEqual(self.item('View', 'Show Panes')['state'], 'off', 'Show Panes is checked before it is chosen')
        self.s.act('menu', path=['View', 'Show Panes'])
        wait(lambda: self.item('View', 'Show Panes')['state'] == 'on', 'Show Panes is not checked after it is chosen')
        # A second link brings the Local App Window forward and focuses it.
        self.s.select(self.window)
        wait(lambda: self.item('View', 'Show Panes')['state'] == 'off',
             'Show Panes stays checked after the Local App Window takes focus from the Remote App Window')

    def test_the_window_parts_are_where_the_swiftui_shell_put_them(self):
        self.addCleanup(self.choose_if_shown, 'Browser', 'Hide Browser')
        self.s.act('menu', path=['Browser', 'Show Browser'])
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

    def test_new_muxify_window_opens_a_second_app_window(self):
        self.s.act('menu', path=['File', 'New Muxify Window'])
        wait(lambda: len(self.app_windows()) == 2,
             lambda: 'New Muxify Window left %d App Windows' % len(self.app_windows()))

    def test_a_select_link_acts_in_the_app_window_and_opens_no_other(self):
        window = self.s.tmux('new-session', '-d', '-P', '-F', '#{window_id}', '-s', 'linked', '-c', str(self.s.root), '/bin/sh')
        self.addCleanup(self.s.tmux_ok, 'kill-session', '-t', 'linked')
        self.addCleanup(self.s.show, self.window)
        self.s.show(window)
        time.sleep(2)
        self.assertEqual(len(self.app_windows()), 1, 'the select link opened another App Window')

    def test_settings_opens_one_settings_window_on_two_presses(self):
        others = lambda: [window[0].get('accessibilityTitle') for window in self.windows()
                          if not self.s.has('header-bar', window)]
        self.s.act('menu', path=['Muxify', 'Settings…'])
        wait(lambda: len(others()) == 1, lambda: 'Settings… opened %s' % others())
        self.s.act('menu', path=['Muxify', 'Settings…'])
        time.sleep(2)
        self.assertEqual(len(others()), 1, 'a second Settings… opened another window: %s' % others())

    def test_closing_the_last_app_window_quits_the_app(self):
        app = self.s.pid
        self.s.act('press', 'traffic-light-close')
        wait(lambda: not alive(app), 'the app still runs after its last App Window closed', 20)

    def test_app_windows_and_their_frames_come_back_after_a_relaunch(self):
        subprocess.run(['defaults', 'write', self.s.bundle_id, 'NSQuitAlwaysKeepsWindows', '-bool', 'YES'], check=True)
        self.addCleanup(subprocess.run, ['defaults', 'delete', self.s.bundle_id, 'NSQuitAlwaysKeepsWindows'], capture_output=True)
        self.relaunch()
        frames = lambda: sorted(window[0]['accessibilityFrame'] for window in self.app_windows())
        self.s.act('menu', path=['File', 'New Muxify Window'])
        kept = wait(lambda: (lambda shown: shown if len(shown) == 2 else None)(frames()),
                    'New Muxify Window opened no second App Window')
        # A SIGTERM leaves no saved windows; a quit through AppKit saves them.
        self.s.quit()
        self.s.launch(LAUNCH_ARGS, fresh=False)
        wait(lambda: frames() == kept, lambda: 'after the relaunch the App Windows are %s, not %s' % (frames(), kept))

    # A double-click on the header's empty space acts as on a Mac title bar, as the macOS setting says.

    def relaunch_with_double_click(self, setting):
        """Relaunches the app with the double-click setting `setting`, and puts the suite's launch arguments back after
        the check."""
        self.addCleanup(self.relaunch)
        self.relaunch(DOUBLE_CLICK, setting)
        windows = self.app_windows()
        self.assertEqual(len(windows), 1, 'the app did not start on one App Window')
        return windows[0]

    def frame(self, window=None):
        return rect((window or self.app_windows()[0])[0])

    def header_gap(self, window):
        """The middle of the header's empty space, from the dumped frames: between the right edge of the last Window
        list element and the left edge of the first right-hand control, at the header's vertical middle. The drag area
        spans the controls as well, so its own frame does not tell where the empty space is."""
        header = rect(self.s.row('header-bar', window))
        lefts = [rect(row) for row in window if row.get('accessibilityIdentifier', '').startswith('header-window-')
                 or row.get('accessibilityIdentifier') == 'header-session-name']
        left = max(x + width for x, _, width, _ in lefts) if lefts else header[0] + 80
        right = min(rect(self.s.row(key, window))[0] for key in RIGHT_CONTROLS if self.s.has(key, window))
        self.assertGreater(right - left, 20, 'the header has no empty space between %s and %s' % (left, right))
        return [(left + right) / 2, header[1] + header[3] / 2]

    def double_click_header(self, window=None):
        point = self.header_gap(window or self.app_windows()[0])
        self.s.act('click', count=2, at=point)
        return point

    def visible_frame(self, frame):
        x, y, width, height = frame
        middle = (x + width / 2, y + height / 2)
        return next(screen for screen in visible_frames()
                    if screen[0] <= middle[0] <= screen[0] + screen[2] and screen[1] <= middle[1] <= screen[1] + screen[3])

    def wait_frame(self, expected, message, window_index=0):
        return wait(lambda: same_frame(self.frame(self.app_windows()[window_index]), expected),
                    lambda: '%s: the App Window is at %s, not %s' % (message, self.frame(), expected), 10)

    def zoom_by_header(self):
        """Zooms the App Window by a double-click on the header's empty space, and returns its frame from before."""
        before = self.frame()
        visible = self.visible_frame(before)
        self.assertFalse(same_frame(before, visible), 'the App Window already fills the screen, so a zoom shows nothing')
        self.double_click_header()
        self.wait_frame(visible, 'a double-click on the header did not zoom the App Window to the screen')
        return before

    def test_a_double_click_on_the_header_zooms_the_app_window_and_a_second_restores_it(self):
        self.relaunch_with_double_click('Maximize')
        before = self.zoom_by_header()
        self.double_click_header()
        self.wait_frame(before, 'a second double-click on the header did not restore the App Window')

    def test_a_double_click_on_the_session_name_zooms_the_app_window_and_a_second_restores_it(self):
        window = self.relaunch_with_double_click('Maximize')
        self.s.wait_rows(lambda rs: self.s.has('header-session-name', rs), 'the header shows no Session name')
        name = self.s.row('header-session-name')
        # The drag area in front of the name leaves its tooltip and its row.
        self.assertEqual(name.get('accessibilityHelp'), name.get('accessibilityValue'),
                         'the Session name lost its tooltip: %s' % name)
        before = self.frame(window)
        visible = self.visible_frame(before)
        self.assertFalse(same_frame(before, visible), 'the App Window already fills the screen, so a zoom shows nothing')
        self.s.act('click', 'header-session-name', count=2)
        self.wait_frame(visible, 'a double-click on the Session name did not zoom the App Window to the screen')
        self.s.act('click', 'header-session-name', count=2)
        self.wait_frame(before, 'a second double-click on the Session name did not restore the App Window')

    # The Browser's tab strip has the same empty space, beyond its Tabs and the New Tab button.

    def show_browser_tabs(self, count):
        """Shows the Browser of a new tmux Window with `count` Tabs, the first active, and returns the Window's id."""
        page = self.s.root/'tab.html'
        page.write_text('<!doctype html><title>Tab</title>')
        name = 'tabs-%d-%s' % (count, self.id().rsplit('.', 1)[-1][-12:])
        tabs = ' '.join('%s?%d' % (page.as_uri(), index) for index in range(count))
        # One tmux call, so the app never reads the Window without its Browser options.
        options = [arg for option, value in [('@muxify_tabs', tabs), ('@muxify_active_tab', '0'), ('@muxify_browser', 'on')]
                   for arg in (';', 'set-option', '-w', '-t', 'app-window:' + name, option, value)]
        self.s.tmux('new-window', '-d', '-t', 'app-window:', '-n', name, '/bin/sh', *options)
        window = self.s.tmux('display-message', '-p', '-t', 'app-window:' + name, '#{window_id}')
        self.addCleanup(self.s.tmux_ok, 'kill-window', '-t', window)
        self.addCleanup(self.s.show, self.window)
        self.s.show(window)
        self.s.wait_rows(lambda rs: len(self.tab_rows(rs)) == count and self.s.has('browser-new-tab', rs),
                         lambda: 'the Browser does not show %d Tabs and the New Tab button: %d Tabs' % (count, len(self.tab_rows())))
        return window

    def tab_rows(self, rows=None):
        return [row for row in (self.s.rows() if rows is None else rows)
                if re.fullmatch(r'browser-tab-[0-9A-Fa-f-]{36}', row.get('accessibilityIdentifier', ''))]

    def tab_strip_gap(self):
        """The middle of the tab strip's empty space, from the dumped frames: between the right edge of the New Tab
        button and the right edge of the strip, at the button's vertical middle."""
        strip = rect(self.s.row('browser-tab-strip'))
        button = rect(self.s.row('browser-new-tab'))
        left, right = button[0] + button[2], strip[0] + strip[2]
        self.assertGreater(right - left, 20, 'the tab strip has no room beyond the New Tab button: %s, %s' % (button, strip))
        return [(left + right) / 2, button[1] + button[3] / 2]

    def test_a_double_click_on_the_tab_strips_empty_space_zooms_the_app_window_and_a_second_restores_it(self):
        window = self.relaunch_with_double_click('Maximize')
        self.show_browser_tabs(2)
        before = self.frame(window)
        visible = self.visible_frame(before)
        self.assertFalse(same_frame(before, visible), 'the App Window already fills the screen, so a zoom shows nothing')
        self.s.act('click', count=2, at=self.tab_strip_gap())
        self.wait_frame(visible, 'a double-click on the tab strip\'s empty space did not zoom the App Window to the screen')
        self.s.act('click', count=2, at=self.tab_strip_gap())
        self.wait_frame(before, 'a second double-click on the tab strip\'s empty space did not restore the App Window')

    def test_a_double_click_on_a_tab_selects_it_and_leaves_the_app_window_where_it_is(self):
        window = self.relaunch_with_double_click('Maximize')
        tmux_window = self.show_browser_tabs(2)
        active = lambda: self.s.tmux('show-options', '-wqv', '-t', tmux_window, '@muxify_active_tab')
        self.assertEqual(active(), '0', 'the first Tab is not the active one')
        before = self.frame(window)
        self.s.act('click', self.tab_rows()[1]['accessibilityIdentifier'], count=2)
        wait(lambda: active() == '1', lambda: 'a double-click on the second Tab left Tab %s active' % active(), 10)
        time.sleep(1)
        self.assertTrue(same_frame(self.frame(), before), 'a double-click on a Tab moved the App Window from %s to %s'
                        % (before, self.frame()))

    def test_a_double_click_on_the_new_tab_button_opens_tabs_and_leaves_the_app_window_where_it_is(self):
        window = self.relaunch_with_double_click('Maximize')
        self.show_browser_tabs(2)
        before = self.frame(window)
        self.s.act('click', 'browser-new-tab', count=2)
        wait(lambda: len(self.tab_rows()) > 2, lambda: 'a double-click on the New Tab button left %d Tabs' % len(self.tab_rows()), 10)
        time.sleep(1)
        self.assertTrue(same_frame(self.frame(), before), 'a double-click on the New Tab button moved the App Window '
                        'from %s to %s' % (before, self.frame()))

    def test_a_double_click_on_the_header_minimizes_the_app_window_with_the_minimize_setting(self):
        self.relaunch_with_double_click('Minimize')
        self.double_click_header()
        # A minimized window is not visible, so the dump has none, and the app still runs.
        wait(lambda: not self.app_windows() and alive(self.s.pid),
             lambda: 'the App Window did not minimize: %d App Windows show' % len(self.app_windows()), 10)

    def test_a_double_click_on_the_header_does_nothing_with_no_action(self):
        before = self.frame(self.relaunch_with_double_click('None'))
        self.double_click_header()
        time.sleep(1.5)
        self.assertEqual(len(self.app_windows()), 1, 'the App Window went away on a double-click with No Action')
        self.assertTrue(same_frame(self.frame(), before), 'the App Window moved from %s to %s with No Action'
                        % (before, self.frame()))

    def test_a_double_click_on_a_header_control_does_what_the_control_does(self):
        self.relaunch_with_double_click('Maximize')
        # A Session in a repository, so the Git button shows, with two Windows, so the Window list has one to select.
        folder = self.s.root/'header-controls'
        folder.mkdir(exist_ok=True)
        subprocess.run(['git', 'init', '-q', '-b', 'main', str(folder)], check=True)
        first = self.s.tmux('new-session', '-d', '-P', '-F', '#{window_id}', '-s', 'header-controls', '-c', str(folder), '/bin/sh')
        second = self.s.tmux('new-window', '-d', '-P', '-F', '#{window_id}', '-t', 'header-controls', '-c', str(folder), '/bin/sh')
        self.addCleanup(self.s.tmux_ok, 'kill-session', '-t', 'header-controls')
        self.addCleanup(self.s.show, self.window)
        self.s.show(first)
        self.addCleanup(self.choose_if_shown, 'Browser', 'Hide Browser')
        self.s.act('menu', path=['Browser', 'Show Browser'])
        keys = ['toggle-sidebar', 'header-window-' + second, 'toggle-git-view', 'toggle-maximize', 'toggle-terminal',
                'toggle-browser']
        self.s.wait_rows(lambda rs: all(self.s.has(key, rs) for key in keys) and self.s.has('browser-panel', rs),
                         lambda: 'the header does not show %s' % [key for key in keys if not self.s.has(key)])
        before = self.frame()
        value = lambda key: self.s.row(key).get('accessibilityValue')
        # Two clicks on a toggle turn it on and off again. One that the empty space took would leave the toggle
        # turned once, or zoom the App Window.
        for key in ['toggle-sidebar', 'toggle-git-view', 'toggle-maximize', 'toggle-terminal', 'toggle-browser']:
            start = value(key)
            self.s.act('click', key, count=2)
            time.sleep(1)
            wait(lambda: value(key) == start, lambda: 'two clicks on %s left it %s, not %s' % (key, value(key), start), 10)
            self.assertTrue(same_frame(self.frame(), before), 'a double-click on %s moved the App Window from %s to %s'
                            % (key, before, self.frame()))
        key = 'header-window-' + second
        self.s.act('click', key, count=2)
        wait(lambda: value(key) == 'selected', lambda: 'a double-click on %s did not select its Window: %s' % (key, value(key)), 10)
        time.sleep(1)
        self.assertTrue(same_frame(self.frame(), before), 'a double-click on %s moved the App Window from %s to %s'
                        % (key, before, self.frame()))

    def test_a_double_click_on_the_header_zooms_only_its_own_app_window(self):
        self.relaunch_with_double_click('Maximize')
        self.s.act('menu', path=['File', 'New Muxify Window'])
        windows = wait(lambda: (lambda shown: shown if len(shown) == 2 else None)(self.app_windows()),
                       'New Muxify Window opened no second App Window')
        before = [self.frame(window) for window in windows]
        point = self.double_click_header(windows[-1])
        # The point goes to the front App Window where the two overlap.
        changed = lambda: [index for index, window in enumerate(self.app_windows()) if not same_frame(self.frame(window), before[index])]
        index = wait(lambda: changed() or None, 'a double-click on a header zoomed neither App Window', 10)[0]
        visible = self.visible_frame(before[index])
        self.wait_frame(visible, 'the double-clicked App Window did not zoom to the screen', index)
        time.sleep(1)
        self.assertEqual(changed(), [index], 'a double-click on one App Window\'s header changed the frames of %s' % changed())
        x, y, width, height = before[index]
        self.assertTrue(x <= point[0] <= x + width and y <= point[1] <= y + height,
                        'the App Window that zoomed was not under the double-click')
        self.double_click_header(self.app_windows()[index])
        self.wait_frame(before[index], 'a second double-click did not restore the App Window', index)

    def test_the_window_menu_zoom_still_zooms_and_restores_the_app_window(self):
        before = self.frame()
        visible = self.visible_frame(before)
        self.s.act('menu', path=['Window', 'Zoom'])
        self.addCleanup(lambda: same_frame(self.frame(), before) or self.s.act('menu', path=['Window', 'Zoom']))
        self.wait_frame(visible, 'Window › Zoom did not zoom the App Window')
        self.s.act('menu', path=['Window', 'Zoom'])
        self.wait_frame(before, 'a second Window › Zoom did not restore the App Window')

    def test_a_double_click_on_the_header_leaves_tmux_zoom_and_muxify_maximize_as_they_were(self):
        self.relaunch_with_double_click('Maximize')
        self.s.show(self.window)
        pane = self.s.tmux('split-window', '-d', '-P', '-F', '#{pane_id}', '-t', self.window, '/bin/sh')
        self.addCleanup(self.s.tmux_ok, 'kill-pane', '-t', pane)
        zoomed = lambda: self.s.tmux('display-message', '-p', '-t', self.window, '#{window_zoomed_flag}')
        maximize = lambda: self.s.row('toggle-maximize').get('accessibilityValue')
        for flag in ['0', '1']:
            if zoomed() != flag:
                self.s.tmux('resize-pane', '-Z', '-t', self.window)
            wait(lambda: zoomed() == flag, 'tmux did not set the Zoom to %s' % flag)
            state = maximize()
            before = self.zoom_by_header()
            self.double_click_header()
            self.wait_frame(before, 'a second double-click did not restore the App Window')
            self.assertEqual(zoomed(), flag, 'a header double-click changed tmux\'s Zoom')
            self.assertEqual(maximize(), state, 'a header double-click changed Muxify\'s Maximize')
