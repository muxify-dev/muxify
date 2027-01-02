"""Tests of scripts/pick-checks: python3 -m unittest scripts.test_pick_checks"""

import pathlib
import subprocess
import unittest

REPO = pathlib.Path(__file__).resolve().parents[1]
CORE = 'Packages/MuxifyCore/'
EVERY_SUITE = ['make local-check', 'env -u TMUX -u TMUX_PANE make verify', 'make verify-gate']


class PickChecksTest(unittest.TestCase):
    def pick(self, *files):
        return subprocess.run([str(REPO/'scripts/pick-checks'), *files], capture_output=True, text=True, check=True).stdout.splitlines()

    def test_a_document_or_a_skill_needs_only_the_local_check(self):
        self.assertEqual(self.pick('README.md', 'docs/verify.md', '.agents/skills/land-on-main/SKILL.md'), ['make local-check'])

    def test_a_shared_script_needs_only_the_local_check(self):
        self.assertEqual(self.pick('scripts/shared-scripts', 'scripts/good_to_ship.py', 'scripts/ship_parts.py'), ['make local-check'])

    def test_any_other_file_needs_every_suite(self):
        for file in 'Sources/Muxify/App.swift', CORE + 'Sources/MuxifyCore/GoTo.swift', 'Makefile', 'scripts/verify/run.py', 'scripts/full-run.sh':
            with self.subTest(file):
                self.assertEqual(self.pick('README.md', file), EVERY_SUITE)

    def test_what_an_older_program_meets_lands_alone(self):
        for file in CORE + 'Sources/MuxifyCore/State/StateDatabase.swift', CORE + 'Tests/MuxifyCoreTests/Fixtures/Protocol/1-first-server/hello.json':
            with self.subTest(file):
                self.assertEqual(self.pick(file), EVERY_SUITE + ['LANDS-ALONE ' + file])

    def test_the_files_that_land_alone_exist(self):
        self.assertTrue((REPO/CORE/'Sources/MuxifyCore/State/StateDatabase.swift').is_file())
        self.assertTrue((REPO/CORE/'Tests/MuxifyCoreTests/Fixtures/Protocol').is_dir())


if __name__ == '__main__':
    unittest.main()
