"""The Git View in Changes: reading the repository again by itself after a commit typed in a Pane, and what j and
the tabs draw again.

The Git View's keys and accessibility identifiers are in git_view_fixture.py.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.git_view_changes
"""

import shlex
import sys
import time

from scripts.verify.git_view_fixture import GitViewFixture
from scripts.verify.sandbox import wait, e2e

# How long the check holds the History read back: under the Git View's 10-second read, which would start the reads again.
HISTORY_DELAY = 6


class GitViewChanges(GitViewFixture):
    def selected(self, key, rs):
        return 'selected=1' in self.s.row(key, rs).get('accessibilityValue', '')

    @e2e('perf:redraw')
    def test_j_draws_only_the_row_it_leaves_and_the_row_it_reaches(self):
        self.diagnostics_on()
        for name in ['drawn-a.txt', 'drawn-b.txt']:
            path = self.repo/name
            path.write_text('drawn\n')
            self.addCleanup(path.unlink)
        self.key('shift+r')
        self.s.wait_rows(lambda rs: self.s.has('git-row-change:drawn-b.txt', rs), 'Changes did not list the new files', seconds=10)
        # History, shown once, keeps its list built behind Changes.
        self.key('2')
        self.s.wait_rows(lambda rs: self.rows_with_prefix('git-row-commit:', rs), 'History did not show')
        self.key('1')
        self.select_change('drawn-a.txt')
        # Let what the open and the read drew settle before the count starts.
        time.sleep(1)
        self.s.driver('counts', reset=True)
        self.key('j')
        self.s.wait_rows(lambda rs: self.selected('git-row-change:drawn-b.txt', rs), 'j did not select the next change')
        time.sleep(1)
        counts = self.s.driver('counts', reset=True)['counts']
        print('git_view_changes: drawn for j: %s' % counts, file=sys.stderr)
        for view in ['GitToolbar', 'GitFilterField', 'GitListHeader', 'GitListView', 'GitListRows']:
            self.assertEqual(counts.get(view, 0), 0, 'j drew %s again: %s' % (view, counts))
        self.assertLessEqual(counts.get('GitListRow', 0), 2, 'j drew rows it neither left nor reached: %s' % counts)

    def test_a_tab_shown_again_is_as_it_was_left_and_another_tabs_rows_are_not_read_out(self):
        self.diagnostics_on()
        self.key('3')
        self.s.wait_rows(lambda rs: self.s.has('git-row-branch:main', rs), 'Branches did not show')
        self.key('1')
        rs = self.s.wait_rows(lambda rs: self.s.row('git-tab-changes', rs).get('accessibilityValue') == 'selected', '1 did not show Changes')
        # Branches stays built behind Changes, out of the accessibility tree.
        self.assertEqual([], self.rows_with_prefix('git-row-branch:', rs), 'the rows of a tab not shown are read out')
        self.assertFalse(self.s.has('git-list-branches', rs), 'the list of a tab not shown is read out')
        time.sleep(1)
        self.s.driver('counts', reset=True)
        self.key('3')
        self.s.wait_rows(lambda rs: self.s.has('git-row-branch:main', rs), 'Branches did not show again')
        self.key('1')
        self.s.wait_rows(lambda rs: self.s.has('git-list-changes', rs) and not self.s.has('git-list-branches', rs), '1 did not show Changes again')
        time.sleep(1)
        counts = self.s.driver('counts', reset=True)['counts']
        print('git_view_changes: drawn for 3 then 1: %s' % counts, file=sys.stderr)
        self.assertEqual(counts.get('GitListView', 0), 0, 'a tab shown again drew its list again: %s' % counts)
        self.assertEqual(counts.get('GitListRows', 0), 0, 'a tab shown again built its rows again: %s' % counts)

    @e2e('seam:git')
    def test_a_commit_in_a_pane_takes_the_files_out_of_changes_without_r(self):
        # The Git View watches the repository, so it reads it again by itself well within the 10 seconds of its
        # timer. No key is pressed: the file shows in Changes, then leaves them after a commit typed in the Pane.
        name = 'z-watch-commit.txt'
        message = 'watched commit'
        path = self.repo/name

        def clean_up():
            if self.git('log', '-1', '--format=%s').strip() == message:
                self.git('reset', '-q', '--soft', 'HEAD~1')
            self.git('reset', '-q', '--', name)
            path.unlink(missing_ok=True)
        self.addCleanup(clean_up)
        path.write_text('watched\n')
        self.s.wait_rows(lambda rs: self.s.has('git-row-change:' + name, rs),
                         'Changes do not list %s without R' % name, seconds=6)
        # Only this file is committed: staged.txt stays staged for the checks that follow.
        command = 'cd %s && git add -- %s && git commit -q -m %s -- %s' % (
            shlex.quote(str(self.repo)), name, shlex.quote(message), name)
        self.s.tmux('send-keys', '-t', self.window, '-l', command)
        self.s.tmux('send-keys', '-t', self.window, 'Enter')
        wait(lambda: self.git('log', '-1', '--format=%s').strip() == message, 'the Pane did not commit', seconds=10)
        self.s.wait_rows(lambda rs: not self.s.has('git-row-change:' + name, rs),
                         'the committed file stays in Changes without R', seconds=6)
