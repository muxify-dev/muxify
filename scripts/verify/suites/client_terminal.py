"""ClientVerification exposes fixed terminal actions without taking keyboard focus."""

import os
import pathlib
import shlex
import unittest

from scripts.verify.sandbox import Sandbox, wait, e2e


class ClientTerminal(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.sandbox = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(cls.sandbox.teardown)
        cls.sandbox.app_env['SHELL'] = '/bin/sh'
        cls.sandbox.app_env['MUXIFY_TERMINAL'] = 'not-muxify'
        cls.sandbox.tmux('new-session', '-d', '-s', 'client', '-c', str(cls.sandbox.root), '/bin/sh',
                         ';', 'set-option', '-g', 'default-shell', '/bin/sh',
                         ';', 'set-option', '-g', 'update-environment',
                         'PATH GHOSTTY_BIN_DIR GHOSTTY_RESOURCES_DIR TERMINFO MUXIFY_TERMINAL')
        cls.sandbox.launch()
        wait(lambda: cls.sandbox.tmux_ok('list-clients').returncode == 0, 'app did not start tmux')
        wait(lambda: '@muxify_client_' in cls.sandbox.tmux('show-options', '-s'),
             'Muxify did not register its first Client')

    def clients(self):
        output = self.sandbox.tmux('list-clients', '-F', '#{client_pid}|#{client_tty}|#{client_activity}|#{client_control_mode}')
        return {int(pid): dict(tty=tty, activity=int(activity), control=control)
                for pid, tty, activity, control in (line.split('|') for line in output.splitlines())}

    def markers(self):
        options = self.sandbox.tmux('show-options', '-s')
        return {line.split()[0]: self.sandbox.tmux('show-options', '-sqv', line.split()[0]).split('␟')
                for line in options.splitlines() if line.startswith('@muxify_client_')}

    def pane_command(self, pane, command):
        self.sandbox.tmux('send-keys', '-c', '', '-t', pane, 'C-u')
        self.sandbox.tmux('send-keys', '-c', '', '-l', '-t', pane, command)
        self.sandbox.tmux('send-keys', '-c', '', '-t', pane, 'Enter')

    def marker_of_a_new_client(self, previous):
        """The marker whose value names an attached Client that no marker in `previous` named. An App Window keeps
        its marker option, and writes it again for each Client it attaches."""
        clients = self.clients()
        return next(((key, value) for key, value in self.markers().items()
                     if len(value) == 5 and (key, value[0]) not in previous and int(value[0]) in clients), None)

    def setUp(self):
        previous = {(key, value[0]) for key, value in self.markers().items()}
        self.sandbox.act('action', 'client-input', 'Reattach Client')
        self.option, self.fields = wait(lambda: self.marker_of_a_new_client(previous),
                                       'Muxify did not register its Client')
        self.assertEqual(len(self.fields), 5)
        self.assertEqual(self.fields[4], 'local')
        self.muxify_pid = int(self.fields[0])
        wait(lambda: self.muxify_pid in self.clients(), 'marked Client did not attach')
        self.assertEqual(self.clients()[self.muxify_pid]['tty'], self.fields[1])

    @e2e('seam:terminal')
    def test_terminal_identifies_itself_when_attaching_to_an_existing_server(self):
        session = self.sandbox.tmux('display-message', '-p', '-c', self.fields[1], '#{session_id}')
        self.assertEqual(self.sandbox.tmux('show-environment', '-t', session, 'MUXIFY_TERMINAL'),
                         'MUXIFY_TERMINAL=1')

    @e2e('seam:terminal')
    def test_new_pane_uses_bundled_cli_and_resources(self):
        sandbox, fields = self.sandbox, self.fields
        previous_pane = sandbox.tmux('display-message', '-p', '-c', fields[1], '#{pane_id}')
        sandbox.act('action', 'client-input', 'New Window')
        def new_pane():
            pane = sandbox.tmux('display-message', '-p', '-c', fields[1], '#{pane_id}')
            return pane if pane != previous_pane else None
        pane = wait(new_pane, 'Muxify did not create a Window')

        marker = sandbox.root/'terminal-marker'
        self.pane_command(pane, 'printf \'%s\' "$MUXIFY_TERMINAL" > ' + shlex.quote(str(marker)))
        self.assertEqual(wait(lambda: marker.read_text().strip(), 'Pane did not report its terminal marker'), '1')
        result = sandbox.root/'cli-path'
        self.pane_command(pane, 'command -v muxify > ' + shlex.quote(str(result)))
        cli = wait(lambda: result.read_text().strip(), 'Pane did not resolve muxify')
        self.assertEqual(pathlib.Path(cli).resolve(), (sandbox.app/'Contents/Resources/bin/muxify').resolve())
        variables = sandbox.root/'bin-variables'
        self.pane_command(pane, 'printf \'%s\\n%s\\n\' "$GHOSTTY_BIN_DIR" "$PATH" > ' + shlex.quote(str(variables)))
        bin_dir, path = wait(lambda: variables.read_text().splitlines(), 'Pane did not report its PATH')
        self.assertEqual(pathlib.Path(bin_dir).resolve(), (sandbox.app/'Contents/Resources/bin').resolve())
        app_executables = (sandbox.app/'Contents/MacOS').resolve()
        self.assertNotIn(app_executables, [pathlib.Path(entry).resolve() for entry in path.split(':') if entry], path)
        self.pane_command(pane, 'muxify --help > ' + shlex.quote(str(sandbox.root/'cli-help')))
        help_text = wait(lambda: (sandbox.root/'cli-help').read_text().strip(), 'bundled CLI did not return help')
        self.assertIn('usage: muxify browser open', help_text)
        resources = sandbox.root/'resources'
        self.pane_command(pane, 'printf \'%s\\n%s\\n\' "$GHOSTTY_RESOURCES_DIR" "$TERMINFO" > ' + shlex.quote(str(resources)))
        paths = wait(lambda: resources.read_text().splitlines(), 'Pane did not report Ghostty resources')
        self.assertEqual(pathlib.Path(paths[0]).resolve(), (sandbox.app/'Contents/Resources/ghostty').resolve())
        self.assertEqual(pathlib.Path(paths[1]).resolve(), (sandbox.app/'Contents/Resources/terminfo').resolve())
        self.assertTrue((pathlib.Path(paths[1])/'78/xterm-ghostty').is_file())

    def test_muxify_in_a_pane_never_runs_the_app_on_a_server_that_an_older_build_started(self):
        sandbox = self.sandbox
        # Before the bundled CLI, libghostty gave the tmux client Contents/MacOS in PATH. A client that is
        # not attached gives its PATH to the Pane that new-session makes, and APFS ignores case.
        app_executables = str(sandbox.app/'Contents/MacOS')
        sandbox.tmux('new-session', '-d', '-s', 'older-build', '-c', str(sandbox.root),
                     env=dict(PATH='/usr/bin:/bin:' + app_executables))
        self.addCleanup(sandbox.tmux, 'kill-session', '-t', 'older-build')
        pane = sandbox.tmux('display-message', '-p', '-t', 'older-build:', '#{pane_id}')

        result = sandbox.root/'older-build-muxify'
        self.pane_command(pane, 'printf \'%s\\n%s\\n\' "$PATH" "$(command -v muxify)" > ' + shlex.quote(str(result)))
        path, cli = wait(lambda: (lambda lines: lines if len(lines) == 2 else None)(result.read_text().split('\n')[:2]),
                         'Pane did not resolve muxify')
        self.assertIn(app_executables, path.split(':'), 'the Pane did not get the older build\'s PATH')
        self.assertEqual(cli, '', 'muxify resolved to the app in Contents/MacOS: %s' % os.listdir(app_executables))

    @e2e('seam:terminal')
    def test_marker_names_the_new_client_on_reattach_and_is_removed_on_detach(self):
        sandbox, option, pid = self.sandbox, self.option, self.fields[0]
        sandbox.act('action', 'client-input', 'Reattach Client')
        replacement = wait(lambda: self.marker_of_a_new_client({(option, pid)}), 'replacement Client did not register')
        wait(lambda: pid not in [value[0] for value in self.markers().values()], 'old marker survived reattach')
        socket = sandbox.tmux('display-message', '-p', '#{socket_path}')
        self.assertTrue(pathlib.Path(socket).resolve().is_relative_to(sandbox.root.resolve()))
        sandbox.tmux('detach-client', '-t', replacement[1][1])
        wait(lambda: replacement[0] not in self.markers(), 'marker survived detach')
