"""The Git View's merges: M and its merge menu, a merge that conflicts, and the operation menu of m.

The Git View's keys and accessibility identifiers are in git_view_fixture.py.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.git_view_merge_rebase
"""

from scripts.verify.git_view_fixture import GitViewFixture
from scripts.verify.sandbox import wait, e2e


class GitViewMergeRebase(GitViewFixture):
    def in_progress(self):
        names = self.git('rev-parse', '--git-dir').strip()
        git_dir = (self.repo/names)
        return any((git_dir/name).exists() for name in ['MERGE_HEAD', 'rebase-merge', 'rebase-apply', 'CHERRY_PICK_HEAD'])

    def ask_operation(self, title):
        self.key('m')
        return self.s.wait_rows(lambda rs: self.menu(rs).get('accessibilityLabel') == title, 'm did not open ' + title)

    def resolve_and_stage(self):
        (self.repo/'conflict.txt').write_text('resolved\n')
        self.key('shift+r')
        self.s.wait_rows(lambda rs: self.s.has('git-row-change:conflict.txt', rs), 'Changes do not list conflict.txt', seconds=10)
        self.key('space')

    def merge_fixture(self, kind):
        """Sets the fixture's changes aside and makes `m-side`, one commit: `ahead` on a new file, and main stays where
        it was, so main can fast-forward to it; `conflict` on `conflict.txt`, which main then also changes. Everything is
        put back after the check."""
        self.git('stash', 'push', '-q', '-u', '-m', 'e2e merge')
        self.addCleanup(self.git, 'stash', 'pop', '-q', '--index')
        self.addCleanup(self.undo_merge, self.git('rev-parse', 'HEAD').strip())
        self.git('checkout', '-q', '-b', 'm-side')
        name = 'conflict.txt' if kind == 'conflict' else 'merged.txt'
        (self.repo/name).write_text('side\n')
        self.git('add', name)
        self.git('commit', '-q', '-m', 'side change')
        self.git('checkout', '-q', 'main')
        if kind == 'conflict':
            (self.repo/name).write_text('main\n')
            self.git('add', name)
            self.git('commit', '-q', '-m', 'main change')

    def undo_merge(self, before):
        self.git_try('merge', '--abort')
        self.git_try('checkout', '-q', '-f', 'main')
        self.git_try('branch', '-q', '-D', 'm-side')
        self.git('reset', '-q', '--hard', before)

    def ask_merge(self, branch='m-side'):
        # R renames in Branches, so it comes first, from Changes.
        self.key('1')
        self.key('shift+r')
        self.go_to('3')
        self.select_row('git-row-branch:' + branch)
        self.key('shift+m')
        return self.s.wait_rows(lambda rs: self.menu(rs).get('accessibilityLabel') == "Merge '%s' into 'main'" % branch,
                                'shift+m did not open the merge menu')

    def parents(self):
        return len(self.git('rev-list', '--parents', '-1', 'HEAD').split()) - 1

    @e2e('journey:git-loop')
    def test_a_merge_that_conflicts_stays_in_progress_and_m_continues_it_and_c_opens_its_commit(self):
        self.merge_fixture('conflict')
        self.ask_merge()
        self.s.act('action', 'git-menu', 'n')
        rs = self.s.wait_rows(lambda rs: self.s.has('git-write-error', rs), 'the conflicting merge did not say so', seconds=10)
        self.assertIn("Merging 'm-side' into 'main' conflicted", self.s.row('git-write-error', rs).get('accessibilityValue', ''))
        self.assertTrue(self.in_progress(), 'the conflicting merge did not stay in progress')
        self.s.wait_rows(lambda rs: 'Merging' in self.s.row('git-toolbar', rs).get('accessibilityLabel', ''), 'the toolbar does not say Merging', seconds=10)
        self.key('1')
        self.resolve_and_stage()
        self.s.wait_rows(lambda rs: self.menu(rs).get('accessibilityLabel') == 'Continue the merge?', 'staging did not ask to continue')
        self.s.act('action', 'git-menu', 'escape')
        self.s.wait_rows(lambda rs: not self.s.has('git-menu', rs), 'escape did not close the question')
        self.key('c')
        self.s.wait_rows(lambda rs: self.s.has('git-commit-box', rs), 'c did not open the commit box of the merge')
        self.key('escape')
        self.ask_operation('Merge options')
        self.s.act('action', 'git-menu', 'c')
        wait(lambda: not self.in_progress(), 'm then c did not conclude the merge', seconds=10)
        self.assertEqual(self.parents(), 2)
