"""Topics in the Sidebar: moving a Window to a Topic, Topic and Session cards, and the Settled group.

The Topic and Session card headers in UI/SidebarView.swift give "Pin", "Go to Topic" and "Go to Session"
as accessibility actions, so the checks reach them without the header's context menu.

The fixture and the helpers that several suites use are in scripts/verify/topics_sidebar.py.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.topics_cards_sidebar
"""

import contextlib
import json
import sys
import time
import unittest

from scripts.verify.sandbox import REPO, frame, wait, e2e
from scripts.verify.topics_sidebar import REFRESH_LIMIT, SHELL, TopicsSidebar, remembered_session

COLOUR_PROBE = REPO/'scripts/verify/fixtures/colour_probe.py'

AGENT_WINDOW = ('#{session_name}|#{@muxify_topic}|#{window_id}|#{pane_id}|#{pane_pid}|#{pane_current_command}|'
                '#{@muxify_agent}|#{@muxify_agent_status}|#{@muxify_agent_conversation}|#{@muxify_tabs}|'
                '#{@muxify_active_tab}|#{@muxify_browser}')
AGENT_WINDOW_FIELDS = ['session', 'topic', 'window', 'pane', 'pane_pid', 'command', 'agent', 'status', 'conversation',
                       'tabs', 'active_tab', 'browser']


def is_light(colour):
    """Whether tmux takes the `rgb:rrrr/gggg/bbbb` background for a light colour scheme."""
    red, green, blue = (int(part[:2], 16) for part in colour[len('rgb:'):].split('/'))
    return 0.2126 * red + 0.7152 * green + 0.0722 * blue > 127


@contextlib.contextmanager
def journey_step(name):
    """Names the step of a journey in its failure. The journey stops at that step, because each later step starts
    from the state that this step makes."""
    try:
        yield
    except AssertionError as error:
        raise AssertionError('%s: %s' % (name, error)) from error


class TopicsCardsSidebar(TopicsSidebar):
    def setUp(self):
        super().setUp()

    def wait_selected(self, window):
        """Waits until the app selects the Window. tmux moves the client at once, but the app follows it only at its
        next read, and until then it still keeps the last Window of the Topic that it shows."""
        key = 'topic-window-' + window
        def selected():
            rs = self.s.rows()
            if not self.s.has(key, rs):
                rs = self.s.driver('dump', key, reveal=True)['rows']
            return self.s.row(key, rs).get('accessibilityValue') == 'selected'
        wait(selected, 'the app did not select ' + window, seconds=10)

    def client_windows(self):
        return self.s.tmux('list-clients', '-F', '#{window_id}').split()

    def test_a_new_topic_goes_directly_above_the_bench_line_under_a_board_session_with_no_mark(self):
        self.bench_below_the_line()
        self.write_topic('insert-pin', 'Pinned', order=0, pinned=True)
        self.write_topic('insert-existing', 'Existing', order=0)
        sid = self.new_session('insert-session', self.beta)
        # As an older Muxify kept it on the list; the app imports it as a Board Session, and the Session then points at it.
        self.s.tmux('set-option', '-t', sid, '@muxify_lock', '2')
        board_session_id = wait(lambda: self.s.tmux('show-options', '-qv', '-t', sid, '@muxify_session_id'),
                                'the Board Session was not imported')
        self.addCleanup(self.store.remove_board_session, board_session_id)
        board_session = 'board-session-' + board_session_id
        self.find(board_session)
        key = 'topic-' + self.create_topic('Inserted above the line')['id']
        expected = ['topic-insert-pin', 'topic-insert-existing', board_session, key, 'topics-bench-line']
        def shown(rs):
            return [row for row in self.s.ids(rs) if row in expected]
        self.s.wait_rows(lambda rs: shown(rs) == expected and 'Guest' not in self.s.row(key, rs).get('accessibilityValue', ''),
                         lambda: 'the new Topic is not directly above the Bench line under the Board Session: %s' % shown(self.s.rows()))

    @e2e('journey:topic-life')
    def test_a_topic_lives_from_new_topic_to_forget(self):
        """One user path through the life of a Topic. Each step asserts what the Sidebar shows, what tmux holds and what
        the Topic record holds, and the next step starts from that state."""
        s = self.s
        tabs = ['data:text/html,journey-one', 'data:text/html,journey-two']
        # Reopen reaches each Pane by its place, not its index, so a pane-base-index the user changed must not matter.
        s.tmux('set-option', '-g', 'pane-base-index', '1')
        self.addCleanup(s.tmux, 'set-option', '-gu', 'pane-base-index')

        with journey_step('New Topic, add a Session'):
            record = self.create_topic('Topic life journey')
            topic = record['id']
            card, name = 'topic-' + topic, 'alpha/' + record['slug']
            self.open_add_session()
            self.pick_project(self.alpha, worktree=False)
            s.act('press', 'palette-accept')
            s.wait_rows(lambda rs: not s.has('palette-accept', rs), 'Add a Session did not close', seconds=15)
            self.wait_session(name)
            sid = s.tmux('display-message', '-p', '-t', '=' + name + ':', '#{session_id}')
            self.addCleanup(self.end_session, sid)
            self.assertEqual(s.tmux('show-options', '-qv', '-t', sid, '@muxify_topic'), topic)
            wait(lambda: self.records()[topic].get('sessions'), 'the Topic record remembers no Session', seconds=15)

        with journey_step('the Topic grows Panes and a program'):
            edit = s.tmux('display-message', '-p', '-t', sid + ':', '#{window_id}')
            s.tmux('rename-window', '-t', edit, 'edit')
            # Each split goes right after the first Pane, which stays active: shell, sleep, shell.
            s.tmux('split-window', '-d', '-t', edit, '-c', str(self.alpha), SHELL)
            s.tmux('split-window', '-d', '-t', edit, '-c', str(self.alpha), 'sleep 6061')

        with journey_step('move a Window with its Agent and Tabs into the Topic'):
            source, window, pane, _ = s.tmux(
                'new-session', '-d', '-P', '-F', '#{session_id} #{window_id} #{pane_id} #{pane_pid}', '-s', 'journey-src',
                '-c', str(self.beta), '-n', 'agent', 'sleep 600').split()
            self.addCleanup(self.end_session, source)
            # A second Window keeps the source Session alive after the move.
            s.tmux('new-window', '-d', '-t', source + ':', '-n', 'spare', '-c', str(self.beta), SHELL)
            s.tmux('set-option', '-p', '-t', pane, '@muxify_agent', 'claude')
            s.tmux('set-option', '-p', '-t', pane, '@muxify_agent_status', 'working')
            s.tmux('set-option', '-p', '-t', pane, '@muxify_agent_conversation', 'verify-conversation')
            for key, value in [('@muxify_tabs', ' '.join(tabs)), ('@muxify_active_tab', '1'), ('@muxify_browser', 'on')]:
                s.tmux('set-option', '-w', '-t', window, key, value)
            before = s.tmux('display-message', '-p', '-t', window, AGENT_WINDOW).split('|')
            self.select_window(source + ':spare')
            self.expand('no-topic-session-' + source)
            s.wait_rows(lambda rs: s.has('topic-window-' + window, rs), 'the Agent Window row is not visible')
            # SidebarView gives the Window row the context menu's moves as accessibility actions
            # (topicMembershipActions), because the menu itself takes the mouse and the keyboard.
            s.act('action', 'topic-window-' + window, 'Move Window to Topic…')
            s.wait_rows(lambda rs: s.has('palette-row-' + card, rs), 'Move did not show the Topic')
            # The Topic has one Session, so the move skips the destination step and lands in that Session (ADR 0047).
            s.act('press', 'palette-row-' + card)
            wait(lambda: s.tmux('display-message', '-p', '-t', window, '#{session_name}') == name,
                 'the Window did not move to ' + name, seconds=10)
            self.select_window(window)
            rs = self.open_card(card)
            self.assertTrue(s.has('settle-' + card, rs), 'the open card has no Settle: ' + self.describe(card, rs))
            self.expand(card)
            rs = s.wait_rows(lambda rs: self.card_of('topic-window-' + window, rs) == card and s.has('agent-' + pane, rs),
                             'the moved Window row is not under its Topic, or its Agent row is missing')
            agent_rows = [r for r in rs if r.get('accessibilityIdentifier') == 'agent-' + pane]
            self.assertTrue(any(r.get('accessibilityHelp') == 'Claude Code — working' for r in agent_rows),
                            'Agent rows %s' % json.dumps(agent_rows, ensure_ascii=False))
            # The Sidebar shows the moved Window only after the app read tmux again, so options it lost would show now.
            after = s.tmux('display-message', '-p', '-t', window, AGENT_WINDOW).split('|')
            changes = {field: (b, a) for field, b, a in zip(AGENT_WINDOW_FIELDS, before, after) if b != a}
            self.assertEqual((after[0], after[1]), (name, topic), 'moved Window: %s' % changes)
            self.assertEqual(set(changes), {'session', 'topic'}, 'the moved Window changed more than its Session and Topic')

        with journey_step('a second Session and a Dormant Topic after this one'):
            kept = self.new_session('beta/' + record['slug'], self.beta, topic=topic)
            agent = dict(directory=str(self.alpha), name='agent', agent='claude', agent_conversation='conversation-1',
                         browser_tabs=['https://example.com/a'], browser_open=True)
            # The new Topic is the last card In Play, so Settle opens the first card: this Dormant Topic.
            self.write_topic('journey-next', 'Journey next', order=-2000, sessions=[
                remembered_session(self.alpha, 'journey-next', windows=[dict(directory=str(self.alpha), name='edit'), agent]),
                remembered_session(self.beta, 'journey-next', windows=[dict(directory=str(self.beta), name='logs')])])
            rs = self.find('topic-journey-next')
            self.assertTrue(s.has('settle-topic-journey-next', rs),
                            'the Dormant card has no Settle: ' + self.describe('topic-journey-next', rs))

            def remembered():
                windows = (self.records()[topic].get('sessions') or [{}])[0].get('windows', [])
                panes = windows[0].get('panes', []) if windows else []
                return (len(windows) == 2 and len(panes) == 3 and any(p.get('command') == 'sleep 6061' for p in panes)
                        and windows[1].get('browser_tabs') == tabs)
            wait(remembered, 'the Topic did not remember its Windows, Panes and Tabs: %s' % self.records()[topic], seconds=15)

        with journey_step('Settle on the closed card, then Cancel'):
            s.show(edit)
            rs = self.find(card)
            if self.expanded(card, rs):
                # A press on the header of the Active Topic closes its card.
                s.act('press', card)
            rs = s.wait_rows(lambda rs: s.row(card, rs).get('accessibilityValue', '').startswith('collapsed')
                             and s.has('settle-' + card, rs), 'the closed card has no Settle')
            s.act('press', 'settle-' + card)
            s.wait_rows(lambda rs: s.has('palette-cancel', rs), 'Settle did not open the Settle palette')
            s.act('press', 'palette-cancel')
            rs = s.wait_rows(lambda rs: not s.has('palette-cancel', rs), 'the Settle palette did not close')
            self.assertTrue(s.row(card, rs).get('accessibilityValue', '').startswith('collapsed'),
                            'Settle opened the card: ' + self.describe(card, rs))
            self.assertIsNone(self.records()[topic].get('settled_at'), 'Cancel settled the Topic')

        with journey_step('Settle kills one Session, keeps the other, and opens the next Topic'):
            s.act('press', 'settle-' + card)
            rs = s.wait_rows(lambda rs: s.has('palette-row-session-' + sid, rs) and s.has('palette-row-session-' + kept, rs),
                             'the Settle palette does not list both Sessions')
            for session in [sid, kept]:
                self.assertIn('Kill', s.row('palette-row-session-' + session, rs).get('accessibilityLabel', ''),
                              'Settle does not preset the Session to Kill: ' + self.describe('palette-row-session-' + session, rs))
            def agents(rs):
                return [r for r in rs if r.get('accessibilityIdentifier', '').startswith('palette-row-agent-')]
            rs = s.wait_rows(lambda rs: agents(rs), 'Settle does not list the working Agent it would stop')
            self.assertEqual(len(agents(rs)), 1, 'Settle lists more than the one working Agent: %s' % agents(rs))
            self.assertIn('will stop', str(agents(rs)[0]), 'the Agent row does not say that Kill stops it: %s' % agents(rs)[0])
            self.assertIn('Agent working', s.row('palette-row-session-' + sid, rs).get('accessibilityLabel', ''))
            self.choose_keep(sid)
            s.wait_rows(lambda rs: not agents(rs), 'the Agent row stayed after its Session turned to Keep')
            # A second press turns the Session back to Kill, so Reopen has its Windows to bring back.
            s.act('press', 'palette-row-session-' + sid)
            s.wait_rows(lambda rs: agents(rs) and 'Kill' in s.row('palette-row-session-' + sid, rs).get('accessibilityLabel', ''),
                        'the Session did not turn back to Kill with its Agent row')
            self.choose_keep(kept)
            note = s.wait_rows(lambda rs: s.has('palette-note', rs), 'Settle did not show the Next Topic')
            note = s.row('palette-note', note)
            self.assertIn('Then opens: Journey next', note.get('accessibilityLabel', '') + note.get('accessibilityValue', ''))
            s.act('press', 'palette-accept')
            wait(lambda: self.records()[topic].get('settled_at'), 'Settle did not save the settle date')
            wait(lambda: s.tmux_ok('has-session', '-t', sid).returncode != 0, 'Settle did not kill the Session it was told to')
            def kept_without_topic():
                options = s.tmux_ok('show-options', '-t', kept)
                return options.returncode == 0 and '@muxify_topic' not in options.stdout
            wait(kept_without_topic, 'the kept Session is gone or still has the Topic')
            # Keep removes the membership and gives the Session its base name back (ADR 0047).
            wait(lambda: s.tmux('display-message', '-p', '-t', kept + ':', '#{session_name}') == 'beta',
                 'Keep did not restore the base name of the kept Session')

        with journey_step('the next Topic is Dormant: its Reopen choice, then Start Fresh'):
            rs = s.wait_rows(lambda rs: s.has('reopen-choice-start-fresh', rs), 'the next Topic did not show the Reopen choice')
            reopen = self.describe('reopen-session-alpha', rs)
            for text in ['edit', 'agent', '1 Tab', 'resumes Claude Code']:
                self.assertIn(text, reopen, 'the Reopen column does not say ' + text)
            self.assertIn('logs', self.describe('reopen-session-beta', rs), 'the Reopen column misses the second Session Path')
            fresh = self.describe('start-fresh-session-alpha', rs)
            self.assertIn('shell', fresh, 'the Start Fresh column does not list its shell Window')
            for text in ['edit', 'Tab', 'resumes']:
                self.assertNotIn(text, fresh, 'the Start Fresh column says ' + text)
            self.assertTrue(s.has('start-fresh-session-beta', rs), 'the Start Fresh column misses the second Session Path')
            fresh_names = ['alpha/journey-next', 'beta/journey-next']
            for fresh_name in fresh_names:
                self.assertNotEqual(s.tmux_ok('has-session', '-t', '=' + fresh_name).returncode, 0, 'showing the choice created ' + fresh_name)
            s.act('press', 'reopen-choice-start-fresh')
            for fresh_name in fresh_names:
                self.wait_session(fresh_name)
                self.addCleanup(self.end_session, s.tmux('display-message', '-p', '-t', '=' + fresh_name + ':', '#{session_id}'))
                self.assertEqual(s.tmux('list-windows', '-t', '=' + fresh_name + ':', '-F', '#{window_name}').split(), ['shell'],
                                 'Start Fresh made other Windows in ' + fresh_name)
            self.assertEqual(s.tmux('show-options', '-wqv', '-t', '=alpha/journey-next:', '@muxify_tabs'), '',
                             'Start Fresh brought a Tab back')
            s.wait_rows(lambda rs: not s.has('reopen-choice-start-fresh', rs), 'the Reopen choice stays after Start Fresh')

        with journey_step('the Settled group lists the Topic with its remembered Windows'):
            self.expand('settled-topics')
            s.wait_rows(lambda rs: self.grouped(card, 'settled-topics', rs),
                        lambda: 'the Topic is not in the Settled group; Topic rows %s' % self.topic_rows(s.rows()))
            self.expand(card)
            key = 'remembered-window-%s-0-0' % topic
            rs = s.wait_rows(lambda rs: s.has(key, rs), 'the Settled Topic does not list its remembered Window')
            self.assertIn('edit', json.dumps(s.row(key, rs)), 'remembered Window row %s' % json.dumps(s.row(key, rs)))
            self.assertNotEqual(s.tmux_ok('has-session', '-t', '=' + name).returncode, 0, 'a remembered row made a live Session')

        with journey_step('Reopen brings back its Windows, Panes and Tabs'):
            s.act('press', 'reopen-' + card)
            self.wait_session(name)
            sid = s.tmux('display-message', '-p', '-t', '=' + name + ':', '#{session_id}')
            self.addCleanup(self.end_session, sid)
            # The Empty Topic page offers the Reopen choice only until the app reads the new Session, so the check
            # waits until the App Window shows it.
            s.wait_shown('=' + name + ':')
            self.assertFalse(s.has('reopen-choice-reopen'), 'the Reopen link showed the Reopen choice')
            s.wait_rows(lambda rs: s.has(card, rs) and not self.grouped(card, 'settled-topics', rs),
                        lambda: 'Reopen did not return the Topic to the Board; Topic rows %s' % self.topic_rows(s.rows()))
            self.assertIsNone(self.records()[topic].get('settled_at'), 'Reopen kept the settle date in the record')
            wait(lambda: (lambda w: w if w == ['edit', 'agent'] else None)(
                s.tmux('list-windows', '-t', sid, '-F', '#{window_name}').split()), 'Reopen did not create the remembered Windows')
            edit, agent_window = s.tmux('list-windows', '-t', sid, '-F', '#{window_id}').split()
            panes = lambda: [line.split() for line in s.tmux('list-panes', '-t', edit, '-F',
                                                             '#{pane_id} #{pane_active} #{pane_current_command}').splitlines()]
            wait(lambda: len(panes()) == 3, 'Reopen did not make three Panes: %s' % panes())
            typed = lambda: [p[0] for p in panes() if 'sleep 6061' in s.tmux('capture-pane', '-p', '-t', p[0])]
            wait(lambda: len(typed()) == 1, 'Reopen did not type the program in one Pane')
            # absence: Reopen does not start the program it only typed.
            time.sleep(REFRESH_LIMIT)
            now = panes()
            self.assertEqual(typed(), [now[1][0]], 'Reopen typed the program in the wrong Pane: %s' % now)
            self.assertEqual([p[1] for p in now], ['1', '0', '0'], 'the remembered active Pane is not active: %s' % now)
            self.assertNotIn('sleep', [p[2] for p in now], 'Reopen ran the program it should only type')

            s.show(agent_window)
            s.wait_rows(lambda rs: len([k for k in s.ids(rs) if k.startswith('browser-tab-title-')]) == len(tabs),
                        'Reopen did not show the remembered Tabs')
            s.press_menu_item('Focus Terminal')
            # absence: the Browser does not write other Tabs back onto the Window.
            time.sleep(REFRESH_LIMIT)
            self.assertEqual(s.tmux('show-options', '-wqv', '-t', agent_window, '@muxify_tabs').split(), tabs)
            self.assertEqual(s.tmux('show-options', '-wqv', '-t', agent_window, '@muxify_active_tab'), '1')
            self.assertEqual(s.tmux('show-options', '-wqv', '-t', agent_window, '@muxify_browser'), 'on')
            s.tmux('rename-window', '-t', agent_window, 'agent-saved')
            def saved():
                remembered_windows = [w for session in self.records().get(topic, {}).get('sessions') or []
                                      for w in session.get('windows', [])]
                return next((w for w in remembered_windows if w.get('name') == 'agent-saved'), None)
            record = wait(saved, lambda: 'the Topic record did not save the reopened Window: %s; tmux has %s' % (
                self.records().get(topic), s.tmux('list-windows', '-a', '-F', '#{session_name} #{window_name} #{@muxify_topic}')))
            self.assertEqual(record.get('browser_tabs'), tabs, record)
            self.assertEqual(record.get('browser_active_tab'), 1, record)
            self.assertTrue(record.get('browser_open'), record)

        with journey_step('Forget kills the Session and removes the record'):
            self.find(card)
            # The Topic card gives Forget as an accessibility action to avoid opening a context menu.
            s.act('action', card, 'Forget Topic…')
            rs = s.wait_rows(lambda rows: s.has('palette-accept', rows) and s.has('palette-row-session-' + sid, rows),
                             'the Forget palette did not load its Sessions')
            self.assertIn('Forget', self.describe('palette-breadcrumb', rs))
            self.assertIn('Kill', s.row('palette-row-session-' + sid, rs).get('accessibilityLabel', ''),
                          'Forget does not preset the live Session to Kill: ' + self.describe('palette-row-session-' + sid, rs))
            self.assertTrue(s.tmux('display-message', '-p', '#{socket_path}').startswith(str(s.root) + '/'))
            s.act('press', 'palette-accept')
            wait(lambda: topic not in self.records(), 'Forget kept the Topic record')
            wait(lambda: s.tmux_ok('has-session', '-t', sid).returncode != 0, 'Forget did not kill the Session')
            s.wait_rows(lambda rows: not s.has(card, rows), 'Forget kept the Topic card')

    def card_of(self, key, rs):
        """The card whose header is the nearest above the row on screen, nil without the row. The dump lists an open card's
        header after its rows, because the header draws above them to stay at the top of the list."""
        if not self.s.has(key, rs):
            return None
        row_top = frame(self.s.row(key, rs))[1]
        cards = [card for card in self.topic_rows(rs) + ['no-topic-session-' + sid for sid in self.no_topic_cards(rs)]
                 if frame(self.s.row(card, rs))[1] >= row_top]
        return min(cards, key=lambda card: frame(self.s.row(card, rs))[1] - row_top, default=None)

    def windows(self, sid, count):
        """Adds Windows to the Session, without making them active, until it has count; returns their ids in order."""
        for _ in range(count - 1):
            self.s.tmux('new-window', '-d', '-t', sid + ':', '-c', str(self.beta), SHELL)
        return self.s.tmux('list-windows', '-t', sid, '-F', '#{window_id}').split()

    def test_pressing_the_header_closes_the_card_of_the_active_topic(self):
        s = self.s
        self.write_topic('card-close', 'Card close')
        sid = self.new_session('card-close', self.beta, topic='card-close')
        window = s.tmux('display-message', '-p', '-t', sid + ':', '#{window_id}')
        self.select_window(window)
        self.wait_selected(window)
        self.expand('topic-card-close')
        s.wait_rows(lambda rs: s.has('topic-window-' + window, rs), 'the open card does not list its Window')
        s.act('press', 'topic-card-close')
        rs = s.wait_rows(lambda rs: not s.has('topic-window-' + window, rs), 'the active Topic\'s card did not close')
        self.assertEqual(s.row('topic-card-close', rs).get('accessibilityValue'), 'collapsed', self.describe('topic-card-close', rs))

    def choose_keep(self, sid):
        """Turns the Session's row of the Settle or Forget palette from Kill, the preset for every live Session
        (ADR 0047), to Keep. A press toggles the row."""
        key = 'palette-row-session-' + sid
        self.s.act('press', key)
        self.s.wait_rows(lambda rs: 'Keep' in self.s.row(key, rs).get('accessibilityLabel', ''),
                         'the Session row did not turn to Keep: ' + self.describe(key, self.s.rows()))

    def test_the_footer_line_beside_settle_has_the_topics_menu(self):
        """SidebarCard in UI/SidebarCard.swift puts the card's context menu on the whole card, not only on its header,
        and gives the card, `card-<header id>`, that menu's items as accessibility actions. So the check reaches the
        menu of the footer line beside Settle without opening it: the card's frame covers that line, and its action works."""
        s = self.s
        topic = 'card-area'
        self.write_topic(topic, 'Card area')
        sid = self.new_session(topic, self.beta, topic=topic)
        window = s.tmux('display-message', '-p', '-t', sid + ':', '#{window_id}')
        self.open_card('topic-' + topic)
        keys = ['card-topic-' + topic, 'settle-topic-' + topic, 'topic-window-' + window]
        # The rows show as the card starts to open, and the card grows to its footer line in its glide. So the frames
        # count once two dumps in a row have them in one place.
        frames = []
        def at_rest(rs):
            frames.append([s.row(key, rs).get('accessibilityFrame') for key in keys] if all(s.has(key, rs) for key in keys) else None)
            return len(frames) >= 2 and frames[-1] is not None and frames[-1] == frames[-2]
        rs = s.wait_rows(at_rest, lambda: 'the open card misses one of %s, or does not come to rest: %s' % (keys, frames[-3:]))
        card, settle, row = (frame(s.row(key, rs)) for key in keys)
        # frame() is (bottom, top), a larger value higher on screen.
        self.assertLessEqual(settle[1], row[0] + 1, 'Settle %s is not on the footer line below the row %s' % (settle, row))
        self.assertLessEqual(card[0], settle[0], 'the card %s does not cover the footer line with Settle %s' % (card, settle))
        s.act('action', 'card-topic-' + topic, 'Pin')
        wait(lambda: self.records().get(topic, {}).get('pinned') is True, 'Pin of the card\'s menu did not pin the Topic')

    def test_a_topic_note_shows_on_its_own_line_on_open_and_closed_cards_and_not_in_the_summary(self):
        s = self.s
        topic, key = 'card-note', 'topic-card-note'
        self.write_topic(topic, 'Card note')
        sid = self.new_session('card-note', self.beta, topic=topic)
        window = s.tmux('display-message', '-p', '-t', sid + ':', '#{window_id}')
        self.find(key)
        s.act('action', key, 'Set Topic Note…')
        s.wait_rows(lambda rs: s.has('palette-search', rs), 'Set Topic Note did not open')
        s.act('focus', 'palette-search')
        s.act('set', 'palette-search', 'Repro with seed 4411')
        s.act('press', 'palette-accept')
        wait(lambda: self.records()[topic].get('note') == 'Repro with seed 4411', 'Set Topic Note did not save the Note')
        rs = s.wait_rows(lambda rs: 'Note: Repro with seed 4411' in s.row(key, rs).get('accessibilityValue', ''),
                         'the card does not have the Note')
        self.assertFalse(self.expanded(key, rs), self.describe(key, rs))
        self.assertNotIn('Repro with seed 4411', s.row(key, rs).get('accessibilityHelp', ''),
                         'the Summary of the closed card shows the Note a second time: %r' % s.row(key, rs).get('accessibilityHelp'))

        self.select_window(window)
        s.wait_shown(window)
        rs = self.open_card(key)
        self.assertIn('Note: Repro with seed 4411', s.row(key, rs).get('accessibilityValue', ''), self.describe(key, rs))

        s.act('action', key, 'Clear Topic Note')
        wait(lambda: 'note' not in self.records()[topic], 'Clear Topic Note did not clear the Note')
        s.wait_rows(lambda rs: 'Note:' not in s.row(key, rs).get('accessibilityValue', ''), 'the card still has the Note')

    def test_a_card_lists_five_rows_and_n_more_lists_the_rest(self):
        s = self.s
        self.write_topic('card-more', 'Card more')
        sid = self.new_session('card-more', self.beta, topic='card-more')
        windows = self.windows(sid, 7)
        self.select_window(windows[0])
        self.s.wait_shown(windows[0])
        self.open_card('topic-card-more')
        rs = s.wait_rows(lambda rs: s.has('topic-window-' + windows[4], rs) and s.has('topic-card-more-more', rs),
                         'the card does not list five rows with N more under them')
        self.assertEqual([w for w in windows if s.has('topic-window-' + w, rs)], windows[:5], 'the card lists other rows than the first five')
        self.assertIn('2 more', s.row('topic-card-more-more', rs).get('accessibilityLabel', ''), self.describe('topic-card-more-more', rs))
        s.act('press', 'topic-card-more-more')
        rs = s.wait_rows(lambda rs: all(s.has('topic-window-' + w, rs) for w in windows), 'N more did not list the hidden rows')
        self.assertFalse(s.has('topic-card-more-more', rs), 'N more stays after every row shows')

    def test_go_to_session_on_a_session_card_goes_to_the_sessions_active_window(self):
        s = self.s
        self.addCleanup(self.s.show_sidebar_mode, 'board')
        sid = self.new_session('card-session', self.beta)
        first, second = self.windows(sid, 2)
        s.tmux('select-window', '-t', second)
        base = s.tmux('display-message', '-p', '-t', 'base:', '#{window_id}')
        self.select_window(base)
        wait(lambda: base in self.client_windows(), 'the client did not move to ' + base, seconds=10)
        self.s.show_sidebar_mode('sessions')
        self.find('session-' + sid)
        s.act('action', 'session-' + sid, 'Go to Session')
        wait(lambda: second in self.client_windows(),
             'Go to Session did not go to its active Window %s: client on %s' % (second, self.client_windows()),
             seconds=10)

    @e2e('seam:tmux-client')
    def test_the_app_moves_the_terminals_client_and_follows_tmux_when_tmux_moves_it(self):
        """One row for each way the app moves the Terminal's Client, and for each way tmux moves it. Each row makes its
        own Sessions and puts the Client on the Window it starts from. The cleanups after each row kill those Sessions,
        which moves the Client back to base, so no row depends on another row or check."""
        for row in [self.a_click_on_a_header_window_switches_to_it_and_the_header_follows_tmux,
                    self.a_press_on_a_pane_row_makes_that_pane_active,
                    self.a_press_on_another_topics_card_header_goes_to_its_window_and_opens_the_card,
                    self.a_click_on_another_session_card_goes_to_its_active_window,
                    self.a_switch_that_muxify_starts_answers_with_muxifys_colours,
                    self.after_the_shown_window_closes_the_app_stays_on_the_window_tmux_chose]:
            with self.subTest(row.__name__):
                try:
                    row()
                finally:
                    self.doCleanups()

    def terminal_window(self):
        """The Window of the Terminal's Client; the app's control Clients are not it."""
        listed = self.s.tmux('list-clients', '-F', '#{client_control_mode}|#{window_id}')
        return next((line.split('|')[1] for line in listed.splitlines() if line.startswith('0|')), None)

    def a_click_on_a_header_window_switches_to_it_and_the_header_follows_tmux(self):
        s = self.s
        sid = self.new_session('client-header', self.beta)
        first, second = self.windows(sid, 2)
        s.show(first)
        s.wait_rows(lambda rs: s.has('header-window-' + second, rs), 'the header does not list the second Window')
        s.act('click', 'header-window-' + second)
        wait(lambda: self.terminal_window() == second,
             lambda: 'a click on the header Window did not move the Client to %s: it is on %s' % (second, self.terminal_window()))
        s.wait_rows(lambda rs: s.row('header-window-' + second, rs).get('accessibilityValue') == 'selected',
                    'the header does not select the clicked Window')
        self.select_window(first)
        s.wait_rows(lambda rs: s.row('header-window-' + first, rs).get('accessibilityValue') == 'selected',
                    'the header did not follow tmux to the first Window')

    def show_panes(self, shown, probe):
        """Sets View > Show Panes. probe is a Pane row that shows only while it is on."""
        if self.s.has(probe) != shown:
            self.s.press_menu_item('Show Panes')
        self.s.wait_rows(lambda rs: self.s.has(probe, rs) == shown,
                         'Show Panes is not %s: no change to %s' % ('on' if shown else 'off', probe))

    def a_press_on_a_pane_row_makes_that_pane_active(self):
        s = self.s
        self.write_topic('client-pane', 'Client pane')
        sid = self.new_session('client-pane', self.beta, topic='client-pane')
        window, first = s.tmux('display-message', '-p', '-t', sid + ':', '#{window_id} #{pane_id}').split()
        second = s.tmux('split-window', '-t', window, '-P', '-F', '#{pane_id}', '-c', str(self.beta), SHELL)
        active = lambda pane: s.tmux('display-message', '-p', '-t', pane, '#{pane_active}') == '1'
        s.show(window)
        self.addCleanup(self.show_panes, False, 'pane-' + first)
        self.show_panes(True, 'pane-' + first)
        self.assertTrue(active(second), 'fixture: the new split is not the active Pane')
        s.act('press', 'pane-' + first)
        wait(lambda: active(first), 'a press on pane-%s did not make it the active Pane' % first)
        s.wait_rows(lambda rs: s.row('pane-' + first, rs).get('accessibilityValue') == 'active',
                    'the Pane row does not follow the active Pane')

    def a_press_on_another_topics_card_header_goes_to_its_window_and_opens_the_card(self):
        s = self.s
        self.write_topic('client-card', 'Client card')
        sid = self.new_session('client-card', self.beta, topic='client-card')
        window = s.tmux('display-message', '-p', '-t', sid + ':', '#{window_id}')
        s.show(s.tmux('display-message', '-p', '-t', 'base:', '#{window_id}'))
        self.find('topic-client-card', 'the Topic has no card')
        s.act('press', 'topic-client-card')
        wait(lambda: self.terminal_window() == window,
             lambda: 'a press on the card header did not move the Client to %s: it is on %s' % (window, self.terminal_window()))
        s.wait_shown(window)
        rs = s.wait_rows(lambda rs: s.has('topic-window-' + window, rs), 'a press on the header did not open the card')
        self.assertTrue(self.expanded('topic-client-card', rs), self.describe('topic-client-card', rs))

    def a_click_on_another_session_card_goes_to_its_active_window(self):
        s = self.s
        self.addCleanup(s.show_sidebar_mode, 'board')
        sid = self.new_session('client-session', self.beta)
        _, second = self.windows(sid, 2)
        s.tmux('select-window', '-t', second)
        s.show(s.tmux('display-message', '-p', '-t', 'base:', '#{window_id}'))
        s.show_sidebar_mode('sessions')
        self.find('session-' + sid)
        s.act('click', 'session-' + sid)
        wait(lambda: self.terminal_window() == second,
             lambda: 'a click on the Session card did not move the Client to its active Window %s: it is on %s'
             % (second, self.terminal_window()))

    def probe_session(self, name):
        """A Session whose Pane runs fixtures/colour_probe.py; returns its log, one line per notice and per answer."""
        log = self.s.root/(name + '.log')
        log.touch()
        sid = self.s.tmux('new-session', '-d', '-P', '-F', '#{session_id}', '-s', name, '-x', '80', '-y', '24',
                          '%s %s %s' % (sys.executable, COLOUR_PROBE, log))
        self.addCleanup(self.end_session, sid)
        return log

    def a_switch_that_muxify_starts_answers_with_muxifys_colours(self):
        """ADR 0095. tmux 3.8 tells a program with mode 2031 of the new colour scheme at the switch, and the program
        asks at once, as Claude Code does. Muxify runs its switch on the Listener after its Colour Report, so the answer
        at the notice is Muxify's. Another screen in the probe's Session reports a colour of the other kind first, so
        the switch changes the colour scheme and sends a notice."""
        s = self.s
        lines = lambda log: log.read_text().splitlines()
        answers = lambda log: [line.split()[1] for line in lines(log) if line.startswith('answer ')]
        window = lambda session: s.tmux('display-message', '-p', '-t', session + ':', '#{window_id}')
        # tmux answers black for a Pane that no screen reported, and Muxify's default themes are never black.
        shown = self.probe_session('client-colour-shown')
        s.show(window('client-colour-shown'))
        def settled():
            got = answers(shown)[-3:]
            return got[-1] if len(got) == 3 and len(set(got)) == 1 and got[-1] != 'rgb:0000/0000/0000' else None
        muxify = wait(settled, lambda: 'the shown Session answered no settled colour: %s' % lines(shown)[-5:])

        log = self.probe_session('client-colour-switch')
        screen = s.tmux_control('client-colour-switch')
        self.addCleanup(screen.terminate)
        wait(lambda: answers(log), 'the probe did not start')
        other = 'rgb:0000/0000/0000' if is_light(muxify) else 'rgb:ffff/ffff/ffff'
        pane = s.tmux('display-message', '-p', '-t', 'client-colour-switch:', '#{pane_id}')
        def report(colour):
            screen.stdin.write(('refresh-client -r "%s:\\033]11;%s\\033\\\\"\n' % (pane, colour)).encode())
            screen.stdin.flush()
        # tmux answers black, a dark colour scheme, for a Pane that no screen reported. With a light Muxify, the other
        # screen's black would then change nothing and send no notice. So the screen reports Muxify's colour first.
        report(muxify)
        wait(lambda: answers(log)[-1:] == [muxify], lambda: 'the probe did not get the screen\'s first colour: %s' % lines(log)[-5:])
        start = len(lines(log))
        report(other)
        wait(lambda: 'notice' in lines(log)[start:] and answers(log)[-1:] == [other],
             lambda: 'the probe was not told the other screen\'s colour scheme: %s' % lines(log)[-5:])
        before = len(lines(log))

        s.show(window('client-colour-switch'))

        def at_notice():
            after = lines(log)[before:]
            notice = after.index('notice') if 'notice' in after else None
            return next((line for line in after[notice:] if line.startswith('answer ')), None) if notice is not None else None
        answer = wait(at_notice, lambda: 'the switch sent the program no notice of Muxify\'s colour scheme: %s'
                      % lines(log)[before:][-5:])
        self.assertEqual(answer, 'answer ' + muxify, 'the program that asked at the switch\'s notice got other colours')
        wait(lambda: answers(log)[-1:] == [muxify],
             lambda: 'the switch that Muxify started did not keep Muxify\'s colours: %s' % lines(log)[before:][-5:])

    def after_the_shown_window_closes_the_app_stays_on_the_window_tmux_chose(self):
        s = self.s
        sid = self.new_session('client-close', self.beta)
        first, second, third = self.windows(sid, 3)
        # Shown in this order, tmux's last Window is the third, while the closed Window's earlier index neighbour is
        # the first: a Muxify that picks by index would move the Client away from tmux's choice.
        for window in (first, third, second):
            s.show(window)
        flags = s.tmux('list-windows', '-t', sid, '-F', '#{window_id} #{window_last_flag}')
        self.assertIn(third + ' 1', flags.splitlines(), 'tmux\'s last Window is not the third: %s' % flags)
        s.tmux('kill-window', '-t', second)
        wait(lambda: self.terminal_window() == third,
             lambda: 'tmux did not move the Client to %s: it is on %s' % (third, self.terminal_window()))
        s.wait_shown(third)
        seen = set()
        deadline = time.monotonic() + 3
        while time.monotonic() < deadline:
            seen.add(self.terminal_window())
            # absence: the app does not move the Client away from tmux's choice after the close.
            time.sleep(.1)
        self.assertEqual(seen, {third}, 'the Client left tmux\'s choice %s after the close' % third)
