"""The Session Paths that a palette lists right after the app starts, before discovery finishes, and Start a Session
on a server with no Session of the user's.

The app saves each discovery's output in the state folder. After a restart the palette lists those Session Paths at
once, and the new discovery replaces them when it finishes. A `git` first in the app's PATH holds discovery after the
restart until the check lets it go, so the check sees the saved list before the new one.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.session_paths_palette
"""

import os
import shlex
import shutil
import subprocess
import time
import unittest

from scripts.verify.sandbox import Sandbox, wait
from scripts.verify.topic_records import TopicRecords

LAUNCH_ARGS = ['-sidebarVisible', 'YES', '-sessionsVisible', 'YES']


class SessionPathsPalette(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = s = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(s.teardown)
        cls.projects = s.root/'projects'
        cls.saved = cls.projects/'saved-repo'
        cls.saved.mkdir(parents=True)
        subprocess.run(['/usr/bin/git', 'init', '-q', '-b', 'main', str(cls.saved)], check=True)
        (s.root/'config/muxify/config.yaml').write_text('sessions:\n  paths:\n    - path: ' + str(cls.projects) + '/*\n'
                                                       'command_palettes:\n'
                                                       '  - {name: Go to…, sources: [sessions]}\n')
        cls.cache = s.root/'state/muxify/session-paths/local.json'
        s.tmux('new-session', '-d', '-s', 'base', '-c', str(s.root), '/bin/zsh -f')
        s.launch(LAUNCH_ARGS)

    def row(self, path):
        return 'palette-row-session-path:' + str(path)

    def search(self, text):
        self.s.act('focus', 'palette-search')
        self.s.act('set', 'palette-search', text)

    def restore_base(self):
        """The server of the fixture again: the Session `base`, and no Session in a Session Path. Go to… lists a folder
        that has a live Session as that Session, not as a Session Path, so a Session that a check starts in `saved-repo`
        would hide the row that the next check looks for."""
        if 'base' not in self.sessions():
            self.s.tmux('new-session', '-d', '-s', 'base', '-c', str(self.s.root), '/bin/zsh -f')
        self.s.tmux_ok('kill-session', '-t', '=saved-repo')

    def sessions(self):
        """The Session names on the sandbox server; none when no server runs."""
        listed = self.s.tmux_ok('list-sessions', '-F', '#{session_name}')
        return listed.stdout.split() if listed.returncode == 0 else []

    def test_a_server_with_no_session_starts_one_through_start_session(self):
        """With no Session of the user's, the app starts none, not even `main`. It opens the palette on Start a Session;
        Cancel leaves the "No tmux Sessions" page, whose Start a Session… button opens the palette again; a row starts
        a No Topic Session in its folder, named after it. Every step is a press, so the check takes no focus."""
        socket = self.s.tmux('display-message', '-p', '#{socket_path}')
        self.assertTrue(os.path.realpath(socket).startswith(os.path.realpath(self.s.root)), socket)
        self.addCleanup(self.restore_base)
        self.s.tmux_ok('kill-server')
        self.s.restart_app(LAUNCH_ARGS)

        home_row = 'palette-row-home-folder'
        wait(lambda: self.s.has(home_row), 'the palette did not open on Start a Session at launch', seconds=20)
        self.assertNotIn('main', self.sessions(), 'the app made main')
        self.s.act('press', 'palette-cancel')
        wait(lambda: not self.s.has('palette-search'), 'Cancel did not close the palette')
        self.assertTrue(self.s.has('no-sessions-start-session'), 'the page has no Start a Session… button')
        time.sleep(1.5)
        self.assertEqual(self.sessions(), [], 'closing the palette started a Session')

        self.s.act('press', 'no-sessions-start-session')
        wait(lambda: self.s.has(home_row), 'Start a Session… did not open the palette')
        def listed():
            self.search('saved')
            return self.s.has(self.row(self.saved))
        wait(listed, 'Start a Session does not list the Session Path', seconds=20)
        self.s.act('press', self.row(self.saved))
        wait(lambda: 'saved-repo' in self.sessions(), 'the row started no Session named after its folder: %s' % self.sessions())
        self.s.wait_shown('saved-repo')
        path = self.s.tmux('display-message', '-p', '-t', '=saved-repo:', '#{session_path}')
        self.assertEqual(os.path.realpath(path), os.path.realpath(self.saved))
        self.assertEqual(self.s.tmux('show-options', '-qv', '-t', '=saved-repo:', '@muxify_topic'), '', 'the Session has a Topic')
        self.assertNotIn('main', self.sessions())

    def test_start_a_session_makes_a_new_folder_in_a_root_and_starts_a_session_there(self):
        """A typed name that no row matches ends in the ＋ New Folder row. ↩ on it opens the Where? step with the folder
        that the `projects/*` root makes Session Paths in; its row makes the folder and starts a No Topic Session there,
        named after it. Every step is a press, so the check takes no focus."""
        self.addCleanup(self.restore_base)
        self.addCleanup(lambda: self.s.tmux_ok('kill-session', '-t', '=brand-new'))
        self.addCleanup(lambda: shutil.rmtree(self.projects/'brand-new', ignore_errors=True))
        self.s.tmux_ok('kill-server')
        self.s.restart_app(LAUNCH_ARGS)
        wait(lambda: self.s.has('palette-row-home-folder'), 'the palette did not open on Start a Session at launch', seconds=20)

        def offered():
            self.search('brand-new')
            return self.s.has('palette-row-new-folder')
        wait(offered, 'a typed name has no New Folder row', seconds=20)
        self.s.act('press', 'palette-row-new-folder')
        parent = 'palette-row-parent:' + str(self.projects)
        wait(lambda: self.s.has(parent), 'the Where? step does not list %s' % self.projects)
        self.assertFalse((self.projects/'brand-new').exists(), 'the folder was made before a parent was chosen')
        self.s.act('press', parent)
        wait(lambda: 'brand-new' in self.sessions(), 'no Session named after the new folder: %s' % self.sessions())
        self.assertTrue((self.projects/'brand-new').is_dir(), 'the folder is not there')
        path = self.s.tmux('display-message', '-p', '-t', '=brand-new:', '#{session_path}')
        self.assertEqual(os.path.realpath(path), os.path.realpath(self.projects/'brand-new'))
        self.assertEqual(self.s.tmux('show-options', '-qv', '-t', '=brand-new:', '@muxify_topic'), '', 'the Session has a Topic')
        self.assertEqual(list((self.projects/'brand-new').iterdir()), [], 'something made the folder a repository')

    def test_add_a_session_makes_a_new_folder_in_a_root_and_adds_its_session_to_the_topic(self):
        """In Add a Session, the ＋ New Folder row of a typed name opens the Where? step; its `projects` row makes the
        folder and starts a Session of the Topic there, named after the folder and the Topic. Every step is a press, so the
        check takes no focus."""
        topics = TopicRecords(self.s.root/'state/muxify')
        topics.put(dict(id='nf-topic', title='New folder proof', slug='nf-topic'))
        self.addCleanup(topics.remove, 'nf-topic')
        folder = self.projects/'nf-added'
        self.addCleanup(lambda: shutil.rmtree(folder, ignore_errors=True))
        self.addCleanup(lambda: [self.s.tmux_ok('kill-session', '-t', '=' + name) for name in self.sessions() if name != 'base'])
        self.addCleanup(lambda: self.s.has('palette-search') and self.s.act('press', 'palette-cancel'))
        self.restore_base()
        home = self.s.tmux('new-session', '-d', '-P', '-F', '#{window_id}', '-s', 'nf-topic-home', '-c', str(self.s.root),
                           '/bin/zsh -f', ';', 'set-option', '@muxify_topic', 'nf-topic')
        self.s.show(home)
        self.s.press_menu_item('Add a Session to Topic…')
        def breadcrumb():
            row = self.s.row('palette-breadcrumb')
            return '%s | %s' % (row.get('accessibilityLabel', ''), row.get('accessibilityValue', ''))
        wait(lambda: 'New folder proof › Add a Session' in breadcrumb(),
             lambda: 'Add a Session did not open for the Topic: %s' % breadcrumb(), seconds=15)

        def offered():
            self.search('nf-added')
            return self.s.has('palette-row-new-folder')
        wait(offered, 'a typed name has no New Folder row in Add a Session', seconds=20)
        self.s.act('press', 'palette-row-new-folder')
        parent = 'palette-row-parent:' + str(self.projects)
        wait(lambda: self.s.has(parent), 'the Where? step does not list %s' % self.projects)
        self.assertFalse(folder.exists(), 'the folder was made before a parent was chosen')
        self.s.act('press', parent)

        def started():
            for name in self.sessions():
                path = self.s.tmux('display-message', '-p', '-t', '=' + name + ':', '#{session_path}')
                if os.path.realpath(path) == os.path.realpath(folder):
                    return name
        name = wait(started, lambda: 'no Session runs in the new folder: %s' % self.sessions(), seconds=15)
        self.assertTrue(folder.is_dir(), 'the folder is not there')
        self.assertEqual(list(folder.iterdir()), [], 'something made the folder a repository')
        self.assertEqual(name, 'nf-added/nf-topic', 'the Session is not named after its folder and its Topic')
        self.assertEqual(self.s.tmux('show-options', '-qv', '-t', '=' + name + ':', '@muxify_topic'), 'nf-topic',
                         'the Session is not in the Topic')

    def test_the_last_found_session_paths_show_right_after_a_restart_until_discovery_finishes(self):
        wait(self.cache.exists, 'the first discovery saved no output at %s' % self.cache, seconds=20)
        newcomer = self.projects/'newcomer'
        newcomer.mkdir()
        # Discovery waits in the shim until the file `go` exists. A check that ends before it lets discovery go on.
        shim = self.s.root/'held-git'
        shim.mkdir()
        go = shim/'go'
        self.addCleanup(go.touch)
        real_git = shutil.which('git', path=self.s.app_env['PATH']) or '/usr/bin/git'
        (shim/'git').write_text('#!/bin/sh\n'
                                f'case " $* " in *" config --bool core.bare "*) while [ ! -e {shlex.quote(str(go))} ]; do sleep .1; done ;; esac\n'
                                f'exec {shlex.quote(real_git)} "$@"\n')
        os.chmod(shim/'git', 0o755)
        self.s.app_env['PATH'] = str(shim) + ':' + self.s.app_env['PATH']

        self.s.restart_app(LAUNCH_ARGS)
        self.s.open_palette('Go to…')
        def listed():
            self.search('repo')
            return self.s.has(self.row(self.saved))
        wait(listed, 'the saved Session Path is not in the palette after the restart', seconds=10)
        self.search('newcomer')
        time.sleep(1)
        self.assertFalse(self.s.has(self.row(newcomer)),
                         'a folder made after the save is listed while discovery waits, so the list is not the saved one')
        go.touch()

        def discovered():
            self.search('newcomer')
            return self.s.has(self.row(newcomer))
        wait(discovered, 'the finished discovery did not replace the saved Session Paths', seconds=30)


if __name__ == '__main__':
    unittest.main()
