"""The Git View and real git: the repository watcher, the write queue and fetching with the credential prompt, and o,
which opens a branch's pull request in the browser.

The Git View's keys and accessibility identifiers are in git_view_fixture.py.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.git_view_remotes
"""

import shlex
import subprocess
import time

from scripts.verify.git_view_fixture import GitViewFixture
from scripts.verify.sandbox import wait, e2e


class GitViewRemotes(GitViewFixture):
    def remote_one_commit_ahead(self, name, url=None):
        """Adds the remote origin, a bare repository with main and one commit more, and main tracking it, so a fetch
        leaves main one commit behind. `url` reaches it another way, such as over the fake ssh."""
        origin = self.s.root/(name + '.git')
        subprocess.run(['/usr/bin/git', 'init', '-q', '--bare', str(origin)], check=True)
        self.git('push', '-q', str(origin), 'main:main')
        self.push_from_a_clone(origin, name, 'remote.txt')
        self.git('remote', 'add', 'origin', url or str(origin))
        self.addCleanup(self.git, 'remote', 'remove', 'origin')
        self.git('config', 'branch.main.remote', 'origin')
        self.git('config', 'branch.main.merge', 'refs/heads/main')
        return origin

    def fake_ssh(self, name):
        """An ssh for git's core.sshCommand that, once the file `go` exists, asks for a passphrase through SSH_ASKPASS
        as ssh does under SSH_ASKPASS_REQUIRE=force, writes the answer to `answers`, and serves the repository only for
        the answer `right`. A question that askpass cancels stops it. A check that ends before `go` lets it fail: a
        fetch still waiting on it would make the f of the next checks do nothing."""
        folder = self.s.root/name
        folder.mkdir()
        go, stop, answers, ssh = folder/'go', folder/'stop', folder/'answers', folder/'ssh'
        self.addCleanup(stop.touch)
        ssh.write_text('#!/bin/sh\n'
                       f'while [ ! -e {shlex.quote(str(go))} ]; do [ -e {shlex.quote(str(stop))} ] && exit 255; sleep .1; done\n'
                       'answer=$("$SSH_ASKPASS" "Enter passphrase for key \'/fake/id\': ") || exit 255\n'
                       f'printf \'%s\\n\' "$answer" >> {shlex.quote(str(answers))}\n'
                       '[ "$answer" = right ] || { echo "Permission denied (publickey)." >&2; exit 255; }\n'
                       'for last; do :; done\n'
                       'exec /bin/sh -c "$last"\n')
        ssh.chmod(0o755)
        self.git('config', 'core.sshCommand', shlex.quote(str(ssh)))
        self.addCleanup(self.git, 'config', '--unset', 'core.sshCommand')
        return go, answers

    @e2e('seam:git')
    def test_real_git_is_watched_written_through_the_queue_and_asks_what_ssh_asks(self):
        rows = [
            ('the watcher: a commit typed in a Pane takes its file out of Changes, with no key', self.watcher_row),
            ('the write queue: space on a branch checks it out, and History starts at it', self.checkout_row),
            ('an ssh question: asked hidden while staging goes on; escape, a wrong and the right answer', self.ssh_row),
        ]
        for name, row in rows:
            with self.subTest(name):
                try:
                    # Each row starts from a Git View that was just opened, as a new check does.
                    self.setUp()
                    row()
                finally:
                    self.doCleanups()

    def watcher_row(self):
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
        # Only this file is committed: staged.txt stays staged for the rows and checks that follow.
        command = 'cd %s && git add -- %s && git commit -q -m %s -- %s' % (
            shlex.quote(str(self.repo)), name, shlex.quote(message), name)
        self.s.tmux('send-keys', '-t', self.window, '-l', command)
        self.s.tmux('send-keys', '-t', self.window, 'Enter')
        wait(lambda: self.git('log', '-1', '--format=%s').strip() == message, 'the Pane did not commit', seconds=10)
        self.s.wait_rows(lambda rs: not self.s.has('git-row-change:' + name, rs),
                         'the committed file stays in Changes without R', seconds=6)

    def checkout_row(self):
        self.addCleanup(self.back_to_main)
        self.go_to('3')
        self.select_row('git-row-branch:feature-x')
        self.key('space')
        wait(lambda: self.git('branch', '--show-current').strip() == 'feature-x', 'space did not check out the branch', seconds=10)
        self.go_to('2')
        self.s.wait_rows(lambda rs: [r.get('accessibilityLabel') for r in self.rows_with_prefix('git-row-commit:', rs)][:1] == ['feature two'],
                         'History does not start at the new HEAD', seconds=15)
        self.assertEqual((self.repo/'feature.txt').read_text(), 'feature\nmore\n')

    def ssh_row(self):
        go, answers = self.fake_ssh('ssh-row-bin')
        origin = self.s.root/'ssh-row.git'
        self.remote_one_commit_ahead('ssh-row', url='ssh://fake.invalid' + str(origin))
        question = "Enter passphrase for key '/fake/id':"
        self.select_row('git-row-change:new.txt')
        self.key('f')
        self.s.wait_rows(lambda rs: 'Fetching…' in self.toolbar(rs), 'the toolbar does not show Fetching…')
        # The fetch runs beside the writes: staging goes on.
        self.addCleanup(self.git, 'reset', '-q', '--', 'new.txt')
        self.key('space')
        wait(lambda: 'A  new.txt' in self.porcelain(), 'space did not stage while the fetch ran', seconds=10)
        self.assertIn('Fetching…', self.toolbar(), 'the fetch ended before ssh asked')
        go.touch()
        rs = self.wait_prompt(question)
        self.assertTrue(self.s.has('git-prompt-secret', rs), 'the passphrase is not hidden')
        # ⎋ stops the fetch, and the banner says so.
        self.s.act('action', 'git-prompt', 'escape')
        self.s.wait_rows(lambda rs: self.s.row('git-write-error', rs).get('accessibilityValue') == 'Fetch cancelled.',
                         'the banner does not say the fetch was cancelled', seconds=10)
        self.assertNotIn('Fetching…', self.toolbar())
        # A wrong answer: git's message, with no progress.
        self.key('f')
        self.answer_prompt(question, 'wrong')
        rs = self.s.wait_rows(lambda rs: 'Could not read from remote repository' in self.s.row('git-write-error', rs).get('accessibilityValue', ''),
                              'the banner does not show git\'s message', seconds=15)
        message = self.s.row('git-write-error', rs).get('accessibilityValue', '')
        self.assertIn('Permission denied (publickey).', message)
        self.assertNotIn('\r', message)
        # The right one: the fetch ends and the counts update.
        self.key('f')
        self.answer_prompt(question, 'right')
        self.s.wait_rows(lambda rs: '↑0 ↓1 vs origin/main' in self.toolbar(rs), 'the fetch did not end, or the counts did not update', seconds=15)
        self.assertFalse(self.s.has('git-write-error'), 'the fetch failed')
        self.assertEqual(answers.read_text().split(), ['wrong', 'right'])

    def push_from_a_clone(self, origin, name, file='clone.txt'):
        """Another clone pushes a commit that adds `file` to the remote's main, and fetches nothing here."""
        clone = self.s.root/(name + '-clone')
        subprocess.run(['/usr/bin/git', 'clone', '-q', '-b', 'main', str(origin), str(clone)], check=True)
        (clone/file).write_text('clone\n')
        identity = ['-c', 'user.name=Verifier', '-c', 'user.email=verifier@example.invalid']
        for args in [['add', file], ['commit', '-q', '-m', 'clone commit'], ['push', '-q', 'origin', 'main']]:
            subprocess.run(['/usr/bin/git', '-C', str(clone)] + identity + args, check=True)

    def stored_tabs(self):
        return self.s.tmux('show-options', '-wqv', '-t', self.window, '@muxify_tabs').split()

    def close_browser_tabs(self):
        for _ in range(len(self.stored_tabs())):
            self.s.driver('press', 'Close Tab')
        wait(lambda: not self.stored_tabs(), 'the Browser still has Tabs', seconds=10)

    def track(self, branch, url, merge=None, remote='muxify-test'):
        """Gives `branch` an upstream on a remote with `url`, which nothing fetches."""
        self.git('remote', 'add', remote, url)
        self.addCleanup(self.git, 'remote', 'remove', remote)
        self.git('config', 'branch.%s.remote' % branch, remote)
        self.git('config', 'branch.%s.merge' % branch, 'refs/heads/' + (merge or branch))

    def test_o_does_nothing_in_changes(self):
        self.addCleanup(self.close_browser_tabs)
        self.track('main', 'git@git.muxify.test:owner/repo.git')
        self.go_to('1')
        self.key('o')
        time.sleep(.5)
        self.assertEqual(self.stored_tabs(), [], 'o opened a page in Changes')
        self.assertFalse(self.s.has('git-write-error'))
        self.assertTrue(self.is_open())
