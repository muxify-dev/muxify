"""Topics in the Sidebar: Worktrees in New Topic and Add Session Path, bare repositories and the main checkout.

The fixture and the helpers that several suites use are in scripts/verify/topics_sidebar.py.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.topics_worktrees_sidebar
"""

import os
import subprocess
import unittest

from scripts.verify.sandbox import wait, e2e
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
    def test_new_worktree_topic_opens_session_in_git_worktree_on_its_branch(self):
        record = self.new_topic('Worktree proof', self.alpha_tree['worktree-base'], worktree=True)
        name = 'alpha/worktree-base/worktree-proof'
        expected = str(self.worktrees/'alpha/worktree-proof')
        paths = (expected, os.path.realpath(expected))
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
        listing = subprocess.check_output(['/usr/bin/git', '-C', str(self.alpha), 'worktree', 'list'], text=True)
        self.assertTrue(any(line.startswith(tuple(path + ' ' for path in paths)) and '[worktree-proof]' in line
                            for line in listing.splitlines()), 'git worktree list:\n' + listing)

    def test_add_session_opens_with_new_worktree_off_after_a_project_added_with_it(self):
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

    def test_existing_branch_allocates_a_new_worktree_name_without_changing_the_topic_slug(self):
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
