"""The Permissions window (ADR 0108): the grants macOS checks for the Session Helper. A verify run never checks the
grants by itself, which would prompt for the helper's own, so these checks open the window and read its rows."""

import subprocess
import unittest

from scripts.verify.sandbox import Sandbox, e2e

GRANTS = ['local-network', 'accessibility', 'full-disk']


class PermissionsWindow(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = s = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(s.teardown)
        s.tmux('new-session', '-d', '-s', 'permissions', '-c', str(s.root), '/bin/sh')
        s.launch()

    def open_window(self):
        self.s.act('menu', path=['Muxify', 'Permissions…'])
        return self.s.wait_rows(lambda rs: self.s.has('permissions-header', rs), 'Permissions… opened no window')

    @e2e('seam:macos')
    def test_permissions_opens_a_window_with_a_row_for_each_grant(self):
        rows = self.open_window()
        missing = [grant for grant in GRANTS if not self.s.has('permissions-row-' + grant, rows)
                   or not self.s.has('permissions-open-settings-' + grant, rows)]
        self.assertEqual(missing, [], 'no row or no Open System Settings button for these grants')
        for key in ['permissions-request-accessibility', 'permissions-check-again', 'permissions-on-first-use']:
            self.assertTrue(self.s.has(key, rows), key + ' is missing')

    @e2e('seam:macos')
    def test_the_helper_check_prints_one_line_for_each_grant(self):
        helper = self.s.app/'Contents/Helpers/Muxify Session Helper.app/Contents/MacOS/Muxify Session'
        lines = subprocess.run([str(helper), '--check'], capture_output=True, text=True, timeout=30).stdout.splitlines()
        self.assertEqual([line.split(' ')[0] for line in lines], GRANTS, 'the lines are %r' % lines)
        self.assertTrue(all(line.split(' ')[1] in ('allowed', 'missing') for line in lines), 'the lines are %r' % lines)


if __name__ == '__main__':
    unittest.main()
