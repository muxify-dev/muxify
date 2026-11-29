"""Board Sessions on the Board: Unbench, Bench, New Topic from a Board Session or from its only Window, and Kill.

A Board Session is a No Topic Session with a card on the Board: a row of the `board_sessions` table in the state
database, which the Session points at with its tmux option @muxify_session_id. Its card is `board-session-<id>`. Some checks
make one as an older Muxify did, with the tmux option @muxify_lock, which the app imports into the table. Its card is
Pinned or above the Bench line, never below it. The Session card header in UI/SidebarView.swift gives "Unbench" as an
accessibility action, and the card of a Board Session gives "Bench" and "New Topic from this Session", so the checks reach
them without a context menu.

What a tmux restart keeps is in topics_dormant_session_sidebar, because a restart ends every Session of the fixture.

The fixture and the helpers that several suites use are in scripts/verify/topics_sidebar.py.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.topics_board_sessions_sidebar
"""

import json
import unittest

from scripts.verify.sandbox import frame, wait
from scripts.verify.topics_sidebar import TopicsSidebar


class TopicsBoardSessionsSidebar(TopicsSidebar):
    def legacy_option(self, sid):
        return self.s.tmux('show-options', '-qv', '-t', sid, '@muxify_lock')

    def board_session_id(self, sid):
        """The id of the Session's Board Session, once the Session points at one."""
        return wait(lambda: self.s.tmux('show-options', '-qv', '-t', sid, '@muxify_session_id'),
                    'the Session %s points at no Board Session' % sid)

    def board_session(self, board_session_id):
        """The Board Session's row in the state database, or None."""
        return next((row for row in self.store.board_sessions() if row['id'] == board_session_id), None)

    def above(self, upper, lower, rs):
        return self.s.has(upper, rs) and self.s.has(lower, rs) and frame(self.s.row(upper, rs))[1] > frame(self.s.row(lower, rs))[1]

    def imported_board_session(self, name, order):
        """A No Topic Session that an older Muxify kept on the list at `order`, with @muxify_lock, which the app imports
        as a Board Session last above the Bench line, whatever the order was; returns (session id, card key, Board Session
        id)."""
        sid = self.new_session(name, self.beta)
        self.s.tmux('set-option', '-t', sid, '@muxify_lock', str(order))
        board_session_id = self.board_session_id(sid)
        self.addCleanup(self.store.remove_board_session, board_session_id)
        key = 'board-session-' + board_session_id
        self.find(key, 'no card for the Board Session ' + name)
        return sid, key, board_session_id

    def test_unbench_gives_a_card_last_above_the_bench_line_and_writes_its_board_session(self):
        s = self.s
        self.bench_below_the_line()
        self.write_topic('unbench-first', 'Unbench first', order=0)
        self.write_topic('unbench-last', 'Unbench last', order=1)
        self.write_topic('unbench-pinned', 'Unbench pinned', order=0, pinned=True)
        sid = self.new_session('unbench-notes', self.beta)
        self.select_window(sid + ':')
        card = 'no-topic-session-' + sid
        self.find(card, 'the selected No Topic Session has no card')
        s.act('action', card, 'Unbench')

        board_session_id = self.board_session_id(sid)
        self.addCleanup(self.store.remove_board_session, board_session_id)
        key = 'board-session-' + board_session_id
        rs = self.find(key, 'Unbench gave the Session no card')
        rs = s.wait_rows(lambda rs: self.above('topic-unbench-last', key, rs) and self.above('topic-unbench-pinned', 'topic-unbench-first', rs)
                         and self.above(key, 'topics-bench-line', rs),
                         'the Board Session is not last above the Bench line')
        value = s.row(key, rs).get('accessibilityValue', '')
        self.assertIn('Board Session', value, self.describe(key, rs))
        self.assertNotIn('Guest', value, self.describe(key, rs))
        self.assertTrue(value.startswith('expanded'), 'the card of the Active Board Session is not open: ' + value)
        self.assertNotIn(card, s.ids(rs), 'the Session still has the No Topic card')
        row = wait(lambda: self.board_session(board_session_id), 'Unbench wrote no Board Session')
        self.assertGreater(row['order'], 1, 'the Board Session %s is not after the last Topic' % row)
        self.assertEqual(row['session'].get('name'), 'unbench-notes', 'the Board Session remembers its Session: %s' % row)
        self.assertEqual(self.legacy_option(sid), '', 'Unbench wrote @muxify_lock')

    def test_bench_of_an_imported_board_session_removes_its_card_and_its_row(self):
        s = self.s
        sid, key, board_session_id = self.imported_board_session('bench-notes', 7)
        self.assertEqual(self.legacy_option(sid), '', 'the import kept @muxify_lock')
        s.act('action', key, 'Bench')
        s.wait_rows(lambda rs: not s.has(key, rs), 'Bench kept the card of the Board Session')
        wait(lambda: self.board_session(board_session_id) is None, 'Bench kept the row of the Board Session', seconds=10)

    def test_bench_of_a_board_session_takes_its_card_off_the_board_and_leaves_the_session_in_no_topic(self):
        s = self.s
        sid = self.new_session('bench-keep-notes', self.beta)
        self.select_window(sid + ':')
        card = 'no-topic-session-' + sid
        self.find(card, 'the selected No Topic Session has no card')
        s.act('action', card, 'Unbench')
        board_session_id = self.board_session_id(sid)
        self.addCleanup(self.store.remove_board_session, board_session_id)
        key = 'board-session-' + board_session_id
        rs = self.find(key)
        self.assertIn('Board Session', s.row(key, rs).get('accessibilityValue', ''),
                      'the card does not say what its terminal glyph shows: ' + self.describe(key, rs))

        s.act('action', key, 'Bench')
        s.wait_rows(lambda rs: not s.has(key, rs), 'Bench of a Board Session did not take its card off the Board')
        wait(lambda: self.board_session(board_session_id) is None, 'Bench kept the row of the Board Session', seconds=10)
        self.assertEqual(s.tmux_ok('has-session', '-t', sid).returncode, 0, 'Bench ended the Session')
        self.select_window(sid + ':')
        self.find(card, 'the Session is not a No Topic Session with its own card after Bench')

    def test_a_card_that_an_older_muxify_kept_among_the_topics_goes_last_above_the_bench_line(self):
        s = self.s
        self.bench_below_the_line()
        self.write_topic('gather-upper', 'Gather upper', order=0)
        self.write_topic('gather-lower', 'Gather lower', order=2)
        sid, key, board_session_id = self.imported_board_session('gather-notes', 1)
        s.wait_rows(lambda rs: self.above('topic-gather-upper', 'topic-gather-lower', rs) and self.above('topic-gather-lower', key, rs)
                    and self.above(key, 'topics-bench-line', rs),
                    'the Board Session is not under the two Topics, above the Bench line: the old order has no place on this Board')

    def test_new_topic_from_a_board_session_takes_its_position_and_ends_it(self):
        s = self.s
        self.bench_below_the_line()
        self.write_topic('take-upper', 'Take upper', order=0)
        self.write_topic('take-lower', 'Take lower', order=1)
        sid, key, board_session_id = self.imported_board_session('take-notes', 5)
        s.wait_rows(lambda rs: self.above('topic-take-lower', key, rs), 'the Board Session is not under the two Topics')
        before = set(self.records())
        position = self.board_session(board_session_id)['order']
        s.act('action', key, 'New Topic from this Session')
        s.wait_rows(lambda rs: s.has('palette-row-new-topic', rs), 'New Topic from this Session did not open Move')
        s.act('focus', 'palette-search')
        s.act('set', 'palette-search', 'Taken place')
        s.wait_rows(lambda rs: 'Taken place' in s.row('palette-row-new-topic', rs).get('accessibilityLabel', ''),
                    'the New Topic row does not show the typed title')
        s.act('press', 'palette-row-new-topic')
        record = wait(lambda: next((r for i, r in self.records().items() if i not in before and r.get('title') == 'Taken place'), None),
                      'no Topic record for the Board Session')
        self.addCleanup(self.store.remove, record['id'])
        self.assertEqual(record.get('order'), position, json.dumps(record))
        wait(lambda: self.board_session(board_session_id) is None, 'the Topic made from the Board Session kept its row', seconds=10)
        self.assertEqual(s.tmux('show-options', '-qv', '-t', sid, '@muxify_topic'), record['id'])
        topic = 'topic-' + record['id']
        rs = s.wait_rows(lambda rs: self.above('topic-take-lower', topic, rs) and self.above(topic, 'topics-bench-line', rs)
                         and key not in s.ids(rs), 'the new Topic did not take the position of the Board Session')
        self.assertNotIn('Guest', s.row(topic, rs).get('accessibilityValue', ''), self.describe(topic, rs))

    def test_new_topic_from_the_only_window_of_a_board_session_takes_its_place(self):
        s = self.s
        self.bench_below_the_line()
        sid, key, first_id = self.imported_board_session('window-notes', 8)
        _, later, later_id = self.imported_board_session('window-later', 9)
        later_position = self.board_session(later_id)['order']
        s.wait_rows(lambda rs: self.above(key, later, rs), 'the first Board Session is not above the second')
        window = s.tmux('list-windows', '-t', sid, '-F', '#{window_id}')
        self.select_window(sid + ':')
        self.expand(key)
        s.wait_rows(lambda rs: s.has('topic-window-' + window, rs), 'the Board Session shows no row for its Window')
        before = set(self.records())
        position = self.board_session(first_id)['order']
        # "New Topic from this Window" and "Move Window to Topic…" open the same Move step; SidebarView gives the Window
        # row the second as an accessibility action (topicMembershipActions), because the context menu takes the mouse.
        s.act('action', 'topic-window-' + window, 'Move Window to Topic…')
        s.wait_rows(lambda rs: s.has('palette-row-new-topic', rs), 'Move Window to Topic did not open Move')
        s.act('focus', 'palette-search')
        s.act('set', 'palette-search', 'Window place')
        s.wait_rows(lambda rs: 'Window place' in s.row('palette-row-new-topic', rs).get('accessibilityLabel', ''),
                    'the New Topic row does not show the typed title')
        s.act('press', 'palette-row-new-topic')
        record = wait(lambda: next((r for i, r in self.records().items() if i not in before and r.get('title') == 'Window place'), None),
                      'no Topic record for the Window')
        self.addCleanup(self.store.remove, record['id'])
        self.addCleanup(s.tmux_ok, 'kill-session', '-t', window)
        self.assertEqual(record.get('order'), position, json.dumps(record))
        topic = 'topic-' + record['id']
        rs = s.wait_rows(lambda rs: self.above(topic, later, rs) and key not in s.ids(rs),
                         'the new Topic did not take the place of the Board Session that its Window ended')
        self.assertNotIn('Guest', s.row(topic, rs).get('accessibilityValue', ''), self.describe(topic, rs))
        self.assertEqual(self.board_session(later_id)['order'], later_position, 'the other Board Session moved')

    def test_a_board_session_that_ends_on_the_same_server_ends_its_card_and_its_row(self):
        s = self.s
        sid, key, board_session_id = self.imported_board_session('kill-guest-notes', 4)
        self.end_session(sid)
        s.wait_rows(lambda rs: not s.has(key, rs), 'the card stayed after its Board Session ended')
        wait(lambda: self.board_session(board_session_id) is None, 'the row stayed after its Board Session ended on the same server', seconds=10)


if __name__ == '__main__':
    unittest.main()
