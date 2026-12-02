# /// script
# requires-python = ">=3.10"
# dependencies = ["cos-python-sdk-v5==1.9.46"]
# ///

import argparse
from dataclasses import dataclass, field, replace
from datetime import datetime, timezone
import fcntl
import fnmatch
from functools import cached_property
import getpass
import hashlib
import io
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import ssl
import subprocess
import sys
import tempfile
from uuid import uuid4
import zipfile


IOS_ROOT = Path(__file__).resolve().parent.parent
BUILD_ROOT = IOS_ROOT.parent / '.local/ios/Device'
CONFIG_FILE = Path.home() / '.config/yearly/ios-signing.json'
PROFILE_DIRS = (
    Path('Library/Developer/Xcode/UserData/Provisioning Profiles'),
    Path('Library/MobileDevice/Provisioning Profiles'),
)
TARGETS = {'Yearly': '', 'YearlyShare': '.share', 'YearlyAction': '.action'}
SHA1 = r'[0-9A-F]{40}'
SECURITY = '/usr/bin/security'
CODESIGN = '/usr/bin/codesign'


class SigningError(Exception):
    pass


@dataclass(frozen=True)
class Settings:
    team: str
    bundle: str
    devices: frozenset[str]
    certificate: str
    cos_prefix: str
    cos_region: str
    cos_secret_id: str = field(repr=False)
    cos_secret_key: str = field(repr=False)

    @classmethod
    def load(cls, destination):
        config = json.loads(CONFIG_FILE.read_text()) if CONFIG_FILE.is_file() else {}
        if not isinstance(config, dict) or not all(isinstance(value, str) for value in config.values()):
            raise SigningError(f'{CONFIG_FILE} 应包含字符串形式的签名设置。')

        def setting(name, default=''):
            return os.environ.get(name, config.get(name, default)).strip()

        team = setting('YEARLY_TEAM_ID')
        bundle = setting('YEARLY_BUNDLE_ID', 'family.yearly.app')
        devices = frozenset(setting('YEARLY_SIGNING_DEVICES', destination or '').upper().replace(',', ' ').split())
        certificate = setting('YEARLY_SIGNING_SHA1').upper()
        cos_prefix = setting('YEARLY_SIGNING_COS_PREFIX').rstrip('/')
        cos_region = setting('COS_REGION')
        cos_secret_id = setting('COS_SECRET_ID')
        cos_secret_key = setting('COS_SECRET_KEY')
        if not re.fullmatch(r'[A-Z0-9]+', team) or not re.fullmatch(r'[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+', bundle):
            raise SigningError('请配置 YEARLY_TEAM_ID 和有效的 YEARLY_BUNDLE_ID。')
        if certificate and not re.fullmatch(SHA1, certificate):
            raise SigningError('YEARLY_SIGNING_SHA1 必须是开发证书的 40 位 SHA-1 指纹。')
        if not devices or (destination and destination.upper() not in devices):
            raise SigningError('请在 YEARLY_SIGNING_DEVICES 中配置全部目标 iPhone 的硬件 UDID。')
        if cos_prefix and (not re.fullmatch(r'cos://[a-z0-9-]+-[0-9]+(?:/[A-Za-z0-9_-]+)+', cos_prefix)
                           or not certificate or not setting('YEARLY_SIGNING_DEVICES')):
            raise SigningError('COS 签名需要私有 cos://bucket-appid/prefix、固定的 YEARLY_SIGNING_SHA1 和完整设备列表。')
        if cos_prefix and not (cos_region and cos_secret_id and cos_secret_key):
            raise SigningError('请配置 COS_REGION、COS_SECRET_ID 和 COS_SECRET_KEY。')
        return cls(team, bundle, devices, certificate, cos_prefix, cos_region, cos_secret_id, cos_secret_key)

    @cached_property
    def cos_client(self):
        from qcloud_cos import CosConfig, CosS3Client

        return CosS3Client(CosConfig(
            Region=self.cos_region, SecretId=self.cos_secret_id, SecretKey=self.cos_secret_key, Scheme='https',
        ))


@dataclass(frozen=True)
class Profile:
    data: bytes
    uuid: str
    expires: datetime
    certificates: dict[str, bytes]
    entitlements: dict


def read_profile(data, settings, now):
    decoded = subprocess.run([SECURITY, 'cms', '-D'], input=data, capture_output=True, check=True)
    payload = plistlib.loads(decoded.stdout)
    entitlements = payload['Entitlements']
    identifier = entitlements['application-identifier']
    target = next((name for name, suffix in TARGETS.items()
                   if identifier == f'{settings.team}.{settings.bundle}{suffix}'), None)
    expires = payload['ExpirationDate'].replace(tzinfo=timezone.utc)
    devices = {device.upper() for device in payload.get('ProvisionedDevices', [])}
    if (not target or settings.team not in payload['TeamIdentifier']
            or entitlements.get('com.apple.developer.team-identifier') != settings.team
            or entitlements.get('get-task-allow') is not True or expires <= now
            or not settings.devices <= devices):
        raise SigningError('描述文件的应用、Team、开发权限、有效期或设备覆盖不匹配。')
    certificates = {hashlib.sha1(cert).hexdigest().upper(): cert for cert in payload['DeveloperCertificates']}
    return target, Profile(data, payload['UUID'], expires, certificates, entitlements)


def installed_identities(settings):
    output = subprocess.check_output([SECURITY, 'find-identity', '-v', '-p', 'codesigning'], text=True)
    identities = set(re.findall(rf'^\s*\d+\) ({SHA1}) "Apple Development: [^"]+"\s*$', output, re.MULTILINE))
    if settings.certificate:
        identities.intersection_update({settings.certificate})
    if not identities:
        raise SigningError('钥匙串缺少指定的有效 Apple Development 证书与私钥，或证书已被吊销。请导入共用的 .p12。')
    return identities


def select_profiles(settings, identities, sources):
    now = datetime.now(timezone.utc)
    candidates = {identity: {} for identity in identities}
    for data in sources:
        try:
            target, profile = read_profile(data, settings, now)
        except (SigningError, KeyError, ValueError, plistlib.InvalidFileException, subprocess.CalledProcessError):
            continue
        for identity in identities & profile.certificates.keys():
            previous = candidates[identity].get(target)
            if previous is None or (profile.expires, profile.uuid) > (previous.expires, previous.uuid):
                candidates[identity][target] = profile

    complete = [identity for identity, profiles in candidates.items() if profiles.keys() == TARGETS.keys()]
    if not complete:
        raise SigningError('找不到同一有效证书下覆盖全部目标 iPhone 的三个描述文件，请在签名 Mac 检查或续签。')
    fingerprint = max(complete, key=lambda identity: (min(p.expires for p in candidates[identity].values()), identity))
    return fingerprint, candidates[fingerprint]


def local_profiles():
    for folder in PROFILE_DIRS:
        for path in (Path.home() / folder).glob('*.mobileprovision'):
            yield path.read_bytes()


def cos_object(settings, name):
    if not settings.cos_prefix:
        raise SigningError('请先配置 YEARLY_SIGNING_COS_PREFIX。')
    return f'{settings.cos_prefix}/{settings.team}/{settings.bundle}/{settings.certificate}/{name}'


def cos_request(settings, action, **params):
    from qcloud_cos.cos_exception import CosClientError, CosServiceError

    try:
        return getattr(settings.cos_client, action)(**params)
    except CosServiceError as error:
        raise SigningError(f'腾讯云 COS {action} 失败（HTTP {error.get_status_code()}）。') from None
    except CosClientError:
        raise SigningError(f'腾讯云 COS {action} 失败，请检查签名配置和网络。') from None


def cos_read(settings, name):
    bucket, key = cos_object(settings, name).removeprefix('cos://').split('/', 1)
    response = cos_request(settings, 'get_object', Bucket=bucket, Key=key)
    with response['Body'].get_raw_stream() as stream:
        return stream.read()


def cos_publish(settings, name, path, *, immutable=False):
    bucket, key = cos_object(settings, name).removeprefix('cos://').split('/', 1)
    protection = {'ForbidOverwrite': 'true'} if immutable else {}
    cos_request(settings, 'put_object', Bucket=bucket, Key=key, Body=path.read_bytes(),
                EnableMD5=True, StorageClass='STANDARD', ACL='private',
                ServerSideEncryption='AES256', **protection)


def shared_profiles(settings):
    with zipfile.ZipFile(io.BytesIO(cos_read(settings, 'profiles.zip'))) as archive:
        names = {f'{target}.mobileprovision' for target in TARGETS}
        entries = archive.infolist()
        if len(entries) != len(names) or {entry.filename for entry in entries} != names:
            raise SigningError('COS 描述文件包必须包含主 App、分享扩展和操作扩展各一个描述文件。')
        if any(entry.file_size > 1024 * 1024 for entry in entries):
            raise SigningError('COS 描述文件包大小超出预期。')
        return [archive.read(entry) for entry in entries]


def validate_certificate(certificate, work):
    path = work / 'development.cer'
    path.write_bytes(certificate)
    try:
        subprocess.run([SECURITY, 'verify-cert', '-q', '-p', 'codeSign', '-R', 'ocsp', '-R', 'require', '-c', str(path)],
                       check=True, timeout=30)
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
        raise SigningError('Apple 开发证书未通过有效期及在线吊销检查。') from error


def validate_p12(path, fingerprint):
    if not sys.stdin.isatty():
        raise SigningError('请在终端中运行，以便安全输入 .p12 密码。')
    password = getpass.getpass('输入导出 .p12 时使用的随机密码（至少 24 个字符）: ')
    if len(password) < 24:
        raise SigningError('请用至少 24 个字符的随机密码重新导出 .p12。')
    result = subprocess.run(['/usr/bin/openssl', 'pkcs12', '-in', str(path), '-info', '-clcerts', '-nokeys',
                             '-passin', 'stdin'], input=password + '\n', capture_output=True, text=True)
    certificates = re.findall(r'-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----', result.stdout, re.DOTALL)
    if (result.returncode or len(certificates) != 1
            or hashlib.sha1(ssl.PEM_cert_to_DER_cert(certificates[0])).hexdigest().upper() != fingerprint
            or len(re.findall(r'^shrouded keybag[\s:]', result.stderr, re.IGNORECASE | re.MULTILINE)) != 1
            or re.search(r'^key bag\b', result.stderr, re.IGNORECASE | re.MULTILINE)):
        raise SigningError('.p12 必须包含指定的开发证书及其单个受密码保护的私钥。')


def write_profiles_zip(path, profiles, build=None):
    with zipfile.ZipFile(path, 'w') as archive:
        for target, profile in profiles.items():
            archive.writestr(f'{target}.mobileprovision', profile.data)
        if build is not None:
            archive.writestr('build.json', json.dumps(build, indent=2) + '\n')


def publish(settings, profiles, p12, work):
    if p12:
        key = work / 'identity.p12'
        key.write_bytes(p12.read_bytes())
        validate_p12(key, settings.certificate)
        try:
            cos_publish(settings, 'identity.p12', key, immutable=True)
        except SigningError:
            # A prior attempt may already have uploaded this key before the profile upload failed.
            if cos_read(settings, 'identity.p12') != key.read_bytes():
                raise
    path = work / 'profiles.zip'
    write_profiles_zip(path, profiles)
    cos_publish(settings, 'profiles.zip', path)
    print(f'已发布描述文件：{cos_object(settings, "profiles.zip")}', flush=True)


def signing_entitlements(target, profile, settings):
    entitlements = plistlib.loads((IOS_ROOT / target / f'{target}.entitlements').read_bytes())
    groups = [group.replace('$(AppIdentifierPrefix)', f'{settings.team}.')
              .replace('$(YEARLY_APP_BUNDLE_ID)', settings.bundle)
              for group in entitlements.get('keychain-access-groups', [])]
    allowed_groups = profile.entitlements.get('keychain-access-groups', [])
    if any(not any(fnmatch.fnmatchcase(group, allowed) for allowed in allowed_groups) for group in groups):
        raise SigningError(f'{target} 的描述文件未授权现有登录钥匙串。')
    if groups:
        entitlements['keychain-access-groups'] = groups
    for key in ('application-identifier', 'com.apple.developer.team-identifier', 'get-task-allow'):
        entitlements[key] = profile.entitlements[key]
    return entitlements


def build_device(destination, settings, profiles, fingerprint, work):
    entitlements = {target: signing_entitlements(target, profiles[target], settings) for target in TARGETS}
    configuration = os.environ.get('YEARLY_DEVICE_CONFIGURATION', 'Debug')
    if configuration not in ('Debug', 'Release'):
        raise SigningError('YEARLY_DEVICE_CONFIGURATION 仅支持 Debug 或 Release。')
    git = ['git', '-C', str(IOS_ROOT.parent)]
    commit = subprocess.check_output([*git, 'rev-parse', 'HEAD'], text=True).strip()
    dirty = bool(subprocess.check_output([*git, 'status', '--porcelain'], text=True).strip())
    BUILD_ROOT.mkdir(parents=True, exist_ok=True)
    command = ['xcodebuild', '-project', str(IOS_ROOT / 'Yearly.xcodeproj'), '-scheme', 'Yearly',
               '-configuration', configuration, '-destination', f'id={destination}',
               '-derivedDataPath', str(BUILD_ROOT),
               f'DEVELOPMENT_TEAM={settings.team}', f'YEARLY_APP_BUNDLE_ID={settings.bundle}',
               'CODE_SIGNING_ALLOWED=NO']
    build_number = os.environ.get('YEARLY_BUILD_NUMBER')
    if build_number:
        command.append(f'CURRENT_PROJECT_VERSION={build_number}')
    products = Path(tempfile.mkdtemp(dir=BUILD_ROOT, prefix=f'{configuration}-'))
    app = products / 'Yearly.app'
    try:
        # Keep Xcode's incremental output unsigned. Each invocation signs its own copy.
        with (BUILD_ROOT / '.build.lock').open('a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            subprocess.run([*command, 'build'], check=True)
            unsigned_app = BUILD_ROOT / 'Build' / 'Products' / f'{configuration}-iphoneos' / 'Yearly.app'
            shutil.copytree(unsigned_app, app, symlinks=True)
        # Sign the extensions before the enclosing app seals them.
        for target in ('YearlyShare', 'YearlyAction', 'Yearly'):
            bundle = app if target == 'Yearly' else app / 'PlugIns' / f'{target}.appex'
            (bundle / 'embedded.mobileprovision').write_bytes(profiles[target].data)
            path = work / f'{target}.entitlements'
            path.write_bytes(plistlib.dumps(entitlements[target]))
            subprocess.run([CODESIGN, '--force', '--sign', fingerprint, '--timestamp=none', '--generate-entitlement-der',
                            '--entitlements', str(path), str(bundle)], check=True)
        subprocess.run([CODESIGN, '--verify', '--deep', '--strict', str(app)], check=True)
        info = plistlib.loads((app / 'Info.plist').read_bytes())
        now = datetime.now(timezone.utc)
        build = {
            'created_at': now.isoformat(timespec='seconds'),
            'git_commit': commit,
            'working_tree_dirty': dirty,
            'configuration': configuration,
            'bundle_id': info['CFBundleIdentifier'],
            'version': info['CFBundleShortVersionString'],
            'build_number': info['CFBundleVersion'],
            'destination': destination,
            'certificate_sha1': fingerprint,
            'identity': cos_object(settings, 'identity.p12'),
            'profiles': {
                target: {'uuid': profile.uuid, 'expires_at': profile.expires.isoformat()}
                for target, profile in profiles.items()
            },
        }
        path = work / 'build-signing.zip'
        write_profiles_zip(path, profiles, build)
        name = f'builds/{now:%Y%m%dT%H%M%SZ}-{uuid4().hex}.zip'
        cos_publish(settings, name, path, immutable=True)
    except BaseException:
        shutil.rmtree(products, ignore_errors=True)
        raise
    print(f'签名记录已上传：{cos_object(settings, name)}', flush=True)
    print(f'Built: {app}', flush=True)


def main():
    parser = argparse.ArgumentParser(description='Yearly iOS 真机签名')
    commands = parser.add_subparsers(dest='command', required=True)
    commands.add_parser('device').add_argument('destination')
    commands.add_parser('check')
    commands.add_parser('publish').add_argument('p12', nargs='?', type=Path)
    commands.add_parser('fetch-key').add_argument('destination', type=Path)
    args = parser.parse_args()
    try:
        destination = args.destination if args.command == 'device' else os.environ.get('YEARLY_DEVICE_ID')
        settings = Settings.load(destination)
        if destination and args.command in ('device', 'check'):
            settings = replace(settings, devices=frozenset({destination.upper()}))
        if args.command == 'fetch-key':
            data = cos_read(settings, 'identity.p12')
            with tempfile.NamedTemporaryFile(dir=args.destination.parent) as file:
                file.write(data)
                file.flush()
                os.link(file.name, args.destination)
            print(f'已下载 .p12：{args.destination}', flush=True)
            return 0
        if args.command in ('device', 'publish'):
            cos_object(settings, 'profiles.zip')
        identities = installed_identities(settings)
        sources = shared_profiles(settings) if settings.cos_prefix and args.command != 'publish' else local_profiles()
        fingerprint, profiles = select_profiles(settings, identities, sources)
        with tempfile.TemporaryDirectory(prefix='yearly-signing-') as temp:
            work = Path(temp)
            validate_certificate(profiles['Yearly'].certificates[fingerprint], work)
            print(f'Apple Development: {fingerprint}', flush=True)
            for target, profile in profiles.items():
                print(f'{target}: {profile.uuid} · {profile.expires.astimezone().isoformat(timespec="seconds")}', flush=True)
            if args.command == 'publish':
                publish(settings, profiles, args.p12, work)
            elif args.command == 'device':
                build_device(args.destination, settings, profiles, fingerprint, work)
    except subprocess.CalledProcessError as error:
        print(f'签名操作失败：{error.cmd[0]} ({error.returncode})', file=sys.stderr)
        return error.returncode
    except (SigningError, OSError, ValueError, zipfile.BadZipFile) as error:
        print(f'签名操作失败：{error}', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
