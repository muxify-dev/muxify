"""New Topic, the field that takes Tags (ADR 0034): a pasted line break becomes a space, and the AppKit field editor
stays the height of its one-line field. The Swift tests prove the rest of the Tag steps.

The driver cannot type keys. A check opens Commands from its View menu item and pastes into the search field.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.palette_tags
"""

import re
import unittest

from scripts.verify.palette_fixture import PaletteFixture

TAGS = ['release', 'backend', 'writing', 'ops', 'qa', 'docs', 'alpha', 'bravo', 'charlie']


class PaletteTags(PaletteFixture):
    TAGS = {name: '{}' for name in TAGS}

    def field(self, rs):
        return self.s.row('palette-search', rs).get('accessibilityValue', '')

    def new_topic(self):
        self.s.run_command('New Topic')
        self.s.wait_rows(lambda rs: 'New Topic' in self.text('palette-breadcrumb', rs), 'New Topic did not open')

    def test_a_pasted_line_break_in_new_topic_becomes_a_space_so_the_field_stays_one_line(self):
        """A line copied from a terminal ends in a line break. The field editor laid it out as a second line that
        the one-line field cut off, with the caret on it."""
        self.new_topic()
        self.s.act('set', 'palette-search', 'Fix reward drop yyy\n', paste=True)
        self.s.wait_rows(lambda rs: self.field(rs) == 'Fix reward drop yyy ', 'the line break did not become a space')
        self.s.act('set', 'palette-search', 'in GS', paste=True)
        self.s.wait_rows(lambda rs: self.field(rs) == 'Fix reward drop yyy in GS', 'the caret is not at the end of the one line')
        editors = self.s.driver('responder')['editors']
        self.assertEqual(len(editors), 1, editors)
        frame, field = (re.findall(r'-?[\d.]+', editors[0][key]) for key in ('frame', 'field'))
        self.assertEqual(frame[3], field[3], 'the field editor is taller than its field: %s' % editors)
        self.s.act('action', 'palette-search', 'Close')


if __name__ == '__main__':
    unittest.main()
