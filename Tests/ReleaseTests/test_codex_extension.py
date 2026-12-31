import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest


ROOT = Path(__file__).resolve().parents[2]
CONVERSATION = "0199a3bf-aaf3-7bc0-9d16-4b6fbcab1a98"
OTHER = "0199a3bf-aaf3-7bc0-9d16-4b6fbcab1a99"
TRANSCRIPT = f"/codex home/sessions/2026/10/18/rollout-2026-10-18T09-00-00-{CONVERSATION}.jsonl"


@unittest.skipUnless(shutil.which("jq"), "Codex Extension requires jq")
class CodexExtensionTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="muxify-codex-test-")
        self.addCleanup(self.temp.cleanup)
        self.home = Path(self.temp.name)
        self.env = dict(os.environ, HOME=str(self.home), XDG_STATE_HOME=str(self.home / "different-state"))
        for name in ("TMUX", "TMUX_PANE", "CODEX_HOME"):
            self.env.pop(name, None)
        self.reports = self.home / ".local/state/muxify/codex"

    def hook(self, event, conversation=CONVERSATION, **fields):
        result = subprocess.run(
            ["sh", str(ROOT / "extensions/codex/muxify-status.sh")],
            input=json.dumps(dict(hook_event_name=event, session_id=conversation, **fields)),
            text=True, capture_output=True, env=self.env, timeout=5,
        )
        self.assertEqual((result.returncode, result.stdout, result.stderr), (0, "", ""))

    def report(self, conversation=CONVERSATION):
        return json.loads((self.reports / (conversation + ".json")).read_text())

    def identity(self):
        """The report without the keys about its last event."""
        return {key: value for key, value in self.report().items() if key not in ("at", "event")}

    def transcript(self, *contexts):
        """A Transcript with a `turn_context` for each `(reviewer, policy)`, as Codex writes them, and records around them."""
        path = self.home / "rollout.jsonl"
        records = [{"type": "event_msg", "payload": {"type": "task_started"}}]
        for reviewer, policy in contexts:
            records += [{"type": "turn_context", "payload": {"approval_policy": policy, "approvals_reviewer": reviewer}},
                        {"type": "response_item", "payload": {"type": "message", "text": '"type":"turn_context"'}}]
        path.write_text("".join(json.dumps(record, separators=(",", ":")) + "\n" for record in records))
        return str(path)

    def test_a_request_under_auto_review_keeps_the_agent_working(self):
        granular = {"granular": {"sandbox_approval": True, "rules": True}}
        for contexts, status in [([("auto_review", "on-request")], "working"), ([("auto_review", granular)], "working"),
                                 ([("user", "on-request"), ("auto_review", "on-request")], "working"),
                                 ([("auto_review", "on-request"), ("user", "on-request")], "blocked"),
                                 ([("auto_review", "untrusted")], "blocked"), ([(None, "on-request")], "blocked"), ([], "blocked")]:
            with self.subTest(contexts=contexts):
                self.hook("Stop")
                self.hook("PermissionRequest", transcript_path=self.transcript(*contexts))
                self.assertEqual((self.report()["status"], self.report().get("review")), (status, True if status == "working" else None))
                self.hook("PostToolUse")
                self.assertEqual((self.report()["status"], self.report().get("review")), ("working", None))

    def test_a_request_with_no_readable_transcript_asks_the_person(self):
        for path in (None, "", str(self.home / "missing.jsonl"), str(self.home)):
            self.hook("PermissionRequest", transcript_path=path)
            self.assertEqual(self.report()["status"], "blocked", path)

    def test_a_subagent_that_waits_for_a_person_blocks_its_parent_until_the_answer(self):
        self.hook("UserPromptSubmit", transcript_path=TRANSCRIPT)
        for event, agent, status in [
            ("PostToolUse", "a1", "working"), ("PermissionRequest", "a1", "blocked"), ("PreToolUse", None, "blocked"),
            ("PermissionRequest", "a2", "blocked"), ("PostToolUse", "a1", "blocked"), ("PostToolUse", "a3", "blocked"),
            ("PreToolUse", "a2", "working"), ("Stop", None, "done"), ("PermissionRequest", "a1", "blocked"),
            ("PostToolUse", "a1", "done"), ("PermissionRequest", "a1", "blocked"), ("Stop", None, "done"), ("PostToolUse", "a1", "done"),
        ]:
            self.hook(event, transcript_path=TRANSCRIPT if agent is None else "/sessions/of-a-subagent.jsonl",
                      **({"agent_id": agent} if agent else {}))
            self.assertEqual((self.report()["status"], self.report()["transcript"]), (status, TRANSCRIPT), (event, agent))
        self.assertEqual(self.identity(), {"version": 1, "conversation": CONVERSATION, "status": "done", "transcript": TRANSCRIPT})

    def test_a_subagent_under_auto_review_changes_nothing(self):
        self.hook("UserPromptSubmit")
        before = self.report()
        self.hook("PermissionRequest", agent_id="a1", transcript_path=self.transcript(("auto_review", "on-request")))
        self.assertEqual(self.report(), before)

    def test_a_report_says_when_it_was_written_and_which_event_set_its_status(self):
        for event, expected in [("UserPromptSubmit", "UserPromptSubmit"), ("PreToolUse", "UserPromptSubmit"),
                                ("PermissionRequest", "PermissionRequest"), ("PostToolUse", "PostToolUse"), ("Interrupt", "Interrupt")]:
            before = time.time()
            self.hook(event)
            self.assertEqual(self.report()["event"], expected)
            self.assertTrue(before - 1 <= self.report()["at"] <= time.time() + 1)

    def test_reports_full_lifecycle_without_a_tmux_environment(self):
        for event, fields, expected in [
            ("SessionStart", {}, None),
            ("UserPromptSubmit", {}, "working"),
            ("PreToolUse", {"tool_name": "request_user_input"}, "blocked"),
            ("PreToolUse", {"tool_name": "exec_command"}, "working"),
            ("PreToolUse", {"tool_name": "request_user_input_async"}, "blocked"),
            ("PreToolUse", {"tool_name": "exec_command"}, "working"),
            ("PermissionRequest", {}, "blocked"),
            ("PostToolUse", {}, "working"),
            ("Stop", {}, "done"),
            ("UserPromptSubmit", {}, "working"),
            ("Interrupt", {}, "done"),
            ("SessionEnd", {}, None),
        ]:
            with self.subTest(event=event, fields=fields):
                self.hook(event, transcript_path=TRANSCRIPT, **fields)
                self.assertEqual(self.identity(), {"version": 1, "conversation": CONVERSATION, "status": expected,
                                                 "transcript": TRANSCRIPT})
        self.assertFalse((self.home / "different-state").exists())
        self.assertEqual((self.reports / (CONVERSATION + ".json")).stat().st_mode & 0o777, 0o600)
        self.assertEqual(list(self.reports.glob(".report.*")), [])

    def test_transcript_key_is_written_only_for_a_nonempty_string_path(self):
        self.hook("Stop")
        self.assertEqual(self.identity(), {"version": 1, "conversation": CONVERSATION, "status": "done"})
        for bad in ("", None, 7, ["x"]):
            with self.subTest(bad=bad):
                self.hook("Stop", transcript_path=bad)
                self.assertEqual(self.identity(), {"version": 1, "conversation": CONVERSATION, "status": "done"})
        self.hook("Stop", transcript_path=TRANSCRIPT)
        self.assertEqual(self.report()["transcript"], TRANSCRIPT)

    def test_start_clears_previous_status_and_end_keeps_identity_for_other_tuis(self):
        self.hook("Stop")
        self.hook("SessionStart")
        self.assertIsNone(self.report()["status"])
        self.hook("UserPromptSubmit", OTHER)
        self.hook("SessionEnd")
        self.assertIsNone(self.report()["status"])
        self.assertEqual(self.report(OTHER)["status"], "working")

    def test_invalid_input_and_subagents_cannot_change_reports(self):
        self.hook("Stop", CONVERSATION.upper())
        original = self.report()
        self.hook("UserPromptSubmit", agent_id="child")
        self.hook("Unknown")
        for bad in ("../../outside", "", CONVERSATION + "\n", None, 7):
            self.hook("UserPromptSubmit", bad)
        for payload in ("not JSON", "{}{}", "[]", "null"):
            result = subprocess.run(["sh", str(ROOT / "extensions/codex/muxify-status.sh")],
                                    input=payload, text=True, capture_output=True, env=self.env, timeout=5)
            self.assertEqual((result.returncode, result.stdout, result.stderr), (0, "", ""))
        self.assertEqual(self.report(), original)
        self.assertEqual(len(list(self.reports.iterdir())), 1)

    @unittest.skipUnless(shutil.which("codex") and shutil.which("python3"), "Installer requires Codex and Python 3")
    def test_installer_preserves_config_and_hooks_and_is_idempotent(self):
        codex_home = self.home / ".codex"
        codex_home.mkdir()
        config = codex_home / "config.toml"
        original = '# User comment\nmodel = "gpt-5"\n[tui]\nterminal_title = ["project-name", "session-id", "thread-id", "activity"]\n'
        config.write_text(original)
        hooks = codex_home / "hooks.json"
        hooks.write_text(json.dumps({"custom": True, "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "echo existing"}]}]}}))
        for index in range(2):
            result = subprocess.run(["sh", str(ROOT / "extensions/install.sh")], env=self.env,
                                    text=True, capture_output=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
            self.assertIn("codex: " + ("installed" if index == 0 else "updated"), result.stdout)
            self.assertNotIn("--no-daemon", result.stdout)
            updated = config.read_text()
            self.assertIn('# User comment\nmodel = "gpt-5"', updated)
            self.assertIn('terminal_title = ["thread-id", "project-name", "activity"]', updated)
            self.assertEqual((codex_home / "config.toml.bak").read_text(), original)
            if index == 0:
                first = config.read_bytes(), hooks.read_bytes(), config.stat().st_mtime_ns, hooks.stat().st_mtime_ns
            else:
                self.assertEqual(first, (config.read_bytes(), hooks.read_bytes(), config.stat().st_mtime_ns, hooks.stat().st_mtime_ns))
        registered = json.loads(hooks.read_text())
        self.assertTrue(registered["custom"])
        self.assertEqual(registered["hooks"]["Stop"][0]["hooks"][0]["command"], "echo existing")
        self.assertEqual(registered["hooks"]["Stop"][1]["hooks"][0]["command"], 'sh "$HOME/.codex/muxify-status.sh"')

    @unittest.skipUnless(shutil.which("codex") and shutil.which("python3"), "Installer requires Codex and Python 3")
    def test_custom_home_and_title_defaults_use_native_codex_config_writer(self):
        codex_home = self.home / 'custom codex $name "quoted"'
        codex_home.mkdir()
        self.env["CODEX_HOME"] = str(codex_home)
        for existing, expected in [(None, '["thread-id", "activity", "thread-name", "project-name"]'), ("[]", '["thread-id"]')]:
            with self.subTest(existing=existing):
                config = codex_home / "config.toml"
                if existing is None:
                    config.unlink(missing_ok=True)
                else:
                    config.write_text('[tui]\nterminal_title = ' + existing + '\n')
                result = subprocess.run(["sh", str(ROOT / "extensions/install.sh")], env=self.env,
                                        text=True, capture_output=True, timeout=30)
                self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
                self.assertIn('terminal_title = ' + expected, config.read_text())
                command = json.loads((codex_home / "hooks.json").read_text())["hooks"]["Stop"][0]["hooks"][0]["command"]
                for shell in ["sh", "zsh", "fish"]:
                    if shutil.which(shell):
                        result = subprocess.run([shell, "-c", command], input=json.dumps({"hook_event_name": "Stop", "session_id": CONVERSATION}),
                                                text=True, capture_output=True, env=self.env, timeout=5)
                        self.assertEqual((result.returncode, result.stdout, result.stderr), (0, "", ""), shell)
                self.assertEqual(self.report()["status"], "done")
        self.assertFalse((self.home / ".codex/hooks.json").exists())

    def test_missing_cli_or_dependency_leaves_codex_setup_unchanged(self):
        codex_home = self.home / ".codex"
        codex_home.mkdir()
        config = codex_home / "config.toml"
        config.write_text('# untouched\n')
        tools = self.home / "tools"
        tools.mkdir()
        for name in ("dirname", "jq"):
            (tools / name).symlink_to(shutil.which(name))
        self.env["PATH"] = str(tools)
        # No codex CLI: the ChatGPT app's ~/.codex is not a Codex to install into.
        result = subprocess.run(["/bin/sh", str(ROOT / "extensions/install.sh")], env=self.env,
                                text=True, capture_output=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("codex: not found", result.stdout)
        self.assertEqual(config.read_text(), '# untouched\n')
        self.assertEqual(list(codex_home.iterdir()), [config])
        # A codex CLI but no python3: a failure, and still nothing written.
        (tools / "codex").write_text("#!/bin/sh\nexit 99\n")
        (tools / "codex").chmod(0o755)
        result = subprocess.run(["/bin/sh", str(ROOT / "extensions/install.sh")], env=self.env,
                                text=True, capture_output=True, timeout=5)
        self.assertEqual(result.returncode, 1)
        self.assertIn("codex: failed (python3 not found)", result.stdout)
        self.assertEqual(config.read_text(), '# untouched\n')
        self.assertEqual(list(codex_home.iterdir()), [config])

    @unittest.skipUnless(shutil.which("codex") and shutil.which("python3"), "Installer requires Codex and Python 3")
    def test_invalid_config_is_reported_without_installing_hooks(self):
        codex_home = self.home / ".codex"
        codex_home.mkdir()
        config = codex_home / "config.toml"
        config.write_text('[tui]\nterminal_title = 123\n')
        result = subprocess.run(["sh", str(ROOT / "extensions/install.sh")], env=self.env,
                                text=True, capture_output=True, timeout=30)
        self.assertEqual(result.returncode, 1)
        self.assertIn("codex: failed", result.stdout)
        self.assertEqual(config.read_text(), '[tui]\nterminal_title = 123\n')
        self.assertFalse((codex_home / "config.toml.bak").exists())
        self.assertFalse((codex_home / "hooks.json").exists())
        self.assertFalse((codex_home / "muxify-status.sh").exists())


APPROVAL = ROOT / "extensions/codex/muxify-approval.sh"
APPROVAL_COMMAND = 'sh "$HOME/.codex/muxify-approval.sh"'
STATUS_COMMAND = 'sh "$HOME/.codex/muxify-status.sh"'
TRUST = "  Trust the new or changed hooks: run /hooks in Codex and approve them."
# A stand-in for `codex app-server --stdio` that answers the installer's config read with a title that needs no change,
# so these tests run no Codex.
FAKE_CODEX = """#!/usr/bin/env python3
import json, os, sys
config = os.path.join(os.environ["CODEX_HOME"], "config.toml")
for line in sys.stdin:
    message = json.loads(line)
    if "id" not in message:
        continue
    result = {}
    if message["method"] == "config/read":
        result = {"layers": [{"name": {"type": "user", "file": config}, "version": "1",
                              "config": {"tui": {"terminal_title": ["thread-id"]}}}]}
    print(json.dumps({"id": message["id"], "result": result}), flush=True)
"""


def script_timeout():
    return int(next(line for line in APPROVAL.read_text().splitlines() if line.startswith("timeout="))[len("timeout="):])


@unittest.skipUnless(shutil.which("jq") and shutil.which("python3"), "Codex Extension requires jq and Python 3")
class CodexApprovalHookTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="muxify-codex-approval-")
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        self.codex_home = self.home / ".codex"
        self.codex_home.mkdir()
        tools = self.home / "tools"
        tools.mkdir()
        (tools / "codex").write_text(FAKE_CODEX)
        (tools / "codex").chmod(0o755)
        self.env = dict(os.environ, HOME=str(self.home), PATH=str(tools) + os.pathsep + os.environ["PATH"])
        for name in ("TMUX", "TMUX_PANE", "CODEX_HOME"):
            self.env.pop(name, None)

    def install(self):
        result = subprocess.run(["sh", str(ROOT / "extensions/install.sh")], env=self.env, text=True, capture_output=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        return result.stdout

    def hooks(self, event):
        registered = json.loads((self.codex_home / "hooks.json").read_text())["hooks"][event]
        return [hook for entry in registered for hook in entry["hooks"]]

    def test_installs_the_approval_hook_once_for_permission_request_with_the_scripts_timeout(self):
        output = self.install()
        self.assertIn("codex: installed", output)
        self.assertIn(TRUST, output, "a new hook is not trusted until the user trusts it in /hooks")
        self.assertEqual(self.hooks("PermissionRequest"), [
            dict(type="command", command=STATUS_COMMAND, timeout=5),
            dict(type="command", command=APPROVAL_COMMAND, timeout=script_timeout())])
        self.assertEqual(script_timeout(), 600)
        for event in ("PreToolUse", "Stop"):
            self.assertNotIn(APPROVAL_COMMAND, [hook["command"] for hook in self.hooks(event)])
        script = self.codex_home / "muxify-approval.sh"
        self.assertEqual(script.read_bytes(), APPROVAL.read_bytes())
        self.assertEqual(script.stat().st_mode & 0o777, 0o755)

    def test_a_second_run_changes_nothing_and_asks_for_no_trust(self):
        self.install()
        hooks = self.codex_home / "hooks.json"
        before = hooks.read_bytes(), hooks.stat().st_mtime_ns
        output = self.install()
        self.assertIn("codex: updated", output)
        self.assertNotIn(TRUST, output, "nothing changed, so the hooks keep their trust")
        self.assertEqual((hooks.read_bytes(), hooks.stat().st_mtime_ns), before)
        self.assertEqual(len(self.hooks("PermissionRequest")), 2)

    def test_a_changed_hook_asks_for_trust_again(self):
        self.install()
        hooks = self.codex_home / "hooks.json"
        registered = json.loads(hooks.read_text())
        for entry in registered["hooks"]["PermissionRequest"]:
            for hook in entry["hooks"]:
                if hook["command"] == APPROVAL_COMMAND:
                    hook["timeout"] = 5
        hooks.write_text(json.dumps(registered))
        output = self.install()
        self.assertIn(TRUST, output, "a changed timeout changes the hook, which Codex then does not trust")
        self.assertEqual(self.hooks("PermissionRequest")[1]["timeout"], script_timeout())

        (self.codex_home / "muxify-approval.sh").write_text("# an older script\n")
        self.assertIn(TRUST, self.install(), "a changed script changes what the hook runs")

    def run_hook(self, muxify_output, status=0, transcript=None, **environment):
        tools = self.home / "bin"
        tools.mkdir(exist_ok=True)
        fake = tools / "muxify"
        fake.write_text('#!/bin/sh\nprintf "%%s\\n" "$*" > "$HOME/args"\ncat > "$HOME/payload"\nprintf %%s %s\nexit %d\n'
                        % (shlex_quote(muxify_output), status))
        fake.chmod(0o755)
        env = dict(self.env, PATH=str(tools) + os.pathsep + "/usr/bin:/bin", **environment)
        payload = json.dumps(dict(session_id=CONVERSATION, hook_event_name="PermissionRequest", tool_name="Bash",
                                  transcript_path=transcript, tool_input=dict(command="touch c3")))
        result = subprocess.run(["sh", str(APPROVAL)], input=payload, env=env, text=True, capture_output=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout

    def test_the_hook_hands_the_payload_to_muxify_and_prints_its_decision(self):
        decision = '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}'
        # The Codex daemon gives its hooks the TMUX_PANE of another Pane: the hook passes no Pane to muxify.
        self.assertEqual(self.run_hook(decision, TMUX="/tmp/other,1,0", TMUX_PANE="%99"), decision)
        self.assertEqual((self.home / "args").read_text(), "agent approval --agent codex --timeout %d\n" % script_timeout())
        self.assertEqual(json.loads((self.home / "payload").read_text())["tool_input"], dict(command="touch c3"))
        self.assertNotIn("TMUX", APPROVAL.read_text())

    def test_under_auto_review_codex_decides_and_no_card_shows(self):
        transcript = self.home / "rollout.jsonl"
        for reviewer, asks in [("auto_review", False), ("user", True)]:
            transcript.write_text(json.dumps({"type": "turn_context", "payload": {"approval_policy": "on-request", "approvals_reviewer": reviewer}},
                                             separators=(",", ":")) + "\n")
            (self.home / "args").unlink(missing_ok=True)
            self.assertEqual(self.run_hook("decision", transcript=str(transcript)), "decision" if asks else "")
            self.assertEqual((self.home / "args").exists(), asks, reviewer)

    def test_a_failed_muxify_gives_the_approval_to_the_terminal(self):
        self.assertEqual(self.run_hook('{"half', status=1), "")

    def fake_muxify(self, path, output, status, reads_payload=True):
        """A muxify that records that it ran and what it got. An old one refuses `--agent codex` as a usage error, exit 2,
        before it reads stdin, as an older `agent approval` did."""
        path.parent.mkdir(parents=True, exist_ok=True)
        ran = self.home / ("ran-" + path.parent.name)
        path.write_text('#!/bin/sh\nprintf "%%s\\n" "$*" > %s\n%sprintf %%s %s\nexit %d\n'
                        % (shlex_quote(str(ran)), 'cat > "$HOME/payload"\n' if reads_payload else "", shlex_quote(output), status))
        path.chmod(0o755)
        return ran

    def run_with(self, path_dir):
        env = dict(self.env, PATH=str(path_dir) + os.pathsep + "/usr/bin:/bin")
        result = subprocess.run(["sh", str(APPROVAL)], input=PAYLOAD, env=env, text=True, capture_output=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, "")
        return result.stdout

    def test_an_old_muxify_first_on_path_hands_the_approval_to_the_next_muxify(self):
        decision = '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}'
        old = self.fake_muxify(self.home / "old" / "muxify", "", 2, reads_payload=False)
        new = self.fake_muxify(self.home / ".local" / "bin" / "muxify", decision, 0)
        self.assertEqual(self.run_with(self.home / "old"), decision)
        self.assertTrue(old.exists(), "the muxify on PATH did not run first")
        self.assertEqual(new.read_text(), "agent approval --agent codex --timeout %d\n" % script_timeout())
        self.assertEqual(json.loads((self.home / "payload").read_text()), json.loads(PAYLOAD), "the next muxify lost the payload")

    def test_only_a_usage_error_tries_the_next_muxify(self):
        self.fake_muxify(self.home / "failing" / "muxify", '{"half', 1)
        new = self.fake_muxify(self.home / ".local" / "bin" / "muxify", "{}", 0)
        self.assertEqual(self.run_with(self.home / "failing"), "")
        self.assertFalse(new.exists(), "a muxify that ran and failed gave the Approval to a second one")

    def test_an_old_muxify_with_no_newer_one_gives_the_approval_to_the_terminal(self):
        self.fake_muxify(self.home / "old" / "muxify", "", 2, reads_payload=False)
        self.assertEqual(self.run_with(self.home / "old"), "")


PAYLOAD = json.dumps(dict(session_id=CONVERSATION, hook_event_name="PermissionRequest", tool_name="Bash",
                          tool_input=dict(command="touch c3")))


def shlex_quote(text):
    import shlex
    return shlex.quote(text)


if __name__ == "__main__":
    unittest.main()
