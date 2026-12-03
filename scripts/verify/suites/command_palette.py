"""The Go to… Command Palette with its topics and sessions Sources, what ↩ and the row actions do on a
Topic, Settled, Session or Session Path row, and Move, which uses the palette's view.

The driver cannot type keys, so a check opens a palette from its View menu item, closes it with the
search field's Close accessibility action, uses its Back, Show Actions and Escape actions for ⌫, ⌘K and ⎋, and runs New Session and Paste Path through the row's
accessibility actions (UI/CommandPaletteView.swift), which call the same code as ⌘↩ and ⌃Y.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.command_palette
"""

import os
import subprocess
import time
import unittest

from scripts.verify.sandbox import Sandbox, frame, wait, e2e
from scripts.verify.topic_records import ALL_ABOVE, TopicRecords
from scripts.verify.topics_sidebar import remembered_session

# The app reads tmux once per second; a visit is recorded when it sees the client move.
REFRESH_LIMIT = 2.0
SHELL = '/bin/zsh -f'
LAUNCH_ARGS = ['-sidebarVisible', 'YES', '-sessionsVisible', 'YES']


class CommandPalette(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = s = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(s.teardown)
        cls.store = TopicRecords(s.root/'state/muxify')
        # alpha is a plain repository, beta a plain directory, gamma a bare repository with two checkouts inside its
        # folder.
        cls.alpha = s.root/'projects/alpha'
        cls.beta = s.root/'projects/beta'
        cls.gamma = s.root/'projects/gamma'
        for directory in [cls.alpha, cls.beta]:
            directory.mkdir(parents=True, exist_ok=True)
        git = ['/usr/bin/git', '-C', str(cls.alpha), '-c', 'user.name=Verifier', '-c', 'user.email=verifier@example.invalid',
               '-c', 'commit.gpgSign=false']
        subprocess.run(['/usr/bin/git', 'init', '-q', '-b', 'main', str(cls.alpha)], check=True)
        (cls.alpha/'README').write_text('alpha\n')
        subprocess.run(git + ['add', 'README'], check=True)
        subprocess.run(git + ['commit', '-q', '-m', 'init'], check=True)
        subprocess.run(['/usr/bin/git', 'clone', '-q', '--bare', str(cls.alpha), str(cls.gamma)], check=True)
        subprocess.run(['/usr/bin/git', '-C', str(cls.gamma), 'worktree', 'add', '-q', str(cls.gamma/'main'), 'main'], check=True)
        subprocess.run(['/usr/bin/git', '-C', str(cls.gamma), 'worktree', 'add', '-q', str(cls.gamma/'release'), '-b', 'release-line'],
                       check=True)
        (s.root/'config/muxify/config.yaml').write_text('sessions:\n  paths:\n    - path: ' + str(s.root/'projects') + '/*\n'
                                                       'command_palettes:\n'
                                                       '  - {name: Commands, keybinding: cmd+shift+p, sources: [commands]}\n'
                                                       '  - {name: Go to…, keybinding: cmd+p, sources: [topics, sessions]}\n')
        cls.base = s.tmux('new-session', '-d', '-P', '-F', '#{session_id}', '-s', 'base', '-c', str(cls.beta), SHELL)
        cls.base_window = s.tmux('display-message', '-p', '-t', cls.base + ':', '#{window_id}')
        s.launch(LAUNCH_ARGS)
        cls.store.set_bench_line(ALL_ABOVE)

    def setUp(self):
        self.close_palette()
        self.s.show_sidebar_mode('board')

    def new_session(self, name, directory, topic=None, command=SHELL):
        sid = self.s.tmux('new-session', '-d', '-P', '-F', '#{session_id}', '-s', name, '-c', str(directory), command)
        self.addCleanup(self.s.tmux_ok, 'kill-session', '-t', sid)
        self.addCleanup(self.s.show, self.base_window)
        if topic:
            self.s.tmux('set-option', '-t', sid, '@muxify_topic', topic)
        return sid

    def write_topic(self, topic_id, title, **fields):
        """A Topic record, written as a script writes one. Reopen names the Session after the title's slug, so a title
        such as "Sw dormant" for id sw-dormant keeps the Session name predictable."""
        self.store.put(dict(id=topic_id, title=title, slug=topic_id, **fields))

    def records(self):
        return self.store.records()

    def window_of(self, sid):
        return self.s.tmux('display-message', '-p', '-t', sid + ':', '#{window_id}')

    def client_sessions(self):
        return self.s.tmux('list-clients', '-F', '#{session_name}').split()

    def client_windows(self):
        return self.s.tmux('list-clients', '-F', '#{window_id}').split()

    def describe(self, key, rs):
        row = self.s.row(key, rs)
        return '%s: %s | %s' % (key, row.get('accessibilityLabel', ''), row.get('accessibilityValue', ''))

    def rows_until(self, predicate, seconds=10):
        start = time.monotonic()
        rs = []
        while time.monotonic() - start < seconds:
            rs = self.s.rows()
            if predicate(rs):
                return time.monotonic() - start, rs
        return None, rs

    def close_palette(self):
        # A palette that a check's last press closes can still be in the dump, and gone at the action.
        if self.s.has('palette-search'):
            self.s.driver('action', 'palette-search', 'Close')
        self.s.wait_rows(lambda rs: not self.s.has('palette-search', rs), 'the palette did not close')

    def search(self, text, key):
        """Types text into the palette field until the row with key shows. A set without focus fills the field but
        not its binding, and Worktree rows follow git a moment after the palette opens, so the search is set again."""
        def searched():
            self.s.act('focus', 'palette-search')
            self.s.act('set', 'palette-search', text)
            return self.rows_until(lambda rs: self.s.has(key, rs), seconds=3)[0] is not None
        wait(searched, 'no row %s for %r' % (key, text), seconds=20)
        return self.s.rows()

    def session_row(self, sid):
        return 'palette-row-session:' + sid

    def session_path_row(self, path):
        return 'palette-row-session-path:' + str(path)

    def choose_reopen(self, session):
        """↩ on a Settled row shows the Topic's Reopen choice and creates nothing; its Reopen button does."""
        self.s.wait_rows(lambda rs: self.s.has('reopen-choice-reopen', rs), 'the Topic did not show its Reopen choice')
        self.assertNotEqual(self.s.tmux_ok('has-session', '-t', '=' + session).returncode, 0, 'the Reopen choice created a Session')
        self.s.act('press', 'reopen-choice-reopen')

    @e2e('seam:terminal')
    def test_paste_path_on_a_session_path_row_types_its_path_at_the_prompt_without_enter(self):
        sid = self.new_session('sw-paste', self.beta)
        window = self.window_of(sid)
        self.s.show(window)
        # The app can show the Window before tmux moves the Client: the switch waits for the Colour Report first.
        wait(lambda: window in self.client_windows(), 'the client did not move to sw-paste', seconds=5)
        # The app's control client stays where it is, so the check compares every client with where it was.
        clients = set(self.client_windows())
        pane = self.s.tmux('display-message', '-p', '-t', window, '#{pane_id}')
        wait(lambda: self.s.tmux('capture-pane', '-p', '-t', pane).strip() != '', 'the shell in sw-paste did not start', seconds=10)
        key = self.session_path_row(self.gamma/'release')
        self.s.open_palette('Go to…')
        self.search('gamma/rel', key)
        self.s.act('action', key, 'Paste Path')
        self.s.wait_rows(lambda rs: not self.s.has('palette-search', rs), 'the palette did not close after Paste Path')
        path = str(self.gamma/'release')
        wait(lambda: path in self.s.tmux('capture-pane', '-p', '-t', pane), 'the path was not typed in sw-paste', seconds=10)
        time.sleep(REFRESH_LIMIT)
        screen = self.s.tmux('capture-pane', '-p', '-t', pane)
        last = [line for line in screen.splitlines() if line.strip()][-1]
        self.assertTrue(last.rstrip().endswith(path), 'the path is not waiting at the prompt: %r' % screen)
        self.assertEqual(set(self.client_windows()), clients, 'Paste Path moved the client')

    def test_move_menu_item_is_disabled_when_topics_are_off(self):
        config = self.s.root/'config/muxify/config.yaml'
        text = config.read_text()
        self.addCleanup(config.write_text, text)
        config.write_text(text + 'sidebar:\n  board: false\n')
        self.s.wait_rows(lambda rs: not self.s.has('sidebar-view-board', rs), 'the Sidebar still offers Topics mode')

        def refused():
            # The menu follows the Sidebar about a second later; a press that still lands opens Move.
            if self.s.driver('press', 'Move Session…')['pressed']:
                self.close_palette()
                return False
            return True
        wait(refused, 'the menu item stays enabled with Topics off', seconds=10)
        self.assertIsNone(self.rows_until(lambda rs: self.s.has('palette-search', rs), seconds=2)[0], 'Move opened')
        config.write_text(text)
        self.s.wait_rows(lambda rs: self.s.has('sidebar-view-board', rs), 'the Sidebar did not offer Topics mode again')
        self.s.press_menu_item('Move Session…')
        self.close_palette()

    def test_a_no_topic_session_opened_here_shows_as_one_card_after_the_open_topics_and_goes_when_a_topic_is_selected(self):
        s = self.s
        outside = s.root/'outside-slot'
        outside.mkdir(exist_ok=True)
        cards = lambda rs: [key for key in s.ids(rs) if key.startswith('no-topic') and not key.endswith('-more')]
        for topic_id, title, fields in [('sw-slot-open', 'Sw slot open', {}), ('sw-slot-settled', 'Sw slot settled', dict(settled_at='2031-01-01T10:00:00Z'))]:
            self.write_topic(topic_id, title, **fields)
            self.addCleanup(self.store.remove, topic_id)
        topic_sid = self.new_session('beta/sw-slot-open', self.beta, topic='sw-slot-open')
        topic_window = self.window_of(topic_sid)
        sid = self.new_session('sw-slot-outside', outside)
        window = self.window_of(sid)
        other = self.new_session('sw-slot-other', outside)
        for session in [sid, other, topic_sid]:
            self.addCleanup(self.s.tmux_ok, 'kill-session', '-t', session)
        self.addCleanup(self.s.show, self.base_window)
        self.s.show(topic_window)
        rs = s.wait_rows(lambda rs: s.row('topic-window-' + topic_window, rs).get('accessibilityValue') == 'selected'
                         and s.has('settled-topics', rs), 'the Sidebar does not show the Topic Window selected and the Settled group')
        self.assertEqual(cards(rs), [], 'the No Topic slot is not empty while a Topic is active')

        self.s.open_palette('Go to…')
        self.search('sw-slot-outside', self.session_row(sid))
        s.act('press', self.session_row(sid))
        wait(lambda: window in self.client_windows(), 'the client did not go to the No Topic Session', seconds=10)
        card = 'no-topic-session-' + sid
        rs = s.wait_rows(lambda rs: s.has(card, rs), 'opening a No Topic Session did not show its card: %s' % cards(rs))
        self.assertEqual(cards(rs), [card], 'the Topic list shows more than the opened No Topic Session')
        topic_bottom, _ = frame(s.row('topic-sw-slot-open', rs))
        card_bottom, card_top = frame(s.row(card, rs))
        _, settled_top = frame(s.row('settled-topics', rs))
        self.assertLessEqual(card_top, topic_bottom, 'the No Topic card is not below the open Topic')
        self.assertGreaterEqual(card_bottom, settled_top, 'the No Topic card is not above the Settled group')

        self.s.show(topic_window)
        s.wait_rows(lambda rs: cards(rs) == [], 'selecting a Topic Window did not remove the No Topic card')

    @e2e('journey:palette')
    def test_go_to_move_and_the_launch_row_each_go_where_they_say(self):
        """One walk through the palette's view (ADR 0014): find a row, choose it, run a row action, confirm a Reopen
        choice, go Back one step, type one value. Each step makes the state it needs, so a step that fails does not
        stop the next."""
        with self.subTest('the launch row opens a Session of its exact name in No Topic'):
            self.close_palette()
            key = self.session_path_row(self.gamma/'release')
            self.s.open_palette('Go to…')
            rs = self.search('gamma/rel', key)
            self.assertIn('↩ open', self.describe(key, rs), 'a row without a Session does not offer open')
            self.s.act('press', key)
            wait(lambda: self.s.tmux_ok('has-session', '-t', '=gamma/release').returncode == 0, 'no Session gamma/release was created',
                 seconds=10)
            sid = self.s.tmux('display-message', '-p', '-t', '=gamma/release:', '#{session_id}')
            self.addCleanup(self.s.tmux_ok, 'kill-session', '-t', sid)
            self.addCleanup(self.s.show, self.base_window)
            wait(lambda: 'gamma/release' in self.client_sessions(), 'the client did not go to the new Session', seconds=10)
            self.s.wait_rows(lambda rs: not self.s.has('palette-search', rs), 'the palette did not close after open')
            self.assertEqual(self.s.tmux('show-options', '-qv', '-t', '=gamma/release', '@muxify_topic'), '', 'the Session is not in No Topic')

        with self.subTest('New Session on a running Session row starts another in No Topic, in its folder'):
            self.close_palette()
            sid = self.new_session('gamma/main', self.gamma/'main')
            key = self.session_row(sid)
            self.s.open_palette('Go to…')
            rs = self.search('gamma/main', key)
            self.assertFalse(self.s.has(self.session_path_row(self.gamma/'main'), rs), 'the exact name still offers a launch row')
            self.s.act('action', key, 'New Session')
            wait(lambda: self.s.tmux_ok('has-session', '-t', '=gamma/main+2').returncode == 0, 'no Session gamma/main+2 was created',
                 seconds=10)
            self.addCleanup(self.s.tmux_ok, 'kill-session', '-t', '=gamma/main+2')
            wait(lambda: 'gamma/main+2' in self.client_sessions(), 'the client did not go to the new Session', seconds=10)
            self.s.wait_rows(lambda rs: not self.s.has('palette-search', rs), 'the palette did not close after New Session')
            self.assertEqual(self.s.tmux('show-options', '-qv', '-t', '=gamma/main+2', '@muxify_topic'), '', 'the Session is not in No Topic')
            path = self.s.tmux('display-message', '-p', '-t', '=gamma/main+2:', '#{pane_current_path}')
            self.assertEqual(os.path.realpath(path), os.path.realpath(self.gamma/'main'), 'the new Session did not start in the Worktree')

        with self.subTest('↩ on a Dormant Topic reopens it at once and goes there'):
            self.close_palette()
            self.write_topic('pj-dormant', 'Pj dormant',
                             sessions=[remembered_session(self.beta, 'pj-dormant', windows=[dict(directory=str(self.beta), name='shell')])])
            key = 'palette-row-topic-pj-dormant'
            self.s.open_palette('Go to…')
            rs = self.search('pj dormant', key)
            self.assertIn('Reopen', self.describe(key, rs), 'a Dormant row does not say Reopen')
            self.s.act('press', key)
            wait(lambda: self.s.tmux_ok('has-session', '-t', '=beta/pj-dormant').returncode == 0, 'Reopen did not create the Session',
                 seconds=15)
            wait(lambda: 'beta/pj-dormant' in self.client_sessions(), 'the client did not go to the reopened Session', seconds=10)
            self.s.wait_rows(lambda rs: not self.s.has('palette-search', rs), 'the palette did not close after ↩')
            self.assertFalse(self.s.has('reopen-choice-reopen'), '↩ on a Dormant row showed the Reopen choice')

        with self.subTest('a Settled Topic shows among the Topics, and ↩ asks its Reopen choice before Reopen goes there'):
            self.close_palette()
            self.write_topic('pj-settled', 'Pj settled', settled_at='2031-01-01T10:00:00Z',
                             sessions=[remembered_session(self.alpha, 'pj-settled', windows=[dict(directory=str(self.alpha), name='shell')])])
            key = 'palette-row-topic-pj-settled'
            self.s.open_palette('Go to…')
            rs = self.search('sett pj', key)
            ids = self.s.ids(rs)
            self.assertLess(ids.index('palette-section-topics'), ids.index(key), 'the Settled row is not among the Topics')
            self.s.act('press', key)
            self.assertIn('settled_at', self.records()['pj-settled'], 'the Reopen choice changed the record')
            self.choose_reopen('alpha/pj-settled')
            wait(lambda: 'settled_at' not in self.records().get('pj-settled', {'settled_at': 1}), 'Reopen did not clear settled_at', seconds=15)
            wait(lambda: 'alpha/pj-settled' in self.client_sessions(), 'the client did not go to the reopened Session', seconds=10)

        with self.subTest('Move goes Back one step, then makes a New Topic titled by the query for the current Session'):
            self.close_palette()
            sid = self.new_session('pj-move-src', self.beta)
            self.s.show(self.window_of(sid))
            self.s.run_command('Move Session')
            self.s.wait_rows(lambda rs: self.s.has('palette-row-new-topic', rs), 'Move did not open')
            self.s.act('action', 'palette-search', 'Back')
            self.s.wait_rows(lambda rs: self.s.row('palette-search', rs).get('accessibilityValue') == 'Move Session'
                             and not self.s.has('palette-breadcrumb', rs), 'Back did not go back to the Commands search')
            self.s.act('press', 'palette-row-command-Move Session')
            self.s.wait_rows(lambda rs: self.s.has('palette-row-new-topic', rs), 'Move did not open again after Back')
            rs = self.search('Moved by Pj', 'palette-row-new-topic')
            self.assertIn('“Moved by Pj”', self.describe('palette-row-new-topic', rs), 'New Topic is not titled by the query')
            self.s.act('press', 'palette-row-new-topic')
            record = wait(lambda: [r for r in self.records().values() if r.get('title') == 'Moved by Pj'],
                          'no Topic record titled by the query', seconds=15)[0]
            wait(lambda: self.s.tmux_ok('show-options', '-qv', '-t', sid, '@muxify_topic').stdout.strip() == record['id'],
                 'the Session did not move into the new Topic', seconds=10)
            # ADR 0047: the moved Session keeps its own name as the base, whatever its folder is named.
            self.assertEqual(self.s.tmux('display-message', '-p', '-t', sid + ':', '#{session_name}'), 'pj-move-src/moved-by-pj')

        with self.subTest("Add a Session names the selected Window's Topic and moves the chosen running Session into it"):
            self.close_palette()
            sid = self.new_session('pj-add-candidate', self.alpha)
            self.write_topic('pj-add-running', 'Pj add running')
            self.addCleanup(self.store.remove, 'pj-add-running')
            self.s.show(self.window_of(self.new_session('beta/pj-add-running', self.beta, topic='pj-add-running')))
            # The menu follows the selected Window about a second later; a press that lands earlier does nothing.
            self.s.press_menu_item('Add a Session to Topic…')
            self.s.wait_rows(lambda rs: 'Pj add running › Add a Session' in self.describe('palette-breadcrumb', rs),
                             'Add a Session did not open for the selected Window\'s Topic')
            key = 'palette-row-running-' + sid
            self.search('pj-add-candidate', key)
            self.s.act('press', key)
            wait(lambda: self.s.tmux('show-options', '-qv', '-t', sid, '@muxify_topic') == 'pj-add-running',
                 'the running Session did not move into the Topic')
            self.s.wait_shown(self.window_of(sid))
            self.s.wait_rows(lambda rs: not self.s.has('palette-search', rs), 'the Session move did not finish')

if __name__ == '__main__':
    unittest.main()
