"""Find in Page and Vim Keys in the Browser, and Focus between the Terminal and the Browser: how Focus moves, and which
keybinds act with each side's Focus (Reopen Closed Tab, Close Tab, the split keys, Paste Path, the Chat View).
The focus:find check also has a row for Find in Pane over the Terminal, so one check proves both find bars.

The checks dispatch keys inside the page, because the driver must not type keys (README: "Do not take focus").
A Vim Key dispatched there still reaches WebKit as the key it stands for, so the page scrolls for real.
The fixture page reports its scroll positions, the Find in Page highlight and its key results in its title,
which the Tab strip shows. The Paste Path row opens the palette from its View menu item.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.browser
"""

import json
import re
import time
import unittest
import uuid
from urllib.parse import unquote

from scripts.verify.sandbox import Sandbox, wait, e2e

SHELL = '/bin/zsh -f'
# The app reads tmux once per second.
SETTLE = 2.0
# The class names of the first responder while each side has Focus.
TERMINAL = ('TerminalSurfaceView',)
BROWSER = ('WKWebView', 'WKContentView', 'NSTextView')
PANELS = {'sidebar-panel': 'sidebar', 'terminal-panel': 'terminal', 'browser-panel': 'browser'}

PAGE = '''<!doctype html>
<html><head><meta charset="utf-8"><style>
  body { margin: 0; font: 16px sans-serif; }
  #inner { height: 150px; overflow: auto; border: 1px solid gray; }
  #inner div { height: 2000px; }
  .spacer { height: 4000px; }
</style></head><body>
<input id="field">
<div id="inner"><div>inner scroller<p style="margin-top: 300px">clipped marker</p></div></div>
<p>needle one</p>
<p>nee<b>dle</b> two crosses an inline element</p>
<p>needle three</p>
<div class="spacer"></div>
<p>needle and the distant marker</p>
<div class="spacer"></div>
<script>
  const params = new URLSearchParams(location.search);
  const steps = [];
  let sent = 'waiting', passed = 0, native = 0;
  // Registered after the Vim Keys listener, so it sees whether Vim Keys took the key.
  addEventListener('keydown', (event) => { if (!event.defaultPrevented) passed++; });
  // Only WebKit makes a trusted key, so it counts the keys that Vim Keys pressed in place of a letter.
  addEventListener('keydown', (event) => { if (event.isTrusted) native++; });
  const position = () => {
    const bottom = document.scrollingElement.scrollHeight - innerHeight;
    return scrollY < 1 ? 'top' : Math.abs(scrollY - bottom) < 2 ? 'bottom' : String(Math.round(scrollY));
  };
  const send = (keys) => {
    for (const key of keys) {
      for (const type of ['keydown', 'keyup']) {
        (document.activeElement || document.body).dispatchEvent(
          new KeyboardEvent(type, { key, bubbles: true, cancelable: true, composed: true }));
      }
    }
  };
  // Holds each key as a person does. Just after a focus change, WebKit drops an arrow key whose key up comes in the same tick.
  const hold = async (keys) => {
    for (const key of keys) {
      const target = document.activeElement || document.body;
      for (const type of ['keydown', 'keyup']) {
        target.dispatchEvent(new KeyboardEvent(type, { key, bubbles: true, cancelable: true, composed: true }));
        await new Promise((done) => setTimeout(done, 100));
      }
    }
  };
  if (params.has('frame')) {
    const frame = document.createElement('iframe');
    frame.sandbox = 'allow-scripts';
    frame.src = 'frame.html';
    document.body.prepend(frame);
  }
  // A panel that a transform keeps below the viewport, as the chat of a narrow Lavish review.
  if (params.has('sheet')) {
    const sheet = document.createElement('aside');
    sheet.style.cssText = 'position: fixed; left: 0; right: 0; top: 0; height: 50vh; transform: translateY(100vh)';
    sheet.innerHTML = '<div style="height: 100%; overflow: auto">needle in a closed sheet</div>';
    document.body.append(sheet);
  }
  // A link over the whole page, so a click at the centre of the Browser lands on it.
  if (params.has('link')) {
    const link = Object.assign(document.createElement('a'), { href: location.pathname + '?' + params.get('link') });
    link.style.cssText = 'position: fixed; inset: 0';
    document.body.append(link);
  }
  if (params.has('invisible')) document.body.insertAdjacentHTML('beforeend', '<p style="visibility: hidden">needle unseen</p>');
  if (params.has('fill')) {
    document.body.style.cssText = 'height: 100vh; overflow: hidden';
    document.querySelector('iframe').style.cssText = 'width: 100vw; height: 90vh; border: 0';
  }
  setInterval(() => {
    const found = CSS.highlights.get('muxify-find');
    document.title = `mx q=${location.search.slice(1)} y=${Math.round(scrollY)} inner=${Math.round(inner.scrollTop)} hl=${found ? found.size : 0} passed=${passed} native=${native} active=${document.activeElement ? document.activeElement.tagName : 'none'}`
      + ` sent=${sent} steps=${steps.join('/')} value=${encodeURIComponent(field.value)}`;
  }, 100);
  addEventListener('load', () => setTimeout(async () => {
    if (params.has('focus')) field.focus();
    if (params.has('pagekeys')) document.addEventListener('keydown', (event) => event.preventDefault());
    if (params.has('escape')) field.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
    if (params.has('history')) { location.hash = 'second'; await new Promise((done) => setTimeout(done, 300)); }
    if (params.has('every')) setInterval(() => send(params.get('every')), 200);
    for (const group of (params.get('keys') || '').split(',').filter(Boolean)) {
      if (params.has('held')) await hold(group); else send(group);
      await new Promise((done) => setTimeout(done, 1500));
      steps.push(params.has('history') ? location.hash.slice(1) || 'start' : position());
    }
    sent = 'yes';
  }, 300));
</script>
</body></html>
'''


class Browser(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = s = Sandbox(__name__.rsplit('.', 1)[-1])
        cls.addClassCleanup(s.teardown)
        cls.page = s.root/'page.html'
        cls.page.write_text(PAGE)
        (s.root/'frame.html').write_text('<!doctype html><p>needle in a sandboxed frame</p>')
        cls.config = s.root/'config/muxify/config.yaml'
        cls.config.write_text('')
        cls.session = s.tmux('new-session', '-d', '-P', '-F', '#{session_id}', '-s', 'browser', '-x', '200', '-y', '50', SHELL)
        s.launch(['-sidebarVisible', 'YES', '-sessionsVisible', 'YES'])
        wait(lambda: '0' in s.tmux('list-clients', '-F', '#{client_control_mode}').split(), 'the app attached no tmux client')

    def open_page(self, query, left=(), name=None):
        """A new Window whose Browser shows the fixture page with the query, selected in the app's tmux client.
        The Tabs with the URLs in `left` stand on its left. The Window has the check's name, or `name`."""
        name = name or self.id().rsplit('.', 1)[-1][5:]
        self.query = query
        url = self.page.as_uri() + '?' + query
        tabs = ' '.join([*left, url])
        # One tmux call, so the app never reads the Window without its Browser options.
        options = [arg for option, value in [('@muxify_tabs', tabs), ('@muxify_active_tab', str(len(left))), ('@muxify_browser', 'on')]
                   for arg in (';', 'set-option', '-w', '-t', 'browser:' + name, option, value)]
        self.s.tmux('new-window', '-d', '-t', self.session + ':', '-n', name, SHELL, *options)
        window = self.s.tmux('display-message', '-p', '-t', 'browser:' + name, '#{window_id}')
        self.s.show(window)
        self.window = window
        self.wait_page(lambda page: True, 'the Tab does not show the fixture page')

    def page_state(self, rs=None):
        """The fields of this check's fixture page's title, from the Tab strip."""
        for row in rs if rs is not None else self.s.rows():
            if row.get('accessibilityIdentifier', '').startswith('browser-tab-title-'):
                for key in ('accessibilityValue', 'accessibilityLabel', 'accessibilityTitle'):
                    page = dict(re.findall(r'(\w+)=(\S*)', str(row.get(key, ''))))
                    if page.get('q') == self.query:
                        return page
        return None

    def wait_page(self, predicate, message, seconds=20):
        try:
            rs = self.s.wait_rows(lambda rs: (lambda page: page is not None and predicate(page))(self.page_state(rs)),
                                  message, seconds)
        except AssertionError:
            self.fail('%s: the page reports %s' % (message, self.page_state()))
        return self.page_state(rs)

    def wait_sent(self):
        return self.wait_page(lambda page: page['sent'] == 'yes', 'the page did not send its keys')

    def stored_tabs(self):
        """The Tabs and the active Tab that the app wrote onto this check's tmux Window."""
        option = lambda name: self.s.tmux('show-options', '-wqv', '-t', self.window, name)
        return option('@muxify_tabs').split(), option('@muxify_active_tab')

    def find_status(self, rs=None, key='browser-find-status'):
        row = self.s.row(key, rs)
        return row.get('accessibilityValue') or row.get('accessibilityLabel') or row.get('accessibilityTitle') or ''

    def find(self, query):
        self.s.act('action', 'browser-panel', 'Find in Page')
        self.s.wait_rows(lambda rs: self.s.has('browser-find-field', rs), 'Find in Page did not show the find bar')
        self.s.act('focus', 'browser-find-field')
        self.s.act('set', 'browser-find-field', query)

    def wait_status(self, expected, message):
        try:
            self.s.wait_rows(lambda rs: self.find_status(rs) == expected, message)
        except AssertionError:
            self.fail('%s: the status is %r, not %r' % (message, self.find_status(), expected))

    def reload_config(self, text):
        self.config.write_text(text)
        self.s.press_menu_item('Reload Config')

    # Find in Page

    @e2e('seam:webkit')
    def test_find_vim_keys_and_the_config_act_in_a_real_page(self):
        rows = [
            ('Find in Page counts the matches and Next goes to the second', self.find_counts_matches_and_next_goes_to_the_second),
            ('j scrolls the page and stops', self.j_scrolls_the_page_and_stops),
            ('browser.vim_keys off stops an open page', self.vim_keys_off_in_the_config_stop_an_open_page),
        ]
        for name, row in rows:
            with self.subTest(name):
                try:
                    row()
                finally:
                    self.doCleanups()

    def open_row_page(self, query, name):
        """Opens the fixture page with the query in a new Window called `name`. The row's cleanup kills the Window."""
        self.open_page(query, name=name)
        self.addCleanup(self.s.tmux_ok, 'kill-window', '-t', self.window)

    def find_counts_matches_and_next_goes_to_the_second(self):
        self.open_row_page('find=count', 'find-count')
        self.find('Needle')
        self.wait_status('1 of 4', 'Find in Page did not count the matches')
        self.s.act('press', 'browser-find-next')
        self.wait_status('2 of 4', 'Find Next did not go to the second match')
        self.s.act('press', 'browser-find-done')
        self.s.wait_rows(lambda rs: not self.s.has('browser-find-field', rs), 'Done did not hide the find bar')

    def j_scrolls_the_page_and_stops(self):
        self.open_row_page('keys=jjj', 'vim-j')
        page = self.wait_sent()
        time.sleep(1)  # absence: the page does not scroll on after the last j went up
        self.assertEqual(page['native'], '3', 'jjj did not press Down Arrow three times')
        self.assertNotIn(page['steps'], ('top', 'bottom'), 'jjj did not scroll the page by three steps')
        self.assertEqual(self.page_state()['y'], page['steps'], 'the page kept scrolling after the last j went up')

    def vim_keys_off_in_the_config_stop_an_open_page(self):
        self.addCleanup(self.reload_config, '')
        self.open_row_page('every=j', 'vim-off')
        self.wait_page(lambda page: int(page['y']) > 0, 'j did not scroll the page')
        self.reload_config('browser:\n  vim_keys: false\n')
        time.sleep(SETTLE / 2)  # absence: the reload reaches the open page before the next read
        before = self.page_state()['y']
        time.sleep(SETTLE / 2)  # absence: j does not scroll the open page with browser.vim_keys off
        self.assertEqual(self.page_state()['y'], before, 'j still scrolled the open page with browser.vim_keys off')

    def test_find_scrolls_to_a_match_below_the_page(self):
        self.open_page('find=scroll')
        self.find('distant marker')
        self.wait_status('1 of 1', 'Find in Page did not find the distant marker')
        self.wait_page(lambda page: int(page['y']) > 1000, 'Find in Page did not scroll to the distant marker')

    def test_find_counts_and_reaches_a_match_in_an_iframe(self):
        self.open_page('find=frame&frame')
        self.find('needle')
        self.wait_status('1 of 5', 'Find in Page did not count the match in the iframe')
        self.s.act('press', 'browser-find-previous')
        self.wait_status('5 of 5', 'Find Previous did not wrap to the last match')

    def test_find_scrolls_a_match_that_a_scroller_clips(self):
        self.open_page('find=clipped')
        self.find('clipped marker')
        self.wait_status('1 of 1', 'Find in Page did not find the clipped marker')
        self.wait_page(lambda page: int(page['inner']) > 0, 'Find in Page did not scroll the inner scroller to the clipped marker')

    def test_find_skips_a_match_in_a_fixed_panel_below_the_viewport(self):
        self.open_page('find=sheet&sheet')
        self.find('needle')
        self.wait_status('1 of 4', 'Find in Page counted the match in the closed sheet')

    def test_find_skips_a_match_with_visibility_hidden(self):
        self.open_page('find=invisible&invisible')
        self.find('needle')
        self.wait_status('1 of 4', 'Find in Page counted the match with visibility: hidden')

    def test_find_shows_not_found(self):
        self.open_page('find=missing')
        self.find('no such text')
        self.wait_status('Not found', 'Find in Page did not say that nothing matches')

    @e2e('focus:find')
    def test_a_find_bar_keeps_its_sides_focus_and_done_gives_it_back(self):
        rows = [
            ('Find in Pane over the Terminal', self.find_in_pane_keeps_the_terminals_focus),
            ('Find in Page over the Browser', self.find_in_page_done_gives_the_page_focus),
        ]
        for name, row in rows:
            with self.subTest(name):
                row()

    def find_in_pane_keeps_the_terminals_focus(self):
        # A Window with no Browser whose Pane history holds three needles, as in the find_in_pane_terminal suite.
        output = self.s.root/'find-in-pane.txt'
        output.write_text(''.join('needle %d\n' % n if n % 100 == 0 else 'line %d\n' % n for n in range(1, 301)))
        pane = self.s.tmux('new-window', '-d', '-P', '-F', '#{pane_id}', '-t', self.session + ':', '-n', 'find-in-pane',
                           'cat %s; exec sleep 100000' % output)
        window = self.s.tmux('display-message', '-p', '-t', pane, '#{window_id}')
        self.addCleanup(self.s.tmux_ok, 'kill-window', '-t', window)
        wait(lambda: 'needle 300' in self.s.tmux('capture-pane', '-p', '-t', pane), 'the Pane did not print its output')
        self.s.show(window)
        self.give_focus('Focus Terminal')
        self.s.act('action', 'terminal-panel', 'Find in Pane')
        self.s.wait_rows(lambda rs: self.s.has('terminal-find-field', rs), 'Find in Pane did not show the find bar')
        self.s.act('focus', 'terminal-find-field')
        self.s.act('set', 'terminal-find-field', 'needle')
        status = lambda rs: self.find_status(rs, 'terminal-find-status')
        self.s.wait_rows(lambda rs: status(rs) == '1 of 3',
                         lambda: 'Find in Pane did not find the needles: the status is %r' % status(self.s.rows()))
        responders = self.s.driver('responder')['responders']
        self.assertNotIn('TerminalSurfaceView', responders, 'the find field does not have Focus')
        self.s.act('press', 'terminal-find-done')
        self.wait_focus(TERMINAL, 'Done did not give Focus back to the Terminal')

    def find_in_page_done_gives_the_page_focus(self):
        self.open_page('find=done', name='find-done')
        self.find('needle')
        self.wait_page(lambda page: page['hl'] == '4', 'the page does not highlight the matches')
        self.s.act('press', 'browser-find-done')
        self.s.wait_rows(lambda rs: not self.s.has('browser-find-field', rs), 'Done did not hide the find bar')
        self.wait_page(lambda page: page['hl'] == '0', 'Done did not clear the highlight')
        wait(lambda: 'WKWebView' in self.s.driver('responder')['responders'], 'Done did not give the page Focus')

    # Focus between the Terminal and the Browser

    @e2e('focus:terminal-browser')
    def test_focus_moves_between_the_terminal_and_the_browser(self):
        rows = [
            ('Toggle Focus', self.focus_moves_with_toggle_focus),
            ('Focus Terminal on a hidden Terminal', self.focus_terminal_shows_a_hidden_terminal),
            ('Focus Browser on a Maximized Terminal', self.focus_browser_restores_a_maximized_terminal),
            ('a Tab close button', self.closing_a_tab_gives_the_browser_focus),
            ('Show Next Tab and Close Tab', self.tab_menu_items_keep_the_browser_focus),
            ('a click on a Tab', lambda: self.click_gives_the_browser_focus('tab-click', 'browser-tab-title-')),
            ('a click on Reload', lambda: self.click_gives_the_browser_focus('reload-click', 'browser-reload')),
            ('a click on the address field', self.clicking_the_address_field_keeps_focus_in_it),
            ('an iframe that fills the page', self.focus_browser_gives_focus_to_an_iframe_that_fills_the_page),
            ('a main frame that scrolls', self.focus_browser_keeps_focus_in_a_page_that_scrolls),
            ('the Focus marker', self.the_focus_marker_follows_focus),
        ]
        for name, row in rows:
            with self.subTest(name):
                row()

    def focus_moves_with_toggle_focus(self):
        self.open_page('case=toggle-focus', name='toggle-focus')
        self.give_focus('Focus Terminal')
        self.s.press_menu_item('Toggle Focus')
        self.wait_focus(BROWSER, 'Toggle Focus did not move Focus from the Terminal to the Browser')
        self.s.press_menu_item('Toggle Focus')
        self.wait_focus(TERMINAL, 'Toggle Focus did not move Focus from the Browser to the Terminal')

    def focus_terminal_shows_a_hidden_terminal(self):
        self.open_page('case=hidden-terminal', name='hidden-terminal')
        self.s.act('press', 'toggle-terminal')
        self.wait_panels({'sidebar', 'browser'}, 'the Terminal toggle did not hide the Terminal')
        self.s.press_menu_item('Focus Terminal')
        self.wait_panels({'sidebar', 'terminal', 'browser'}, 'Focus Terminal did not show the hidden Terminal')
        wait(lambda: self.option('@muxify_browser') == 'on', 'Focus Terminal did not turn the Terminal toggle on')
        self.wait_focus(TERMINAL, 'Focus Terminal did not give the Terminal Focus')

    def focus_browser_restores_a_maximized_terminal(self):
        # Maximize is an option of its own Window: the other Window shows its panels while this one is Maximized.
        self.open_page('case=maximize-other', name='maximize-other')
        other = self.window
        self.open_page('case=maximized', name='maximized')
        self.s.press_menu_item('Maximize Terminal')
        self.wait_panels({'terminal'}, 'Maximize Terminal did not show the Terminal alone')
        self.s.show(other)
        self.wait_panels({'sidebar', 'terminal', 'browser'}, 'a Window without Maximize does not show its panels')
        self.s.show(self.window)
        self.wait_panels({'terminal'}, 'the Maximized Window does not show the Terminal alone again')
        self.s.press_menu_item('Focus Browser')
        self.wait_panels({'sidebar', 'terminal', 'browser'}, 'Focus Browser did not restore the Maximized Terminal')
        wait(lambda: (self.option('@muxify_maximize'), self.option('@muxify_browser')) == ('', 'on'),
             'Focus Browser did not restore the toggles on the tmux Window')
        self.wait_focus(BROWSER, 'Focus Browser did not give the Browser Focus')

    def closing_a_tab_gives_the_browser_focus(self):
        self.open_page('case=close-button', name='close-button', left=[self.page.as_uri() + '?tab=close-button-left'])
        self.give_focus('Focus Terminal')
        # Only the active Tab shows its close button.
        self.s.act('press', next(key for key in self.s.ids() if key.startswith('browser-tab-close-')))
        wait(lambda: len(self.stored_tabs()[0]) == 1, 'the close button did not close its Tab')
        self.wait_focus(BROWSER, 'closing a Tab did not give the Browser Focus')

    def tab_menu_items_keep_the_browser_focus(self):
        left = [self.page.as_uri() + '?tab=keep-focus-1', self.page.as_uri() + '?tab=keep-focus-2']
        self.open_page('case=keep-focus', name='keep-focus', left=left)
        self.give_focus('Focus Browser')
        self.s.press_menu_item('Show Next Tab')
        wait(lambda: self.stored_tabs()[1] != '2', 'Show Next Tab did not show another Tab')
        self.wait_focus(BROWSER, 'Show Next Tab took Focus from the Browser')
        self.s.press_menu_item('Close Tab')
        wait(lambda: len(self.stored_tabs()[0]) == 2, 'Close Tab did not close the active Tab')
        self.wait_focus(BROWSER, 'Close Tab took Focus from the Browser')

    def click_gives_the_browser_focus(self, name, target):
        self.open_page('case=' + name, name=name)
        self.give_focus('Focus Terminal')
        self.s.act('click', next(key for key in self.s.ids() if key.startswith(target)))
        self.wait_focus(BROWSER, 'a click on %s left Focus in the Terminal' % target)

    def clicking_the_address_field_keeps_focus_in_it(self):
        self.open_page('case=address-click', name='address-click')
        self.give_focus('Focus Terminal')
        self.s.act('click', 'browser-address')
        in_field = lambda: [e for e in self.s.driver('responder')['editors'] if e.get('identifier') == 'browser-address']
        wait(in_field, 'a click on the address field did not give it Focus: %s' % self.s.driver('responder')['responders'])
        time.sleep(SETTLE)  # absence: the page does not take Focus back from the address field
        self.assertTrue(in_field(), 'the page took Focus from the address field: %s' % self.s.driver('responder')['responders'])

    def focus_browser_gives_focus_to_an_iframe_that_fills_the_page(self):
        self.open_page('fill&frame&case=fill', name='iframe-fill')
        self.give_focus('Focus Browser')
        self.wait_page(lambda page: page['active'] == 'IFRAME', 'Focus Browser left the keys in a main frame that cannot scroll')

    def focus_browser_keeps_focus_in_a_page_that_scrolls(self):
        self.open_page('frame&case=scrolls', name='page-scrolls')
        self.give_focus('Focus Browser')
        time.sleep(1)  # absence: Focus Browser does not move focus into the iframe of a page that scrolls
        self.assertEqual(self.page_state()['active'], 'BODY', 'Focus Browser moved focus out of a main frame that scrolls')

    def the_focus_marker_follows_focus(self):
        markers = lambda rs: {side for side in ('terminal', 'browser') if self.s.has('focus-marker-' + side, rs)}
        try:
            self.reload_config('ui:\n  focus_marker: true\n')
            self.open_page('case=marker', name='marker')
            self.give_focus('Focus Terminal')
            self.s.wait_rows(lambda rs: markers(rs) == {'terminal'}, 'the Focus marker is not on the Terminal: %s' % markers(None))
            self.give_focus('Focus Browser')
            self.s.wait_rows(lambda rs: markers(rs) == {'browser'}, 'the Focus marker did not move to the Browser: %s' % markers(None))
            self.give_focus('Focus Terminal')
            self.s.wait_rows(lambda rs: markers(rs) == {'terminal'}, 'the Focus marker did not move back to the Terminal: %s' % markers(None))
            self.s.act('press', 'toggle-browser')
            self.wait_panels({'sidebar', 'terminal'}, 'the Browser toggle did not hide the Browser')
            self.s.act('press', 'toggle-browser')
            seen = []
            wait(lambda: seen.append(markers(self.s.rows())) or seen[-1] == {'browser'},
                 'the Focus marker did not reach the opened Browser: %s' % seen)
            self.assertNotIn({'terminal'}, seen, 'the Focus marker showed the Terminal while Focus moved to the opened Browser')
            self.s.act('press', 'toggle-terminal')
            self.wait_panels({'sidebar', 'browser'}, 'the Terminal toggle did not hide the Terminal')
            self.s.wait_rows(lambda rs: markers(rs) == set(), 'the Focus marker shows on the Browser alone: %s' % markers(None))
        finally:
            self.reload_config('')

    @e2e('focus:terminal-browser')
    def test_each_keybind_acts_only_with_its_sides_focus(self):
        rows = [
            ('split_pane_right and split_pane_down', self.split_keybinds_act_only_with_terminal_focus),
            ('⇧⌘T', self.command_shift_t_reopens_a_tab_or_opens_move),
            ('⌘W', self.command_w_closes_a_tab_or_goes_to_ghostty),
            ('the Chat View', self.split_keys_act_in_the_chat_view_and_a_terminal_key_does_not),
            ('Paste Path', self.paste_path_types_into_the_text_field_that_has_focus),
        ]
        for name, row in rows:
            with self.subTest(name):
                row()

    def split_keybinds_act_only_with_terminal_focus(self):
        # The sandbox's tmux server runs with no config, so no key of tmux's splits; Muxify runs split-window itself.
        self.open_page('case=split', name='split')
        panes = lambda: self.s.tmux('list-panes', '-t', self.window, '-F', '#{pane_left} #{pane_top}').splitlines()
        self.give_focus('Focus Browser')
        self.assertFalse(self.s.keybind('split_pane_right'), 'split_pane_right acted while the Browser has Focus')
        time.sleep(SETTLE)  # absence: split_pane_right makes no Pane while the Browser has Focus
        self.assertEqual(len(panes()), 1, 'split_pane_right changed the Panes while the Browser has Focus')
        self.give_focus('Focus Terminal')
        self.assertTrue(self.s.keybind('split_pane_right'), 'split_pane_right did not act while the Terminal has Focus')
        wait(lambda: len(panes()) == 2, 'split_pane_right did not split the current Pane')
        self.assertEqual(len({pane.split()[0] for pane in panes()}), 2, 'the new Pane is not beside the current one: %s' % panes())
        self.wait_focus(TERMINAL, 'the split took Focus from the Terminal')
        self.assertTrue(self.s.keybind('split_pane_down'), 'split_pane_down did not act while the Terminal has Focus')
        wait(lambda: len(panes()) == 3, 'split_pane_down did not split the current Pane')
        self.assertEqual(len({pane.split()[1] for pane in panes()}), 2, 'no new Pane is below the current one: %s' % panes())

    def command_shift_t_reopens_a_tab_or_opens_move(self):
        left = self.page.as_uri() + '?tab=shift-t-left'
        url = self.page.as_uri() + '?case=shift-t'
        self.open_page('case=shift-t', left=[left], name='shift-t')
        wait(lambda: self.stored_tabs() == ([left, url], '1'), 'the app did not store both Tabs')
        self.s.press_menu_item('Close Tab')
        wait(lambda: self.stored_tabs()[0] == [left], 'Close Tab did not close the active Tab')

        self.give_focus('Focus Browser')
        self.press_key('⇧⌘T')
        wait(lambda: self.stored_tabs() == ([left, url], '1'), '⇧⌘T with Browser Focus did not reopen the closed Tab')
        self.assertFalse(self.s.has('palette-row-new-topic'), '⇧⌘T with Browser Focus opened Move')

        self.give_focus('Focus Terminal')
        self.press_key('⇧⌘T')
        self.s.wait_rows(lambda rs: self.s.has('palette-row-new-topic', rs), '⇧⌘T with Terminal Focus did not open Move')
        self.assertEqual(self.stored_tabs(), ([left, url], '1'), '⇧⌘T with Terminal Focus changed the Tabs')
        self.s.driver('action', 'palette-search', 'Close')
        self.s.wait_rows(lambda rs: not self.s.has('palette-search', rs), 'Move did not close')

    def command_w_closes_a_tab_or_goes_to_ghostty(self):
        # Like a Ghostty cmd+w keybind to tmux: the text shows at the Pane's prompt only if Ghostty got the key.
        ghostty = self.s.root/'config/ghostty/config'
        ghostty.parent.mkdir(parents=True, exist_ok=True)
        try:
            ghostty.write_text('keybind = cmd+w=text:cmdw-reached-ghostty\n')
            self.reload_config('')
            left = self.page.as_uri() + '?tab=cmd-w-left'
            url = self.page.as_uri() + '?case=cmd-w'
            self.open_page('case=cmd-w', left=[left], name='cmd-w')
            wait(lambda: self.stored_tabs() == ([left, url], '1'), 'the app did not store both Tabs')

            self.give_focus('Focus Terminal')
            self.s.driver('action', 'quick-switch-input', 'Send ⌘W')
            wait(lambda: 'cmdw-reached-ghostty' in self.s.tmux('capture-pane', '-p', '-t', self.window),
                 '⌘W with Terminal Focus did not reach the Ghostty keybind')
            self.assertEqual(self.stored_tabs(), ([left, url], '1'), '⌘W with Terminal Focus closed a Tab')

            self.give_focus('Focus Browser')
            self.s.driver('action', 'quick-switch-input', 'Send ⌘W')
            wait(lambda: self.stored_tabs()[0] == [left], '⌘W with Browser Focus did not close the active Tab')
        finally:
            ghostty.unlink(missing_ok=True)
            self.reload_config('')

    def split_keys_act_in_the_chat_view_and_a_terminal_key_does_not(self):
        # A Pane with the options of a Claude Code Agent and a Transcript in the shape Claude Code writes it, with no
        # Agent CLI running. Its Chat View covers the Terminal.
        conversation = str(uuid.uuid4())
        transcript = self.s.root/'transcripts'/(conversation + '.jsonl')
        transcript.parent.mkdir(exist_ok=True)
        now = time.time()
        records = [dict(type='user', message=dict(role='user', content='Split the Pane')),
                   dict(type='assistant', message=dict(role='assistant', content=[dict(type='text', text='I split it.\nalpha\nbravo')]))]
        transcript.write_text(''.join(json.dumps(dict(record, uuid=str(uuid.uuid4()),
                                                      timestamp=time.strftime('%Y-%m-%dT%H:%M:%S.000Z', time.gmtime(now + n)))) + '\n'
                                      for n, record in enumerate(records)))
        pane = self.s.tmux('new-window', '-d', '-P', '-F', '#{pane_id}', '-t', self.session + ':', '-n', 'chat-view', 'sleep 600')
        for option, value in [('@muxify_agent', 'claude'), ('@muxify_agent_status', 'working'),
                              ('@muxify_agent_conversation', conversation), ('@muxify_agent_transcript', str(transcript))]:
            self.s.tmux('set-option', '-p', '-t', pane, option, value)
        window = self.s.tmux('display-message', '-p', '-t', pane, '#{window_id}')
        self.s.show(window)
        rs = self.s.wait_rows(lambda rs: self.s.has('toggle-chat-view', rs), 'the Header has no Chat View icon')
        if self.s.row('toggle-chat-view', rs).get('accessibilityValue') != 'on':
            self.s.act('press', 'toggle-chat-view')
        self.s.wait_rows(lambda rs: self.s.has('chat-row-1', rs), 'the Chat View shows no assistant row', seconds=30)

        # A drag in a row gives Focus to the list, as a click on it does.
        self.s.act('drag', 'chat-row-1', 'chat-row-1')
        wait(lambda: 'ChatTextView' in self.s.driver('responder')['responders'], 'a drag in a row did not give the Chat View Focus')
        self.assertFalse(self.s.keybind('find_in_pane'), 'a Terminal key acted in the Chat View')
        before = set(self.s.tmux('list-panes', '-t', window, '-F', '#{pane_id}').split())
        self.assertTrue(self.s.keybind('split_pane_right'), 'split_pane_right did not act in the Chat View')
        wait(lambda: set(self.s.tmux('list-panes', '-t', window, '-F', '#{pane_id}').split()) - before, 'the split made no Pane')

    def paste_path_types_into_the_text_field_that_has_focus(self):
        folder = self.s.root/'pasted folder'
        folder.mkdir(exist_ok=True)
        sid = self.s.tmux('new-session', '-d', '-P', '-F', '#{session_id}', '-s', 'paste-into-page', '-c', str(folder), SHELL)
        self.addCleanup(self.s.tmux_ok, 'kill-session', '-t', sid)
        self.open_page('focus&case=paste', name='paste')
        self.give_focus('Focus Browser')
        self.wait_page(lambda page: page['active'] == 'INPUT', 'the text field did not take focus')
        key = 'palette-row-session:' + sid
        self.s.open_palette('Go to…', 'paste-into-page')
        self.s.wait_rows(lambda rs: self.s.has(key, rs), 'no palette row for the Session paste-into-page')
        self.s.act('action', key, 'Paste Path')
        self.s.wait_rows(lambda rs: not self.s.has('palette-search', rs), 'the palette did not close after Paste Path')
        page = self.wait_page(lambda page: page['value'] != '', 'Paste Path typed nothing into the text field')
        self.assertEqual(unquote(page['value']), str(folder), 'the text field did not get the path as it is, without shell quotes')
        self.assertEqual(page['active'], 'INPUT', 'Paste Path took focus from the text field')
        self.assertNotIn('pasted folder', self.s.tmux('capture-pane', '-p', '-t', self.window), 'Paste Path also typed the path at the prompt')

    def press_key(self, symbol):
        """Runs the keybinds of a key, as a press of it does, without the keyboard (README: "Do not take focus")."""
        wait(lambda: self.s.driver('action', 'quick-switch-input', 'Press ' + symbol)['pressed'],
             'the app offers no Press %s' % symbol, seconds=10)

    def wait_focus(self, classes, message):
        wait(lambda: any(name.startswith(classes) for name in self.s.driver('responder')['responders']), message)

    def give_focus(self, item):
        """Chooses Focus Terminal or Focus Browser, and waits until that side's view has Focus."""
        self.s.press_menu_item(item)
        self.wait_focus(TERMINAL if item == 'Focus Terminal' else BROWSER, '%s did not give its side Focus' % item)

    def option(self, name):
        return self.s.tmux('show-options', '-wqv', '-t', self.window, name)

    def panels(self, rs=None):
        return {name for key, name in PANELS.items() if self.s.has(key, rs)}

    def wait_panels(self, expected, message):
        return self.s.wait_rows(lambda rs: self.panels(rs) == expected,
                                '%s: shows %s, not %s' % (message, sorted(self.panels()), sorted(expected)))

    # Vim Keys

    def test_g_g_goes_to_the_top_after_shift_g_goes_to_the_bottom(self):
        self.open_page('keys=G,gg')
        page = self.wait_sent()
        self.assertEqual(page['steps'], 'bottom/top', 'G did not go to the bottom, or gg to the top')

    def test_d_scrolls_most_of_a_screen(self):
        self.open_page('keys=d')
        page = self.wait_sent()
        self.assertGreater(int(page['y']), 200, 'd did not scroll the page by most of a screen')

    def test_shift_h_goes_back_and_shift_l_goes_forward(self):
        self.open_page('history&keys=H,L')
        page = self.wait_sent()
        self.assertEqual(page['steps'], 'start/second', 'H did not go back, or L did not go forward')

    @e2e('gesture:link-click')
    def test_command_click_opens_the_link_in_a_new_tab(self):
        self.open_page('link=case=opened')
        self.s.act('click', 'browser-panel', command_key=True)
        self.query = 'case=opened'
        self.wait_page(lambda page: True, 'a ⌘-click on a link did not open the link in a new Tab')
        self.query = 'link=case=opened'
        self.assertIsNotNone(self.page_state(), 'a ⌘-click on a link left its own Tab')

    def test_j_in_a_text_field_types_and_does_not_scroll(self):
        self.open_page('focus&keys=jjj')
        self.wait_sent()
        time.sleep(1)
        page = self.page_state()
        self.assertEqual((page['passed'], page['y'], page['inner']), ('3', '0', '0'),
                         'Vim Keys took j from a text field: (keys passed to the page, scrollY, inner scrollTop)')

    def test_escape_in_a_text_field_gives_up_its_focus(self):
        self.open_page('focus&escape&held&keys=jjj')
        page = self.wait_sent()
        self.assertEqual(page['active'], 'BODY', 'Escape did not take focus from the text field')
        self.assertNotEqual(page['steps'], 'top', 'j did not scroll the page after Escape left the text field')

    def test_escape_the_page_uses_keeps_focus_in_the_text_field(self):
        self.open_page('focus&pagekeys&escape&case=escape-used')
        self.wait_sent()
        time.sleep(1)
        self.assertEqual(self.page_state()['active'], 'INPUT', 'Escape left a text field although the page used the key')

    def test_escape_leaves_a_text_field_with_vim_keys_off(self):
        self.addCleanup(self.reload_config, '')
        self.reload_config('browser:\n  vim_keys: false\n')
        self.open_page('focus&escape&config=off')
        self.wait_sent()
        self.assertEqual(self.page_state()['active'], 'BODY', 'Escape did not take focus from the text field with browser.vim_keys off')

    def test_a_key_the_page_uses_does_not_scroll(self):
        self.open_page('pagekeys&keys=jjj')
        self.wait_sent()
        time.sleep(1)
        self.assertEqual(self.page_state()['y'], '0', 'j scrolled although the page used the key')


if __name__ == '__main__':
    unittest.main()
