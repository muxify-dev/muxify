import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
INSTALLER = ROOT / "extensions/install.sh"


@unittest.skipUnless(shutil.which("jq"), "the Extension installer requires jq")
class ExtensionsCheckTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="muxify-extensions-check-")
        self.addCleanup(temp.cleanup)
        self.home = Path(os.path.realpath(temp.name))
        self.env = {k: v for k, v in os.environ.items() if k not in ("CODEX_HOME", "TMUX", "TMUX_PANE")}
        self.env["HOME"] = str(self.home)

    def run_installer(self, *args):
        return subprocess.run(["sh", str(INSTALLER), *args], text=True, capture_output=True, env=self.env, timeout=30)

    def install(self):
        result = self.run_installer()
        self.assertEqual((result.returncode, result.stderr), (0, ""), result.stdout)

    def check(self):
        result = self.run_installer("--check")
        self.assertEqual(result.stderr, "")
        return result.returncode, dict(line.split(": ", 1) for line in result.stdout.splitlines())

    def make_agent_dirs(self):
        for directory in (".claude", ".config/opencode", ".pi/agent"):
            (self.home / directory).mkdir(parents=True)

    def snapshot(self):
        return {str(p): (p.read_bytes() if p.is_file() else None, p.stat().st_mtime_ns)
                for p in sorted(self.home.rglob("*")) if not p.is_symlink()}

    def test_every_agent_is_current_after_an_install(self):
        self.make_agent_dirs()
        self.install()
        self.assertEqual(self.check(), (0, {"claude": "current", "codex": "not found", "opencode": "current", "pi": "current"}))

    def test_a_changed_byte_in_an_installed_file_is_outdated(self):
        self.make_agent_dirs()
        self.install()
        status = self.home / ".claude/hooks/muxify-status.sh"
        status.write_bytes(status.read_bytes() + b"#")
        self.assertEqual(self.check(), (3, {"claude": "outdated (status hook)", "codex": "not found",
                                             "opencode": "current", "pi": "current"}))

    def test_each_part_is_named_when_it_differs(self):
        self.make_agent_dirs()
        self.install()
        (self.home / ".claude/hooks/muxify-approval.sh").unlink()
        shutil.rmtree(self.home / ".claude/skills/muxify")
        (self.home / ".config/opencode/plugins/muxify-status/extra.txt").write_text("x")
        (self.home / ".pi/agent/extensions/muxify-status.ts").write_text("old")
        code, lines = self.check()
        self.assertEqual(code, 3)
        self.assertEqual(lines["claude"], "outdated (approval hook, muxify skill)")
        self.assertEqual(lines["opencode"], "outdated (plugin)")
        self.assertEqual(lines["pi"], "outdated (extension)")

    def test_a_missing_hook_entry_is_outdated(self):
        self.make_agent_dirs()
        self.install()
        settings = self.home / ".claude/settings.json"
        document = json.loads(settings.read_text())
        approval = 'sh "$HOME/.claude/hooks/muxify-approval.sh"'
        document["hooks"]["PermissionRequest"] = [e for e in document["hooks"]["PermissionRequest"]
                                                  if all(h["command"] != approval for h in e["hooks"])]
        settings.write_text(json.dumps(document))
        self.assertEqual(self.check()[1]["claude"], "outdated (settings.json entries)")

    def test_an_agent_with_no_muxify_part_is_not_installed_and_a_missing_directory_is_not_found(self):
        (self.home / ".claude").mkdir()
        (self.home / ".claude/settings.json").write_text(json.dumps(
            {"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "echo mine"}]}]}}))
        (self.home / ".pi/agent").mkdir(parents=True)
        self.assertEqual(self.check(), (0, {"claude": "not installed", "codex": "not found",
                                            "opencode": "not found", "pi": "not installed"}))

    def test_codex_without_its_cli_is_not_found_even_with_a_muxify_part(self):
        # The ChatGPT app makes ~/.codex without the codex CLI; the install could not fix an outdated line there.
        codex = self.home / ".codex"
        (codex / "skills/muxify/references").mkdir(parents=True)
        tools = self.home / "tools"
        tools.mkdir()
        (tools / "jq").symlink_to(shutil.which("jq"))
        self.env["PATH"] = str(tools) + os.pathsep + "/usr/bin:/bin"
        self.assertEqual(self.check(), (0, {"claude": "not found", "codex": "not found",
                                            "opencode": "not found", "pi": "not found"}))
        result = self.run_installer()
        self.assertEqual((result.returncode, result.stdout.splitlines()[1]), (0, "codex: not found"))
        self.assertEqual([p.name for p in codex.iterdir()], ["skills"])

    def test_codex_is_checked_without_running_its_cli(self):
        codex = self.home / ".codex"
        codex.mkdir()
        tools = self.home / "tools"
        tools.mkdir()
        # A codex that fails if run: the check only looks for it.
        (tools / "codex").write_text("#!/bin/sh\nexit 99\n")
        (tools / "codex").chmod(0o755)
        self.env["PATH"] = str(tools) + os.pathsep + self.env["PATH"]
        self.assertEqual(self.check()[1]["codex"], "not installed")
        (codex / "muxify-status.sh").write_text("old")
        self.assertEqual(self.check(), (3, {"claude": "not found", "codex": "outdated (status hook, approval hook, hooks.json entries, muxify skill)",
                                            "opencode": "not found", "pi": "not found"}))

    def test_a_check_writes_nothing(self):
        self.make_agent_dirs()
        self.install()
        (self.home / ".claude/hooks/muxify-status.sh").write_text("old")
        (self.home / ".claude/settings.json").write_text("{}")
        before = self.snapshot()
        self.assertEqual(self.check()[0], 3)
        self.assertEqual(self.snapshot(), before)
        self.assertEqual(list(self.home.rglob("*.bak")), [])

    def test_an_unreadable_settings_file_is_a_failure(self):
        (self.home / ".claude").mkdir()
        (self.home / ".claude/settings.json").write_text("{not json")
        result = self.run_installer("--check")
        self.assertEqual((result.returncode, result.stdout.splitlines()[0]), (1, "claude: failed (could not read settings.json)"))


if __name__ == "__main__":
    unittest.main()
