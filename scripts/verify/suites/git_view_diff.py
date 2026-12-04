"""The Git View: e and the editor, and an Empty Topic page. What a file's diff draws again is a row of perf_redraw.

The Git View's keys and accessibility identifiers are in git_view_fixture.py.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.git_view_diff
"""

import json
import shlex
import time

from scripts.verify.git_view_fixture import GitViewFixture
from scripts.verify.sandbox import wait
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

    def test_j_after_the_cursor_scrolled_out_of_sight_starts_from_the_top_of_the_diff(self):
        self.long_change('scrolled.txt')
        # A swipe of a few lines takes the cursor's line above the top.
        self.s.act('scroll', 'git-line-1', wheel=True, by=150, steps=3)
        self.key('j')
        new, file, line = self.press_e()
        self.assertEqual(file, str(self.repo.resolve()/'scrolled.txt'), 'e opened another file')
        self.assertGreater(line, 3, 'j went on from the cursor out of sight, not from the top of the diff')
        self.leave(new)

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
