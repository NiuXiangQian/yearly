#!/usr/bin/env python3
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import struct
import sys
import tempfile
import zipfile


RELEASE_ROOT = Path("/var/www/yearly-android")
COPY_BUFFER = 1024 * 1024


def entry_offset(apk, entry):
    apk.seek(entry.header_offset)
    signature, name_size, extra_size = struct.unpack("<4s22xHH", apk.read(30))
    if signature != b"PK\x03\x04":
        raise ValueError("Invalid APK entry header.")
    return entry.header_offset + 30 + name_size + extra_size


def equal_range(old, new, old_offset, new_offset, size):
    old.seek(old_offset)
    new.seek(new_offset)
    while size:
        count = min(COPY_BUFFER, size)
        block = new.read(count)
        if len(block) != count or old.read(count) != block:
            return False
        size -= count
    return True


def write_literal(target, patch, offset, size):
    if size == 0:
        return
    patch.write(struct.pack(">cI", b"L", size))
    target.seek(offset)
    while size:
        count = min(COPY_BUFFER, size)
        block = target.read(count)
        if len(block) != count:
            raise ValueError("APK changed while generating the patch.")
        patch.write(block)
        size -= count


def write_patch(base, target, patch_path):
    target_size = target.stat().st_size
    with zipfile.ZipFile(base) as before, zipfile.ZipFile(target) as after, \
            base.open("rb") as old, target.open("rb") as new, patch_path.open("wb") as patch:
        entries = {item.filename: item for item in before.infolist()}
        patch.write(b"YAP1")
        cursor = 0
        for entry in sorted(after.infolist(), key=lambda item: item.header_offset):
            previous = entries.get(entry.filename)
            size = entry.compress_size
            if not previous or not size or previous.compress_size != size or previous.CRC != entry.CRC:
                continue
            old_offset = entry_offset(old, previous)
            new_offset = entry_offset(new, entry)
            if not equal_range(old, new, old_offset, new_offset, size):
                continue
            write_literal(new, patch, cursor, new_offset - cursor)
            patch.write(struct.pack(">cII", b"C", old_offset, size))
            cursor = new_offset + size
        write_literal(new, patch, cursor, target_size - cursor)


def create_patches(releases, version_code, package):
    candidates = []
    for entry in releases.iterdir():
        match = re.fullmatch(r"([1-9][0-9]{0,9})-[A-Za-z0-9._-]+-([0-9a-f]{64})", entry.name)
        if match and int(match[1]) < version_code and (entry / "latest.apk").is_file():
            candidates.append((int(match[1]), match[2], entry / "latest.apk"))

    patches = {}
    for _, base_digest, base in sorted(candidates, reverse=True)[:3]:
        patch = package.parent / f"{base_digest}.patch"
        try:
            write_patch(base, package, patch)
            size = patch.stat().st_size
            if size < package.stat().st_size:
                digest = hashlib.sha256()
                with patch.open("rb") as source:
                    for block in iter(lambda: source.read(COPY_BUFFER), b""):
                        digest.update(block)
                patch.chmod(0o644)
                patches[base_digest] = {"size": size, "sha256": digest.hexdigest()}
                continue
        except (OSError, ValueError, zipfile.BadZipFile, struct.error) as error:
            print(f"Skipped patch from {base.name} ({base_digest}): {error}", file=sys.stderr)
        if patch.exists():
            patch.unlink()
    return patches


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
            for block in iter(lambda: source.read(COPY_BUFFER), b""):
                digest.update(block)
                output.write(block)
            output.flush()
            os.fsync(output.fileno())
        if digest.hexdigest() != expected_digest:
            raise ValueError("APK checksum does not match the upload.")
        package.chmod(0o644)

        with (root / ".publish.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            releases.mkdir(exist_ok=True)
            saved = releases / release_id
            if not saved.exists():
                manifest = release / "latest.json"
                patches = create_patches(releases, version_code, package)
                with manifest.open("w", encoding="utf-8") as output:
                    json.dump({
                        "versionCode": version_code,
                        "versionName": version_name,
                        "sha256": expected_digest,
                        "size": package.stat().st_size,
                        "patches": patches,
                    }, output)
                    output.write("\n")
                    output.flush()
                    os.fsync(output.fileno())
                manifest.chmod(0o644)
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
