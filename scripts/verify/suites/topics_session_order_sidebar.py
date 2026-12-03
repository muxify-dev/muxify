"""The order of a Topic's Sessions in its Sidebar card: by creation in the Config's order, or as the user moved them.

A drag on a Session line moves it. TopicSessionOrderTests and TopicServiceSessionTests prove the order rules, and
TopicsTests proves the Config's order and the requests of Move Up and Sort Sessions by Creation.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.topics_session_order_sidebar
"""

import time
import unittest

from scripts.verify.sandbox import wait, e2e
from scripts.verify.topics_sidebar import TopicsSidebar


class TopicsSessionOrderSidebar(TopicsSidebar):
    def two_session_topic(self, topic):
        """A Topic with a beta Session and, created a later second, an alpha Session; returns their Session IDs.
        tmux lists Sessions by name, so alpha comes first in tmux and last by creation."""
        self.write_topic(topic, topic.capitalize())
        older = self.new_session('beta/' + topic, self.beta, topic=topic)
        # #{session_created} counts whole seconds.
        time.sleep(1.1)
        newer = self.new_session('alpha/' + topic, self.alpha, topic=topic)
        self.select_window(newer + ':')
        return older, newer

    def session_lines(self, topic, rs):
        prefix = 'topic-%s-session-' % topic
        return [key[len(prefix):] for key in self.s.ids(rs) if key.startswith(prefix)]

    def wait_order(self, topic, expected, message):
        return self.s.wait_rows(lambda rs: self.session_lines(topic, rs) == expected,
                                '%s: lines %s' % (message, self.session_lines(topic, self.s.rows())))

    @e2e('gesture:row-drag')
    def test_a_drag_on_a_session_line_moves_it_within_its_topic(self):
        older, newer = self.two_session_topic('order-pressed')
        self.wait_order('order-pressed', [older, newer], 'the Sessions are not oldest first')
        self.s.act('drag', 'topic-order-pressed-session-' + newer, 'topic-order-pressed-session-' + older)
        self.wait_order('order-pressed', [newer, older], 'the drag did not move the Session up')
        wait(lambda: self.records()['order-pressed'].get('session_order') == 'manual', 'the record does not keep the manual order')


if __name__ == '__main__':
    unittest.main()
