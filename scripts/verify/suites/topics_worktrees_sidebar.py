"""Topics in the Sidebar: Worktrees in New Topic and Add Session Path, bare repositories and the main checkout.

The fixture and the helpers that several suites use are in scripts/verify/topics_sidebar.py.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.topics_worktrees_sidebar
"""

import os
import subprocess
import time
import unittest

from scripts.verify.sandbox import wait, e2e, scaled
from scripts.verify.topics_sidebar import TopicsSidebar


class TopicsWorktreesSidebar(TopicsSidebar):
    @classmethod
    def make_repositories(cls):
        super().make_repositories()
        projects = cls.s.root/'projects'
        cls.add_alpha_worktrees('worktree-base', 'worktree-row-base')
        # A bare repository that sorts first in the Session Path list, used only by the Add Session Path check, whose rows
        # show without a search.
        cls.acme = projects/'acme'
        subprocess.run(['/usr/bin/git', 'clone', '-q', '--bare', str(cls.alpha), str(cls.acme)], check=True)
        subprocess.run(['/usr/bin/git', '-C', str(cls.acme), 'worktree', 'add', '-q', str(cls.acme/'main'), 'main'], check=True)
        subprocess.run(['/usr/bin/git', '-C', str(cls.acme), 'worktree', 'add', '-q', str(cls.acme/'base'), '-b', 'base-line'], check=True)
        # A bare repository whose main row the Add Session check searches for.
        cls.gamma = projects/'gamma'
        subprocess.run(['/usr/bin/git', 'clone', '-q', '--bare', str(cls.alpha), str(cls.gamma)], check=True)
        subprocess.run(['/usr/bin/git', '-C', str(cls.gamma), 'worktree', 'add', '-q', str(cls.gamma/'main'), 'main'], check=True)

    def new_topic(self, title, directory, worktree=False):
        """Creates a Topic, then adds the Session Path or Worktree row at directory from the empty-Topic view; returns the
        record once it remembers that Session. With worktree, the Session starts on a new Worktree from the HEAD of that
        row, the first row of the start step."""
        s = self.s
        topic_id = self.create_topic(title)['id']
        self.open_add_session()
        self.pick_project(directory, worktree)
        s.act('press', 'palette-accept')
        if worktree:
            self.start_at_head()
        s.wait_rows(lambda rs: not s.has('palette-accept', rs), 'Add Session Path palette did not close', seconds=15)
        return wait(lambda: (lambda r: r if r and r.get('sessions') else None)(self.records().get(topic_id)),
                    'Topic %s remembers no Session' % topic_id, seconds=15)

    def start_at_head(self):
        """Accept with New Worktree on goes to the start step (ADR 0039); HEAD of the picked row is its first choice."""
        s = self.s
        s.wait_rows(lambda rs: s.has('palette-row-head', rs), 'New Worktree did not go on to the start step')
        s.act('press', 'palette-row-head')

    @e2e('journey:worktree')
    def test_a_new_worktree_topic_opens_its_session_in_the_worktree_and_the_git_view_goes_there(self):
        rows = [
            ('a Worktree Topic opens in its Worktree, and the Git View of the main checkout goes there',
             self.worktree_topic_opens_in_its_worktree_and_the_git_view_goes_there),
            ('Add Session Path starts with New Worktree off after a Session Path that used it',
             self.add_session_opens_with_new_worktree_off_after_a_project_added_with_it),
            ('a branch that exists gives the new Worktree the next free name, and the Topic keeps its slug',
             self.existing_branch_allocates_a_new_worktree_name_without_changing_the_topic_slug),
        ]
        for name, row in rows:
            with self.subTest(name):
                try:
                    self.setUp()
                    row()
                finally:
                    self.doCleanups()

    def worktree_topic_opens_in_its_worktree_and_the_git_view_goes_there(self):
        """The user makes a Worktree Topic, then finds its branch in the Git View of the main checkout and goes to the
        Worktree from there: to its Window while it has one, else to Go to… on its Session Path."""
        name = 'alpha/worktree-base/journey-worktree'
        expected = str(self.worktrees/'alpha/journey-worktree')
        paths = (expected, os.path.realpath(expected))
        with self.subTest('a new Worktree Topic opens its Session in the Worktree, on its branch'):
            record = self.new_topic('Journey worktree', self.alpha_tree['worktree-base'], worktree=True)
            self.wait_session(name)
            def session_fields():
                """session path, pane path, Topic; None until tmux knows the Pane path, which it reports once the Pane's process runs."""
                fields = self.s.tmux('display-message', '-p', '-t', '=' + name + ':',
                                     '#{session_path}|#{pane_current_path}|#{@muxify_topic}').split('|')
                return fields if fields[1] else None
            session_path, pane_path, topic = wait(session_fields, 'Session %s has no Pane path' % name, seconds=10)
            self.assertIn(session_path, paths, 'Session path')
            self.assertIn(pane_path, paths, 'Pane path')
            self.assertEqual(topic, record['id'], 'Session %s names the wrong Topic' % name)
            listing = self.alpha_git('worktree', 'list')
            self.assertTrue(any(line.startswith(tuple(path + ' ' for path in paths)) and '[journey-worktree]' in line
                                for line in listing.splitlines()), 'git worktree list:\n' + listing)
        main_window = self.s.tmux('display-message', '-p', '-t', self.new_session('journey-main', self.alpha) + ':', '#{window_id}')
        with self.subTest("space on the Worktree's branch in the main checkout's Git View goes to the Worktree's Window"):
            worktree_window = self.s.tmux('display-message', '-p', '-t', '=' + name + ':', '#{window_id}')
            self.s.show(main_window)
            self.open_git_view()
            rs = self.ask_to_go_to_worktree('journey-worktree')
            self.assertEqual(self.s.row('git-menu-choice-y', rs).get('accessibilityLabel'), 'Go to journey-worktree',
                             'the question does not name the Worktree that has the branch')
            self.s.act('action', 'git-menu', 'y')
            self.s.wait_shown(worktree_window)
            self.assertFalse(self.s.has('palette-search'), 'Go to… opened although a Window has a Pane there')
            self.assertEqual(self.alpha_git('branch', '--show-current').strip(), 'main', 'the branch was checked out')
        with self.subTest('space on the branch of a Worktree with no Window opens Go to… on its Session Path and starts nothing'):
            # A folder of projects/ is a Session Path, so this Worktree has a Go to… row.
            path = self.s.root/'projects/zz-journey-no-window'
            self.alpha_git('worktree', 'add', '-q', '-b', 'zz-journey-no-window', str(path))
            self.addCleanup(self.alpha_git, 'branch', '-q', '-D', 'zz-journey-no-window')
            self.addCleanup(self.alpha_git, 'worktree', 'remove', '--force', str(path))
            self.addCleanup(lambda: self.s.has('palette-search') and self.s.driver('action', 'palette-search', 'Close'))
            self.s.show(main_window)
            self.s.wait_rows(lambda rs: self.s.has('git-view', rs), 'the Git View of the main checkout did not show again')
            sessions = self.s.tmux('list-sessions', '-F', '#{session_name}')
            self.ask_to_go_to_worktree('zz-journey-no-window')
            self.s.act('action', 'git-menu', 'y')

            def worktree_rows(rs):
                return [r for r in rs if r.get('accessibilityIdentifier', '').startswith('palette-row-session-path:')
                        and r['accessibilityIdentifier'].endswith('zz-journey-no-window')]
            rs = self.s.wait_rows(lambda rs: self.s.has('palette-search', rs) and worktree_rows(rs),
                                  'Go to… did not open with a row for the Worktree')
            rows = worktree_rows(rs)
            self.assertEqual(len(rows), 1, [i for i in self.s.ids(rs) if i.startswith('palette-row-')])
            self.assertEqual(rows[0].get('accessibilityValue'), 'selected', 'the Worktree\'s row is not under the cursor')
            # absence: no Session starts while Go to… waits for the user.
            time.sleep(scaled(1))
            self.assertEqual(self.s.tmux('list-sessions', '-F', '#{session_name}'), sessions, 'a Session started without the user')
            self.assertEqual(self.alpha_git('branch', '--show-current').strip(), 'main', 'the branch was checked out')

    def alpha_git(self, *args):
        return subprocess.check_output(['/usr/bin/git', '-C', str(self.alpha)] + list(args), text=True)

    def open_git_view(self):
        self.s.press_menu_item('Show Git View')
        self.s.wait_rows(lambda rs: self.s.has('git-view', rs) and 'Reading…' not in self.s.row('git-toolbar', rs).get('accessibilityLabel', 'Reading…'),
                         'the Git View did not open and read the repository')

    def git_key(self, name):
        """Performs a Git View key through its accessibility action (see git_view_fixture.py)."""
        self.s.act('action', 'git-view', name)

    def ask_to_go_to_worktree(self, branch):
        """space on the branch in Branches, until the Git View asks to go to the Worktree that has it checked out."""
        # R reads the repository again in Changes, and renames in Branches, where a Git View shown again can be.
        self.git_key('1')
        self.git_key('shift+r')
        self.git_key('3')
        self.git_key('3')
        key = 'git-row-branch:' + branch
        self.s.wait_rows(lambda rs: self.s.has(key, rs), 'no row ' + key)
        self.git_key('shift+comma')
        for _ in range(20):
            if 'selected=1' in self.s.row(key).get('accessibilityValue', ''):
                break
            self.git_key('j')
        else:
            self.fail('could not select ' + key)
        self.git_key('space')
        return self.s.wait_rows(lambda rs: self.s.row('git-menu', rs).get('accessibilityLabel') == 'Go to Worktree?',
                                'space on a branch of another Worktree did not ask to go there')

    def add_session_opens_with_new_worktree_off_after_a_project_added_with_it(self):
        s = self.s
        self.write_topic('add-reset', 'Add reset proof', created_at='2026-10-07T00:00:00Z', order=0)
        self.new_session('beta/add-reset', self.beta, topic='add-reset')
        s.wait_rows(lambda rs: s.has('topic-add-reset', rs), 'no row for Topic add-reset')
        self.addCleanup(lambda: s.has('palette-accept') and s.act('press', 'palette-cancel'))
        s.act('action', 'topic-add-reset', 'Add a Session…')
        s.wait_rows(lambda rs: s.has('palette-accept', rs), 'Add Session Path palette did not open')
        self.pick_project(self.acme/'base', worktree=True)
        s.act('press', 'palette-accept')
        self.start_at_head()
        self.wait_session('acme/base/add-reset')
        s.wait_rows(lambda rs: not s.has('palette-accept', rs), 'Add Session Path palette did not close')
        s.act('action', 'topic-add-reset', 'Add a Session…')
        s.wait_rows(lambda rs: s.has('palette-accept', rs), 'Add Session Path palette did not open again')
        # Paths remain available for repeated-folder Sessions. A fresh step starts New Worktree off.
        s.act('focus', 'palette-search')
        s.act('set', 'palette-search', str(self.gamma/'main'))
        key = self.project_row(self.gamma/'main')
        s.wait_rows(lambda rs: s.row(key, rs).get('accessibilityValue') == 'selected', 'the gamma/main row is not selected')
        rs = s.wait_rows(lambda rs: s.has('palette-new-worktree', rs), 'no New Worktree option for the repository row')
        self.assertEqual(s.row('palette-new-worktree', rs).get('accessibilityValue'), 'off',
                         'New Worktree stayed on after the Session Path that used it')

    def existing_branch_allocates_a_new_worktree_name_without_changing_the_topic_slug(self):
        s = self.s
        self.write_topic('add-clash', 'Add clash proof', created_at='2026-10-07T00:00:00Z', order=0)
        self.new_session('beta/add-clash', self.beta, topic='add-clash')
        s.wait_rows(lambda rs: s.has('topic-add-clash', rs), 'no row for Topic add-clash')
        subprocess.run(['/usr/bin/git', '-C', str(self.acme), 'branch', 'add-clash', 'main'], check=True)
        self.addCleanup(lambda: s.has('palette-accept') and s.act('press', 'palette-cancel'))
        s.act('action', 'topic-add-clash', 'Add a Session…')
        s.wait_rows(lambda rs: s.has('palette-accept', rs), 'Add Session Path palette did not open')
        self.pick_project(self.acme/'base', worktree=True)
        s.act('press', 'palette-accept')
        self.start_at_head()
        self.wait_session('acme/base/add-clash')
        expected = self.worktrees/'acme/add-clash-2'
        self.assertTrue(expected.is_dir())
        record = self.records()['add-clash']
        self.assertEqual(record['slug'], 'add-clash')
        saved = next(row for row in record['sessions'] if row.get('worktree_path') == str(expected))
        self.assertEqual(saved['branch'], 'add-clash-2')
        self.assertTrue(saved['worktree_created'])
        s.wait_rows(lambda rs: not s.has('palette-accept', rs), 'Add Session Path palette did not close')
