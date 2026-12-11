"""Hover labels on the Sidebar's Window rows: after the pointer rests on a row, a label opens over it with the full
title, when the row cuts it off, and the Window's place under it. The next row's label opens at once. The full title is
the text the row draws, so a title that only its Format makes too long also opens whole.

The driver's `hover` gives the app's hover tracking a pointer position without moving the real pointer.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.hover_labels_sidebar
"""

import time
import unittest

from scripts.verify.sandbox import Sandbox, e2e, known_flake, scaled
from scripts.verify.topic_records import TopicRecords

SHELL = '/bin/zsh -f'
LONG = 'a-window-name-far-too-long-for-any-sidebar-row-to-show-whole'
# A name that fits, under a Window title Format that adds this text only to it.
STRETCHED = 'stretched'
SUFFIX = 'and a Format suffix far too long for any sidebar row to show whole'
# HoverLabel.delay in Sources/Muxify/UI/HoverLabel.swift.
DELAY = 0.4
TRIES = 5


class HoverLabelsSidebar(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = s = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(s.teardown)
        project = s.root/'projects/alpha'
        project.mkdir(parents=True)
        cls.config = s.root/'config/muxify/config.yaml'
        cls.default_config = (
            'sessions:\n  paths:\n    - path: ' + str(project) + '\n'
            'sidebar:\n  formats:\n    window:\n'
            "      title: '#{window_title}#{?#{==:#{window_name}," + STRETCHED + "}, " + SUFFIX + ",}'\n"
            "      summary: 'Tooltips default'\n")
        cls.config.write_text(cls.default_config)
        store = TopicRecords(s.root/'state/muxify')
        store.put(dict(id='hover', title='Hover labels', slug='hover'))
        s.tmux('new-session', '-d', '-s', 'base', '-n', LONG, '-c', str(project), SHELL)
        s.tmux('set-option', '-t', 'base', '@muxify_topic', 'hover')
        cls.session = s.tmux('display-message', '-p', '-t', 'base:', '#{session_id}')
        s.tmux('new-window', '-d', '-t', 'base:', '-n', 'short', '-c', str(project), SHELL)
        s.tmux('new-window', '-d', '-t', 'base:', '-n', STRETCHED, '-c', str(project), SHELL)
        cls.long, cls.short, cls.stretched = s.tmux('list-windows', '-t', 'base:', '-F', '#{window_id}').split()
        cls.places = {window: s.tmux('display-message', '-p', '-t', window, '#{session_name}:#{window_index}')
                      for window in (cls.long, cls.short, cls.stretched)}
        s.launch(['-sidebarVisible', 'YES', '-sessionsVisible', 'YES', '-agentsVisible', 'YES', '-sidebarWorkView', 'Topics'])
        s.wait_rows(lambda rs: s.has('topic-window-' + cls.long, rs) and s.has('topic-window-' + cls.short, rs),
                    'the Window rows do not show')

    def setUp(self):
        self.rest_off_rows()
        self.show_mode('board')
        self.config.write_text(self.default_config)
        self.wait_config('default')
        self.addCleanup(self.config.write_text, self.default_config)

    def show_mode(self, mode):
        self.s.show_sidebar_mode(mode)
        card = 'topic-hover' if mode == 'board' else 'session-' + self.session
        self.s.wait_rows(lambda rs: self.s.has(card, rs), 'no card in ' + mode)
        if 'expanded' not in self.s.row(card).get('accessibilityValue', ''):
            self.s.act('press', card)
        self.prefix = 'topic-window-' if mode == 'board' else 'session-window-'
        self.s.wait_rows(lambda rs: self.s.has(self.prefix + self.short, rs), 'no Window rows in ' + mode)

    def wait_config(self, value):
        # The Summary changes in the same Config reload as the tooltip policy.
        self.s.wait_rows(lambda rs: 'Tooltips ' + value in
                         self.s.row(self.prefix + self.short, rs).get('accessibilityLabel', ''),
                         'the tooltip Config did not reload: ' + value)

    def set_tooltips(self, value):
        self.config.write_text(self.default_config.replace('sidebar:\n', 'sidebar:\n  window_tooltips: ' + value + '\n')
                               .replace('Tooltips default', 'Tooltips ' + value))
        self.wait_config(value)

    def assert_no_label_after_rest(self, key):
        self.s.act('hover', key)
        # absence: no label opens after the rest delay, with time for one to open.
        time.sleep(scaled(DELAY + 0.3))
        self.assertIsNone(self.label(self.s.rows()), 'a disabled label opened on ' + key)

    def rest_off_rows(self):
        # The Agents header has no label; resting there past the cool-down makes the next label wait its delay. The
        # cool-down starts when the open label closes, which can come after the hover command, so the rest starts at
        # a dump without the label.
        self.s.act('hover', 'agents-header')
        self.s.wait_rows(lambda rs: self.label(rs) is None, 'the label stays open off the rows', seconds=5)
        time.sleep(scaled(0.5))

    def rows_within_delay(self, key, predicate):
        """Hovers `key` and polls dumps until one holds `predicate`, for as long as the rest delay cannot have ended:
        the rows, or None. A dump that comes back later cannot tell a label that opened at once from one that waited,
        and under load one driver round trip can outlast the delay, so each try that ends without a match tries again.
        """
        start = time.monotonic()
        self.s.act('hover', key)
        while True:
            rs = self.s.rows()
            if time.monotonic() - start >= DELAY:
                return None
            if predicate(rs):
                return rs

    def label(self, rs):
        """The texts of the open hover label, nil when none is open."""
        ids = self.s.ids(rs)
        if 'hover-label' not in ids:
            return None
        start = ids.index('hover-label') + 1
        texts = []
        for row in rs[start:]:
            if row.get('accessibilityRole') == 'AXWindow':
                break
            text = row.get('accessibilityValue') or row.get('accessibilityLabel')
            if row.get('accessibilityRole') == 'AXStaticText' and text:
                texts.append(text)
        return texts

    @known_flake(
        symptom=r'no (hover label|truncated tooltip|initial tooltip)',
        cause='While the user works at the Mac, a hover of the driver sometimes gets no onHover call at all from SwiftUI, '
              'and the row stays without a label until the Sidebar is built again. On 2026-12-10 the suite alone failed '
              'in 13 of 20 rounds while the user worked, and in 0 of 27 rounds while the Mac was idle. The place of the '
              'real pointer is not the cause: with NSEvent.mouseLocation answering the virtual pointer it failed in 7 of 10 '
              'rounds. The App Window\'s state is not the cause either: in the runs of 2026-12-10 all 85 row hovers, in '
              'passing and failing runs alike, logged the same state (visible 0, app active 0, key 0, no real pointer '
              'events dropped). Two parts of a user\'s presence alone do not cause it: on 2026-12-11, with the Mac idle for '
              '14 hours, it passed in 20 of 20 rounds with caffeinate -u -d holding UserIsActive and the display on, and '
              'in 20 of 20 rounds while a script moved the real pointer in a circle every 100 ms. What is left is the '
              'keyboard, a change of the frontmost app, and the work of the user\'s own apps.',
        certainty='guess',
        remedy='Reproduce it while someone works at the Mac, and log what the user does (the frontmost app, keys) next '
               'to each "driver hover" and "onHover" line of app-logs. A driver hover with no onHover '
               'line after it is this flake. The window state on the "driver hover" line is the same for both.',
        reruns=1,
        seen='2026-12-10 run 20261210-174218-b4dbed',
    )
    @e2e('gesture:hover')
    def test_a_hover_label_opens_after_a_rest_shows_what_the_row_cuts_off_and_follows_the_policy(self):
        rows = [
            ('a cut-off title opens whole with the Window\'s place after a rest', self.label_opens_after_a_rest),
            ('the next row opens its label at once', self.next_row_opens_at_once),
            ('a title that its Format cuts off opens whole', self.a_title_its_format_cuts_off_opens_whole),
            ('a title that fits shows only the Window\'s place', self.a_title_that_fits_shows_only_the_windows_place),
            ('off keeps even a cut-off title closed in both Sidebar modes', self.off_suppresses_even_a_cut_off_title_in_both_sidebar_modes),
            ('truncated opens only cut-off titles in both Sidebar modes', self.truncated_shows_only_cut_off_formatted_titles_in_both_sidebar_modes),
            ('a reload of the policy closes and opens the hovered row\'s label again', self.reloading_the_policy_closes_and_reopens_the_hovered_rows_label),
        ]
        for name, row in rows:
            with self.subTest(name):
                try:
                    self.setUp()
                    row()
                finally:
                    self.doCleanups()

    def label_opens_after_a_rest(self):
        for attempt in range(1, TRIES + 1):
            early = self.rows_within_delay('topic-window-' + self.long, lambda rs: True)
            if early is not None:
                break
            self.rest_off_rows()
        else:
            self.fail('no dump came back within the %.1f s rest delay in %d tries' % (DELAY, TRIES))
        self.assertIsNone(self.label(early), 'the label opened before the pointer rested, in try %d' % attempt)
        rs = self.s.wait_rows(lambda rs: self.label(rs), 'no hover label', seconds=5)
        texts = self.label(rs)
        self.assertEqual(texts[0], LONG, 'the label does not show the full title: %s' % texts)
        self.assertTrue(texts[1].startswith(self.places[self.long] + ' — '), 'the label does not show the place: %s' % texts)

    def next_row_opens_at_once(self):
        moved = lambda rs: (self.label(rs) or [''])[0].startswith(self.places[self.short])
        for _ in range(TRIES):
            self.s.act('hover', 'topic-window-' + self.long)
            self.s.wait_rows(lambda rs: self.label(rs), 'no hover label', seconds=5)
            if self.rows_within_delay('topic-window-' + self.short, moved) is not None:
                return
            self.s.wait_rows(moved, 'the label did not move to the next row', seconds=5)
        self.fail('the next row waited its rest delay for its label in %d tries' % TRIES)

    def a_title_its_format_cuts_off_opens_whole(self):
        self.s.act('hover', 'topic-window-' + self.stretched)
        texts = self.label(self.s.wait_rows(lambda rs: self.label(rs), 'no hover label', seconds=5))
        self.assertEqual(texts[0], STRETCHED + ' ' + SUFFIX, 'the label does not show the formatted title: %s' % texts)
        self.assertTrue(texts[1].startswith(self.places[self.stretched] + ' — '), 'the label does not show the place: %s' % texts)

    def a_title_that_fits_shows_only_the_windows_place(self):
        self.s.act('hover', 'topic-window-' + self.short)
        texts = self.label(self.s.wait_rows(lambda rs: self.label(rs), 'no hover label', seconds=5))
        self.assertEqual(len(texts), 1, 'the label repeats a title that fits: %s' % texts)
        self.assertTrue(texts[0].startswith(self.places[self.short] + ' — '), texts)

    def off_suppresses_even_a_cut_off_title_in_both_sidebar_modes(self):
        # The cut-off title is the strictest case: its label opens under every other policy.
        self.set_tooltips('off')
        for mode in ['board', 'sessions']:
            with self.subTest(mode=mode):
                self.show_mode(mode)
                self.assert_no_label_after_rest(self.prefix + self.long)

    def truncated_shows_only_cut_off_formatted_titles_in_both_sidebar_modes(self):
        self.set_tooltips('truncated')
        for mode in ['board', 'sessions']:
            with self.subTest(mode=mode):
                self.show_mode(mode)
                self.assert_no_label_after_rest(self.prefix + self.short)
                for window, title in [(self.long, LONG), (self.stretched, STRETCHED + ' ' + SUFFIX)]:
                    self.s.act('hover', self.prefix + window)
                    texts = self.label(self.s.wait_rows(lambda rs: self.label(rs), 'no truncated tooltip'))
                    self.assertEqual(texts[0], title)
                self.assert_no_label_after_rest(self.prefix + self.short)

    def reloading_the_policy_closes_and_reopens_the_hovered_rows_label(self):
        self.s.act('hover', self.prefix + self.short)
        self.s.wait_rows(lambda rs: self.label(rs), 'no initial tooltip')
        self.set_tooltips('truncated')
        self.s.wait_rows(lambda rs: self.label(rs) is None, 'truncated kept a fitting title tooltip open')
        self.set_tooltips('always')
        self.s.wait_rows(lambda rs: self.label(rs), 'always did not reopen the hovered row tooltip')
        self.set_tooltips('off')
        self.s.wait_rows(lambda rs: self.label(rs) is None, 'off kept the tooltip open')
        self.assert_no_label_after_rest(self.prefix + self.long)


if __name__ == '__main__':
    unittest.main()
