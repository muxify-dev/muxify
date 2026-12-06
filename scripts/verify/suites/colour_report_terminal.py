"""Colour Reports (ADR 0095): a program in a Session that Muxify shows gets Muxify's Terminal colours as the answer
to OSC 11, also after another control Client, such as Muxify Mobile, reported other colours for its Pane. The check of a
switch that Muxify starts is a row of the seam:tmux-client check in topics_cards_sidebar.

Each check runs `fixtures/colour_probe.py` in a Pane of its own Session. The probe asks for the background at once on
each colour-scheme notice and every half second, and logs each notice and each answer.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.colour_report_terminal
"""

import sys
import time
import unittest

from scripts.verify.sandbox import REPO, Sandbox, wait, e2e, scaled

PROBE = REPO/'scripts/verify/fixtures/colour_probe.py'
# The report of another screen: Muxify's own Terminal in the sandbox is never pure white.
OTHER = 'rgb:ffff/ffff/ffff'
TMUX_UNREPORTED = 'rgb:0000/0000/0000'


class ColourReportTerminal(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.sandbox = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(cls.sandbox.teardown)
        # A dark Terminal in either appearance: tmux answers black for a Pane that no screen reported, so the other
        # screen's report of the other kind of colour is white, which changes the probe's colour scheme.
        (cls.sandbox.root/'config/muxify/config.yaml').write_text('ghostty:\n  theme: Dracula\n')
        cls.start_probe('base-colours')
        cls.sandbox.launch()
        wait(lambda: '@muxify_client_' in cls.sandbox.tmux('show-options', '-s'), 'Muxify did not register its Client')
        cls.sandbox.show(cls.window('base-colours'))
        # The Listener writes the report once it sits in the Terminal's Session, which at launch is after it found the
        # Terminal's Client, so the first answers can be tmux's own: Muxify's colours are the answer that stays. tmux
        # answers black for a Pane that no screen reported, and Muxify's Dracula is not black.
        cls.muxify = wait(lambda: (lambda colour: colour if colour != TMUX_UNREPORTED else None)(
            cls.settled(cls.answers('base-colours'))),
                          lambda: 'the shown Session answered no settled colour: %s' % cls.lines('base-colours')[-5:])
        assert cls.muxify != OTHER, 'the Terminal is white, so a check cannot tell the reports apart'

    @classmethod
    def start_probe(cls, session):
        log = cls.sandbox.root/(session + '.log')
        log.touch()
        cls.sandbox.tmux('new-session', '-d', '-s', session, '-x', '80', '-y', '24',
                         '%s %s %s' % (sys.executable, PROBE, log))

    @classmethod
    def window(cls, session):
        return cls.sandbox.tmux('display-message', '-p', '-t', session + ':', '#{window_id}').strip()

    @classmethod
    def lines(cls, session):
        return (cls.sandbox.root/(session + '.log')).read_text().splitlines()

    @staticmethod
    def settled(answers):
        """The last answer, once the probe gave it three times in a row."""
        return answers[-1] if len(answers) >= 3 and len(set(answers[-3:])) == 1 else None

    @classmethod
    def answers(cls, session):
        return [line.split()[1] for line in cls.lines(session) if line.startswith('answer ')]

    def report_other_colour(self, session, screen, colour=OTHER):
        """Writes the other screen's background for the Session's Pane, and waits until the probe gets it. The screen
        is a control Client of the check's, as Muxify Mobile is one: its reports stay while it is attached."""
        pane = self.sandbox.tmux('display-message', '-p', '-t', session + ':', '#{pane_id}').strip()
        screen.stdin.write(('refresh-client -r "%s:\\033]11;%s\\033\\\\"\n' % (pane, colour)).encode())
        screen.stdin.flush()
        wait(lambda: self.answers(session)[-1:] == [colour],
             lambda: 'the probe did not get the other report: %s' % self.lines(session)[-5:])

    @e2e('focus:key-window')
    def test_the_terminals_next_click_takes_back_a_window_that_another_screen_took(self):
        """Another screen in the Terminal's Session writes its colours and selects a Pane, as Muxify Mobile does when
        its user taps one. tmux does not say whose focus change it was, and the Terminal had no input, so Muxify
        writes nothing; its Terminal's next input writes the Window's Panes again, as it takes the Window's size back.
        The driver types no key, so the input is a click: the Terminal's key and mouse input share one entry point."""
        session = 'taken-colours'
        self.start_probe(session)
        self.sandbox.tmux('split-window', '-d', '-t', session + ':')
        self.sandbox.show(self.window(session))
        wait(lambda: self.answers(session)[-1:] == [self.muxify], 'the shown Session did not answer Muxify\'s colour')
        screen = self.sandbox.tmux_control(session)
        self.addCleanup(screen.terminate)
        other_pane = self.sandbox.tmux('display-message', '-p', '-t', session + ':.1', '#{pane_id}').strip()
        # A focus change within half a second of Muxify's switch counts as Muxify's own.
        time.sleep(scaled(1))

        self.report_other_colour(session, screen)
        screen.stdin.write(('select-pane -t %s\n' % other_pane).encode())
        screen.stdin.flush()
        wait(lambda: self.sandbox.tmux('display-message', '-p', '-t', session + ':', '#{pane_id}').strip() == other_pane,
             'the other screen did not select its Pane')
        # absence: Muxify writes no colours for a focus change that another screen made.
        time.sleep(scaled(2))
        self.assertEqual(self.answers(session)[-1:], [OTHER],
                         'Muxify wrote its colours for a focus change that another screen made: %s' % self.lines(session)[-5:])

        self.sandbox.act('click', 'terminal-panel')

        wait(lambda: self.answers(session)[-1:] == [self.muxify],
             lambda: 'the Terminal\'s next input did not take the Window\'s colours back: %s' % self.lines(session)[-5:])


if __name__ == '__main__':
    unittest.main()
