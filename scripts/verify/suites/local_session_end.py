"""The end of a Session: when its last Window closes, the Terminal opens another Session, and Muxify closes when no
Session is left, in the Local Environment and in a Remote Environment. A detach and a stopped server keep Muxify open
and open no other Session.

The SSH fixture runs remote commands locally, so the Remote Environment's tmux server is the Sandbox server.
"""

import os
import shlex
import signal
import time
import unittest

from scripts.verify.sandbox import Sandbox, alive, wait, e2e, scaled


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
        self.ensure_app()

    def client(self):
        """The name of the Terminal's Client, and its Session."""
        return wait(lambda: next(iter(self.s.terminal_clients('#{client_name}', '#{session_name}')), None), 'the Terminal\'s Client is not attached')

    def stop_app(self):
        if self.s.pid is not None and alive(self.s.pid):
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

    def ensure_app(self, environment='Local'):
        """Starts the app again when a row before closed it, left its Terminal without a Client or used another
        Environment."""
        if self.s.pid is not None and alive(self.s.pid) and self.attached() and self.is_on(environment):
            return
        self.stop_app()
        self.s.tmux_ok('new-session', '-d', '-s', 'start', '-c', str(self.s.root), '/bin/sh')
        # The app keeps the switches of the launch before, so each launch passes its own. No Remote Environment has the
        # name Local, so the app starts in the Local Environment.
        shown = ('YES', '()') if environment == 'Local' else ('NO', '(%s)' % environment)
        self.s.launch(args=('-shownLocalEnvironment', shown[0], '-shownRemoteEnvironments', shown[1], '-selectedEnvironment', environment))
        self.client()

    def is_on(self, environment):
        """Whether the App Window is on the Environment, by the header: a Host's selector says its status."""
        shown = 'Local' if environment == 'Local' else 'Connected to ' + environment
        return any(row.get('accessibilityIdentifier') == 'header-environment-selector' and row.get('accessibilityValue') == shown
                   for row in self.s.rows())

    def attached(self):
        return bool(self.s.terminal_clients())

    def assert_detach_keeps_the_session(self, shown):
        """Detaches the Terminal's Client, and waits until the app shows `shown` and opens no other Session."""
        tty, _ = self.client()
        self.s.tmux('detach-client', '-t', tty)
        wait(lambda: any(r.get('accessibilityValue') == shown for r in self.s.rows()), 'the app does not show the detach')
        time.sleep(scaled(3))  # absence: the app attaches no Client to another Session after the detach.
        self.assertEqual(self.s.terminal_clients(), [], 'a detach opened another Session')
        self.assertTrue(alive(self.s.pid), 'a detach closed Muxify')

    @e2e('journey:session-end')
    def test_the_last_window_of_a_session_closes_and_another_session_shows_or_muxify_quits(self):
        """Each step after one that leaves the Terminal without a Client starts the app again."""
        with self.subTest('a Local Session ends while another is left: the Terminal shows the other'):
            self.s.tmux('new-session', '-d', '-s', 'journey-survivor', '-c', str(self.s.root), '/bin/sh')
            window = self.open_alone('journey-ending')
            tty, _ = self.client()
            self.s.tmux('kill-window', '-t', window)
            sessions = set(self.s.tmux('list-sessions', '-F', '#{session_name}').split())
            wait(lambda: self.client()[1] in sessions, 'the Terminal did not open another Session after journey-ending closed')
            self.assertEqual(self.client()[0], tty, 'tmux did not move the Terminal\'s Client: Muxify started another')
            self.assertTrue(alive(self.s.pid), 'Muxify closed although Sessions are left')
        with self.subTest('a Local detach keeps the Session and opens no other'):
            self.ensure_app()
            self.s.tmux('new-session', '-d', '-s', 'journey-other', '-c', str(self.s.root), '/bin/sh')
            self.open_alone('journey-detached')
            self.assert_detach_keeps_the_session('Detached from tmux')
        with self.subTest('a stopped server keeps Muxify open'):
            self.ensure_app()
            self.open_alone('journey-stopped')
            socket = self.s.tmux('display-message', '-p', '#{socket_path}')
            self.assertTrue(socket.startswith(str(self.s.root)) or socket.startswith('/private' + str(self.s.root)), socket)
            self.s.tmux('kill-server')
            wait(lambda: any(r.get('accessibilityValue') == 'tmux server is not running' for r in self.s.rows()),
                 'the app does not show that the server stopped')
            self.assertTrue(alive(self.s.pid), 'a stopped server closed Muxify')
        with self.subTest('the last Local Session ends: Muxify quits'):
            self.ensure_app()
            self.close_the_last_session(self.open_alone('journey-last'), 'tmux server is not running')
        with self.subTest('a Remote detach keeps the Session and opens no other, and Retry attaches again'):
            self.ensure_app('Fixture')
            self.s.tmux('new-session', '-d', '-s', 'journey-remote-other', '/bin/sh')
            window = self.s.tmux('new-session', '-d', '-P', '-F', '#{window_id}', '-s', 'journey-remote-detached', '/bin/sh')
            tty, _ = self.client()
            self.s.tmux('switch-client', '-c', tty, '-t', window)
            self.s.wait_rows(
                lambda rs: self.s.row('header-session-name', rs).get('accessibilityValue') == 'journey-remote-detached',
                lambda: 'the app does not show journey-remote-detached: it shows %s' % self.s.row('header-session-name'))
            self.assert_detach_keeps_the_session('Detached from remote tmux.')
            self.s.act('press', 'retry-connection')
            self.client()
        with self.subTest('the last Session of a Remote Environment ends: Muxify quits'):
            self.ensure_app('Fixture')
            window = self.s.tmux('new-session', '-d', '-P', '-F', '#{window_id}', '-s', 'journey-remote-last', '/bin/sh')
            tty, _ = self.client()
            self.s.tmux('switch-client', '-c', tty, '-t', window)
            self.s.wait_rows(
                lambda rs: self.s.row('header-session-name', rs).get('accessibilityValue') == 'journey-remote-last',
                lambda: 'the app does not show journey-remote-last: it shows %s' % self.s.row('header-session-name'))
            self.close_the_last_session(window, 'The tmux server ended.')

    def close_the_last_session(self, window, stopped):
        """Kills every other Session, then the last Window of the Session left, and waits until Muxify quits. With native
        Panes this looks like a kill-server, so Muxify stays and shows `stopped`."""
        session = self.s.tmux('display-message', '-p', '-t', window, '#{session_name}')
        for other in self.s.tmux('list-sessions', '-F', '#{session_name}').split():
            if other != session:
                self.s.tmux('kill-session', '-t', '=' + other)
        self.s.tmux('kill-window', '-t', window)
        if os.environ.get('MUXIFY_VERIFY_NATIVE_PANES') != '0':
            wait(lambda: any(r.get('accessibilityValue') == stopped for r in self.s.rows()), 'the app does not show that tmux stopped')
            self.assertTrue(alive(self.s.pid), 'the end of the last Session closed Muxify')
            return
        wait(lambda: not alive(self.s.pid), 'Muxify did not close after the last Session closed', 20)


if __name__ == '__main__':
    unittest.main()
