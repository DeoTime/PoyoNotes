import datetime
import hashlib
import json
import pathlib
import plistlib
import tempfile
import unittest
import zipfile
from unittest import mock

import sign

PROFILE = {
    'TeamIdentifier': ['TEAM123456'], 'ExpirationDate': datetime.datetime(2027, 12, 27), 'ProvisionedDevices': ['an iPad'], 'DeveloperCertificates': [b'mine'],
    'Entitlements': {'application-identifier': 'TEAM123456.io.example.app', 'aps-environment': 'production', 'keychain-access-groups': ['TEAM123456.*']},
}


def app(path, bundle='io.example.app', version='1.1.0', build='39', extra=()):
    with zipfile.ZipFile(path, 'w') as file:
        file.writestr(sign.APP + 'Info.plist', plistlib.dumps({'CFBundleIdentifier': bundle, 'CFBundleShortVersionString': version, 'CFBundleVersion': build, 'CFBundleExecutable': 'OwlLuna'}))
        for name, data in extra:
            file.writestr(sign.APP + name, data)


class SignTests(unittest.TestCase):
    def test_a_profile_is_read_from_its_signed_wrapping(self):
        self.assertEqual(sign.read_profile(b'\x30\x82junk' + plistlib.dumps(PROFILE) + b'\x00more')['TeamIdentifier'], ['TEAM123456'])
        with self.assertRaises(sign.Refused):
            sign.read_profile(b'nothing')

    def test_the_app_gets_the_profiles_id_and_only_what_it_needs(self):
        self.assertEqual(sign.app_id(PROFILE), 'io.example.app')
        self.assertEqual(sign.app_id({'Entitlements': {'application-identifier': 'TEAM123456.*'}}), sign.OWN_ID)
        self.assertEqual(sign.entitlements(PROFILE), {
            'application-identifier': 'TEAM123456.io.example.app', 'com.apple.developer.team-identifier': 'TEAM123456',
            'get-task-allow': False, 'keychain-access-groups': ['TEAM123456.io.example.app']})

    def test_a_profile_that_ended_signs_nothing(self):
        sign.check_profile(PROFILE, datetime.datetime(2027, 12, 26))
        with self.assertRaises(sign.Refused):
            sign.check_profile(PROFILE, datetime.datetime(2027, 12, 27))

    def test_only_an_ad_hoc_profile_with_its_own_certificate_will_do(self):
        now = datetime.datetime(2027, 1, 1)
        for wrong in ({'ProvisionedDevices': None}, {'Entitlements': {**PROFILE['Entitlements'], 'get-task-allow': True}}):
            with self.assertRaises(sign.Refused):
                sign.check_profile({**PROFILE, **wrong}, now)
        sign.check_pair(PROFILE, b'mine')
        with self.assertRaises(sign.Refused):
            sign.check_pair(PROFILE, b'old')

    def test_only_a_newer_release_or_other_things_to_sign_with_are_signed(self):
        with tempfile.TemporaryDirectory() as name:
            out, key = pathlib.Path(name), 'a' * 64
            current = {'build': 39, 'seal': 'a', 'key': key}
            (out / key).mkdir()
            for file in ('app.ipa', 'app.plist'):
                self.assertTrue(sign.is_due(current, 39, 'a', out))
                (out / key / file).write_bytes(b'')
            self.assertTrue(sign.is_due(None, 39, 'a', out))
            self.assertTrue(sign.is_due(current, 40, 'a', out))
            self.assertTrue(sign.is_due(current, 39, 'b', out))
            self.assertFalse(sign.is_due(current, 39, 'a', out))
            self.assertFalse(sign.is_due(current, 38, 'b', out))

    def test_an_app_that_is_not_the_one_expected_is_refused(self):
        with tempfile.TemporaryDirectory() as name:
            path = pathlib.Path(name) / 'app.ipa'
            app(path)
            sign.check_app(path, 'io.example.app', '1.1.0', 39)
            for wrong in (('other', '1.1.0', 39), ('io.example.app', '1.1.1', 39), ('io.example.app', '1.1.0', 40)):
                with self.assertRaises(sign.Refused):
                    sign.check_app(path, *wrong)
            with self.assertRaises(KeyError):
                sign.check_app(path, 'io.example.app', '1.1.0', 39, b'profile')
            app(path, extra=[('embedded.mobileprovision', b'profile'), ('_CodeSignature/CodeResources', b''), ('OwlLuna', b'')])
            sign.check_app(path, 'io.example.app', '1.1.0', 39, b'profile')
            with self.assertRaises(sign.Refused):
                sign.check_app(path, 'io.example.app', '1.1.0', 39, b'another')

    def test_a_new_build_takes_the_place_of_the_old_one_which_stays_for_one_more(self):
        with tempfile.TemporaryDirectory() as name:
            out, signed = pathlib.Path(name) / 'out', pathlib.Path(name) / 'signed.ipa'
            out.mkdir()
            (out / 'kept').mkdir()
            self.assertIsNone(sign.read_current(out))
            keys = [None]
            for build in (39, 40, 41):
                signed.write_bytes(b'app %d' % build)
                self.publish(out, signed, build)
                current = sign.read_current(out)
                self.assertEqual((current['build'], current['size'], current['previous'], current['until']), (build, 6, keys[-1], '2027-12-27T00:00:00Z'))
                keys.append(current['key'])
            self.assertEqual(len(set(keys)), 4)
            self.assertEqual({path.name for path in out.iterdir()}, {'kept', 'current.json', *keys[-2:]})
            item = plistlib.loads((out / keys[-1] / 'app.plist').read_bytes())['items'][0]
            self.assertEqual(item['assets'][0]['url'], f'https://notes.example/install/{keys[-1]}/app.ipa')
            self.assertEqual(item['metadata']['bundle-identifier'], 'io.example.app')

    def test_a_full_disk_leaves_the_old_build_and_nothing_else(self):
        with tempfile.TemporaryDirectory() as name:
            out, signed = pathlib.Path(name) / 'out', pathlib.Path(name) / 'signed.ipa'
            out.mkdir()
            signed.write_bytes(b'app 39')
            self.publish(out, signed, 39)
            before = sorted(path.name for path in out.iterdir())
            with mock.patch.object(sign.shutil, 'copyfile', side_effect=OSError(28, 'full')), self.assertRaises(OSError):
                self.publish(out, signed, 40)
            self.assertEqual(sorted(path.name for path in out.iterdir()), before)
            with mock.patch.object(sign.shutil, 'disk_usage', return_value=mock.Mock(free=sign.KEEP_FREE)), self.assertRaises(sign.Refused):
                self.publish(out, signed, 40)
            self.assertEqual(sorted(path.name for path in out.iterdir()), before)
            self.assertEqual(sign.read_current(out)['build'], 39)

    def publish(self, out, signed, build):
        sign.publish(out, signed, 'io.example.app', '1.1.0', build, 'a', 'https://notes.example', PROFILE['ExpirationDate'])

    def test_what_makes_no_sense_counts_as_nothing_signed(self):
        with tempfile.TemporaryDirectory() as name:
            out = pathlib.Path(name)
            for text in ('', '[]', 'null', '{}', '{"build": 39, "key": "../x"}', '{"build": "39", "key": "%s"}' % ('a' * 64)):
                (out / 'current.json').write_text(text)
                self.assertIsNone(sign.read_current(out), text)


class WholeTests(unittest.TestCase):
    """All of it, with GitHub, openssl and zsign played by stand-ins."""

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.certs, self.out = pathlib.Path(folder.name) / 'certs', pathlib.Path(folder.name) / 'out'
        self.certs.mkdir()
        self.out.mkdir()
        (self.certs / 'Distribution.p12').write_bytes(b'p12')
        (self.certs / 'password.txt').write_text('hunter2')
        self.profile(PROFILE)
        self.build, self.digest, self.certificate, self.signs, self.commands = 39, None, b'mine', True, []
        for name, stand_in in (('fetch', self.fetch), ('run', self.run_command)):
            patch = mock.patch.object(sign, name, stand_in)
            patch.start()
            self.addCleanup(patch.stop)

    def profile(self, profile):
        # Far from its end, whenever the tests run.
        (self.certs / 'Distribution.mobileprovision').write_bytes(plistlib.dumps({**profile, 'ExpirationDate': profile.get('Ends', datetime.datetime(2999, 1, 1))}))

    def fetch(self, url, most=0):
        with tempfile.TemporaryDirectory() as name:
            path = pathlib.Path(name) / 'app.ipa'
            app(path, bundle=sign.OWN_ID, build=str(self.build))
            data = path.read_bytes()
        if url.endswith('update.json'):
            return json.dumps({'version': '1.1.0', 'build': self.build}).encode()
        if 'api.github.com' in url:
            # The time in a zip differs between two made here, so the release lists the one that is fetched next.
            self.data = data
            return json.dumps({'assets': [{'name': 'MathNotes.ipa', 'digest': self.digest or 'sha256:' + hashlib.sha256(data).hexdigest()}]}).encode()
        return self.data

    def run_command(self, *command):
        self.commands.append(command)
        target = pathlib.Path(command[command.index('-o' if command[0] == 'zsign' else '-out') + 1])
        if command[0] == 'zsign':
            profile = (self.certs / 'Distribution.mobileprovision').read_bytes() if self.signs else b'another'
            app(target, build=str(self.build), extra=[('embedded.mobileprovision', profile), ('_CodeSignature/CodeResources', b''), ('OwlLuna', b'')])
        else:
            target.write_bytes(self.certificate)

    def sign(self):
        return sign.sign_newest(self.certs, self.out, 'you/repo', 'https://notes.example')

    def test_a_release_is_signed_once_and_again_when_something_changed(self):
        self.assertEqual(self.sign()[:2], ('1.1.0', 39))
        self.assertIsNone(self.sign())
        self.profile({**PROFILE, 'Name': 'renewed'})
        self.assertEqual(self.sign()[:2], ('1.1.0', 39))
        self.assertIsNone(self.sign())
        with mock.patch.object(sign, 'FORMAT', 99):
            self.assertIsNotNone(self.sign())
        self.build = 40
        self.assertEqual(self.sign()[1], 40)
        zsign = [command for command in self.commands if command[0] == 'zsign'][-1]
        self.assertTrue(zsign[zsign.index('-t') + 1])
        self.assertFalse([command for command in self.commands if 'hunter2' in ' '.join(command)])

    def test_nothing_is_offered_when_something_is_wrong(self):
        def digest(): self.digest = 'sha256:' + '0' * 64
        def certificate(): self.certificate = b'old'
        def signed(): self.signs = False
        def ended(): self.profile({**PROFILE, 'Ends': datetime.datetime(2020, 1, 1)})
        for spoil in (digest, certificate, signed, ended):
            with self.subTest(spoil.__name__):
                self.digest, self.certificate, self.signs = None, b'mine', True
                self.profile(PROFILE)
                spoil()
                with self.assertRaises(sign.Refused):
                    self.sign()
                self.assertEqual(list(self.out.iterdir()), [])

    def test_it_asks_less_often_while_something_is_wrong(self):
        answers, pauses, lines = [sign.Refused('no')] * 5 + [None], [], []
        def pause(seconds):
            pauses.append(seconds)
            if len(pauses) == 6:
                raise KeyboardInterrupt
        with mock.patch.object(sign, 'sign_newest', side_effect=answers), mock.patch.object(sign.time, 'sleep', pause), mock.patch.object(sign.os, 'umask'), \
                mock.patch.dict(sign.os.environ, {'REPO': 'you/repo', 'ORIGIN': 'https://notes.example'}), mock.patch('builtins.print', lines.append), self.assertRaises(KeyboardInterrupt):
            sign.main()
        self.assertEqual(pauses, [600, 1200, 2400, 3600, 3600, 300])
        self.assertEqual(len(lines), 1)


if __name__ == '__main__':
    unittest.main()
