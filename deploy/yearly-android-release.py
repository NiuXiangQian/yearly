#!/usr/bin/env python3
import fcntl
import hashlib
import os
from pathlib import Path
import re
import sys
import tempfile


RELEASE_ROOT = Path("/var/www/yearly-android")


def publish(root, version_code, version_name, expected_digest, source):
    releases = root / "releases"
    latest = root / "latest.apk"
    filename = f"{version_code}-{version_name}-{expected_digest}.apk"

    with tempfile.TemporaryDirectory(prefix=".incoming-", dir=str(root)) as directory:
        staging = Path(directory)
        package = staging / "package.apk"
        digest = hashlib.sha256()
        with package.open("wb") as output:
            for block in iter(lambda: source.read(1024 * 1024), b""):
                digest.update(block)
                output.write(block)
            output.flush()
            os.fsync(output.fileno())
        if digest.hexdigest() != expected_digest:
            raise ValueError("APK checksum does not match the upload.")

        with (root / ".publish.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            releases.mkdir(exist_ok=True)
            saved = releases / filename
            if not saved.exists():
                package.chmod(0o644)
                os.replace(str(package), str(saved))
            current_code = 0
            if latest.is_symlink():
                current_file = Path(os.readlink(str(latest))).name
                current_code = int(current_file.split("-", 1)[0])
            if version_code < current_code:
                print(f"Archived {filename}; latest version code stays at {current_code}.")
                return
            pointer = staging / "latest.apk"
            pointer.symlink_to(str(Path("releases") / filename))
            os.replace(str(pointer), str(latest))
    print(f"Published {version_name} ({version_code}), SHA-256 {expected_digest}.")


if __name__ == "__main__":
    if len(sys.argv) != 4:
        sys.exit("Usage: yearly-android-release VERSION_CODE VERSION_NAME SHA256")
    code, name, sha256 = sys.argv[1:]
    if not (re.fullmatch(r"[1-9][0-9]{0,9}", code)
            and re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}", name)
            and re.fullmatch(r"[0-9a-f]{64}", sha256)):
        sys.exit("Invalid APK version or SHA-256.")
    try:
        publish(RELEASE_ROOT, int(code), name, sha256, sys.stdin.buffer)
    except (OSError, ValueError) as error:
        sys.exit(f"Android release failed: {error}")
