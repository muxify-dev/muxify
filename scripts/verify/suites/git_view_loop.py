"""The Git View's journey: a change opened in the editor, also from a scrolled diff, staged, committed, a branch, and a
merge that conflicts.

The Git View's keys and accessibility identifiers are in git_view_fixture.py.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.git_view_loop
"""

import time

from scripts.verify.git_view_fixture import GitViewFixture, SHELL
from scripts.verify.sandbox import wait, e2e, scaled

BRANCH = 'loop-side'
MESSAGE = 'loop commit'


class GitViewLoop(GitViewFixture):
    def in_progress(self):
        git_dir = self.repo/self.git('rev-parse', '--git-dir').strip()
        return (git_dir/'MERGE_HEAD').exists()

    def head(self):
        return self.git('rev-parse', '--abbrev-ref', 'HEAD').strip()

    def put_back(self, before):
        """Ends a merge the journey left, and puts main back where it was before the journey."""
        self.git_try('merge', '--abort')
        self.git_try('checkout', '-q', '-f', 'main')
        self.git_try('branch', '-q', '-D', BRANCH)
        self.git('reset', '-q', '--hard', before)

    def commit_with_git(self, name, text, message):
        (self.repo/name).write_text(text)
        self.git('add', name)
        self.git('commit', '-q', '-m', message)

    def to_branches(self, head):
        """Reads the repository again and shows Branches, once they show `head` checked out. R renames in Branches, so
        it comes first, from Changes.

        git checks a branch out before the app reads the repository again, and the app reads Branches apart from
        Changes. Until Branches show the checkout, M and space act on the branch that was checked out before: M on it
        opens no menu, and space on it does nothing."""
        self.key('1')
        self.key('shift+r')
        self.go_to('3')
        self.s.wait_rows(lambda rs: 'head=1' in self.s.row('git-row-branch:' + head, rs).get('accessibilityValue', ''),
                         lambda: 'Branches do not show %s checked out: %s' % (head, [
                             (row['accessibilityIdentifier'], row.get('accessibilityValue'))
                             for row in self.rows_with_prefix('git-row-branch:', self.s.rows())]), seconds=10)

    def change_status(self, name, rs=None):
        return self.status(self.s.row('git-row-change:' + name, rs))

    @e2e('journey:git-loop')
    def test_a_change_opens_in_the_editor_is_staged_committed_branched_and_merged_through_a_conflict(self):
        # The journey starts from a clean main: the fixture's own Changes are put back after it.
        before = self.git('rev-parse', 'HEAD').strip()
        self.git('stash', 'push', '-q', '-u', '-m', 'e2e loop')
        self.addCleanup(self.git, 'stash', 'pop', '-q', '--index')
        self.addCleanup(self.put_back, before)
        note = self.repo/'loop-note.txt'
        self.addCleanup(note.unlink, missing_ok=True)

        # Change: one changed word, then a line with no pair, and a second file to go away to and back from.
        (self.repo/'tracked.txt').write_text('one\nthe quick red fox\ntracked added line\n')
        note.write_text('note\n')
        self.key('shift+r')
        self.s.wait_rows(lambda rs: self.change_status('tracked.txt', rs) == ' M' and self.s.has('git-row-change:loop-note.txt', rs),
                         'Changes do not list the change', seconds=10)

        # Open in the editor from the list: the file's first changed line, in a new Window. Its close goes back to the
        # Git View, also when the Git View's Window is not the Session's last Window.
        later = self.s.tmux('new-window', '-d', '-P', '-F', '#{window_id}', '-t', self.session + ':', '-c', str(self.repo), SHELL)
        self.addCleanup(self.s.tmux_ok, 'kill-window', '-t', later)
        self.select_change('tracked.txt')
        new, file, line = self.press_e()
        self.assertEqual((file, line), (str(self.repo.resolve()/'tracked.txt'), 2), 'e does not open the first changed line')
        self.assertFalse(self.is_open(), 'the new Window shows a Git View')
        self.s.tmux('kill-window', '-t', new)
        self.s.wait_shown(self.window)
        time.sleep(scaled(2))  # absence: the app does not leave the Window with the Git View after the editor closed.
        self.assertEqual(self.s.tmux('display-message', '-p', '-t', self.session + ':', '#{window_id}'), self.window,
                         'the app left the Window with the Git View after the editor closed')
        self.assertTrue(self.is_open(), 'the Git View did not stay open in the Window it was left in')
        self.s.tmux_ok('kill-window', '-t', later)

        # Open in the editor from the diff: the line under the cursor. The cursor starts on the first change, the
        # removed line: two lines down is the added line 3.
        self.key('enter')
        self.s.wait_rows(lambda rs: any(r.get('accessibilityLabel') == 'tracked added line' for r in rs), 'the diff does not show')
        self.key('j')
        self.key('j')
        new, file, line = self.press_e()
        self.assertEqual((file, line), (str(self.repo.resolve()/'tracked.txt'), 3), 'the added line does not open at its number')
        self.leave(new)

        # Open in the editor from a scrolled diff: a swipe takes the cursor's line above the top, so j starts from the
        # top of the diff, not from the cursor out of sight.
        long = self.repo/'loop-long.txt'
        long.write_text(''.join('loop-long.txt line %d\n' % n for n in range(1, 301)))
        self.addCleanup(long.unlink, missing_ok=True)
        # The keys are in the diff: the Git View opened again reads the new file and has the keys in Changes.
        self.close_git_view()
        self.open_git_view()
        self.select_change('loop-long.txt')
        self.key('enter')
        self.s.wait_rows(lambda rs: self.s.row('git-line-1', rs).get('accessibilityLabel') == 'loop-long.txt line 1',
                         'the diff of loop-long.txt does not show')
        self.s.act('scroll', 'git-line-1', wheel=True, by=150, steps=3)
        self.key('j')
        new, file, line = self.press_e()
        self.assertEqual(file, str(self.repo.resolve()/'loop-long.txt'), 'e opened another file')
        self.assertGreater(line, 3, 'j went on from the cursor out of sight, not from the top of the diff')
        self.leave(new)
        long.unlink()

        # Open in the editor while the diff is read, and go to another Window meanwhile: the editor opens behind it.
        # git runs a textconv for a patch and not for --numstat, so only the diff of tracked.txt waits.
        self.close_git_view()
        self.open_git_view()
        elsewhere = self.s.tmux('new-session', '-d', '-P', '-F', '#{window_id}', '-s', 'gv-elsewhere', '-c', str(self.repo), SHELL)
        self.addCleanup(self.s.tmux_ok, 'kill-session', '-t', 'gv-elsewhere')
        self.git('config', 'diff.slow.textconv', 'sleep 3; cat')
        self.addCleanup(self.git_try, 'config', '--unset', 'diff.slow.textconv')
        attributes = self.repo/'.git/info/attributes'
        attributes.write_text('tracked.txt diff=slow\n')
        self.addCleanup(attributes.unlink, missing_ok=True)
        # Away and back, so the diff of tracked.txt is read again with the textconv.
        self.select_change('loop-note.txt')
        self.select_change('tracked.txt')
        self.editor_out.unlink(missing_ok=True)
        before_windows = self.windows()
        self.key('e')
        self.s.show(elsewhere)
        wait(self.editor_out.exists, 'the editor command did not run', seconds=20)
        (new,) = self.windows() - before_windows
        self.addCleanup(self.s.tmux_ok, 'kill-window', '-t', new)
        self.assertEqual(self.editor_out.read_text().split('\n')[0], str(self.repo.resolve()/'tracked.txt'))
        # absence: the app goes to a new Window at its next read of tmux, about once a second, and must not go to the editor's.
        time.sleep(scaled(2))
        self.s.wait_shown(elsewhere, seconds=2)
        self.s.tmux_ok('kill-window', '-t', new)
        self.git_try('config', '--unset', 'diff.slow.textconv')
        attributes.unlink(missing_ok=True)
        note.unlink()
        self.back_to_fixture_window()
        self.close_git_view()
        self.open_git_view()

        # Stage: space on the change.
        self.s.wait_rows(lambda rs: not self.s.has('git-row-change:loop-note.txt', rs), 'Changes still list loop-note.txt', seconds=10)
        self.select_change('tracked.txt')
        self.key('space')
        self.s.wait_rows(lambda rs: self.change_status('tracked.txt', rs) == 'M ', 'space did not stage tracked.txt', seconds=10)

        # Commit: c opens the commit box, and its Commit commits what is staged.
        self.key('c')
        self.s.wait_rows(lambda rs: self.s.has('git-commit-summary', rs), 'c did not open the commit box')
        self.s.act('set', 'git-commit-summary', MESSAGE)
        self.s.act('action', 'git-commit-box', 'Commit')
        wait(lambda: self.git('log', '-1', '--format=%s').strip() == MESSAGE, 'Commit did not commit', seconds=10)
        self.s.wait_rows(lambda rs: not self.s.has('git-commit-box', rs) and not self.s.has('git-row-change:tracked.txt', rs),
                         'the commit box stays open, or Changes still list tracked.txt', seconds=10)

        # A branch: n in Branches asks for its name and checks it out. It gets a commit that main then also changes.
        self.to_branches('main')
        self.select_row('git-row-branch:main')
        self.key('n')
        self.answer_prompt("New branch name (branch is off of 'main')", BRANCH)
        wait(lambda: self.head() == BRANCH, 'n did not check out the new branch', seconds=10)
        self.commit_with_git('conflict.txt', 'side\n', 'side change')
        # space on main checks it out again.
        self.to_branches(BRANCH)
        self.select_row('git-row-branch:main')
        self.key('space')
        wait(lambda: self.head() == 'main', 'space did not check out main', seconds=10)
        self.commit_with_git('conflict.txt', 'main\n', 'main change')

        # A merge that conflicts: M then n stays in progress and says so.
        self.to_branches('main')
        self.select_row('git-row-branch:' + BRANCH)
        self.key('shift+m')
        self.s.wait_rows(lambda rs: self.menu(rs).get('accessibilityLabel') == "Merge '%s' into 'main'" % BRANCH,
                         lambda: 'shift+m did not open the merge menu: %s' % self.s.row('git-write-error').get('accessibilityValue'))
        self.s.act('action', 'git-menu', 'n')
        # The banner's row can reach a dump before its message does, so the wait is for the message.
        conflicted = "Merging '%s' into 'main' conflicted" % BRANCH
        self.s.wait_rows(lambda rs: conflicted in (self.s.row('git-write-error', rs).get('accessibilityValue') or ''),
                         lambda: 'the conflicting merge did not say so: %r' % self.s.row('git-write-error').get('accessibilityValue'),
                         seconds=10)
        self.assertTrue(self.in_progress(), 'the conflicting merge did not stay in progress')
        self.s.wait_rows(lambda rs: 'Merging' in self.toolbar(rs), 'the toolbar does not say Merging', seconds=10)
        # Staging the resolved file asks to continue; c opens the merge's commit box; m then c concludes the merge.
        self.key('1')
        (self.repo/'conflict.txt').write_text('resolved\n')
        self.key('shift+r')
        self.s.wait_rows(lambda rs: self.s.has('git-row-change:conflict.txt', rs), 'Changes do not list conflict.txt', seconds=10)
        self.key('space')
        self.s.wait_rows(lambda rs: self.menu(rs).get('accessibilityLabel') == 'Continue the merge?', 'staging did not ask to continue')
        self.s.act('action', 'git-menu', 'escape')
        self.s.wait_rows(lambda rs: not self.s.has('git-menu', rs), 'escape did not close the question')
        self.key('c')
        self.s.wait_rows(lambda rs: self.s.has('git-commit-box', rs), 'c did not open the commit box of the merge')
        self.key('escape')
        self.key('m')
        self.s.wait_rows(lambda rs: self.menu(rs).get('accessibilityLabel') == 'Merge options', 'm did not open Merge options')
        self.s.act('action', 'git-menu', 'c')
        wait(lambda: not self.in_progress(), 'm then c did not conclude the merge', seconds=10)
        self.assertEqual(len(self.git('rev-list', '--parents', '-1', 'HEAD').split()) - 1, 2, 'the merge made no merge commit')
