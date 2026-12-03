"""Tests of the e2e budget lint (budget.py) on a small tree of suites in a temporary folder."""

import json
import pathlib
import tempfile
import textwrap
import unittest

from scripts.verify import budget


class Budget(unittest.TestCase):
    def tree(self, suites, checks, unreasoned=(), sleeps=None):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        root = pathlib.Path(folder.name)
        (root/budget.SUITES).mkdir(parents=True)
        for name, source in suites.items():
            (root/budget.SUITES/name).write_text(textwrap.dedent(source))
        (root/budget.BUDGET).write_text(json.dumps(
            dict(checks=checks, unreasoned=list(unreasoned), sleeps=sleeps or {})))
        return root

    def test_a_check_with_a_reason_within_the_budget_passes(self):
        root = self.tree({'drag.py': '''
            class Drag:
                @e2e('gesture')
                def test_a_drag_moves_the_card(self): pass
            '''}, checks=1)
        self.assertEqual(budget.problems(root), [])

    def test_a_new_check_without_a_reason_fails_and_points_to_a_swift_test(self):
        root = self.tree({'drag.py': '''
            class Drag:
                def test_the_order_puts_new_cards_last(self): pass
            '''}, checks=1)
        [problem] = budget.problems(root)
        self.assertIn('drag.Drag.test_the_order_puts_new_cards_last has no @e2e reason', problem)
        self.assertIn('Swift test', problem)

    def test_a_reason_that_is_not_in_the_list_fails(self):
        root = self.tree({'drag.py': '''
            class Drag:
                @e2e('logic')
                def test_the_order(self): pass
            '''}, checks=1)
        [problem] = budget.problems(root)
        self.assertIn("gives @e2e('logic'), which is not a reason", problem)

    def test_a_check_past_the_budget_fails_until_the_change_raises_it(self):
        suites = {'drag.py': '''
            class Drag:
                @e2e('gesture')
                def test_one(self): pass
                @e2e('gesture')
                def test_two(self): pass
            '''}
        [problem] = budget.problems(self.tree(suites, checks=1))
        self.assertIn('2 checks and the budget is 1', problem)
        self.assertEqual(budget.problems(self.tree(suites, checks=2)), [])

    def test_a_removed_check_fails_until_the_budget_comes_down(self):
        root = self.tree({'drag.py': '''
            class Drag:
                @e2e('gesture')
                def test_one(self): pass
            '''}, checks=3)
        [problem] = budget.problems(root)
        self.assertIn('Set checks to 1', problem)

    def test_an_old_check_in_unreasoned_passes_and_a_stale_entry_fails(self):
        root = self.tree({'drag.py': '''
            class Drag:
                def test_old(self): pass
            '''}, checks=1, unreasoned=['drag.Drag.test_old', 'drag.Drag.test_gone'])
        [problem] = budget.problems(root)
        self.assertIn('drag.Drag.test_gone is in unreasoned', problem)

    def test_a_new_unmarked_sleep_fails_and_a_marked_one_passes(self):
        unmarked = {'drag.py': '''
            import time
            class Drag:
                @e2e('gesture')
                def test_one(self):
                    time.sleep(1)
            '''}
        [problem] = budget.problems(self.tree(unmarked, checks=1))
        self.assertIn('scripts/verify/suites/drag.py has a fixed sleep', problem)
        self.assertEqual(budget.problems(self.tree(unmarked, checks=1, sleeps={'scripts/verify/suites/drag.py': 1})), [])
        marked = {'drag.py': '''
            import time
            class Drag:
                @e2e('gesture')
                def test_one(self):
                    # absence: the card does not move back.
                    time.sleep(1)
            '''}
        self.assertEqual(budget.problems(self.tree(marked, checks=1)), [])

    def test_a_deleted_check_keeps_its_swift_proof(self):
        root = self.tree({'drag.py': '''
            class Drag:
                @e2e('gesture')
                def test_one(self): pass
            '''}, checks=1)
        (root/'Tests').mkdir()
        (root/'Tests'/'OrderTests.swift').write_text(textwrap.dedent('''
            @MainActor final class OrderTests: StoreTestCase {
                func testNewCardsGoLast() {}
            }
            extension OrderTests {
                func testOldCardsStay() throws {}
            }
            '''))
        proven = root/budget.PROVEN
        entry = dict(swift=['OrderTests.testNewCardsGoLast', 'OrderTests.testOldCardsStay'], asserts='new cards go last')
        proven.write_text(json.dumps({'drag.Drag.test_order': entry}))
        self.assertEqual(budget.problems(root), [])
        proven.write_text(json.dumps({'drag.Drag.test_order': dict(entry, swift=['OrderTests.testGone'])}))
        [problem] = budget.problems(root)
        self.assertIn('names OrderTests.testGone as its proof', problem)
        proven.write_text(json.dumps({'drag.Drag.test_one': entry}))
        [problem] = budget.problems(root)
        self.assertIn('drag.Drag.test_one is in scripts/verify/proven.json but is still a check', problem)


if __name__ == '__main__':
    unittest.main()
