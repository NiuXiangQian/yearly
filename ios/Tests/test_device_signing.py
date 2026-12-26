from contextlib import redirect_stdout
from datetime import datetime, timedelta, timezone
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import plistlib
import shlex
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile


spec = importlib.util.spec_from_file_location(
    'device_signing', Path(__file__).resolve().parents[1] / 'scripts/device-signing.py',
)
signing = importlib.util.module_from_spec(spec)
spec.loader.exec_module(signing)

TEAM = 'TESTTEAM'
BUNDLE = 'test.yearly.app'
DEVICES = frozenset({'DEVICE-A', 'DEVICE-B'})
CERTIFICATE = b'primary development certificate'
FINGERPRINT = hashlib.sha1(CERTIFICATE).hexdigest().upper()
OTHER_CERTIFICATE = b'different Mac development certificate'
OTHER_FINGERPRINT = hashlib.sha1(OTHER_CERTIFICATE).hexdigest().upper()


def profile(target, days, devices=DEVICES, certificate=CERTIFICATE):
    return plistlib.dumps({
        'UUID': f'{target}-{days}-{len(devices)}',
        'ExpirationDate': datetime.now(timezone.utc).replace(tzinfo=None) + timedelta(days=days),
        'TeamIdentifier': [TEAM],
        'ProvisionedDevices': sorted(devices),
        'DeveloperCertificates': [certificate],
        'Entitlements': {
            'application-identifier': f'{TEAM}.{BUNDLE}{signing.TARGETS[target]}',
            'com.apple.developer.team-identifier': TEAM,
            'get-task-allow': True,
            'keychain-access-groups': [f'{TEAM}.*'],
        },
    })


def decode_profile(command, *, input, **kwargs):
    return subprocess.CompletedProcess(command, 0, stdout=input)


class DeviceSigningTests(unittest.TestCase):
    settings = signing.Settings(
        TEAM, BUNDLE, DEVICES, FINGERPRINT, 'signing-server', '/private/ssh.conf',
    )

    def test_newer_profile_for_one_phone_or_other_certificate_does_not_replace_shared_set(self):
        sources = [profile(target, 3) for target in signing.TARGETS]
        sources += [profile('Yearly', 6, {'DEVICE-A'}), profile('YearlyShare', 6, certificate=OTHER_CERTIFICATE)]
        sources += [profile('YearlyAction', -1)]
        with patch.object(signing.subprocess, 'run', side_effect=decode_profile):
            fingerprint, profiles = signing.select_profiles(self.settings, {FINGERPRINT, OTHER_FINGERPRINT}, sources)
        self.assertEqual(fingerprint, FINGERPRINT)
        self.assertEqual({p.uuid for p in profiles.values()}, {f'{target}-3-2' for target in signing.TARGETS})

    def test_incomplete_shared_set_fails_before_build(self):
        sources = [profile('Yearly', 3), profile('YearlyShare', 3), profile('YearlyAction', 5, {'DEVICE-B'})]
        with patch.object(signing.subprocess, 'run', side_effect=decode_profile):
            with self.assertRaises(signing.SigningError):
                signing.select_profiles(self.settings, {FINGERPRINT}, sources)

    def test_device_build_accepts_profiles_covering_only_the_requested_phone(self):
        sources = [profile(target, 3, {'DEVICE-A'}) for target in signing.TARGETS]
        with (patch.object(sys, 'argv', ['device-signing.py', 'device', 'device-a']),
              patch.object(signing.Settings, 'load', return_value=self.settings),
              patch.object(signing, 'installed_identities', return_value={FINGERPRINT}),
              patch.object(signing, 'server_exchange'),
              patch.object(signing, 'shared_profiles', return_value=sources),
              patch.object(signing.subprocess, 'run', side_effect=decode_profile),
              patch.object(signing, 'validate_certificate'),
              patch.object(signing, 'build_device') as build,
              redirect_stdout(io.StringIO())):
            self.assertEqual(signing.main(), 0)
        build.assert_called_once()
        self.assertEqual(build.call_args.args[1].devices, frozenset({'DEVICE-A'}))
        self.assertEqual(set(build.call_args.args[2]), set(signing.TARGETS))

    def test_server_profiles_are_read_as_one_complete_object(self):
        packet = io.BytesIO()
        sources = {target: profile(target, 3) for target in signing.TARGETS}
        with zipfile.ZipFile(packet, 'w') as archive:
            for target, data in sources.items():
                archive.writestr(f'{target}.mobileprovision', data)
        with patch.object(signing, 'server_exchange', return_value=packet.getvalue()) as read:
            self.assertCountEqual(signing.shared_profiles(self.settings), sources.values())
            read.assert_called_once_with(self.settings, 'get', 'profiles.zip')
        with zipfile.ZipFile(packet, 'a') as archive:
            archive.writestr('identity.p12', b'not a profile')
        with patch.object(signing, 'server_exchange', return_value=packet.getvalue()):
            with self.assertRaises(signing.SigningError):
                signing.shared_profiles(self.settings)

    def test_server_download_uses_strict_ssh_and_preserves_binary_data(self):
        data = bytes((0, 1, 255))
        with patch.object(signing.subprocess, 'run', return_value=subprocess.CompletedProcess([], 0, stdout=data)) as run:
            self.assertEqual(signing.server_exchange(self.settings, 'get', 'identity.p12'), data)
        command, = run.call_args.args
        self.assertIn('StrictHostKeyChecking=yes', command)
        self.assertEqual(command[-4:], ['-F', '/private/ssh.conf', 'signing-server',
                                       f'sudo -n -u yearly-ios-signing /usr/local/bin/yearly-ios-signing '
                                       f'get {TEAM}/{BUNDLE}/{FINGERPRINT}/identity.p12'])

    def test_store_rejects_other_paths_and_preserves_immutable_records(self):
        script = Path(signing.__file__).with_name('signing-store.py')
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            def call(command, data=b''):
                code = ("from pathlib import Path; import runpy, sys; "
                        "store = runpy.run_path(sys.argv[1]); "
                        "raise SystemExit(store['main'](Path(sys.argv[2]), sys.argv[3:]))")
                return subprocess.run([sys.executable, '-c', code, str(script), str(root), *shlex.split(command)],
                                      input=data, capture_output=True)

            identity = signing.server_key(self.settings, 'identity.p12')
            record = signing.server_key(self.settings, 'builds/test.zip')
            profiles = signing.server_key(self.settings, 'profiles.zip')
            for name in (identity, record, profiles):
                self.assertEqual(call(f'put {name}', b'original').returncode, 0)
                self.assertEqual(call(f'put {name}', b'original').returncode, 0)
                self.assertEqual(call(f'has {name}').returncode, 0)
                self.assertEqual(call(f'get {name}').stdout, b'original')
                self.assertEqual((root / name).stat().st_mode & 0o777, 0o600)
            self.assertNotEqual(call(f'put {identity}', b'other key').returncode, 0)
            self.assertNotEqual(call(f'put {record}', b'other record').returncode, 0)
            self.assertEqual(call(f'put {profiles}', b'new profiles').returncode, 0)
            self.assertEqual(call(f'get {profiles}').stdout, b'new profiles')
            self.assertNotEqual(call(f'get {TEAM}/{BUNDLE}/{FINGERPRINT}/../identity.p12').returncode, 0)
            self.assertNotEqual(call('whoami').returncode, 0)

    def test_revoked_identity_is_never_selected(self):
        output = f'  1) {FINGERPRINT} "Apple Development: test" (CSSMERR_TP_CERT_REVOKED)\n'
        output += f'  2) {OTHER_FINGERPRINT} "Apple Development: other"\n'
        with patch.object(signing.subprocess, 'check_output', return_value=output):
            with self.assertRaises(signing.SigningError):
                signing.installed_identities(self.settings)

    def test_build_signs_all_bundles_with_one_certificate_and_never_changes_portal_signing(self):
        with patch.object(signing.subprocess, 'run', side_effect=decode_profile):
            _, profiles = signing.select_profiles(
                self.settings, {FINGERPRINT}, [profile(target, 3) for target in signing.TARGETS],
            )
        cases = (('Debug', '0', 0, 0), ('Debug', '0', 65, 0), ('Debug', '0', 0, 1),
                 ('Release', '0', 0, 0), ('Release', '1', 0, 0), ('Release', '1', 0, 1))
        for configuration, without_phone, build_status, upload_status in cases:
            with self.subTest(case=(configuration, without_phone, build_status, upload_status)), tempfile.TemporaryDirectory() as directory:
                commands = []
                uploads = []

                def run(command, *, check):
                    commands.append(command)
                    if command[0] != 'xcodebuild':
                        return
                    if build_status:
                        raise subprocess.CalledProcessError(build_status, command)
                    derived_data = Path(command[command.index('-derivedDataPath') + 1])
                    app = derived_data / f'Build/Products/{configuration}-iphoneos/Yearly.app'
                    for target in ('YearlyShare', 'YearlyAction'):
                        (app / 'PlugIns' / f'{target}.appex').mkdir(parents=True)
                    (app / 'Info.plist').write_bytes(plistlib.dumps({
                        'CFBundleIdentifier': BUNDLE,
                        'CFBundleShortVersionString': '1.2',
                        'CFBundleVersion': '345',
                    }))

                def request(settings, action, key, data=None):
                    self.assertEqual(settings, self.settings)
                    self.assertEqual(action, 'put')
                    uploads.append((key, data))
                    if upload_status:
                        raise signing.SigningError('Signing store upload failed')

                root = Path(directory)
                stdout = io.StringIO()
                with (patch.object(signing, 'BUILD_ROOT', root),
                      patch.object(signing.subprocess, 'run', side_effect=run),
                      patch.object(signing.subprocess, 'check_output', side_effect=['a' * 40 + '\n', '']),
                      patch.object(signing, 'server_exchange', side_effect=request),
                      patch.dict(os.environ, {'YEARLY_DEVICE_CONFIGURATION': configuration,
                                              'YEARLY_BUILD_WITHOUT_PHONE': without_phone}),
                      redirect_stdout(stdout)):
                    if build_status or upload_status:
                        failure = subprocess.CalledProcessError if build_status else signing.SigningError
                        with self.assertRaises(failure):
                            signing.build_device('DEVICE-A', self.settings, profiles, FINGERPRINT, root)
                        self.assertNotIn('Built:', stdout.getvalue())
                        self.assertEqual(list(root.glob(f'{configuration}-*')), [])
                    else:
                        signing.build_device('DEVICE-A', self.settings, profiles, FINGERPRINT, root)

                build = commands[0]
                self.assertIn('CODE_SIGNING_ALLOWED=NO', build)
                self.assertIn(f'DEVELOPMENT_TEAM={TEAM}', build)
                self.assertIn(f'YEARLY_APP_BUNDLE_ID={BUNDLE}', build)
                expected = 'generic/platform=iOS' if without_phone == '1' else 'id=DEVICE-A'
                self.assertEqual(build[build.index('-destination') + 1], expected)
                self.assertNotIn('-allowProvisioningUpdates', build)
                self.assertNotIn('-allowProvisioningDeviceRegistration', build)
                if build_status:
                    self.assertEqual(len(commands), 1)
                    self.assertEqual(uploads, [])
                    continue
                verify = commands[-1]
                self.assertEqual(verify[1:4], ['--verify', '--deep', '--strict'])
                (key, data), = uploads
                self.assertRegex(key, rf'builds/.+\.zip$')
                if upload_status:
                    continue
                signs = commands[1:4]
                self.assertEqual([Path(cmd[-1]).name for cmd in signs], ['YearlyShare.appex', 'YearlyAction.appex', 'Yearly.app'])
                for cmd, target in zip(signs, ('YearlyShare', 'YearlyAction', 'Yearly')):
                    self.assertEqual(cmd[cmd.index('--sign') + 1], FINGERPRINT)
                    self.assertEqual((Path(cmd[-1]) / 'embedded.mobileprovision').read_bytes(), profiles[target].data)
                    entitlements = plistlib.loads(Path(cmd[cmd.index('--entitlements') + 1]).read_bytes())
                    self.assertEqual(entitlements['keychain-access-groups'], [f'{TEAM}.{BUNDLE}'])
                with zipfile.ZipFile(io.BytesIO(data)) as archive:
                    self.assertCountEqual(archive.namelist(), ['build.json', *(f'{t}.mobileprovision' for t in profiles)])
                    for target, selected in profiles.items():
                        self.assertEqual(archive.read(f'{target}.mobileprovision'), selected.data)
                    build = json.loads(archive.read('build.json'))
                    self.assertEqual(build['git_commit'], 'a' * 40)
                    self.assertEqual(build['build_number'], '345')
                    self.assertEqual(build['configuration'], configuration)
                    self.assertEqual(build['destination'], 'DEVICE-A')
                    self.assertEqual(build['certificate_sha1'], FINGERPRINT)
                    self.assertEqual(build['identity'], signing.server_key(self.settings, 'identity.p12'))
                    self.assertEqual(build['profiles']['YearlyAction']['uuid'], profiles['YearlyAction'].uuid)
                self.assertIn('Built:', stdout.getvalue())


if __name__ == '__main__':
    unittest.main()
