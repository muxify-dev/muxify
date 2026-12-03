"""The tmux control client that tells the app about tmux changes.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.tmux_events
"""

import os
import signal
import subprocess
import threading
import time
import unittest

from scripts.verify.sandbox import Sandbox, alive, wait, e2e

SHELL = '/bin/zsh -f'
# tmux 3.7c keeps a control client whose input closes while the server writes
# notifications to it, and then its server cannot exit. A flood of Window
# renames across the kill makes that race likely.
RENAMERS = 16


class TmuxEvents(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = s = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(s.teardown)
        cls.launch()

    @classmethod
    def launch(cls):
        """Starts the app on a server with the Session `main`. The app starts no Session of its own: with no Session it
        offers Start a Session."""
        if cls.s.tmux_ok('has-session', '-t', '=main').returncode:
            cls.s.tmux('new-session', '-d', '-s', 'main', SHELL)
        cls.s.launch()

    def setUp(self):
        # A check that kills the app, or ends the server, leaves the next one without it.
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

    def test_send_keys_from_outside_tmux_works_while_the_control_client_is_newest(self):
        # tmux gives a command from outside tmux the client with the newest activity. A control client that starts
        # again after the app's own client is that client.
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

    @e2e('seam:tmux-read')
    def test_control_client_exits_when_app_is_killed(self):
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
