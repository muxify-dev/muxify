"""Topics in the Sidebar: the Agents section and Pane rows.

The fixture and the helpers that several suites use are in scripts/verify/topics_sidebar.py.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.topics_agents_sidebar
"""

import unittest

from scripts.verify.sandbox import e2e
from scripts.verify.topics_sidebar import SHELL, TopicsSidebar


class TopicsAgentsSidebar(TopicsSidebar):
    def agents_header(self, rs):
        row = self.s.row('agents-header', rs)
        return row.get('accessibilityValue') or row.get('accessibilityLabel', '')

    def wait_agents(self, header, listed, hidden, message):
        """Waits until the Agents section has the header and lists every pane in listed and no pane in hidden."""
        def shows(rs):
            return (self.agents_header(rs) == header and all(self.s.has('agent-' + p, rs) for p in listed)
                    and not any(self.s.has('agent-' + p, rs) for p in hidden))
        latency, rs = self.rows_until(shows)
        self.assertIsNotNone(latency, '%s: header %r, Agent rows %s' % (
            message, self.agents_header(rs), [key for key in self.s.ids(rs) if key.startswith('agent-')]))
        return rs

    def test_agents_section_lists_only_the_agents_of_the_active_topic_or_no_topic(self):
        self.write_topic('scope-a', 'Scope A')
        self.write_topic('scope-b', 'Scope B')
        _, window_a, pane_a = self.agent_session('scope-a', topic='scope-a')
        _, window_b, pane_b = self.agent_session('scope-b', topic='scope-b', status='blocked', unread=True)
        _, window_loose, pane_loose = self.agent_session('scope-loose')

        self.select_window(window_a)
        rs = self.wait_agents('Agents · Scope A', [pane_a], [pane_b, pane_loose], 'Window in Topic Scope A')
        self.assertIn('blocked', self.describe('topic-scope-b', rs), 'out-of-scope blocked Agent has no mark on its Topic')
        self.select_window(window_b)
        self.wait_agents('Agents · Scope B', [pane_b], [pane_a, pane_loose], 'Window in Topic Scope B')
        self.select_window(window_loose)
        self.wait_agents('Agents · No Topic', [pane_loose], [pane_a, pane_b], 'Window in No Topic')

    def test_window_scope_shows_only_the_selected_windows_agents_in_both_modes(self):
        self.addCleanup(self.s.show_sidebar_mode, 'board')
        self.addCleanup(self.config.write_text, self.config_text)
        self.write_topic('scope-window', 'Scope window')
        sid, first, first_pane = self.agent_session('scope-window-session', topic='scope-window')
        second, second_pane = self.s.tmux('new-window', '-d', '-P', '-F', '#{window_id} #{pane_id}',
                                          '-t', sid + ':', '-c', str(self.beta), 'sleep 600').split()
        self.s.tmux('set-option', '-p', '-t', second_pane, '@muxify_agent', 'claude')
        self.s.tmux('set-option', '-p', '-t', second_pane, '@muxify_agent_status', 'working')
        for window, pane, title in [(first, first_pane, 'Scope first'), (second, second_pane, 'Scope second')]:
            self.s.tmux('select-pane', '-t', pane, '-T', title)
        self.config.write_text(self.config_text + 'sidebar:\n  agents_scope: window\n')
        for mode in ['board', 'sessions']:
            self.s.show_sidebar_mode(mode)
            self.select_window(first)
            self.wait_agents('Agents · Scope first', [first_pane], [second_pane], mode + ' first Window')
            self.select_window(second)
            self.wait_agents('Agents · Scope second', [second_pane], [first_pane], mode + ' second Window')


