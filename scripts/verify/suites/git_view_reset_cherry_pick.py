"""The Git View's cherry-picks: copying commits with C in one Worktree and pasting them with V in another.

The Git View's keys and accessibility identifiers are in git_view_fixture.py.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.git_view_reset_cherry_pick
"""

import subprocess

from scripts.verify.git_view_fixture import GitViewFixture, SHELL
from scripts.verify.sandbox import wait, e2e


class GitViewResetCherryPick(GitViewFixture):
    def copied_count(self, rs=None):
        part = next((p for p in self.toolbar(rs).split(' · ') if p.endswith(' copied')), None)
        return int(part.split()[0]) if part else 0

    def copy_feature_commits(self):
        """C on both commits of feature-x, from its commits in Branches; then History. Returns their hashes, oldest first."""
        commits = [self.git('rev-parse', 'feature-x~1').strip(), self.git('rev-parse', 'feature-x').strip()]
        self.key('shift+r')
        self.go_to('3')
        self.select_row('git-row-branch:feature-x')
        self.key('enter')
        for sha in commits:
            self.select_row('git-row-commit:' + sha)
            self.key('shift+c')
            self.s.wait_rows(lambda rs: 'copied=1' in self.s.row('git-row-commit:' + sha, rs).get('accessibilityValue', ''),
                             'C did not mark the commit as copied')
        self.go_to('2')
        return commits

    def ask_cherry_pick(self):
        self.key('shift+v')
        return self.s.wait_rows(lambda rs: self.menu(rs).get('accessibilityLabel') == 'Cherry-pick', 'V did not open the cherry-pick menu')

    @e2e('journey:git-loop')
    def test_commits_copied_in_one_worktree_are_pasted_in_the_git_view_of_a_window_in_another(self):
        path = self.add_worktree('pick-wt')
        session = self.s.tmux('new-session', '-d', '-P', '-F', '#{session_id}', '-s', 'gv-pick-wt', '-c', str(path), SHELL)
        self.addCleanup(self.s.tmux_ok, 'kill-session', '-t', session)
        window = self.s.tmux('display-message', '-p', '-t', session + ':', '#{window_id}')
        self.addCleanup(self.back_to_fixture_window)
        commits = self.copy_feature_commits()
        self.close_git_view()
        self.s.show(window)
        self.open_git_view()
        self.key('2')
        rs = self.s.wait_rows(lambda rs: self.copied_count(rs) == 2, 'the other Worktree\'s Git View does not show the copies')
        self.assertIn('linked worktree', self.s.row('git-toolbar', rs).get('accessibilityLabel', ''))
        self.ask_cherry_pick()
        self.s.act('action', 'git-menu', 'y')
        log = lambda: subprocess.run(['/usr/bin/git', '-C', str(path), 'log', '--format=%s', '-2'], capture_output=True, text=True).stdout.split('\n')[:2]
        wait(lambda: log() == ['feature two', 'feature one'], 'y did not cherry-pick the commits into the other Worktree', seconds=10)
        self.s.wait_rows(lambda rs: self.copied_count(rs) == 0, 'the paste did not clear the copied commits')
        # Cleared for everyone: the first Window's Git View shows none either.
        self.close_git_view()
        self.back_to_fixture_window()
        self.open_git_view()
        self.assertEqual(self.copied_count(), 0, 'the first Worktree\'s Git View still shows the copies')
        self.assertEqual(self.git('log', '--format=%s', '-1').strip(), 'third commit', 'the paste changed the first Worktree')
        self.assertEqual(len(commits), 2)
