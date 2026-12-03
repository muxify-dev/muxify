"""A Board Session after a tmux restart: its row in the state database keeps its card at its position above the
Bench line, Dormant, and a press on the card creates its Session again with its Windows. Its page offers Start Fresh,
which creates the Session with one shell Window. Raise the Bench line past a Dormant Board Session ends its row.

A restart ends every Session of the fixture, so these checks have a suite of their own. BoardSessionTests and
EnvironmentPublisherTests prove the rules: a restart keeps the row, and an end on the same server ends it.

The Session card gives "Unbench", and the card of a Board Session gives "Move Up", "Pin", "Unpin" and its default
action on its own header (UI/SidebarView.swift), so the checks reach them without a context menu. The page shows when the Dormant
Board Session is the Next Topic after a Settle, as a Dormant Topic's page does.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.topics_dormant_session_sidebar
"""

import time
import unittest
from pathlib import Path

from scripts.verify.sandbox import frame, wait, e2e
from scripts.verify.topics_sidebar import REFRESH_LIMIT, SHELL, TopicsSidebar


class TopicsDormantSessionSidebar(TopicsSidebar):
    def above(self, upper, lower, rs):
        return self.s.has(upper, rs) and self.s.has(lower, rs) and frame(self.s.row(upper, rs))[1] > frame(self.s.row(lower, rs))[1]

    def unbench(self, name, windows):
        """A No Topic Session with `windows` Windows, unbenched from its Session card, so its Board Session is the last
        card above the Bench line; returns its Board Session id."""
        s = self.s
        sid = self.new_session(name, self.beta)
        for index in range(1, windows):
            s.tmux('new-window', '-d', '-t', sid + ':', '-n', 'w%d' % index, '-c', str(self.beta), SHELL)
        self.select_window(sid + ':')
        card = 'no-topic-session-' + sid
        self.find(card, 'the selected No Topic Session %s has no card' % name)
        s.act('action', card, 'Unbench')
        board_session_id = wait(lambda: s.tmux('show-options', '-qv', '-t', sid, '@muxify_session_id'),
                                'Unbench gave %s no Board Session' % name)
        self.addCleanup(self.store.remove_board_session, board_session_id)
        self.find('board-session-' + board_session_id, 'Unbench gave %s no card' % name)
        return board_session_id

    def restart_tmux(self):
        """Kills the sandbox's tmux server and starts it again, as a computer restart does, with the fixture's base
        Session. The App Window offers Reconnect once it sees the server stop, and each try presses it and asks the
        app to show base."""
        s = self.s
        socket = s.tmux('display-message', '-p', '#{socket_path}')
        self.assertTrue(Path(socket).resolve().is_relative_to(s.root.resolve()), 'the server %s is not the sandbox\'s' % socket)
        s.tmux('kill-server')
        s.wait_rows(lambda rs: any(r.get('accessibilityValue') == 'tmux server is not running' for r in rs),
                    'the app did not see the tmux server stop')
        s.tmux('new-session', '-d', '-s', 'base', '-c', str(self.beta), SHELL)
        s.tmux('set-option', '-g', 'detach-on-destroy', 'off')
        base = s.tmux('display-message', '-p', '-t', 'base:', '#{window_id}')
        def reconnected():
            for button in ['Reattach', 'Reconnect']:
                s.driver('press', button)
            s.select(base)
            try:
                s.wait_shown(base, seconds=3)
                return True
            except AssertionError:
                return False
        wait(reconnected, 'the App Window did not reconnect to the new tmux server', seconds=30)

    @e2e('journey:board')
    def test_a_board_session_comes_back_dormant_at_its_position_above_the_line_and_a_press_reopens_it_with_its_windows(self):
        s = self.s
        self.bench_below_the_line()
        self.write_topic('dormant-upper', 'Dormant upper', order=0)
        notes = self.unbench('dormant-notes', windows=2)
        later = self.unbench('dormant-later', windows=1)
        key, later_key = 'board-session-' + notes, 'board-session-' + later
        s.wait_rows(lambda rs: self.above(later_key, 'topics-bench-line', rs) and self.above(key, later_key, rs),
                    'the two Board Sessions are not above the Bench line in the order they were unbenched')

        self.restart_tmux()
        self.addCleanup(s.tmux_ok, 'kill-session', '-t', '=dormant-notes')
        rs = s.wait_rows(lambda rs: s.has(key, rs) and 'Dormant' in s.row(key, rs).get('accessibilityValue', ''),
                         'the Board Session has no Dormant card after the tmux restart', seconds=15)
        self.assertIn('dormant-notes', s.row(key, rs).get('accessibilityLabel', ''), self.describe(key, rs))
        self.assertEqual(s.row(key, rs).get('accessibilityHelp'), '2 Windows',
                         'the closed Dormant card does not show the Windows that it remembers: ' + self.describe(key, rs))
        self.assertTrue(self.above(later_key, 'topics-bench-line', rs) and self.above(key, later_key, rs),
                        'the Dormant card left its position: %s' % [self.describe(k, rs) for k in (key, later_key)])

        s.act('press', key)
        def reopened():
            found = s.tmux_ok('list-windows', '-t', '=dormant-notes:', '-F', '#{window_id}')
            return found.returncode == 0 and len(found.stdout.split()) == 2
        wait(reopened, 'a press on the Dormant card did not create its Session with its 2 Windows', seconds=15)
        self.assertEqual(s.tmux('show-options', '-qv', '-t', '=dormant-notes:', '@muxify_session_id'), notes,
                         'the new Session does not point at the same Board Session')
        s.wait_rows(lambda rs: s.has(key, rs) and 'Dormant' not in s.row(key, rs).get('accessibilityValue', '')
                    and self.above(key, later_key, rs), 'the card is not live again at its position', seconds=15)

    def test_raise_the_bench_line_past_a_dormant_board_session_ends_its_card_and_its_row(self):
        s = self.s
        self.bench_below_the_line()
        later = self.unbench('raise-later', windows=1)
        notes = self.unbench('raise-notes', windows=1)
        key, later_key = 'board-session-' + notes, 'board-session-' + later
        self.restart_tmux()
        s.wait_rows(lambda rs: s.has(key, rs) and 'Dormant' in s.row(key, rs).get('accessibilityValue', ''),
                    'the Board Session has no Dormant card after the tmux restart', seconds=15)
        s.act('action', 'topics-bench-line', 'Raise the Bench line')
        s.wait_rows(lambda rs: not s.has(key, rs), 'Raise kept the card of the Dormant Board Session', seconds=15)
        wait(lambda: not any(b['id'] == notes for b in self.store.board_sessions()),
             'Raise kept the row of the Dormant Board Session', seconds=10)
        self.assertTrue(any(b['id'] == later for b in self.store.board_sessions()), 'Raise ended a card that it did not pass')
        s.wait_rows(lambda rs: s.has(later_key, rs), 'the card above the passed one left the Board')

    def test_the_page_of_a_dormant_board_session_offers_start_fresh_which_makes_one_window_at_its_place(self):
        s = self.s
        self.bench_below_the_line()
        self.write_topic('fresh-upper', 'Fresh upper', order=0)
        notes = self.unbench('fresh-notes', windows=2)
        later = self.unbench('fresh-later', windows=1)
        key, later_key = 'board-session-' + notes, 'board-session-' + later

        self.restart_tmux()
        self.addCleanup(s.tmux_ok, 'kill-session', '-t', '=fresh-notes')
        s.wait_rows(lambda rs: s.has(key, rs) and 'Dormant' in s.row(key, rs).get('accessibilityValue', ''),
                    'the Board Session has no Dormant card after the tmux restart', seconds=15)

        sid = self.new_session('beta/fresh-upper', self.beta, topic='fresh-upper')
        upper = s.tmux('display-message', '-p', '-t', sid + ':', '#{window_id}')
        s.show(upper)
        s.wait_shown(upper)

        def settle_names_the_dormant_card():
            # The menu item follows the Location about a second after the Sidebar.
            if s.has('palette-search'):
                s.act('action', 'palette-search', 'Close')
            s.driver('press', 'Settle Topic…')
            found, _ = self.rows_until(lambda rs: s.has('palette-note', rs) and 'Then opens: fresh-notes' in self.describe('palette-note', rs),
                                       seconds=3)
            return found is not None
        wait(settle_names_the_dormant_card, 'Settle of the Topic above does not name the Dormant Board Session as the Next Topic',
             seconds=20)
        s.act('press', 'palette-accept')
        rs = s.wait_rows(lambda rs: s.has('reopen-choice-start-fresh', rs),
                         "Next Topic did not show the Dormant Board Session's Reopen choice", seconds=15)
        self.assertIn('w1', self.describe('reopen-session-fresh-notes', rs), 'the Reopen column does not list the remembered Windows')
        fresh = self.describe('start-fresh-session-fresh-notes', rs)
        self.assertIn('shell', fresh, 'the Start Fresh column does not list its shell Window')
        self.assertNotIn('w1', fresh, 'the Start Fresh column lists a remembered Window')
        self.assertNotEqual(s.tmux_ok('has-session', '-t', '=fresh-notes').returncode, 0, 'showing the choice created the Session')

        s.act('press', 'reopen-choice-start-fresh')
        def made_with_one_window():
            found = s.tmux_ok('list-windows', '-t', '=fresh-notes:', '-F', '#{window_id}')
            return found.returncode == 0 and len(found.stdout.split()) == 1
        wait(made_with_one_window, 'Start Fresh did not create the Session with one Window', seconds=15)
        self.assertEqual(s.tmux('show-options', '-qv', '-t', '=fresh-notes:', '@muxify_session_id'), notes,
                         'the new Session does not point at the same Board Session')
        s.wait_rows(lambda rs: not s.has('reopen-choice-start-fresh', rs) and s.has(key, rs)
                    and 'Dormant' not in s.row(key, rs).get('accessibilityValue', '') and self.above(key, later_key, rs),
                    'the page stays, or the card is not live again at its place', seconds=15)
        time.sleep(REFRESH_LIMIT)
        self.assertEqual(len(s.tmux('list-windows', '-t', '=fresh-notes:', '-F', '#{window_id}').split()), 1,
                         'a remembered Window came back after Start Fresh')

    def test_a_pinned_board_session_stays_pinned_and_dormant_after_a_tmux_restart_and_unpin_puts_it_last_above_the_line(self):
        s = self.s
        self.bench_below_the_line()
        notes = self.unbench('pin-notes', windows=1)
        later = self.unbench('pin-later', windows=1)
        key, later_key = 'board-session-' + notes, 'board-session-' + later
        def row():
            return next((b for b in self.store.board_sessions() if b['id'] == notes), {})

        s.act('action', key, 'Pin')
        wait(lambda: row().get('pinned') is True, lambda: 'Pin did not write the Pin: %s' % row())
        rs = s.wait_rows(lambda rs: s.has(key, rs) and 'Pinned' in s.row(key, rs).get('accessibilityValue', '')
                         and self.above(key, later_key, rs), 'the card is not among the Pinned cards')

        self.restart_tmux()
        rs = s.wait_rows(lambda rs: s.has(key, rs) and 'Dormant' in s.row(key, rs).get('accessibilityValue', ''),
                         'the Pinned Board Session has no Dormant card after the tmux restart', seconds=15)
        self.assertIn('Pinned', s.row(key, rs).get('accessibilityValue', ''), self.describe(key, rs))
        self.assertTrue(self.above(key, later_key, rs), 'the Dormant card left the Pinned cards: %s'
                        % [self.describe(k, rs) for k in (key, later_key)])

        s.act('action', key, 'Unpin')
        wait(lambda: row().get('pinned') is False, lambda: 'Unpin did not clear the Pin: %s' % row())
        rs = s.wait_rows(lambda rs: s.has(key, rs) and 'Pinned' not in s.row(key, rs).get('accessibilityValue', '')
                         and self.above(later_key, key, rs), 'Unpin did not put the card last above the Bench line', seconds=15)
        self.assertTrue(self.above(key, 'topics-bench-line', rs), 'the card is not above the Bench line')


if __name__ == '__main__':
    unittest.main()
