"""The tmux control client that tells the app about tmux changes, and the changes that reach the Sidebar and the header.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.tmux_events
"""

import os
import shlex
import signal
import subprocess
import threading
import time
import unittest

from scripts.verify.sandbox import Sandbox, alive, wait, e2e
from scripts.verify.topic_records import ALL_ABOVE, TopicRecords

SHELL = '/bin/zsh -f'
# The app reads tmux and the Topic records once per second.
REFRESH_LIMIT = 2.0
# tmux 3.7c keeps a control client whose input closes while the server writes
# notifications to it, and then its server cannot exit. A flood of Window
# renames across the kill makes that race likely.
RENAMERS = 16


class TmuxEvents(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = s = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(s.teardown)
        cls.store = TopicRecords(s.root/'state/muxify')
        cls.launch()
        cls.store.set_bench_line(ALL_ABOVE)

    @classmethod
    def launch(cls):
        """Starts the app on a server with the Session `main`. The app starts no Session of its own: with no Session it
        offers Start a Session."""
        if cls.s.tmux_ok('has-session', '-t', '=main').returncode:
            cls.s.tmux('new-session', '-d', '-s', 'main', SHELL)
        # The Agents section stays hidden, so the Topic list has room for each row's Topic card and No Topic card.
        cls.s.launch(['-sidebarVisible', 'YES', '-agentsVisible', 'NO'])

    def setUp(self):
        self.ensure_app()

    def ensure_app(self):
        # A check or a row that kills the app, or ends the server, leaves the next one without it.
        if not alive(self.s.pid):
            self.launch()

    def control_clients(self):
        listing = self.s.tmux_ok('list-clients', '-F', '#{client_pid} #{client_control_mode}').stdout.split('\n')
        return [int(line.split()[0]) for line in listing if line.endswith(' 1')]

    def rename_until(self, stop):
        n = 0
        while not stop.is_set():
            n += 1
            self.s.tmux_ok('rename-window', '-t', 'main', 'w%d' % n)

    @e2e('seam:tmux-read')
    def test_a_change_made_in_tmux_reaches_the_sidebar_and_the_header(self):
        """Each row makes its own Session in its own repository, and shows it with the Terminal's Client, so no row
        depends on another row or check. How the app reads and orders what tmux tells it is in the Swift tests."""
        for row in [self.a_session_rename_reaches_the_header,
                    self.a_new_and_a_closed_window_reach_the_header,
                    self.a_checkout_in_the_panes_repository_reaches_the_header,
                    self.the_git_button_follows_the_active_panes_folder,
                    self.a_topic_option_moves_the_session_to_its_topic_card,
                    self.a_command_from_outside_tmux_works_while_the_control_client_is_newest,
                    self.the_control_client_exits_when_the_app_is_killed]:
            with self.subTest(row.__name__):
                self.ensure_app()
                try:
                    row()
                finally:
                    self.doCleanups()

    def row_session(self, name):
        """A Session in a new git repository on the branch `<name>-main`, shown in the App Window; its first Window."""
        repo = self.s.root/name
        repo.mkdir(exist_ok=True)
        self.git(repo, 'init', '-q', '-b', name + '-main')
        self.git(repo, '-c', 'user.name=Verify', '-c', 'user.email=verify@example.test', '-c', 'commit.gpgsign=false',
                 'commit', '-q', '--allow-empty', '-m', 'Fixture')
        window = self.s.tmux('new-session', '-d', '-P', '-F', '#{window_id}', '-s', name, '-c', str(repo), SHELL)
        self.addCleanup(self.end_session, window)
        self.s.show(window)
        return repo, window

    def end_session(self, window):
        """Shows main before the kill, so the app does not stay on a Session that is gone."""
        if self.s.tmux_ok('has-session', '-t', window).returncode == 0:
            if window in self.s.tmux_ok('list-clients', '-F', '#{window_id}').stdout.split():
                self.s.show(self.s.tmux('display-message', '-p', '-t', 'main:', '#{window_id}'))
            self.s.tmux_ok('kill-session', '-t', window)

    def git(self, repo, *args):
        return subprocess.check_output(['git', '-C', str(repo), *args], env=self.s.env, text=True,
                                       stderr=subprocess.DEVNULL).strip()

    def wait_head(self, expected):
        rs = self.s.wait_rows(lambda rs: self.s.row('toggle-git-view', rs).get('accessibilityLabel') == expected,
                              lambda: 'the header does not show Git HEAD %s: %r' % (expected, self.s.row('toggle-git-view')))
        return rs

    def rows_until(self, predicate, seconds=10):
        """Polls the UI as fast as the driver answers; (seconds until predicate held or None, last rows)."""
        start = time.monotonic()
        rs = []
        while time.monotonic() - start < seconds:
            rs = self.s.rows()
            if predicate(rs):
                return time.monotonic() - start, rs
        return None, rs

    def a_session_rename_reaches_the_header(self):
        _, window = self.row_session('read-rename')
        self.s.tmux('rename-session', '-t', window, 'read-renamed')
        self.s.wait_rows(lambda rs: self.s.row('header-session-name', rs).get('accessibilityValue') == 'read-renamed',
                         lambda: 'the header did not follow the Session rename: %r' % self.s.row('header-session-name'))

    def a_new_and_a_closed_window_reach_the_header(self):
        _, window = self.row_session('read-windows')
        second = self.s.tmux('new-window', '-d', '-P', '-F', '#{window_id}', '-t', 'read-windows:', '-n', 'two', SHELL)
        self.s.wait_rows(lambda rs: self.s.has('header-window-' + second, rs) and self.s.has('header-window-' + window, rs),
                         'the header did not list the new Window %s' % second)
        self.s.tmux('kill-window', '-t', second)
        self.s.wait_rows(lambda rs: not self.s.has('header-window-' + second, rs) and self.s.has('header-window-' + window, rs),
                         'the header still lists the closed Window %s' % second)

    def a_checkout_in_the_panes_repository_reaches_the_header(self):
        repo, _ = self.row_session('read-branch')
        self.wait_head('read-branch-main')
        self.git(repo, 'checkout', '-q', '-b', 'read-branch-feature')
        rs = self.wait_head('read-branch-feature')
        self.assertEqual(self.s.row('toggle-git-view', rs).get('accessibilityValue'), 'off',
                         'the checkout opened the Git View')

    def the_git_button_follows_the_active_panes_folder(self):
        repo, window = self.row_session('read-folder')
        self.wait_head('read-folder-main')
        outside = self.s.tmux('split-window', '-P', '-F', '#{pane_id}', '-t', window, '-c', str(self.s.root), SHELL)
        self.assertEqual(self.s.tmux('display-message', '-p', '-t', window, '#{pane_id}'), outside)
        rs = self.s.wait_rows(lambda rs: not self.s.has('toggle-git-view', rs),
                              'the Git button stayed for a folder in no repository')
        self.assertTrue(self.s.has('header-environment-selector', rs), 'the rest of the header went with the Git button')
        self.s.tmux('send-keys', '-t', outside, 'cd ' + shlex.quote(str(repo)), 'Enter')
        self.wait_head('read-folder-main')

    def a_topic_option_moves_the_session_to_its_topic_card(self):
        """The option names a Topic with no record first, so the Session stays in No Topic until the record comes.
        Then the option goes and comes back. Each change shows within the refresh limit."""
        _, window = self.row_session('read-topic')
        sid = self.s.tmux('display-message', '-p', '-t', window, '#{session_id}')
        topic, card = 'read-topic', 'topic-read-topic-session-' + sid
        no_topic = lambda rs: self.s.has('no-topic-session-' + sid, rs) and not self.s.has(card, rs)
        under_topic = lambda rs: (self.s.has(card, rs) and not self.s.has('no-topic-session-' + sid, rs)
                                  and 'Dormant' not in '%s | %s' % (self.s.row('topic-' + topic, rs).get('accessibilityLabel', ''),
                                                                   self.s.row('topic-' + topic, rs).get('accessibilityValue', '')))
        self.addCleanup(self.store.remove, topic)
        self.s.tmux('set-option', '-t', sid, '@muxify_topic', topic)
        self.s.wait_rows(no_topic, 'Session %s with a Topic that has no record is not the No Topic card' % sid)
        self.store.put(dict(id=topic, title='Read topic', slug=topic))
        latency, rs = self.rows_until(under_topic)
        self.assertIsNotNone(latency, 'the record did not put Session %s on a live Topic card: %s' % (sid, self.s.ids(rs)))
        self.assertLessEqual(latency, REFRESH_LIMIT, 'record write -> live Topic card took %.3f s' % latency)
        self.s.tmux('set-option', '-u', '-t', sid, '@muxify_topic')
        self.s.wait_rows(no_topic, 'Session %s did not go back to No Topic' % sid, seconds=5)
        self.s.tmux('set-option', '-t', sid, '@muxify_topic', topic)
        latency, rs = self.rows_until(under_topic)
        self.assertIsNotNone(latency, 'Session %s did not go under its Topic: %s' % (sid, self.s.ids(rs)))
        self.assertLessEqual(latency, REFRESH_LIMIT, 'tmux set -> Session row under its Topic took %.3f s' % latency)

    def a_command_from_outside_tmux_works_while_the_control_client_is_newest(self):
        # tmux gives a command from outside tmux the client with the newest activity. A control client that starts
        # again after the app's own client is that client.
        if self.s.tmux_ok('has-session', '-t', '=main').returncode:
            self.s.tmux('new-session', '-d', '-s', 'main', SHELL)
        old = wait(lambda: (self.control_clients() or [None])[0], 'app did not start a tmux control client')
        os.kill(old, signal.SIGTERM)
        wait(lambda: [pid for pid in self.control_clients() if pid != old], 'app did not start its control client again')
        target = self.s.tmux('display-message', '-p', '#{client_control_mode}')
        self.assertEqual(target, '1', 'tmux does not give outside commands the control client, so this checks nothing')
        try:
            sent = self.s.tmux_ok('send-keys', '-t', 'main', '-l', 'echo from-outside', timeout=10)
            failure = sent.stderr.strip() if sent.returncode else None
        except subprocess.TimeoutExpired:
            failure = 'no answer in 10 s'
        mode = self.s.tmux_ok('display-message', '-p', '-t', 'main', '#{pane_mode}', timeout=5).stdout.strip()
        shown = self.s.tmux_ok('capture-pane', '-p', '-M', '-t', 'main', timeout=5).stdout.strip()[-500:]
        self.assertIsNone(failure, 'send-keys from outside tmux failed: %s; pane mode %r shows %r' % (failure, mode, shown))

    def the_control_client_exits_when_the_app_is_killed(self):
        """Kills the app and the server; the cleanup starts both again for the rows and checks after it."""
        self.addCleanup(self.ensure_app)
        client = wait(lambda: (self.control_clients() or [None])[0], 'app did not start a tmux control client')
        server = int(self.s.tmux('display-message', '-p', '#{pid}'))
        stop = threading.Event()
        renamers = [threading.Thread(target=self.rename_until, args=(stop,)) for _ in range(RENAMERS)]
        for renamer in renamers:
            renamer.start()
        time.sleep(.3)

        os.kill(self.s.pid, signal.SIGKILL)
        wait(lambda: not alive(self.s.pid), 'app %d still runs after SIGKILL' % self.s.pid, seconds=5)
        time.sleep(1)
        stop.set()
        for renamer in renamers:
            renamer.join()

        wait(lambda: not alive(client), 'control client %d still runs after the app was killed' % client, seconds=5)
        self.s.tmux_ok('kill-server')
        wait(lambda: not alive(server), 'tmux server %d still runs after kill-server' % server, seconds=5)


if __name__ == '__main__':
    unittest.main()
