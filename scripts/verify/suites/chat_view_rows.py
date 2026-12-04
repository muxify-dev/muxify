"""The Chat View's rows: a tool call and its result are one closed row, a Claude Code Agent call is a thread row that opens
the sub-agent's chat with a way back, a scroll to the top loads older Entries, and "↓ N new" counts what the Agent wrote
while the user was scrolled up.

The fixture is three Sessions, each a `sleep 600` Pane that carries the options of a Claude Code Agent, with a copy of a
Transcript as its Transcript: the Claude Code fixture with its sub-agent folder beside it, a 0.3 MB file of its records
for the pill, and an 11 MB file for paging, its draw after a switch and the scroll's frames. No Agent CLI runs.

Each `snapshot` goes to `$MUXIFY_VERIFY_SNAPSHOTS` when it is set, else to the run directory, for a person to look at.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.chat_view_rows
"""

import json
import os
import pathlib
import shutil
import statistics
import subprocess
import sys
import time
import unittest
import uuid

from scripts.verify.sandbox import Sandbox, wait, e2e

REPO = pathlib.Path(__file__).resolve().parents[3]
FIXTURES = REPO/'Packages/MuxifyCore/Tests/MuxifyCoreTests/Fixtures'
FIXTURE = FIXTURES/'claude-2.1.332.jsonl'
SUBAGENTS = FIXTURES/'claude-2.1.332/subagents'
# The Claude Code session that the fixture records: its Transcript is named for it.
CONVERSATION = '6556aa6c-7edd-4a18-9ec2-72926dd97a52'
ICON = 'toggle-chat-view'
# What the fixture's Entries are, as `muxify agent conversation --tools` prints them: 1 is a Bash call that 2 answers, 4 the
# Agent call that 5 answers, 6 the compaction's summary after its Marker, 7 the interrupt after its Marker.
BASH_ROW, BASH_RESULT = 'chat-row-1', 'scrubbed 222'
THREAD_ROW = 'chat-row-4'
SUB_AGENT_FIRST_USER_TEXT = 'scrubbed 2'
FIRST_USER_TEXT = 'scrubbed 25'
# The feed opens a conversation with its last 200 Entries.
OPEN_COUNT = 200
# The median `seconds` of `scroll by=600 steps=20` on the Sidebar's Topics list in the `sidebar_pager_scroll` fixture, on
# cd22941b (before the Chat View): the lower of two medians of 5 runs, 0.439 s and 0.420 s. Each step waits for one tick of
# the driver, so a list that lags no frame takes about this long.
BASELINE_SCROLL_SECONDS = 0.420


def index_of(row_id):
    return int(row_id.rsplit('-', 1)[1])



class ChatViewRows(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = s = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(s.teardown)
        (s.root/'config/muxify/config.yaml').write_text('diagnostics:\n  enabled: true\nchat_view:\n  open_agents: true\n')
        cls.logs = s.root/'logs'
        cls.snapshots = pathlib.Path(os.environ.get('MUXIFY_VERIFY_SNAPSHOTS') or s.root/'snapshots')
        cls.snapshots.mkdir(parents=True, exist_ok=True)

        cls.transcript = cls.transcript_copy(FIXTURE, 'small')
        # Claude Code keeps a session's sub-agents in a folder named for the session, beside its Transcript.
        shutil.copytree(SUBAGENTS, cls.transcript.with_suffix('')/'subagents')
        cls.agent, cls.window = cls.agent_session('rows', cls.transcript)

        cls.pill_transcript = cls.transcript_copy(cls.big_file('pill.jsonl', .3), 'pill')
        cls.pill_agent, cls.pill_window = cls.agent_session('rows-pill', cls.pill_transcript)

        cls.big_transcript = cls.transcript_copy(cls.big_file('big.jsonl', 11), 'big')
        cls.big_agent, cls.big_window = cls.agent_session('rows-big', cls.big_transcript)
        cls.big_count = sum(1 for _ in cls.big_transcript.open())

        s.launch(['-sidebarVisible', 'YES', '-sessionsVisible', 'YES'])
        wait(lambda: '0' in s.tmux('list-clients', '-F', '#{client_control_mode}').split(), 'the app attached no tmux client')

    @classmethod
    def big_file(cls, name, megabytes):
        out = cls.s.root/name
        subprocess.run([sys.executable, '-I', str(REPO/'scripts/make-big-transcript.py'), str(FIXTURE), str(out), str(megabytes)],
                       check=True, capture_output=True)
        return out

    @classmethod
    def transcript_copy(cls, source, name):
        """The Transcript as Claude Code names it, `<conversation>.jsonl`, in a folder of the sandbox."""
        folder = cls.s.root/'transcripts'/name
        folder.mkdir(parents=True)
        target = folder/(CONVERSATION + '.jsonl')
        target.write_bytes(source.read_bytes())
        return target

    @classmethod
    def agent_session(cls, name, transcript):
        s = cls.s
        pane = s.tmux('new-session', '-d', '-P', '-F', '#{pane_id}', '-s', name, '-x', '160', '-y', '40', 'sleep 600')
        for option, value in [('@muxify_agent', 'claude'), ('@muxify_agent_status', 'working'),
                              ('@muxify_agent_conversation', CONVERSATION), ('@muxify_agent_transcript', str(transcript))]:
            s.tmux('set-option', '-p', '-t', pane, option, value)
        return pane, s.tmux('display-message', '-p', '-t', pane, '#{window_id}')

    def show_chat_view(self, window, pane):
        """Shows the Window with its Agent Pane in the Chat View, whatever the app kept for it."""
        self.s.show(window)
        self.s.tmux('select-pane', '-t', pane)
        rs = self.s.wait_rows(lambda rs: self.s.has(ICON, rs), 'the Header has no Chat View icon for %s' % pane)
        if self.s.row(ICON, rs).get('accessibilityValue') != 'on':
            self.s.act('press', ICON)
        return self.s.wait_rows(lambda rs: self.row_ids(rs), 'the Chat View of %s shows no row' % pane, seconds=30)

    def row_ids(self, rs):
        """The identifiers of the Chat View's rows, in the order the list draws them."""
        return [r['accessibilityIdentifier'] for r in rs if r.get('accessibilityIdentifier', '').startswith(('chat-row-', 'chat-marker-'))]

    def entry_rows(self, rs):
        return [i for i in self.row_ids(rs) if i.startswith('chat-row-')]

    def snapshot(self, name):
        self.s.act('snapshot', '', str(self.snapshots/(name + '.png')))

    def append_user_records(self, transcript, texts):
        """User records in the shape of the fixture's own, as Claude Code appends them."""
        record = next(json.loads(line) for line in FIXTURE.read_text().splitlines()
                      if '"type": "user"' in line or '"type":"user"' in line)
        with transcript.open('a') as file:
            for text in texts:
                record.update(uuid=str(uuid.uuid4()), timestamp=time.strftime('%Y-%m-%dT%H:%M:%S.000Z', time.gmtime()),
                              message=dict(role='user', content=text))
                record.pop('isMeta', None)
                file.write(json.dumps(record) + '\n')

    def test_tool_call_and_result_are_one_closed_row(self):
        rs = self.show_chat_view(self.window, self.agent)
        rs = self.s.wait_rows(lambda rs: self.s.has(BASH_ROW, rs) and self.s.has(THREAD_ROW, rs), 'the tool rows did not show')
        entry_rows = self.entry_rows(rs)
        # Entries after 8 are those that other checks append.
        self.assertEqual([i for i in entry_rows if index_of(i) <= 8], ['chat-row-0', BASH_ROW, 'chat-row-3', THREAD_ROW, 'chat-row-8'],
                         'a tool result has a row of its own, or a call has none')
        row = self.s.row(BASH_ROW, rs)
        self.assertEqual(row.get('accessibilityValue'), 'closed')
        self.assertNotIn(BASH_RESULT, ''.join(r.get('accessibilityLabel', '') for r in rs), 'a closed row shows its result')
        self.snapshot('tool-row-closed')

        self.s.act('press', BASH_ROW)
        rs = self.s.wait_rows(lambda rs: self.s.row(BASH_ROW, rs).get('accessibilityValue') == 'open', 'the tool row did not open')
        self.assertIn(BASH_RESULT, self.s.row(BASH_ROW, rs).get('accessibilityLabel', ''), 'the open row does not show its result')
        self.snapshot('tool-row-open')
        self.s.act('press', BASH_ROW)
        self.s.wait_rows(lambda rs: self.s.row(BASH_ROW, rs).get('accessibilityValue') == 'closed', 'the tool row did not close')

    def test_thread_row_opens_the_sub_agent_chat(self):
        self.show_chat_view(self.window, self.agent)
        rs = self.s.wait_rows(lambda rs: self.s.has(THREAD_ROW, rs), 'the thread row did not show')
        self.assertTrue(self.s.row(THREAD_ROW, rs).get('accessibilityLabel', '').startswith('Sub-agent'))
        self.s.act('press', THREAD_ROW)
        rs = self.s.wait_rows(lambda rs: self.s.has('chat-thread-back', rs)
                              and self.s.row('chat-row-0', rs).get('accessibilityLabel') == SUB_AGENT_FIRST_USER_TEXT,
                              "the sub-agent's chat did not open with a way back", seconds=20)
        self.assertNotIn('chat-status', [r.get('accessibilityIdentifier') for r in rs], "the parent's Status line covers the way back")
        self.snapshot('thread-open')

        self.s.act('press', 'chat-thread-back')
        self.s.wait_rows(lambda rs: not self.s.has('chat-thread-back', rs)
                         and self.s.row('chat-row-0', rs).get('accessibilityLabel') == FIRST_USER_TEXT,
                         "the way back did not show the parent's chat")

    def test_new_entries_pill_shows_when_scrolled_up(self):
        rs = self.show_chat_view(self.pill_window, self.pill_agent)
        rs = self.s.wait_rows(lambda rs: len(self.entry_rows(rs)) > 30, 'the conversation for the pill did not open')
        self.assertFalse(self.s.has('chat-new-entries', rs), 'the pill shows at the end of the list')
        self.s.act('scroll', 'chat-view', from_end=800)
        texts = ['pill check %d %s' % (n, uuid.uuid4().hex[:6]) for n in range(3)]
        self.append_user_records(self.pill_transcript, texts)
        rs = self.s.wait_rows(lambda rs: self.s.row('chat-new-entries', rs).get('accessibilityTitle') == '↓ 3 new'
                              or self.s.row('chat-new-entries', rs).get('accessibilityLabel') == '↓ 3 new',
                              lambda: 'no "↓ 3 new": %s' % self.s.row('chat-new-entries'), seconds=10)
        self.snapshot('new-entries-pill')
        self.s.act('press', 'chat-new-entries')
        self.s.wait_rows(lambda rs: not self.s.has('chat-new-entries', rs), 'the pill stayed after it took the list to the end')

    # Perf

    @e2e('perf:large-transcript')
    def test_the_11_mb_conversation_draws_its_last_row_within_500_ms_of_the_switch_and_scrolls_without_lag(self):
        """Each row shows the big Agent Pane in the Chat View itself, and its clean-ups run when it ends, so no row
        depends on another row or check."""
        for row in [self.the_last_row_draws_within_500_ms_of_the_switch_and_nothing_freezes,
                    self.a_scroll_lags_no_more_than_the_sidebar]:
            with self.subTest(row.__name__):
                try:
                    row()
                finally:
                    self.doCleanups()

    def last_row(self, rs):
        indexes = [index_of(i) for i in self.entry_rows(rs)]
        return 'chat-row-%d' % max(indexes) if indexes else None

    def the_last_row_draws_within_500_ms_of_the_switch_and_nothing_freezes(self):
        # Metric: the time from the switch to the drawn last row. Probe: press the Header icon and poll the dump for the
        # last row, the first frame of which the press's watch also reads. The driver answers within about 30 ms.
        opened = time.monotonic()
        self.show_chat_view(self.big_window, self.big_agent)
        # The scroll row leaves the list away from its end: start from the end, where the last row draws.
        self.s.act('scroll', 'chat-view', from_end=0)
        rs = self.s.wait_rows(lambda rs: self.last_row(rs), 'the big conversation did not open', seconds=30)
        last = self.last_row(rs)
        # Not asserted: the first open of the Pane reads the file, which a switch later finds already read.
        print('chat_view_rows: the first open of the 11 MB Transcript drew %s %.0f ms after the Window was asked for'
              % (last, (time.monotonic() - opened) * 1000), file=sys.stderr)
        self.s.act('press', ICON)
        self.s.wait_rows(lambda rs: not self.s.has('chat-view', rs), 'the Header icon did not switch to the Terminal View')
        log = ''.join(p.read_text(errors='replace') for p in sorted(self.logs.glob('muxify-*.log')))
        started = time.monotonic()
        pressed = self.s.act('press', ICON, watch=[last], watch_seconds=.05)
        wait(lambda: self.s.has(last), 'the last row %s did not draw' % last, seconds=10, step=.005)
        elapsed = time.monotonic() - started
        print('chat_view_rows: the 11 MB Transcript drew %s %.0f ms after the switch' % (last, elapsed * 1000), file=sys.stderr)
        self.assertLess(elapsed, .5, 'the last row drew %.0f ms after the switch' % (elapsed * 1000))
        self.assertTrue(pressed['frames'].get(last) or self.s.has(last), 'the last row has no frame')
        after = ''.join(p.read_text(errors='replace') for p in sorted(self.logs.glob('muxify-*.log')))[len(log):]
        self.assertNotIn('freeze:', after, 'the main thread froze while the Chat View opened:\n' + after)

    def a_scroll_lags_no_more_than_the_sidebar(self):
        # Metric: `seconds` of a scroll of 600 points in 20 steps, one each frame; it grows with each frame's lag. 5 runs.
        rs = self.show_chat_view(self.big_window, self.big_agent)
        rs = self.s.wait_rows(lambda rs: len(self.entry_rows(rs)) > 100, 'the big conversation did not open', seconds=30)
        runs = []
        for _ in range(5):
            self.s.act('scroll', 'chat-view', from_end=3000)
            runs.append(self.s.act('scroll', 'chat-view', by=600, steps=20)['seconds'])
        median = statistics.median(runs)
        print('chat_view_rows: scroll of 600 points in 20 steps: %s s, median %.3f s, baseline %.3f s'
              % ([round(r, 3) for r in runs], median, BASELINE_SCROLL_SECONDS), file=sys.stderr)
        self.assertLessEqual(median, 1.5 * BASELINE_SCROLL_SECONDS, 'the scroll lags: %s' % runs)

    def test_an_append_draws_only_the_new_row(self):
        rs = self.show_chat_view(self.window, self.agent)
        self.s.act('scroll', 'chat-view', from_end=0)
        # Let the rows that the switch made settle before the count starts.
        time.sleep(1)
        self.s.driver('counts', reset=True)
        text = 'appended for the count %s' % uuid.uuid4().hex[:6]
        self.append_user_records(self.transcript, [text])
        self.s.wait_rows(lambda rs: any(text == r.get('accessibilityLabel') for r in rs), 'the appended Entry did not show')
        time.sleep(1)
        counts = self.s.driver('counts', reset=True)['counts']
        print('chat_view_rows: rows drawn for one append: %s' % counts.get('ChatRow', 0), file=sys.stderr)
        # The new row; the Status line is SwiftUI and counts as no ChatRow.
        self.assertLessEqual(counts.get('ChatRow', 0), 1, 'an append drew old rows again: %s' % counts)


if __name__ == '__main__':
    unittest.main()
