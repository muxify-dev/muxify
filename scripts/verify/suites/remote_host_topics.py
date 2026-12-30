"""A Remote App Window shows its Host's Topics, and runs with its Host's Config, through the Host Server, `muxify
server` on a channel of the attachment's SSH connection, and its Git View reads the Host's repository through the same
server.

The SSH fixture runs remote commands locally, as remote_session_end's does: the Host's tmux server is the Sandbox
server, the Host's home is `remote-home`, and the Host's Topics are in `remote-home/.local/state/muxify/muxify.db`,
apart from the Mac's own `state/muxify`. The Host's `muxify` is the first one on the fixture's PATH: the Debug app's
own CLI, which serves, or a stand-in with no server mode, which the app must answer with Sessions only and a reason.

An Agent on the Host reaches the Remote App Window through its Host Server's own socket, which
`@muxify_browser_socket` names (ADR 0091): its Browser commands and view verbs run the CLI in a Pane of the Host's
tmux server, with the Host's environment, as an Agent there does.

The Host's `TMPDIR` is `remote-tmp`: a dropped file is pasted as its path on the Host through the Host Server's `upload`.
"""

import functools
import http.server
import json
import os
import pathlib
import re
import shlex
import subprocess
import sys
import threading
import unittest

from scripts.verify.sandbox import DEBUG_APP, Sandbox, wait, e2e
from scripts.verify.topic_records import TopicRecords

CLI = DEBUG_APP/'Contents/Resources/bin/muxify'
OLD_BUILD = 'muxify 0123abc 1600000000'
RECORDER = '''import os, pathlib, sys, termios, tty
output, ready = map(pathlib.Path, sys.argv[1:])
old = termios.tcgetattr(0)
tty.setraw(0)
os.write(1, b'\\x1b[?2004h')
ready.touch()
data = b''
try:
    while not data.endswith(b'\\x1b[201~'):
        data += os.read(0, 1)
    output.write_bytes(data)
finally:
    termios.tcsetattr(0, termios.TCSANOW, old)
'''


class QuietHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args): pass


class RemoteHostTopics(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = s = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(s.teardown)
        cls.home = home = s.root/'remote-home'
        (home/'.config/muxify').mkdir(parents=True)
        cls.remote_tmp = remote_tmp = s.root/'remote-tmp'
        # The Host's own folder of the Approval rendezvous, as another machine has its own `/tmp/muxify-<uid>`.
        cls.host_run = s.root/'host-run'
        remote_tmp.mkdir()
        cls.projects = s.root/'host-projects'
        cls.projects.mkdir()
        # The Host's own Config: its Session Paths, where `muxify topic add-session` starts a Session.
        (home/'.config/muxify/config.yaml').write_text('sessions:\n  paths:\n    - path: ' + str(cls.projects) + '/*\n')
        (s.root/'config/muxify/config.yaml').write_text(
            'remote_environments:\n  - name: Fixture\n    host: unused\n    username: unused\nchat_view:\n  open_agents: true\n')

        # The Host's muxify: `serving` links the Debug app's CLI, `old` holds a CLI from before `muxify server`.
        cls.bins = {'serving': s.root/'bin-serving', 'old': s.root/'bin-old'}
        for directory in cls.bins.values():
            directory.mkdir()
        (cls.bins['serving']/'muxify').symlink_to(CLI)
        old = cls.bins['old']/'muxify'
        old.write_text('#!/bin/sh\ncase "$1" in\n    --version) echo %s ;;\n    *) echo "muxify: unknown command $1" >&2; exit 2 ;;\nesac\n'
                       % shlex.quote(OLD_BUILD))
        old.chmod(0o755)
        cls.host_bin = s.root/'host-bin'

        fake = s.root/'ssh'
        fake.write_text('''#!/bin/bash
unset TMUX TMUX_PANE XDG_CONFIG_HOME XDG_STATE_HOME
export TMUX_TMPDIR=%s TMPDIR=%s HOME=%s MUXIFY_RUNTIME_DIR=%s PATH=%s:"$PATH"
for arg do
    if [ "$arg" = -O ]; then exit 0; fi
    if [ "$arg" = -tt ]; then exec 2>&1; fi
    command=$arg
done
exec /bin/sh -c "$command"
''' % tuple(shlex.quote(str(p)) for p in [s.root/'tmux', remote_tmp, home, cls.host_run, cls.host_bin]))
        fake.chmod(0o755)
        s.app_env['MUXIFY_TEST_SSH'] = str(fake)
        # The install chain finds a CLI on the PATH; an old one would be updated from here, which serves nothing.
        s.app_env['MUXIFY_CLI_BASE_URL'] = 'http://127.0.0.1:9/'
        # The Host's muxify on the PATH serves, or has no server mode: never the Debug app's own build/host-cli upload.
        s.debug_host_cli = False
        cls.mode = None
        s.tmux('new-session', '-d', '-s', 'start', '-c', str(cls.projects), '/bin/sh')
        # A Topic that the Host CLI wrote before the app started.
        cls.before_launch = cls.new_topic('Before Launch', 'before-launch')

    @classmethod
    def host_muxify(cls, *args):
        """Runs the Debug app's CLI as an Agent on the Host would: the Host's home, its tmux server, no Mac state."""
        environment = {k: v for k, v in cls.s.env.items() if k not in ('TMUX', 'TMUX_PANE', 'XDG_CONFIG_HOME', 'XDG_STATE_HOME')}
        environment.update(HOME=str(cls.home), TMUX_TMPDIR=str(cls.s.root/'tmux'))
        result = subprocess.run([str(CLI), *args], env=environment, capture_output=True, text=True, timeout=30)
        assert result.returncode == 0, 'muxify %s failed: %s' % (' '.join(args), result.stderr)
        return result.stdout

    @classmethod
    def new_topic(cls, title, folder):
        """A Topic with one Session, made on the Host by its CLI; returns the Topic's id."""
        (cls.projects/folder).mkdir()
        topic = json.loads(cls.host_muxify('topic', 'new', title, '--json'))['changed']['topic_id']
        cls.host_muxify('topic', 'add-session', str(cls.projects/folder), '--topic', topic)
        return topic

    def use(self, mode, beside_local=False):
        """Runs the app on a Host whose muxify is `mode`'s, starting it again when the Host or the launch changed.
        `beside_local` shows the Host beside Local with its show switches (ADR 0144), and the Location stays on Local;
        else the app shows the Host alone. Each launch passes the switches, as the app keeps those of the launch before."""
        if self.mode == (mode, beside_local) and self.s.pid is not None:
            return
        if self.host_bin.is_symlink():
            self.host_bin.unlink()
        self.host_bin.symlink_to(self.bins[mode])
        # An empty remembered Environment opens the first App Window on Local: a launch before kept Fixture.
        shown = (('-shownLocalEnvironment', 'YES', '-shownRemoteEnvironments', '(Fixture)', '-selectedEnvironment', '')
                 if beside_local else
                 ('-shownLocalEnvironment', 'NO', '-shownRemoteEnvironments', '(Fixture)', '-selectedEnvironment', 'Fixture'))
        args = shown + ('-sidebarVisible', 'YES', '-sessionsVisible', 'YES')
        if self.s.pid is None:
            self.s.launch(args=args)
        else:
            self.s.restart_app(args=args)
        type(self).mode = (mode, beside_local)

    @classmethod
    def agent_muxify(cls, pane, *args):
        """Runs the CLI as an Agent in a Pane on the Host does: TMUX_PANE names its Pane."""
        environment = {k: v for k, v in cls.s.env.items() if k not in ('TMUX', 'TMUX_PANE', 'XDG_CONFIG_HOME', 'XDG_STATE_HOME')}
        environment.update(HOME=str(cls.home), TMUX_TMPDIR=str(cls.s.root/'tmux'), TMUX_PANE=pane)
        return subprocess.run([str(CLI), *args], env=environment, capture_output=True, text=True, timeout=60)

    def agent_ok(self, pane, *args):
        result = self.agent_muxify(pane, *args)
        self.assertEqual(result.returncode, 0, 'muxify %s in a Host Pane: %s' % (' '.join(args), result.stderr))
        return result.stdout

    def host_server_socket(self):
        """The Host Server socket that `@muxify_browser_socket` names, once the Remote App Window's server claimed it."""
        return wait(lambda: (lambda path: path if re.search(r'\.muxify-browser\.\d+$', path) else None)(
            self.s.tmux('show-options', '-sqv', '@muxify_browser_socket')),
            'the Remote App Window\'s Host Server did not name its socket in @muxify_browser_socket', seconds=30)

    def topic_row(self, topic, message):
        return self.s.wait_rows(lambda rs: self.s.has('topic-' + topic, rs), message, seconds=30)

    @e2e('seam:host')
    def test_each_service_of_the_host_server_reaches_the_remote_app_window(self):
        self.use('serving', beside_local=True)
        with self.subTest('a_host_shown_beside_local_lists_its_cards_with_no_attach'):
            self.a_host_shown_beside_local_lists_its_cards_with_no_attach()
        with self.subTest('go_to_starts_a_session_in_a_folder_that_only_the_host_has'):
            self.go_to_starts_a_session_in_a_folder_that_only_the_host_has()
        with self.subTest('new_topic_on_the_picked_machine_goes_there'):
            self.new_topic_on_the_picked_machine_goes_there()
        self.use('serving')
        for row in [self.the_window_shows_the_topics_that_muxify_topic_wrote_on_the_host,
                    self.browser_commands_in_a_host_pane_are_served_by_the_windows_browser_without_taking_focus,
                    self.window_open_in_a_host_pane_shows_that_window,
                    self.the_git_view_shows_the_hosts_changes_and_diff_and_follows_a_change_on_the_host,
                    self.a_dropped_file_is_pasted_as_a_path_on_the_host]:
            with self.subTest(row.__name__):
                try:
                    self.topic_row(self.before_launch, 'the Host Server does not serve the Remote App Window')
                    row()
                finally:
                    self.doCleanups()

    def row_window(self, name, command='/bin/sh'):
        """A new Window of the `start` Session for one row, and its Pane. The row's cleanup kills the Window."""
        window, pane = self.s.tmux('new-window', '-d', '-P', '-F', '#{window_id} #{pane_id}', '-t', '=start:', '-n', name,
                                   command).split()
        self.addCleanup(self.s.tmux_ok, 'kill-window', '-t', window)
        return window, pane

    def a_host_shown_beside_local_lists_its_cards_with_no_attach(self):
        """The Host's link opens an SSH master of its own and starts the Host Server on it (ADR 0142), so the one Board
        lists the Host's card while the Location and the Terminal stay on Local."""
        card = 'topic-%s-on-Fixture' % self.before_launch
        seen = []
        def listed(rs):
            seen[:] = [r.get('accessibilityIdentifier', '') for r in rs if r.get('accessibilityIdentifier', '').startswith(('topic-', 'header-environment'))]
            return self.s.has(card, rs)
        self.s.wait_rows(listed, lambda: 'the one Board does not list the card of a Host shown beside Local: %s' % seen, seconds=30)
        # The header's status button, for a look at its count; the driver cannot draw its open menu.
        self.s.act('snapshot', 'header-environment-selector', str(self.s.root/'logs'/'environment-status-button.png'))

    def go_to_starts_a_session_in_a_folder_that_only_the_host_has(self):
        """Go to… lists the folders of each shown machine, and ↩ on one starts its Session on that machine and goes
        there (ADR 0151). A Local row then brings the App Window back."""
        folder = self.projects/'host-only'
        folder.mkdir()
        environment = lambda rs: self.s.row('header-environment-selector', rs).get('accessibilityValue', '')
        self.s.open_palette('Go to…', 'host-only')
        key = 'palette-row-session-path:%s-on-Fixture' % folder
        seen = []
        def listed(rs):
            seen[:] = [r.get('accessibilityIdentifier', '') for r in rs if r.get('accessibilityIdentifier', '').startswith('palette-')]
            return self.s.has(key, rs)
        rs = self.s.wait_rows(listed, lambda: 'Go to… does not list %s: %s' % (key, seen), seconds=30)
        label = self.s.row(key, rs).get('accessibilityLabel', '')
        self.assertIn('host-only, Fixture, ', label, 'the row does not name its Host after the title')
        self.s.wait_rows(lambda rs: self.s.row('palette-machine-Fixture', rs).get('accessibilityValue') == 'on',
                         'the machine buttons do not mark the machine of the folder')
        self.s.act('press', key)
        wait(lambda: 'host-only' in self.s.tmux('list-sessions', '-F', '#{session_name}').splitlines(),
             'the Host has no Session in the folder', seconds=20)
        self.s.wait_rows(lambda rs: 'Fixture' in environment(rs) and not self.s.has('palette-search', rs),
                         'the App Window did not go to the Host', seconds=30)
        start = self.s.tmux('display-message', '-p', '-t', '=start:', '#{session_id}').strip()
        self.s.open_palette('Go to…', 'start')
        key = 'palette-row-session:%s-on-Local' % start
        self.s.wait_rows(lambda rs: self.s.has(key, rs), 'Go to… does not list the Session of Local', seconds=30)
        self.s.act('press', key)
        self.s.wait_rows(lambda rs: 'Fixture' not in environment(rs) and not self.s.has('palette-search', rs),
                         'the App Window did not go back to Local', seconds=30)

    def new_topic_on_the_picked_machine_goes_there(self):
        """New Topic starts on Local, and its machine button puts the Topic on the Host (ADR 0150). The App Window then
        goes to the Host, and Add a Session lists the Host's folders."""
        folder = self.projects/'placed'
        folder.mkdir()
        title = 'Placed on Fixture'
        self.s.open_palette('New Topic\u2026', title)
        self.s.wait_rows(lambda rs: self.s.row('palette-machine-Local', rs).get('accessibilityValue') == 'on',
                         'New Topic does not start on Local')
        self.s.act('press', 'palette-machine-Fixture')
        self.s.wait_rows(lambda rs: self.s.row('palette-machine-Fixture', rs).get('accessibilityValue') == 'on',
                         'the machine button did not pick the Host')
        self.s.press_when_enabled('palette-accept')
        topics = lambda state: [r for r in TopicRecords(state).records().values() if r.get('title') == title]
        topic = wait(lambda: topics(self.home/'.local/state/muxify'), 'the Host has no new Topic', seconds=20)[0]['id']
        self.assertEqual(topics(self.s.root/'state/muxify'), [], 'the Mac made the Topic too')
        key = 'palette-row-' + os.path.realpath(folder)
        self.s.wait_rows(lambda rs: self.s.has('palette-breadcrumb', rs) and self.s.has(key, rs),
                         'Add a Session did not open with the folders of the Host', seconds=30)
        self.s.act('press', key)
        wait(lambda: topic in self.s.tmux('list-sessions', '-F', '#{@muxify_topic}').splitlines(),
             'the Host has no Session of the new Topic', seconds=20)

    def the_window_shows_the_topics_that_muxify_topic_wrote_on_the_host(self):
        self.topic_row(self.before_launch, 'the Remote App Window does not show the Host\'s Topic')
        self.assertIsNone(TopicRecords(self.s.root/'state/muxify').get(self.before_launch),
                          'the Mac keeps a copy of the Host\'s Topic')

    def browser_commands_in_a_host_pane_are_served_by_the_windows_browser_without_taking_focus(self):
        socket = self.host_server_socket()
        self.assertTrue(socket.startswith(self.s.tmux('display-message', '-p', '#{socket_path}') + '.muxify-browser.'), socket)
        page = self.s.root/'host-page.html'
        page.write_text('<!doctype html><html><head><meta charset="utf-8"><title>Host fixture</title></head><body>Host</body></html>\n')
        window, pane = self.row_window('agent')
        self.agent_ok(pane, 'window', 'open')
        wait(lambda: [window] == [shown for shown, in self.s.terminal_clients('#{window_id}')],
             'the Remote App Window does not show the Window of the Host Pane', seconds=20)
        before = self.s.driver('responder')['responders']

        # A file of the Host is not on the Mac: the Tab says so, and takes an address that the Mac can reach. The Host is
        # this machine, so that address is one that Muxify does not know as this machine's own.
        tab = json.loads(self.agent_ok(pane, 'browser', 'open', '--json', page.as_uri()))
        self.assertEqual(tab['url'], page.as_uri())
        snapshot = self.agent_muxify(pane, 'browser', 'snapshot')
        self.assertNotEqual(snapshot.returncode, 0, 'the Mac loaded a page of the Host')
        self.assertIn('host-page.html is on Fixture', snapshot.stderr)
        self.s.wait_rows(lambda rs: self.s.has('browser-host-note', rs), 'the Browser does not say that the page is on the Host')
        server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), functools.partial(QuietHandler, directory=str(page.parent)))
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        reachable = 'http://[::ffff:127.0.0.1]:%d/%s' % (server.server_port, page.name)
        changed = json.loads(self.agent_ok(pane, 'browser', 'open', '--json', '--tab', tab['id'], reachable))
        self.assertEqual((changed['id'], changed['title']), (tab['id'], 'Host fixture'), 'open returns after the page loaded')
        self.s.wait_rows(lambda rs: not self.s.has('browser-host-note', rs), 'the note stays over the page')
        tabs = json.loads(self.agent_ok(pane, 'browser', 'tabs', '--json'))
        self.assertEqual([(t['id'], t['active']) for t in tabs], [(tab['id'], True)])
        # The Remote App Window's Browser of that Window keeps the Tab on the Host's tmux Window.
        wait(lambda: self.s.tmux('show-options', '-wqv', '-t', window, '@muxify_tabs').split() == [changed['url']],
             'the Remote App Window\'s Browser does not keep the Tab that the Host Pane opened')
        self.assertEqual(self.s.driver('responder')['responders'], before, 'a Browser command from the Host moved the focus')

    def window_open_in_a_host_pane_shows_that_window(self):
        self.host_server_socket()
        session = next(line.split()[0] for line in self.s.tmux('list-sessions', '-F', '#{session_id} #{@muxify_topic}').splitlines()
                       if line.split()[1:] == [self.before_launch])
        # A Window that the Terminal does not show, in a Session of a Topic In Play.
        window, pane = self.s.tmux('new-window', '-d', '-P', '-F', '#{window_id} #{pane_id}', '-t', session + ':', '-n', 'shown',
                                   '/bin/sh').split()
        self.addCleanup(self.s.tmux_ok, 'kill-window', '-t', window)

        self.agent_ok(pane, 'window', 'open')
        def terminal():
            return [window for window, in self.s.terminal_clients('#{window_id}')]
        wait(lambda: terminal() == [window], lambda: 'the Remote App Window\'s Terminal shows %s, not %s' % (terminal(), window),
             seconds=20)
        self.s.wait_rows(lambda rs: self.s.row('topic-window-' + window, rs).get('accessibilityValue') == 'selected',
                         'muxify window open in a Host Pane did not show its Window in the Sidebar', seconds=20)

    def host_git(self, repo, *args):
        return subprocess.run(['/usr/bin/git', '-C', str(repo), '-c', 'user.name=Verifier', '-c', 'user.email=verifier@example.invalid',
                               '-c', 'commit.gpgsign=false', *args], check=True, capture_output=True, text=True).stdout

    def host_repository(self, name):
        """A repository on the Host with one commit of host.txt, and host.txt changed since."""
        repo = self.projects/name
        repo.mkdir()
        self.host_git(repo, 'init', '-q', '-b', 'main')
        # The Host's home has no git identity, and git cannot make one from a host name with no domain: a commit that
        # the Git View runs on the Host takes the repository's own.
        self.host_git(repo, 'config', 'user.name', 'Verifier')
        self.host_git(repo, 'config', 'user.email', 'verifier@example.invalid')
        (repo/'host.txt').write_text('first line\n')
        self.host_git(repo, 'add', 'host.txt')
        self.host_git(repo, 'commit', '-q', '-m', 'first')
        (repo/'host.txt').write_text('first line\nchanged on the host\n')
        return repo

    def open_git_view(self, repo):
        """Shows a new Session in the repository in the Remote App Window, and opens its Git View there."""
        session = self.s.tmux('new-session', '-d', '-P', '-F', '#{session_id}', '-s', repo.name, '-c', str(repo), '/bin/sh')
        window = self.s.tmux('display-message', '-p', '-t', session + ':', '#{window_id}')
        tty = next(name for name, in self.s.terminal_clients('#{client_name}'))
        self.s.tmux('switch-client', '-c', tty, '-t', window)
        # The cleanups run last first: the Git View closes, the Client goes back to `start`, then the Session ends.
        self.addCleanup(self.s.tmux_ok, 'kill-session', '-t', session)
        self.addCleanup(self.s.tmux_ok, 'switch-client', '-c', tty, '-t', '=start:')
        def selected(rs):
            return any(self.s.row(prefix + window, rs).get('accessibilityValue') == 'selected'
                       for prefix in ('session-window-', 'topic-window-'))
        self.s.wait_rows(selected, 'the Remote App Window does not show the repository\'s Window', seconds=20)

        def opened():
            self.s.driver('press', 'Show Git View')
            return self.s.has('git-view')
        wait(opened, 'the Git View did not open in the Remote App Window', seconds=20, step=.5)

    def close_git_view(self):
        self.s.act('action', 'git-view', 'q')
        self.s.wait_rows(lambda rs: not self.s.has('git-view', rs), 'the Git View did not close', seconds=10)

    def the_git_view_shows_the_hosts_changes_and_diff_and_follows_a_change_on_the_host(self):
        repo = self.host_repository('host-repo')
        self.open_git_view(repo)
        self.addCleanup(self.close_git_view)
        # Changes open on the first file, so its diff shows the line written on the Host.
        self.s.wait_rows(lambda rs: self.s.has('git-row-change:host.txt', rs), 'the Git View does not list the Host\'s change',
                         seconds=20)
        self.s.wait_rows(lambda rs: any(r.get('accessibilityIdentifier', '').startswith('git-line-')
                                        and r.get('accessibilityLabel') == 'changed on the host' for r in rs),
                         'the Git View does not show the Host\'s diff', seconds=20)
        # A file written on the Host shows by itself: the Host Server's `repository` subscription, no key and no palette.
        (repo/'z-written-on-host.txt').write_text('later\n')
        self.s.wait_rows(lambda rs: self.s.has('git-row-change:z-written-on-host.txt', rs),
                         'the Git View did not follow a change on the Host', seconds=8)

    def own_client_tty(self):
        return wait(lambda: next((name for name, in self.s.terminal_clients('#{client_name}')), None),
                    'the Terminal\'s Client did not attach')

    def a_dropped_file_is_pasted_as_a_path_on_the_host(self):
        recorder = self.s.root/'record.py'
        recorder.write_text(RECORDER)
        output, ready = self.s.root/'dropped.input', self.s.root/'dropped.ready'
        window, pane = self.row_window('dropped', shlex.join([sys.executable, str(recorder), str(output), str(ready)]))
        wait(ready.exists, 'the Pane recorder did not start')
        tty = self.own_client_tty()
        self.s.tmux('switch-client', '-c', tty, '-t', pane)
        wait(lambda: self.s.tmux('display-message', '-p', '-c', tty, '#{pane_id}') == pane, 'the Client did not move to the recorder')
        # A drop needs the Surface of the new Window. The Client moves before Desktop draws it.
        self.s.wait_rows(lambda rs: self.s.row('topic-window-' + window, rs).get('accessibilityValue') == 'selected',
                         'the Remote App Window did not select the recorder')
        source = self.s.root/"Dropped ' $(file).bin"
        content = bytes(range(256)) * 1024
        source.write_bytes(content)
        (self.s.root/'paste-file').write_text(str(source))

        self.s.act('action', 'client-input', 'Drop Fixture File')
        data = wait(lambda: output.read_bytes() if output.exists() else None, 'the Pane received no paste', seconds=30)
        self.assertTrue(data.startswith(b'\x1b[200~') and data.endswith(b'\x1b[201~'), data)
        words = shlex.split(data[6:-6].decode())
        self.assertEqual(len(words), 1, words)
        uploaded = pathlib.Path(words[0])
        self.assertTrue(uploaded.is_relative_to(self.remote_tmp), 'the pasted path is not on the Host: %s' % uploaded)
        self.assertEqual(uploaded.name, source.name)
        self.assertEqual(uploaded.read_bytes(), content, 'the Host\'s file is not the dropped file')

    @e2e('seam:host')
    def test_a_host_whose_muxify_has_no_server_mode_shows_sessions_only_and_why(self):
        self.use('old')
        expected = 'Topics are unavailable on Fixture: the Host\'s muxify is too old (%s).' % OLD_BUILD
        def note(rs):
            row = self.s.row('topics-unavailable', rs)
            return (row.get('accessibilityLabel', '') + row.get('accessibilityValue', '')) == expected
        # The Host can refuse Topics before the Terminal lists its Sessions.
        def sessions_only(rs):
            return note(rs) and any(key.startswith('session-window-') for key in self.s.ids(rs))
        rs = self.s.wait_rows(sessions_only, 'the Sidebar did not show the Sessions and why Topics are unavailable', seconds=30)
        self.assertFalse(self.s.has('topic-' + self.before_launch, rs), 'a Sessions-only window shows a Topic')
        self.assertTrue(any(r.get('accessibilityIdentifier', '').startswith('session-window-') for r in rs),
                        'a Sessions-only window shows no Session')


if __name__ == '__main__':
    unittest.main()
