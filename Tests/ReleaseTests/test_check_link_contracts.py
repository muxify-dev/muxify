import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
EVENTS = "Sources/Muxify/Workspace/EnvironmentLink.swift"
CONTRACTS = "Tests/MuxifyTests/LinkContractTests.swift"

EVENT_ENUM = """import Foundation

/// One event of a link's subscription.
enum EnvironmentEvent {
    /// The records.
    case topics(TopicContents)
    case changed
    case first, second
    case focusChanged(window: String, other: Int)
}

enum AnotherEnum {
    case notAnEvent
}
"""

ALL_COVERED = """final class LinkContractTests: XCTestCase {
    func testTheFirstEvents() async throws {
        try await contract(covers: [.topics, .changed]) { _ in [] }
    }

    func testTheRest() async throws {
        try await contract(covers: [.first,.second, .focusChanged]) { _ in [] }
    }

    func testAnError() async throws {
        try await contract(covers: []) { _ in [] }
    }
}
"""


class CheckLinkContractsTests(unittest.TestCase):
    """scripts/check-link-contracts.sh on fixture source trees."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="muxify-contract-lint-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        (self.root / "scripts").mkdir()
        shutil.copy(ROOT / "scripts/check-link-contracts.sh", self.root / "scripts")
        self.write(EVENTS, EVENT_ENUM)
        self.write(CONTRACTS, ALL_COVERED)

    def write(self, relative, content):
        path = self.root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)

    def lint(self):
        return subprocess.run(["/bin/sh", str(self.root / "scripts/check-link-contracts.sh")],
                              text=True, capture_output=True)

    def test_every_case_with_a_contract_passes(self):
        result = self.lint()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stdout, "")

    def test_a_case_with_no_contract_fails_and_names_it(self):
        self.write(CONTRACTS, ALL_COVERED.replace(", .focusChanged", "").replace(".topics, ", ""))
        result = self.lint()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertEqual(result.stdout.splitlines(), [
            f"{EVENTS}: EnvironmentEvent.topics has no link contract test",
            f"{EVENTS}: EnvironmentEvent.focusChanged has no link contract test",
        ])
        self.assertIn("covers: list", result.stderr)
        self.assertIn("docs/testing.md", result.stderr)

    def test_a_new_case_needs_a_contract(self):
        self.write(EVENTS, EVENT_ENUM.replace("    case changed\n", "    case changed\n    case serverStopped(lastLine: String)\n"))
        result = self.lint()
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout.splitlines(), [f"{EVENTS}: EnvironmentEvent.serverStopped has no link contract test"])

    def test_a_covers_list_in_a_comment_does_not_count(self):
        self.write(CONTRACTS, ALL_COVERED.replace("        try await contract(covers: [.topics, .changed])",
                                                  "        // try await contract(covers: [.topics, .changed])\n"
                                                  "        try await contract(covers: [.changed])"))
        result = self.lint()
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout.splitlines(), [f"{EVENTS}: EnvironmentEvent.topics has no link contract test"])

    def test_a_case_of_another_enum_needs_no_contract(self):
        self.assertNotIn("notAnEvent", self.lint().stdout)

    def test_it_exits_2_without_the_files_or_the_enum(self):
        (self.root / CONTRACTS).unlink()
        result = self.lint()
        self.assertEqual(result.returncode, 2)
        self.assertIn("could not find", result.stderr)

        self.write(CONTRACTS, ALL_COVERED)
        self.write(EVENTS, "enum SomethingElse {\n    case one\n}\n")
        result = self.lint()
        self.assertEqual(result.returncode, 2)
        self.assertIn("found no case of EnvironmentEvent", result.stderr)


if __name__ == "__main__":
    unittest.main()
