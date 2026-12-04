"""Topics in the Sidebar: the tmux Topic option, Topic records, the Sidebar views, New Topic and the muxify://topic URL.

The fixture and the helpers that several suites use are in scripts/verify/topics_sidebar.py.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.topics_option_sidebar
"""

import subprocess
import time
import unittest
from urllib.parse import quote

from scripts.verify.sandbox import wait, e2e
from scripts.verify.topics_sidebar import REFRESH_LIMIT, TopicsSidebar


class TopicsOptionSidebar(TopicsSidebar):
    @classmethod
    def make_repositories(cls):
        super().make_repositories()
        cls.add_alpha_worktrees('new-topic-base')

    @e2e('seam:records')
    def test_app_answers_while_another_process_holds_the_topic_records(self):
        # The held write transaction stands in for another process that holds the database for seconds. A new Topic record and a
        # renamed Window of a Topic make the app read and write the records while it is held.
        s = self.s
        self.write_topic('held-records', 'Held records', order=-1000200)
        sid = self.new_session('beta/held-records', self.beta, topic='held-records')
        window = s.tmux('display-message', '-p', '-t', sid + ':', '#{window_id}')
        saved_names = lambda: [w.get('name') for row in self.records()['held-records'].get('sessions', [])
                               for w in row.get('windows', [])]
        wait(lambda: saved_names(), 'the Topic did not remember its Session')
        with self.store.held():
            self.write_topic('held-newcomer', 'Held newcomer', order=-1000199)
            s.tmux_ok('rename-window', '-t', window, 'held-rename')
            slowest, end = 0, time.monotonic() + 3
            while time.monotonic() < end:
                start = time.monotonic()
                s.driver('responder', timeout=30)
                slowest = max(slowest, time.monotonic() - start)
        self.assertLess(slowest, 1, 'the app did not answer for %.1f s while the records were held' % slowest)
        self.find('topic-held-newcomer', 'the new Topic did not show after the records were free')
        wait(lambda: 'held-rename' in saved_names(), 'the renamed Window was not saved after the records were free: %s'
             % saved_names(), seconds=REFRESH_LIMIT + 5)

    def test_sessions_view_lists_every_session_and_no_topics(self):
        self.addCleanup(self.s.show_sidebar_mode, 'board')
        self.new_session('listed', self.beta)
        self.new_session('alpha/listed-topic', self.alpha, topic='listed-topic')
        self.write_topic('listed-topic', 'Listed proof')
        self.s.show_sidebar_mode('sessions')
        live = dict(line.split('|', 1) for line in self.s.tmux('list-sessions', '-F', '#{session_id}|#{session_name}').splitlines())
        complete = lambda rs: (all(self.s.has('session-' + sid, rs) for sid in live) and not self.topic_rows(rs)
                               and not self.s.has('settled-topics', rs))
        latency, rs = self.rows_until(complete, seconds=5)
        self.assertIsNotNone(latency, 'Sessions view: missing %s; Topic rows %s'
                             % ([name for sid, name in live.items() if not self.s.has('session-' + sid, rs)], self.topic_rows(rs)))

    @e2e('seam:cli')
    def test_a_topic_url_from_an_automation_creates_an_empty_topic(self):
        # -a sends the URL to this run's app copy by its path, never to the user's Muxify; -g keeps it behind.
        sessions = self.s.tmux('list-sessions', '-F', '#{session_id}')
        url = 'muxify://topic/new?title=' + quote('URL proof')
        subprocess.run(['open', '-g', '-a', str(self.s.app), url], check=True, capture_output=True)
        record = wait(lambda: next((r for r in self.records().values() if r.get('title') == 'URL proof'), None),
                      'no Topic record for the URL', seconds=10)
        self.addCleanup(self.store.remove, record['id'])
        self.assertEqual(record.get('sessions', []), [], 'the URL Topic is not Empty')
        rs = self.s.wait_rows(lambda rs: self.s.has('topic-' + record['id'], rs), 'no card for the URL Topic')
        self.assertEqual(self.s.tmux('list-sessions', '-F', '#{session_id}'), sessions, 'the URL started a Session')
        # A second App Window would also get the next palette, and the driver would fill one and press the other.
        windows = [r.get('accessibilityFrame') for r in rs if r.get('accessibilityRole') == 'AXWindow']
        self.assertEqual(len(windows), 1, 'the URL opened another App Window: %s' % windows)
