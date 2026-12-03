"""Tags in Go to…: each Topic row shows its Tags, a Tags section after Topics for a query, and a Tag filter chip.

The driver cannot type keys. A check opens Go to… from its View menu item and sets the query. A press on a row is
what Return on it does, Back is what Backspace in the empty field calls, and a row's accessibility actions are its
Cmd-K actions (UI/CommandPaletteView.swift).

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.palette_goto_tags
"""

import unittest

from scripts.verify.palette_fixture import PaletteFixture


class PaletteGoToTags(PaletteFixture):
    TAGS = {'gssect': '{}', 'gfilter': '{}', 'gplain': '{color: green}', 'gempty': '{}'}

    def chips(self, rs):
        return [key[len('palette-tag-'):] for key in self.s.ids(rs) if key.startswith('palette-tag-')]

    def test_return_on_a_tag_row_filters_by_the_tag_and_back_removes_the_filter(self):
        s = self.s
        self.topic('gf-open', 11, tags=['gfilter'])
        self.topic('gf-settled', 13, tags=['gfilter'], settled_at='2026-01-01T00:00:00Z')
        self.topic('gf-other', 14)
        self.s.open_palette('Go to…', '#gfilter')
        s.wait_rows(lambda rs: s.has('palette-row-tag-gfilter', rs), 'the Tag row did not show')
        s.act('press', 'palette-row-tag-gfilter')
        rs = s.wait_rows(lambda rs: self.chips(rs) == ['gfilter'] and s.has('palette-row-topic-gf-open', rs),
                         'Return on the Tag row did not make it a filter chip')
        self.assertIn('Go to… › #gfilter', self.text('palette-breadcrumb', rs))
        self.assertEqual(s.row('palette-search', rs).get('accessibilityValue', ''), '', 'the filter did not clear the query')
        shown = [key for key in s.ids(rs) if key.startswith('palette-row-')]
        self.assertEqual(sorted(shown), ['palette-row-topic-gf-open', 'palette-row-topic-gf-settled'],
                         'the filter does not show exactly the Topics with the Tag, Settled too')
        s.act('action', 'palette-search', 'Back')
        rs = s.wait_rows(lambda rs: not self.chips(rs) and s.has('palette-search', rs), 'Back did not remove the filter chip')
        self.assertFalse(s.has('palette-breadcrumb', rs), 'the breadcrumb stayed after the filter went')


if __name__ == '__main__':
    unittest.main()
