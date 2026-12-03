"""Topics in the Sidebar: the Settled group, its pages, and when it is open.

A card in a group (TopicCard in UI/SidebarView.swift) gives its context menu's items as accessibility actions, and so does
the Settled header (UI/TopicGroupBlock.swift).

The fixture and the helpers that several suites use are in scripts/verify/topics_sidebar.py.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.topics_groups_sidebar
"""

import datetime
import json
import unittest

from scripts.verify.sandbox import frame, wait
from scripts.verify.topics_sidebar import TopicsSidebar


def settled_days_ago(days):
    moment = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(days=days)
    return moment.strftime('%Y-%m-%dT%H:%M:%SZ')


class TopicsGroupsSidebar(TopicsSidebar):
    FORGET_SETTLED = 'Forget Settled Older Than…'

    def wait_forget_settled_step(self, when):
        return self.s.wait_rows(lambda rs: self.s.has('palette-row-forget-settled', rs)
                                and self.s.row('palette-search', rs).get('accessibilityValue', '') == '14',
                                '%s did not open the step with 14 in its field' % when)

    def test_a_group_header_press_opens_the_group_and_does_not_go_to_a_topic(self):
        s = self.s
        self.write_topic('one-open-settled', 'One open settled', settled_at='2031-01-01T10:00:00Z')
        # A move of the shown Window closes the group, so the check starts on base, not on a Reopen choice that an
        # earlier check left.
        self.select_window('base:')
        s.wait_shown('base:')
        self.collapse('settled-topics')
        clients = s.tmux('list-clients', '-F', '#{window_id}')
        s.act('press', 'settled-topics')
        s.wait_rows(lambda rs: self.expanded('settled-topics', rs), 'the Settled header did not open its group')
        self.assertEqual(s.tmux('list-clients', '-F', '#{window_id}'), clients, 'a header press went to a Topic')

    def test_a_topic_settled_now_shows_today_above_its_reopen_choice(self):
        s = self.s
        topic = 'age-today'
        self.write_topic(topic, 'Age today')
        sid = self.new_session('age-today', self.beta, topic=topic)
        self.find('settle-topic-' + topic)
        s.act('press', 'settle-topic-' + topic)
        # Accept is disabled until the step has read the Topic's Sessions, and a press before that does nothing.
        s.wait_rows(lambda rs: s.has('palette-accept', rs) and s.has('palette-row-session-' + sid, rs),
                    'Settle did not open the Settle palette with the Topic\'s Session')
        s.act('press', 'palette-accept')
        wait(lambda: self.records()[topic].get('settled_at'), 'Settle did not save the settle date')
        self.expand('settled-topics')
        age, reopen = 'settled-age-' + topic, 'reopen-topic-' + topic
        rs = s.wait_rows(lambda rs: s.has(age, rs) and s.has(reopen, rs), 'the Settled card shows no age and Reopen')
        shown = json.dumps(s.row(age, rs))
        self.assertIn('"Today"', shown, 'the age of a Topic Settled now: %s' % shown)
        self.assertGreaterEqual(frame(s.row(age, rs))[0], frame(s.row(reopen, rs))[1],
                                'the age %s is not above Reopen %s' % (s.row(age, rs)['accessibilityFrame'], s.row(reopen, rs)['accessibilityFrame']))

    def test_the_settled_header_action_opens_forget_settled_older_than_with_fourteen_days(self):
        self.write_topic('forget-header', 'Forget header', settled_at=settled_days_ago(20))
        self.s.wait_rows(lambda rs: self.s.has('settled-topics', rs), 'the Sidebar shows no Settled group')
        # The header's context menu item, as an accessibility action, so the check opens no menu.
        self.s.act('action', 'settled-topics', self.FORGET_SETTLED)
        rs = self.wait_forget_settled_step('the Settled header action')
        self.assertIn(self.FORGET_SETTLED, self.describe('palette-breadcrumb', rs))

