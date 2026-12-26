"""A libghostty build holds scripts/ghostty-patches, or there is none: setup-ghostty.sh and `make setup`."""
import hashlib
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PATCH = "scripts/ghostty-patches/host-managed-io.patch"
APPLIES = """--- a/io.zig
+++ b/io.zig
@@ -1 +1 @@
-program
+app
"""


class GhosttySetupTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        for name in ["setup-ghostty.sh", "collect-notices.py", "ghostty-version.env"]:
            self.write(f"scripts/{name}", (ROOT / "scripts" / name).read_text())
        self.write("scripts/ghostty-patches/LICENSE", "Patch license\n")
        self.write(PATCH, APPLIES)
        self.write("vendor/zig-cache/p/dependency/LICENSE", "Dependency license\n")
        self.source = self.root / "source"
        self.write("source/io.zig", "program\n")
        self.write("source/build.zig.zon", '.minimum_zig_version = "1.0.0",\n')
        self.write("source/LICENSE", "Ghostty license\n")
        for args in [["init", "--quiet"], ["add", "."], ["commit", "--quiet", "-m", "source"]]:
            self.git(*args)
        # Zig "builds" a framework that holds the source it saw.
        zig = self.tool("zig", """
[ "$1" = version ] && { echo 1.0.0; exit 0; }
slice=macos/GhosttyKit.xcframework/macos-arm64
mkdir -p "$slice/Headers" zig-out/share/terminfo/78 zig-out/share/ghostty/themes zig-out/share/ghostty/shell-integration/zsh
cp io.zig "$slice/libghostty.a"
touch "$slice/Headers/ghostty.h" zig-out/share/terminfo/78/xterm-ghostty zig-out/share/ghostty/shell-integration/zsh/ghostty-integration""")
        self.tool("xcrun", "exit 0")
        self.tool("lipo", '[ "$1" = -info ] && echo "Non-fat file"; exit 0')
        self.env = {key: value for key, value in os.environ.items() if not key.startswith(("GHOSTTY", "ZIG", "MAKE"))}
        self.env.update(PATH=f"{zig.parent}{os.pathsep}{os.environ['PATH']}", ZIG=str(zig), GHOSTTY_SRC=str(self.source),
                        ARCH="arm64")

    def write(self, relative, content):
        path = self.root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)
        return path

    def tool(self, name, content):
        path = self.write(f"tools/{name}", "#!/bin/bash\n" + content + "\n")
        path.chmod(0o755)
        return path

    def git(self, *args):
        identity = ["-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false"]
        return subprocess.run(["git", "-C", str(self.source), *identity, *args], check=True, capture_output=True,
                              text=True).stdout

    def setup_ghostty(self):
        return subprocess.run(["/bin/bash", str(self.root / "scripts/setup-ghostty.sh")], env=self.env, text=True,
                              capture_output=True)

    def test_the_library_is_built_from_a_patched_copy_and_records_the_patch(self):
        for _ in range(2):
            result = self.setup_ghostty()
            self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.root / "vendor/ghostty/lib/libghostty.a").read_text(), "app\n")
        self.assertEqual(self.git("status", "--porcelain", "--untracked-files=no"), "")
        self.assertEqual((self.source / "io.zig").read_text(), "program\n")
        info = json.loads((self.root / "vendor/ghostty/build-info.json").read_text())
        self.assertEqual(info["patch"], hashlib.sha256(APPLIES.encode()).hexdigest())
        self.assertFalse(info["dirty"])
        self.assertIn("Patch license", (self.root / "vendor/ghostty/notices/Ghostty.txt").read_text())

    def test_a_patch_that_does_not_apply_stops_the_script(self):
        self.write(PATCH, APPLIES.replace("-program", "-another line"))
        result = self.setup_ghostty()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("does not apply", result.stderr)
        self.assertFalse((self.root / "vendor/ghostty").exists())

    def test_make_setup_builds_again_when_the_vendored_library_lacks_the_patch(self):
        self.write("Makefile", (ROOT / "Makefile").read_text())
        self.write("scripts/setup-ghostty.sh", "#!/bin/sh\necho building\n").chmod(0o755)
        for relative in ["lib/libghostty.a", "include/ghostty.h", "resources/terminfo/78/xterm-ghostty",
                         "resources/ghostty/shell-integration/zsh/ghostty-integration"]:
            self.write(f"vendor/ghostty/{relative}", "")
        (self.root / "vendor/ghostty/resources/ghostty/themes").mkdir()

        def builds(info):
            self.write("vendor/ghostty/build-info.json", json.dumps(info, indent=2))
            result = subprocess.run(["make", "-C", str(self.root), "-o", "tools", "setup"], env=self.env, text=True,
                                    capture_output=True, check=True)
            return "building" in result.stdout.split("\n")

        self.assertFalse(builds({"patch": hashlib.sha256(APPLIES.encode()).hexdigest()}))
        self.assertFalse(builds({"patch": "unknown"}), "a prebuilt override is not replaced")
        self.assertTrue(builds({"patch": "0" * 64}))
        self.assertTrue(builds({"dirty": False}))


if __name__ == "__main__":
    unittest.main()
