"""The Git View: what a file's diff draws again, e and the editor, and an Empty Topic page.

The Git View's keys and accessibility identifiers are in git_view_fixture.py.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.git_view_diff
"""

import json
import shlex
import sys
import time

from scripts.verify.git_view_fixture import GitViewFixture, SHELL
from scripts.verify.sandbox import wait, e2e
from scripts.verify.topic_records import ALL_ABOVE, TopicRecords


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

    @e2e('perf:redraw')
    def test_j_draws_no_diff_row_again_and_a_scroll_draws_only_the_rows_it_shows(self):
        self.diagnostics_on()
        self.long_change('drawn.txt')
        # Let the rows that showed settle before the count starts.
        time.sleep(1)
        self.s.driver('counts', reset=True)
        for _ in range(4):
            self.key('j')
        time.sleep(1)
        counts = self.s.driver('counts', reset=True)['counts']
        print('git_view_diff: drawn for 4 j: %s' % counts, file=sys.stderr)
        self.assertEqual(counts.get('GitDiffRow', 0), 0, 'j drew diff rows again: %s' % counts)
        # Each j draws the selection of the line it leaves and of the line it goes to.
        self.assertLessEqual(counts.get('GitLineSelection', 0), 8, 'j drew the selection of lines it does not touch: %s' % counts)
        self.s.act('scroll', 'git-line-1', by=600, steps=20)
        time.sleep(1)
        counts = self.s.driver('counts', reset=True)['counts']
        print('git_view_diff: drawn for a scroll of 600 points in 20 steps: %s' % counts, file=sys.stderr)
        # Each row that comes into view is made once; 600 points bring under 50 lines.
        self.assertLess(counts.get('GitDiffRow', 0), 100, 'a scroll drew the rows on screen again: %s' % counts)

    def test_j_after_the_cursor_scrolled_out_of_sight_starts_from_the_top_of_the_diff(self):
        self.long_change('scrolled.txt')
        # A swipe of a few lines takes the cursor's line above the top.
        self.s.act('scroll', 'git-line-1', wheel=True, by=150, steps=3)
        self.key('j')
        new, file, line = self.press_e()
        self.assertEqual(file, str(self.repo.resolve()/'scrolled.txt'), 'e opened another file')
        self.assertGreater(line, 3, 'j went on from the cursor out of sight, not from the top of the diff')
        self.leave(new)

    def windows(self):
        return set(self.s.tmux('list-windows', '-t', self.session + ':', '-F', '#{window_id}').split())

    def press_e(self):
        """Performs e, and returns the Window it opened and the file and line the editor command got. The app
        switches to the new Window."""
        self.editor_out.unlink(missing_ok=True)
        before = self.windows()
        self.key('e')
        wait(lambda: self.windows() - before, 'e did not open a Window', seconds=10)
        (new,) = self.windows() - before
        self.s.wait_shown(new)
        wait(self.editor_out.exists, 'the editor command did not run', seconds=10)
        file, line = self.editor_out.read_text().split('\n')[:2]
        self.assertEqual(self.s.tmux('display-message', '-p', '-t', new, '#{session_id}'), self.session, 'e opened a Window in another Session')
        self.assertEqual(self.s.tmux('display-message', '-p', '-t', new, '#{pane_current_path}'), str(self.repo.resolve()),
                         'the editor does not run in the repository root')
        return new, file, int(line)

    def leave(self, new):
        """Closes the editor's Window and goes back to the one with the Git View, which is as it was left."""
        self.s.tmux('kill-window', '-t', new)
        self.s.show(self.window)
        self.assertTrue(self.is_open(), 'the Git View did not stay open in the Window it was left in')

    @e2e('journey:git-loop')
    def test_e_in_the_diff_opens_the_line_under_the_cursor(self):
        self.select_change('tracked.txt')
        self.key('enter')
        self.s.wait_rows(lambda rs: any(r.get('accessibilityLabel') == 'tracked added line' for r in rs), 'the diff does not show')
        # The cursor starts on the first change, the removed line: two lines down is the added line 3.
        self.key('j')
        self.key('j')
        new, file, line = self.press_e()
        self.assertEqual((file, line), (str(self.repo.resolve()/'tracked.txt'), 3), 'the added line does not open at its number')
        self.leave(new)

    @e2e('journey:git-loop')
    def test_e_in_a_list_opens_the_files_first_changed_line_in_a_new_window_and_closing_it_goes_back_to_the_git_view(self):
        # The Git View's Window is not the Session's last Window.
        later = self.s.tmux('new-window', '-d', '-P', '-F', '#{window_id}', '-t', self.session + ':', '-c', str(self.repo), SHELL)
        try:
            self.select_change('tracked.txt')
            new, file, line = self.press_e()
            self.assertEqual((file, line), (str(self.repo.resolve()/'tracked.txt'), 2), 'e does not open the first changed line')
            self.assertFalse(self.is_open(), 'the new Window shows a Git View')
            self.s.tmux('kill-window', '-t', new)
            self.s.wait_shown(self.window)
            time.sleep(2)
            self.assertEqual(self.s.tmux('display-message', '-p', '-t', self.session + ':', '#{window_id}'), self.window,
                             'the app left the Window with the Git View after the editor closed')
            self.assertTrue(self.is_open(), 'the Git View did not stay open in the Window it was left in')
        finally:
            self.s.tmux('kill-window', '-t', later)
            self.s.wait_shown(self.window)

    def run_editor_in_background(self, command):
        """Sets `editor_in_window: false` with the editor command, and sets it back after the check. A Window Summary
        changes in the same Config reload, so the check waits until the app reads it."""
        config = self.s.root/'config/muxify/config.yaml'
        original = config.read_text()
        marker = 'Editor in background'
        def reloaded(present):
            keys = ('topic-window-' + self.window, 'session-window-' + self.window)
            return lambda rs: any((marker in r.get('accessibilityLabel', '')) == present
                                  for r in rs if r.get('accessibilityIdentifier') in keys)
        def restore():
            config.write_text(original)
            self.s.wait_rows(reloaded(False), 'the Config did not reload')
        self.addCleanup(restore)
        config.write_text('git_view:\n  editor: ' + json.dumps(command) + '\n  editor_in_window: false\n'
                          'sidebar:\n  formats:\n    window:\n      summary: ' + marker + '\n')
        self.s.wait_rows(reloaded(True), 'the Config did not reload')

    def test_e_with_editor_in_window_off_runs_the_editor_and_opens_no_window(self):
        self.run_editor_in_background("printf '%s\\n%s\\n' {file} {line} > " + shlex.quote(str(self.editor_out)))
        self.select_change('tracked.txt')
        before = self.windows()
        self.editor_out.unlink(missing_ok=True)
        self.key('e')
        wait(self.editor_out.exists, 'the editor command did not run', seconds=10)
        file, line = self.editor_out.read_text().split('\n')[:2]
        self.assertEqual((file, int(line)), (str(self.repo.resolve()/'tracked.txt'), 2))
        time.sleep(2)  # Allow a Window to open before asserting none did.
        self.assertEqual(self.windows(), before, 'e opened a Window')
        self.assertEqual(self.s.tmux('display-message', '-p', '-t', self.session + ':', '#{window_id}'), self.window,
                         'the app left the Window with the Git View')
        self.assertTrue(self.is_open(), 'the Git View closed')
        self.assertFalse(self.s.has('git-write-error'), 'the Git View shows an error')

    def test_e_with_editor_in_window_off_says_when_the_editor_command_fails(self):
        self.run_editor_in_background('echo no editor {file} >&2; exit 3')
        self.select_change('tracked.txt')
        self.key('e')
        rs = self.s.wait_rows(lambda rs: self.s.has('git-write-error', rs), 'the Git View did not say the editor failed')
        self.assertIn('no editor', self.s.row('git-write-error', rs).get('accessibilityValue', ''))

    def test_e_on_a_file_that_is_gone_says_so_and_opens_nothing(self):
        self.select_row('git-row-change:new.txt')
        (self.repo/'new.txt').rename(self.repo/'moved.txt')
        try:
            before = self.windows()
            self.editor_out.unlink(missing_ok=True)
            self.key('e')
            rs = self.s.wait_rows(lambda rs: self.s.has('git-write-error', rs), 'the Git View did not say the file is gone')
            self.assertIn('new.txt', self.s.row('git-write-error', rs).get('accessibilityValue', ''))
            self.assertEqual(self.windows(), before, 'e opened a Window for a missing file')
            self.assertFalse(self.editor_out.exists(), 'the editor ran')
        finally:
            (self.repo/'moved.txt').rename(self.repo/'new.txt')

    @e2e('journey:git-loop')
    def test_e_opens_the_editor_behind_a_window_gone_to_while_the_diff_was_read(self):
        # git runs a textconv for a patch and not for --numstat, so only the diff of tracked.txt waits 6 seconds.
        self.addCleanup(self.back_to_fixture_window)
        elsewhere = self.s.tmux('new-session', '-d', '-P', '-F', '#{window_id}', '-s', 'gv-elsewhere', '-c', str(self.repo), SHELL)
        self.addCleanup(self.s.tmux_ok, 'kill-session', '-t', 'gv-elsewhere')
        self.git('config', 'diff.slow.textconv', 'sleep 3; cat')
        self.addCleanup(self.git, 'config', '--unset', 'diff.slow.textconv')
        attributes = self.repo/'.git/info/attributes'
        attributes.write_text('tracked.txt diff=slow\n')
        self.addCleanup(attributes.unlink, missing_ok=True)
        # Away and back, so the diff of tracked.txt is read again with the textconv.
        self.select_row('git-row-change:new.txt')
        self.select_row('git-row-change:tracked.txt')
        self.editor_out.unlink(missing_ok=True)
        before = self.windows()
        self.key('e')
        self.s.show(elsewhere)
        wait(self.editor_out.exists, 'the editor command did not run', seconds=20)
        (new,) = self.windows() - before
        self.addCleanup(self.s.tmux_ok, 'kill-window', '-t', new)
        self.assertEqual(self.editor_out.read_text().split('\n')[0], str(self.repo.resolve()/'tracked.txt'))
        # The app goes to a new Window at its next read of tmux, about once a second.
        time.sleep(2)
        self.s.wait_shown(elsewhere, seconds=2)

    def empty_topic(self, name):
        """A Topic with no Session, and its card."""
        store = TopicRecords(self.s.root/'state/muxify')
        store.set_bench_line(ALL_ABOVE)
        store.put(dict(id=name, title=name, slug=name))
        self.addCleanup(store.remove, name)
        self.s.wait_rows(lambda rs: self.s.has('topic-' + name, rs), 'the Topic card of %s did not show' % name)

    def test_an_empty_topic_page_shows_no_git_view_and_its_window_shows_it_again_as_it_was_left(self):
        self.go_to('3')
        self.s.wait_rows(lambda rs: self.s.row('git-tab-branches', rs).get('accessibilityValue') == 'selected', '3 did not show Branches')
        self.empty_topic('gv-empty-page')
        self.addCleanup(self.back_to_fixture_window)
        self.s.act('action', 'topic-gv-empty-page', 'Go to Topic')
        rs = self.s.wait_rows(lambda rs: self.s.row('empty-topic-title', rs).get('accessibilityValue') == 'gv-empty-page',
                              'the Empty Topic page did not show')
        self.assertFalse(self.is_open(rs), 'the Git View shows over the Empty Topic page')
        self.s.show(self.window)
        rs = self.s.wait_rows(lambda rs: self.is_open(rs), 'the Git View did not show again in its Window')
        self.assertEqual(self.s.row('git-tab-branches', rs).get('accessibilityValue'), 'selected', 'the Git View was not as it was left')
