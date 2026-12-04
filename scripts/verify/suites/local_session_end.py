"""The end of a Session: when its last Window closes, the Terminal opens another Session, and Muxify closes when no
Session is left, in the Local Environment and in a Remote Environment.

The SSH fixture runs remote commands locally, so the Remote Environment's tmux server is the Sandbox server.
"""

import os
import shlex
import signal
import time
import unittest

from scripts.verify.sandbox import Sandbox, alive, wait, e2e


class LocalSessionEnd(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(cls.s.teardown)
        cls.s.app_env['SHELL'] = '/bin/sh'
        s = cls.s
        home = s.root/'remote-home'
        home.mkdir()
        remote_tmp = s.root/'remote-tmp'
        remote_tmp.mkdir()
        (s.root/'config/muxify/config.yaml').write_text(
            'remote_environments:\n  - name: Fixture\n    host: unused\n    username: unused\n')
        fake = s.root/'ssh'
        fake.write_text('''#!/bin/bash
unset TMUX TMUX_PANE XDG_CONFIG_HOME XDG_STATE_HOME
export TMUX_TMPDIR=%s TMPDIR=%s HOME=%s
for arg do
    if [ "$arg" = -O ]; then exit 0; fi
    # The remote PTY of ssh -tt merges stderr into stdout, where the Terminal reads the snapshot that the remote
    # tmux reports on exit.
    if [ "$arg" = -tt ]; then exec 2>&1; fi
    command=$arg
done
exec /bin/sh -c "$command"
''' % tuple(shlex.quote(str(p)) for p in [s.root/'tmux', remote_tmp, home]))
        fake.chmod(0o755)
        s.app_env['MUXIFY_TEST_SSH'] = str(fake)

    def setUp(self):
        # A check that closes the last Session also closes Muxify, so each check starts its own app when none runs.
        if self.s.pid is None or not alive(self.s.pid):
            self.s.tmux_ok('new-session', '-d', '-s', 'start', '-c', str(self.s.root), '/bin/sh')
            # No Remote Environment has this name, so the app starts in the Local Environment.
            self.s.launch(args=('-selectedEnvironment', 'Local'))
        self.client()

    def client(self):
        """The tty of the Terminal's Client, and its Session."""
        def attached():
            listed = self.s.tmux_ok('list-clients', '-F', '#{client_control_mode}|#{client_tty}|#{session_name}').stdout
            return next((line.split('|')[1:] for line in listed.splitlines() if line.startswith('0|')), None)
        return wait(attached, 'the Terminal\'s Client is not attached')

    def stop_app(self):
        if alive(self.s.pid):
            os.kill(self.s.pid, signal.SIGKILL)
            wait(lambda: not alive(self.s.pid), 'app %d still runs after SIGKILL' % self.s.pid, seconds=5)

    def open_alone(self, session):
        """Makes a Session with one Window, moves the Terminal's Client to it and waits until the app shows it."""
        window = self.s.tmux('new-session', '-d', '-P', '-F', '#{window_id}', '-s', session, '-c', str(self.s.root),
                             '/bin/sh')
        tty, _ = self.client()
        # show() can return before the app reads its Client there, and then the close looks like a detach to the app.
        self.s.tmux('switch-client', '-c', tty, '-t', window)
        self.s.wait_shown(window)
        return window

    @e2e('journey:session-end')
    def test_the_last_window_of_a_session_closes_and_another_session_shows_or_muxify_quits(self):
        with self.subTest('a Local Session ends while another is left: the Terminal shows the other'):
            self.s.tmux('new-session', '-d', '-s', 'journey-survivor', '-c', str(self.s.root), '/bin/sh')
            window = self.open_alone('journey-ending')
            tty, _ = self.client()
            self.s.tmux('kill-window', '-t', window)
            sessions = set(self.s.tmux('list-sessions', '-F', '#{session_name}').split())
            wait(lambda: self.client()[1] in sessions, 'the Terminal did not open another Session after journey-ending closed')
            self.assertEqual(self.client()[0], tty, 'tmux did not move the Terminal\'s Client: Muxify started another')
            self.assertTrue(alive(self.s.pid), 'Muxify closed although Sessions are left')
        with self.subTest('the last Local Session ends: Muxify quits'):
            self.close_the_last_session(self.open_alone('journey-last'))
        with self.subTest('the last Session of a Remote Environment ends: Muxify quits'):
            self.s.tmux_ok('new-session', '-d', '-s', 'journey-remote-start', '/bin/sh')
            self.s.launch(args=('-selectedEnvironment', 'Fixture'))
            window = self.s.tmux('new-session', '-d', '-P', '-F', '#{window_id}', '-s', 'journey-remote-last', '/bin/sh')
            tty, _ = self.client()
            self.s.tmux('switch-client', '-c', tty, '-t', window)
            wait(lambda: self.s.row('header-session-name').get('accessibilityValue') == 'journey-remote-last',
                 lambda: 'the app does not show journey-remote-last: it shows %s' % self.s.row('header-session-name'))
            self.close_the_last_session(window)

    def close_the_last_session(self, window):
        """Kills every other Session, then the last Window of the Session left, and waits until Muxify quits."""
        session = self.s.tmux('display-message', '-p', '-t', window, '#{session_name}')
        for other in self.s.tmux('list-sessions', '-F', '#{session_name}').split():
            if other != session:
                self.s.tmux('kill-session', '-t', '=' + other)
        self.s.tmux('kill-window', '-t', window)
        wait(lambda: not alive(self.s.pid), 'Muxify did not close after the last Session closed', 20)

    def test_a_detach_keeps_the_session_and_opens_no_other(self):
        # The next check needs an attached Terminal; setUp starts the app again when it is gone.
        self.addCleanup(self.stop_app)
        self.s.tmux('new-session', '-d', '-s', 'other', '-c', str(self.s.root), '/bin/sh')
        self.open_alone('detached')
        tty, _ = self.client()
        self.s.tmux('detach-client', '-t', tty)
        wait(lambda: any(r.get('accessibilityValue') == 'Detached from tmux' for r in self.s.rows()),
             'the app does not show the detach')
        time.sleep(3)
        clients = self.s.tmux_ok('list-clients', '-F', '#{client_control_mode}').stdout.split()
        self.assertNotIn('0', clients, 'a detach opened another Session')
        self.assertTrue(alive(self.s.pid), 'a detach closed Muxify')

    def test_a_stopped_server_keeps_muxify_open(self):
        # The next check needs an attached Terminal; setUp starts the app again when it is gone.
        self.addCleanup(self.stop_app)
        self.open_alone('stopped')
        socket = self.s.tmux('display-message', '-p', '#{socket_path}')
        self.assertTrue(socket.startswith(str(self.s.root)) or socket.startswith('/private' + str(self.s.root)), socket)
        self.s.tmux('kill-server')
        wait(lambda: any(r.get('accessibilityValue') == 'tmux server is not running' for r in self.s.rows()),
             'the app does not show that the server stopped')
        self.assertTrue(alive(self.s.pid), 'a stopped server closed Muxify')
