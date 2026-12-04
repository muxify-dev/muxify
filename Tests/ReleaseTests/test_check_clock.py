import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
APP = "Sources/Muxify"

# One unmarked read of the clock or timer of each kind the lint knows.
CALLS = [
    "let now = Date()",
    "let now = Date.now",
    "let clock: () -> Date = Date.init",
    "let soon = Date(timeIntervalSinceNow: 5)",
    "DispatchQueue.main.asyncAfter(deadline: .now() + 1) { work() }",
    "timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in work() }",
    "let timer = Timer(timeInterval: 5, repeats: true) { _ in work() }",
    "try await Task.sleep(for: .milliseconds(250))",
    "try await Task.sleep(nanoseconds: 50_000_000)",
    "let timer = DispatchSource.makeTimerSource(queue: queue)",
]

CLEAN = """import Foundation

@MainActor final class Model {
    let scheduler: any Scheduler
    var stamp = Date.distantPast

    init(scheduler: any Scheduler) { self.scheduler = scheduler }

    func touch() {
        stamp = scheduler.now
        // Date() is not called: a commented-out call is not a call.
        scheduler.after(.seconds(1)) { [weak self] in self?.touch() }
        let date = Date(timeIntervalSince1970: 1_000)
        _ = date
    }
}

let pageScript = \"\"\"
  const id = Math.random().toString(36) + Date.now().toString(36);
  \"\"\"
"""


@unittest.skipUnless(shutil.which("rg"), "the clock lint needs ripgrep (rg)")
class CheckClockTests(unittest.TestCase):
    """scripts/check-clock.sh on fixture source trees."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="muxify-clock-lint-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        (self.root / "scripts").mkdir()
        shutil.copy(ROOT / "scripts/check-clock.sh", self.root / "scripts")
        (self.root / APP / "App").mkdir(parents=True)
        self.write(f"{APP}/Model.swift", CLEAN)

    def write(self, relative, content):
        path = self.root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)
        return path

    def lint(self):
        return subprocess.run(["/bin/sh", str(self.root / "scripts/check-clock.sh")],
                              text=True, capture_output=True)

    def test_a_clean_tree_passes(self):
        result = self.lint()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stdout, "")

    def test_each_unmarked_call_fails_with_its_file_and_line(self):
        for call in CALLS:
            with self.subTest(call=call):
                name = f"{APP}/Workspace/Clock.swift"
                self.write(name, f"import Foundation\n\nfunc run() async throws {{\n    {call}\n}}\n")
                result = self.lint()
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertEqual(result.stdout.splitlines(),
                                 [f'{name}:4: the real clock without a "// clock:" marker: {call}'])
                self.assertIn("through the Scheduler", result.stderr)
                self.assertIn("docs/testing.md", result.stderr)
                (self.root / name).unlink()

    def test_a_call_marked_on_its_line_or_just_above_passes(self):
        self.write(f"{APP}/Diagnostics/Log.swift", """func stamp() -> [Date] {
    // clock: a log line is stamped with the real time.
    let first = Date()
    // clock: the marker may open a run of comment lines.
    // The second line of the reason.
    let second = Date()
    let third = Date() // clock: the same stamp, marked on its line.
    return [first, second, third]
}
""")
        result = self.lint()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_a_marker_counts_only_for_the_line_just_below_it(self):
        self.write(f"{APP}/Diagnostics/Log.swift", """func stamp() -> [Date] {
    // clock: a log line is stamped with the real time.
    let first = Date()
    let second = Date()
    return [first, second]
}
""")
        result = self.lint()
        self.assertEqual(result.returncode, 1)
        self.assertEqual([line.split(": ")[0] for line in result.stdout.splitlines()],
                         [f"{APP}/Diagnostics/Log.swift:4"])

    def test_the_system_scheduler_and_the_test_driver_are_exempt_and_nothing_else(self):
        timer = "func start() {\n    _ = Date()\n    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {}\n}\n"
        self.write(f"{APP}/App/SystemScheduler.swift", timer)
        self.write(f"{APP}/App/TestDriver.swift", timer)
        self.assertEqual(self.lint().returncode, 0)

        self.write(f"{APP}/UI/TestDriver.swift", timer)
        self.write(f"{APP}/App/Scheduler.swift", timer)
        result = self.lint()
        self.assertEqual(result.returncode, 1)
        self.assertEqual(sorted(line.split(": ")[0] for line in result.stdout.splitlines()),
                         [f"{APP}/App/Scheduler.swift:2", f"{APP}/App/Scheduler.swift:3",
                          f"{APP}/UI/TestDriver.swift:2", f"{APP}/UI/TestDriver.swift:3"])

    def test_only_the_app_is_searched(self):
        self.write("Packages/MuxifyCore/Sources/MuxifyCore/Clock.swift", "let now = Date()\n")
        self.write("Tests/MuxifyTests/ClockTests.swift", "let now = Date()\n")
        self.assertEqual(self.lint().returncode, 0)


class CheckClockSearchTests(unittest.TestCase):
    def test_it_exits_2_when_it_cannot_search(self):
        with tempfile.TemporaryDirectory(prefix="muxify-clock-lint-") as temp:
            root = Path(temp)
            (root / "scripts").mkdir()
            shutil.copy(ROOT / "scripts/check-clock.sh", root / "scripts")
            (root / APP).mkdir(parents=True)
            (root / APP / "Clock.swift").write_text("let now = Date()\n")
            tools = root / "tools"
            tools.mkdir()
            for status in [127, 2]:
                with self.subTest(status=status):
                    fake = tools / "rg"
                    fake.write_text(f"#!/bin/sh\nexit {status}\n")
                    fake.chmod(0o755)
                    env = dict(os.environ, PATH=f"{tools}{os.pathsep}{os.environ['PATH']}")
                    result = subprocess.run(["/bin/sh", str(root / "scripts/check-clock.sh")],
                                            env=env, text=True, capture_output=True)
                    self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
                    self.assertIn("needs ripgrep (rg)", result.stderr)


if __name__ == "__main__":
    unittest.main()
