"""Tags on Topics: only the Tags of `topics.tags`, by `#` in New Topic and in Edit Tags with chips (ADR 0034).

The driver cannot type keys. A check opens Commands from its View menu item. In a field that takes Tags, the
search field's Accept action is what Return calls, and Space is what the space key does before the field takes it
(UI/PaletteFlow.swift, UI/CommandPalette.swift).

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.palette_tags
"""

import re
import unittest

from scripts.verify.palette_fixture import PaletteFixture
from scripts.verify.sandbox import wait

TAGS = ['release', 'backend', 'writing', 'ops', 'qa', 'docs', 'alpha', 'bravo', 'charlie']


class PaletteTags(PaletteFixture):
    TAGS = {name: '{}' for name in TAGS}

    def type(self, query):
        self.s.act('set', 'palette-search', query)
        return self.s.wait_rows(lambda rs: self.s.row('palette-search', rs).get('accessibilityValue', '') == query,
                                'the field did not take %r' % query)

    def field(self, rs):
        return self.s.row('palette-search', rs).get('accessibilityValue', '')

    def chips(self, rs):
        return [key[len('palette-tag-'):] for key in self.s.ids(rs) if key.startswith('palette-tag-')]

    def new_topic(self):
        self.s.run_command('New Topic')
        self.s.wait_rows(lambda rs: 'New Topic' in self.text('palette-breadcrumb', rs), 'New Topic did not open')

    def edit_tags(self, name, order, tags):
        """Edit Tags for a new Active Topic with `tags`; returns the dump once the chips show."""
        self.select(self.topic(name, order, session=True, tags=tags))
        self.s.run_command('Edit Tags…')
        shown = [tag for tag in TAGS if tag in tags] + sorted(tag for tag in tags if tag not in TAGS)
        return self.s.wait_rows(lambda rs: name + ' › Edit Tags' in self.text('palette-breadcrumb', rs) and self.chips(rs) == shown,
                                'Edit Tags did not open with the Tags %s as chips, in Config order' % shown)

    def test_return_in_new_topic_writes_the_title_and_the_tags(self):
        before = {record['id'] for record in self.records()}
        self.new_topic()
        self.type('Ship it #docs')
        self.s.act('action', 'palette-search', 'Space')
        self.s.wait_rows(lambda rs: self.chips(rs) == ['docs'], 'a space did not make a chip')
        self.type('Ship it #qa ')
        self.s.act('action', 'palette-search', 'Accept')
        made = wait(lambda: next((record for record in self.records() if record['id'] not in before), None),
                    'New Topic did not write a record')
        self.addCleanup(self.store.remove, made['id'])
        self.assertEqual((made.get('title'), made.get('tags')), ('Ship it', ['docs', 'qa']), made)
        self.s.wait_rows(lambda rs: 'Add a Session' in self.text('palette-breadcrumb', rs), 'New Topic did not go on to Add a Session')
        self.s.act('action', 'palette-search', 'Close')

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

    def test_return_in_edit_tags_writes_the_chips_and_the_typed_tags(self):
        self.edit_tags('ed-write', 14, ['ops', 'backend'])
        self.type('qa')
        self.s.act('action', 'palette-search', 'Space')
        self.s.wait_rows(lambda rs: self.chips(rs) == ['backend', 'ops', 'qa'], 'a space did not make a chip')
        self.type('#Docs ')
        self.s.act('action', 'palette-search', 'Accept')
        self.s.wait_rows(lambda rs: not self.s.has('palette-search', rs), 'Return did not save and close')
        wait(lambda: self.record('ed-write').get('tags') == ['backend', 'docs', 'ops', 'qa'],
             'Edit Tags did not write the Tags: %s' % self.record('ed-write'))


if __name__ == '__main__':
    unittest.main()
