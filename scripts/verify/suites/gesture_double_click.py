"""A double-click on each part of the App Window's header and the Browser's tab strip, with one launch of the app.

The empty space of the header and of the tab strip acts as a Mac title bar: a double-click does what the macOS setting
"Double-click a window's title bar to" says. The suite writes that setting into the app's own defaults domain, which
macOS reads before the user's global setting, so no row depends on the user's setting. The app reads the setting at
each double-click, so a row changes it with no relaunch. The controls, the Tabs, the Session name and the Update
Button keep their own double-clicks. `TitleBarDoubleClickActionTests` proves which window method each setting calls;
the rows prove that a double-click reaches the window through each part.

Each row puts the App Window back as it found it: one App Window, not zoomed and not minimized.
"""

import json
import re
import subprocess
import time
import unittest

from scripts.verify.sandbox import Sandbox, wait, e2e, scaled
from scripts.verify.suites.update import FeedServer, feed

LAUNCH_ARGS = ['-sidebarVisible', 'YES']
SETTING = 'AppleActionOnDoubleClick'
# The controls on the header's right, from the first; the header's empty space ends at the first that shows.
RIGHT_CONTROLS = ['update-button', 'toggle-git-view', 'header-environment-selector', 'toggle-maximize', 'toggle-sidebar',
                  'toggle-terminal', 'toggle-browser']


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


class GestureDoubleClick(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = s = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(s.teardown)
        # The Update Button shows only after a check finds an update, so no background check changes the header.
        cls.feed = FeedServer()
        cls.feed.start()
        cls.addClassCleanup(cls.feed.stop)
        cls.feed.text = feed(2, '0.2.0', 'https://github.com/muxify-dev/muxify/releases/tag/v0.2.0')
        (s.root/'config/muxify/config.yaml').write_text('update:\n  check: false\n')
        s.app_env['MUXIFY_UPDATE_FEED_URL'] = cls.feed.url
        cls.window = s.tmux('new-session', '-d', '-P', '-F', '#{window_id}', '-s', 'double-click', '-c', str(s.root), '/bin/sh')
        cls.set_setting('Maximize')
        s.launch(LAUNCH_ARGS)

    @classmethod
    def set_setting(cls, value):
        subprocess.run(['defaults', 'write', cls.s.bundle_id, SETTING, value], check=True)

    def with_setting(self, value):
        """Sets the double-click setting for one row; the row's clean-up puts Maximize back."""
        self.set_setting(value)
        self.addCleanup(self.set_setting, 'Maximize')

    # The App Window

    def app_windows(self, rows=None):
        """The rows of each App Window: its AXWindow row and the rows after it in the dump, up to the next window's."""
        windows = []
        for row in self.s.rows() if rows is None else rows:
            if row.get('accessibilityRole') == 'AXWindow':
                windows.append([])
            if windows:
                windows[-1].append(row)
        return [window for window in windows if self.s.has('header-bar', window)]

    def frame(self, window=None):
        return rect((window or self.app_windows()[0])[0])

    def visible_frame(self, frame):
        x, y, width, height = frame
        middle = (x + width / 2, y + height / 2)
        return next(screen for screen in visible_frames()
                    if screen[0] <= middle[0] <= screen[0] + screen[2] and screen[1] <= middle[1] <= screen[1] + screen[3])

    def wait_frame(self, expected, message, index=0):
        return wait(lambda: same_frame(self.frame(self.app_windows()[index]), expected),
                    lambda: '%s: the App Window is at %s, not %s' % (message, self.frame(), expected), 10)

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

    def assert_zooms_and_restores(self, double_click, place):
        """Double-clicks twice with `double_click`, on `place`: the first must zoom the App Window to its screen's
        visible frame, and the second must restore the frame from before. A failed row zooms the App Window back."""
        before = self.frame()
        visible = self.visible_frame(before)
        self.assertFalse(same_frame(before, visible), 'the App Window already fills the screen, so a zoom shows nothing')
        self.addCleanup(lambda: same_frame(self.frame(), before) or self.s.act('menu', path=['Window', 'Zoom']))
        double_click()
        self.wait_frame(visible, 'a double-click on %s did not zoom the App Window to the screen' % place)
        double_click()
        self.wait_frame(before, 'a second double-click on %s did not restore the App Window' % place)

    def assert_stays(self, before, place):
        # absence: the App Window does not zoom, minimize or move after the double-click.
        time.sleep(scaled(1.5))
        windows = self.app_windows()
        self.assertEqual(len(windows), 1, 'a double-click on %s left %d App Windows' % (place, len(windows)))
        self.assertTrue(same_frame(self.frame(windows[0]), before), 'a double-click on %s moved the App Window from %s to %s'
                        % (place, before, self.frame(windows[0])))

    # The Browser's tab strip

    def show_browser_tabs(self, name, count=2):
        """Shows the Browser of a new tmux Window with `count` Tabs, the first active, and returns the Window's id."""
        page = self.s.root/'tab.html'
        page.write_text('<!doctype html><title>Tab</title>')
        tabs = ' '.join('%s?%d' % (page.as_uri(), index) for index in range(count))
        # One tmux call, so the app never reads the Window without its Browser options.
        options = [arg for option, value in [('@muxify_tabs', tabs), ('@muxify_active_tab', '0'), ('@muxify_browser', 'on')]
                   for arg in (';', 'set-option', '-w', '-t', 'double-click:' + name, option, value)]
        self.s.tmux('new-window', '-d', '-t', 'double-click:', '-n', name, '/bin/sh', *options)
        window = self.s.tmux('display-message', '-p', '-t', 'double-click:' + name, '#{window_id}')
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

    # The rows

    def header_zooms_and_leaves_tmux_zoom_and_maximize(self):
        self.s.show(self.window)
        pane = self.s.tmux('split-window', '-d', '-P', '-F', '#{pane_id}', '-t', self.window, '/bin/sh')
        self.addCleanup(self.s.tmux_ok, 'kill-pane', '-t', pane)
        zoomed = lambda: self.s.tmux('display-message', '-p', '-t', self.window, '#{window_zoomed_flag}')
        self.s.tmux('resize-pane', '-Z', '-t', self.window)
        wait(lambda: zoomed() == '1', 'tmux did not zoom the Pane')
        maximize = self.s.row('toggle-maximize').get('accessibilityValue')
        self.assert_zooms_and_restores(self.double_click_header, 'the header')
        self.assertEqual(zoomed(), '1', 'a header double-click changed tmux\'s Zoom')
        self.assertEqual(self.s.row('toggle-maximize').get('accessibilityValue'), maximize,
                         'a header double-click changed Muxify\'s Maximize')

    def session_name_zooms(self):
        self.s.show(self.window)
        self.s.wait_rows(lambda rs: self.s.has('header-session-name', rs), 'the header shows no Session name')
        name = self.s.row('header-session-name')
        # The drag area in front of the name leaves its tooltip and its row.
        self.assertEqual(name.get('accessibilityHelp'), name.get('accessibilityValue'),
                         'the Session name lost its tooltip: %s' % name)
        self.assert_zooms_and_restores(lambda: self.s.act('click', 'header-session-name', count=2), 'the Session name')

    def tab_strip_zooms(self):
        self.show_browser_tabs('strip')
        self.assert_zooms_and_restores(lambda: self.s.act('click', count=2, at=self.tab_strip_gap()),
                                       'the tab strip\'s empty space')

    def tab_selects_it(self):
        tmux_window = self.show_browser_tabs('tab')
        active = lambda: self.s.tmux('show-options', '-wqv', '-t', tmux_window, '@muxify_active_tab')
        self.assertEqual(active(), '0', 'the first Tab is not the active one')
        before = self.frame()
        self.s.act('click', self.tab_rows()[1]['accessibilityIdentifier'], count=2)
        wait(lambda: active() == '1', lambda: 'a double-click on the second Tab left Tab %s active' % active(), 10)
        self.assert_stays(before, 'a Tab')

    def new_tab_button_opens_tabs(self):
        self.show_browser_tabs('new-tab')
        before = self.frame()
        self.s.act('click', 'browser-new-tab', count=2)
        wait(lambda: len(self.tab_rows()) > 2, lambda: 'a double-click on the New Tab button left %d Tabs' % len(self.tab_rows()), 10)
        self.assert_stays(before, 'the New Tab button')

    def header_controls_do_what_they_do(self):
        # A Session in a repository, so the Git button shows, with two Windows, so the Window list has one to select.
        folder = self.s.root/'header-controls'
        folder.mkdir(exist_ok=True)
        subprocess.run(['git', 'init', '-q', '-b', 'main', str(folder)], check=True)
        first = self.s.tmux('new-session', '-d', '-P', '-F', '#{window_id}', '-s', 'header-controls', '-c', str(folder), '/bin/sh')
        second = self.s.tmux('new-window', '-d', '-P', '-F', '#{window_id}', '-t', 'header-controls', '-c', str(folder), '/bin/sh')
        self.addCleanup(self.s.tmux_ok, 'kill-session', '-t', 'header-controls')
        self.addCleanup(self.s.show, self.window)
        self.s.show(first)
        self.addCleanup(lambda: self.s.has('browser-panel') and self.s.act('menu', path=['Browser', 'Hide Browser']))
        self.s.act('menu', path=['Browser', 'Show Browser'])
        window_item = 'header-window-' + second
        keys = ['toggle-sidebar', window_item, 'toggle-git-view', 'toggle-maximize', 'toggle-terminal', 'toggle-browser']
        self.s.wait_rows(lambda rs: all(self.s.has(key, rs) for key in keys) and self.s.has('browser-panel', rs),
                         lambda: 'the header does not show %s' % [key for key in keys if not self.s.has(key)])
        before = self.frame()
        value = lambda key: self.s.row(key).get('accessibilityValue')
        # Two clicks on a toggle turn it on and off again. One that the empty space took would leave the toggle
        # turned once, or zoom the App Window.
        for key in ['toggle-sidebar', 'toggle-git-view', 'toggle-maximize', 'toggle-terminal', 'toggle-browser']:
            with self.subTest(key):
                start = value(key)
                self.s.act('click', key, count=2)
                # absence: the second click does not leave the toggle turned once.
                time.sleep(scaled(1))
                wait(lambda: value(key) == start, lambda: 'two clicks on %s left it %s, not %s' % (key, value(key), start), 10)
                self.assertTrue(same_frame(self.frame(), before), 'a double-click on %s moved the App Window from %s to %s'
                                % (key, before, self.frame()))
        with self.subTest(window_item):
            self.s.act('click', window_item, count=2)
            wait(lambda: value(window_item) == 'selected',
                 lambda: 'a double-click on %s did not select its Window: %s' % (window_item, value(window_item)), 10)
            self.assert_stays(before, window_item)

    def update_button_keeps_its_clicks(self):
        update = lambda: self.s.row('update-button').get('accessibilityLabel')

        def hide():
            if self.s.has('update-popover'):
                self.s.act('press', 'update-later')
            elif update():
                self.s.act('press', 'update-button')
                self.s.wait_rows(lambda rs: self.s.has('update-later', rs), 'the Update Popover did not open')
                self.s.act('press', 'update-later')
            self.s.wait_rows(lambda rs: not self.s.has('update-button', rs), 'the Update Button still shows')
        self.addCleanup(hide)
        self.s.show(self.window)
        self.s.press_menu_item('Check for Updates…')
        self.s.wait_rows(lambda rs: self.s.row('update-button', rs).get('accessibilityLabel') == 'Update Available: 0.2.0',
                         lambda: 'the Update Button does not show the update: it shows %r' % update())
        before = self.frame()
        self.s.act('click', 'update-button', count=2)
        self.assert_stays(before, 'the Update Button')
        if self.s.has('update-popover'):
            self.s.act('press', 'update-button')
            self.s.wait_rows(lambda rs: not self.s.has('update-popover', rs), 'the Update Popover did not close')
        self.s.act('click', 'update-button')
        self.s.wait_rows(lambda rs: self.s.has('update-popover', rs), 'a click on the Update Button did not open the popover')
        self.assertTrue(same_frame(self.frame(), before), 'a click on the Update Button moved the App Window')

    def header_zooms_only_its_own_app_window(self):
        self.s.act('menu', path=['File', 'New Muxify Window'])
        windows = wait(lambda: (lambda shown: shown if len(shown) == 2 else None)(self.app_windows()),
                       'New Muxify Window opened no second App Window')
        before = [self.frame(window) for window in windows]

        def close_second():
            # Either App Window can be in front, so a click at the close button could land on the other one: the press
            # goes to this App Window's own button.
            for window in self.app_windows()[1:]:
                self.s.act('press', 'traffic-light-close', window=int(window[0]['windowNumber']))
            wait(lambda: len(self.app_windows()) == 1, lambda: 'the second App Window did not close: %d show' % len(self.app_windows()))
        self.addCleanup(close_second)
        point = self.double_click_header(windows[-1])
        # The point goes to the front App Window where the two overlap.
        changed = lambda: [index for index, window in enumerate(self.app_windows()) if not same_frame(self.frame(window), before[index])]
        index = wait(lambda: changed() or None, 'a double-click on a header zoomed neither App Window', 10)[0]
        visible = self.visible_frame(before[index])
        self.wait_frame(visible, 'the double-clicked App Window did not zoom to the screen', index)
        # absence: the other App Window does not zoom.
        time.sleep(scaled(1))
        self.assertEqual(changed(), [index], 'a double-click on one App Window\'s header changed the frames of %s' % changed())
        x, y, width, height = before[index]
        self.assertTrue(x <= point[0] <= x + width and y <= point[1] <= y + height,
                        'the App Window that zoomed was not under the double-click')
        self.double_click_header(self.app_windows()[index])
        self.wait_frame(before[index], 'a second double-click did not restore the App Window', index)

    def middle(self, row):
        x, y, width, height = rect(row)
        return [x + width / 2, y + height / 2]

    def header_minimizes_with_minimize(self):
        self.with_setting('Minimize')
        self.s.show(self.window)
        title = self.app_windows()[0][0]['accessibilityTitle']

        def restore():
            # The Window menu lists the minimized App Window by its title; choosing it brings the App Window back
            # without the app coming to the front.
            if not self.app_windows():
                self.s.act('menu', path=['Window', title])
            wait(lambda: len(self.app_windows()) == 1, 'the minimized App Window did not come back')
        self.addCleanup(restore)
        self.double_click_header()
        # A minimized window is not visible, so the dump has none.
        wait(lambda: not self.app_windows(), lambda: 'the App Window did not minimize: %d App Windows show' % len(self.app_windows()), 10)

    def header_does_nothing_with_no_action(self):
        self.with_setting('None')
        self.s.show(self.window)
        before = self.frame()
        self.double_click_header()
        self.assert_stays(before, 'the header with No Action')

    def window_menu_zoom_zooms(self):
        self.assert_zooms_and_restores(lambda: self.s.act('menu', path=['Window', 'Zoom']), 'Window › Zoom')

    @e2e('gesture:double-click')
    def test_a_double_click_on_each_header_part_tab_and_button_does_what_that_part_says(self):
        rows = [
            ('the header\'s empty space zooms, and leaves tmux\'s Zoom and Muxify\'s Maximize', self.header_zooms_and_leaves_tmux_zoom_and_maximize),
            ('the Session name zooms and keeps its tooltip', self.session_name_zooms),
            ('the tab strip\'s empty space zooms', self.tab_strip_zooms),
            ('a Tab selects it', self.tab_selects_it),
            ('the New Tab button opens Tabs', self.new_tab_button_opens_tabs),
            ('each header control does what the control does', self.header_controls_do_what_they_do),
            ('the Update Button keeps its clicks', self.update_button_keeps_its_clicks),
            ('the header zooms only its own App Window', self.header_zooms_only_its_own_app_window),
            ('the header minimizes with the Minimize setting', self.header_minimizes_with_minimize),
            ('the header does nothing with No Action', self.header_does_nothing_with_no_action),
            ('Window › Zoom still zooms', self.window_menu_zoom_zooms),
        ]
        for name, row in rows:
            with self.subTest(name):
                try:
                    row()
                finally:
                    self.doCleanups()
