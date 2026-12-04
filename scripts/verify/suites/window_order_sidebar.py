"""The order of rows in a Sidebar card. A drag on a Window row moves the Window within its Session, in a Topic card
and in a Session card, and a drag on a Session line moves the Session within its Topic card. The row's own Button
keeps its accessibility press, and a click goes to the drag handle around it (CardList in UI/SidebarCard.swift).

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.window_order_sidebar
"""

import unittest

from scripts.verify.sandbox import Sandbox, wait, e2e
from scripts.verify.topic_records import TopicRecords

SHELL = '/bin/zsh -f'


class WindowOrderSidebar(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = s = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(s.teardown)
        cls.store = TopicRecords(s.root/'state/muxify')
        # A Session no check uses, where the client waits while a check's Session ends.
        s.tmux('new-session', '-d', '-s', 'base', SHELL)
        s.tmux('set-option', '-g', 'detach-on-destroy', 'off')
        s.launch(['-sidebarVisible', 'YES', '-sessionsVisible', 'YES', '-sidebarWorkView', 'Topics'])

    def three_windows(self, name, topic=None):
        """A Session with three Windows, in the Topic `topic` when given; returns its Session ID and Window IDs."""
        s = self.s
        if topic:
            self.addCleanup(self.store.remove, topic)
            self.store.put(dict(id=topic, title=topic.capitalize(), slug=topic))
        sid = s.tmux('new-session', '-d', '-P', '-F', '#{session_id}', '-s', name, SHELL)
        self.addCleanup(self.end_session, sid)
        if topic:
            s.tmux('set-option', '-t', sid, '@muxify_topic', topic)
        windows = [s.tmux('display-message', '-p', '-t', sid + ':', '#{window_id}')]
        windows += [s.tmux('new-window', '-d', '-P', '-F', '#{window_id}', '-t', sid + ':', SHELL) for _ in range(2)]
        return sid, windows

    def end_session(self, sid):
        if sid in self.s.tmux('list-clients', '-F', '#{session_id}').split():
            self.s.show(self.s.tmux('display-message', '-p', '-t', 'base:', '#{window_id}'))
        self.s.tmux_ok('kill-session', '-t', sid)

    def row_order(self, prefix, windows, rs=None):
        """The Windows' rows top to bottom. A Session card's row gives its identifier to each of its parts."""
        order = []
        for key in self.s.ids(rs):
            window = key[len(prefix):]
            if key.startswith(prefix) and window in windows and window not in order:
                order.append(window)
        return order

    def tmux_order(self, sid):
        return self.s.tmux('list-windows', '-t', sid, '-F', '#{window_id}').split()

    def current_window(self, sid):
        return self.s.tmux('display-message', '-p', '-t', sid, '#{window_id}')

    @e2e('gesture:row-drag')
    def test_a_drag_on_a_window_row_or_a_session_line_moves_it_within_its_card(self):
        rows = [
            ('a Window row up in a Topic card', self.window_row_up_in_a_topic_card),
            ('a Window row down in a Session card', self.window_row_down_in_a_session_card),
            ('a Session line up in its Topic card', self.session_line_up_in_its_topic_card),
        ]
        for name, row in rows:
            with self.subTest(name):
                try:
                    row()
                finally:
                    self.doCleanups()

    def window_row_up_in_a_topic_card(self):
        s = self.s
        sid, windows = self.three_windows('drag-topic', topic='drag-window-topic')
        s.show_sidebar_mode('board')
        # The drag takes the rows' frames from one dump. The rows move when the app shows the Window, and show waits
        # for that.
        s.show(windows[0])
        s.wait_rows(lambda rs: self.row_order('topic-window-', windows, rs) == windows,
                    lambda: 'the Topic card does not list the Windows in tmux order: %s' % self.row_order('topic-window-', windows))
        s.act('drag', 'topic-window-' + windows[2], 'topic-window-' + windows[0])
        moved = [windows[2], windows[0], windows[1]]
        wait(lambda: self.tmux_order(sid) == moved, lambda: 'tmux order after the drag: %s' % self.tmux_order(sid))
        s.wait_rows(lambda rs: self.row_order('topic-window-', windows, rs) == moved,
                    lambda: 'the card does not show the new order: %s' % self.row_order('topic-window-', windows))
        self.assertEqual(self.current_window(sid), windows[0], 'the move changed the Session\'s current Window')

    def window_row_down_in_a_session_card(self):
        s = self.s
        sid, windows = self.three_windows('drag-session')
        self.addCleanup(s.show_sidebar_mode, 'board')
        s.show_sidebar_mode('sessions')
        s.show(windows[1])
        s.wait_rows(lambda rs: self.row_order('session-window-', windows, rs) == windows,
                    lambda: 'the Session card does not list the Windows in tmux order: %s' % self.row_order('session-window-', windows))
        s.act('drag', 'session-window-' + windows[0], 'session-window-' + windows[2], edge='bottom')
        moved = [windows[1], windows[2], windows[0]]
        wait(lambda: self.tmux_order(sid) == moved, lambda: 'tmux order after the drag: %s' % self.tmux_order(sid))
        s.wait_rows(lambda rs: self.row_order('session-window-', windows, rs) == moved,
                    lambda: 'the card does not show the new order: %s' % self.row_order('session-window-', windows))
        self.assertEqual(self.current_window(sid), windows[1], 'the move changed the Session\'s current Window')

    def session_line_up_in_its_topic_card(self):
        # The drag moves the lower line onto the upper one, whatever order the app shows first, so the check needs no
        # Sessions created a second apart.
        s = self.s
        topic = 'drag-line-topic'
        self.addCleanup(self.store.remove, topic)
        self.store.put(dict(id=topic, title=topic.capitalize(), slug=topic))
        sids = []
        for name in ('drag-line-one', 'drag-line-two'):
            sid = s.tmux('new-session', '-d', '-P', '-F', '#{session_id}', '-s', name, SHELL)
            self.addCleanup(self.end_session, sid)
            s.tmux('set-option', '-t', sid, '@muxify_topic', topic)
            sids.append(sid)
        prefix = 'topic-%s-session-' % topic
        lines = lambda rs: [key[len(prefix):] for key in s.ids(rs) if key.startswith(prefix)]
        s.show_sidebar_mode('board')
        s.show(s.tmux('display-message', '-p', '-t', sids[1] + ':', '#{window_id}'))
        before = lines(s.wait_rows(lambda rs: sorted(lines(rs)) == sorted(sids),
                                   lambda: 'the Topic card does not show the two Session lines: %s' % lines(s.rows())))
        s.act('drag', prefix + before[1], prefix + before[0])
        moved = [before[1], before[0]]
        s.wait_rows(lambda rs: lines(rs) == moved, lambda: 'the drag did not move the Session up: %s' % lines(s.rows()))
        wait(lambda: (self.store.get(topic) or {}).get('session_order') == 'manual',
             lambda: 'the record does not keep the manual order: %s' % self.store.get(topic))


if __name__ == '__main__':
    unittest.main()
