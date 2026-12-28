"""The Sidebar peek shares the App Window with the rail and leaves the Terminal in place."""

import re
import subprocess
import unittest

from scripts.verify.sandbox import Sandbox, e2e, frame
from scripts.verify.topic_records import TopicRecords

TITLE = 'Muxify Desktop Sidebar Rail: Whole Topic title in the header proposal'
# The header check folds the Window list at widths that leave room for a Git button at its maximum width. The
# button shows the branch of the Pane's folder, so the Sessions start in a repository of the check, not in the
# checkout that runs it, whose branch can be short, as on master or on the detached HEAD of a full run.
BRANCH = 'muxify-desktop-sidebar-rail-whole-topic-title'


def width(row):
    nums = re.findall(r'-?[\d.]+', row['accessibilityFrame'])
    return float(nums[2]) if len(nums) > 2 else row['accessibilityFrame']


class SidebarRail(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = s = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(s.teardown)
        records = TopicRecords(s.root/'state/muxify')
        records.put(dict(id='rail', title=TITLE, slug='rail', order=1))
        for i in range(2, 5):
            records.put(dict(id=f'item{i}', title=f'Work {i}', slug=f'item{i}', order=i))
        records.put(dict(id='later', title='Later', slug='later', order=5))
        for i in range(6, 32):
            records.put(dict(id=f'bench{i}', title=f'Later {i}', slug=f'bench{i}', order=i))
        records.place_bench_line(above=4)
        (s.root/'config/muxify/config.yaml').write_text(
            'hints:\n  hold_delay: false\nkeybindings:\n  select_next_topic: cmd+shift+right_bracket\n'
            '  select_prev_topic: cmd+shift+left_bracket\n')
        repo = s.root/'projects/rail'
        repo.mkdir(parents=True)
        for args in [['init', '-q', '-b', BRANCH], ['-c', 'user.name=Verify', '-c', 'user.email=verify@example.test',
                                                    '-c', 'commit.gpgsign=false', 'commit', '-q', '--allow-empty',
                                                    '-m', 'x']]:
            subprocess.run(['git', '-C', str(repo), *args], env=s.env, check=True, capture_output=True)
        cls.windows = []
        for name in ['api', 'web']:
            window = s.tmux('new-session', '-d', '-P', '-F', '#{window_id}', '-s', name,
                            '-n', name, '-c', str(repo), '/bin/zsh -f')
            s.tmux('set-option', '-t', name, '@muxify_topic', 'rail')
            cls.windows.append(window)
        s.launch()
        s.show(cls.windows[0])

    def check_whole_title_in_header(self):
        """The title takes its own width. A narrow header folds the Windows into the menu first, then cuts the
        title, and the buttons on the right keep their width."""
        s = self.s
        fixed = ['header-environment-selector', 'toggle-git-view']
        before = s.act('window_size', width=1700, height=700)['size']
        self.addCleanup(s.act, 'window_size', width=before[0], height=before[1])
        # Until the app has read HEAD, the Git button says `Git`, and it grows when the branch comes.
        wide = s.wait_rows(lambda rs: s.has('header-window-' + self.windows[0], rs) and s.has('header-topic-name', rs)
                           and not s.has('header-window-menu', rs)
                           and s.has('toggle-git-view', rs) and s.row('toggle-git-view', rs).get('accessibilityLabel') == BRANCH,
                           'a wide header did not show the Window list and the branch')
        whole = width(s.row('header-topic-name', wide))
        self.assertGreater(whole, 200, 'the Topic title kept the old 200 pt maximum')
        s.act('window_size', width=1100, height=700)
        folded = s.wait_rows(lambda rs: s.has('header-window-menu', rs) and not s.has('header-window-' + self.windows[0], rs),
                             'a header too narrow for the Window list kept it')
        self.assertEqual(width(s.row('header-topic-name', folded)), whole,
                         'the title was cut before the Window list folded into its menu')
        s.act('window_size', width=1000, height=700)
        narrow = s.wait_rows(lambda rs: s.has('header-window-menu', rs) and not s.has('header-window-' + self.windows[0], rs),
                             'a narrow header kept the Window list')
        cut = width(s.row('header-topic-name', narrow))
        self.assertTrue(200 < cut < whole, 'the title is not cut between 200 pt and its whole width: %s' % cut)
        for key in fixed:
            self.assertEqual(width(s.row(key, narrow)), width(s.row(key, wide)), key + ' changed its width')
        s.act('window_size', width=1700, height=700)
        s.wait_rows(lambda rs: s.has('header-window-' + self.windows[0], rs), 'the Window list did not return')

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
        self.assertFalse(s.has('rail-cell-5', rail))
        self.check_whole_title_in_header()
        s.act('press', 'header-window-' + second)
        s.wait_shown(second)
        rows = s.wait_rows(lambda rs: s.row('header-window-' + second, rs).get('accessibilityValue') == 'selected',
                           'the strip did not follow the Window in the second Session')
        terminal = s.row('terminal-panel', rows)['accessibilityFrame']

        s.act('hover', 'toggle-sidebar')
        s.act('hover', 'rail-cell-4')

        def shows_all_cards(rs):
            if not all(s.has(key, rs) for key in ['sidebar-peek', 'topics-list', 'topic-rail',
                                                 'topic-item2', 'topic-item3', 'topic-item4']):
                return False
            bottom, top = frame(s.row('topics-list', rs))
            return abs(frame(s.row('topic-rail', rs))[1] - top) <= 5 and frame(s.row('topic-item4', rs))[0] >= bottom

        peek = s.wait_rows(shows_all_cards, 'the hover peek scrolled although every card fits in its view')
        self.assertFalse(s.has('sidebar-view-sessions', peek))
        self.assertFalse(s.has('topic-later', peek))
        self.assertEqual(s.row('terminal-panel', peek)['accessibilityFrame'], terminal)
        s.act('hover', 'topic-item4')
        # absence: crossing to the child panel must cancel the 300 ms close delay.
        closed, _ = s.rows_until(lambda rs: not s.has('sidebar-peek', rs), seconds=0.5)
        self.assertIsNone(closed, 'the peek closed while the pointer was over a card')
        s.act('hover', 'toggle-sidebar')
        s.wait_rows(lambda rs: not s.has('sidebar-peek', rs), 'the hover peek stayed open')

        s.act('action', 'quick-switch-input', 'Hold Control')
        # absence: a lone hold is a resting finger, so it opens no peek however long it lasts.
        opened, _ = s.rows_until(lambda rs: s.has('sidebar-peek', rs), seconds=0.8)
        self.assertIsNone(opened, 'a long hold of Control opened the peek')
        s.act('action', 'quick-switch-input', 'Release modifiers')

        s.act('hover', 'rail-cell-4')
        s.wait_rows(shows_all_cards, 'the hover peek did not reopen with every card in view')
        s.act('action', 'quick-switch-input', 'Double tap Control')
        s.wait_rows(shows_all_cards, 'the double tap of Control did not show the cards from the top')
        s.act('hover', 'toggle-sidebar')
        # absence: a hover peek closes 300 ms after the pointer leaves; only the held peek stays open.
        closed, _ = s.rows_until(lambda rs: not s.has('sidebar-peek', rs), seconds=0.8)
        self.assertIsNone(closed, 'the peek closed although Control is held')
        held = s.wait_rows(shows_all_cards, 'the held peek did not show the cards from the top')
        self.assertFalse(s.has('topic-later', held))
        self.assertEqual(s.row('terminal-panel', held)['accessibilityFrame'], terminal)
        s.act('action', 'quick-switch-input', 'Press ⌃3')
        s.wait_rows(lambda rs: s.row('rail-cell-3', rs).get('accessibilityValue') == 'selected'
                    and shows_all_cards(rs), 'the jump to card 3 did not keep all four cards in view')
        s.act('action', 'quick-switch-input', 'Press N')
        s.wait_rows(lambda rs: s.row('rail-cell-4', rs).get('accessibilityValue') == 'selected'
                    and shows_all_cards(rs), 'the peek key N did not step to card 4 inside the open peek')
        s.act('action', 'quick-switch-input', 'Press P')
        s.wait_rows(lambda rs: s.row('rail-cell-3', rs).get('accessibilityValue') == 'selected'
                    and shows_all_cards(rs), 'the peek key P did not step back to card 3')
        s.act('action', 'quick-switch-input', 'Press B')
        s.wait_rows(lambda rs: s.has('topic-later', rs) and s.has('sidebar-peek', rs),
                    'the peek key B did not show the Bench in the held peek')
        s.act('action', 'quick-switch-input', 'Press B')
        s.wait_rows(lambda rs: not s.has('topic-later', rs) and shows_all_cards(rs),
                    'the peek key B did not hide the Bench again')
        s.act('action', 'quick-switch-input', 'Release modifiers')
        s.wait_rows(lambda rs: not s.has('sidebar-peek', rs), 'release left the temporary peek open')
        s.act('action', 'quick-switch-input', 'Double tap Control')
        s.wait_rows(shows_all_cards, 'the peek did not start at the top with card 3 selected')
        s.act('action', 'quick-switch-input', 'Press ⌃1')
        s.wait_shown(second)
        s.act('action', 'quick-switch-input', 'Release modifiers')
        s.wait_rows(lambda rs: not s.has('sidebar-peek', rs), 'release left the temporary peek open')
        s.act('action', 'quick-switch-input', 'Hold Command Shift')
        s.act('action', 'quick-switch-input', 'Press ⇧⌘]')
        s.wait_rows(lambda rs: s.row('rail-cell-2', rs).get('accessibilityValue') == 'selected'
                    and shows_all_cards(rs), 'a step shortcut did not go to card 2 and open the peek')
        s.act('action', 'quick-switch-input', 'Press ⇧⌘[')
        s.wait_rows(lambda rs: s.row('rail-cell-1', rs).get('accessibilityValue') == 'selected'
                    and shows_all_cards(rs), 'the second step did not go back to card 1 inside the open peek')
        s.act('action', 'quick-switch-input', 'Release modifiers')
        s.wait_rows(lambda rs: not s.has('sidebar-peek', rs), 'releasing the step modifiers left the peek open')
        s.act('press', 'header-topic-name')
        s.wait_rows(lambda rs: s.has('topic-rail', rs) and s.row('header-topic-name', rs).get('accessibilityValue') == 'pinned',
                    'the Topic title did not pin the peek, or did not show the pin')
        s.act('press', 'settle-topic-rail')
        s.wait_rows(lambda rs: s.has('palette-cancel', rs) and not s.has('sidebar-peek', rs),
                    'Settle on the card in the peek did not show, or the peek covered the palette')
        s.act('press', 'palette-cancel')
        s.wait_rows(lambda rs: s.has('topic-rail', rs), 'Cancel did not restore the pinned peek')
        self.assertTrue(s.keybind('peek_sidebar'))
        s.wait_rows(lambda rs: not s.has('sidebar-peek', rs), 'the pinned peek stayed open')
        self.assertTrue(s.keybind('toggle_bench'))
        bench = s.wait_rows(lambda rs: s.has('topic-later', rs), 'Show Bench did not open the peek with the Bench')
        self.assertEqual(s.row('terminal-panel', bench)['accessibilityFrame'], terminal)
        key = 'topic-later'
        scroll = s.act('scroll', 'topics-list', by=360, steps=12, wheel=True, watch=[key], watch_seconds=0.2)
        positions = [rect[1] for rect in scroll['frames'][key]]
        self.assertGreaterEqual(positions[-1] - positions[0], 350, positions)
        self.assertEqual(positions, sorted(positions), 'the peek pulled the list back during a wheel gesture')
        self.assertTrue(s.keybind('peek_sidebar'))
        s.wait_rows(lambda rs: not s.has('sidebar-peek', rs), 'the pinned peek stayed open')
        self.assertTrue(s.keybind('peek_sidebar'))
        s.wait_rows(lambda rs: s.has('topic-rail', rs) and not s.has('topic-later', rs),
                    'the peek kept the Bench open after close')
        self.assertTrue(s.keybind('peek_sidebar'))
        s.wait_rows(lambda rs: not s.has('sidebar-peek', rs), 'the pinned peek stayed open')
        s.act('press', 'rail-mode')
        s.wait_rows(lambda rs: s.has('sidebar-panel', rs) and not s.has('sidebar-rail', rs),
                    'Sessions took the Board\'s rail instead of its own full Sidebar')
        s.press_menu_item('Use Sidebar Rail')
        s.wait_rows(lambda rs: s.has('rail-cell-2', rs) and not s.has('rail-cell-3', rs),
                    'the rail did not switch to the Sessions')
        s.act('press', 'header-session-name')
        s.wait_rows(lambda rs: s.has('sidebar-peek', rs) and s.has('sessions-list', rs)
                    and s.row('header-session-name', rs).get('accessibilityValue') == 'pinned',
                    'the Session name did not pin the peek with the Sessions, or did not show the pin')
        s.act('press', 'header-session-name')
        s.wait_rows(lambda rs: not s.has('sidebar-peek', rs) and s.row('header-session-name', rs).get('accessibilityValue') != 'pinned',
                    'a second click on the Session name did not close the pinned peek')
        s.act('action', 'quick-switch-input', 'Double tap Control')
        s.wait_rows(lambda rs: shows_all_cards(rs) and s.has('rail-cell-3', rs),
                    'the double tap in Sessions mode did not open the peek with the Board')
        s.act('action', 'quick-switch-input', 'Press ⌃3')
        s.wait_rows(lambda rs: s.row('rail-cell-3', rs).get('accessibilityValue') == 'selected' and shows_all_cards(rs),
                    '⌃3 in the Board peek did not go to the Board card 3')
        s.act('action', 'quick-switch-input', 'Press N')
        s.wait_rows(lambda rs: s.row('rail-cell-4', rs).get('accessibilityValue') == 'selected' and shows_all_cards(rs),
                    'N in the Board peek did not step to card 4')
        s.act('action', 'quick-switch-input', 'Press ⌃1')
        s.wait_shown(second)
        s.act('action', 'quick-switch-input', 'Release modifiers')
        s.wait_rows(lambda rs: not s.has('sidebar-peek', rs) and s.has('rail-cell-2', rs) and not s.has('rail-cell-3', rs),
                    'the Sidebar did not show the Sessions again after the peek')
        s.act('press', 'rail-mode')
        s.wait_rows(lambda rs: s.has('rail-cell-3', rs), 'the rail did not switch back to the Board')
        self.assertTrue(s.keybind('toggle_sidebar_rail'))
        s.wait_rows(lambda rs: s.has('sidebar-panel', rs) and s.has('header-session-name', rs)
                    and not s.has('sidebar-peek', rs), 'the full Sidebar did not replace the rail and peek')
