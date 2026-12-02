from contextlib import redirect_stdout
from datetime import datetime, timedelta, timezone
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
from types import SimpleNamespace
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
        TEAM, BUNDLE, DEVICES, FINGERPRINT, 'cos://private-1250000000/ios-signing',
        'ap-beijing', 'test-secret-id', 'test-secret-key',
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
              patch.object(signing, 'shared_profiles', return_value=sources),
              patch.object(signing.subprocess, 'run', side_effect=decode_profile),
              patch.object(signing, 'validate_certificate'),
              patch.object(signing, 'build_device') as build,
              redirect_stdout(io.StringIO())):
            self.assertEqual(signing.main(), 0)
        build.assert_called_once()
        self.assertEqual(build.call_args.args[1].devices, frozenset({'DEVICE-A'}))
        self.assertEqual(set(build.call_args.args[2]), set(signing.TARGETS))

    def test_cos_profiles_are_read_as_one_complete_object(self):
        packet = io.BytesIO()
        sources = {target: profile(target, 3) for target in signing.TARGETS}
        with zipfile.ZipFile(packet, 'w') as archive:
            for target, data in sources.items():
                archive.writestr(f'{target}.mobileprovision', data)
        with patch.object(signing, 'cos_read', return_value=packet.getvalue()) as read:
            self.assertCountEqual(signing.shared_profiles(self.settings), sources.values())
            read.assert_called_once_with(self.settings, 'profiles.zip')
        with zipfile.ZipFile(packet, 'a') as archive:
            archive.writestr('identity.p12', b'not a profile')
        with patch.object(signing, 'cos_read', return_value=packet.getvalue()):
            with self.assertRaises(signing.SigningError):
                signing.shared_profiles(self.settings)

    def test_cos_download_reads_binary_response_body(self):
        data = b'\x00\x01\xff'
        body = SimpleNamespace(get_raw_stream=lambda: io.BytesIO(data))
        with patch.object(signing, 'cos_request', return_value={'Body': body}) as request:
            self.assertEqual(signing.cos_read(self.settings, 'identity.p12'), data)
        request.assert_called_once_with(
            self.settings, 'get_object', Bucket='private-1250000000',
            Key=f'ios-signing/{TEAM}/{BUNDLE}/{FINGERPRINT}/identity.p12',
        )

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
        for build_status, upload_status in ((0, 0), (65, 0), (0, 1)):
            with self.subTest(build_status=build_status, upload_status=upload_status), tempfile.TemporaryDirectory() as directory:
                commands = []
                uploads = []

                def run(command, *, check):
                    commands.append(command)
                    if command[0] != 'xcodebuild':
                        return
                    if build_status:
                        raise subprocess.CalledProcessError(build_status, command)
                    derived_data = Path(command[command.index('-derivedDataPath') + 1])
                    app = derived_data / 'Build/Products/Debug-iphoneos/Yearly.app'
                    for target in ('YearlyShare', 'YearlyAction'):
                        (app / 'PlugIns' / f'{target}.appex').mkdir(parents=True)
                    (app / 'Info.plist').write_bytes(plistlib.dumps({
                        'CFBundleIdentifier': BUNDLE,
                        'CFBundleShortVersionString': '1.2',
                        'CFBundleVersion': '345',
                    }))

                def request(settings, action, **params):
                    self.assertEqual(settings, self.settings)
                    self.assertEqual(action, 'put_object')
                    uploads.append(params)
                    if upload_status:
                        raise signing.SigningError('COS upload failed')

                root = Path(directory)
                stdout = io.StringIO()
                with (patch.object(signing, 'BUILD_ROOT', root),
                      patch.object(signing.subprocess, 'run', side_effect=run),
                      patch.object(signing.subprocess, 'check_output', side_effect=['a' * 40 + '\n', '']),
                      patch.object(signing, 'cos_request', side_effect=request),
                      patch.dict(os.environ, {'YEARLY_DEVICE_CONFIGURATION': 'Debug'}),
                      redirect_stdout(stdout)):
                    if build_status or upload_status:
                        failure = subprocess.CalledProcessError if build_status else signing.SigningError
                        with self.assertRaises(failure):
                            signing.build_device('DEVICE-A', self.settings, profiles, FINGERPRINT, root)
                        self.assertNotIn('Built:', stdout.getvalue())
                        self.assertEqual(list(root.glob('Debug-*')), [])
                    else:
                        signing.build_device('DEVICE-A', self.settings, profiles, FINGERPRINT, root)

                build = commands[0]
                self.assertIn('CODE_SIGNING_ALLOWED=NO', build)
                self.assertIn(f'DEVELOPMENT_TEAM={TEAM}', build)
                self.assertIn(f'YEARLY_APP_BUNDLE_ID={BUNDLE}', build)
                self.assertEqual(build[build.index('-destination') + 1], 'id=DEVICE-A')
                self.assertNotIn('-allowProvisioningUpdates', build)
                self.assertNotIn('-allowProvisioningDeviceRegistration', build)
                if build_status:
                    self.assertEqual(len(commands), 1)
                    self.assertEqual(uploads, [])
                    continue
                verify = commands[-1]
                self.assertEqual(verify[1:4], ['--verify', '--deep', '--strict'])
                upload, = uploads
                self.assertEqual(upload['Bucket'], 'private-1250000000')
                self.assertRegex(upload['Key'], rf'ios-signing/{TEAM}/{BUNDLE}/{FINGERPRINT}/builds/.+\.zip$')
                self.assertEqual(upload['ACL'], 'private')
                self.assertEqual(upload['ServerSideEncryption'], 'AES256')
                self.assertEqual(upload['ForbidOverwrite'], 'true')
                self.assertTrue(upload['EnableMD5'])
                if upload_status:
                    continue
                signs = commands[1:4]
                self.assertEqual([Path(cmd[-1]).name for cmd in signs], ['YearlyShare.appex', 'YearlyAction.appex', 'Yearly.app'])
                for cmd, target in zip(signs, ('YearlyShare', 'YearlyAction', 'Yearly')):
                    self.assertEqual(cmd[cmd.index('--sign') + 1], FINGERPRINT)
                    self.assertEqual((Path(cmd[-1]) / 'embedded.mobileprovision').read_bytes(), profiles[target].data)
                    entitlements = plistlib.loads(Path(cmd[cmd.index('--entitlements') + 1]).read_bytes())
                    self.assertEqual(entitlements['keychain-access-groups'], [f'{TEAM}.{BUNDLE}'])
                with zipfile.ZipFile(io.BytesIO(upload['Body'])) as archive:
                    self.assertCountEqual(archive.namelist(), ['build.json', *(f'{t}.mobileprovision' for t in profiles)])
                    for target, selected in profiles.items():
                        self.assertEqual(archive.read(f'{target}.mobileprovision'), selected.data)
                    build = json.loads(archive.read('build.json'))
                    self.assertEqual(build['git_commit'], 'a' * 40)
                    self.assertEqual(build['build_number'], '345')
                    self.assertEqual(build['destination'], 'DEVICE-A')
                    self.assertEqual(build['certificate_sha1'], FINGERPRINT)
                    self.assertEqual(build['identity'], signing.cos_object(self.settings, 'identity.p12'))
                    self.assertEqual(build['profiles']['YearlyAction']['uuid'], profiles['YearlyAction'].uuid)
                self.assertIn('Built:', stdout.getvalue())


if __name__ == '__main__':
    unittest.main()
