"""One isolated Muxify verify run: its own tmux server, Config, state and app copy.

Every tmux command goes through `Sandbox.tmux`, which always names the
sandbox socket with -S, so no script built on this can reach the user's
default tmux server. The Debug app copy runs the TestDriver
(Sources/Muxify/App/TestDriver.swift), which refuses to start unless its
TMUX_TMPDIR lies inside this sandbox.

Each run gets the root BASE/<suite>/<run-id>/ and an owner file that names the
process that owns it. The app copy gets the bundle id of a slot that no live
run of the suite holds (`claim_bundle_id`). A new Sandbox first sweeps the
roots whose owner is gone, so a run that was killed with -9 leaves nothing
behind for long. Under run.py,
teardown first copies the app logs to the evidence folder of the run, which
nothing deletes.
"""

import fcntl
import itertools
import json
import math
import os
import pathlib
import re
import shutil
import signal
import subprocess
import sys
import time
import urllib.parse
import uuid

from scripts import known_flakes
from scripts.verify import budget

REPO = pathlib.Path(__file__).resolve().parents[2]
# The tools every run finds, the same on every Mac. The developer's own PATH puts wrappers and version managers first,
# and a check then runs another binary than the one it was written for, as a `codex` wrapper that adds --no-daemon did.
PATH = '/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin'
DEBUG_APP = REPO/'build/Build/Products/Debug/Muxify.app'
LSREGISTER = ('/System/Library/Frameworks/CoreServices.framework/Frameworks/'
              'LaunchServices.framework/Support/lsregister')
BASE = pathlib.Path('/tmp/muxify-verify')
RUN_ID = re.compile(r'^\d{8}-\d{6}-[0-9a-f]{6}$')
OWNER = 'owner.json'
# One lock file for each bundle id slot. The name starts with a dot, so the sweep never takes it for a suite's folder.
SLOTS = BASE/'.slots'
# A run writes its owner file just after it makes its root. A root without one
# is a run that died in that gap, or what a hand left; it is swept after this
# many seconds, so the sweep cannot race a run that is starting.
OWNERLESS_GRACE = 60
# run.py names a folder in build/verify/runs/ here; teardown copies the app logs of its own run into it.
EVIDENCE = 'MUXIFY_VERIFY_EVIDENCE'
# The longest the app holds a dump wait whose dump has not changed. A predicate can read tmux or a file beside the
# rows, so it looks again at least this often.
UNCHANGED_HOLD = .5


def time_scale(environment):
    """The scale that `environment` sets with MUXIFY_VERIFY_TIME_SCALE, as MUXIFY_TEST_TIME_SCALE sets the Swift tests'.
    Unset, empty, not a number or below 1 means 1, so a run on a quiet Mac fails fast."""
    try:
        scale = float(environment.get('MUXIFY_VERIFY_TIME_SCALE', '').strip())
    except ValueError:
        return 1.0
    return scale if math.isfinite(scale) and scale >= 1 else 1.0


TIME_SCALE = time_scale(os.environ)


def scaled(seconds):
    """`seconds` times the time scale: every deadline and quiet period of the harness, and a bound on elapsed time where
    speed is what the check proves. `wait`, `wait_rows`, the driver and tmux_ok scale the seconds that they take."""
    return seconds * TIME_SCALE


def claim_bundle_id(name):
    """Takes the lowest slot of suite `name` that no live run holds, and returns its bundle id and the open lock file.

    macOS keeps records for each bundle id it sees and never deletes them: nehelper keeps a Local Network rule for
    each one and rebuilds them all on every app install. So app copies reuse the ids of a few slots instead of
    getting a new id for each run. The lock holds the slot until the file is closed or the process exits, so two
    live copies never share an id. The id starts clean, with no defaults or Library folders from its last run.
    """
    SLOTS.mkdir(parents=True, exist_ok=True)
    for slot in itertools.count():
        lock = open(SLOTS/('%s.%d' % (name, slot)), 'w')
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            lock.close()
            continue
        bundle_id = 'dev.muxify.verify.%s.%d' % (name, slot)
        subprocess.run(['defaults', 'delete', bundle_id], capture_output=True)
        for folder in ('Caches', 'HTTPStorages', 'WebKit'):
            shutil.rmtree(pathlib.Path.home()/'Library'/folder/bundle_id, ignore_errors=True)
        return bundle_id, lock


def new_run_id():
    return time.strftime('%Y%m%d-%H%M%S') + '-' + uuid.uuid4().hex[:6]


def known_flake(**fields):
    """Records a flake that no fix has ended yet, at the check that shows it, or at the harness function that raises
    it for any check: @known_flake(symptom=..., cause=..., certainty=..., remedy=..., reruns=..., seen=...). The fields
    are in scripts/known_flakes.py. run.py prints the record when the check fails, and lets a FLAKY verdict pass the
    gate only when the failure matches the symptom and the check passed within `reruns`. `make test` lints it."""
    wrong = known_flakes.problems_of(fields)
    if wrong:
        raise ValueError('known_flake: %s' % '; '.join(wrong))

    def mark(function):
        function.known_flake = fields
        return function
    return mark


class Sandbox:
    def __init__(self, name):
        sweep()
        self._bind(BASE/name/new_run_id())
        self.bundle_id, self._slot = claim_bundle_id(name)
        # The app copy runs as an agent app, with no Dock icon. A window manager such as AeroSpace moves the windows of a
        # regular app, off the screen while the user is on another workspace, and leaves those of an agent app alone.
        # AppKit saves and restores the windows of a regular app only: a check of that sets this.
        self.regular_app = False
        # Only the process that made the root keeps its logs: the sweep tears down the runs of other processes.
        self.evidence = os.environ.get(EVIDENCE)
        self._create()

    @classmethod
    def _existing(cls, root):
        """A Sandbox for a root that another run made, so the sweep can tear it down."""
        sandbox = cls.__new__(cls)
        sandbox._bind(root)
        return sandbox

    def _bind(self, root):
        self.name = root.parent.name
        self.root = root
        self.app = self.root/'Muxify.app'
        self.binary = self.app/'Contents/MacOS/MuxifyApp'
        self.driver_dir = self.root/'driver'
        # Only a run that claimed a slot has a bundle id. The sweep tears down dead runs without one.
        self.bundle_id = None
        self._slot = None
        self.pid = None
        self.evidence = None
        # A Debug app serves a Host from its checkout's `build/host-cli/` when that build matches its sha
        # (`DebugHostCLI`). False leaves the stamped source root out of the app copy, so the Host's own `muxify`
        # serves, or fails to, as a suite's fixture means it to, whatever `make host-cli` last built.
        self.debug_host_cli = True

        # tmux takes default-shell from SHELL when the server starts, and runs each Pane command through it.
        # The user's zsh startup files replace XDG_CONFIG_HOME, so a Pane with their shell reads their Config.
        self.app_env = dict(TMUX_TMPDIR=str(self.root/'tmux'), XDG_CONFIG_HOME=str(self.root/'config'),
                            XDG_STATE_HOME=str(self.root/'state'), MUXIFY_RUNTIME_DIR=str(self.root/'run'),
                            MUXIFY_TEST_DRIVER=str(self.driver_dir), MUXIFY_VERIFY_TIME_SCALE=str(TIME_SCALE),
                            PATH=PATH, SHELL='/bin/sh')
        self.env = dict(os.environ, **self.app_env)
        # tmux uses the socket in $TMUX before TMUX_TMPDIR.
        self.env.pop('TMUX', None)
        self.env.pop('TMUX_PANE', None)
        self.tmux_binary = shutil.which('tmux', path=self.env.get('PATH')) or '/opt/homebrew/bin/tmux'
        self.socket = self.root/'tmux'/('tmux-%d' % os.getuid())/'default'
        # tmux ignores an empty TMUX_TMPDIR.
        default = (pathlib.Path(os.environ.get('TMUX_TMPDIR') or '/tmp')/('tmux-%d' % os.getuid())/'default').resolve()
        resolved = self.socket.resolve()
        assert resolved.is_relative_to(self.root.resolve()), 'socket %s is outside %s' % (resolved, self.root)
        assert resolved != default, 'socket %s is the default tmux socket' % resolved

    def _create(self):
        self.root.mkdir(parents=True)
        owner = self.root/(OWNER + '.tmp')
        owner.write_text(json.dumps(dict(pid=os.getpid(), started=started(os.getpid()))))
        owner.replace(self.root/OWNER)
        for relative in ['tmux', 'config/muxify', 'state/muxify', 'logs', 'driver']:
            (self.root/relative).mkdir(parents=True, exist_ok=True)
        # With -S tmux creates only the socket, not its directory; the app finds
        # the same socket through TMUX_TMPDIR.
        self.socket.parent.mkdir(mode=0o700)
        os.chmod(self.root/'tmux', 0o700)

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.teardown()

    def teardown(self):
        """Stops every process this sandbox started; keeps root for the logs.

        Killing the app is not enough: a `tmux -C` client that outlives it
        keeps the server alive even after kill-server, and Agents such as
        Codex leave daemons behind. Clients are found through the server;
        everything else carries the root path in its command line, in its
        environment (TMUX_TMPDIR, CODEX_HOME) or as its working directory.
        """
        try:
            self._stop_all()
        finally:
            self._keep_logs()
        if self._slot:
            self._slot.close()
            self._slot = None

    def _keep_logs(self):
        """Copies logs/ and the driver's stall samples to EVIDENCE/app-logs/<run-id>/. The next Sandbox of any
        checkout deletes this root, often seconds later in the same make verify, so only the copy lasts."""
        if not self.evidence:
            return
        kept = pathlib.Path(self.evidence)/'app-logs'/self.root.name
        if (self.root/'logs').is_dir():
            shutil.copytree(self.root/'logs', kept, dirs_exist_ok=True)
        for stall in self.driver_dir.glob('stall-*.txt'):
            kept.mkdir(parents=True, exist_ok=True)
            shutil.copy2(stall, kept/stall.name)

    def _stop_all(self):
        app = self._app_pid()
        if app is not None:
            self._terminate([app])
        clients = self.tmux_ok('list-clients', '-F', '#{client_pid}').stdout.split()
        self._terminate([int(pid) for pid in clients])
        server_socket = self.tmux_ok('display-message', '-p', '#{socket_path}').stdout.strip()
        if server_socket:
            assert pathlib.Path(server_socket).resolve().is_relative_to(self.root.resolve()), \
                'refusing kill-server: socket %s is outside %s' % (server_socket, self.root)
            self.tmux_ok('kill-server')
        self._terminate(self.processes())
        left = self.processes()
        assert not left, 'sandbox processes still running: %s' % left

    def _remove(self):
        """Tears down a dead run and deletes its root and app registration.

        The owner file goes last, so a sweep that stops halfway leaves a root
        that the next sweep still sees as dead and finishes.
        """
        self.teardown()
        if self.app.exists():
            subprocess.run([LSREGISTER, '-u', str(self.app)], capture_output=True)
        try:
            entries = [entry for entry in self.root.iterdir() if entry.name != OWNER]
        except FileNotFoundError:
            return
        for entry in entries:
            if entry.is_dir() and not entry.is_symlink():
                shutil.rmtree(entry, ignore_errors=True)
            else:
                entry.unlink(missing_ok=True)
        (self.root/OWNER).unlink(missing_ok=True)
        try:
            self.root.rmdir()
        except FileNotFoundError:
            pass

    def processes(self):
        """PIDs of every process whose command line, environment or working directory names this sandbox root."""
        roots = {str(self.root), str(self.root.resolve())}
        # -E appends the environment. `ps -e` with -o leaves it out, and ps cannot read it for a protected system
        # binary, so the working directory below covers a process that names the root only there.
        listing = subprocess.run(['ps', '-axE', '-ww', '-o', 'pid=,ppid=,command='], capture_output=True, text=True).stdout
        parents, commands = {}, {}
        for line in listing.splitlines():
            pid, ppid, command = line.split(None, 2) + [''] * (3 - len(line.split(None, 2)))
            parents[int(pid)], commands[int(pid)] = int(ppid), command
        # A root ends at a slash, a space or the end of the line: a variable can hold the root itself.
        names_root = re.compile('(?:%s)(?:/|\\s|$)' % '|'.join(re.escape(root) for root in roots))
        named = {pid for pid, command in commands.items() if names_root.search(command)}
        named.update(pid for pid, cwd in self._working_directories() if pid in commands
                     and any(cwd == root or cwd.startswith(root + '/') for root in roots))
        # The shell or agent that runs this script may name the root too
        # (`| tee root/log`); it is the caller, not a leftover.
        callers, pid = set(), os.getpid()
        while pid > 1 and pid not in callers:
            callers.add(pid)
            pid = parents.get(pid, 1)
        return sorted(named - callers)

    @staticmethod
    def _working_directories():
        """(pid, path) of the working directory of every process lsof can see."""
        listing = subprocess.run(['lsof', '-n', '-w', '-d', 'cwd', '-Fpn'], capture_output=True, text=True).stdout
        pid, found = None, []
        for line in listing.splitlines():
            if line.startswith('p') and line[1:].isdigit():
                pid = int(line[1:])
            elif line.startswith('n') and pid is not None:
                found.append((pid, line[1:]))
        return found

    def _app_pid(self):
        """The recorded app PID, if that process still runs this sandbox's app copy."""
        try:
            pid = int((self.root/'app.pid').read_text())
        except (FileNotFoundError, ValueError):
            return None
        return pid if self._runs_app(pid) else None

    def _runs_app(self, pid):
        command = subprocess.run(['ps', '-p', str(pid), '-o', 'command='], capture_output=True, text=True).stdout.strip()
        # LaunchServices starts the app by its resolved path (/private/tmp/...).
        return any(command.startswith(str(binary)) for binary in (self.binary, self.binary.resolve()))

    def _terminate(self, pids, grace=5):
        for pid in pids:
            _signal(pid, signal.SIGTERM)
        deadline = time.monotonic() + scaled(grace)
        while time.monotonic() < deadline and any(alive(pid) for pid in pids):
            time.sleep(.1)
        for pid in pids:
            if alive(pid):
                _signal(pid, signal.SIGKILL)

    # tmux

    def _tmux_command(self, args):
        # -f /dev/null keeps the user's tmux config and hooks out of the sandbox server.
        return [self.tmux_binary, '-S', str(self.socket), '-f', '/dev/null', *args]

    def tmux(self, *args, env=None):
        """`env` adds to the sandbox environment, for a command whose client environment matters."""
        return subprocess.check_output(self._tmux_command(args), env=dict(self.env, **(env or {})), text=True).strip()

    def tmux_ok(self, *args, timeout=None):
        """The finished tmux command, whatever its status. Past `timeout` seconds, times the time scale, it raises
        TimeoutExpired."""
        return subprocess.run(self._tmux_command(args), env=self.env, capture_output=True, text=True,
                              timeout=None if timeout is None else scaled(timeout))

    def tmux_client(self, session, terminal):
        """Starts a plain Client on a PTY owned by the check."""
        return subprocess.Popen(self._tmux_command(['attach-session', '-t', session]),
                                env=dict(self.env, TERM='xterm-256color'),
                                stdin=terminal, stdout=terminal, stderr=terminal)

    def tmux_control(self, session):
        """Starts a control Client of the check's on pipes, attached to the Session; write command lines to its stdin."""
        return subprocess.Popen(self._tmux_command(['-C', 'attach-session', '-t', session]), env=self.env,
                                stdin=subprocess.PIPE, stdout=subprocess.DEVNULL)

    # app

    def launch(self, args=(), app_source=DEBUG_APP, timeout=30, fresh=True):
        """Starts the app copy. `fresh` drops the windows that macOS saved for it, as `open -F` does; without it,
        macOS restores them when its defaults keep windows."""
        if self.app.exists():
            shutil.rmtree(self.app)
        shutil.copytree(app_source, self.app, symlinks=True)
        mode = os.environ.get('MUXIFY_VERIFY_NATIVE_PANES')
        if mode in ('0', '1'):
            self.set_native_panes(mode == '1')
        plist = str(self.app/'Contents/Info.plist')
        for key, value in [('CFBundleIdentifier', self.bundle_id), ('CFBundleName', 'MuxifyVerify-' + self.name)]:
            subprocess.run(['/usr/libexec/PlistBuddy', '-c', 'Set :%s %s' % (key, value), plist], check=True)
        if not self.regular_app:
            subprocess.run(['/usr/libexec/PlistBuddy', '-c', 'Add :LSUIElement bool true', plist], check=True)
        if not self.debug_host_cli:
            # Absent from a build without the stamp, so a failed Delete is fine.
            subprocess.run(['/usr/libexec/PlistBuddy', '-c', 'Delete :MuxifySourceRoot', plist], capture_output=True)
        subprocess.run(['codesign', '--force', '--deep', '--sign', '-', str(self.app)], check=True, capture_output=True)

        ready = self.driver_dir/'ready'
        ready.unlink(missing_ok=True)
        log = str(self.root/'logs/app.log')
        # Through LaunchServices with -g the app starts behind the user's front app
        # and does not take keyboard focus. open passes only the --env variables;
        # the app gets the rest of its environment from launchd, not from this shell.
        environment = [arg for item in self.app_env.items() for arg in ('--env', '%s=%s' % item)]
        subprocess.run(['open', '-g', '-n', *(['-F'] if fresh else []), *environment, '--stdout', log, '--stderr', log,
                        str(self.app), '--args', *args], env=self.env, check=True, capture_output=True)
        deadline = time.monotonic() + scaled(timeout)
        while time.monotonic() < deadline:
            try:
                word, pid = ready.read_text().split()
                if word == 'ready' and self._runs_app(int(pid)):
                    self.pid = int(pid)
                    (self.root/'app.pid').write_text(pid)
                    self._await_accessibility(deadline)
                    return self.pid
            except (FileNotFoundError, ValueError):
                pass
            if not self._app_running():
                break
            time.sleep(.1)
        raise AssertionError('app did not report ready (%s); app.log tail:\n%s'
                             % ('running' if self._app_running() else 'exited', self.log_tail()))

    def _await_accessibility(self, deadline):
        """Waits until the driver sees the SwiftUI elements of the App Window. At launch the app's TestDriver asks its
        own app for its role as an accessibility client, and SwiftUI then builds the accessibility tree."""
        while True:
            ids = [row.get('accessibilityIdentifier', '') for row in self.driver('dump')['rows']]
            # The traffic lights' cells have identifiers from the window's start (AppWindows.register), before SwiftUI
            # builds its tree, so they do not show that the tree is there.
            if any(key and not key.startswith('traffic-light-') for key in ids):
                return
            assert time.monotonic() < deadline, (
                'the driver sees no SwiftUI elements: the App Window has no accessibility tree. '
                'TestDriver.wakeAccessibility asks the app for its role as a client only when MUXIFY_TEST_DRIVER is '
                'set; app.log tail:\n%s' % self.log_tail())
            time.sleep(.2)

    def restart_app(self, args=()):
        """Stops the app and starts it again on the same tmux server, state and defaults, as a relaunch does."""
        app = self._app_pid()
        assert app is not None, 'no app to restart'
        self._terminate([app])
        return self.launch(args)

    def quit(self, timeout=20):
        """Quits the app as ⌘Q does, with a quit Apple event to its bundle id, and waits until it has exited. The
        event does not bring the app to the front. AppKit saves the windows that the defaults keep only on such a quit:
        the SIGTERM of `restart_app` leaves none, so `launch(fresh=False)` after it restores nothing."""
        app = self._app_pid()
        # A tell to an app that does not run starts it first.
        assert app is not None, 'no app to quit'
        subprocess.run(['osascript', '-e', 'tell application id "%s" to quit' % self.bundle_id],
                       check=True, capture_output=True, timeout=scaled(timeout))
        wait(lambda: not alive(app), 'the app did not exit after the quit Apple event', timeout)

    def _app_running(self):
        return bool(subprocess.run(['pgrep', '-f', '^(/private)?' + re.escape(str(self.binary))], capture_output=True).stdout)

    def log_text(self):
        """The Diagnostics log's day files in order, so a run across local midnight reads on into the next day's file.
        The app writes the log on a queue of its own: while it runs, the driver first waits until every line written
        so far is in the file. So a read right after an action has the action's line, and a line that is missing was
        never written."""
        if self.pid and alive(self.pid):
            self.driver('flush_log')
        return ''.join(path.read_text(errors='replace') for path in sorted((self.root/'logs').glob('muxify-*.log')))

    def log_tail(self, lines=30):
        try:
            return '\n'.join((self.root/'logs/app.log').read_text(errors='replace').splitlines()[-lines:])
        except FileNotFoundError:
            return '(no app.log)'

    # driver

    def driver(self, command, target='', text=None, timeout=15, **options):
        """Runs a driver command and returns its result. `timeout` is in seconds times the time scale."""
        return self.answer(self.send(command, target, text, **options), timeout)

    def send(self, command, target='', text=None, **options):
        """Hands the driver a command and returns its nonce at once. With `taken` and `answer`, a check can act while
        the command runs, as one that starts a `watch` and then the change that it watches."""
        nonce = str(uuid.uuid4())
        request = dict(nonce=nonce, command=command, target=target, pid=self.pid, text=text or '', **options)
        # The last answer can be a big dump. Without it, each look of `answer` is a stat until the new answer comes.
        (self.driver_dir/'result.json').unlink(missing_ok=True)
        temporary = self.driver_dir/'command.tmp'
        temporary.write_text(json.dumps(request))
        temporary.replace(self.driver_dir/'command.json')
        return nonce

    def taken(self, nonce):
        """Whether the driver has started the command `nonce`."""
        try:
            return (self.driver_dir/'taken').read_text() == nonce
        except FileNotFoundError:
            return False

    def answer(self, nonce, timeout=15):
        """The result of the command `nonce`, within `timeout` seconds times the time scale."""
        result_file = self.driver_dir/'result.json'
        deadline = time.monotonic() + scaled(timeout)
        pid = self.pid

        def answered():
            try:
                result = json.loads(result_file.read_text())
                return result if result['nonce'] == nonce else None
            except (FileNotFoundError, json.JSONDecodeError, KeyError):
                return None

        while time.monotonic() < deadline:
            if result := answered():
                return result
            # An app that quit never answers: say so now, not as a driver timeout seconds later.
            if pid is not None and not alive(pid):
                if result := answered():
                    return result
                raise AssertionError('Muxify (pid %d) exited while the driver waited for: %s'
                                     % (pid, (self.driver_dir/'command.json').read_text()))
            time.sleep(.01)
        raise AssertionError('test driver timed out: %s' % (self.driver_dir/'command.json').read_text())

    def set_native_panes(self, enabled):
        """Override only the Terminal setting in this run's Config."""
        path = self.root/'config/muxify/config.yaml'
        text = path.read_text() if path.exists() else ''
        setting = '  native_panes: ' + ('true' if enabled else 'false') + '\n'
        text, found = re.subn(r'(?m)^  native_panes:.*(?:\n|$)', setting, text, count=1)
        if found:
            path.write_text(text)
            return
        text, found = re.subn(r'(?m)^ui:[ \t]*\n', lambda match: match.group(0) + setting, text, count=1)
        path.write_text(text if found else text + ('' if text.endswith('\n') or not text else '\n') + 'ui:\n' + setting)

    def terminal_clients(self, *formats):
        """One list of the `formats` for each Client that is a Terminal's: a Client with a terminal, or the control
        client of native Panes, which asks tmux to pause its Panes."""
        listing = self.tmux_ok('list-clients', '-F', '\t'.join(['#{client_control_mode}', '#{client_flags}', *formats])).stdout
        return [row[2:] for row in (line.split('\t') for line in listing.splitlines())
                if row[0] == '0' or 'pause-after' in row[1]]

    def act(self, command, target='', text=None, **options):
        """A driver command that must hit its target."""
        result = self.driver(command, target, text, **options)
        assert result['pressed'], '%s %s did not hit its target%s' % (
            command, target, ': ' + result['error'] if result.get('error') else '')
        return result

    def keybind(self, action):
        """Performs the Muxify keybind action by its Config name, such as `split_pane_right`, on the first App Window as
        its key does, with no key. Returns whether it acted: False for an unknown name or an action the Focus does not
        allow."""
        return self.driver('keybind', text=action)['pressed']

    def rows(self):
        return self.driver('dump')['rows']

    def reveal(self, key):
        """Scrolls the row with the identifier to the top of its list and returns the rows. A lazy list builds only
        the rows it shows, so a row far down is not in a dump until the list has scrolled to it."""
        rows = self.driver('dump', key, reveal=True)['rows']
        assert any(r.get('accessibilityIdentifier') == key for r in rows), 'no row %s to reveal' % key
        return rows

    def ids(self, rs=None):
        return [r.get('accessibilityIdentifier', '') for r in (rs if rs is not None else self.rows())]

    def show_chat_view(self, seconds=20):
        """Shows the active Agent Pane's Chat View through the View menu, when the Pane is in its Terminal View."""
        def shown():
            view = next(menu for menu in self.act('menus')['menus'] if menu.get('title') == 'View')
            offered = [item['title'] for item in view['items'] if item.get('enabled')]
            if 'Show Chat View' in offered:
                self.act('menu', path=['View', 'Show Chat View'])
            return 'Show Terminal View' in offered
        wait(shown, 'the View menu offers no Chat View for the active Pane', seconds)

    def row(self, key, rs=None):
        return next((r for r in (rs if rs is not None else self.rows()) if r.get('accessibilityIdentifier') == key), {})

    def has(self, key, rs=None):
        return bool(self.row(key, rs))

    def show(self, window):
        """Asks this run's app copy to show the Window, as `muxify window open` does, and waits until it does. A
        switch-client to the Window that the Client is already on does not move it, so the app keeps an Empty Topic
        page that it shows over that Window. The app shows the Window before its switch-client reaches tmux, so this
        also waits until the Terminal's Client is there: a check that reads tmux next reads it after the move.

        It first waits until the app has taken the link. When the app shows the Window already, nothing else changes,
        and a link still on its way would bring an App Window to the front in a later step."""
        link = self.select(window)
        token = urllib.parse.parse_qs(urllib.parse.urlsplit(link).query)['verify'][0]
        wait(lambda: any(token in taken for taken in self.driver('links')['links']), 'the app did not take the link %s' % link)
        self.wait_shown(window)
        self.wait_terminal_client(window)

    def wait_terminal_client(self, window):
        """Waits until the Terminal's Client is on the tmux Window. A move that the app starts shows the Window before its
        switch-client reaches tmux, so a check that moves the Client itself next waits here: else the app's late switch
        undoes it."""
        target = self.tmux_ok('display-message', '-p', '-t', window, '#{window_id}').stdout.strip()
        clients = lambda: self.terminal_clients('#{window_id}')
        wait(lambda: [target] in clients(),
             lambda: 'tmux did not move the Terminal\'s Client to %s: %s' % (target, clients()))

    def select(self, window):
        """Sends this run's app copy the `muxify://select` link of the Window, does not wait for it, and returns the link.
        -a sends the URL to this copy by its path, and -g keeps it behind. The app ignores the `verify` item, which
        makes each link one that the driver's `links` can name."""
        url = 'muxify://select?' + urllib.parse.urlencode({'window': window, 'verify': uuid.uuid4().hex})
        subprocess.run(['open', '-g', '-a', str(self.app), url], check=True, capture_output=True)
        return url

    def wait_shown(self, target, seconds=10):
        """Waits until the app shows the tmux Window: the App Window's title names its Session, and its Sidebar row,
        in either mode, is selected when the dump has one. When tmux moves a client, the app follows at its next
        read of tmux. When the app starts the move, it shows the Window first and tmux follows."""
        window = session = ''
        last = {}
        def shown(rs):
            nonlocal window, session
            # A Session that a request is still making has no Window yet, and tmux names neither.
            if not window:
                found = self.tmux_ok('display-message', '-p', '-t', target, '#{window_id}|#{session_name}').stdout.strip()
                window, session = found.split('|', 1) if '|' in found else ('', '')
                if not window:
                    return False
            keys = ('topic-window-' + window, 'session-window-' + window)
            title = next((r.get('accessibilityTitle') for r in rs if r.get('accessibilityRole') == 'AXWindow'), None)
            last.update(title=title, rows={r['accessibilityIdentifier']: r.get('accessibilityValue')
                                           for r in rs if r.get('accessibilityIdentifier') in keys})
            return title == session and all(value == 'selected' for value in last['rows'].values())
        try:
            self.wait_rows(shown, 'the app does not show ' + target, seconds)
        except AssertionError as error:
            clients = self.tmux_ok('list-clients', '-F', '#{client_control_mode} #{session_name} #{window_id}').stdout
            raise AssertionError('%s (%s of %s): it shows %s; tmux clients: %s'
                                 % (error, window or 'no Window', session or 'no Session', last, clients.split('\n'))) from None

    def wait_rows(self, predicate, message, seconds=20):
        """The first UI dump for which predicate(rows) holds, within `seconds` times the time scale. The predicate sees
        each dump that differs from the one before, and the same dump again after UNCHANGED_HOLD."""
        for rs in self.dumps(seconds):
            try:
                if predicate(rs):
                    return rs
            except LOOK_AGAIN:
                pass
        raise AssertionError(message() if callable(message) else message)

    def rows_until(self, predicate, seconds=10):
        """How long the app took to show what predicate(rows) holds for, within `seconds` times the time scale:
        (seconds or None, the last rows)."""
        start = time.monotonic()
        rs = []
        for rs in self.dumps(seconds):
            if predicate(rs):
                return time.monotonic() - start, rs
        return None, rs

    def dumps(self, seconds):
        """Each UI dump for `seconds` times the time scale: the first at once, then each one that differs from the one
        before. The app waits for the change itself (`hold` in TestDriver), so the harness reads no dump while nothing
        changes, and the app writes none. After UNCHANGED_HOLD with no change it yields the same dump again."""
        deadline = time.monotonic() + scaled(seconds)
        generation = None
        while True:
            hold = max(0, min(UNCHANGED_HOLD, deadline - time.monotonic()))
            result = self.driver('dump', after=generation, hold=hold, timeout=15 + hold)
            generation = result['generation']
            yield result['rows']
            if time.monotonic() >= deadline:
                return

    def show_sidebar_mode(self, mode):
        """Shows the Sidebar view, `board` or `sessions`, with its button, and waits until the button is selected."""
        key = 'sidebar-view-' + mode
        rs = self.wait_rows(lambda rs: self.has(key, rs), 'no Sidebar mode button ' + key)
        if self.row(key, rs).get('accessibilityValue') != 'selected':
            self.act('press', key)
        return self.wait_rows(lambda rs: self.row(key, rs).get('accessibilityValue') == 'selected', key + ' is not selected')

    def press_menu_item(self, title):
        """Chooses the menu item by its title, without opening the menu. The app enables an item a moment after its
        App Window or the state the item follows changes, so the press waits until the item is enabled."""
        wait(lambda: self.driver('press', title)['pressed'], 'the menu item %s stays disabled' % title)

    def press_when_enabled(self, target):
        """Presses the element once the app has drawn it enabled. A press just after the change that enables it, such as
        a `set` of the text that Send needs, can find the element that the last frame drew disabled. The press then does
        nothing and says that it did not hit, so it goes again."""
        wait(lambda: self.driver('press', target)['pressed'], '%s stays disabled' % target)

    def open_palette(self, name, query=None):
        """Opens the palette `name`, such as Commands or Go to…, from its View menu item, and with `query` types the
        query in its field; returns the rows. The item toggles its palette, so it is for a palette that is closed."""
        self.press_menu_item(name)
        rs = self.wait_rows(lambda rs: self.has('palette-search', rs), name + ' did not open')
        return rs if query is None else self.type_query(query)

    def type_query(self, query):
        """Types the query in the open palette's field, and waits until the field has it; returns the rows."""
        # A set without focus fills the field but not its binding; a user focuses the field before typing.
        self.act('focus', 'palette-search')
        self.act('set', 'palette-search', query)
        return self.wait_rows(lambda rs: self.row('palette-search', rs).get('accessibilityValue', '') == query,
                              'the palette did not take the query %r' % query)

    def run_command(self, title):
        """Opens Commands and presses the row of the Command `title`, as ↩ on it does."""
        key = 'palette-row-command-' + title
        self.open_palette('Commands', title)
        self.wait_rows(lambda rs: self.has(key, rs), '%s is missing from Commands' % title)
        self.act('press', key)


def frame(row):
    """(bottom, top) of a dump row's accessibilityFrame, in screen points: a larger value is higher on screen."""
    x, y, width, height = map(float, re.findall(r'-?[\d.]+', row['accessibilityFrame']))
    return y, y + height


def sweep():
    """Removes every run root under BASE whose owner is gone. Live runs are left alone.

    Safe to run from several processes at once and after a sweep that stopped
    halfway: every step skips what is already gone.
    """
    for root in sorted(BASE.glob('*/*')):
        if not RUN_ID.match(root.name) or not root.is_dir() or _owned(root):
            continue
        try:
            Sandbox._existing(root)._remove()
        except AssertionError as error:
            print('muxify verify: kept dead run %s: %s' % (root, error), file=sys.stderr)


def _owned(root):
    """Whether the process that made root still runs, or root is too young to judge."""
    try:
        owner = json.loads((root/OWNER).read_text())
        return started(owner['pid']) == owner['started']
    except (FileNotFoundError, ValueError, KeyError):
        pass
    try:
        return time.time() - root.stat().st_mtime < OWNERLESS_GRACE
    except FileNotFoundError:
        return True


def started(pid):
    """The start time of pid as ps shows it, or None when pid is gone.

    With the PID it names one process: a reused PID has a later start time.
    The fixed locale and time zone make the text the same in every shell.
    """
    environment = dict(os.environ, LC_ALL='C', TZ='UTC')
    return subprocess.run(['ps', '-p', str(pid), '-o', 'lstart='], capture_output=True, text=True,
                          env=environment).stdout.strip() or None


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False


def _signal(pid, number):
    try:
        os.kill(pid, number)
    except ProcessLookupError:
        pass


def e2e(entry):
    """Marks a check with the catalogue entry that it proves: @e2e('seam:tmux-client'), an id of catalogue.json.
    `make test` reads the mark from the source and fails a check without one; at run time it only sets `check.e2e`."""
    if entry not in budget.catalogue():
        raise ValueError('%r is not in %s' % (entry, budget.CATALOGUE))

    def mark(check):
        check.e2e = entry
        return check
    return mark


# The errors of a predicate that a wait takes as "not yet": a tmux command that fails, a key or a file that is not
# there yet, a file read halfway through its write.
LOOK_AGAIN = (subprocess.CalledProcessError, KeyError, FileNotFoundError, json.JSONDecodeError)


def wait(predicate, message, seconds=20, step=.1):
    """The first true value of predicate(), within `seconds` times the time scale. `message` can be a function, so
    that a failure describes the state at its end. A wait on the UI dump alone is `Sandbox.wait_rows`."""
    deadline = time.monotonic() + scaled(seconds)
    while time.monotonic() < deadline:
        try:
            last = predicate()
            if last:
                return last
        except LOOK_AGAIN:
            pass
        time.sleep(step)
    raise AssertionError(message() if callable(message) else message)
