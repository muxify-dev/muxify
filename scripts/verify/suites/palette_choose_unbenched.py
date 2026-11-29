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


class PaletteChooseUnbenched(PaletteFixture):
    TAGS = {'work': '{}'}

    def base_board_session(self):
        """The Board Session of the fixture's base Session in the state database, or None."""
        return next((row for row in self.store.board_sessions() if row['session'].get('name') == 'base'), None)

    def take_base_off_board(self):
        for row in self.store.board_sessions():
            if row['session'].get('name') == 'base':
                self.store.remove_board_session(row['id'])

    def order(self, prefix):
        """The ids of the check's Topics in the order of the Board."""
        records = [r for r in self.records() if r['id'].startswith(prefix) and not r.get('settled_at')]
        return [r['id'] for r in sorted(records, key=lambda r: r.get('order', 0))]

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
        wait(lambda: self.order('cu-') == ['cu-p', 'cu-c', 'cu-b', 'cu-d', 'cu-a'], lambda: 'the order is %s' % self.order('cu-'))
        self.assertEqual(self.record('cu-p').get('order'), -1, 'Choose Unbenched moved a Pinned Topic')
        s.wait_rows(lambda rs: not s.has('palette-search', rs), 'Choose Unbenched did not close the palette')
        # All four checked: all above the line.
        s.wait_rows(lambda rs: all(s.has('topic-cu-' + n, rs) for n in 'abcd'), 'the checked cards do not all show above the line')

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
        # d first, then a, b and c in list order.
        wait(lambda: self.order('cr-') == ['cr-d', 'cr-a', 'cr-b', 'cr-c'], lambda: 'the order is %s' % self.order('cr-'))
        s.wait_rows(lambda rs: not s.has('palette-search', rs) and all(s.has('topic-cr-' + n, rs) for n in 'abcd'),
                    lambda: 'Confirm did not end the Command: %s' % s.ids(s.rows())[:12])

    def test_the_unchecked_cards_that_were_above_the_line_go_first_below_it(self):
        s = self.s
        for order, name in enumerate(['ub-a', 'ub-b', 'ub-c']):
            self.topic(name, order=order)
        self.store.place_bench_line(above=2)
        s.wait_rows(lambda rs: s.has('topic-ub-b', rs) and not s.has('topic-ub-c', rs), 'the Bench line is not after ub-b')
        self.s.run_command('Choose Unbenched…')
        s.wait_rows(lambda rs: 'Choose Unbenched › Check' in self.text('palette-breadcrumb', rs), 'no check step')
        s.act('press', 'palette-row-topic-ub-a')   # uncheck ub-a
        s.act('press', 'palette-row-topic-ub-c')   # check ub-c
        s.act('action', 'palette-search', 'Accept')
        s.wait_rows(lambda rs: 'Position 1' in self.text('palette-breadcrumb', rs), 'Position 1 did not open')
        s.act('press', 'palette-row-position-topic-ub-c')
        wait(lambda: self.order('ub-') == ['ub-c', 'ub-b', 'ub-a'], lambda: 'the order is %s' % self.order('ub-'))
        s.wait_rows(lambda rs: s.has('topic-ub-c', rs) and s.has('topic-ub-b', rs) and not s.has('topic-ub-a', rs), 'ub-a is not below the line')

    def test_raise_and_lower_the_bench_line_commands_move_only_the_line(self):
        s = self.s
        for order, name in enumerate(['rl-a', 'rl-b', 'rl-c']):
            self.topic(name, order=order)
        self.store.place_bench_line(above=2)
        s.wait_rows(lambda rs: s.has('topic-rl-b', rs) and not s.has('topic-rl-c', rs), 'the Bench line is not after rl-b')
        before = {n: self.record(n)['order'] for n in ['rl-a', 'rl-b', 'rl-c']}
        self.s.run_command('Raise the Bench line')
        s.wait_rows(lambda rs: s.has('topic-rl-a', rs) and not s.has('topic-rl-b', rs), 'Raise did not hide rl-b')
        self.s.run_command('Lower the Bench line')
        self.s.run_command('Lower the Bench line')
        s.wait_rows(lambda rs: all(s.has('topic-rl-' + n, rs) for n in 'abc'), 'Lower did not show rl-c')
        self.assertEqual({n: self.record(n)['order'] for n in before}, before, 'Raise or Lower changed a card')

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
        wait(lambda: self.order('rfb-') == ['rfb-c', 'rfb-b', 'rfb-d', 'rfb-a'],
             'the chosen card did not take the place')
        s.wait_rows(lambda rs: not s.has('palette-search', rs), 'Replace from Bench did not close the palette')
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
        line = lambda: self.store.bench_line()
        orders = lambda: [self.record(n)['order'] for n in ['mv-a', 'mv-b', 'mv-c', 'mv-d']]
        self.s.run_command('Move Topic Down')
        wait(lambda: self.order('mv-') == ['mv-a', 'mv-c', 'mv-d', 'mv-b'] or line() < self.record('mv-b')['order'],
             'Down on the last card above the line did not put the Topic first below it')
        self.assertLess(line(), self.record('mv-b')['order'], 'mv-b is not below the line')
        self.assertLess(self.record('mv-a')['order'], line())
        s.wait_shown(window)
        self.s.run_command('Move Topic Up')
        wait(lambda: self.record('mv-b')['order'] < line(), 'Up on the first card below the line did not put the Topic last above it')
        self.assertEqual(self.order('mv-'), ['mv-a', 'mv-b', 'mv-c', 'mv-d'])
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
        self.assertLess(self.base_board_session()['order'], self.store.bench_line(), 'the Board Session is not above the line')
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
        wait(lambda: self.base_board_session()['order'] < self.record('fns-b')['order'],
             lambda: 'the second press, made while Unbench ran, did not move the Board Session above fns-b: %s' % self.base_board_session())
        self.assertEqual(self.order('fns-'), ['fns-a', 'fns-b'], 'a press moved a card that is not the Session')


if __name__ == '__main__':
    unittest.main()
