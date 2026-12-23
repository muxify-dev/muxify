"""A move, a scroll, a Git View tab shown again or a Pane title draws only the rows and cards it changes, moving
Working marks cost the app no CPU, and typing in a Session draws no card.

`counts` reads how often each counted view's body ran since the last reset (`BodyCount` in App/BodyCount.swift). It
counts only while Diagnostics is on, so the suite turns Diagnostics on once, before any check, and no row changes it.
The Git View's keys and accessibility identifiers are in git_view_fixture.py; the driver's `scroll` with `by` and
`steps` moves a list in steps, one each tick, as a wheel does.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.perf_redraw
"""

import os
import subprocess
import sys
import threading
import time

from scripts.verify.sandbox import frame, wait, e2e, scaled
from scripts.verify.topics_sidebar import TopicsSidebar

LINE = 'topics-bench-line'
BENCHED = 40
STEPS = 20
BY = 600
# Longer than the app's one-second read of tmux and the Topic records, so a list at rest saw a read change nothing.
REST = 1.5
REST_LIMIT = 20
AGENTS = 4
# Topic cards on the Board when one Pane's title changes.
CARDS = 8
# Seconds of CPU time to read the app's use over. The app reads tmux once a second, so take several reads.
SPAN = 4


class PerfRedraw(TopicsSidebar):
    @classmethod
    def make_repositories(cls):
        super().make_repositories()
        cls.repo = cls.s.root/'projects/redraw'
        cls.repo.mkdir(parents=True)
        cls.init_repository(cls.repo)

    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        cls.config_text += 'diagnostics:\n  enabled: true\n'
        cls.config.write_text(cls.config_text)
        wait(lambda: 'on: pid %d' % cls.s.pid in cls.s.log_text(), 'Diagnostics did not turn on', 10)

    @e2e('perf:redraw')
    def test_a_move_or_a_scroll_draws_only_the_rows_it_changes_and_moving_marks_cost_no_cpu(self):
        """Each row makes its own Sessions, files and Topics, and its clean-ups run when it ends, so no row depends on
        another row or check."""
        for row in [self.j_in_changes_draws_only_the_row_it_leaves_and_the_row_it_reaches,
                    self.a_git_view_tab_shown_again_draws_nothing_and_a_hidden_tabs_rows_are_not_read_out,
                    self.j_in_a_diff_draws_no_diff_row_again_and_a_scroll_draws_only_the_rows_it_shows,
                    self.a_scroll_of_the_bench_draws_no_benched_card_again,
                    self.a_pane_title_change_draws_only_its_topics_card,
                    self.moving_working_marks_cost_the_app_no_cpu,
                    self.typing_in_a_session_draws_no_card]:
            with self.subTest(row.__name__):
                try:
                    self.setUp()
                    row()
                finally:
                    self.doCleanups()

    # Counting

    def at_rest(self):
        """Waits until the app runs no counted body for REST seconds, so what an earlier step drew is not counted."""
        deadline = time.monotonic() + scaled(REST_LIMIT)
        while True:
            self.s.driver('counts', reset=True)
            # absence: no counted body runs for REST seconds.
            time.sleep(scaled(REST))
            counts = self.s.driver('counts')['counts']
            if not counts:
                return
            if time.monotonic() > deadline:
                self.fail('the app did not come to rest in %d s; bodies in the last %.1f s: %s' % (REST_LIMIT, REST, counts))

    def counts_until_rest(self):
        """The bodies counted since the last reset, once no body ran for REST seconds; then resets the counts."""
        deadline = time.monotonic() + scaled(REST_LIMIT)
        counts = self.s.driver('counts')['counts']
        while True:
            # absence: no more counted body runs for REST seconds.
            time.sleep(scaled(REST))
            later = self.s.driver('counts')['counts']
            if later == counts or time.monotonic() > deadline:
                self.s.driver('counts', reset=True)
                return later
            counts = later

    # The Git View

    def git_view(self):
        """The fixture repository's own Session, shown, with its Git View open and read."""
        sid = self.new_session('redraw-git', self.repo)
        self.s.show(self.s.tmux('display-message', '-p', '-t', sid + ':', '#{window_id}'))
        self.s.press_menu_item('Show Git View')
        self.addCleanup(self.close_git_view)
        self.s.wait_rows(lambda rs: self.s.has('git-toolbar', rs) and 'Reading…' not in self.s.row('git-toolbar', rs).get('accessibilityLabel', ''),
                         'the Git View did not read the repository')

    def close_git_view(self):
        if self.s.has('git-view'):
            self.key('q')
            self.s.wait_rows(lambda rs: not self.s.has('git-view', rs), 'the Git View did not close', seconds=10)

    def key(self, name):
        """Performs a Git View key through its accessibility action."""
        self.s.act('action', 'git-view', name)

    def selected(self, key, rs=None):
        return 'selected=1' in self.s.row(key, rs).get('accessibilityValue', '')

    def new_file(self, name, text):
        path = self.repo/name
        path.write_text(text)
        self.addCleanup(path.unlink)

    def select_change(self, name):
        """Moves the selection to a change: to the top with <, then down with j."""
        key = 'git-row-change:' + name
        self.s.wait_rows(lambda rs: self.s.has(key, rs), 'no row ' + key)
        self.key('shift+comma')
        for _ in range(20):
            if self.selected(key):
                return
            self.key('j')
        self.fail('could not select ' + key)

    def j_in_changes_draws_only_the_row_it_leaves_and_the_row_it_reaches(self):
        for name in ['drawn-a.txt', 'drawn-b.txt']:
            self.new_file(name, 'drawn\n')
        self.git_view()
        self.s.wait_rows(lambda rs: self.s.has('git-row-change:drawn-b.txt', rs), 'Changes did not list the new files', seconds=10)
        # History, shown once, keeps its list built behind Changes.
        self.key('2')
        self.s.wait_rows(lambda rs: any(r.get('accessibilityIdentifier', '').startswith('git-row-commit:') for r in rs),
                         'History did not show')
        self.key('1')
        self.select_change('drawn-a.txt')
        self.at_rest()
        self.key('j')
        self.s.wait_rows(lambda rs: self.selected('git-row-change:drawn-b.txt', rs), 'j did not select the next change')
        counts = self.counts_until_rest()
        print('perf_redraw: drawn for j in Changes: %s' % counts, file=sys.stderr)
        for view in ['GitToolbar', 'GitFilterField', 'GitListHeader', 'GitListView', 'GitListRows']:
            self.assertEqual(counts.get(view, 0), 0, 'j drew %s again: %s' % (view, counts))
        self.assertLessEqual(counts.get('GitListRow', 0), 2, 'j drew rows it neither left nor reached: %s' % counts)

    def a_git_view_tab_shown_again_draws_nothing_and_a_hidden_tabs_rows_are_not_read_out(self):
        branches = lambda rs: [r for r in rs if r.get('accessibilityIdentifier', '').startswith('git-row-branch:')]
        self.git_view()
        self.key('3')
        self.s.wait_rows(lambda rs: branches(rs), 'Branches did not show')
        self.key('1')
        rs = self.s.wait_rows(lambda rs: self.s.row('git-tab-changes', rs).get('accessibilityValue') == 'selected',
                              '1 did not show Changes')
        # Branches stays built behind Changes, out of the accessibility tree.
        self.assertEqual([], branches(rs), 'the rows of a tab not shown are read out')
        self.assertFalse(self.s.has('git-list-branches', rs), 'the list of a tab not shown is read out')
        self.at_rest()
        self.key('3')
        self.s.wait_rows(lambda rs: branches(rs), 'Branches did not show again')
        self.key('1')
        self.s.wait_rows(lambda rs: self.s.has('git-list-changes', rs) and not self.s.has('git-list-branches', rs),
                         '1 did not show Changes again')
        counts = self.counts_until_rest()
        print('perf_redraw: drawn for 3 then 1 in the Git View: %s' % counts, file=sys.stderr)
        for view in ['GitListView', 'GitListRows']:
            self.assertEqual(counts.get(view, 0), 0, 'a tab shown again drew %s again: %s' % (view, counts))

    def j_in_a_diff_draws_no_diff_row_again_and_a_scroll_draws_only_the_rows_it_shows(self):
        name = 'drawn.txt'
        self.new_file(name, ''.join('%s line %d\n' % (name, n) for n in range(1, 301)))
        self.git_view()
        self.select_change(name)
        self.key('enter')
        self.s.wait_rows(lambda rs: self.s.row('git-line-1', rs).get('accessibilityLabel') == name + ' line 1',
                         'the diff of %s does not show' % name)
        self.at_rest()
        for _ in range(4):
            self.key('j')
        counts = self.counts_until_rest()
        print('perf_redraw: drawn for 4 j in a diff: %s' % counts, file=sys.stderr)
        self.assertEqual(counts.get('GitDiffRow', 0), 0, 'j drew diff rows again: %s' % counts)
        # Each j draws the selection of the line it leaves and of the line it goes to.
        self.assertLessEqual(counts.get('GitLineSelection', 0), 8, 'j drew the selection of lines it does not touch: %s' % counts)
        self.s.act('scroll', 'git-line-1', by=BY, steps=STEPS)
        counts = self.counts_until_rest()
        print('perf_redraw: drawn for a scroll of the diff by %d points in %d steps: %s' % (BY, STEPS, counts), file=sys.stderr)
        # Each row that comes into view is made once; 600 points bring under 50 lines.
        self.assertLess(counts.get('GitDiffRow', 0), 100, 'a scroll drew the rows on screen again: %s' % counts)

    # The Bench

    def long_bench(self, prefix):
        """A shown Bench of BENCHED closed cards under one card In Play, scrolled to its top. Returns the identifiers of
        the Benched cards in list order."""
        s = self.s
        topic = prefix + '-a'
        self.write_topic(topic, topic.capitalize(), order=0)
        self.new_session('beta/' + topic, self.beta, topic=topic)
        bench = []
        for order in range(1, BENCHED + 1):
            topic = '%s-t%02d' % (prefix, order)
            self.write_topic(topic, topic.capitalize(), order=order)
            bench.append('topic-' + topic)
        self.store.place_bench_line(above=1)
        s.wait_rows(lambda rs: s.has(LINE, rs) and s.has('topic-%s-a' % prefix, rs), 'the Board has no Bench line')
        if s.row(LINE).get('accessibilityLabel') == 'Bench':
            s.act('press', LINE)
        s.wait_rows(lambda rs: s.row(LINE, rs).get('accessibilityLabel') == 'Hide Bench', 'the Bench did not show')
        s.wait_rows(lambda rs: all(s.has(key, rs) for key in bench), 'the Bench does not show every Benched card')
        s.wait_rows(lambda rs: frame(s.row(bench[-1], rs))[1] < frame(s.row('topics-list', rs))[0],
                    'the long Bench fits in the Sidebar')
        s.act('scroll', 'topics-list', from_end=100000)
        s.wait_rows(lambda rs: frame(s.row(bench[0], rs))[1] < frame(s.row(LINE, rs))[0],
                    'the Bench did not scroll back to its top')
        return bench

    def a_scroll_of_the_bench_draws_no_benched_card_again(self):
        s = self.s
        bench = self.long_bench('redraw-bench')
        # Under load, the fixture's last changes reach the list late, and a whole-list pass that they cause during the
        # scroll is not the scroll's.
        self.at_rest()
        before = frame(s.row(bench[-1]))[1]
        scrolled = s.act('scroll', 'topics-list', by=BY, steps=STEPS)
        counts = s.driver('counts', reset=True)['counts']
        after = frame(s.row(bench[-1]))[1]
        # Screen points grow upwards, so a card that scrolls up has a higher top.
        self.assertGreater(after - before, BY / 2, 'the Bench did not scroll: the last card moved up %.0f points' % (after - before))
        cards = counts.get('TopicCard', 0)
        per_step = {name: round(count / STEPS, 1) for name, count in sorted(counts.items())}
        self.assertLessEqual(
            cards, 2,
            'a scroll of %d points in %d steps ran TopicCard.body %d times (%.1f each step) over %d cards, in %.2f s; '
            'bodies each step: %s' % (BY, STEPS, cards, cards / STEPS, BENCHED + 1, scrolled['seconds'], per_step))

    # The Board

    def a_pane_title_change_draws_only_its_topics_card(self):
        s = self.s
        project = s.root/'projects/titles'
        project.mkdir(exist_ok=True)
        panes = []
        for number in range(CARDS):
            topic = 'redraw-title-%d' % number
            self.write_topic(topic, topic.capitalize(), order=number)
            sid = self.new_session('titles/' + topic, project, topic=topic)
            panes.append(s.tmux('display-message', '-p', '-t', sid + ':', '#{pane_id}'))
        s.wait_rows(lambda rs: all(s.has('topic-redraw-title-%d' % number, rs) for number in range(CARDS)),
                    'the Board does not show every Topic card')
        self.at_rest()
        s.tmux('select-pane', '-t', panes[CARDS // 2], '-T', 'a title of its own')
        # The app hears the title within tmux's one-second check of its subscription, and builds the Board again.
        wait(lambda: s.driver('counts')['counts'].get('Board', 0) > 0, 'the title change did not build the Board again',
             10)
        counts = self.counts_until_rest()
        print('perf_redraw: drawn for a pane title change over %d Topic cards: %s' % (CARDS, counts), file=sys.stderr)
        # Each change reads tmux twice, and each read can build the Board; only the changed card draws again.
        self.assertLessEqual(counts.get('TopicCard', 0), 2, 'one Pane title drew other Topic cards again: %s' % counts)
        self.assertLessEqual(counts.get('SidebarCard', 0), 3, 'one Pane title drew other cards again: %s' % counts)

    # Working marks: Core Animation moves them (docs/development.md, "Agent marks"). A SwiftUI clock under a Working
    # mark laid out the whole App Window on each tick, and kept the main thread busy almost all the time.

    def cpu_seconds(self):
        """The app's user and system CPU time so far."""
        out = subprocess.run(['/bin/ps', '-o', 'time=', '-p', str(self.s.pid)], capture_output=True, text=True,
                             check=True).stdout.strip()
        minutes, seconds = out.split(':')
        return int(minutes) * 60 + float(seconds)

    def cpu_share(self):
        """The share of one core the app used over SPAN seconds."""
        start, began = self.cpu_seconds(), time.monotonic()
        # absence: the app uses no CPU for what the marks do over SPAN seconds.
        time.sleep(scaled(SPAN))
        return (self.cpu_seconds() - start) / (time.monotonic() - began)

    def summary_shows(self, pane, marker, present=True):
        """Waits until the Agent row of `pane` names `marker` in its summary, or with `present` false until it does not."""
        text = lambda rs: self.s.row('agent-' + pane, rs).get('accessibilityValue', '')
        self.s.wait_rows(lambda rs: self.s.has('agent-' + pane, rs) and (marker in text(rs)) == present,
                         lambda: 'the Config did not reload: the Agent row of %s %s %r: %r'
                                 % (pane, 'lacks' if present else 'has', marker, text(None)))

    def set_pulse(self, pulse, pane):
        """Writes `ui.pulse`, and waits for the reload: the same Config gives the Agent row of `pane` a summary that
        names it."""
        marker = 'Marks %s' % ('move' if pulse else 'still')
        self.config.write_text(self.config_text + 'ui:\n  pulse: %s\nsidebar:\n  formats:\n    agent:\n      summary: %s\n'
                               % ('true' if pulse else 'false', marker))
        self.summary_shows(pane, marker)
        self.at_rest()

    def moving_working_marks_cost_the_app_no_cpu(self):
        s = self.s
        project = s.root/'projects/working'
        project.mkdir(exist_ok=True)
        panes = []
        for number in range(AGENTS):
            sid = self.new_session('working-%d' % number, project, command='sleep 600')
            pane = s.tmux('display-message', '-p', '-t', sid + ':', '#{pane_id}')
            s.tmux('set-option', '-p', '-t', pane, '@muxify_agent', 'claude',
                   ';', 'set-option', '-p', '-t', pane, '@muxify_agent_status', 'working')
            panes.append(pane)
        s.wait_rows(lambda rs: all(s.has('agent-' + pane, rs) for pane in panes),
                    'the Agents section does not list every Working Agent')
        def restore():
            self.config.write_text(self.config_text)
            self.summary_shows(panes[0], 'Marks ', present=False)
        # Before the Sessions end, so the Agent row still shows when the Config reloads.
        self.addCleanup(restore)
        self.set_pulse(False, panes[0])
        still = self.cpu_share()
        self.set_pulse(True, panes[0])
        rs = s.rows()
        self.assertTrue(all(s.has('agent-' + pane, rs) for pane in panes), 'a Working Agent row is gone')
        moving = self.cpu_share()
        print('perf_redraw: still Working marks use %.1f%% of a core, moving ones %.1f%%' % (still * 100, moving * 100),
              file=sys.stderr)
        # Under SwiftUI's clock the moving marks took tens of percent of a core more than still ones.
        self.assertLess(moving - still, 0.05, 'moving Working marks use %.0f%% of a core, still ones %.0f%%'
                        % (moving * 100, still * 100))

    # Typing: tmux moves a Session's `session_activity` once a second while one of its Clients has key input. The Board
    # does not read it, so typing to an Agent built the whole Board and ran every card's body each second.

    def typing_in_a_session_draws_no_card(self):
        s = self.s
        for number in range(3):
            topic = 'typing-%d' % number
            self.write_topic(topic, topic.capitalize(), order=number)
            sid = self.new_session('beta/' + topic, self.beta, topic=topic)
        s.wait_rows(lambda rs: all(s.has('topic-typing-%d' % number, rs) for number in range(3)), 'the Topic cards do not show')
        controller, terminal = os.openpty()
        client = s.tmux_client(sid, terminal)
        def stop():
            client.terminate()
            client.wait()
            os.close(terminal)
            os.close(controller)
        # Before the Session ends, so its clean-up finds no Client of the check's on it.
        self.addCleanup(stop)
        # The Client's output is read, so that it never waits on a full PTY.
        threading.Thread(target=self.drain, args=(controller,), daemon=True).start()
        wait(lambda: sid in s.tmux('list-clients', '-F', '#{session_id}').split(), 'the Client did not attach')
        self.at_rest()
        activity = lambda: int(s.tmux('display-message', '-p', '-t', sid + ':', '#{session_activity}'))
        s.driver('counts', reset=True)
        before, began = activity(), time.monotonic()
        while time.monotonic() - began < scaled(SPAN):
            os.write(controller, b'a')
            # absence: a key each 0.3 s, as a person types.
            time.sleep(0.3)
        counts = self.counts_until_rest()
        moved = activity() - before
        self.assertGreaterEqual(moved, 2, 'typing for %d s moved session_activity only %d s' % (SPAN, moved))
        self.assertFalse({'Board', 'TopicCard'} & set(counts), 'typing in a Session drew the Board: bodies %s' % counts)

    @staticmethod
    def drain(controller):
        try:
            while os.read(controller, 4096):
                pass
        except OSError:
            pass
