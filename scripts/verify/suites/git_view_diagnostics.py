"""The Git View's `git_view` lines in the Diagnostics log (docs/development.md, "Diagnostics"): an open writes the time to
the Git View's frame, to each read and to its first diff, and a move to another change writes the time to that change's
diff. The later reads have lines of their own: the untracked files' line counts after Changes, and each branch against
HEAD only once Branches shows. The lines name no path, branch or repository. With Diagnostics off, nothing is written.

The Git View's keys and accessibility identifiers are in git_view_fixture.py.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.git_view_diagnostics
"""

import re

from scripts.verify.git_view_fixture import SHELL, GitViewFixture
from scripts.verify.sandbox import wait, e2e

ON = 'diagnostics:\n  enabled: true\n'


class GitViewDiagnostics(GitViewFixture):
    def log_text(self):
        return ''.join(path.read_text(errors='replace') for path in sorted((self.s.root/'logs').glob('muxify-*.log')))

    def git_view_lines(self):
        """Each `git_view` line, without its timestamp, with its fields."""
        return [(line.split(' ', 2)[2], dict(word.split('=', 1) for word in line.split(' ')[3:]))
                for line in self.log_text().splitlines() if re.match(r'\S+ \S+ git_view ', line)]

    def wait_diff(self):
        self.s.wait_rows(lambda rs: bool(self.rows_with_prefix('git-line-', rs)), 'the Git View shows no diff')

    @e2e('seam:diagnostics')
    def test_an_open_and_a_move_write_their_times_only_while_diagnostics_is_on(self):
        # setUp opened the Git View with Diagnostics off: its diff shows, and nothing is written.
        self.wait_diff()
        self.assertEqual([], self.git_view_lines(), 'Diagnostics off wrote git_view lines')

        config = self.s.root/'config/muxify/config.yaml'
        original = config.read_text()
        self.addCleanup(config.write_text, original)
        config.write_text(original + ON)
        wait(lambda: 'on: pid %d' % self.s.pid in self.log_text(), 'Diagnostics did not turn on', 10)

        # A Window of its own, so its Git View opens for the first time and reads the repository and a diff.
        window = self.s.tmux('new-window', '-d', '-P', '-F', '#{window_id}', '-t', self.session + ':', '-c', str(self.repo), SHELL)
        self.addCleanup(self.s.wait_shown, self.window)
        self.addCleanup(self.s.tmux, 'kill-window', '-t', window)
        self.s.show(window)
        self.open_git_view()

        def has(event, since):
            return lambda lines: any(fields['event'] == event and since in fields for _, fields in lines)
        wanted = [has('frame', 'open_ms'), has('read', 'open_ms'), has('diff', 'open_ms')]
        lines = wait(lambda: (lambda lines: all(found(lines) for found in wanted) and lines)(self.git_view_lines()),
                     'the open wrote no frame, read and diff line with its time from the open', 10)
        # The open reads the four parts, each with its own line; History and Changes give their counts.
        lines = wait(lambda: (lambda lines: {'changes', 'branches', 'history', 'stashes'} <= {
            fields['read'] for _, fields in lines if fields['event'] == 'read' and 'open_ms' in fields} and lines)(self.git_view_lines()),
                     'the open did not write a read line for each of its four parts', 10)
        reads = [fields for _, fields in lines if fields['event'] == 'read' and 'open_ms' in fields]
        self.assertTrue(any(fields['read'] == 'history' and 'commits' in fields for fields in reads),
                        'the History part gives no count: %s' % lines)
        self.assertTrue(any(fields['read'] == 'changes' and 'files' in fields for fields in reads),
                        'the Changes part gives no count: %s' % lines)
        # Changes lists new.txt untracked: its lines are counted by a later read once Changes has drawn.
        lines = wait(lambda: (lambda lines: any(fields['event'] == 'read' and fields['read'] == 'untracked' and 'files' in fields
                                                 for _, fields in lines) and lines)(self.git_view_lines()),
                     'no untracked read counted the untracked files after Changes', 10)

        self.select_change('tracked.txt')
        lines = wait(lambda: (lambda lines: has('diff', 'selection_ms')(lines) and lines)(self.git_view_lines()),
                     'the move wrote no diff line with its time from the selection', 10)
        self.assertTrue(any(fields.get('from') == 'git' for _, fields in lines if 'selection_ms' in fields),
                        'no diff of a move came from git: %s' % lines)

        # Each branch against HEAD is read only while Branches shows.
        self.assertFalse(any(fields.get('read') == 'divergence' for _, fields in lines),
                         'each branch against HEAD was read before Branches showed: %s' % lines)
        self.go_to('3')
        lines = wait(lambda: (lambda lines: any(fields.get('read') == 'divergence' for _, fields in lines) and lines)(self.git_view_lines()),
                     'showing Branches did not read each branch against HEAD', 10)

        for text, fields in lines:
            self.assertRegex(fields['event'], r'^(frame|read|diff)$', text)
            # The file tracked.txt, as the read name untracked holds the word tracked.
            for secret in ['/', 'fixture', 'tracked.txt', 'staged', 'new.txt', 'main', 'feature', 'Verifier']:
                self.assertNotIn(secret, text, 'a git_view line names a path, file, branch or repository')
