"""Topics in the Sidebar: the cards below the Bench line wait on the Bench, behind that one line.

The Bench line is a button, so `press` shows or hides the Bench through its accessibility action.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.topics_bench_sidebar
"""

import math
import re
import time
import unittest

from scripts.verify.sandbox import frame, wait
from scripts.verify.topics_sidebar import TopicsSidebar

LINE = 'topics-bench-line'
# The band of the "more above" pill at 12 (`EdgePill.designHeight` in UI/TopicsListEdge.swift).
PILL = 30


class TopicsBenchSidebar(TopicsSidebar):
    def bench_topics(self, prefix, dormant=0, in_play=1):
        """Topics <prefix>-a, -b and -c in that order, each with one live Session, and the Bench line after the first
        `in_play` of them. `dormant` more Topics with no Session, <prefix>-t03 on, make the Bench longer than the
        Sidebar. Returns the Window of each live Topic by its card identifier."""
        windows = {}
        for order, name in enumerate(['a', 'b', 'c']):
            topic = '%s-%s' % (prefix, name)
            self.write_topic(topic, topic.capitalize(), order=order)
            sid = self.new_session('beta/' + topic, self.beta, topic=topic)
            windows['topic-' + topic] = self.s.tmux('display-message', '-p', '-t', sid + ':', '#{window_id}')
        for order in range(3, 3 + dormant):
            topic = '%s-t%02d' % (prefix, order)
            self.write_topic(topic, topic.capitalize(), order=order)
        # The line goes in after the cards are in the records, so it falls between two of them.
        self.store.place_bench_line(above=in_play)
        cards = ['topic-%s-%s' % (prefix, name) for name in 'abc']
        expected = cards[:in_play]
        def in_play_cards(rs):
            ids = self.s.ids(rs)
            ids = ids[:ids.index(LINE)] if LINE in ids else ids
            return [key for key in ids if key.startswith('topic-%s-' % prefix)]
        self.s.wait_rows(lambda rs: in_play_cards(rs) == expected,
                         lambda: 'the Sidebar does not show %s above the line: %s' % (expected, in_play_cards(self.s.rows())))
        return windows

    def long_bench(self, prefix):
        """A shown Bench much longer than the Sidebar. Returns the identifiers of the Benched cards in list order."""
        s = self.s
        self.bench_topics(prefix, dormant=17)
        bench = ['topic-%s-%s' % (prefix, name) for name in ['b', 'c'] + ['t%02d' % i for i in range(3, 20)]]
        s.wait_rows(lambda rs: self.line(rs) is not None, self.no_bench_line)
        self.show_bench()
        s.wait_rows(lambda rs: self.cards(prefix, rs) == ['topic-%s-a' % prefix, LINE] + bench,
                    'the long Bench did not show in list order: %s' % self.cards(prefix, s.rows()))
        s.wait_rows(lambda rs: frame(s.row(bench[-1], rs))[1] < frame(s.row('topics-list', rs))[0],
                    'the long Bench fits in the Sidebar')
        s.act('scroll', 'topics-list', from_end=100000)
        s.wait_rows(lambda rs: frame(s.row(bench[0], rs))[1] < frame(s.row(LINE, rs))[0],
                    'the Bench did not scroll back to its top')
        return bench

    def far_bench(self, prefix):
        """A Bench much longer than the Sidebar whose last card, <prefix>-z, has a live Session. Returns the Window of
        each live Topic by its card identifier, and the identifiers of the Benched cards in list order."""
        windows = self.bench_topics(prefix, dormant=17)
        topic = prefix + '-z'
        self.write_topic(topic, topic.capitalize(), order=20)
        sid = self.new_session('beta/' + topic, self.beta, topic=topic)
        windows['topic-' + topic] = self.s.tmux('display-message', '-p', '-t', sid + ':', '#{window_id}')
        bench = ['topic-%s-%s' % (prefix, name) for name in ['b', 'c'] + ['t%02d' % i for i in range(3, 20)] + ['z']]
        self.s.wait_rows(lambda rs: self.line(rs) is not None and self.s.has('topic-%s-a' % prefix, rs),
                         self.no_bench_line)
        return windows, bench

    def top(self, key, rs):
        return frame(self.s.row(key, rs))[1]

    def under_line(self, key, rs):
        """How far the card's top is from where a card directly under the Bench line has its top."""
        return self.top(key, rs) - (frame(self.s.row(LINE, rs))[0] - 6)

    def more_above(self, rs):
        found = re.search(r'(\d+) more above', self.s.row('topics-more-above', rs).get('accessibilityLabel', ''))
        return int(found.group(1)) if found else None

    def under_pill(self, key, rs):
        """How far the card's top is from where a card directly under the "more above" pill has its top, or infinity
        while no pill shows."""
        if not self.s.has('topics-more-above', rs):
            return math.inf
        return self.top(key, rs) - (frame(self.s.row('topics-more-above', rs))[0] - 6)

    def tops_in_pill(self, bench, rs):
        """The Benched cards whose top is inside the frame of the "more above" pill, which covers it."""
        bottom, top = frame(self.s.row('topics-more-above', rs))
        return [key for key in bench if self.s.has(key, rs) and bottom < self.top(key, rs) < top]

    def test_the_benched_card_of_the_location_keeps_its_place_on_screen_when_the_bench_shows(self):
        s = self.s
        windows, bench = self.far_bench('bench-open-far')
        z = bench[-1]
        self.hide_bench()
        s.show(windows[z])
        rs = s.wait_rows(lambda rs: self.shown_after_line(rs) == [z],
                         'the Benched card of the Location does not show alone under the line: %s' % self.shown_after_line(s.rows()))
        before = {key: self.top(key, rs) for key in (z, LINE)}
        # A click, as in show_bench('click'): after the driver's press the card's keeping scroll lands late or never.
        shown = s.act('click', LINE, watch=[z, LINE], watch_seconds=1)
        rs = s.wait_rows(lambda rs: self.line(rs) == 'Hide Bench', 'the Bench did not show')
        # The card moves down by the pill's band, out from under the pill that counts the cards before it, and no more.
        self.assertAlmostEqual(self.top(z, rs), before[z] - PILL, delta=1,
                               msg='the card of the Location did not move down by the pill when the Bench showed')
        self.assertAlmostEqual(self.under_pill(z, rs), 0, delta=1, msg='the card of the Location is not directly under the pill')
        self.assertEqual(self.tops_in_pill(bench, rs), [], 'the pill covers the top of a Benched card')
        tops = [y + height for _, y, _, height in shown['frames'][LINE]]
        self.assertTrue(all(abs(top - before[LINE]) <= 1 for top in tops),
                        'a drawn frame showed the Bench line elsewhere: %s, before %s' % (tops, before[LINE]))
        tops = [y + height for _, y, _, height in shown['frames'][z]]
        self.assertTrue(all(before[z] - PILL - 1 <= top <= before[z] + 1 for top in tops),
                        'a drawn frame showed %s above its old place or below the pill: %s, before %s' % (z, tops, before[z]))
        self.assertEqual(self.more_above(rs), len(bench) - 1, 'the "more above" pill does not count the cards before it')

    def test_the_bench_shown_on_a_card_in_play_opens_at_its_top(self):
        s = self.s
        windows, bench = self.far_bench('bench-open-top')
        self.hide_bench()
        s.show(windows['topic-bench-open-top-a'])
        s.wait_rows(lambda rs: self.shown_after_line(rs) == [], 'the hidden Bench shows cards: %s' % self.shown_after_line(s.rows()))
        self.show_bench()
        rs = s.wait_rows(lambda rs: s.has(bench[0], rs), 'the Bench did not show its first card')
        self.assertAlmostEqual(self.under_line(bench[0], rs), 0, delta=1, msg='the first Benched card is not directly under the line')
        self.assertIsNone(self.more_above(rs), 'a Bench at its top shows a "more above" pill')

    def test_a_click_on_more_above_scrolls_the_nearest_hidden_card_under_the_line(self):
        s = self.s
        windows, bench = self.far_bench('bench-more-above')
        z = bench[-1]
        self.hide_bench()
        s.show(windows[z])
        s.wait_rows(lambda rs: self.shown_after_line(rs) == [z], 'the Benched card of the Location does not show under the line')
        self.show_bench('click')
        s.wait_rows(lambda rs: self.more_above(rs) == len(bench) - 1, 'the "more above" pill does not count the cards before z')
        s.act('press', 'topics-more-above')
        rs = s.wait_rows(lambda rs: abs(self.under_pill(bench[-2], rs)) <= 1,
                         'the click did not scroll %s under the pill: %s' % (bench[-2], self.under_pill(bench[-2], s.rows())))
        self.assertEqual(self.more_above(rs), len(bench) - 2, 'the pill does not count one card less after the click')

    def test_a_jump_to_a_benched_card_out_of_view_scrolls_it_under_the_line(self):
        s = self.s
        windows, bench = self.far_bench('bench-jump')
        z = bench[-1]
        s.show(windows['topic-bench-jump-a'])
        self.show_bench()
        rs = s.wait_rows(lambda rs: s.has(z, rs) and self.top(z, rs) < frame(s.row('topics-list', rs))[0],
                         'the last Benched card is in view')
        s.show(windows[z])
        s.wait_rows(lambda rs: abs(self.under_pill(z, rs)) <= 1,
                    'the Jump To did not scroll %s under the pill: %s' % (z, self.under_pill(z, s.rows())))

    def tops(self, keys, rs):
        return {key: frame(self.s.row(key, rs))[1] for key in keys}

    def assert_in_place(self, keys, before, rs):
        after = self.tops(keys, rs)
        for key in keys:
            self.assertAlmostEqual(after[key], before[key], delta=1, msg='%s moved with the Bench: %s, before %s' % (key, after, before))

    def no_bench_line(self):
        """The failure message of a wait for the Bench line: what the Sidebar and the Topic records show instead."""
        orders = sorted((r.get('order', 0), r['id']) for r in self.records().values() if not r.get('settled_at'))
        return ('the Sidebar shows no Bench line: rows %s; open records %s; line %s'
                % (self.s.ids(), orders, self.store.bench_line()))

    def line(self, rs):
        return self.s.row(LINE, rs).get('accessibilityLabel')

    def shown_after_line(self, rs):
        """The cards under the Bench line, in Sidebar order."""
        ids = self.s.ids(rs)
        return [key for key in ids[ids.index(LINE) + 1:] if key in self.topic_rows(rs)] if LINE in ids else None

    def hide_bench(self):
        if self.line(self.s.rows()) == 'Hide Bench':
            self.s.act('press', LINE)
        self.s.wait_rows(lambda rs: self.line(rs) == 'Bench', 'the Bench did not hide')

    def show_bench(self, command='press'):
        """`command='click'` shows it as the user's click does. After the driver's press, the scroll that keeps the
        Location's Benched card in place lands a frame late or not at all, and the Bench opens at its top."""
        if self.line(self.s.rows()) == 'Bench':
            self.s.act(command, LINE)
        self.s.wait_rows(lambda rs: self.line(rs) == 'Hide Bench', 'the Bench did not show')

    def card_key(self, key):
        """The Select Card key of the card whose Hint is `key`, for the `quick-switch-input` action. Each key goes
        through HintVerification, as `quick_switch_hints` presses keys, so the check takes no focus."""
        s = self.s
        rs = s.wait_rows(lambda rs: s.has(key, rs), 'the card %s shows no Hint' % key)
        number = s.row(key, rs).get('accessibilityValue')
        self.assertRegex(number or '', r'^[1-9]$', 'the Hint of %s is not a card number' % key)
        return 'Press ⌃' + number

    def test_unbench_puts_a_benched_topic_last_above_the_line_and_bench_puts_it_first_below(self):
        # The card's accessibility actions are its context menu (`listActions` in UI/SidebarView.swift).
        s = self.s
        self.bench_topics('bench-unbench')
        s.wait_rows(lambda rs: self.line(rs) is not None, self.no_bench_line)
        self.show_bench()
        c = 'topic-bench-unbench-c'
        s.wait_rows(lambda rs: s.has(c, rs), 'the Bench did not show')
        self.act_until(c, 'Unbench', 'bench-unbench', 'a c | b', 'Unbench did not put the card last above the line')
        s.wait_rows(lambda rs: self.cards('bench-unbench', rs) == ['topic-bench-unbench-a', c, LINE, 'topic-bench-unbench-b'],
                    lambda: 'the Sidebar does not show c above the line: %s' % self.cards('bench-unbench', s.rows()))
        self.act_until(c, 'Bench', 'bench-unbench', 'a | c b', 'Bench did not put the card first below the line')

    def test_a_new_topic_goes_directly_above_the_line(self):
        s = self.s
        self.bench_topics('bench-new')
        s.wait_rows(lambda rs: self.line(rs) is not None, self.no_bench_line)
        self.show_bench()
        key = 'topic-' + self.create_topic('Bench new')['id']
        expected = ['topic-bench-new-a', key, LINE, 'topic-bench-new-b', 'topic-bench-new-c']
        shown = lambda rs: [k for k in s.ids(rs) if k in expected]
        s.wait_rows(lambda rs: shown(rs) == expected, lambda: 'the new Topic is not directly above the line: %s' % shown(s.rows()))

    def test_dragging_the_bench_line_between_two_cards_moves_only_the_line(self):
        s = self.s
        self.bench_topics('bench-line-move')
        s.wait_rows(lambda rs: self.line(rs) is not None, self.no_bench_line)
        self.show_bench()
        p = 'topic-bench-line-move-'
        s.wait_rows(lambda rs: self.cards('bench-line-move', rs) == [p + 'a', LINE, p + 'b', p + 'c'],
                    lambda: 'the Bench did not show: %s' % self.cards('bench-line-move', s.rows()))
        sequence, line = self.card_sequence('bench-line-move'), self.store.bench_line()
        s.act('drag', LINE, p + 'b', edge='bottom')
        wait(lambda: self.store.bench_line() != line, 'the drag did not move the line', seconds=5)
        self.assertEqual(self.layout('bench-line-move'), 'a b | c')
        self.assertEqual(self.card_sequence('bench-line-move'), sequence, 'the drag of the line changed the order of the cards')
        s.wait_rows(lambda rs: self.cards('bench-line-move', rs) == [p + 'a', p + 'b', LINE, p + 'c'],
                    lambda: 'the Sidebar does not split after b: %s' % self.cards('bench-line-move', s.rows()))

    def test_the_line_shows_with_no_card_below_it_and_a_drag_brings_it_up_and_above_the_first_card(self):
        s = self.s
        self.bench_topics('bench-line-end', in_play=3)
        p = 'topic-bench-line-end-'
        all_above = [p + 'a', p + 'b', p + 'c', LINE]
        s.wait_rows(lambda rs: self.cards('bench-line-end', rs) == all_above,
                    lambda: 'the line does not show under the last card: %s' % self.cards('bench-line-end', s.rows()))
        self.assertEqual(self.layout('bench-line-end'), 'a b c |')
        orders = self.orders('bench-line-end')
        s.act('drag', LINE, p + 'b')
        wait(lambda: self.layout('bench-line-end') == 'a | b c', lambda: 'the drag did not bring the line up: %s' % self.layout('bench-line-end'), seconds=5)
        s.wait_rows(lambda rs: self.cards('bench-line-end', rs) == [p + 'a', LINE], 'the Bench did not hide the cards below the line')
        self.show_bench()
        s.wait_rows(lambda rs: self.cards('bench-line-end', rs) == [p + 'a', LINE, p + 'b', p + 'c'],
                    lambda: 'the Bench does not hold b and c: %s' % self.cards('bench-line-end', s.rows()))
        s.act('drag', LINE, p + 'a')
        wait(lambda: self.layout('bench-line-end') == '| a b c', lambda: 'the drag did not put the line above the first card: %s' % self.layout('bench-line-end'), seconds=5)
        self.assertEqual(self.orders('bench-line-end'), orders, 'a drag of the line changed the order of a card')
        s.wait_rows(lambda rs: self.cards('bench-line-end', rs) == [LINE, p + 'a', p + 'b', p + 'c'],
                    lambda: 'the Sidebar does not show the line above every card: %s' % self.cards('bench-line-end', s.rows()))

    def test_raise_and_lower_the_bench_line_move_it_past_one_card_and_no_card_changes_order(self):
        s = self.s
        self.bench_topics('bench-raise', in_play=2)
        s.wait_rows(lambda rs: self.line(rs) is not None, self.no_bench_line)
        self.show_bench()
        p = 'topic-bench-raise-'
        sequence = self.card_sequence('bench-raise')
        def act_until_layout(action, expected):
            def done():
                if self.layout('bench-raise') == expected:
                    return True
                s.driver('action', LINE, action)
                return False
            wait(done, lambda: '%s did not give %s: %s' % (action, expected, self.layout('bench-raise')), seconds=15, step=1)
        act_until_layout('Raise the Bench line', 'a | b c')
        s.wait_rows(lambda rs: self.cards('bench-raise', rs) == [p + 'a', LINE, p + 'b', p + 'c'],
                    lambda: 'Raise did not show one card fewer: %s' % self.cards('bench-raise', s.rows()))
        act_until_layout('Lower the Bench line', 'a b | c')
        act_until_layout('Lower the Bench line', 'a b c |')
        line = self.store.bench_line()
        s.driver('action', LINE, 'Lower the Bench line')
        time.sleep(2)
        self.assertEqual(self.store.bench_line(), line, 'Lower moved the line at the end of the list')
        self.assertEqual(self.card_sequence('bench-raise'), sequence, 'Raise or Lower changed the order of the cards')

    def test_move_bench_line_above_and_below_put_the_line_next_to_the_card_and_hide_where_it_already_is(self):
        # The card's menu has these as accessibility actions (`listActions` in UI/SidebarView.swift), as `press` cannot open
        # a context menu.
        s = self.s
        self.bench_topics('bench-side', in_play=1)
        s.wait_rows(lambda rs: self.line(rs) is not None, self.no_bench_line)
        self.show_bench()
        a, b, c = ('topic-bench-side-' + name for name in 'abc')
        sequence = self.card_sequence('bench-side')
        self.assertEqual(self.layout('bench-side'), 'a | b c')
        def offered(key, action):
            return s.driver('action', key, action)['pressed']
        self.assertFalse(offered(a, 'Move Bench Line Below'), 'Below is offered where the line is already directly below the card')
        self.assertFalse(offered(b, 'Move Bench Line Above'), 'Above is offered where the line is already directly above the card')
        self.act_until(c, 'Move Bench Line Below', 'bench-side', 'a b c |', 'Below on the last card did not show every card')
        self.act_until(b, 'Move Bench Line Above', 'bench-side', 'a | b c', 'Above on a middle card did not go after the card before it')
        self.act_until(a, 'Move Bench Line Above', 'bench-side', '| a b c', 'Above on the first card did not go to the top')
        self.assertEqual(self.card_sequence('bench-side'), sequence, 'a move of the line changed the order of the cards')

    def test_the_card_keys_number_only_cards_and_skip_the_bench_line(self):
        s = self.s
        windows = self.bench_topics('bench-keys')
        s.wait_rows(lambda rs: self.line(rs) is not None, self.no_bench_line)
        p = 'topic-bench-keys-'
        self.hide_bench()
        self.assertEqual(self.card_key('hint-' + p + 'a'), 'Press ⌃1')
        self.assertFalse(s.has('hint-bench-line'), 'the Bench line has a Hint')
        self.show_bench()
        s.wait_rows(lambda rs: s.has(p + 'c', rs), 'the Bench did not show')
        keys = [self.card_key('hint-' + p + name) for name in 'abc']
        self.assertEqual(keys, ['Press ⌃1', 'Press ⌃2', 'Press ⌃3'], 'the numbers skip or count the line')
        s.act('action', 'quick-switch-input', keys[1])
        s.wait_shown(windows[p + 'b'])

    def test_settle_of_the_last_card_in_play_opens_the_first_card_in_play_not_the_hidden_bench(self):
        s = self.s
        windows = self.bench_topics('bench-next', in_play=2)
        s.wait_rows(lambda rs: self.line(rs) is not None, self.no_bench_line)
        self.hide_bench()
        s.show(windows['topic-bench-next-b'])

        def note():
            if s.has('palette-search'):
                s.act('action', 'palette-search', 'Close')
            s.driver('press', 'Settle Topic…')
            # The note says "Checking Sessions and Worktrees…" until Settle has its choices; only then does it name
            # the Next Topic.
            def text(rs):
                row = s.row('palette-note', rs) if s.has('palette-note', rs) else {}
                return row.get('accessibilityLabel', '') + row.get('accessibilityValue', '')
            found, rs = self.rows_until(lambda rs: 'Then opens' in text(rs), seconds=5)
            if found is None or 'Bench-next-b' not in self.describe('palette-breadcrumb', rs):
                return None
            return text(rs)
        found = wait(note, 'Settle did not name a Next Topic for the last card In Play', seconds=20)
        s.act('action', 'palette-search', 'Close')
        self.assertIn('Then opens: Bench-next-a', found, 'Settle names a Next Topic other than the first card In Play')

    def test_bench_of_the_last_card_in_play_that_you_are_on_opens_the_first_card_in_play(self):
        s = self.s
        windows = self.bench_topics('bench-leave', in_play=2)
        s.wait_rows(lambda rs: self.line(rs) is not None, self.no_bench_line)
        self.hide_bench()
        s.show(windows['topic-bench-leave-b'])
        self.act_until('topic-bench-leave-b', 'Bench', 'bench-leave', 'a | b c',
                       lambda: 'Bench did not put the card on top of the Bench: %s' % self.layout('bench-leave'))
        s.wait_shown(windows['topic-bench-leave-a'])

    def test_a_card_in_play_follows_the_pointer_past_the_hidden_line_and_the_bench_opens_only_for_the_pointer(self):
        # The drag presses the card's centre and lets go 8 points under the top of the 20-point line, so the pointer
        # never passes the line's middle. The Location is the card In Play, so no No Topic card shows under the line,
        # and the line ends the list: before the fix, the card stopped there and did not follow the pointer.
        s = self.s
        windows = self.bench_topics('bench-past-line')
        s.wait_rows(lambda rs: self.line(rs) is not None, self.no_bench_line)
        self.hide_bench()
        a, b = 'topic-bench-past-line-a', 'topic-bench-past-line-b'
        s.show(windows[a])
        rs = s.wait_rows(lambda rs: self.cards('bench-past-line', rs) == [a, LINE]
                         and not any(key.startswith('no-topic') for key in s.ids(rs)),
                         'the line does not end the list: %s' % s.ids())
        bottom, top = frame(s.row(a, rs))
        pointer_travel = (bottom + top) / 2 - (frame(s.row(LINE, rs))[1] - 8)
        saved = self.layout('bench-past-line')
        dragged = s.act('drag', a, LINE, inset=8, watch=[a, b], watch_seconds=1)
        card_travel = bottom - min(y for _, y, _, _ in dragged['frames'][a])
        self.assertGreater(card_travel, pointer_travel - 2,
                           'the card stopped at the line: it went %.0f points down, the pointer %.0f' % (card_travel, pointer_travel))
        self.assertFalse(dragged['frames'].get(b), 'the Bench opened while the pointer was above the line')
        self.assertEqual(self.line(s.rows()), 'Bench', 'the Bench shows after the drop')
        time.sleep(1)
        self.assertEqual(self.layout('bench-past-line'), saved, 'a card let go above the line changed the order')

    def test_bench_puts_a_card_above_the_line_on_top_of_the_bench(self):
        # The card's accessibility actions are its context menu (`listActions` in UI/SidebarView.swift).
        s = self.s
        self.bench_topics('bench-topic')
        s.wait_rows(lambda rs: self.line(rs) is not None, self.no_bench_line)
        self.act_until('topic-bench-topic-a', 'Bench', 'bench-topic', '| a b c',
                       lambda: 'Bench did not put the card on top of the Bench: %s' % self.layout('bench-topic'))

    def test_the_bench_line_shows_the_bench_and_going_to_a_topic_leaves_it_shown(self):
        s = self.s
        windows = self.bench_topics('bench-toggle')
        s.wait_rows(lambda rs: s.has('topic-bench-toggle-a', rs) and self.line(rs) is not None,
                    self.no_bench_line)
        self.hide_bench()
        rs = s.rows()
        self.assertEqual(self.shown_after_line(rs), [], 'a hidden Bench shows cards: %s' % s.ids(rs))
        self.assertLess(s.ids(rs).index('topic-bench-toggle-a'), s.ids(rs).index(LINE), 'the In Play card is not above the line')

        s.act('press', LINE)
        s.wait_rows(lambda rs: self.line(rs) == 'Hide Bench'
                    and self.shown_after_line(rs) == ['topic-bench-toggle-b', 'topic-bench-toggle-c'],
                    'a press on the line did not show the Benched cards: %s' % self.shown_after_line(s.rows()))

        s.show(windows['topic-bench-toggle-b'])
        s.show(windows['topic-bench-toggle-c'])
        rs = s.rows()
        self.assertEqual(self.line(rs), 'Hide Bench', 'going from one Benched Topic to another hid the Bench')

        s.show(windows['topic-bench-toggle-a'])
        time.sleep(2)
        rs = s.rows()
        self.assertEqual(self.line(rs), 'Hide Bench', 'going to the Topic In Play hid the Bench: %s' % s.ids(rs))

    def test_the_card_of_a_benched_location_shows_alone_under_the_hidden_line(self):
        s = self.s
        windows = self.bench_topics('bench-visit')
        s.wait_rows(lambda rs: s.has('topic-bench-visit-a', rs) and self.line(rs) is not None,
                    self.no_bench_line)
        self.hide_bench()
        s.show(windows['topic-bench-visit-c'])
        s.wait_rows(lambda rs: self.shown_after_line(rs) == ['topic-bench-visit-c'],
                    'the Benched card of the Location does not show alone under the line: %s' % s.ids())
        self.assertEqual(self.line(s.rows()), 'Bench', 'going to a Benched Topic showed the whole Bench')

    def layout(self, prefix):
        """The cards of the check's Topics in the order that the app wrote, with `|` for the Bench line. The app writes the order that the Sidebar shows, so this is the Sidebar order after a restart
        too. The dump of a shown Bench lists the block over the Bench in no fixed order, so a check reads this."""
        cards = [(r.get('order', 0), r['id'][len(prefix) + 1:])
                 for r in self.records().values() if r['id'].startswith(prefix + '-') and not r.get('settled_at')]
        cards.append((self.store.bench_line(), '|'))
        return ' '.join(name for _, name in sorted(cards))

    def act_until(self, key, action, prefix, expected, message):
        """Runs the card's accessibility action until the written order is `expected`. While another change of the
        Topics runs, as the last check's clean-up, the card's actions are disabled."""
        def done():
            if self.layout(prefix) == expected:
                return True
            self.s.driver('action', key, action)
            return False
        wait(done, message, seconds=15, step=1)

    def cards(self, prefix, rs):
        """The cards of the check's Topics and the Bench line, in Sidebar order."""
        return [key for key in self.s.ids(rs) if key.startswith('topic-' + prefix) and '-session-' not in key or key == LINE]

    def card_sequence(self, prefix):
        """The ids of the check's Topics by order."""
        return [i for i, _ in sorted(self.orders(prefix).items(), key=lambda item: item[1])]

    def orders(self, prefix):
        return {i: r.get('order') for i, r in self.records().items() if i.startswith(prefix + '-')}

    def test_a_card_dragged_across_the_shown_bench_line_trades_with_the_card_it_is_let_go_on(self):
        s = self.s
        self.bench_topics('bench-drag')
        s.wait_rows(lambda rs: self.line(rs) is not None, self.no_bench_line)
        self.show_bench()
        s.wait_rows(lambda rs: self.cards('bench-drag', rs)
                    == ['topic-bench-drag-a', LINE, 'topic-bench-drag-b', 'topic-bench-drag-c'],
                    'the Bench did not show: %s' % self.cards('bench-drag', s.rows()))
        s.act('drag', 'topic-bench-drag-c', 'topic-bench-drag-a')
        # The Sidebar shows the new order before the app saves it. Wait for the save, so that the cleanup removes the
        # records after it and the save does not bring a Topic back for the next check.
        orders = lambda: self.orders('bench-drag')
        wait(lambda: orders()['bench-drag-c'] < orders()['bench-drag-b'] < orders()['bench-drag-a'],
             'the drag did not save c, b, a: %s' % orders(), seconds=5)
        s.wait_rows(lambda rs: self.cards('bench-drag', rs)
                    == ['topic-bench-drag-c', LINE, 'topic-bench-drag-b', 'topic-bench-drag-a'],
                    'the Benched card and the card In Play did not trade places: %s' % self.cards('bench-drag', s.rows()))

    def test_a_card_let_go_on_the_shown_bench_line_stays_in_its_place(self):
        # The line is between the cards, so a card that reaches only the line has not passed the card under it.
        s = self.s
        self.bench_topics('bench-line-drop')
        s.wait_rows(lambda rs: self.line(rs) is not None, self.no_bench_line)
        if self.line(s.rows()) == 'Bench':
            s.act('press', LINE)
        before = ['topic-bench-line-drop-a', LINE, 'topic-bench-line-drop-b', 'topic-bench-line-drop-c']
        s.wait_rows(lambda rs: self.cards('bench-line-drop', rs) == before,
                    'the Bench did not show: %s' % self.cards('bench-line-drop', s.rows()))
        s.act('drag', 'topic-bench-line-drop-a', LINE)
        s.act('drag', 'topic-bench-line-drop-b', LINE, edge='bottom')
        time.sleep(2)
        self.assertEqual(self.cards('bench-line-drop', s.rows()), before, 'a card let go on the line moved')

    def test_a_card_in_play_let_go_across_the_hidden_line_on_no_card_goes_back_and_the_bench_hides_again(self):
        s = self.s
        self.bench_topics('bench-hidden-drop')
        s.wait_rows(lambda rs: self.line(rs) is not None, self.no_bench_line)
        self.hide_bench()
        before = ['topic-bench-hidden-drop-a', LINE]
        s.wait_rows(lambda rs: self.cards('bench-hidden-drop', rs) == before,
                    'the hidden Bench shows cards: %s' % self.cards('bench-hidden-drop', s.rows()))
        saved = self.orders('bench-hidden-drop')
        s.act('drag', 'topic-bench-hidden-drop-a', LINE, edge='bottom')
        s.wait_rows(lambda rs: self.cards('bench-hidden-drop', rs) == before and self.line(rs) == 'Bench',
                    'the Bench that the drag opened did not hide again: %s' % self.cards('bench-hidden-drop', s.rows()))
        time.sleep(1)
        self.assertEqual(self.orders('bench-hidden-drop'), saved, 'a card let go on no card changed the order')

    def test_a_card_in_play_dragged_back_above_the_hidden_line_hides_the_bench_before_the_drop(self):
        # The drag rests under the middle of the line, where the Bench opens (the trade check above proves that), then
        # holds the card at its own place. The drop hides the Bench too, so the check reads the rows before the drop.
        s = self.s
        self.bench_topics('bench-back-up')
        s.wait_rows(lambda rs: self.line(rs) is not None, self.no_bench_line)
        self.hide_bench()
        a, b = 'topic-bench-back-up-a', 'topic-bench-back-up-b'
        s.wait_rows(lambda rs: self.cards('bench-back-up', rs) == [a, LINE],
                    'the hidden Bench shows cards: %s' % self.cards('bench-back-up', s.rows()))
        held = s.act('drag', a, a, via=LINE, edge='bottom', hold=1)['held']
        self.assertTrue(held, 'the drag gave no rows from before the drop')
        self.assertFalse(s.has(b, held), 'the Bench that the drag opened still shows with the card back above the line')
        self.assertEqual(self.line(s.rows()), 'Bench', 'the Bench shows after the drop')

    def test_the_trade_mark_on_the_top_benched_card_shows_whole_under_the_line(self):
        # The In Play block covers the gap under the line, so a mark that reached past its card's top lost its top border.
        s = self.s
        self.bench_topics('bench-mark')
        s.wait_rows(lambda rs: self.line(rs) is not None, self.no_bench_line)
        self.show_bench()
        a, b = 'topic-bench-mark-a', 'topic-bench-mark-b'
        s.wait_rows(lambda rs: self.cards('bench-mark', rs)[:3] == [a, LINE, b],
                    'b is not the top Benched card: %s' % self.cards('bench-mark', s.rows()))
        held = s.act('drag', a, b, hold=0.5)['held']
        self.assertTrue(s.has('list-drag-trade-target', held), 'the drag shows no trade mark on b')
        mark, card, line = (frame(s.row(key, held)) for key in ('list-drag-trade-target', b, LINE))
        self.assertLessEqual(mark[1], card[1] + 0.5,
                             'the trade mark reaches %.1f points above its card, under the In Play block' % (mark[1] - card[1]))
        self.assertLess(mark[1], line[0], 'the trade mark reaches the line')

    def test_a_card_in_play_dragged_past_the_hidden_line_opens_the_bench_and_trades_with_a_benched_card(self):
        # The Benched card shows only once the drag opened the Bench, so the drag finds it after it waits on the line.
        s = self.s
        self.bench_topics('bench-hidden-trade')
        s.wait_rows(lambda rs: self.line(rs) is not None, self.no_bench_line)
        self.hide_bench()
        s.wait_rows(lambda rs: self.cards('bench-hidden-trade', rs) == ['topic-bench-hidden-trade-a', LINE],
                    'the hidden Bench shows cards: %s' % self.cards('bench-hidden-trade', s.rows()))
        s.act('drag', 'topic-bench-hidden-trade-a', 'topic-bench-hidden-trade-b', via=LINE, edge='bottom')
        orders = lambda: self.orders('bench-hidden-trade')
        wait(lambda: orders()['bench-hidden-trade-b'] < orders()['bench-hidden-trade-a'] < orders()['bench-hidden-trade-c'],
             'the drag did not save b, a, c: %s' % orders(), seconds=5)
        s.wait_rows(lambda rs: self.cards('bench-hidden-trade', rs) == ['topic-bench-hidden-trade-b', LINE]
                    and self.line(rs) == 'Bench',
                    'the Bench that the drag opened did not hide again: %s' % self.cards('bench-hidden-trade', s.rows()))
        self.show_bench()
        s.wait_rows(lambda rs: self.cards('bench-hidden-trade', rs)
                    == ['topic-bench-hidden-trade-b', LINE, 'topic-bench-hidden-trade-a', 'topic-bench-hidden-trade-c'],
                    'the card that left In Play did not take the place of the card that came: %s'
                    % self.cards('bench-hidden-trade', s.rows()))

    def test_the_benched_card_of_the_location_dragged_onto_a_card_in_play_trades_with_it(self):
        s = self.s
        windows = self.bench_topics('bench-visit-drag')
        s.wait_rows(lambda rs: self.line(rs) is not None, self.no_bench_line)
        self.hide_bench()
        s.show(windows['topic-bench-visit-drag-b'])
        s.wait_rows(lambda rs: self.cards('bench-visit-drag', rs) == ['topic-bench-visit-drag-a', LINE, 'topic-bench-visit-drag-b'],
                    'the Benched card of the Location does not show under the line: %s' % self.cards('bench-visit-drag', s.rows()))
        orders = lambda: self.orders('bench-visit-drag')
        traded = lambda: orders()['bench-visit-drag-b'] < orders()['bench-visit-drag-a'] < orders()['bench-visit-drag-c']
        for _ in range(2):
            s.act('drag', 'topic-bench-visit-drag-b', 'topic-bench-visit-drag-a')
            if self.rows_until(lambda rs: traded(), seconds=5)[0] is not None:
                break
        self.assertTrue(traded(), 'the drag did not save b, a, c: %s' % orders())
        s.wait_rows(lambda rs: self.cards('bench-visit-drag', rs) == ['topic-bench-visit-drag-b', LINE],
                    'the card it replaced did not fold into the hidden Bench: %s' % self.cards('bench-visit-drag', s.rows()))
        self.show_bench()
        s.wait_rows(lambda rs: self.cards('bench-visit-drag', rs)
                    == ['topic-bench-visit-drag-b', LINE, 'topic-bench-visit-drag-a', 'topic-bench-visit-drag-c'],
                    'the card it replaced did not take its place on the Bench: %s' % self.cards('bench-visit-drag', s.rows()))

    def test_a_shown_bench_shows_the_benched_card_of_the_location_at_its_place_in_the_list(self):
        s = self.s
        windows = self.bench_topics('bench-visit-open')
        s.wait_rows(lambda rs: self.line(rs) is not None, self.no_bench_line)
        self.hide_bench()
        s.show(windows['topic-bench-visit-open-c'])
        s.wait_rows(lambda rs: self.shown_after_line(rs) == ['topic-bench-visit-open-c'],
                    'the Benched card of the Location does not show under the line: %s' % s.ids())
        saved = self.orders('bench-visit-open')
        self.show_bench('click')
        b, c = 'topic-bench-visit-open-b', 'topic-bench-visit-open-c'
        rs = s.wait_rows(lambda rs: s.has(b, rs) and self.more_above(rs) == 1,
                         'the shown Bench does not show b above the area: %s' % self.describe('topics-more-above', s.rows()))
        self.assertGreater(self.top(b, rs), self.top(c, rs), 'the shown Bench is not in list order')
        self.assertEqual(self.orders('bench-visit-open'), saved, 'showing the Bench changed the order')

    def test_the_benched_card_of_the_location_dragged_up_and_back_below_the_hidden_line_keeps_its_place(self):
        s = self.s
        windows = self.bench_topics('bench-visit-back')
        s.wait_rows(lambda rs: self.line(rs) is not None, self.no_bench_line)
        self.hide_bench()
        s.show(windows['topic-bench-visit-back-c'])
        before = ['topic-bench-visit-back-a', LINE, 'topic-bench-visit-back-c']
        s.wait_rows(lambda rs: self.cards('bench-visit-back', rs) == before,
                    'the Benched card of the Location does not show under the line: %s' % self.cards('bench-visit-back', s.rows()))
        orders = lambda: self.orders('bench-visit-back')
        saved = orders()
        s.act('drag', 'topic-bench-visit-back-c', 'topic-bench-visit-back-c', via='topic-bench-visit-back-a')
        time.sleep(2)
        self.assertEqual(self.cards('bench-visit-back', s.rows()), before, 'the card let go below the line moved')
        self.assertEqual(orders(), saved, 'the card let go below the line changed the order')

    def test_a_click_on_a_card_of_the_shown_bench_does_not_move_it(self):
        s = self.s
        windows = self.bench_topics('bench-click')
        s.wait_rows(lambda rs: self.line(rs) is not None, self.no_bench_line)
        self.show_bench()
        order = ['topic-bench-click-a', LINE, 'topic-bench-click-b', 'topic-bench-click-c']
        rs = s.wait_rows(lambda rs: self.cards('bench-click', rs) == order,
                         'the Bench did not show in list order: %s' % self.cards('bench-click', s.rows()))
        gap_from_b_to_c = lambda rs: frame(s.row('topic-bench-click-b', rs))[0] - frame(s.row('topic-bench-click-c', rs))[1]
        before = gap_from_b_to_c(rs)
        s.act('click', 'topic-bench-click-c')
        s.wait_shown(windows['topic-bench-click-c'])
        rs = s.wait_rows(lambda rs: self.cards('bench-click', rs) == order,
                         'the click changed the order the Sidebar shows: %s' % self.cards('bench-click', s.rows()))
        self.assertAlmostEqual(gap_from_b_to_c(rs), before, delta=1, msg='the clicked card moved')

    def test_scrolling_a_long_bench_leaves_the_cards_in_play_in_place(self):
        s = self.s
        bench = self.long_bench('bench-scroll')
        fixed = ['topic-bench-scroll-a', LINE]
        rs = s.rows()
        before = self.tops(fixed + [bench[0]], rs)
        s.act('scroll', 'topics-list', from_end=10)
        rs = s.wait_rows(lambda rs: self.tops([bench[0]], rs)[bench[0]] > before[bench[0]] + 100,
                         'the Bench did not scroll: %s' % self.tops([bench[0]], s.rows()))
        self.assert_in_place(fixed, before, rs)

    def test_a_swipe_on_a_shown_bench_of_one_card_does_not_move_it(self):
        s = self.s
        self.bench_topics('bench-one', in_play=2)
        c = 'topic-bench-one-c'
        self.show_bench()
        rs = s.wait_rows(lambda rs: self.shown_after_line(rs) == [c], 'the Bench does not show one card: %s' % self.shown_after_line(s.rows()))
        before = self.top(c, rs)
        # A swipe up past the end, which bounces a list that bounces.
        swiped = s.act('scroll', 'topics-list', wheel=True, by=200, steps=10, watch=[c, 'topics-more-above'], watch_seconds=1)
        self.assertTrue(swiped['pressed'], 'the swipe found no scroll view under the Board')
        tops = [y + height for _, y, _, height in swiped['frames'][c]]
        self.assertTrue(all(abs(top - before) <= 1 for top in tops),
                        'a drawn frame showed %s away from its place under the line: %s, before %s' % (c, tops, before))
        self.assertNotIn('topics-more-above', swiped['frames'], 'the "more above" pill showed over a Bench that fits')

    def test_a_lifted_card_held_at_the_bottom_edge_scrolls_the_bench(self):
        s = self.s
        bench = self.long_bench('bench-edge')
        fixed = ['topic-bench-edge-a', LINE]
        rs = s.rows()
        before = self.tops(fixed + [bench[-1]], rs)
        scrolled = lambda rs: self.tops([bench[-1]], rs)[bench[-1]] > before[bench[-1]] + 100
        for _ in range(3):
            s.act('drag', bench[0], 'topics-list', edge='bottom', inset=10, hold=1.5)
            rs = s.rows()
            if scrolled(rs):
                break
        self.assertTrue(scrolled(rs), 'the Bench did not scroll while the card was held at its bottom edge: %s, before %s'
                        % (self.tops([bench[-1]], rs), before))
        self.assert_in_place(fixed, before, rs)
        orders = lambda: self.orders('bench-edge')
        wait(lambda: orders()['bench-edge-b'] > orders()['bench-edge-c'], 'the drop did not save: %s' % orders(), seconds=5)

    def test_a_card_in_play_trades_with_the_card_it_is_let_go_on_in_a_scrolled_bench(self):
        s = self.s
        prefix = 'bench-scrolled-trade'
        bench = self.long_bench(prefix)
        rs = s.rows()
        area_top = frame(s.row(bench[0], rs))[1] + 6
        list_bottom = frame(s.row('topics-list', rs))[0]
        last = frame(s.row(bench[-1], rs))
        last_card_mid_area = (area_top - list_bottom) / 2 - (last[1] - last[0]) - 6
        s.act('scroll', 'topics-list', from_end=last_card_mid_area)
        rs = s.wait_rows(lambda rs: frame(s.row(bench[0], rs))[1] > area_top + 100, 'the Bench did not scroll')
        middle = (area_top + list_bottom) / 2
        target = min(bench, key=lambda key: abs(sum(frame(s.row(key, rs))) / 2 - middle))
        self.assertGreater(bench.index(target), 5, 'the card in the middle of the Bench area is not far down the Bench')
        by_order = lambda: [name for name, _ in sorted(self.orders(prefix).items(), key=lambda item: (item[1], item[0]))]
        before = by_order()
        a, other = prefix + '-a', target[len('topic-'):]
        expected = [other if name == a else a if name == other else name for name in before]
        s.act('drag', 'topic-%s-a' % prefix, target)
        wait(lambda: by_order() == expected, 'the card In Play did not trade with %s: %s' % (other, by_order()), seconds=5)


if __name__ == '__main__':
    unittest.main()
