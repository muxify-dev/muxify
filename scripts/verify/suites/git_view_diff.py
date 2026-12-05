"""The Git View: e and the editor. What a file's diff draws again is a row of perf_redraw.

The Git View's keys and accessibility identifiers are in git_view_fixture.py.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.git_view_diff
"""

from scripts.verify.git_view_fixture import GitViewFixture


class GitViewDiff(GitViewFixture):
    def long_change(self, name):
        """A new file of 300 lines, selected in Changes, with its diff shown, the keys in the diff and the cursor on its
        first line."""
        path = self.repo/name
        path.write_text(''.join('%s line %d\n' % (name, n) for n in range(1, 301)))
        self.addCleanup(path.unlink)
        self.select_change(name)
        self.key('enter')
        self.s.wait_rows(lambda rs: self.s.row('git-line-1', rs).get('accessibilityLabel') == name + ' line 1',
                         'the diff of %s does not show' % name)

    def test_j_after_the_cursor_scrolled_out_of_sight_starts_from_the_top_of_the_diff(self):
        self.long_change('scrolled.txt')
        # A swipe of a few lines takes the cursor's line above the top.
        self.s.act('scroll', 'git-line-1', wheel=True, by=150, steps=3)
        self.key('j')
        new, file, line = self.press_e()
        self.assertEqual(file, str(self.repo.resolve()/'scrolled.txt'), 'e opened another file')
        self.assertGreater(line, 3, 'j went on from the cursor out of sight, not from the top of the diff')
        self.leave(new)
