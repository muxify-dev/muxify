"""The Update Button and the Update Popover against a feed that the suite serves over http from its run directory.

MUXIFY_UPDATE_FEED_URL turns the updater on in the Debug app, which carries the test public key, and points it at
this feed. The Debug app is build 1, so a feed item of build 2 is newer and one of build 1 is not. `Update` runs the
app with `update.check: false`, so no background check races its checks: they start Check for Updates from the
Commands palette or the app menu, open the popover with the button's press, and answer with the popover's buttons.
One row turns background checks on in the Config, as a launch with the default Config does: the background check
shows the Update Button by itself without taking Focus. They never press the notes link, which would open a browser.
Only one row presses Install and Relaunch, on a zip that is not signed with the app's key, which Sparkle refuses
before it installs: an install that went through would quit the app, start a new copy and take Focus.

Run from the repo root after `make build`:
    python3 -m unittest -v scripts.verify.suites.update
"""

import hashlib
import http.server
import os
import plistlib
import re
import subprocess
import threading
import time
import unittest

from scripts.verify.sandbox import Sandbox, e2e, wait

RELEASE_NOTES = 'https://github.com/muxify-dev/muxify/releases/tag/v0.2.0'
SIZE = 12345678
RELEASED = 'Wed, 11 Nov 2026 09:30:00 +0000'


def feed(build, version, link, enclosure='http://127.0.0.1:1/Muxify.zip', size=SIZE):
    """A one-item appcast as scripts/write-feed.py writes it. Its signature is 64 zero bytes, which no key made, so
    Sparkle refuses its zip; only the wrongly signed zip's check downloads it."""
    return ('<?xml version="1.0" encoding="utf-8"?>\n'
            '<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">\n'
            '<channel><title>Muxify</title><item>\n'
            '<title>%(version)s</title><pubDate>%(date)s</pubDate><link>%(link)s</link>\n'
            '<sparkle:version>%(build)s</sparkle:version>\n'
            '<sparkle:shortVersionString>%(version)s</sparkle:shortVersionString>\n'
            '<sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>\n'
            '<enclosure url="%(enclosure)s" length="%(size)d" type="application/octet-stream"'
            ' sparkle:edSignature="%(signature)s"/>\n'
            '</item></channel></rss>\n') % dict(version=version, date=RELEASED, link=link, build=build, size=size,
                                                enclosure=enclosure, signature='A' * 86 + '==')


def front_app():
    """The bundle id of the app in front, which a check must leave in front."""
    front = subprocess.run(['lsappinfo', 'front'], capture_output=True, text=True).stdout.strip()
    info = subprocess.run(['lsappinfo', 'info', '-only', 'bundleid', front], capture_output=True, text=True).stdout
    match = re.search(r'"CFBundleIdentifier"="([^"]*)"', info)
    return match.group(1) if match else None


# Each check and its result go to the Diagnostics log, which is off by default.
DIAGNOSTICS = 'diagnostics:\n  enabled: true\n'


def start_app(test_class, name, config):
    """A Sandbox app on its own feed, with Diagnostics on and `config` as the rest of its Config."""
    test_class.s = s = Sandbox(name)
    test_class.addClassCleanup(s.teardown)
    test_class.feed = FeedServer()
    test_class.feed.start()
    test_class.addClassCleanup(test_class.feed.stop)
    (s.root/'config/muxify/config.yaml').write_text(DIAGNOSTICS + config)
    s.app_env['MUXIFY_UPDATE_FEED_URL'] = test_class.feed.url
    s.tmux('new-session', '-d', '-s', 'update', '-c', str(s.root), '/bin/sh')
    test_class.front = front_app()
    s.launch()


def log_text(s):
    return ''.join(path.read_text(errors='replace') for path in sorted((s.root/'logs').glob('muxify-*.log')))


def wrongly_signed_zip(folder, bundle_id):
    """A zip of a Muxify.app of build 2 that the feed's signature does not match. A random file makes it big
    enough that the download shows its progress while the server sends it slowly."""
    app = folder/'zip'/'Muxify.app'
    (app/'Contents/MacOS').mkdir(parents=True, exist_ok=True)
    with open(app/'Contents/Info.plist', 'wb') as f:
        plistlib.dump(dict(CFBundleIdentifier=bundle_id, CFBundleName='Muxify', CFBundleExecutable='MuxifyApp',
                           CFBundlePackageType='APPL', CFBundleVersion='2', CFBundleShortVersionString='0.2.0'), f)
    executable = app/'Contents/MacOS/MuxifyApp'
    executable.write_text('#!/bin/sh\nexit 0\n')
    executable.chmod(0o755)
    (app/'Contents/Resources').mkdir(exist_ok=True)
    (app/'Contents/Resources/padding').write_bytes(os.urandom(2 * 1024 * 1024))
    archive = folder/'Muxify-wrongly-signed.zip'
    subprocess.run(['ditto', '-c', '-k', '--keepParent', str(app), str(archive)], check=True)
    return archive.read_bytes()


class FeedServer:
    """Serves the feed on one port. `stop` makes it unreachable, and `start` serves it again on the same port."""

    def __init__(self):
        self.text = feed(2, '0.2.0', RELEASE_NOTES)
        self.delay = 0
        self.requests = 0
        # The zip at /Muxify.zip, sent in 64 KB pieces a tenth of a second apart.
        self.zip = b''
        self.zip_requests = 0
        self.port = 0
        self.server = None

    def start(self):
        owner = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                if self.path == '/Muxify.zip':
                    return self.send_zip()
                owner.requests += 1
                time.sleep(owner.delay)
                body = owner.text.encode()
                self.send_response(200)
                self.send_header('Content-Type', 'application/xml')
                self.send_header('Content-Length', str(len(body)))
                self.send_header('Cache-Control', 'no-store')
                self.end_headers()
                self.wfile.write(body)

            def send_zip(self):
                owner.zip_requests += 1
                self.send_response(200)
                self.send_header('Content-Type', 'application/zip')
                self.send_header('Content-Length', str(len(owner.zip)))
                self.end_headers()
                piece = 64 * 1024
                for start in range(0, len(owner.zip), piece):
                    self.wfile.write(owner.zip[start:start + piece])
                    self.wfile.flush()
                    time.sleep(0.1)

            def log_message(self, *_):
                pass

        self.server = http.server.ThreadingHTTPServer(('127.0.0.1', self.port), Handler)
        self.port = self.server.server_address[1]
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def stop(self):
        if self.server:
            self.server.shutdown()
            self.server.server_close()
            self.server = None

    @property
    def url(self):
        return 'http://127.0.0.1:%d/feed.xml' % self.port

    @property
    def zip_url(self):
        return 'http://127.0.0.1:%d/Muxify.zip' % self.port


class Update(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        start_app(cls, __name__.rsplit('.', 1)[-1], 'update:\n  check: false\n')

    def setUp(self):
        if self.feed.server is None:
            self.feed.start()
        self.feed.text = feed(2, '0.2.0', RELEASE_NOTES)
        self.feed.delay = 0
        self.hide_button()

    # helpers

    def button(self, rs=None):
        return self.s.row('update-button', rs).get('accessibilityLabel')

    def wait_button(self, text, seconds=20):
        return self.s.wait_rows(lambda rs: self.button(rs) == text,
                                lambda: 'the Update Button does not show %r: it shows %r' % (text, self.button()), seconds)

    def wait_hidden(self, seconds=10):
        self.s.wait_rows(lambda rs: not self.s.has('update-button', rs),
                         lambda: 'the Update Button still shows %r' % self.button(), seconds)

    def hide_button(self):
        """Ends what the button shows from an earlier check, as the user would."""
        text = self.button()
        if text is None:
            return
        if text == 'No Updates Available':
            self.s.act('press', 'update-button')
        elif text.startswith('Update Available') or text == 'Update Failed':
            self.open_popover()
            self.s.act('press', 'update-later' if text != 'Update Failed' else 'update-ok')
        self.wait_hidden(seconds=20)

    def open_popover(self):
        # A press on the button while its popover is open closes it.
        if not self.s.has('update-popover'):
            self.s.act('press', 'update-button')
        return self.s.wait_rows(lambda rs: self.s.has('update-popover', rs), 'the Update Popover did not open')

    def log_text(self):
        return log_text(self.s)

    # checks

    @e2e('seam:sparkle')
    def test_sparkle_checks_a_real_feed_and_an_install_that_fails_says_so(self):
        rows = [
            ('a check from the Command shows Checking, then the update', self.the_command_shows_checking_then_the_update_available),
            ('a background check shows the update with no user action', self.a_background_check_shows_the_update_with_no_user_action),
            ('Install and Relaunch on a wrongly signed zip shows the download, then Update Failed',
             self.install_and_relaunch_on_a_wrongly_signed_zip_shows_the_download_then_update_failed),
        ]
        for name, row in rows:
            with self.subTest(name):
                try:
                    self.setUp()
                    row()
                finally:
                    self.doCleanups()

    def the_command_shows_checking_then_the_update_available(self):
        # The feed answers late, so the check lasts long enough to see.
        self.feed.delay = 3
        self.s.run_command('Check for Updates')
        self.wait_button('Checking for Updates…', seconds=10)
        self.wait_button('Update Available: 0.2.0')

    def a_background_check_shows_the_update_with_no_user_action(self):
        """The Config turns background checks on, as at a launch with the default Config: Sparkle's background
        driver finds the update. A version that no check skipped, so the skip check's answer does not hide it."""
        self.feed.text = feed(3, '0.3.0', RELEASE_NOTES)
        config = self.s.root/'config/muxify/config.yaml'
        checks_off = config.read_text()
        self.addCleanup(self.s.press_menu_item, 'Reload Config')
        self.addCleanup(config.write_text, checks_off)
        responders = self.s.driver('responder')['responders']
        logged = self.log_text()
        config.write_text(DIAGNOSTICS)
        self.s.press_menu_item('Reload Config')
        shown = []
        self.s.wait_rows(lambda rs: shown.append(self.button(rs)) or shown[-1] == 'Update Available: 0.3.0',
                         lambda: 'the Update Button does not show the update: it showed %r' % sorted(set(shown), key=str), 20)
        self.assertNotIn('Checking for Updates…', shown, 'a background check showed Checking')
        time.sleep(1)  # absence: a background check opens no popover and moves no Focus
        self.assertFalse(self.s.has('update-popover'), 'a background check opened the Update Popover')
        self.assertEqual(self.s.driver('responder')['responders'], responders, 'a background check moved Focus')
        self.assertEqual(front_app(), self.front, 'a background check brought an app to the front')
        log = self.log_text()[len(logged):]
        self.assertIn('update: background check, stable channel', log)
        self.assertIn('update: found 0.3.0 (build 3), background check', log)
        self.assertNotIn('asked by the user', log)

    def wait_for_the_installer_to_end(self):
        """Sparkle's installer refuses the zip, and its launchd jobs, `<bundle id>-sparkle-updater` and
        `-sparkle-progress`, can end after the app shows Update Failed. A check while a job is there finds the installer,
        tries to resume it, and fails with "Failed to resume installing update" (Sparkle error 1004). So the next
        check waits until launchd has neither job."""
        prefix = self.s.bundle_id + '-sparkle-'
        wait(lambda: prefix not in subprocess.run(['launchctl', 'list'], capture_output=True, text=True).stdout,
             'Sparkle\'s installer jobs %s* did not end' % prefix, seconds=20)

    def install_and_relaunch_on_a_wrongly_signed_zip_shows_the_download_then_update_failed(self):
        self.addCleanup(self.wait_for_the_installer_to_end)
        self.feed.zip_requests = 0
        self.feed.zip = wrongly_signed_zip(self.s.root/'wrongly-signed', self.s.bundle_id)
        self.feed.text = feed(2, '0.2.0', RELEASE_NOTES, enclosure=self.feed.zip_url, size=len(self.feed.zip))
        installed = {path: hashlib.sha256((self.s.app/path).read_bytes()).hexdigest()
                     for path in ('Contents/Info.plist', 'Contents/MacOS/MuxifyApp')}
        pid = self.s.pid
        logged = self.log_text()
        self.s.run_command('Check for Updates')
        self.wait_button('Update Available: 0.2.0')
        time.sleep(1)  # absence: nothing downloads before Install and Relaunch
        self.assertEqual(self.feed.zip_requests, 0, 'the zip downloaded before Install and Relaunch')
        self.open_popover()
        self.s.act('press', 'update-install')
        progress = self.s.wait_rows(lambda rs: (self.button(rs) or '').startswith('Downloading'),
                                    lambda: 'the Update Button shows no download: it shows %r' % self.button(), 20)
        self.assertRegex(self.button(progress), r'^Downloading(: \d{1,3}%|…)$')
        self.wait_button('Update Failed', seconds=60)
        rs = self.open_popover()
        message = self.s.row('update-failure-message', rs)
        self.assertIn('improperly signed', message.get('accessibilityValue') or message.get('accessibilityLabel') or '',
                      message)
        self.assertTrue(self.s.has('update-ok', rs) and self.s.has('update-retry', rs), 'the popover has no OK and Retry')
        self.assertEqual(self.feed.zip_requests, 1)
        # Nothing is installed, and the app keeps running in its own process.
        self.assertEqual({path: hashlib.sha256((self.s.app/path).read_bytes()).hexdigest() for path in installed},
                         installed, 'the update changed the app')
        self.assertEqual(self.s.pid, pid)
        os.kill(pid, 0)
        self.s.act('press', 'update-ok')
        self.wait_hidden()
        log = self.log_text()[len(logged):]
        for line in ('update: install and relaunch 0.2.0 (build 2)', 'update: downloading 0.2.0 (build 2)',
                     'update: failed: The update is improperly signed'):
            self.assertIn(line, log)
        self.assertNotIn('update: installed', log)


    def test_the_popover_shows_the_version_size_release_date_and_release_notes(self):
        self.s.press_menu_item('Check for Updates…')
        self.wait_button('Update Available: 0.2.0')
        rs = self.open_popover()
        values = {key: self.s.row(key, rs).get('accessibilityValue') for key in ('update-version', 'update-size', 'update-released')}
        self.assertEqual(values['update-version'], '0.2.0', values)
        self.assertRegex(values['update-size'] or '', r'^12[.,]3 MB$', values)
        self.assertRegex(values['update-released'] or '', r'2026', values)
        notes = self.s.row('update-notes', rs)
        self.assertEqual((notes.get('accessibilityLabel'), notes.get('accessibilityValue')), ('View Release Notes', RELEASE_NOTES))
        titles = {key: self.s.row(key, rs).get('accessibilityTitle') or self.s.row(key, rs).get('accessibilityLabel')
                  for key in ('update-skip', 'update-later', 'update-install')}
        self.assertEqual(titles, {'update-skip': 'Skip', 'update-later': 'Later', 'update-install': 'Install and Relaunch'})

    def test_skip_hides_the_button_and_check_for_updates_still_shows_the_skipped_version(self):
        self.s.press_menu_item('Check for Updates…')
        self.wait_button('Update Available: 0.2.0')
        self.open_popover()
        self.s.act('press', 'update-skip')
        self.wait_hidden()
        self.assertIn('update: skipped 0.2.0 (build 2)', self.log_text())
        self.s.run_command('Check for Updates')
        self.wait_button('Update Available: 0.2.0')

    def test_an_unreachable_feed_shows_update_failed_and_retry_checks_again(self):
        self.feed.stop()
        self.s.run_command('Check for Updates')
        self.wait_button('Update Failed')
        rs = self.open_popover()
        self.assertTrue(self.s.row('update-failure-message', rs).get('accessibilityValue')
                        or self.s.row('update-failure-message', rs).get('accessibilityLabel'),
                        'the Update Popover shows no message: %s' % self.s.row('update-failure-message', rs))
        self.assertTrue(self.s.has('update-ok', rs) and self.s.has('update-retry', rs), 'the popover has no OK and Retry')
        self.feed.start()
        requests = self.feed.requests
        self.s.act('press', 'update-retry')
        self.wait_button('Update Available: 0.2.0')
        self.assertGreater(self.feed.requests, requests, 'Retry did not read the feed again')


if __name__ == '__main__':
    unittest.main()
