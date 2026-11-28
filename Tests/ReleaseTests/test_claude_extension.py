import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "extensions/claude/muxify-status.sh"
CONVERSATION = "7b0c1d2e-0a1b-4c3d-8e4f-5a6b7c8d9e0f"
TRANSCRIPT = f"/claude config/projects/-work-game/{CONVERSATION}.jsonl"
OPTIONS = ["@muxify_agent", "@muxify_agent_status", "@muxify_agent_conversation", "@muxify_agent_transcript"]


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

    def hook(self, event, **fields):
        env = dict(self.env, TMUX_PANE=self.pane)
        result = subprocess.run(
            ["sh", str(SCRIPT)],
            input=json.dumps(dict(hook_event_name=event, session_id=CONVERSATION, transcript_path=TRANSCRIPT, **fields)),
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
