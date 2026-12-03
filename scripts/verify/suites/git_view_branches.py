"""The Git View in Branches: checking out a branch, a branch of another Worktree, and deleting a remote branch.

The Git View's keys and accessibility identifiers are in git_view_fixture.py.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.git_view_branches
"""

import subprocess
import time

from scripts.verify.git_view_fixture import GitViewFixture, SHELL
from scripts.verify.sandbox import wait, e2e


class GitViewBranches(GitViewFixture):
    def head(self):
        """The branch the fixture is on, or '' when HEAD is detached."""
        return self.git('branch', '--show-current').strip()

    def history_subjects(self, rs=None):
        return [r.get('accessibilityLabel') for r in self.rows_with_prefix('git-row-commit:', rs)]

    @e2e('seam:git')
    def test_space_on_a_branch_checks_it_out(self):
        self.addCleanup(self.back_to_main)
        self.go_to('3')
        self.select_row('git-row-branch:feature-x')
        self.key('space')
        wait(lambda: self.head() == 'feature-x', 'space did not check out the branch', seconds=10)
        self.go_to('2')
        self.s.wait_rows(lambda rs: self.history_subjects(rs)[:1] == ['feature two'], 'History does not start at the new HEAD', seconds=15)
        self.assertEqual((self.repo/'feature.txt').read_text(), 'feature\nmore\n')

    def ask_to_go_to_worktree(self, branch):
        """space on the branch in Branches, until the Git View has read it as checked out by another Worktree."""
        # R renames in Branches, so it reads the repository again before going there.
        self.key('shift+r')
        self.go_to('3')
        self.select_row('git-row-branch:' + branch)
        self.key('space')
        return self.s.wait_rows(lambda rs: self.menu(rs).get('accessibilityLabel') == 'Go to Worktree?',
                                'space on a branch of another Worktree did not ask to go there')

    @e2e('journey:worktree')
    def test_confirming_goes_to_a_window_with_a_pane_in_that_worktree(self):
        path = self.add_worktree('other-wt-window')
        session = self.s.tmux('new-session', '-d', '-P', '-F', '#{session_id}', '-s', 'gv-wt-window', '-c', str(path), SHELL)
        self.addCleanup(self.s.tmux_ok, 'kill-session', '-t', session)
        window = self.s.tmux('display-message', '-p', '-t', session + ':', '#{window_id}')
        self.addCleanup(self.back_to_fixture_window)
        # Muxify reads tmux on its own timer, about once a second: let it see the Pane before asking.
        time.sleep(3)
        rs = self.ask_to_go_to_worktree('other-wt-window')
        self.assertEqual(self.s.row('git-menu-choice-y', rs).get('accessibilityLabel'), 'Go to fixture-other-wt-window',
                         'the question does not name the Worktree that has the branch')
        self.s.act('action', 'git-menu', 'y')
        self.s.wait_shown(window)
        self.assertFalse(self.s.has('palette-search'), 'Go to… opened although a Window has a Pane there')
        self.assertEqual(self.head(), 'main', 'the branch was checked out')

    @e2e('journey:worktree')
    def test_confirming_with_no_window_in_that_worktree_opens_go_to_on_its_session_path_and_starts_nothing(self):
        path = self.add_worktree('other-wt-none')
        sessions = self.s.tmux('list-sessions', '-F', '#{session_name}')
        self.ask_to_go_to_worktree('other-wt-none')
        self.s.act('action', 'git-menu', 'y')
        self.s.wait_rows(lambda rs: self.s.has('palette-search', rs), 'Go to… did not open')

        def worktree_rows(rs):
            return [r for r in rs if r.get('accessibilityIdentifier', '').startswith('palette-row-session-path:')
                    and r['accessibilityIdentifier'].endswith('fixture-other-wt-none')]
        try:
            rs = self.s.wait_rows(lambda rs: worktree_rows(rs), 'Go to… has no row for the Worktree')
        except AssertionError:
            self.fail('no row: %s' % [(i, r.get('accessibilityValue')) for r in self.s.rows() for i in [r.get('accessibilityIdentifier', '')] if i.startswith('palette')])
        rows = worktree_rows(rs)
        self.assertEqual(len(rows), 1, [i for i in self.s.ids(rs) if i.startswith('palette-row-')])
        self.assertEqual(rows[0].get('accessibilityValue'), 'selected', 'the Worktree\'s row is not under the cursor')
        time.sleep(1)
        self.assertEqual(self.s.tmux('list-sessions', '-F', '#{session_name}'), sessions, 'a Session started without the user')
        self.assertEqual(self.head(), 'main', 'the branch was checked out')
        self.assertTrue(self.is_open(), 'the Git View of the Window that was left closed')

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
