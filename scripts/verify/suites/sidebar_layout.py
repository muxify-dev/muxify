"""Where the Sidebar puts its parts: the Settled group at the bottom of the panel, under the Board, an open card's
header, the "more below" pill, the Agents section, Pane rows, card title lines and open Session cards that the Config
can decide, and the accessibility elements of the card lists.

This suite has its own sandbox with few Topics, so the Board is shorter than the Sidebar. In the topics_*_sidebar
suites the list grows with every check, and a position would depend on the order of the checks. A row that needs a
longer Board or Settled group adds its Topics, and its clean-up removes them.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.sidebar_layout
"""

import re
import unittest

from scripts.verify.sandbox import Sandbox, frame, wait, e2e
from scripts.verify.topic_records import TopicRecords

SHELL = '/bin/zsh -f'
# The Topics of the fixture that the Board shows while the Settled group is closed.
BOARD_TOPICS = {'topic-layout-open', 'topic-layout-other'}
# The height of the band that the "more below" pill lies in (EdgePill.height).
PILL = 30


class SidebarLayout(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = s = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(s.teardown)
        cls.project = s.root/'projects/alpha'
        cls.project.mkdir(parents=True)
        cls.store = TopicRecords(s.root/'state/muxify')
        cls.config = s.root/'config/muxify/config.yaml'
        cls.write_config('')
        for topic_id, fields in [('layout-open', {}), ('layout-other', {}),
                                 ('layout-settled', {'settled_at': '2026-01-01T00:00:00Z'})]:
            cls.store.put(dict(
                id=topic_id, title=topic_id, slug=topic_id, **fields))
        sid = s.tmux('new-session', '-d', '-P', '-F', '#{session_id}', '-s', 'layout-open', '-c', str(cls.project), SHELL)
        s.tmux('set-option', '-t', sid, '@muxify_topic', 'layout-open')
        cls.panes = s.tmux('list-panes', '-t', sid + ':', '-F', '#{pane_id}').split()
        cls.panes.append(s.tmux('split-window', '-t', sid + ':', '-P', '-F', '#{pane_id}', '-c', str(cls.project), SHELL))
        below = s.tmux('new-session', '-d', '-P', '-F', '#{session_id}', '-s', 'layout-other', '-c', str(cls.project), SHELL)
        s.tmux('set-option', '-t', below, '@muxify_topic', 'layout-other')
        cls.sessions = [sid, below]
        s.launch(['-sidebarVisible', 'YES', '-sessionsVisible', 'YES', '-agentsVisible', 'YES', '-sidebarWorkView', 'Topics'])

    @classmethod
    def write_config(cls, sidebar):
        cls.config.write_text('sessions:\n  paths:\n    - path: ' + str(cls.project) + '\n' + sidebar)

    def run_rows(self, rows):
        """Each row in its own subTest. A row's clean-ups run when it ends, so the next row starts from the Topics, the
        Sessions and the client that the suite's fixture gave."""
        for name, row in rows:
            with self.subTest(name):
                try:
                    self.board_at_rest()
                    row()
                finally:
                    self.doCleanups()

    def board_at_rest(self):
        """The Board of the fixture: its two Topics, and the Settled group closed."""
        self.s.show_sidebar_mode('board')
        rs = self.s.wait_rows(lambda rs: self.s.has('settled-topics', rs), 'no Settled group')
        if self.expanded('settled-topics', rs):
            self.s.act('press', 'settled-topics')
        self.s.wait_rows(lambda rs: not self.expanded('settled-topics', rs) and set(self.topic_rows(rs)) == BOARD_TOPICS,
                         lambda: 'the Board does not show only the fixture\'s Topics: %s' % self.topic_rows(self.s.rows()))

    def put_topic(self, topic_id, title, **fields):
        self.addCleanup(self.store.remove, topic_id)
        self.store.put(dict(id=topic_id, title=title, slug=topic_id, **fields))

    def expanded(self, key, rs):
        return self.s.row(key, rs).get('accessibilityValue', '').startswith('expanded')

    def topic_rows(self, rs):
        """Topic header rows in Sidebar order."""
        return [key for key in self.s.ids(rs)
                if key.startswith('topic-') and '-session-' not in key and not key.startswith('topic-window-')
                and not key.endswith('-more')]

    def open_card(self, key):
        """Opens a card and lists all its rows. A move of the client can open the card just before the press, and the
        press then closes it, so the press repeats until the card stays open."""
        def opened():
            rs = self.s.wait_rows(lambda rs: self.s.has(key, rs), 'no card ' + key)
            if self.expanded(key, rs):
                return rs
            self.s.act('press', key)
            try:
                return self.s.wait_rows(lambda rs: self.expanded(key, rs), key + ' did not open', seconds=2)
            except AssertionError:
                return None
        if self.s.has(key + '-more', wait(opened, key + ' did not open')):
            self.s.act('press', key + '-more')
            self.s.wait_rows(lambda rs: not self.s.has(key + '-more', rs), key + ' did not list all its rows')

    def more_below(self, rs):
        found = re.search(r'(\d+) more below', self.s.row('topics-more-below', rs).get('accessibilityLabel', ''))
        return int(found.group(1)) if found else None

    def cards_below_list(self, rs):
        """The cards that end below the Board or in the band of the "more below" pill, which covers them, in list
        order."""
        edge, _ = frame(self.s.row('topics-list', rs))
        return [key for key in self.cards_in_list(rs) if frame(self.s.row(key, rs))[0] < edge + PILL - 1]

    def cards_in_list(self, rs):
        """The Topic, Board Session and No Topic cards of the Board, in list order."""
        return [key for key in self.s.ids(rs)
                if key in self.topic_rows(rs) or (key.startswith(('board-session-', 'no-topic-session-')) and not key.endswith('-more'))]

    @e2e('drawing:sidebar-layout')
    def test_a_click_tool_reaches_each_card_through_an_element_of_its_own(self):
        self.run_rows([
            ('no element in the Topics list covers two Topic cards', lambda: self.assert_no_element_spans_two_cards(
                'topics-list', ['topic-layout-open', 'topic-layout-other'])),
            ('no element in the Sessions list covers two Session cards', self.no_element_covers_two_session_cards),
            ('a closed Topic card takes the click on its title line', self.closed_card_takes_the_click_on_its_title_line),
        ])

    def no_element_covers_two_session_cards(self):
        self.addCleanup(self.s.show_sidebar_mode, 'board')
        self.s.show_sidebar_mode('sessions')
        self.assert_no_element_spans_two_cards('sessions-list', ['session-' + sid for sid in self.sessions])

    def closed_card_takes_the_click_on_its_title_line(self):
        key = 'topic-layout-other'
        if self.expanded(key, self.s.rows()):
            self.s.act('press', key)
        row = self.s.row(key, self.closed(key))
        bottom, top = frame(row)
        x, y = map(float, re.findall(r'-?[\d.]+', row['accessibilityActivationPoint']))
        # The title is the first line of a closed card; the summary line is under it, in the lower half.
        self.assertTrue(bottom + (top - bottom) / 2 < y < top,
                        'the activation point %.0f is not in the upper half of the header %.0f..%.0f' % (y, bottom, top))

    @e2e('drawing:sidebar-layout')
    def test_each_group_and_pill_sits_where_it_should(self):
        self.run_rows([
            ('the closed Settled group sits at the bottom of the panel', self.closed_group_sits_at_the_bottom),
            ('an opened group grows up from the bottom with its Topics under its row', self.opened_group_grows_up),
            ('an open group with more cards than its block keeps its row in view', self.open_group_keeps_its_row_in_view),
            ('an open card\'s header stays at the top of the list while its rows scroll', self.open_cards_header_stays_at_the_top),
            ('the "more below" pill counts the hidden cards, scrolls to them and goes away at the end',
             self.more_below_pill_counts_and_scrolls),
            ('the "more below" pill slides out with the end of the list', self.more_below_pill_slides_out),
        ])

    def closed_group_sits_at_the_bottom(self):
        rs = self.s.wait_rows(lambda rs: all(self.s.has(key, rs) for key in ['topics-list', 'topic-layout-open', 'settled-topics']),
                              'the Board does not show the open Topic and the Settled group')
        list_bottom, list_top = frame(self.s.row('topics-list', rs))
        topic_bottom, topic_top = frame(self.s.row('topic-layout-open', rs))
        _, settled_top = frame(self.s.row('settled-topics', rs))
        self.assertLess(list_top - topic_top, 40, 'the open Topic is not at the top of the list')
        self.assertLess(abs(list_bottom - settled_top), 12,
                        'Settled starts %.0f points away from the end of the Board' % (list_bottom - settled_top))
        self.assertGreater(topic_bottom - settled_top, 100,
                           'the group follows the Topics instead of the bottom of the panel')

    def opened_group_grows_up(self):
        closed_bottom, _ = frame(self.s.row('settled-topics'))
        self.addCleanup(lambda: self.expanded('settled-topics', self.s.rows()) and self.s.act('press', 'settled-topics'))
        self.s.act('press', 'settled-topics')
        rs = self.s.wait_rows(lambda rs: self.s.has('topic-layout-settled', rs), 'the Settled group did not open')
        row_bottom, row_top = frame(self.s.row('topic-layout-settled', rs))
        open_bottom, _ = frame(self.s.row('settled-topics', rs))
        self.assertLessEqual(row_top, open_bottom + 1, 'the Settled Topic is not under the Settled row')
        self.assertGreater(open_bottom - closed_bottom, 10, 'the Settled row did not move up when the group opened')
        # The block of the open group puts 6 points of padding around its cards.
        self.assertLess(abs(row_bottom - 6 - closed_bottom), 4, 'the opened group does not end at the bottom of the panel')

    def wait_group_row_in_view(self, when):
        """The group grows up from the bottom of the panel, so its row reaches its place a moment after its cards show."""
        def places(rs):
            return (frame(self.s.row('agents-header', rs))[1], frame(self.s.row('topics-list', rs))[0],
                    frame(self.s.row('settled-topics', rs)))
        def in_view(rs):
            floor, ceiling, (bottom, top) = places(rs)
            return floor <= bottom and top <= ceiling
        def message():
            floor, ceiling, row = places(self.s.rows())
            return '%s: the Settled row %s is not between the Board and the Agents section (%s..%s)' % (when, row, floor, ceiling)
        return self.s.wait_rows(in_view, message)

    def open_group_keeps_its_row_in_view(self):
        s = self.s
        for number in range(12):
            self.put_topic('layout-in-view-%02d' % number, 'In view %02d' % number,
                           settled_at='2030-02-%02dT10:00:00Z' % (28 - number))
        self.addCleanup(lambda: self.expanded('settled-topics', s.rows()) and s.act('press', 'settled-topics'))
        s.act('press', 'settled-topics')
        # layout-settled was Settled first, so its card ends the group.
        last = 'topic-layout-settled'
        rs = s.wait_rows(lambda rs: self.expanded('settled-topics', rs) and s.has(last, rs) and s.has('topic-layout-in-view-11', rs),
                         'the Settled header did not open its group of 13 Topics')
        self.assertLess(frame(s.row(last, rs))[1], frame(s.row('agents-header', rs))[1],
                        'the 13 Settled cards fit in their block, so the row proves nothing')
        self.wait_group_row_in_view('Settled open')
        s.reveal(last)
        rs = self.wait_group_row_in_view('Settled scrolled to its last card')
        self.assertGreaterEqual(frame(s.row(last, rs))[0], frame(s.row('agents-header', rs))[1],
                                'revealing the last Settled card did not scroll it into its block above the Agents section')

    def open_cards_header_stays_at_the_top(self):
        s = self.s
        self.put_topic('layout-sticky', 'Layout sticky')
        sid = s.tmux('new-session', '-d', '-P', '-F', '#{session_id}', '-s', 'layout-sticky', '-c', str(self.project), SHELL)
        self.addCleanup(s.tmux_ok, 'kill-session', '-t', sid)
        s.tmux('set-option', '-t', sid, '@muxify_topic', 'layout-sticky')
        for _ in range(59):
            s.tmux('new-window', '-d', '-t', sid + ':', '-c', str(self.project), SHELL)
        windows = s.tmux('list-windows', '-t', sid, '-F', '#{window_id}').split()
        # The clean-ups run last first: the client leaves the Session before it ends.
        self.addCleanup(s.show, s.tmux('display-message', '-p', '-t', self.sessions[0] + ':', '#{window_id}'))
        s.show(windows[0])
        self.open_card('topic-layout-sticky')
        # reveal scrolls the last row to the top of the list, so the card's header would be far above it.
        s.reveal('topic-window-' + windows[-1])
        rs = s.wait_rows(lambda rs: s.has('topic-layout-sticky', rs) and s.has('topics-list', rs), 'the card or the list left the dump')
        _, list_top = frame(s.row('topics-list', rs))
        _, header_top = frame(s.row('topic-layout-sticky', rs))
        self.assertLess(abs(header_top - list_top), 3, 'the header is not at the top of the list: header top %s, list top %s, row %s'
                        % (header_top, list_top, frame(s.row('topic-window-' + windows[-1], rs))))

    def add_overflow_topics(self, prefix):
        """30 Topics after the fixture's, more than the Board shows; returns their card ids in list order."""
        cards = ['topic-layout-%s-%02d' % (prefix, number) for number in range(30)]
        for card in cards:
            self.put_topic(card[len('topic-'):], card[-2:])
        self.s.wait_rows(lambda rs: set(cards) <= set(self.topic_rows(rs)),
                         lambda: 'the Board does not show the 30 %s Topics: %s' % (prefix, self.topic_rows(self.s.rows())))
        return cards

    def more_below_pill_counts_and_scrolls(self):
        s = self.s
        self.add_overflow_topics('overflow')
        rs = s.wait_rows(lambda rs: (self.more_below(rs) or 0) > 0, 'a Board of 32 Topics shows no "more below" pill')
        hidden = self.cards_below_list(rs)
        self.assertEqual(self.more_below(rs), len(hidden),
                         'the line %r does not count the cards below the list: %s' % (s.row('topics-more-below', rs), hidden))

        s.act('press', 'topics-more-below')
        list_top = frame(s.row('topics-list', rs))[1]
        rs = s.wait_rows(lambda rs: abs(frame(s.row(hidden[0], rs))[1] - list_top) < 12,
                         'a click on the line did not scroll the first hidden card %s to the top of the list' % hidden[0])
        self.assertEqual(self.more_below(rs), len(self.cards_below_list(rs)),
                         'after the click, the line %r does not count the cards below the list' % s.row('topics-more-below', rs))
        self.assertLess(self.more_below(rs), len(hidden), 'the click did not reduce the count')

        s.reveal(self.topic_rows(rs)[-1])
        end = s.wait_rows(lambda rs: not s.has('topics-more-below', rs),
                          'the "more below" pill stays when the list is scrolled to its end')
        self.assertEqual(frame(s.row('topics-list', end)), frame(s.row('topics-list', rs)),
                         'the Board changed its size when the line went away, so its cards moved')

    def more_below_pill_slides_out(self):
        s = self.s
        self.add_overflow_topics('slide')
        # The pill slides with the last card. The client goes to a Session with no Topic, whose card then ends the list
        # under the Bench line, so no Bench line comes after the last card.
        sid = s.tmux('new-session', '-d', '-P', '-F', '#{session_id}', '-s', 'layout-no-topic', '-c', str(self.project), SHELL)
        self.addCleanup(s.tmux_ok, 'kill-session', '-t', sid)
        self.addCleanup(s.show, s.tmux('display-message', '-p', '-t', self.sessions[0] + ':', '#{window_id}'))
        s.show(s.tmux('display-message', '-p', '-t', sid + ':', '#{window_id}'))
        s.wait_rows(lambda rs: self.cards_in_list(rs)[-1:] == ['no-topic-session-' + sid],
                    lambda: 'the card of the Session with no Topic does not end the list: %s' % self.cards_in_list(s.rows())[-3:])

        def line_drop(rs):
            """How far the line is below its place at the bottom of the list."""
            return frame(s.row('topics-list', rs))[0] - frame(s.row('topics-more-below', rs))[0]

        # The list's padding is 4 points below the last card, and the pill's band is 30 points high.
        s.act('scroll', 'topics-list', from_end=200)
        s.wait_rows(lambda rs: s.has('topics-more-below', rs) and line_drop(rs) == 0,
                    'far from the end, the line is not at the bottom of the list')
        s.act('scroll', 'topics-list', from_end=14)
        s.wait_rows(lambda rs: s.has('topics-more-below', rs) and abs(line_drop(rs) - 20) <= 1,
                    'with the last card 10 points below the edge, the line did not move down 20 points with it')
        s.act('scroll', 'topics-list', from_end=0)
        s.wait_rows(lambda rs: not s.has('topics-more-below', rs), 'at the end of the list, the line stays')

    def move_client(self, sid):
        for tty in self.s.tmux('list-clients', '-F', '#{client_tty}').split():
            self.s.tmux('switch-client', '-c', tty, '-t', sid + ':')
        self.wait_shown(sid)

    def wait_shown(self, sid):
        # Sandbox.wait_shown reads a row's last element: in Sessions mode, layout-open's Pane badge, which has no value (8aa9b29).
        window = self.s.tmux('display-message', '-p', '-t', sid + ':', '#{window_id}')
        self.s.wait_rows(lambda rs: self.s.row('header-window-' + window, rs).get('accessibilityValue') == 'selected',
                         'the app does not show ' + sid)

    def test_session_cards_one_keeps_only_the_location_card_open(self):
        self.addCleanup(self.move_client, self.sessions[0])
        self.addCleanup(self.write_config, '')
        self.addCleanup(self.s.show_sidebar_mode, 'board')
        self.s.show_sidebar_mode('sessions')
        first, second = ['session-' + sid for sid in self.sessions]
        def expanded(key, rs):
            return self.s.row(key, rs).get('accessibilityValue', '').startswith('expanded')
        # The default `any` keeps every card the Location went to open. The check starts on the first Session itself:
        # the checks before it can leave the client on either one.
        self.move_client(self.sessions[0])
        self.move_client(self.sessions[1])
        self.move_client(self.sessions[0])
        self.s.wait_rows(lambda rs: expanded(first, rs) and expanded(second, rs),
                         'with the default session_cards the card of the Session left behind closed')
        # The app reads the Config a moment after the write, and a move before that follows the old rule. The Session
        # title of the same Config shows that the app has read it.
        self.write_config("sidebar:\n  session_cards: one\n  formats:\n    session:\n      title: 'one #{session_name}'\n")
        self.s.wait_rows(lambda rs: self.s.row(first, rs).get('accessibilityLabel', '').startswith('one '),
                         'the Sidebar did not read the Config with session_cards: one')
        self.move_client(self.sessions[1])
        self.s.wait_rows(lambda rs: expanded(second, rs) and not expanded(first, rs),
                         'session_cards: one leaves the card of the Session left behind open')
        # A card opened by hand stays open until the Location moves again.
        self.s.act('press', second)
        self.s.wait_rows(lambda rs: not expanded(second, rs), 'a press on the Location\'s card did not close it')
        self.s.act('press', second)
        self.s.wait_rows(lambda rs: expanded(second, rs), 'a press on the Location\'s card did not open it again')
        self.move_client(self.sessions[0])
        self.s.wait_rows(lambda rs: expanded(first, rs) and not expanded(second, rs),
                         'session_cards: one leaves the hand-opened card open after a move')

    def closed(self, key):
        """The rows once the card's close animation ended: the accessibility value changes at the start of the animation,
        and the frame only at its end. Two polls of `wait_rows` are 100 ms apart, longer than a frame of the animation,
        so a height that two polls agree on is the closed card's."""
        heights = []
        def settled(rs):
            if not self.s.row(key, rs).get('accessibilityValue', '').startswith('collapsed'):
                return False
            bottom, top = frame(self.s.row(key, rs))
            heights.append(top - bottom)
            return heights[-2:] == [heights[-1]] * 2
        return self.s.wait_rows(settled, 'the card %s did not close' % key)

    def assert_no_element_spans_two_cards(self, list_key, card_keys):
        """A click tool such as Homerow offers an anchor for each element and clicks at its centre. An element over
        several cards puts that centre on another card's header, so the anchor at the last card presses a different one."""
        rs = self.s.wait_rows(lambda rs: all(self.s.has(key, rs) for key in [list_key] + card_keys),
                              'the list %s does not show the cards %s' % (list_key, card_keys))
        list_row = self.s.row(list_key, rs)
        list_bottom, list_top = frame(list_row)
        cards = [frame(self.s.row(key, rs)) for key in card_keys]
        # The list's elements follow it in the depth-first dump; its page's NSHostingView (e27483b) comes before, with its frame.
        inside = rs[next(index for index, row in enumerate(rs) if row is list_row) + 1:]
        spanning = [row for row in inside if 'accessibilityFrame' in row
                    and list_bottom <= frame(row)[0] and frame(row)[1] <= list_top
                    and sum(frame(row)[0] <= bottom and top <= frame(row)[1] for bottom, top in cards) > 1]
        self.assertEqual(spanning, [], 'elements in %s cover more than one card' % list_key)

    def test_sidebar_panes_true_shows_pane_rows_whatever_the_view_menu_says(self):
        rs = self.s.wait_rows(lambda rs: self.s.has('topic-layout-open', rs), 'no row for the open Topic')
        if not self.s.row('topic-layout-open', rs).get('accessibilityValue', '').startswith('expanded'):
            self.s.act('press', 'topic-layout-open')
        pane_rows = ['pane-' + pane for pane in self.panes]
        self.s.wait_rows(lambda rs: not any(self.s.has(key, rs) for key in pane_rows),
                         'Pane rows show with the default Config and Show Panes off')
        self.addCleanup(lambda: (self.write_config(''),
                                 self.s.wait_rows(lambda rs: not any(self.s.has(key, rs) for key in pane_rows),
                                                  'Pane rows stay without sidebar.panes')))
        self.write_config('sidebar:\n  panes: true\n')
        self.s.wait_rows(lambda rs: all(self.s.has(key, rs) for key in pane_rows), 'sidebar.panes: true shows no Pane rows')
        self.s.driver('press', 'Show Panes')
        rs = self.s.rows()
        self.assertTrue(all(self.s.has(key, rs) for key in pane_rows), 'Show Panes hides the Pane rows that the Config shows')

    def test_sidebar_agents_false_removes_the_agents_section(self):
        self.s.wait_rows(lambda rs: self.s.has('agents-header', rs), 'the Agents section does not show with the default Config')
        self.addCleanup(lambda: (self.write_config(''),
                                 self.s.wait_rows(lambda rs: self.s.has('agents-header', rs),
                                                  'the Agents section did not return without sidebar.agents')))
        self.write_config('sidebar:\n  agents: false\n')
        self.s.wait_rows(lambda rs: not self.s.has('agents-header', rs), 'sidebar.agents: false keeps the Agents section')
        self.s.driver('press', 'Show Agents')
        rs = self.s.rows()
        self.assertFalse(self.s.has('agents-header', rs), 'Show Agents brings back the section that the Config removed')
