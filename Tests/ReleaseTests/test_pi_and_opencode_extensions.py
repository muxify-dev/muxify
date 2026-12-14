import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]

# Each program loads one Extension with a stub of its Agent's API and makes it name the Agent on its Pane.
PI = """
const handlers = {};
(await import(process.argv[1])).default({ on: (name, handler) => { handlers[name] = handler; } });
handlers.session_start({}, { mode: "tui", sessionManager: { getSessionId: () => "pi-conversation" } });
"""
OPENCODE = """
const plugin = (await import(process.argv[1])).default;
plugin.setup({ ui: { router: { current: () => null } }, data: { session: { get: () => undefined }, listen: () => () => {} } });
process.removeAllListeners("exit");
"""


@unittest.skipUnless(shutil.which("node") and shutil.which("tmux"), "the Pi and OpenCode Extensions require node and tmux")
class PiAndOpenCodeExtensionTests(unittest.TestCase):
    def setUp(self):
        # A short path under /tmp keeps the tmux socket path within its length limit.
        self.temp = tempfile.TemporaryDirectory(prefix="muxify-ext-test-", dir="/tmp")
        self.addCleanup(self.temp.cleanup)
        self.directory = os.path.realpath(self.temp.name)
        self.env = {k: v for k, v in os.environ.items() if k not in ("TMUX", "TMUX_PANE")}
        self.env["TMUX_TMPDIR"] = self.directory
        self.addCleanup(self.stop_server)
        self.tmux("-f", "/dev/null", "new-session", "-d", "-s", "t", "sleep 600")
        self.socket = self.tmux("display", "-p", "#{socket_path}").stdout.strip()
        self.assertTrue(self.socket.startswith(self.directory))
        self.pane = self.tmux("display", "-p", "-t", "t", "#{pane_id}").stdout.strip()
        self.server = self.tmux("display", "-p", "#{pid}").stdout.strip()

    def tmux(self, *args):
        return subprocess.run(["tmux", *args], text=True, capture_output=True, env=self.env, timeout=10)

    def stop_server(self):
        # Only a server whose socket lies in this test's own directory is stopped.
        socket = self.tmux("display", "-p", "#{socket_path}").stdout.strip()
        if socket.startswith(self.directory):
            self.tmux("kill-server")

    def load(self, program, extension, server):
        env = dict(self.env, TMUX_PANE=self.pane, TMUX=f"{self.socket},{server},0")
        result = subprocess.run(["node", "--input-type=module", "-e", program, str(ROOT / extension)],
                                text=True, capture_output=True, env=env, timeout=10)
        self.assertEqual((result.returncode, result.stderr), (0, ""))
        return self.tmux("show", "-pv", "-t", self.pane, "@muxify_agent").stdout.strip()

    def test_each_extension_marks_the_pane_of_the_server_that_started_it(self):
        for program, extension, agent in [(PI, "extensions/pi/muxify-status.ts", "pi"),
                                          (OPENCODE, "extensions/opencode/muxify-status/tui.js", "opencode")]:
            with self.subTest(agent=agent):
                self.assertEqual(self.load(program, extension, self.server), agent)

    def test_an_extension_of_an_older_server_on_the_same_socket_marks_nothing(self):
        # A new server took the socket path, and the Pane id in TMUX_PANE now names another Agent's Pane.
        for program, extension, agent in [(PI, "extensions/pi/muxify-status.ts", "pi"),
                                          (OPENCODE, "extensions/opencode/muxify-status/tui.js", "opencode")]:
            with self.subTest(agent=agent):
                self.assertEqual(self.load(program, extension, 1), "")


if __name__ == "__main__":
    unittest.main()
