"""The Sidebar peek shares the App Window with the rail and leaves the Terminal in place."""

import re
import unittest

from scripts.verify.sandbox import Sandbox, e2e, frame
from scripts.verify.topic_records import TopicRecords


class SidebarRail(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = s = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(s.teardown)
        records = TopicRecords(s.root/'state/muxify')
        records.put(dict(id='rail', title='Build', slug='rail', order=1))
        records.put(dict(id='later', title='Later', slug='later', order=2))
        records.place_bench_line(above=1)
        cls.windows = []
        for name in ['api', 'web']:
            window = s.tmux('new-session', '-d', '-P', '-F', '#{window_id}', '-s', name,
                            '-n', name, '/bin/zsh -f')
            s.tmux('set-option', '-t', name, '@muxify_topic', 'rail')
            cls.windows.append(window)
        s.launch()
        s.show(cls.windows[0])

    @e2e('journey:sidebar-rail')
    def test_switch_windows_across_sessions_and_peek_without_resizing_the_terminal(self):
        s = self.s
        first, second = self.windows
        full = s.wait_rows(lambda rs: s.has('topic-rail', rs) and s.has('header-session-name', rs),
                           'the full Sidebar and Session header did not show by default')
        self.assertFalse(s.has('header-window-' + second, full))
        s.press_menu_item('Use Sidebar Rail')
        rail = s.wait_rows(lambda rs: all(s.has(key, rs) for key in [
            'sidebar-rail', 'rail-cell-1', 'header-topic-name', 'header-window-' + first, 'header-window-' + second]),
            'the rail and Topic Windows did not show together')
        self.assertEqual(float(re.findall(r'-?[\d.]+', s.row('sidebar-rail', rail)['accessibilityFrame'])[2]), 44)
        self.assertFalse(s.has('rail-cell-2', rail))
        self.assertTrue(s.has('rail-pin-1', rail))
        s.act('press', 'header-window-' + second)
        s.wait_shown(second)
        rows = s.wait_rows(lambda rs: s.row('header-window-' + second, rs).get('accessibilityValue') == 'selected',
                           'the strip did not follow the Window in the second Session')
        terminal = s.row('terminal-panel', rows)['accessibilityFrame']

        s.act('hover', 'toggle-sidebar')
        s.act('hover', 'rail-cell-1')
        peek = s.wait_rows(lambda rs: s.has('sidebar-peek', rs) and s.has('topic-rail', rs),
                           lambda: 'hover did not open the Board in a peek: %s' % s.ids())
        self.assertFalse(s.has('sidebar-view-sessions', peek))
        self.assertAlmostEqual(frame(s.row('topic-rail', peek))[1], frame(s.row('rail-cell-1', peek))[1], delta=2)
        self.assertEqual(s.row('terminal-panel', peek)['accessibilityFrame'], terminal)
        s.act('hover', 'toggle-sidebar')
        s.wait_rows(lambda rs: not s.has('sidebar-peek', rs), 'the hover peek stayed open')
        s.act('press', 'header-topic-name')
        s.wait_rows(lambda rs: s.has('topic-rail', rs), 'the Topic title did not open the peek')
        s.act('press', 'rail-settle-1')
        s.wait_rows(lambda rs: s.has('palette-cancel', rs) and not s.has('sidebar-peek', rs),
                    'Settle was inaccessible off hover or the peek covered the palette')
        s.act('press', 'palette-cancel')
        s.wait_rows(lambda rs: s.has('topic-rail', rs), 'Cancel did not restore the pinned peek')
        self.assertTrue(s.keybind('peek_sidebar'))
        s.wait_rows(lambda rs: not s.has('sidebar-peek', rs), 'the pinned peek stayed open')
        self.assertTrue(s.keybind('toggle_bench'))
        bench = s.wait_rows(lambda rs: s.has('topic-later', rs), 'Show Bench did not open the peek with the Bench')
        self.assertEqual(s.row('terminal-panel', bench)['accessibilityFrame'], terminal)
        self.assertTrue(s.keybind('toggle_sidebar_rail'))
        s.wait_rows(lambda rs: s.has('sidebar-panel', rs) and s.has('header-session-name', rs)
                    and not s.has('sidebar-peek', rs), 'the full Sidebar did not replace the rail and peek')
