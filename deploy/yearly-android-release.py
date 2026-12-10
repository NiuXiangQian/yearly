#!/usr/bin/env python3
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import sys
import tempfile


RELEASE_ROOT = Path("/var/www/yearly-android")


def publish(root, version_code, version_name, expected_digest, source):
    releases = root / "releases"
    current = root / "current"
    release_id = f"{version_code}-{version_name}-{expected_digest}"

    with tempfile.TemporaryDirectory(prefix=".incoming-", dir=str(root)) as directory:
        staging = Path(directory)
        release = staging / "release"
        release.mkdir()
        release.chmod(0o755)
        package = release / "latest.apk"
        digest = hashlib.sha256()
        with package.open("wb") as output:
            for block in iter(lambda: source.read(1024 * 1024), b""):
                digest.update(block)
                output.write(block)
            output.flush()
            os.fsync(output.fileno())
        if digest.hexdigest() != expected_digest:
            raise ValueError("APK checksum does not match the upload.")
        package.chmod(0o644)

        manifest = release / "latest.json"
        with manifest.open("w", encoding="utf-8") as output:
            json.dump({
                "versionCode": version_code,
                "versionName": version_name,
                "sha256": expected_digest,
            }, output)
            output.write("\n")
            output.flush()
            os.fsync(output.fileno())
        manifest.chmod(0o644)

        with (root / ".publish.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            releases.mkdir(exist_ok=True)
            saved = releases / release_id
            if not saved.exists():
                os.replace(str(release), str(saved))

            destination = Path("releases") / release_id
            if current.is_symlink():
                active_release = Path(os.readlink(str(current)))
                if active_release == destination:
                    print(f"{version_name} ({version_code}) is already published.")
                    return
                active_code = int(active_release.name.split("-", 1)[0])
                if version_code <= active_code:
                    print(f"Archived {release_id}; the current version code stays at {active_code}.")
                    return

            pointer = staging / "current"
            pointer.symlink_to(destination)
            os.replace(str(pointer), str(current))
    print(f"Published {version_name} ({version_code}), SHA-256 {expected_digest}.")


if __name__ == "__main__":
    if len(sys.argv) != 4:
        sys.exit("Usage: yearly-android-release VERSION_CODE VERSION_NAME SHA256")
    code, name, sha256 = sys.argv[1:]
    if not (re.fullmatch(r"[1-9][0-9]{0,9}", code)
            and int(code) <= 2147483647
            and re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}", name)
            and re.fullmatch(r"[0-9a-f]{64}", sha256)):
        sys.exit("Invalid APK version or SHA-256.")
    try:
        publish(RELEASE_ROOT, int(code), name, sha256, sys.stdin.buffer)
    except (OSError, ValueError) as error:
        sys.exit(f"Android release failed: {error}")
