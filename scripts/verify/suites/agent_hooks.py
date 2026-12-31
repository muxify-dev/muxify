"""An Agent's hooks reach the app (ADR 0004, ADR 0110, ADR 0112): one check, with one row for each hook kind and Agent.

The fixture has three kinds of Agent Pane in one sandbox:

- Two real Codex TUIs of one Codex daemon, with the checkout's `extensions/codex/muxify-status.sh` as their hook. Codex
  talks to a provider on 127.0.0.1:1, so no prompt leaves the Mac. Without the Codex CLI, their rows skip.
- A Claude Code Pane, `sleep 600` with the options of a Claude Code Agent and a copy of the Claude Code fixture as its
  Transcript. The row runs `extensions/claude/muxify-approval.sh` itself, as Claude Code runs the hook.
- A fake Codex TUI: a program named `codex` whose title names a conversation, with a copy of the Codex fixture as its
  Transcript. Its row runs the Codex hooks with the `TMUX_PANE` of another Pane, as a hook of the Codex daemon does.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.agent_hooks
"""

import json
import os
import pathlib
import re
import shlex
import shutil
import subprocess
import time
import unittest
import uuid

from scripts.verify.sandbox import PATH, REPO, Sandbox, wait, e2e
from scripts.verify.approval_hooks import (
    ALLOW, CLI_FOLDER, CODEX_CONVERSATION, CODEX_FIXTURE, CODEX_HOOK, CODEX_STATUS, CONVERSATION, FIXTURE, 
    codex_payload, finish, payload, start_hook)


class AgentHooks(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = s = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(s.teardown)
        cls.home = s.root/'home'
        cls.codex_home = cls.home/'.codex'
        cls.codex_home.mkdir(parents=True)
        s.env['HOME'] = s.app_env['HOME'] = str(cls.home)
        (s.root/'config/muxify/config.yaml').write_text('sidebar:\n  agents_scope: all\nchat_view:\n  open_agents: true\n')
        cls.away = s.tmux('new-session', '-d', '-P', '-F', '#{pane_id}', '-s', 'codex-agents', '-n', 'away', '/bin/sh')
        cls.make_claude_pane()
        cls.make_fake_codex_pane()
        cls.codex = shutil.which('codex', path=PATH)
        if cls.codex:
            cls.start_codex()
        s.launch(['-sidebarVisible', 'YES', '-sessionsVisible', 'YES', '-agentsVisible', 'YES',
                  '-sidebarWorkView', 'Sessions'])
        wait(lambda: s.terminal_clients(), 'the app attached no tmux client')

    @classmethod
    def make_claude_pane(cls):
        s = cls.s
        folder = s.root/'transcripts'
        folder.mkdir()
        cls.claude_transcript = folder/(CONVERSATION + '.jsonl')
        cls.claude_transcript.write_bytes(FIXTURE.read_bytes())
        cls.claude = s.tmux('new-session', '-d', '-P', '-F', '#{pane_id}', '-s', 'claude', '-x', '160', '-y', '40', 'sleep 600')
        cls.claude_window = s.tmux('display-message', '-p', '-t', cls.claude, '#{window_id}')
        for option, value in [('@muxify_agent', 'claude'), ('@muxify_agent_status', 'working'),
                              ('@muxify_agent_conversation', CONVERSATION),
                              ('@muxify_agent_transcript', str(cls.claude_transcript))]:
            s.tmux('set-option', '-p', '-t', cls.claude, option, value)
        # The Claude hook finds the Debug app's own `muxify` first on its PATH, with the app's state folder.
        cls.claude_env = dict(s.env, PATH=str(CLI_FOLDER) + os.pathsep + s.env.get('PATH', ''))
        cls.claude_env.pop('TMUX', None)
        cls.claude_env.pop('TMUX_PANE', None)

    @classmethod
    def make_fake_codex_pane(cls):
        s = cls.s
        cls.fake_transcript = cls.codex_home/'sessions/2026/11/30'/('rollout-2026-11-30T08-00-00-%s.jsonl' % CODEX_CONVERSATION)
        cls.fake_transcript.parent.mkdir(parents=True)
        cls.fake_transcript.write_bytes(CODEX_FIXTURE.read_bytes())
        # tmux names a Pane's command after its process, so the fake TUI is a program built with that name. A copy of
        # /bin/sleep does not run: macOS kills a copied system binary.
        (s.root/'bin').mkdir()
        fake = s.root/'bin/codex'
        subprocess.run(['cc', '-x', 'c', '-o', str(fake), '-'], input=b'#include <unistd.h>\nint main(void) { sleep(600); return 0; }\n',
                       check=True, timeout=60)
        cls.fake = s.tmux('new-session', '-d', '-P', '-F', '#{pane_id}', '-s', 'fake-codex', '-x', '160', '-y', '40',
                          'exec %s 600' % fake)
        cls.fake_window = s.tmux('display-message', '-p', '-t', cls.fake, '#{window_id}')
        s.tmux('select-pane', '-t', cls.fake, '-T', CODEX_CONVERSATION + ' | codex')
        socket = s.tmux('display-message', '-p', '#{socket_path}')
        # The Codex daemon gives its hooks the TMUX_PANE of another Pane than the conversation's.
        cls.daemon_env = dict(s.env, PATH=str(CLI_FOLDER) + os.pathsep + s.env.get('PATH', ''),
                              TMUX='%s,1,0' % socket, TMUX_PANE=cls.away)

    @classmethod
    def start_codex(cls):
        s = cls.s
        # Cleanups run last in, first out: Codex's daemon stops before the Sandbox's sweep.
        cls.addClassCleanup(cls.stop_daemon)
        cls.codex_env = dict(
            HOME=str(cls.home), CODEX_HOME=str(cls.codex_home),
            PATH=PATH, TERM='xterm-256color',
            XDG_STATE_HOME=s.env['XDG_STATE_HOME'], TMUX_TMPDIR=s.env['TMUX_TMPDIR'],
            OPENAI_API_KEY='verify-not-a-real-key',
            HTTP_PROXY='http://127.0.0.1:1', HTTPS_PROXY='http://127.0.0.1:1',
            ALL_PROXY='http://127.0.0.1:1', NO_PROXY='127.0.0.1,localhost')
        package = pathlib.Path(cls.codex).resolve().parent.parent
        cached = pathlib.Path(os.environ.get('CODEX_HOME', str(pathlib.Path.home()/'.codex')))/'packages/app-server-daemon/current'
        source = package if (package/'codex-package.json').is_file() else cached.resolve()
        if (source/'bin/codex').is_file():
            daemon = cls.codex_home/'packages/app-server-daemon'
            daemon.mkdir(parents=True)
            (daemon/'current').symlink_to(source, target_is_directory=True)
        (cls.codex_home/'config.toml').write_text('''model = "verify"
model_provider = "verify"
check_for_update_on_startup = false
[tui]
terminal_title = ["thread-id", "app-name"]
[model_providers.verify]
name = "Verification only"
base_url = "http://127.0.0.1:1/v1"
wire_api = "responses"
request_max_retries = 0
stream_max_retries = 0
[projects.%s]
trust_level = "trusted"
''' % json.dumps(str(s.root)))
        cls.extension = s.root/'muxify-status.sh'
        shutil.copyfile(REPO/'extensions/codex/muxify-status.sh', cls.extension)
        (cls.codex_home/'hooks.json').write_text(json.dumps(dict(hooks={
            event: [dict(hooks=[dict(type='command', command='/bin/sh '+shlex.quote(str(cls.extension)))])]
            for event in ['SessionStart', 'UserPromptSubmit']
        })))
        cls.panes = []
        cls.titles = []
        cls.conversations = []
        for name in ['one', 'two']:
            pane = s.tmux('new-window', '-d', '-P', '-F', '#{pane_id}', '-t', 'codex-agents',
                          '-n', name, '-c', str(s.root), '/bin/sh')
            cls.panes.append(pane)
            s.tmux('pipe-pane', '-O', '-t', pane, 'cat > '+shlex.quote(str(s.root/'logs'/('codex-'+name+'.bin'))))
            command = ['env', '-i', *[key+'='+value for key, value in cls.codex_env.items()],
                       cls.codex, '--no-alt-screen', '-C', str(s.root)]
            s.tmux('send-keys', '-t', pane, shlex.join(command), 'Enter')
            if name == 'one':
                wait(lambda: 'Hooks need review' in s.tmux('capture-pane', '-p', '-t', pane),
                     'Codex did not ask to trust the isolated Extension')
                cls.choose_trust_all(pane)
                wait(lambda: (cls.codex_home/'config.toml').read_text().count('trusted_hash') == 2,
                     'Codex did not save trust for the two isolated Extension hooks')
            def ready():
                title = s.tmux('display-message', '-p', '-t', pane, '#{pane_title}')
                return title if re.match(r'^[0-9a-f-]{29}\.\.\. \| codex$', title) else None
            title = wait(ready, 'Codex did not publish its conversation in its title; see logs/codex-'+name+'.bin', 30)
            cls.titles.append(title)
            s.tmux('send-keys', '-t', pane, '-l', '/status')
            wait(lambda: '/status' in s.tmux('capture-pane', '-p', '-t', pane), 'Codex did not read /status')
            s.tmux('send-keys', '-t', pane, 'Enter')
            def conversation():
                screen = s.tmux('capture-pane', '-p', '-t', pane, '-S', '-200')
                (s.root/'logs'/('codex-'+name+'-status.txt')).write_text(screen)
                matches = re.findall(r'\b'+re.escape(title[:29])+r'[0-9a-f]{7}\b', screen)
                if not matches and 'Session status' in screen:
                    # Codex 0.177 shows /status as a panel with tabs, and only its Session tab has the ID.
                    s.tmux('send-keys', '-t', pane, 'Right')
                return matches[0] if matches else None
            cls.conversations.append(wait(conversation, 'Codex /status did not show its full conversation ID'))
            if 'esc close' in s.tmux('capture-pane', '-p', '-t', pane):
                s.tmux('send-keys', '-t', pane, 'Escape')
                wait(lambda: 'esc close' not in s.tmux('capture-pane', '-p', '-t', pane), 'Codex did not close /status')
        daemon_pid = json.loads((cls.codex_home/'app-server-daemon/daemon.pid').read_text())['pid']
        command = subprocess.check_output(['ps', '-p', str(daemon_pid), '-o', 'command='], text=True)
        assert '--managed-daemon' in command, command
        (s.root/'logs/runtime.json').write_text(json.dumps(dict(
            daemon_pid=daemon_pid, panes=cls.panes, titles=cls.titles, conversations=cls.conversations)))

    @classmethod
    def choose_trust_all(cls, pane):
        """Codex draws the prompt and then discards the keys that wait, so no early key confirms it. So this presses
        until the mark is on `Trust all and continue`, and confirms only then."""
        pressed = 0
        def marked():
            nonlocal pressed
            mark = re.search(r'› ([123])\. ', cls.s.tmux('capture-pane', '-p', '-t', pane))
            if mark and mark[1] != '2' and time.monotonic() - pressed > 1:
                cls.s.tmux('send-keys', '-t', pane, 'Down' if mark[1] == '1' else 'Up')
                pressed = time.monotonic()
            return mark and mark[1] == '2'
        wait(marked, 'the trust prompt of Codex did not take a key')
        cls.s.tmux('send-keys', '-t', pane, 'Enter')

    @classmethod
    def stop_daemon(cls):
        """Stops the app-server daemon that Codex starts for this CODEX_HOME, through Codex's own command, then by
        the PID it recorded. The daemon ignores SIGTERM for longer than the Sandbox waits."""
        try:
            pid = json.loads((cls.codex_home/'app-server-daemon/daemon.pid').read_text())['pid']
        except (FileNotFoundError, ValueError, KeyError):
            return
        environment = dict(cls.s.env, HOME=str(cls.home), CODEX_HOME=str(cls.codex_home))
        try:
            subprocess.run([cls.codex, 'app-server', 'daemon', 'stop'], env=environment, capture_output=True, timeout=30)
        except subprocess.TimeoutExpired:
            pass
        if subprocess.run(['ps', '-p', str(pid), '-o', 'command='], capture_output=True, text=True).stdout.count('--managed-daemon'):
            cls.s._terminate([pid])

    @e2e('seam:agent-hooks')
    def test_each_agents_hooks_reach_the_app(self):
        """Each row makes the state it needs and its clean-ups run when it ends, so no row depends on another row or
        check."""
        for row in [self.claude_approval_is_held_as_a_card_and_allow_answers_the_hook,
                    self.codex_approval_from_the_daemon_shows_in_the_pane_of_its_conversation,
                    self.codex_status_hooks_of_two_daemon_clients_reach_their_own_panes,
                    self.the_real_codex_daemon_runs_the_status_hook_for_its_conversation_only]:
            with self.subTest(row.__name__):
                try:
                    row()
                finally:
                    self.doCleanups()

    # Approvals: the hook waits while a Chat View shows the conversation, and the card's answer is its decision.

    def show_chat_view(self, window, conversation):
        self.s.show(window)
        self.s.show_chat_view(seconds=30)
        self.s.wait_rows(lambda rs: self.s.has('chat-view', rs) and self.s.has('chat-status', rs), 'the Chat View did not show')
        # The Chat View holds the hooks once its subscription has a presence file.
        folder = self.s.root/'run/watching'
        wait(lambda: folder.exists() and any(name.startswith(conversation + '.') for name in os.listdir(folder)),
             'the Chat View holds no presence file of the conversation')
        self.s.wait_rows(lambda rs: not self.s.has('approval-card', rs), 'a card of an earlier check stayed')

    def held(self, process):
        # A row that fails while the hook waits must not leave its card to the next row.
        self.addCleanup(lambda: process.poll() is None and (process.kill(), process.wait()))
        return process

    def claude_approval_is_held_as_a_card_and_allow_answers_the_hook(self):
        self.show_chat_view(self.claude_window, CONVERSATION)
        command = 'touch %s' % (self.s.root/('x-' + uuid.uuid4().hex[:8]))
        process = self.held(start_hook(self.claude_env, payload(command, self.claude_transcript, self.s.root)))
        def title(rs):
            row = self.s.row('approval-title', rs)
            return row.get('accessibilityLabel', '') + row.get('accessibilityValue', '')
        # A dump can come between the frame that draws the card's options and the one that draws its title.
        self.s.wait_rows(lambda rs: self.s.has('approval-option-allow', rs) and 'Allow Bash: ' + command in title(rs),
                         lambda: 'the Approval did not show as a card titled with its command: the title is %r'
                         % title(self.s.rows()), seconds=10)
        self.s.act('press', 'approval-option-allow')
        output, _ = finish(process, 5)
        self.assertEqual(output, ALLOW)
        self.s.wait_rows(lambda rs: not self.s.has('approval-card', rs), 'the card stayed after its answer', seconds=5)

    def codex_status(self, event):
        """Runs the Codex status hook as the daemon does, so the report names the conversation and its Transcript."""
        body = dict(session_id=CODEX_CONVERSATION, transcript_path=str(self.fake_transcript), hook_event_name=event)
        subprocess.run(['/bin/sh', str(CODEX_STATUS)], input=json.dumps(body).encode(), env=self.daemon_env,
                       check=True, timeout=10)

    def append_codex(self, *records):
        with self.fake_transcript.open('a') as file:
            for record in records:
                file.write(json.dumps(dict(timestamp=time.strftime('%Y-%m-%dT%H:%M:%S.000Z', time.gmtime()), **record)) + '\n')

    def codex_approval_from_the_daemon_shows_in_the_pane_of_its_conversation(self):
        self.codex_status('UserPromptSubmit')
        self.show_chat_view(self.fake_window, CODEX_CONVERSATION)
        command = 'touch %s' % (self.s.root/('c-' + uuid.uuid4().hex[:8]))
        # The Codex records of a user prompt and the shell call that waits for the Approval.
        call = 'call_check' + uuid.uuid4().hex[:12]
        self.append_codex(dict(type='event_msg', payload=dict(type='user_message', message='run ' + command)),
                          dict(type='response_item', payload=dict(type='function_call', name='exec_command', call_id=call,
                                                                  arguments=json.dumps(dict(cmd=command)))))
        self.addCleanup(self.append_codex, dict(type='response_item', payload=dict(type='function_call_output',
                                                                                   call_id=call, output='')))
        self.codex_status('PermissionRequest')
        process = subprocess.Popen(['/bin/sh', str(CODEX_HOOK)], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, env=self.daemon_env)
        process.stdin.write(json.dumps(codex_payload(command, self.fake_transcript, self.s.root)).encode())
        process.stdin.close()
        self.held(process)
        # The title shows a command of up to 80 characters; the body has a longer one whole.
        def text(rs):
            return ''.join(self.s.row(key, rs).get(part, '') for key in ('approval-title', 'approval-body')
                           for part in ('accessibilityLabel', 'accessibilityValue'))
        self.s.wait_rows(lambda rs: self.s.has('approval-option-terminal', rs) and command in text(rs),
                         lambda: 'the Codex Approval did not show as a card that names the command of its hook: %r'
                         % text(self.s.rows()), seconds=10)
        self.s.act('press', 'approval-option-terminal')
        output, _ = finish(process, 5)
        self.assertEqual(output, '', '"Answer in Terminal" made a decision')
        self.s.wait_rows(lambda rs: not self.s.has('chat-view', rs), '"Answer in Terminal" did not show the Terminal View')

    # Status: the Codex daemon's hooks name a conversation; the app joins it to the TUI whose title names it.

    def need_codex(self):
        if not self.codex:
            self.skipTest('Codex CLI is not installed')

    def report(self, conversation, event, **fields):
        payload = dict(session_id=conversation, hook_event_name=event, cwd=str(self.s.root), **fields)
        result = subprocess.run(['/bin/sh', str(self.extension)], input=json.dumps(payload),
                                env=self.codex_env, capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, '', 'The Extension must not add text to the Agent context')

    def codex_panes_with_no_status(self):
        for pane, title, conversation in zip(self.panes, self.titles, self.conversations):
            self.s.tmux('select-pane', '-t', pane, '-T', title)
            self.report(conversation, 'SessionStart')
        self.wait_statuses([None, None])

    def wait_statuses(self, statuses):
        expected = ['Codex — '+(status or 'no status yet') for status in statuses]
        self.s.wait_rows(
            lambda rs: all(self.s.row('agent-'+pane, rs).get('accessibilityHelp', '').split(',')[0] == help_text
                           for pane, help_text in zip(self.panes, expected)),
            lambda: 'Codex Agent Status does not match %r; Agent rows: %r' % (statuses, [
                (r.get('accessibilityIdentifier'), r.get('accessibilityHelp')) for r in self.s.rows()
                if r.get('accessibilityIdentifier', '').startswith('agent')]))
        result = subprocess.run([str(self.s.app/'Contents/Resources/bin/muxify'), 'agent', 'list', '--json'], env=self.s.env,
                                capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr)
        agents = {row['pane_id']: row['agent'] for row in json.loads(result.stdout)['agents']}
        for pane, status in zip(self.panes, statuses):
            self.assertEqual(agents[pane].get('status'), status)

    def codex_status_hooks_of_two_daemon_clients_reach_their_own_panes(self):
        self.need_codex()
        self.codex_panes_with_no_status()
        self.assertNotEqual(self.conversations[0], self.conversations[1])
        self.report(self.conversations[0], 'UserPromptSubmit')
        self.report(self.conversations[1], 'PermissionRequest')
        self.wait_statuses(['working', 'blocked'])
        self.report(self.conversations[0], 'Stop')
        self.wait_statuses(['done', 'blocked'])

    def the_real_codex_daemon_runs_the_status_hook_for_its_conversation_only(self):
        self.need_codex()
        self.codex_panes_with_no_status()
        report = self.home/'.local/state/muxify/codex'/(self.conversations[0]+'.json')
        report.unlink(missing_ok=True)
        prompt = 'Verify the local provider connection only %s.' % uuid.uuid4().hex[:6]
        # Codex can treat Enter after a burst of keys as a newline in the paste, even after it drew the text.
        self.s.tmux('set-buffer', '-b', 'prompt', prompt)
        self.s.tmux('paste-buffer', '-b', 'prompt', '-d', '-p', '-t', self.panes[0])
        wait(lambda: prompt in self.s.tmux('capture-pane', '-p', '-t', self.panes[0]),
             'Codex did not read the verification prompt')
        self.s.tmux('send-keys', '-t', self.panes[0], 'Enter')
        def working_report():
            record = json.loads(report.read_text())
            return record if record.get('status') == 'working' else None
        record = wait(working_report, lambda: 'The real Codex daemon did not run the Extension for its prompt\n'
                      + self.s.tmux('capture-pane', '-p', '-t', self.panes[0]))
        transcript = pathlib.Path(record.pop('transcript'))
        self.assertIsInstance(record.pop('at'), float)
        self.assertIn(record.pop('event'), ('UserPromptSubmit', 'PreToolUse', 'PostToolUse'))
        self.assertEqual(record, dict(version=1, conversation=self.conversations[0], status='working'))
        self.assertTrue(transcript.is_file() and transcript.name.endswith('-'+self.conversations[0]+'.jsonl'), transcript)
        self.assertTrue(transcript.resolve().is_relative_to(self.codex_home.resolve()), transcript)
        self.wait_statuses(['working', None])


if __name__ == '__main__':
    unittest.main()
