"""ClientVerification exposes fixed terminal actions without taking keyboard focus."""

import os
import pathlib
import re
import shlex
import signal
import time
import unittest

from scripts.verify.sandbox import Sandbox, wait, e2e, scaled


class ClientTerminal(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.sandbox = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(cls.sandbox.teardown)
        cls.sandbox.app_env['SHELL'] = '/bin/sh'
        cls.sandbox.app_env['MUXIFY_TERMINAL'] = 'not-muxify'
        # A Session Path row in Go to… gives the Paste Path row its path.
        cls.paste_path = cls.sandbox.root/'projects/pasted'
        cls.paste_path.mkdir(parents=True)
        (cls.sandbox.root/'config/muxify/config.yaml').write_text(
            'sessions:\n  paths:\n    - path: ' + str(cls.sandbox.root/'projects') + '/*\n'
            'command_palettes:\n  - {name: Go to…, keybinding: cmd+p, sources: [topics, sessions]}\n')
        # With a default-command, a new Pane gets no login shell. A login shell reads the user's ~/.profile, which can put
        # another muxify before the one of the app.
        cls.sandbox.tmux('new-session', '-d', '-s', 'client', '-c', str(cls.sandbox.root), '/bin/sh',
                         ';', 'set-option', '-g', 'default-shell', '/bin/sh',
                         ';', 'set-option', '-g', 'default-command', '/bin/sh',
                         ';', 'set-option', '-g', 'update-environment',
                         'PATH GHOSTTY_BIN_DIR GHOSTTY_RESOURCES_DIR TERMINFO MUXIFY_TERMINAL')
        cls.sandbox.launch()
        wait(lambda: cls.sandbox.tmux_ok('list-clients').returncode == 0, 'app did not start tmux')
        wait(lambda: '@muxify_client_' in cls.sandbox.tmux('show-options', '-s'),
             'Muxify did not register its first Client')

    def clients(self):
        """The Terminal's Clients by pid. A Client's name is its tty, when it has one."""
        return {int(pid): dict(name=name, control=control) for pid, name, control in self.sandbox.terminal_clients(
            '#{client_pid}', '#{client_name}', '#{client_control_mode}')}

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
                     if len(value) >= 5 and (key, value[0]) not in previous and int(value[0]) in clients), None)

    @e2e('seam:terminal')
    def test_the_ghostty_surface_attaches_a_client_that_takes_keys_and_runs_the_bundled_muxify(self):
        for name, row in [
            ('the Client marks itself and says MUXIFY_TERMINAL=1 to its Session', self.client_identifies_itself),
            ('Reattach gives the new Client the marker, and a detach removes it', self.reattach_and_detach_move_the_marker),
            ('a new Pane runs the bundled muxify with the bundled Ghostty resources', self.new_pane_uses_the_bundle),
            ('Paste Path types the path at the Pane\'s prompt, without Enter', self.paste_path_types_at_the_prompt),
            ('the Client keeps its width while the Terminal is hidden', self.client_keeps_its_width),
            ('Reattach attaches the Client after a Local Inventory read timed out', self.reattach_after_an_inventory_timeout),
            ('muxify in a Pane never runs the app on a server that an older build started',
             self.muxify_in_a_pane_never_runs_the_app_on_a_server_that_an_older_build_started),
            ('the control on the Pane under the pointer acts on that Pane, not on the active one',
             self.pane_control_acts_on_its_own_pane),
            ('with native Panes, a control client is the App Window\'s Client, and each Pane takes what is typed and pasted into it',
             self.native_panes_take_input),
        ]:
            with self.subTest(name):
                row()

    def pane_control_acts_on_its_own_pane(self):
        sandbox = self.sandbox
        self.attach()
        window = sandbox.tmux('new-window', '-d', '-P', '-F', '#{window_id}', '-t', 'client:', '/bin/sh')
        self.addCleanup(sandbox.tmux_ok, 'kill-window', '-t', window)
        right = sandbox.tmux('split-window', '-d', '-h', '-P', '-F', '#{pane_id}', '-t', window, '/bin/sh')
        sandbox.show(window)
        frame = next(row for row in sandbox.rows() if row.get('accessibilityRole') == 'AXWindow')['accessibilityFrame']
        x, y, width, height = map(float, re.findall(r'-?[\d.]+', frame))
        # AppKit's screen points: y goes up.
        top_right, bottom_right = [x + width * .8, y + height * .8], [x + width * .8, y + height * .3]
        panes = lambda: sandbox.tmux('list-panes', '-t', window, '-F', '#{pane_id}').split()

        def controls(at=top_right, below=float('inf')):
            """The controls show for the point `at`, under the height `below`: the app has read the new layout then."""
            sandbox.act('hover', at=at)
            row = next((row for row in sandbox.rows() if row.get('accessibilityIdentifier') == 'pane-controls'), None)
            return row and float(re.findall(r'-?[\d.]+', row['accessibilityFrame'])[1]) < below
        wait(controls, 'no controls on the Pane under the pointer')
        sandbox.act('snapshot', '', str(sandbox.root/'pane-controls.png'))
        sandbox.act('click', 'pane-zoom')
        state = lambda: sandbox.tmux('display-message', '-p', '-t', window, '#{window_zoomed_flag} #{pane_id}')
        wait(lambda: state() == '1 ' + right, lambda: 'the control did not Zoom its own Pane: %s, not 1 %s' % (state(), right))
        self.assertIn('TerminalSurfaceView', str(sandbox.driver('responder')), 'the click took the Focus from the Terminal')
        sandbox.tmux('resize-pane', '-Z', '-t', right)

        lower = sandbox.tmux('split-window', '-d', '-v', '-P', '-F', '#{pane_id}', '-t', right, '/bin/sh')
        wait(lambda: controls(bottom_right, below=y + height * .6), 'no controls on the new lower Pane')
        sandbox.act('click', 'pane-close')
        wait(lambda: lower not in panes(), lambda: 'the control did not close its own Pane: %s' % panes())
        left = panes()[0]
        self.assertEqual(panes(), [left, right], 'Close stopped another Pane')

        for control in 'pane-split-down', 'pane-split-right':
            before = panes()
            # A split makes its new Pane active, and each click must be on a Pane that is not.
            sandbox.tmux('select-pane', '-t', left)
            wait(controls, 'no controls for ' + control)
            sandbox.act('click', control)
            wait(lambda: len(panes()) == len(before) + 1, lambda: '%s made no Pane: %s' % (control, panes()))
            made = (set(panes()) - set(before)).pop()
            self.assertEqual(panes()[1:3], [right, made], control + ' did not split the Pane under the pointer')

    def native_panes_take_input(self):
        sandbox = self.sandbox
        config = sandbox.root/'config/muxify/config.yaml'
        before = config.read_text()
        def native_marker():
            return next((value for value in self.markers().values() if len(value) == 6 and value[5] == 'control'), None)
        def restore():
            config.write_text(before)
            control = '0' if 'native_panes: false' in before else '1'
            def terminal_again():
                found = any(client['control'] == control for client in self.clients().values())
                if not found:
                    sandbox.act('action', 'client-input', 'Reattach Client')
                return found
            wait(terminal_again, 'the run\'s own Terminal did not come back', step=1.0)
        self.addCleanup(restore)
        window = sandbox.tmux('new-window', '-d', '-P', '-F', '#{window_id}', '-t', 'client:', 'exec cat')
        self.addCleanup(sandbox.tmux_ok, 'kill-window', '-t', window)
        right = sandbox.tmux('split-window', '-h', '-P', '-F', '#{pane_id}', '-t', window, 'exec cat')
        sandbox.tmux('split-window', '-d', '-v', '-t', right, 'printf "lower pane\\n"; exec cat')
        sandbox.set_native_panes(True)

        def reattached():
            # The app reads the Config file a moment after the write, and the next attach takes it. A Reattach removes
            # the marker until the app has read its new Client, so this looks before the next one.
            found = native_marker()
            if not found:
                sandbox.act('action', 'client-input', 'Reattach Client')
            return found
        marker = wait(reattached, 'Muxify did not mark a control client', step=1.0)
        self.assertEqual([marker[0]], [pid for pid, in sandbox.terminal_clients('#{client_pid}')],
                         'the control client is not the only Terminal Client')
        sandbox.show(window)
        sandbox.wait_rows(lambda rs: sandbox.ids(rs).count('native-pane') == 3, 'the three Panes do not show')
        sandbox.act('snapshot', '', str(sandbox.root/'native-panes.png'))

        path = sandbox.root/'native-drop'
        (sandbox.root/'paste-file').write_text(str(path))
        sandbox.act('action', 'client-input', 'Drop Fixture File')
        wait(lambda: str(path) in sandbox.tmux('capture-pane', '-p', '-J', '-t', right),
             lambda: 'the drop did not reach the active Pane: ' + sandbox.tmux('capture-pane', '-p', '-J', '-t', right))

        # Under load, `cat` prints the path after the tty shows the first keys that follow Return, and splits their line.
        sandbox.act('type', text='\r')
        wait(lambda: sandbox.tmux('capture-pane', '-p', '-J', '-t', right).split('\n').count(str(path)) == 2,
             lambda: 'Return did not reach the active Pane: ' + sandbox.tmux('capture-pane', '-p', '-J', '-t', right))
        sandbox.act('type', text='typed-in-pane\r')
        # The tty shows the line once, and `cat` again when Return arrives.
        wait(lambda: sandbox.tmux('capture-pane', '-p', '-t', right).split('\n').count('typed-in-pane') == 2,
             lambda: 'the keys did not reach the active Pane: ' + sandbox.tmux('capture-pane', '-p', '-J', '-t', right))

    def muxify_in_a_pane_never_runs_the_app_on_a_server_that_an_older_build_started(self):
        sandbox = self.sandbox
        # Before the bundled CLI, libghostty gave the tmux client Contents/MacOS in PATH. A client that is
        # not attached gives its PATH to the Pane that new-session makes, and APFS ignores case. The shell reads no
        # startup file, because the user's ~/.profile can take that folder out of PATH.
        app_executables = str(sandbox.app/'Contents/MacOS')
        sandbox.tmux('new-session', '-d', '-s', 'older-build', '-c', str(sandbox.root), '/bin/zsh -f',
                     env=dict(PATH='/usr/bin:/bin:' + app_executables))
        self.addCleanup(sandbox.tmux, 'kill-session', '-t', 'older-build')
        pane = sandbox.tmux('display-message', '-p', '-t', 'older-build:', '#{pane_id}')

        result = sandbox.root/'older-build-muxify'
        self.pane_command(pane, 'printf \'%s\\n%s\\n\' "$PATH" "$(command -v muxify)" > ' + shlex.quote(str(result)))
        path, cli = wait(lambda: (lambda lines: lines if len(lines) == 2 else None)(result.read_text().split('\n')[:2]),
                         'Pane did not resolve muxify')
        self.assertIn(app_executables, path.split(':'), 'the Pane did not get the older build\'s PATH')
        self.assertEqual(cli, '', 'muxify resolved to the app in Contents/MacOS: %s' % os.listdir(app_executables))

    def attach(self):
        """Attaches a new Client with Reattach Client, and returns its marker option and the marker's fields:
        pid, name, …, 'local', and 'control' for a control client. Each row starts from its own Client, so no row depends on the Client of another."""
        previous = {(key, value[0]) for key, value in self.markers().items()}
        self.sandbox.act('action', 'client-input', 'Reattach Client')
        option, fields = wait(lambda: self.marker_of_a_new_client(previous), 'Muxify did not register its Client')
        wait(lambda: int(fields[0]) in self.clients(), 'the marked Client did not attach')
        return option, fields

    def client_identifies_itself(self):
        _, fields = self.attach()
        self.assertEqual(fields[4], 'local')
        expected = '0' if os.environ.get('MUXIFY_VERIFY_NATIVE_PANES') == '0' else '1'
        self.assertEqual(self.clients()[int(fields[0])]['control'], expected)
        self.assertEqual(self.clients()[int(fields[0])]['name'], fields[1])
        session = self.sandbox.tmux('display-message', '-p', '-c', fields[1], '#{session_id}')
        self.assertEqual(self.sandbox.tmux('show-environment', '-t', session, 'MUXIFY_TERMINAL'), 'MUXIFY_TERMINAL=1')

    def reattach_and_detach_move_the_marker(self):
        sandbox = self.sandbox
        option, fields = self.attach()
        sandbox.act('action', 'client-input', 'Reattach Client')
        replacement = wait(lambda: self.marker_of_a_new_client({(option, fields[0])}), 'the replacement Client did not register')
        wait(lambda: fields[0] not in [value[0] for value in self.markers().values()], 'the old marker survived Reattach')
        socket = sandbox.tmux('display-message', '-p', '#{socket_path}')
        self.assertTrue(pathlib.Path(socket).resolve().is_relative_to(sandbox.root.resolve()))
        sandbox.tmux('detach-client', '-t', replacement[1][1])
        wait(lambda: replacement[0] not in self.markers(), 'the marker survived the detach')

    def new_pane_uses_the_bundle(self):
        sandbox = self.sandbox
        _, fields = self.attach()
        previous_pane = sandbox.tmux('display-message', '-p', '-c', fields[1], '#{pane_id}')
        sandbox.act('action', 'client-input', 'New Window')
        def new_pane():
            pane = sandbox.tmux('display-message', '-p', '-c', fields[1], '#{pane_id}')
            return pane if pane != previous_pane else None
        pane = wait(new_pane, 'Muxify did not create a Window')
        self.addCleanup(sandbox.tmux_ok, 'kill-pane', '-t', pane)
        report = sandbox.root/'bundle-report'
        self.pane_command(pane, 'printf \'%s\\n\' "$MUXIFY_TERMINAL" "$(command -v muxify)" "$GHOSTTY_BIN_DIR" "$PATH" '
                                '"$GHOSTTY_RESOURCES_DIR" "$TERMINFO" > ' + shlex.quote(str(report)) + '.tmp; '
                                'muxify --help >> ' + shlex.quote(str(report)) + '.tmp; '
                                'mv ' + shlex.quote(str(report)) + '.tmp ' + shlex.quote(str(report)))
        terminal, cli, bin_dir, path, resources, terminfo, *help_text = wait(
            lambda: report.read_text().splitlines(), 'the Pane did not report its terminal')
        self.assertEqual(terminal, '1')
        bundled = (sandbox.app/'Contents/Resources').resolve()
        self.assertEqual(pathlib.Path(cli).resolve(), bundled/'bin/muxify')
        self.assertEqual(pathlib.Path(bin_dir).resolve(), bundled/'bin')
        app_executables = (sandbox.app/'Contents/MacOS').resolve()
        self.assertNotIn(app_executables, [pathlib.Path(entry).resolve() for entry in path.split(':') if entry], path)
        self.assertIn('usage: muxify browser open', '\n'.join(help_text))
        self.assertEqual(pathlib.Path(resources).resolve(), bundled/'ghostty')
        self.assertEqual(pathlib.Path(terminfo).resolve(), bundled/'terminfo')
        self.assertTrue((pathlib.Path(terminfo)/'78/xterm-ghostty').is_file())

    def paste_path_types_at_the_prompt(self):
        sandbox = self.sandbox
        self.attach()
        session = sandbox.tmux('new-session', '-d', '-P', '-F', '#{session_id}', '-s', 'paste', '-c', str(sandbox.root), '/bin/sh')
        self.addCleanup(sandbox.tmux_ok, 'kill-session', '-t', session)
        window = sandbox.tmux('display-message', '-p', '-t', session + ':', '#{window_id}')
        sandbox.show(window)
        pane = sandbox.tmux('display-message', '-p', '-t', window, '#{pane_id}')
        wait(lambda: sandbox.tmux('capture-pane', '-p', '-t', pane).strip(), 'the shell in the paste Session did not start')
        key = 'palette-row-session-path:' + str(self.paste_path)
        sandbox.open_palette('Go to…')
        # Session Path rows follow the folders a moment after the palette opens, so the query is typed again.
        wait(lambda: sandbox.has(key, sandbox.type_query('projects/pasted')), 'Go to… has no row ' + key)
        sandbox.act('action', key, 'Paste Path')
        sandbox.wait_rows(lambda rs: not sandbox.has('palette-search', rs), 'the palette did not close after Paste Path')
        path = str(self.paste_path)
        wait(lambda: path in sandbox.tmux('capture-pane', '-p', '-t', pane), 'Paste Path did not type the path in the Pane')
        # absence: the path gets no Enter, so the shell runs nothing and the path stays at the prompt.
        time.sleep(scaled(2))
        screen = sandbox.tmux('capture-pane', '-p', '-t', pane)
        self.assertTrue([line for line in screen.splitlines() if line.strip()][-1].rstrip().endswith(path),
                        'the path is not waiting at the prompt: %r' % screen)

    def client_keeps_its_width(self):
        sandbox = self.sandbox
        self.attach()
        # The Terminal hides only beside a Browser. One tmux call, so the app never reads the Window without it.
        window = sandbox.tmux('new-window', '-d', '-P', '-F', '#{window_id}', '-t', 'client:', '-n', 'width', '/bin/sh',
                              *[arg for option, value in [('@muxify_tabs', 'data:text/html,width'),
                                                          ('@muxify_active_tab', '0'), ('@muxify_browser', 'on')]
                                for arg in (';', 'set-option', '-w', '-t', 'client:width', option, value)])
        self.addCleanup(sandbox.tmux_ok, 'kill-window', '-t', window)
        sandbox.show(window)
        sandbox.wait_rows(lambda rs: sandbox.has('terminal-panel', rs) and sandbox.has('browser-panel', rs),
                          'the Window does not show its Terminal and its Browser')
        width = lambda: [columns for columns, in sandbox.terminal_clients('#{client_width}')]
        last = [None]
        def steady():
            """The width when it is the same as one read before, so the Client is done with a resize."""
            now, previous = width(), last[0]
            last[0] = now
            return now if now and now == previous else None
        before = wait(steady, 'the Client width did not settle', step=1.0)
        sandbox.act('press', 'toggle-terminal')
        sandbox.wait_rows(lambda rs: not sandbox.has('terminal-panel', rs), 'the Terminal toggle did not hide the Terminal')
        # absence: tmux does not resize the Client while the Terminal is hidden.
        time.sleep(scaled(2))
        self.assertEqual(width(), before, 'tmux resized the Client while the Terminal is hidden')
        sandbox.act('press', 'toggle-terminal')
        sandbox.wait_rows(lambda rs: sandbox.has('terminal-panel', rs), 'the Terminal toggle did not show the Terminal again')
        # absence: tmux does not resize the Client when the Terminal comes back.
        time.sleep(scaled(2))
        self.assertEqual(width(), before, 'tmux resized the Client when the Terminal came back')

    def reattach_after_an_inventory_timeout(self):
        sandbox = self.sandbox
        self.attach()
        socket = sandbox.tmux('display-message', '-p', '#{socket_path}')
        self.assertTrue(pathlib.Path(socket).resolve().is_relative_to(sandbox.root.resolve()))
        server = int(sandbox.tmux('display-message', '-p', '#{pid}'))
        for client in self.clients().values():
            sandbox.tmux('detach-client', '-t', client['name'])
        sandbox.wait_rows(lambda rs: any(r.get('accessibilityLabel') == 'Reattach' for r in rs),
                          'the detached Client has no Reattach button')
        os.kill(server, signal.SIGSTOP)
        try:
            sandbox.wait_rows(lambda rs: 'timed out' in sandbox.row('header-environment-selector', rs).get('accessibilityHelp', ''),
                              'the Local Inventory read did not time out')
        finally:
            os.kill(server, signal.SIGCONT)
        sandbox.act('press', 'Reattach')
        wait(self.clients, 'the Terminal Client did not attach after the Local Inventory read timed out')

