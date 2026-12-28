import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]


class BuildLineTests(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.dir)

    def git(self, folder, *args):
        return subprocess.run(["git", "-C", str(folder), "-c", "user.name=t", "-c", "user.email=t@example.com", *args],
                              check=True, capture_output=True, text=True).stdout.strip()

    def line(self, folder):
        return subprocess.run([str(folder / "scripts/build-line.sh")], check=True, capture_output=True, text=True).stdout.strip()

    def repository(self):
        repo = self.dir / "repo"
        (repo / "scripts").mkdir(parents=True)
        shutil.copy2(ROOT / "scripts/build-line.sh", repo / "scripts/build-line.sh")
        return repo

    def test_every_clone_of_a_commit_prints_the_same_line(self):
        repo = self.repository()
        self.git(repo, "init", "-q")
        self.git(repo, "add", ".")
        self.git(repo, "commit", "-q", "-m", "one")
        expected = f"muxify {self.git(repo, 'rev-parse', 'HEAD')[:8]} {self.git(repo, 'log', '-1', '--format=%ct')}"
        # core.abbrev stands for what the size of a clone does to the length of a short id.
        for length in ("7", "12"):
            clone = self.dir / f"clone-{length}"
            self.git(self.dir, "clone", "-q", "--depth=1", repo.as_uri(), str(clone))
            self.git(clone, "config", "core.abbrev", length)
            self.assertEqual(len(self.git(clone, "rev-parse", "--short", "HEAD")), int(length))
            self.assertEqual(self.line(clone), expected)

    def test_a_folder_without_git_is_a_dev_build(self):
        self.assertEqual(self.line(self.repository()), "muxify dev 0")


if __name__ == "__main__":
    unittest.main()
