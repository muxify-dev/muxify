"""Choose Unbenched, Replace from Bench and Move Topic Up and Down set which cards are above the Bench line.

The driver cannot type keys. A check opens Commands from its View menu item and calls the search field's
accessibility actions for the keys. A press on a row of a check step is a click, which checks it as Space does, and a
press on a row of a choose-a-row step is what Return on it does (UI/CommandPaletteView.swift).

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.palette_choose_unbenched
"""

import unittest

from scripts.verify.palette_fixture import PaletteFixture
from scripts.verify.sandbox import wait


LINE = 'topics-bench-line'


class PaletteChooseUnbenched(PaletteFixture):
    TAGS = {'work': '{}'}

    def board(self, prefix, *extra, rs=None):
        """The Sidebar's cards of the check's Topics, `extra` card identifiers and the Bench line, in Sidebar order. A card
        below the line shows only while it is the Location's, so a check reads the results from here."""
        rs = self.s.rows() if rs is None else rs
        return [k for k in self.s.ids(rs) if (k.startswith('topic-' + prefix) and '-session-' not in k) or k in extra or k == LINE]

    def wait_board(self, expected, prefix, *extra):
        self.s.wait_rows(lambda rs: self.board(prefix, *extra, rs=rs) == expected,
                         lambda: 'the Sidebar shows %s, not %s' % (self.board(prefix, *extra), expected))

    def base_board_session(self):
        """The Board Session of the fixture's base Session in the state database, or None."""
        return next((row for row in self.store.board_sessions() if row['session'].get('name') == 'base'), None)

    def take_base_off_board(self):
        for row in self.store.board_sessions():
            if row['session'].get('name') == 'base':
                self.store.remove_board_session(row['id'])

    def absent(self, title):
        self.s.open_palette('Commands', title)
        present = self.s.has('palette-row-command-' + title)
        self.s.act('action', 'palette-search', 'Close')
        return not present

    def test_choose_unbenched_checks_the_cards_then_gives_each_a_position(self):
        s = self.s
        self.topic('cu-p', order=-1, pinned=True)
        for order, (name, tags) in enumerate([('cu-a', []), ('cu-b', []), ('cu-c', ['work']), ('cu-d', ['work'])]):
            self.topic(name, order=order, tags=tags)
        self.store.place_bench_line(above=2)
        key = lambda name: 'palette-row-topic-cu-' + name
        rows = lambda rs: [k for k in s.ids(rs) if k.startswith('palette-row-topic-cu-')]
        checked = lambda rs: [k for k in rows(rs) if 'checked' in s.row(k, rs).get('accessibilityValue', '')]
        s.wait_rows(lambda rs: s.has('topic-cu-b', rs) and not s.has('topic-cu-c', rs), 'the Bench line is not after cu-b')
        self.s.run_command('Choose Unbenched…')
        rs = s.wait_rows(lambda rs: 'Choose Unbenched › Check' in self.text('palette-breadcrumb', rs) and len(rows(rs)) == 4,
                         lambda: 'Choose Unbenched did not list the cards: %s' % rows(s.rows()))
        self.assertEqual(rows(rs), [key('a'), key('b'), key('c'), key('d')], 'the step lists a Pinned Topic, or not in Board order')
        self.assertEqual(checked(rs), [key('a'), key('b')], 'the cards above the line do not start checked')

        s.act('set', 'palette-search', '#work')
        s.wait_rows(lambda rs: rows(rs) == [key('c'), key('d')], lambda: '#work did not narrow the rows: %s' % rows(s.rows()))
        s.act('press', key('c'))
        s.act('press', key('d'))
        s.act('set', 'palette-search', '')
        s.wait_rows(lambda rs: len(rows(rs)) == 4, 'the empty query did not list every card')
        s.act('action', 'palette-search', 'Space')
        rs = s.wait_rows(lambda rs: checked(rs) == [key('b'), key('c'), key('d')],
                         lambda: 'Space in the empty field did not uncheck the first row: %s' % checked(s.rows()))
        note = self.text('palette-note', rs)
        self.assertIn('3 checked: they go above the Bench line.', note)
        self.assertNotIn('Guest', note)
        self.assertNotIn('Open Place', note)
        s.act('press', key('a'))
        s.wait_rows(lambda rs: len(checked(rs)) == 4, lambda: 'a click did not check the row: %s' % checked(s.rows()))

        s.act('action', 'palette-search', 'Accept')
        position = lambda name: 'palette-row-position-topic-cu-' + name
        positions = lambda rs: [k for k in s.ids(rs) if k.startswith('palette-row-position-topic-cu-')]
        s.wait_rows(lambda rs: 'Position 1' in self.text('palette-breadcrumb', rs)
                    and positions(rs) == [position('a'), position('b'), position('c'), position('d')],
                    lambda: 'Position 1 does not list the checked cards in list order: %s' % positions(s.rows()))
        s.act('press', position('d'))
        s.wait_rows(lambda rs: 'Position 2' in self.text('palette-breadcrumb', rs) and positions(rs) == [position('a'), position('b'), position('c')],
                    lambda: 'Position 2 does not list the cards that are left: %s' % positions(s.rows()))
        s.act('action', 'palette-search', 'Back')
        s.wait_rows(lambda rs: 'Position 1' in self.text('palette-breadcrumb', rs) and len(positions(rs)) == 4, 'Back did not go back one position')
        s.act('press', position('c'))
        s.wait_rows(lambda rs: 'Position 2' in self.text('palette-breadcrumb', rs), 'Position 2 did not open')
        s.act('press', position('b'))
        s.wait_rows(lambda rs: 'Position 3' in self.text('palette-breadcrumb', rs) and positions(rs) == [position('a'), position('d')],
                    lambda: 'Position 3 does not list the two cards that are left: %s' % positions(s.rows()))
        s.act('press', position('d'))
        s.wait_rows(lambda rs: not s.has('palette-search', rs), 'Choose Unbenched did not close the palette')
        # All four checked, so all above the line, in the order the positions gave.
        self.wait_board(['topic-cu-p', 'topic-cu-c', 'topic-cu-b', 'topic-cu-d', 'topic-cu-a', LINE], 'cu-')

    def test_command_return_on_a_position_gives_the_cards_with_none_their_list_order_and_ends(self):
        s = self.s
        for order, name in enumerate(['cr-a', 'cr-b', 'cr-c', 'cr-d']):
            self.topic(name, order=order)
        self.store.place_bench_line(above=2)
        key = lambda name: 'palette-row-topic-cr-' + name
        rows = lambda rs: [k for k in s.ids(rs) if k.startswith('palette-row-topic-cr-')]
        s.wait_rows(lambda rs: s.has('topic-cr-b', rs) and not s.has('topic-cr-c', rs), 'the Bench line is not after cr-b')
        self.s.run_command('Choose Unbenched…')
        s.wait_rows(lambda rs: 'Choose Unbenched › Check' in self.text('palette-breadcrumb', rs) and len(rows(rs)) == 4, 'no check step')
        s.act('press', key('d'))   # check cr-d, which was below it
        s.act('press', key('c'))   # and cr-c
        s.act('action', 'palette-search', 'Accept')
        s.wait_rows(lambda rs: 'Position 1' in self.text('palette-breadcrumb', rs), 'Position 1 did not open')
        s.act('press', 'palette-row-position-topic-cr-d')
        s.wait_rows(lambda rs: 'Position 2' in self.text('palette-breadcrumb', rs), 'Position 2 did not open')
        s.act('action', 'palette-search', 'Confirm')
        # d first, then a, b and c in the order the step listed them.
        s.wait_rows(lambda rs: not s.has('palette-search', rs), lambda: 'Confirm did not end the Command: %s' % s.ids(s.rows())[:12])
        self.wait_board(['topic-cr-d', 'topic-cr-a', 'topic-cr-b', 'topic-cr-c', LINE], 'cr-')

    def test_raise_and_lower_the_bench_line_commands_move_the_line_past_one_card(self):
        s = self.s
        for order, name in enumerate(['rl-a', 'rl-b', 'rl-c']):
            self.topic(name, order=order)
        self.store.place_bench_line(above=2)
        s.wait_rows(lambda rs: s.has('topic-rl-b', rs) and not s.has('topic-rl-c', rs), 'the Bench line is not after rl-b')
        self.s.run_command('Raise the Bench line')
        self.wait_board(['topic-rl-a', LINE], 'rl-')
        self.s.run_command('Lower the Bench line')
        self.s.run_command('Lower the Bench line')
        self.wait_board(['topic-rl-a', 'topic-rl-b', 'topic-rl-c', LINE], 'rl-')

    def test_replace_from_bench_puts_the_chosen_card_in_its_position_and_goes_to_it(self):
        s = self.s
        window = self.topic('rfb-a', order=0, session=True)
        self.topic('rfb-b', order=1)
        incoming = self.topic('rfb-c', order=2, session=True)
        self.topic('rfb-d', order=3)
        self.store.place_bench_line(above=2)
        s.wait_rows(lambda rs: s.has('topic-rfb-a', rs), 'the Topic did not appear')
        self.assertTrue(self.absent('Replace from Bench…'), 'Replace from Bench… shows on No Topic')
        self.select(window)
        self.s.run_command('Replace from Bench…')
        rs = s.wait_rows(lambda rs: 'rfb-a › Replace from Bench' in self.text('palette-breadcrumb', rs)
                         and s.has('palette-row-topic-rfb-d', rs), 'Replace from Bench did not list the Bench')
        rows = [key for key in s.ids(rs) if key.startswith('palette-row-topic-rfb-')]
        self.assertEqual(rows, ['palette-row-topic-rfb-c', 'palette-row-topic-rfb-d'], 'the step lists more than the Bench')
        self.assertIn('rfb-a goes to the end of the Bench', self.text('palette-note', rs))
        s.act('press', 'palette-row-topic-rfb-c')
        s.wait_rows(lambda rs: not s.has('palette-search', rs), 'Replace from Bench did not close the palette')
        self.wait_board(['topic-rfb-c', 'topic-rfb-b', LINE], 'rfb-')
        s.wait_shown(incoming)
        self.select(window)
        self.assertTrue(self.absent('Replace from Bench…'), 'Replace from Bench… shows on a Benched card')

    def test_move_topic_down_and_up_step_past_the_bench_line_and_keep_the_location(self):
        s = self.s
        self.topic('mv-a', order=0, session=True)
        window = self.topic('mv-b', order=1, session=True)
        self.topic('mv-c', order=2)
        self.topic('mv-d', order=3)
        self.store.place_bench_line(above=2)
        s.wait_rows(lambda rs: s.has('topic-mv-a', rs), 'the Topics did not appear')
        self.select(window)
        # The hidden Bench shows the Location's card under the line.
        self.s.run_command('Move Topic Down')
        self.wait_board(['topic-mv-a', LINE, 'topic-mv-b'], 'mv-')
        s.wait_shown(window)
        self.s.run_command('Move Topic Up')
        self.wait_board(['topic-mv-a', 'topic-mv-b', LINE], 'mv-')
        s.wait_shown(window)

    def test_move_topic_up_unbenches_the_opened_no_topic_session_and_move_topic_down_is_not_offered(self):
        s = self.s
        self.topic('mns-a', order=0)
        s.wait_rows(lambda rs: s.has('topic-mns-a', rs), 'the Topics did not appear')
        self.select(self.base)
        self.addCleanup(self.take_base_off_board)
        self.assertIsNone(self.base_board_session(), 'the No Topic Session starts on the Board')
        self.assertTrue(self.absent('Move Topic Down'), 'Move Topic Down shows on the No Topic Session')

        self.s.run_command('Move Topic Up')
        wait(self.base_board_session, 'Move Topic Up did not make the No Topic Session a Board Session above the Bench line')
        card = 'board-session-' + self.base_board_session()['id']
        self.wait_board(['topic-mns-a', card, LINE], 'mns-', card)
        s.wait_shown(self.base)

    def test_fast_presses_of_move_topic_up_on_the_no_topic_session_unbench_it_and_then_move_it_above_the_last_card(self):
        s = self.s
        self.topic('fns-a', order=0)
        self.topic('fns-b', order=1)
        s.wait_rows(lambda rs: s.has('topic-fns-b', rs), 'the Topics did not appear')
        self.select(self.base)
        self.addCleanup(self.take_base_off_board)
        self.assertIsNone(self.base_board_session(), 'the No Topic Session starts on the Board')

        self.press_key('⌥⌘↑')
        self.press_key('⌥⌘↑')
        wait(self.base_board_session, 'the first press did not make the No Topic Session a Board Session')
        card = 'board-session-' + self.base_board_session()['id']
        self.wait_board(['topic-fns-a', card, 'topic-fns-b', LINE], 'fns-', card)


if __name__ == '__main__':
    unittest.main()
