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

import unittest
from pathlib import Path

from scripts.verify.sandbox import frame, wait, e2e
from scripts.verify.topics_sidebar import SHELL, TopicsSidebar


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

if __name__ == '__main__':
    unittest.main()
