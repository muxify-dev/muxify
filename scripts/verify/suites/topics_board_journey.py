"""The Board journey: Bench a card, Unbench a Session into a Board Session, end one, restart tmux so a Board Session is
Dormant and a press Reopens it, then quit and launch the app with `topics.reopen_at_launch` so the Board comes back.

A restart of tmux and of the app ends every Session of the fixture, so this check has a suite of its own. The Swift
tests prove the rules: BoardSessionTests and EnvironmentPublisherTests that a restart keeps a Board Session's row and
an end on the same server ends it, ReopenAtLaunchTests which cards Reopen at launch.

The card of a Topic gives "Bench", the Session card gives "Unbench" and the card of a Board Session gives its default
action on its header (UI/SidebarView.swift), so the check reaches them without a context menu.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.topics_board_journey
"""

import unittest
import uuid
from pathlib import Path

from scripts.verify.sandbox import frame, wait, e2e
from scripts.verify.topic_records import ALL_ABOVE
from scripts.verify.topics_sidebar import SHELL, TopicsSidebar

LINE = 'topics-bench-line'
LAUNCH_ARGS = ['-sidebarVisible', 'YES', '-sessionsVisible', 'YES', '-agentsVisible', 'YES']


class TopicsBoardJourney(TopicsSidebar):
    def above(self, upper, lower, rs):
        return self.s.has(upper, rs) and self.s.has(lower, rs) and frame(self.s.row(upper, rs))[1] > frame(self.s.row(lower, rs))[1]

    def line(self, rs):
        return self.s.row(LINE, rs).get('accessibilityLabel')

    def layout(self, prefix):
        """The cards of the prefix's Topics in the order that the app wrote, with `|` for the Bench line."""
        cards = [(r.get('order', 0), r['id'][len(prefix) + 1:])
                 for r in self.records().values() if r['id'].startswith(prefix + '-') and not r.get('settled_at')]
        cards.append((self.store.bench_line(), '|'))
        return ' '.join(name for _, name in sorted(cards))

    def sessions(self):
        """Each Session on the sandbox server, by name, with its Window count; none when no server runs."""
        found = self.s.tmux_ok('list-sessions', '-F', '#{session_name} #{session_windows}')
        if found.returncode != 0:
            return {}
        return {name: int(count) for name, count in (line.rsplit(' ', 1) for line in found.stdout.splitlines())}

    def assert_sandbox_server(self):
        """Stops the check before a kill-server that would reach a server outside the sandbox."""
        socket = self.s.tmux('display-message', '-p', '#{socket_path}')
        self.assertTrue(Path(socket).resolve().is_relative_to(self.s.root.resolve()), 'the server %s is not the sandbox\'s' % socket)

    def unbench(self, name, windows):
        """A No Topic Session with `windows` Windows, unbenched from its Session card; returns (session id, Board
        Session id)."""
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
        return sid, board_session_id

    def board_session(self, board_session_id):
        """The Board Session's row in the state database, or None."""
        return next((row for row in self.store.board_sessions() if row['id'] == board_session_id), None)

    def bench_the_card_that_you_are_on(self):
        """Topics a and b In Play and c on the Bench, each with a live Session. Bench on b, the card you are on, puts it
        on top of the Bench and goes to a."""
        s = self.s
        windows = {}
        for order, name in enumerate('abc'):
            topic = 'journey-' + name
            self.write_topic(topic, topic.capitalize(), order=order)
            sid = self.new_session('beta/' + topic, self.beta, topic=topic)
            windows[name] = (sid, s.tmux('display-message', '-p', '-t', sid + ':', '#{window_id}'))
        self.store.place_bench_line(above=2)
        s.wait_rows(lambda rs: self.line(rs) in ('Bench', 'Hide Bench') and self.above('topic-journey-b', LINE, rs),
                    'the Sidebar does not show a and b above the Bench line')
        if self.line(s.rows()) == 'Hide Bench':
            s.act('press', LINE)
        s.wait_rows(lambda rs: self.line(rs) == 'Bench', 'the Bench did not hide')
        s.show(windows['b'][1])

        def benched():
            if self.layout('journey') == 'a | b c':
                return True
            # While another change of the Topics runs, the card's actions are disabled, so the action runs again.
            s.driver('action', 'topic-journey-b', 'Bench')
            return False
        wait(benched, lambda: 'Bench did not put the card on top of the Bench: %s' % self.layout('journey'), seconds=15, step=1)
        s.wait_shown(windows['a'][1])
        # The next steps need no Topic with a live Session: a later launch would Reopen it.
        for name, (sid, _) in windows.items():
            self.end_session(sid)
            self.store.remove('journey-' + name)
        self.store.set_bench_line(ALL_ABOVE)

    def unbench_a_session_and_end_another(self):
        """Unbench gives a No Topic Session a Board Session card last above the Bench line and writes its row. A Board
        Session that an older Muxify kept with @muxify_lock, and that then ends on the same server, loses its card and
        its row. Returns the Board Session ids of `notes`, with 2 Windows, and `later`, with 1."""
        s = self.s
        self.write_topic('journey-upper', 'Journey upper', order=0)
        sid, notes = self.unbench('journey-notes', windows=2)
        key = 'board-session-' + notes
        rs = self.find(key, 'Unbench gave the Session no card')
        rs = s.wait_rows(lambda rs: self.above('topic-journey-upper', key, rs) and self.above(key, LINE, rs),
                         'the Board Session is not last above the Bench line')
        value = s.row(key, rs).get('accessibilityValue', '')
        self.assertIn('Board Session', value, self.describe(key, rs))
        self.assertNotIn('Guest', value, self.describe(key, rs))
        self.assertTrue(value.startswith('expanded'), 'the card of the Active Board Session is not open: ' + value)
        self.assertNotIn('no-topic-session-' + sid, s.ids(rs), 'the Session still has the No Topic card')
        row = wait(lambda: self.board_session(notes), 'Unbench wrote no Board Session')
        self.assertEqual(row['session'].get('name'), 'journey-notes', 'the Board Session remembers its Session: %s' % row)
        self.assertEqual(s.tmux('show-options', '-qv', '-t', sid, '@muxify_lock'), '', 'Unbench wrote @muxify_lock')

        _, later = self.unbench('journey-later', windows=1)
        later_key = 'board-session-' + later
        s.wait_rows(lambda rs: self.above(later_key, LINE, rs) and self.above(key, later_key, rs),
                    'the two Board Sessions are not above the Bench line in the order they were unbenched')

        gone = self.new_session('journey-gone', self.beta)
        s.tmux('set-option', '-t', gone, '@muxify_lock', '4')
        gone_id = wait(lambda: s.tmux('show-options', '-qv', '-t', gone, '@muxify_session_id'),
                       'the app did not import the @muxify_lock Session as a Board Session')
        self.addCleanup(self.store.remove_board_session, gone_id)
        gone_key = 'board-session-' + gone_id
        self.find(gone_key, 'no card for the imported Board Session')
        self.end_session(gone)
        s.wait_rows(lambda rs: not s.has(gone_key, rs), 'the card stayed after its Board Session ended')
        wait(lambda: self.board_session(gone_id) is None, 'the row stayed after its Board Session ended on the same server', seconds=10)
        return notes, later

    def restart_tmux_and_reopen_the_dormant_board_session(self, notes, later):
        """A tmux restart keeps the Board Session's card Dormant at its position, and a press on it creates its
        Session again with its 2 Windows. The App Window offers Reconnect once it sees the server stop."""
        s = self.s
        key, later_key = 'board-session-' + notes, 'board-session-' + later
        self.assert_sandbox_server()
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

        rs = s.wait_rows(lambda rs: s.has(key, rs) and 'Dormant' in s.row(key, rs).get('accessibilityValue', ''),
                         'the Board Session has no Dormant card after the tmux restart', seconds=15)
        self.assertIn('journey-notes', s.row(key, rs).get('accessibilityLabel', ''), self.describe(key, rs))
        self.assertEqual(s.row(key, rs).get('accessibilityHelp'), '2 Windows',
                         'the closed Dormant card does not show the Windows that it remembers: ' + self.describe(key, rs))
        self.assertTrue(self.above(later_key, LINE, rs) and self.above(key, later_key, rs),
                        'the Dormant card left its position: %s' % [self.describe(k, rs) for k in (key, later_key)])

        s.act('press', key)
        wait(lambda: self.sessions().get('journey-notes') == 2,
             lambda: 'a press on the Dormant card did not create its Session with its 2 Windows: %s' % self.sessions(), seconds=15)
        self.assertEqual(s.tmux('show-options', '-qv', '-t', '=journey-notes:', '@muxify_session_id'), notes,
                         'the new Session does not point at the same Board Session')
        s.wait_rows(lambda rs: s.has(key, rs) and 'Dormant' not in s.row(key, rs).get('accessibilityValue', '')
                    and self.above(key, later_key, rs), 'the card is not live again at its position', seconds=15)

    def relaunch_and_reopen_the_board(self):
        """Quits the app and stops tmux, as a computer restart does, with a Dormant Pinned Topic, a Dormant one In Play,
        a Settled one and an Empty one in the records. A launch with `topics.reopen_at_launch` Reopens every Dormant open
        Topic and every Dormant Board Session with its Windows, and not the Settled Topic."""
        s = self.s
        s.quit()
        self.assert_sandbox_server()
        s.tmux('kill-server')
        folder = str(self.beta)

        def remembered(topic_id):
            return {'id': str(uuid.uuid4()), 'name': 'work/' + topic_id, 'directory': folder,
                    'windows': [{'name': 'editor', 'directory': folder}, {'name': 'logs', 'directory': folder}]}
        self.write_topic('journey-pinned', 'Journey pinned', order=0, pinned=True, sessions=[remembered('journey-pinned')])
        self.write_topic('journey-alpha', 'Journey alpha', order=1, sessions=[remembered('journey-alpha')])
        self.write_topic('journey-settled', 'Journey settled', order=2, settled_at='2026-11-02T10:00:00Z',
                         sessions=[remembered('journey-settled')])
        self.write_topic('journey-empty', 'Journey empty', order=3)
        self.config.write_text(self.config_text + 'topics:\n  reopen_at_launch: true\n')
        s.launch(LAUNCH_ARGS)
        # Reopen makes each Session first and its other Windows with later tmux commands, so wait for the Windows too.
        expected = {'work/journey-pinned': 2, 'work/journey-alpha': 2, 'journey-notes': 2, 'journey-later': 1}
        wait(lambda: all(self.sessions().get(name) == count for name, count in expected.items()),
             lambda: 'the Dormant Topics and Board Sessions were not Reopened with their Windows: %s' % self.sessions(), seconds=30)
        self.assertNotIn('work/journey-settled', self.sessions(), 'the launch Reopened a Settled Topic')
        # The clean-ups end the Sessions of the earlier servers by id, and a Session of this server can have the same
        # id. A new server with only base, whose id no clean-up holds, leaves them nothing to end.
        self.assert_sandbox_server()
        s.tmux('kill-server')
        s.tmux('new-session', '-d', '-s', 'base', '-c', folder, SHELL)

    @e2e('journey:board')
    def test_bench_unbench_a_dormant_board_session_and_the_board_reopened_at_launch(self):
        self.bench_the_card_that_you_are_on()
        self.bench_below_the_line()
        notes, later = self.unbench_a_session_and_end_another()
        self.restart_tmux_and_reopen_the_dormant_board_session(notes, later)
        self.relaunch_and_reopen_the_board()


if __name__ == '__main__':
    unittest.main()
