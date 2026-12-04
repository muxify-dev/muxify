"""The Git View in Branches: deleting a remote branch. A checkout through space is a row of the seam:git check in
git_view_remotes, and going to a branch's Worktree is a step of the journey:worktree check in topics_worktrees_sidebar.

The Git View's keys and accessibility identifiers are in git_view_fixture.py.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.git_view_branches
"""

import subprocess
import time

from scripts.verify.git_view_fixture import GitViewFixture
from scripts.verify.sandbox import wait


class GitViewBranches(GitViewFixture):
    def branches(self):
        return self.git('branch', '--format=%(refname:short)').split()

    def drop_branch(self, name):
        """Cleanup for a branch that the test may have deleted already."""
        if name in self.branches():
            self.git('branch', '-q', '-D', name)

    def ask_to_delete(self, branch):
        """d on the branch in Branches, after reading the repository again (R renames in Branches, so it comes first)."""
        self.key('shift+r')
        self.go_to('3')
        self.select_row('git-row-branch:' + branch)
        self.key('d')
        return self.s.wait_rows(lambda rs: self.menu(rs).get('accessibilityLabel') == 'Delete branch',
                                'd in Branches did not open the delete menu')

    def remote_branches(self, origin):
        return subprocess.run(['/usr/bin/git', '--git-dir', str(origin), 'branch', '--format=%(refname:short)'],
                              capture_output=True, text=True).stdout.split()

    def tracked_branch(self, name, origin):
        self.git('branch', name, 'main')
        self.addCleanup(self.drop_branch, name)
        self.git('push', '-q', '-u', 'origin', name)

    def confirm_remote_delete(self, key, name, origin):
        self.tracked_branch(name, origin)
        rs = self.ask_to_delete(name)
        for choice in 'cr' if key == 'r' else 'crb':
            self.assertTrue(self.s.has('git-menu-choice-' + choice, rs), 'no choice ' + choice)
        self.s.act('action', 'git-menu', key)
        self.s.wait_rows(lambda rs: self.menu(rs).get('accessibilityLabel') in ('Delete remote branch', 'Delete local and remote branch')
                         and self.s.has('git-menu-choice-y', rs), 'the remote delete did not ask first')
        time.sleep(.5)
        self.assertIn(name, self.remote_branches(origin), 'opening the confirmation deleted the remote branch')

    def test_r_deletes_the_remote_branch_after_asking_and_keeps_the_local_one(self):
        origin = self.bare_remote('del-remote')
        self.confirm_remote_delete('r', 'rem-r', origin)
        self.s.act('action', 'git-menu', 'y')
        wait(lambda: 'rem-r' not in self.remote_branches(origin), 'y did not delete the remote branch', seconds=15)
        self.assertIn('rem-r', self.branches(), 'the local branch went')

    def test_b_deletes_the_remote_and_then_the_local_branch(self):
        origin = self.bare_remote('del-both')
        self.confirm_remote_delete('b', 'rem-b', origin)
        self.s.act('action', 'git-menu', 'y')
        wait(lambda: 'rem-b' not in self.remote_branches(origin) and 'rem-b' not in self.branches(),
             'y did not delete both branches', seconds=15)
