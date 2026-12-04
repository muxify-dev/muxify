"""The Git View in Changes: what the tabs draw again. What j draws again is a row of perf_redraw, and the repository
watcher is a row of the seam:git check in git_view_remotes.

The Git View's keys and accessibility identifiers are in git_view_fixture.py.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.git_view_changes
"""

import sys
import time

from scripts.verify.git_view_fixture import GitViewFixture


class GitViewChanges(GitViewFixture):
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
