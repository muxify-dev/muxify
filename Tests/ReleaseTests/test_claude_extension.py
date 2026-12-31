import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest


ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "extensions/claude/muxify-status.sh"
CONVERSATION = "7b0c1d2e-0a1b-4c3d-8e4f-5a6b7c8d9e0f"
TRANSCRIPT = f"/claude config/projects/-work-game/{CONVERSATION}.jsonl"
OPTIONS = ["@muxify_agent", "@muxify_agent_status", "@muxify_agent_conversation", "@muxify_agent_transcript"]
STARTED = "@muxify_agent_started"
EVENT = "@muxify_agent_event"


@unittest.skipUnless(shutil.which("jq") and shutil.which("tmux"), "Claude Code Extension requires jq and tmux")
class ClaudeExtensionTests(unittest.TestCase):
    def setUp(self):
        # A short path under /tmp keeps the tmux socket path within its length limit.
        self.temp = tempfile.TemporaryDirectory(prefix="muxify-claude-test-", dir="/tmp")
        self.addCleanup(self.temp.cleanup)
        self.directory = os.path.realpath(self.temp.name)
        self.env = {k: v for k, v in os.environ.items() if k not in ("TMUX", "TMUX_PANE")}
        self.env["TMUX_TMPDIR"] = self.directory
        self.addCleanup(self.stop_server)
        self.tmux("-f", "/dev/null", "new-session", "-d", "-s", "t", "sleep 600")
        self.assertTrue(self.tmux("display", "-p", "#{socket_path}").stdout.startswith(self.directory))
        self.pane = self.tmux("display", "-p", "-t", "t", "#{pane_id}").stdout.strip()

    def tmux(self, *args):
        return subprocess.run(["tmux", *args], text=True, capture_output=True, env=self.env, timeout=10)

    def stop_server(self):
        # Only a server whose socket lies in this test's own directory is stopped.
        socket = self.tmux("display", "-p", "#{socket_path}").stdout.strip()
        if socket.startswith(self.directory):
            self.tmux("kill-server")

    def hook(self, event, tmux=None, **fields):
        env = dict(self.env, TMUX_PANE=self.pane)
        if tmux is not None:
            env["TMUX"] = tmux
        result = subprocess.run(
            ["sh", str(SCRIPT)],
            input=json.dumps({"hook_event_name": event, "session_id": CONVERSATION, "transcript_path": TRANSCRIPT, **fields}),
            text=True, capture_output=True, env=env, timeout=10,
        )
        self.assertEqual((result.returncode, result.stdout, result.stderr), (0, "", ""))

    def options(self):
        return {name: self.tmux("show", "-pv", "-t", self.pane, name).stdout.strip() for name in OPTIONS}

    def test_session_start_names_the_agent_conversation_and_transcript_but_not_a_status(self):
        self.hook("SessionStart")
        self.assertEqual(self.options(), {"@muxify_agent": "claude", "@muxify_agent_status": "",
                                          "@muxify_agent_conversation": CONVERSATION, "@muxify_agent_transcript": TRANSCRIPT})

    def test_each_status_write_keeps_the_transcript(self):
        for event, status in [("UserPromptSubmit", "working"), ("PermissionRequest", "blocked"), ("Stop", "done")]:
            with self.subTest(event=event):
                self.hook(event)
                self.assertEqual(self.options(), {"@muxify_agent": "claude", "@muxify_agent_status": status,
                                                  "@muxify_agent_conversation": CONVERSATION, "@muxify_agent_transcript": TRANSCRIPT})

    def test_session_end_unsets_all_four_options(self):
        self.hook("SessionStart")
        self.hook("Stop")
        self.hook("SessionEnd")
        self.assertEqual(self.options(), dict.fromkeys(OPTIONS, ""))
        for name in OPTIONS:
            self.assertEqual(self.tmux("show", "-p", "-t", self.pane, name).stdout, "", name)

    def option(self, name):
        return self.tmux("show", "-pv", "-t", self.pane, name).stdout.strip()

    def test_an_interrupt_ends_the_turn_and_a_denial_of_auto_mode_goes_on(self):
        for event, status in [("PermissionRequest", "blocked"), ("Interrupt", "done"), ("PermissionRequest", "blocked"),
                              ("PermissionDenied", "working")]:
            self.hook(event)
            self.assertEqual(self.option("@muxify_agent_status"), status, event)

    def steps(self, steps, hook, status):
        for event, agent, expected in steps:
            hook(event, **({"agent_id": agent} if agent else {}))
            self.assertEqual(status(), expected, (event, agent))

    # A sub-agent that waits for a person blocks its parent until each one that asked has its answer.
    ASKED = [("UserPromptSubmit", None, "working"), ("PostToolUse", "a1", "working"), ("PermissionRequest", "a1", "blocked"),
             ("PostToolUse", None, "blocked"), ("PermissionRequest", "a2", "blocked"), ("PostToolUse", "a1", "blocked"),
             ("PostToolUse", "a3", "blocked"), ("SubagentStop", "a2", "working"),
             # The parent's turn ended, and its background sub-agent asks: the parent's own Status comes back.
             ("Stop", None, "done"), ("PermissionRequest", "a1", "blocked"), ("PermissionDenied", "a1", "done"),
             ("PermissionRequest", "a1", "blocked"), ("Stop", None, "done"), ("PostToolUse", "a1", "done")]

    def test_a_subagent_that_waits_for_a_person_blocks_its_parent_until_the_answer(self):
        self.steps(self.ASKED, self.hook, lambda: self.option("@muxify_agent_status"))

    def test_a_subagent_of_a_background_session_blocks_its_report(self):
        reports = {}
        self.steps(self.ASKED, lambda event, **fields: reports.update(self.job_hook(event, **fields)),
                   lambda: reports["59b909d2.json"]["status"])
        self.assertEqual(reports["59b909d2.json"]["transcript"], TRANSCRIPT)

    def test_the_event_is_the_one_that_set_the_status(self):
        for event, expected in [("UserPromptSubmit", "UserPromptSubmit"), ("PostToolUse", "UserPromptSubmit"),
                                ("PermissionRequest", "PermissionRequest"), ("PostToolUse", "PostToolUse"), ("SessionEnd", "")]:
            self.hook(event)
            self.assertEqual(self.option(EVENT), expected, event)

    def started(self):
        return self.tmux("show", "-pv", "-t", self.pane, STARTED).stdout.strip()

    def test_the_start_mark_is_the_time_of_the_session_start_and_goes_at_its_end(self):
        before = int(time.time())
        self.hook("SessionStart")
        self.assertTrue(before <= int(self.started()) <= int(time.time()))
        self.tmux("set", "-p", "-t", self.pane, STARTED, "1000")
        self.hook("UserPromptSubmit")
        self.assertEqual(self.started(), "1000", "an event does not move the start")
        self.assertEqual(self.options()["@muxify_agent_status"], "working")
        self.hook("SessionStart")
        self.assertNotEqual(self.started(), "1000")
        self.hook("SessionEnd")
        self.assertEqual(self.started(), "")

    def test_an_extension_installed_in_a_conversation_marks_the_start_at_the_next_event(self):
        self.hook("Stop")
        self.assertNotEqual(self.started(), "")

    def job_hook(self, event, job="59b909d2", **fields):
        """Runs the hook as Claude Code's daemon does: with a job, and without a Pane."""
        env = dict(self.env, HOME=self.directory, MUXIFY_AGENT_LAUNCHER="claude-personal", CLAUDE_JOB_DIR=f"/claude config/jobs/{job}")
        result = subprocess.run(
            ["sh", str(SCRIPT)],
            input=json.dumps({"hook_event_name": event, "session_id": CONVERSATION, "transcript_path": TRANSCRIPT, **fields}),
            text=True, capture_output=True, env=env, timeout=10,
        )
        self.assertEqual((result.returncode, result.stdout, result.stderr), (0, "", ""))
        return {path.name: json.loads(path.read_text()) for path in (Path(self.directory) / ".local/state/muxify/claude").glob("*")}

    def test_a_background_session_reports_by_its_job_and_marks_no_pane(self):
        report = {"version": 1, "job": "59b909d2", "conversation": CONVERSATION, "status": None,
                  "transcript": TRANSCRIPT, "launcher": "claude-personal"}
        self.assertEqual(self.job_hook("SessionStart", source="fork"), {"59b909d2.json": report})
        for event, status in [("UserPromptSubmit", "working"), ("PermissionRequest", "blocked"), ("Stop", "done"), ("StopFailure", "failed")]:
            with self.subTest(event=event):
                self.assertEqual(self.job_hook(event), {"59b909d2.json": report | {"status": status, "event": event}})
        self.assertEqual(self.options(), dict.fromkeys(OPTIONS, ""))

    def test_a_job_keeps_its_report_through_clear_and_loses_it_when_it_ends(self):
        self.job_hook("Stop")
        self.assertEqual(list(self.job_hook("SessionEnd", reason="clear")), ["59b909d2.json"])
        after = "529445a6-80da-4c3d-8e4f-5a6b7c8d9e0f"
        reports = self.job_hook("SessionStart", source="clear", session_id=after)
        self.assertEqual((reports["59b909d2.json"]["conversation"], reports["59b909d2.json"]["status"]), (after, None))
        self.assertEqual(self.job_hook("SessionEnd", reason="other"), {})

    def test_a_spare_session_a_subagent_and_a_strange_job_write_no_report(self):
        self.assertEqual(self.job_hook("SessionStart", source="startup"), {})
        self.assertEqual(self.job_hook("Stop", agent_id="agent-1"), {})
        self.assertEqual(self.job_hook("Stop", job="../x y"), {})

    def set_title(self, title):
        # As a program writes it: tmux expands a title from `select-pane -T`, and never one from the program.
        # `cat` stays, as Claude Code does. tmux names a Window only after output, so a shell that prints the title and
        # then runs another program can leave the Window with the shell's name for ever.
        path = Path(self.directory) / "title"
        path.write_text(f"\033]2;{title}\007")
        self.tmux("respawn-pane", "-k", "-t", self.pane, f"exec cat '{path}' -")

    def window_name(self, expected):
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            name = self.tmux("display", "-p", "-t", self.pane, "#{window_name}").stdout.rstrip("\n")
            if name == expected:
                break
            time.sleep(0.05)
        self.assertEqual(name, expected)

    def test_the_window_follows_the_title_of_the_conversation(self):
        self.hook("SessionStart")
        for title, name in [("✳ Fix: login, #1 #{pane_id}", "Fix: login, #1 #{pane_id}"), ("⠂ Renamed", "Renamed"), ("Нет значка", "Нет значка")]:
            with self.subTest(title=title):
                self.set_title(title)
                self.window_name(name)

    def test_a_window_whose_name_froze_as_a_version_or_a_shell_follows_the_title_again(self):
        self.set_title("✳ Fix login")
        for frozen in ("2.1.335", "zsh"):
            with self.subTest(frozen=frozen):
                self.tmux("rename-window", "-t", self.pane, frozen)
                self.hook("UserPromptSubmit")
                self.set_title("✳ Fix login")
                self.window_name("Fix login")

    def test_a_name_that_the_user_gave_stays(self):
        self.tmux("rename-window", "-t", self.pane, "mine 2.1.335")
        self.hook("SessionStart")
        self.hook("UserPromptSubmit")
        self.assertEqual(self.tmux("display", "-p", "-t", self.pane, "#{window_name} #{automatic-rename}").stdout.strip(), "mine 2.1.335 0")

    def test_a_name_that_reopen_marked_automatic_follows_the_title_until_the_user_renames_it(self):
        self.tmux("rename-window", "-t", self.pane, "Old, title")
        self.tmux("set", "-w", "-t", self.pane, "@muxify_automatic_name", "Old, title")
        self.tmux("rename-window", "-t", self.pane, "mine")
        self.hook("SessionStart")
        self.assertEqual(self.tmux("display", "-p", "-t", self.pane, "#{automatic-rename}").stdout.strip(), "0")
        self.tmux("rename-window", "-t", self.pane, "Old, title")
        self.hook("SessionStart")
        self.set_title("✳ New title")
        self.window_name("New title")

    def test_the_window_is_named_by_its_command_again_when_claude_ends(self):
        self.hook("SessionStart")
        self.set_title("✳ Fix login")
        self.window_name("Fix login")
        self.hook("SessionEnd")
        self.assertEqual(self.tmux("show", "-w", "-t", self.pane, "automatic-rename-format").stdout, "")

    def server_variable(self, pid):
        socket = self.tmux("display", "-p", "#{socket_path}").stdout.strip()
        return f"{socket},{pid},0"

    def test_the_agent_of_the_server_that_started_it_marks_its_pane(self):
        self.hook("UserPromptSubmit", tmux=self.server_variable(self.tmux("display", "-p", "#{pid}").stdout.strip()))
        self.assertEqual(self.options()["@muxify_agent_conversation"], CONVERSATION)

    def test_an_agent_of_an_older_server_on_the_same_socket_changes_nothing(self):
        # A new server took the socket path, and the Pane id in TMUX_PANE now names another Agent's Pane.
        self.hook("Stop")
        before = self.options()
        for event in ("SessionStart", "UserPromptSubmit", "SessionEnd"):
            with self.subTest(event=event):
                self.hook(event, tmux=self.server_variable(1), session_id="old-server-conversation")
                self.assertEqual(self.options(), before)

    def test_a_subagent_payload_changes_nothing(self):
        self.hook("Stop")
        before = self.options()
        for event in ("SessionStart", "UserPromptSubmit", "SessionEnd"):
            self.hook(event, agent_id="child")
        self.assertEqual(self.options(), before)

    def test_a_payload_without_a_path_leaves_the_transcript_empty(self):
        result = subprocess.run(["sh", str(SCRIPT)], input=json.dumps(dict(hook_event_name="SessionStart", session_id=CONVERSATION)),
                                text=True, capture_output=True, env=dict(self.env, TMUX_PANE=self.pane), timeout=10)
        self.assertEqual((result.returncode, result.stdout, result.stderr), (0, "", ""))
        self.assertEqual(self.options()["@muxify_agent_transcript"], "")
        self.assertEqual(self.options()["@muxify_agent_conversation"], CONVERSATION)


if __name__ == "__main__":
    unittest.main()


INSTALLER = ROOT / "extensions/install.sh"
APPROVAL = ROOT / "extensions/claude/muxify-approval.sh"
APPROVAL_COMMAND = 'sh "$HOME/.claude/hooks/muxify-approval.sh"'
BUNDLED_MUXIFY = Path("/Applications/Muxify.app/Contents/Resources/bin/muxify")
PAYLOAD = json.dumps(dict(hook_event_name="PermissionRequest", tool_name="Bash", tool_input=dict(command="ls")))


def script_timeout():
    return int(next(line for line in APPROVAL.read_text().splitlines() if line.startswith("timeout=")).split("=")[1])


@unittest.skipUnless(shutil.which("jq"), "the Claude Code installer requires jq")
class ClaudeApprovalInstallTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="muxify-claude-approval-")
        self.addCleanup(temp.cleanup)
        self.home = Path(os.path.realpath(temp.name))
        (self.home / ".claude").mkdir()
        self.settings = self.home / ".claude/settings.json"

    def install(self):
        env = {k: v for k, v in os.environ.items() if k not in ("CODEX_HOME", "TMUX", "TMUX_PANE")}
        env["HOME"] = str(self.home)
        result = subprocess.run(["sh", str(INSTALLER)], text=True, capture_output=True, env=env, timeout=30)
        self.assertEqual((result.returncode, result.stderr), (0, ""), result.stdout)

    def approval_hooks(self):
        entries = json.loads(self.settings.read_text())["hooks"]["PermissionRequest"]
        return [h for e in entries for h in e["hooks"] if h["command"] == APPROVAL_COMMAND]

    def test_installs_the_approval_hook_once_for_permission_request_with_the_script_timeout(self):
        self.install()
        self.assertEqual(self.approval_hooks(), [dict(type="command", command=APPROVAL_COMMAND, timeout=script_timeout())])
        hooks = json.loads(self.settings.read_text())["hooks"]
        self.assertEqual([e for e, entries in hooks.items() if any(h["command"] == APPROVAL_COMMAND for x in entries for h in x["hooks"])],
                         ["PermissionRequest"])
        script = self.home / ".claude/hooks/muxify-approval.sh"
        self.assertEqual(script.read_bytes(), APPROVAL.read_bytes())
        self.assertEqual(script.stat().st_mode & 0o777, 0o755)

    def test_sets_the_timeout_of_an_existing_entry_that_runs_the_same_command(self):
        self.settings.write_text(json.dumps({"hooks": {"PermissionRequest": [
            {"hooks": [{"type": "command", "command": APPROVAL_COMMAND, "timeout": 5}]}]}}))
        self.install()
        self.assertEqual(self.approval_hooks(), [dict(type="command", command=APPROVAL_COMMAND, timeout=script_timeout())])

    def test_the_status_hooks_keep_their_timeout(self):
        self.install()
        status = [h for e in json.loads(self.settings.read_text())["hooks"]["PermissionRequest"]
                  for h in e["hooks"] if "muxify-status.sh" in h["command"]]
        self.assertEqual([h["timeout"] for h in status], [5])

    def test_a_second_run_changes_nothing(self):
        self.settings.write_text("{}")
        self.install()
        before = self.settings.read_bytes()
        backup = self.settings.with_name("settings.json.bak")
        backup_before = (backup.read_bytes(), backup.stat().st_mtime_ns)
        self.install()
        self.assertEqual(self.settings.read_bytes(), before)
        self.assertEqual((backup.read_bytes(), backup.stat().st_mtime_ns), backup_before)


class ClaudeApprovalHookTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="muxify-claude-approval-")
        self.addCleanup(temp.cleanup)
        self.directory = Path(os.path.realpath(temp.name))
        self.home = self.directory / "home"
        self.home.mkdir()
        self.bin = self.directory / "bin"
        self.bin.mkdir()

    def stub(self, output, status=0):
        stub = self.bin / "muxify"
        stub.write_text(f'#!/bin/sh\nprintf "%s\\n" "$@" >"{self.directory}/argv"\ncat >"{self.directory}/stdin"\n'
                        f"printf '%s' '{output}'\nexit {status}\n")
        stub.chmod(0o755)

    def run_hook(self):
        # PATH holds the stub directory and the system tools only; TMUX and TMUX_PANE are unset.
        env = dict(HOME=str(self.home), PATH=f"{self.bin}:/usr/bin:/bin")
        return subprocess.run(["sh", str(APPROVAL)], input=PAYLOAD, text=True, capture_output=True, env=env, timeout=10)

    def test_prints_what_muxify_prints_and_passes_the_payload_and_arguments(self):
        decision = '{"hookSpecificOutput":{"decision":{"behavior":"allow"}}}'
        self.stub(decision)
        result = self.run_hook()
        self.assertEqual((result.returncode, result.stdout, result.stderr), (0, decision, ""))
        self.assertEqual((self.directory / "argv").read_text().split(),
                         ["agent", "approval", "--agent", "claude", "--timeout", str(script_timeout())])
        self.assertEqual(script_timeout(), 600)
        self.assertEqual((self.directory / "stdin").read_text(), PAYLOAD)

    def test_a_failed_muxify_prints_nothing_and_exits_zero(self):
        self.stub("half an answer", status=1)
        result = self.run_hook()
        self.assertEqual((result.returncode, result.stdout, result.stderr), (0, "", ""))

    @unittest.skipIf(BUNDLED_MUXIFY.exists(), "the bundled muxify of this machine would be found")
    def test_no_muxify_anywhere_prints_nothing_and_exits_zero(self):
        result = self.run_hook()
        self.assertEqual((result.returncode, result.stdout, result.stderr), (0, "", ""))
