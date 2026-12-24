"""Topics in the Sidebar: the cards below the Bench line wait on the Bench, behind that one line.

The Bench line is a button, so `press` shows or hides the Bench through its accessibility action.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.topics_bench_sidebar
"""

import math
import re
import time
import unittest

from scripts.verify.sandbox import frame, wait, e2e, scaled
from scripts.verify.topics_sidebar import SHELL, TopicsSidebar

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

    @e2e('drawing:scroll-place')
    def test_a_scroll_or_a_jump_keeps_the_cards_in_play_in_place_and_puts_its_target_under_the_line(self):
        self.run_rows([
            ('the Bench shown on the Benched card of the Location', 'place-open-far', self.location_card_keeps_its_place),
            ('a click on more above', 'place-more-above', self.more_above_scrolls_the_nearest_hidden_card),
            ('a Jump To a Benched card out of view', 'place-jump', self.jump_scrolls_the_benched_card_under_the_pill),
            ('a scroll of a long Bench', 'place-scroll', self.scroll_keeps_the_cards_in_play_in_place),
            ('the Bench shown on a card In Play opens at its top', 'bench-open-top', self.bench_shown_on_a_card_in_play_opens_at_its_top),
        ])

    def location_card_keeps_its_place(self, prefix):
        s = self.s
        windows, bench = self.far_bench(prefix)
        z = bench[-1]
        self.hide_bench()
        s.show(windows[z])
        rs = s.wait_rows(lambda rs: self.shown_after_line(rs) == [z],
                         lambda: 'the Benched card of the Location does not show alone under the line: %s' % self.shown_after_line(s.rows()))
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

    def more_above_scrolls_the_nearest_hidden_card(self, prefix):
        s = self.s
        windows, bench = self.far_bench(prefix)
        z = bench[-1]
        self.hide_bench()
        s.show(windows[z])
        s.wait_rows(lambda rs: self.shown_after_line(rs) == [z], 'the Benched card of the Location does not show under the line')
        self.show_bench('click')
        s.wait_rows(lambda rs: self.more_above(rs) == len(bench) - 1, 'the "more above" pill does not count the cards before z')
        s.act('press', 'topics-more-above')
        rs = s.wait_rows(lambda rs: abs(self.under_pill(bench[-2], rs)) <= 1,
                         lambda: 'the click did not scroll %s under the pill: %s' % (bench[-2], self.under_pill(bench[-2], s.rows())))
        self.assertEqual(self.more_above(rs), len(bench) - 2, 'the pill does not count one card less after the click')

    def jump_scrolls_the_benched_card_under_the_pill(self, prefix):
        s = self.s
        windows, bench = self.far_bench(prefix)
        z = bench[-1]
        s.show(windows['topic-%s-a' % prefix])
        self.show_bench()
        s.wait_rows(lambda rs: s.has(z, rs) and self.top(z, rs) < frame(s.row('topics-list', rs))[0],
                    'the last Benched card is in view')
        s.show(windows[z])
        s.wait_rows(lambda rs: abs(self.under_pill(z, rs)) <= 1,
                    lambda: 'the Jump To did not scroll %s under the pill: %s' % (z, self.under_pill(z, s.rows())))

    def scroll_keeps_the_cards_in_play_in_place(self, prefix):
        s = self.s
        bench = self.long_bench(prefix)
        fixed = ['topic-%s-a' % prefix, LINE]
        rs = s.rows()
        before = self.tops(fixed + [bench[0]], rs)
        s.act('scroll', 'topics-list', from_end=10)
        rs = s.wait_rows(lambda rs: self.tops([bench[0]], rs)[bench[0]] > before[bench[0]] + 100,
                         lambda: 'the Bench did not scroll: %s' % self.tops([bench[0]], s.rows()))
        self.assert_in_place(fixed, before, rs)

    def bench_shown_on_a_card_in_play_opens_at_its_top(self, prefix):
        s = self.s
        windows, bench = self.far_bench(prefix)
        self.hide_bench()
        s.show(windows['topic-%s-a' % prefix])
        s.wait_rows(lambda rs: self.shown_after_line(rs) == [], 'the hidden Bench shows cards: %s' % self.shown_after_line(s.rows()))
        self.show_bench()
        rs = s.wait_rows(lambda rs: s.has(bench[0], rs), 'the Bench did not show its first card')
        self.assertAlmostEqual(self.under_line(bench[0], rs), 0, delta=1, msg='the first Benched card is not directly under the line')
        self.assertIsNone(self.more_above(rs), 'a Bench at its top shows a "more above" pill')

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

    def settled_line(self):
        """The line's label once it is a label: just after a drag or a new card the list can be without the line."""
        rs = self.s.wait_rows(lambda rs: self.line(rs) in ('Bench', 'Hide Bench'), 'the Bench line does not show')
        return self.line(rs)

    def hide_bench(self):
        if self.settled_line() == 'Hide Bench':
            self.s.act('press', LINE)
        self.s.wait_rows(lambda rs: self.line(rs) == 'Bench', 'the Bench did not hide')

    def show_bench(self, command='press'):
        """`command='click'` shows it as the user's click does. After the driver's press, the scroll that keeps the
        Location's Benched card in place lands a frame late or not at all, and the Bench opens at its top."""
        if self.settled_line() == 'Bench':
            self.s.act(command, LINE)
        self.s.wait_rows(lambda rs: self.line(rs) == 'Hide Bench', 'the Bench did not show')

    def layout(self, prefix):
        """The cards of the check's Topics in the order that the app wrote, with `|` for the Bench line. The app writes the order that the Sidebar shows, so this is the Sidebar order after a restart
        too. The dump of a shown Bench lists the block over the Bench in no fixed order, so a check reads this."""
        cards = [(r.get('order', 0), r['id'][len(prefix) + 1:])
                 for r in self.records().values() if r['id'].startswith(prefix + '-') and not r.get('settled_at')]
        cards.append((self.store.bench_line(), '|'))
        return ' '.join(name for _, name in sorted(cards))

    def cards(self, prefix, rs):
        """The cards of the check's Topics and the Bench line, in Sidebar order."""
        return [key for key in self.s.ids(rs) if key.startswith('topic-' + prefix) and '-session-' not in key or key == LINE]

    def card_sequence(self, prefix):
        """The ids of the check's Topics by order."""
        return [i for i, _ in sorted(self.orders(prefix).items(), key=lambda item: item[1])]

    def orders(self, prefix):
        return {i: r.get('order') for i, r in self.records().items() if i.startswith(prefix + '-')}

    def drop_slot_shows_after_the_top_benched_card_under_the_line(self, prefix):
        # The slot shows where the card lands: after b, which is under the line, so the card goes to the Bench.
        s = self.s
        self.bench_topics(prefix)
        s.wait_rows(lambda rs: self.line(rs) is not None, self.no_bench_line)
        self.show_bench()
        a, b = 'topic-%s-a' % prefix, 'topic-%s-b' % prefix
        s.wait_rows(lambda rs: self.cards(prefix, rs)[:3] == [a, LINE, b],
                    'b is not the top Benched card: %s' % self.cards(prefix, s.rows()))
        held = s.act('drag', a, b, edge='bottom', hold=0.5)['held']
        self.assertTrue(s.has('list-drag-drop-slot', held), 'the drag shows no slot where a lands')
        slot, card = (frame(s.row(key, held)) for key in ('list-drag-drop-slot', b))
        self.assertLessEqual(slot[1], card[0] + 0.5,
                             'the slot is %.1f points above the bottom of b, and a lands after b' % (slot[1] - card[0]))
        # The drop saves a after b once the card glided there. Wait for the save, so that the clean-up removes the
        # records after it: the save of a removed Topic fails, and its modal alert stops the App Window for the next rows.
        orders = lambda: self.orders(prefix)
        wait(lambda: orders()[prefix + '-b'] < orders()[prefix + '-a'] < orders()[prefix + '-c'],
             lambda: 'the drag did not save b, a, c: %s' % orders(), seconds=5)

    @e2e('gesture:click-not-drag')
    def test_a_press_released_in_place_is_a_click_on_every_draggable_row_and_card(self):
        self.run_rows([
            ('a Window row in a Topic card', 'click-window', self.click_on_a_window_row),
            ('a Topic card In Play', 'click-card', self.click_on_a_card_in_play),
            ('a card of the shown Bench', 'click-bench', self.click_on_a_card_of_the_shown_bench),
            ('a swipe on a shown Bench of one card', 'click-swipe', self.swipe_on_a_shown_bench_of_one_card),
        ])

    def click_on_a_window_row(self, prefix):
        s = self.s
        topic = prefix + '-t'
        self.write_topic(topic, topic.capitalize(), order=-3000002)
        sid = self.new_session('beta/' + topic, self.beta, topic=topic)
        windows = [s.tmux('display-message', '-p', '-t', sid + ':', '#{window_id}')]
        windows += [s.tmux('new-window', '-d', '-P', '-F', '#{window_id}', '-t', sid + ':', '-c', str(self.beta), SHELL)
                    for _ in range(2)]
        tmux_order = lambda: s.tmux('list-windows', '-t', sid, '-F', '#{window_id}').split()
        rows = lambda rs: [w for w in windows if s.has('topic-window-' + w, rs)]
        s.show(windows[0])
        # The app can list the Session under No Topic before it reads the Topic option, and the Window rows then move
        # into the Topic card. A click while they move is lost or hits the next row, so wait for the card's Windows.
        s.wait_rows(lambda rs: rows(rs) == windows,
                    lambda: 'the Topic card does not list the Windows: %s' % rows(s.rows()))
        s.act('click', 'topic-window-' + windows[2])
        s.wait_shown(windows[2])
        self.assertEqual(tmux_order(), windows, 'a click moved a Window')

    def click_on_a_card_in_play(self, prefix):
        # The pressed card sinks and stands on its plate until the pointer moves 4 points; let go before that, the press
        # is a click at once.
        s = self.s
        card, below = prefix + '-a', prefix + '-b'
        self.write_topic(card, card.capitalize(), order=-3000001)
        self.write_topic(below, below.capitalize(), order=-3000000)
        sid = self.new_session('beta/' + card, self.beta, topic=card)
        window = s.tmux('display-message', '-p', '-t', sid + ':', '#{window_id}')
        # On base the app shows no Window of the card, so the card is closed before the click.
        s.show(s.tmux('display-message', '-p', '-t', 'base:', '#{window_id}'))
        cards = lambda rs: [k for k in self.topic_rows(rs) if k.startswith('topic-%s-' % prefix)]
        s.wait_rows(lambda rs: len(cards(rs)) == 2, 'no cards for the two Topics')
        rs = s.reveal('topic-' + card)
        self.assertFalse(s.has('topic-window-' + window, rs), 'the card is open before the click')
        s.act('click', 'topic-' + card)
        s.wait_shown(window)
        rs = s.wait_rows(lambda rs: s.has('topic-window-' + window, rs), 'a press released in place did not open the card')
        self.assertEqual(cards(rs), ['topic-' + card, 'topic-' + below], 'a click moved the card')
        orders = self.orders(prefix)
        self.assertLess(orders[card], orders[below], 'a click changed the saved order: %s' % orders)

    def click_on_a_card_of_the_shown_bench(self, prefix):
        s = self.s
        windows = self.bench_topics(prefix)
        s.wait_rows(lambda rs: self.line(rs) is not None, self.no_bench_line)
        self.show_bench()
        a, b, c = ('topic-%s-%s' % (prefix, name) for name in 'abc')
        order = [a, LINE, b, c]
        rs = s.wait_rows(lambda rs: self.cards(prefix, rs) == order,
                         lambda: 'the Bench did not show in list order: %s' % self.cards(prefix, s.rows()))
        gap_from_b_to_c = lambda rs: frame(s.row(b, rs))[0] - frame(s.row(c, rs))[1]
        before = gap_from_b_to_c(rs)
        s.act('click', c)
        s.wait_shown(windows[c])
        rs = s.wait_rows(lambda rs: self.cards(prefix, rs) == order,
                         lambda: 'the click changed the order the Sidebar shows: %s' % self.cards(prefix, s.rows()))
        self.assertAlmostEqual(gap_from_b_to_c(rs), before, delta=1, msg='the clicked card moved')

    def swipe_on_a_shown_bench_of_one_card(self, prefix):
        s = self.s
        self.bench_topics(prefix, in_play=2)
        c = 'topic-%s-c' % prefix
        self.show_bench()
        # The scroll that keeps the card in place can land a frame after the Bench shows (`show_bench`), and a place
        # read before it would count that late move as a bounce. A top that two dumps agree on is the card's place.
        tops = []
        def one_card_still(rs):
            if self.shown_after_line(rs) != [c]:
                return False
            tops.append(self.top(c, rs))
            return tops[-2:] == [tops[-1]] * 2
        rs = s.wait_rows(one_card_still, lambda: 'the Bench does not show one card that stands still: %s, tops %s'
                         % (self.shown_after_line(s.rows()), tops))
        before = self.top(c, rs)
        # A swipe up past the end, which bounces a list that bounces.
        swiped = s.act('scroll', 'topics-list', wheel=True, by=200, steps=10, watch=[c, 'topics-more-above'], watch_seconds=1)
        self.assertTrue(swiped['pressed'], 'the swipe found no scroll view under the Board')
        tops = [y + height for _, y, _, height in swiped['frames'][c]]
        self.assertTrue(all(abs(top - before) <= 1 for top in tops),
                        'a drawn frame showed %s away from its place under the line: %s, before %s' % (c, tops, before))
        self.assertNotIn('topics-more-above', swiped['frames'], 'the "more above" pill showed over a Bench that fits')

    def run_rows(self, rows):
        """Runs each row as a subtest. A row makes the Topics of its own prefix, and its clean-up removes them before
        the next row, so a row does not see the cards or the Bench line of another row."""
        for name, prefix, row in rows:
            with self.subTest(name):
                try:
                    row(prefix)
                finally:
                    self.doCleanups()
                    self.s.wait_rows(lambda rs: not any(key.startswith('topic-%s-' % prefix) for key in self.s.ids(rs)),
                                     lambda: 'the cards of row %s did not go: %s' % (prefix, self.cards(prefix, self.s.rows())))

    @e2e('gesture:card-drag')
    def test_a_dragged_card_follows_the_pointer_and_its_drop_lands_next_to_a_card_or_goes_back(self):
        self.run_rows([
            ('a card In Play onto a card In Play', 'bench-in-play', self.in_play_onto_in_play),
            ('a card In Play to the hidden line follows the pointer', 'bench-past-line', self.in_play_follows_the_pointer_past_the_hidden_line),
            ('a card In Play let go past the middle of the hidden line', 'bench-hidden-drop', self.in_play_let_go_on_the_hidden_line),
            ('a card In Play held back above the hidden line', 'bench-back-up', self.in_play_held_back_above_the_hidden_line),
            ('a card In Play past the hidden line, let go after a Benched card', 'bench-hidden-move', self.in_play_onto_a_hidden_benched_card),
            ('a Benched card across the shown line, let go before a card In Play', 'bench-drag', self.benched_onto_in_play),
            ('a card let go on the shown line, then past its middle', 'bench-line-drop', self.let_go_on_the_shown_line),
            ('the Benched card of the Location, let go before a card In Play', 'bench-visit-drag', self.location_card_onto_in_play),
            ('the Benched card of the Location back below the hidden line', 'bench-visit-back', self.location_card_back_below_the_line),
            ('a held drag onto the top Benched card shows the slot after it', 'bench-slot',
             self.drop_slot_shows_after_the_top_benched_card_under_the_line),
        ])

    def in_play_onto_in_play(self, prefix):
        # TestDriver `drag` moves as soon as it presses, so the card lifts on the move, with no long press.
        self.bench_topics(prefix, in_play=2)
        self.hide_bench()
        a, b = 'topic-%s-a' % prefix, 'topic-%s-b' % prefix
        self.s.wait_rows(lambda rs: self.cards(prefix, rs) == [a, b, LINE],
                         lambda: 'the two cards In Play do not show above the line: %s' % self.cards(prefix, self.s.rows()))
        self.s.act('drag', b, a)
        orders = lambda: self.orders(prefix)
        wait(lambda: orders()[prefix + '-b'] < orders()[prefix + '-a'] < orders()[prefix + '-c'],
             lambda: 'the drag did not save b, a, c: %s' % orders(), seconds=5)
        self.s.wait_rows(lambda rs: self.cards(prefix, rs) == [b, a, LINE],
                         lambda: 'the Sidebar does not show the saved order: %s' % self.cards(prefix, self.s.rows()))

    def in_play_follows_the_pointer_past_the_hidden_line(self, prefix):
        # The drag presses the card's centre and lets go 8 points under the top of the 20-point line, so the pointer
        # never passes the line's middle. The Location is the card In Play, so no No Topic card shows under the line,
        # and the line ends the list: before the fix, the card stopped there and did not follow the pointer.
        s = self.s
        windows = self.bench_topics(prefix)
        self.hide_bench()
        a, b = 'topic-%s-a' % prefix, 'topic-%s-b' % prefix
        s.show(windows[a])
        rs = s.wait_rows(lambda rs: self.cards(prefix, rs) == [a, LINE]
                         and not any(key.startswith('no-topic') for key in s.ids(rs)),
                         lambda: 'the line does not end the list: %s' % s.ids())
        bottom, top = frame(s.row(a, rs))
        pointer_travel = (bottom + top) / 2 - (frame(s.row(LINE, rs))[1] - 8)
        saved = self.layout(prefix)
        # The drag rests at its end before it lets go: a loaded Mac may draw no frame between the last move and the let
        # go, and the rows of the rest show where the card is while the pointer still holds it.
        dragged = s.act('drag', a, LINE, inset=8, hold=0.5, watch=[a, b], watch_seconds=1)
        self.assertTrue(dragged['held'], 'the drag gave no rows from before the drop')
        card_travel = bottom - min([y for _, y, _, _ in dragged['frames'][a]] + [frame(s.row(a, dragged['held']))[0]])
        self.assertGreater(card_travel, pointer_travel - 2,
                           'the card stopped at the line: it went %.0f points down, the pointer %.0f' % (card_travel, pointer_travel))
        self.assertFalse(dragged['frames'].get(b), 'the Bench opened while the pointer was above the line')
        self.assertEqual(self.line(s.rows()), 'Bench', 'the Bench shows after the drop')
        # absence: the card let go above the line does not change the order that the app writes.
        time.sleep(scaled(1))
        self.assertEqual(self.layout(prefix), saved, 'a card let go above the line changed the order')

    def in_play_let_go_on_the_hidden_line(self, prefix):
        s = self.s
        self.bench_topics(prefix)
        self.hide_bench()
        before = ['topic-%s-a' % prefix, LINE]
        s.wait_rows(lambda rs: self.cards(prefix, rs) == before,
                    lambda: 'the hidden Bench shows cards: %s' % self.cards(prefix, s.rows()))
        # The lower quarter of the line is past its middle, so a, which passed no Benched card, goes first on the Bench.
        s.act('drag', 'topic-%s-a' % prefix, LINE, edge='bottom')
        wait(lambda: self.layout(prefix) == '| a b c',
             lambda: 'a card let go past the middle of the line did not go first on the Bench: %s' % self.layout(prefix), seconds=5)
        s.wait_rows(lambda rs: self.cards(prefix, rs)[:1] == [LINE] and self.line(rs) == 'Bench',
                    lambda: 'the Bench that the drag opened did not hide again: %s' % self.cards(prefix, s.rows()))

    def in_play_held_back_above_the_hidden_line(self, prefix):
        # The drag rests under the middle of the line, where the Bench opens, then holds the card at its own place.
        # The drop hides the Bench too, so the row reads the rows before the drop.
        s = self.s
        self.bench_topics(prefix)
        self.hide_bench()
        a, b = 'topic-%s-a' % prefix, 'topic-%s-b' % prefix
        s.wait_rows(lambda rs: self.cards(prefix, rs) == [a, LINE],
                    lambda: 'the hidden Bench shows cards: %s' % self.cards(prefix, s.rows()))
        held = s.act('drag', a, a, via=LINE, edge='bottom', hold=1)['held']
        self.assertTrue(held, 'the drag gave no rows from before the drop')
        self.assertFalse(s.has(b, held), 'the Bench that the drag opened still shows with the card back above the line')
        self.assertEqual(self.line(s.rows()), 'Bench', 'the Bench shows after the drop')

    def in_play_onto_a_hidden_benched_card(self, prefix):
        # The Benched card shows only once the drag opened the Bench, so the drag finds it after it waits on the line.
        # The pointer passes c's middle, so a lands after c, and the line stays between b and c.
        s = self.s
        self.bench_topics(prefix, in_play=2)
        self.hide_bench()
        a, b, c = ('topic-%s-%s' % (prefix, name) for name in 'abc')
        s.wait_rows(lambda rs: self.cards(prefix, rs) == [a, b, LINE],
                    lambda: 'the hidden Bench shows cards: %s' % self.cards(prefix, s.rows()))
        s.act('drag', a, c, via=LINE, edge='bottom')
        orders = lambda: self.orders(prefix)
        wait(lambda: orders()[prefix + '-b'] < orders()[prefix + '-c'] < orders()[prefix + '-a'],
             lambda: 'the drag did not save b, c, a: %s' % orders(), seconds=5)
        s.wait_rows(lambda rs: self.cards(prefix, rs) == [b, LINE] and self.line(rs) == 'Bench',
                    lambda: 'the Bench that the drag opened did not hide again: %s' % self.cards(prefix, s.rows()))
        self.show_bench()
        s.wait_rows(lambda rs: self.cards(prefix, rs) == [b, LINE, c, a],
                    lambda: 'the card that left In Play did not go after c on the Bench: %s' % self.cards(prefix, s.rows()))

    def benched_onto_in_play(self, prefix):
        s = self.s
        self.bench_topics(prefix)
        self.show_bench()
        a, b, c = ('topic-%s-%s' % (prefix, name) for name in 'abc')
        s.wait_rows(lambda rs: self.cards(prefix, rs) == [a, LINE, b, c],
                    lambda: 'the Bench did not show: %s' % self.cards(prefix, s.rows()))
        s.act('drag', c, a)
        # The Sidebar shows the new order before the app saves it. Wait for the save, so that the clean-up removes the
        # records after it and the save does not bring a Topic back for the next row.
        orders = lambda: self.orders(prefix)
        wait(lambda: orders()[prefix + '-c'] < orders()[prefix + '-a'] < orders()[prefix + '-b'],
             lambda: 'the drag did not save c, a, b: %s' % orders(), seconds=5)
        s.wait_rows(lambda rs: self.cards(prefix, rs) == [c, a, LINE, b],
                    lambda: 'the Benched card did not go before the card In Play, with the line after a: %s' % self.cards(prefix, s.rows()))

    def let_go_on_the_shown_line(self, prefix):
        # A card that reaches the line on its own side of the middle has not crossed it. Past the middle, it lands next
        # to the line on the other side.
        s = self.s
        self.bench_topics(prefix)
        self.show_bench()
        a, b, c = ('topic-%s-%s' % (prefix, name) for name in 'abc')
        before = [a, LINE, b, c]
        s.wait_rows(lambda rs: self.cards(prefix, rs) == before,
                    lambda: 'the Bench did not show: %s' % self.cards(prefix, s.rows()))
        saved = self.orders(prefix)
        s.act('drag', a, LINE)
        s.act('drag', b, LINE, edge='bottom')
        # absence: a card let go on the line does not move.
        time.sleep(scaled(2))
        self.assertEqual(self.cards(prefix, s.rows()), before, 'a card let go on the line moved')
        self.assertEqual(self.orders(prefix), saved, 'a card let go on the line changed the order')
        # The upper quarter of the line is past its middle from below, so b goes last above the line.
        s.act('drag', b, LINE)
        wait(lambda: self.layout(prefix) == 'a b | c',
             lambda: 'a Benched card let go past the middle of the line did not go last above it: %s' % self.layout(prefix),
             seconds=5)

    def location_card_onto_in_play(self, prefix):
        s = self.s
        windows = self.bench_topics(prefix)
        self.hide_bench()
        a, b, c = ('topic-%s-%s' % (prefix, name) for name in 'abc')
        s.show(windows[b])
        s.wait_rows(lambda rs: self.cards(prefix, rs) == [a, LINE, b],
                    lambda: 'the Benched card of the Location does not show under the line: %s' % self.cards(prefix, s.rows()))
        orders = lambda: self.orders(prefix)
        moved = lambda: orders()[prefix + '-b'] < orders()[prefix + '-a'] < orders()[prefix + '-c']
        # While another change of the Topics runs, as the clean-up of the row before, the card's drag does nothing.
        for _ in range(2):
            s.act('drag', b, a)
            if self.s.rows_until(lambda rs: moved(), seconds=5)[0] is not None:
                break
        self.assertTrue(moved(), 'the drag did not save b, a, c: %s' % orders())
        s.wait_rows(lambda rs: self.cards(prefix, rs) == [b, a, LINE],
                    lambda: 'the card did not go before a, above the line: %s' % self.cards(prefix, s.rows()))
        self.show_bench()
        s.wait_rows(lambda rs: self.cards(prefix, rs) == [b, a, LINE, c],
                    lambda: 'the Bench does not hold c alone: %s' % self.cards(prefix, s.rows()))

    def location_card_back_below_the_line(self, prefix):
        s = self.s
        windows = self.bench_topics(prefix)
        self.hide_bench()
        a, c = 'topic-%s-a' % prefix, 'topic-%s-c' % prefix
        s.show(windows[c])
        before = [a, LINE, c]
        s.wait_rows(lambda rs: self.cards(prefix, rs) == before,
                    lambda: 'the Benched card of the Location does not show under the line: %s' % self.cards(prefix, s.rows()))
        saved = self.orders(prefix)
        s.act('drag', c, c, via=a)
        # absence: the card let go below the line does not move.
        time.sleep(scaled(2))
        self.assertEqual(self.cards(prefix, s.rows()), before, 'the card let go below the line moved')
        self.assertEqual(self.orders(prefix), saved, 'the card let go below the line changed the order')

    @e2e('gesture:card-drag')
    def test_a_dragged_bench_line_moves_only_the_line(self):
        self.run_rows([
            ('down between two Benched cards', 'bench-line-move', self.line_down_between_benched_cards),
            ('up from under the last card, then above the first card', 'bench-line-end', self.line_up_from_the_end),
        ])

    def line_down_between_benched_cards(self, prefix):
        s = self.s
        self.bench_topics(prefix)
        self.show_bench()
        a, b, c = ('topic-%s-%s' % (prefix, name) for name in 'abc')
        s.wait_rows(lambda rs: self.cards(prefix, rs) == [a, LINE, b, c],
                    lambda: 'the Bench did not show: %s' % self.cards(prefix, s.rows()))
        sequence, line = self.card_sequence(prefix), self.store.bench_line()
        s.act('drag', LINE, b, edge='bottom')
        wait(lambda: self.store.bench_line() != line, 'the drag did not move the line', seconds=5)
        self.assertEqual(self.layout(prefix), 'a b | c')
        self.assertEqual(self.card_sequence(prefix), sequence, 'the drag of the line changed the order of the cards')
        s.wait_rows(lambda rs: self.cards(prefix, rs) == [a, b, LINE, c],
                    lambda: 'the Sidebar does not split after b: %s' % self.cards(prefix, s.rows()))

    def line_up_from_the_end(self, prefix):
        s = self.s
        self.bench_topics(prefix, in_play=3)
        a, b, c = ('topic-%s-%s' % (prefix, name) for name in 'abc')
        s.wait_rows(lambda rs: self.cards(prefix, rs) == [a, b, c, LINE],
                    lambda: 'the line does not show under the last card: %s' % self.cards(prefix, s.rows()))
        self.assertEqual(self.layout(prefix), 'a b c |')
        # The lifted line shows a hidden Bench only while it moves. A Bench that shows before the drag stays shown
        # after the drop, so the row hides it first.
        self.hide_bench()
        orders = self.orders(prefix)
        s.act('drag', LINE, b)
        wait(lambda: self.layout(prefix) == 'a | b c', lambda: 'the drag did not bring the line up: %s' % self.layout(prefix), seconds=5)
        s.wait_rows(lambda rs: self.cards(prefix, rs) == [a, LINE],
                    lambda: 'the Bench did not hide the cards below the line: %s' % self.cards(prefix, s.rows()))
        self.show_bench()
        s.wait_rows(lambda rs: self.cards(prefix, rs) == [a, LINE, b, c],
                    lambda: 'the Bench does not hold b and c: %s' % self.cards(prefix, s.rows()))
        s.act('drag', LINE, a)
        wait(lambda: self.layout(prefix) == '| a b c',
             lambda: 'the drag did not put the line above the first card: %s' % self.layout(prefix), seconds=5)
        self.assertEqual(self.orders(prefix), orders, 'a drag of the line changed the order of a card')
        s.wait_rows(lambda rs: self.cards(prefix, rs) == [LINE, a, b, c],
                    lambda: 'the Sidebar does not show the line above every card: %s' % self.cards(prefix, s.rows()))

    @e2e('gesture:card-drag')
    def test_a_card_dragged_in_a_long_bench_scrolls_it_and_lands_next_to_a_card(self):
        self.run_rows([
            ('a card held at the bottom edge', 'bench-edge', self.held_at_the_bottom_edge_scrolls_the_bench),
            ('a card In Play onto a card far down a scrolled Bench', 'bench-scrolled-move', self.in_play_onto_a_scrolled_benched_card),
        ])

    def held_at_the_bottom_edge_scrolls_the_bench(self, prefix):
        s = self.s
        bench = self.long_bench(prefix)
        fixed = ['topic-%s-a' % prefix, LINE]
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
        orders = lambda: self.orders(prefix)
        wait(lambda: orders()[prefix + '-b'] > orders()[prefix + '-c'], lambda: 'the drop did not save: %s' % orders(), seconds=5)

    def in_play_onto_a_scrolled_benched_card(self, prefix):
        s = self.s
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
        expected = [name for name in before if name != a]
        expected.insert(expected.index(other) + 1, a)
        s.act('drag', 'topic-%s-a' % prefix, target, edge='bottom')
        wait(lambda: by_order() == expected, lambda: 'the card In Play did not go after %s: %s' % (other, by_order()), seconds=5)


if __name__ == '__main__':
    unittest.main()
