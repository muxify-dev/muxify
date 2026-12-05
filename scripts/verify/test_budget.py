"""Tests of the e2e budget lint (budget.py) on a small tree of suites in a temporary folder."""

import json
import pathlib
import tempfile
import textwrap
import unittest

from scripts.verify import budget

CATALOGUE = {'gesture:drag': dict(limit=1, proves='a card follows the pointer'),
             'seam:tmux-read': dict(limit=2, proves='a change in tmux reaches the app')}


class Budget(unittest.TestCase):
    def tree(self, suites, checks, sleeps=None, catalogue=CATALOGUE, limits=None):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        root = pathlib.Path(folder.name)
        (root/budget.SUITES).mkdir(parents=True)
        for name, source in suites.items():
            (root/budget.SUITES/name).write_text(textwrap.dedent(source))
        (root/budget.BUDGET).write_text(json.dumps(
            dict(checks=checks, sleeps=sleeps or {})))
        (root/budget.CATALOGUE).write_text(json.dumps(catalogue))
        (root/budget.TIMING).write_text(json.dumps(
            {name[:-3]: 30 for name in suites} if limits is None else limits))
        return root

    def test_a_check_that_names_an_entry_within_its_limit_passes(self):
        root = self.tree({'drag.py': '''
            class Drag:
                @e2e('gesture:drag')
                def test_a_drag_moves_the_card(self): pass
            '''}, checks=1)
        self.assertEqual(budget.problems(root), [])

    def test_a_new_check_without_an_entry_fails_and_points_to_a_swift_test(self):
        root = self.tree({'drag.py': '''
            class Drag:
                def test_the_order_puts_new_cards_last(self): pass
            '''}, checks=1)
        [problem] = budget.problems(root)
        self.assertIn('drag.Drag.test_the_order_puts_new_cards_last names no catalogue entry', problem)
        self.assertIn('Swift test', problem)

    def test_an_entry_that_is_not_in_the_catalogue_fails(self):
        root = self.tree({'drag.py': '''
            class Drag:
                @e2e('gesture:tap')
                def test_the_order(self): pass
            '''}, checks=1)
        [problem] = budget.problems(root)
        self.assertIn('names gesture:tap, which is not in scripts/verify/catalogue.json', problem)

    def test_a_catalogue_entry_without_a_kind_fails(self):
        root = self.tree({}, checks=0, catalogue=dict(CATALOGUE, logic=dict(limit=1, proves='an order')))
        [problem] = budget.problems(root)
        self.assertIn('logic in scripts/verify/catalogue.json does not start with a kind', problem)

    def test_a_second_check_of_an_entry_past_its_limit_fails_until_the_limit_rises(self):
        suites = {'drag.py': '''
            class Drag:
                @e2e('gesture:drag')
                def test_one(self): pass
                @e2e('gesture:drag')
                def test_two(self): pass
            '''}
        [problem] = budget.problems(self.tree(suites, checks=2))
        self.assertIn('gesture:drag has 2 checks and its limit is 1', problem)
        raised = dict(CATALOGUE, **{'gesture:drag': dict(limit=2, proves='a card follows the pointer')})
        self.assertEqual(budget.problems(self.tree(suites, checks=2, catalogue=raised)), [])

    def test_a_check_past_the_total_fails_until_the_change_raises_it(self):
        suites = {'tmux.py': '''
            class Tmux:
                @e2e('seam:tmux-read')
                def test_one(self): pass
                @e2e('seam:tmux-read')
                def test_two(self): pass
            '''}
        [problem] = budget.problems(self.tree(suites, checks=1))
        self.assertIn('2 checks and the budget is 1', problem)
        self.assertEqual(budget.problems(self.tree(suites, checks=2)), [])

    def test_a_removed_check_fails_until_the_total_comes_down(self):
        root = self.tree({'drag.py': '''
            class Drag:
                @e2e('gesture:drag')
                def test_one(self): pass
            '''}, checks=3)
        [problem] = budget.problems(root)
        self.assertIn('Set checks to 1', problem)

    def test_a_new_unmarked_sleep_fails_and_a_marked_one_passes(self):
        unmarked = {'drag.py': '''
            import time
            class Drag:
                @e2e('gesture:drag')
                def test_one(self):
                    time.sleep(1)
            '''}
        [problem] = budget.problems(self.tree(unmarked, checks=1))
        self.assertIn('scripts/verify/suites/drag.py has a fixed sleep', problem)
        self.assertEqual(budget.problems(self.tree(unmarked, checks=1, sleeps={'scripts/verify/suites/drag.py': 1})), [])
        marked = {'drag.py': '''
            import time
            class Drag:
                @e2e('gesture:drag')
                def test_one(self):
                    # absence: the card does not move back.
                    time.sleep(1)
            '''}
        self.assertEqual(budget.problems(self.tree(marked, checks=1)), [])

    def test_a_speed_limit_lives_only_in_a_perf_suite_and_a_perf_suite_has_only_speed_limits(self):
        catalogue = dict(CATALOGUE, **{'perf:approval': dict(limit=1, proves='an approval answers within 500 ms')})
        speed = '''
            class Approval:
                @e2e('perf:approval')
                def test_answers_within_500_ms(self): pass
            '''
        drag = '''
            class Drag:
                @e2e('gesture:drag')
                def test_one(self): pass
            '''
        self.assertEqual(budget.problems(self.tree({'perf_approval.py': speed}, checks=1, catalogue=catalogue)), [])
        [problem] = budget.problems(self.tree({'chat_view.py': speed}, checks=1, catalogue=catalogue))
        self.assertIn('chat_view.Approval.test_answers_within_500_ms names perf:approval, a speed limit, in a suite that '
                      'runs beside other suites', problem)
        [problem] = budget.problems(self.tree({'perf_drag.py': drag}, checks=1, catalogue=catalogue))
        self.assertIn('perf_drag.Drag.test_one names gesture:drag in a perf suite', problem)

    def test_a_deleted_check_keeps_its_swift_proof(self):
        root = self.tree({'drag.py': '''
            class Drag:
                @e2e('gesture:drag')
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

    def test_each_suite_has_a_time_limit_and_each_limit_names_a_suite(self):
        suites = {'drag.py': '''
            class Drag:
                @e2e('gesture:drag')
                def test_one(self): pass
            '''}
        self.assertEqual(budget.problems(self.tree(suites, checks=1, limits=dict(drag=30))), [])
        [problem] = budget.problems(self.tree(suites, checks=1, limits={}))
        self.assertIn('drag has no time limit in scripts/verify/timing.json. Add "drag"', problem)
        [problem] = budget.problems(self.tree(suites, checks=1, limits=dict(drag=30, tap=20)))
        self.assertIn('scripts/verify/timing.json names tap, which is not a suite', problem)
        [problem] = budget.problems(self.tree(suites, checks=1, limits=dict(drag=2.5)))
        self.assertIn('gives drag the limit 2.5. Give a whole number of seconds above 0', problem)


if __name__ == '__main__':
    unittest.main()
