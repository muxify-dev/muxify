"""The speed of the app's read of tmux and the Topic records: a Topic record and a tmux Topic option move a Session's row
to its Topic card within the refresh limit. A perf suite: `make verify` runs it alone, after every other suite
(scripts/verify/README.md). That the change reaches the card at all is a row of the seam:tmux-read check in
`tmux_events`.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.perf_tmux_refresh
"""

import unittest

from scripts.verify.sandbox import Sandbox, e2e, scaled
from scripts.verify.topic_records import ALL_ABOVE, TopicRecords

SHELL = '/bin/zsh -f'
# The app reads tmux and the Topic records once per second.
REFRESH_LIMIT = 2.0


class PerfTmuxRefresh(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = s = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(s.teardown)
        cls.store = TopicRecords(s.root/'state/muxify')
        s.tmux('new-session', '-d', '-s', 'main', SHELL)
        # The Agents section stays hidden, so the Topic list has room for the Topic card and the No Topic card.
        s.launch(['-sidebarVisible', 'YES', '-agentsVisible', 'NO'])
        cls.store.set_bench_line(ALL_ABOVE)

    @e2e('perf:tmux-refresh')
    def test_a_topic_record_and_a_topic_option_move_the_session_to_its_card_within_the_refresh_limit(self):
        """The option names a Topic with no record first, so the Session stays in No Topic until the record comes.
        Then the option goes and comes back."""
        s = self.s
        window = s.tmux('new-session', '-d', '-P', '-F', '#{window_id}', '-s', 'refresh-topic', '-c', str(s.root), SHELL)
        s.show(window)
        sid = s.tmux('display-message', '-p', '-t', window, '#{session_id}')
        topic = 'refresh-topic'
        # An open Topic card lists its Windows in one flat list, so its Session shows as its Window's row.
        card = 'topic-window-' + window
        no_topic = lambda rs: s.has('no-topic-session-' + sid, rs)
        under_topic = lambda rs: (s.has(card, rs) and not s.has('no-topic-session-' + sid, rs)
                                  and 'Dormant' not in '%s | %s' % (s.row('topic-' + topic, rs).get('accessibilityLabel', ''),
                                                                   s.row('topic-' + topic, rs).get('accessibilityValue', '')))
        s.tmux('set-option', '-t', sid, '@muxify_topic', topic)
        s.wait_rows(no_topic, 'Session %s with a Topic that has no record is not the No Topic card' % sid)
        self.store.put(dict(id=topic, title='Refresh topic', slug=topic))
        latency, rs = s.rows_until(under_topic)
        self.assertIsNotNone(latency, 'the record did not put Session %s on a live Topic card: %s' % (sid, s.ids(rs)))
        self.assertLessEqual(latency, scaled(REFRESH_LIMIT), 'record write -> live Topic card took %.3f s' % latency)
        s.tmux('set-option', '-u', '-t', sid, '@muxify_topic')
        s.wait_rows(no_topic, 'Session %s did not go back to No Topic' % sid, seconds=5)
        s.tmux('set-option', '-t', sid, '@muxify_topic', topic)
        latency, rs = s.rows_until(under_topic)
        self.assertIsNotNone(latency, 'Session %s did not go under its Topic: %s' % (sid, s.ids(rs)))
        self.assertLessEqual(latency, scaled(REFRESH_LIMIT), 'tmux set -> Session row under its Topic took %.3f s' % latency)


if __name__ == '__main__':
    unittest.main()
