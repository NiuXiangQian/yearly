"""Serve the private iOS signing store as an OpenSSH forced command."""

import contextlib
import os
from pathlib import Path
import re
import shlex
import sys
import tempfile


KEY = re.compile(
    r'[A-Z0-9]+/[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+/[0-9A-F]{40}/'
    r'(?:identity\.p12|profiles\.zip|builds/[A-Za-z0-9.-]+\.zip)'
)
MAX_SIZE = 8 * 1024 * 1024


def store(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as tmp:
        staged = Path(tmp.name)
        try:
            tmp.write(data)
            tmp.flush()
            os.fsync(tmp.fileno())
            if path.name == 'profiles.zip':
                os.replace(staged, path)
            else:
                try:
                    os.link(staged, path)
                except FileExistsError:
                    if path.read_bytes() != data:
                        raise
        finally:
            with contextlib.suppress(FileNotFoundError):
                staged.unlink()


def main(root):
    os.umask(0o077)
    try:
        command, key = shlex.split(os.environ.get('SSH_ORIGINAL_COMMAND', ''))
        if command not in ('get', 'has', 'put') or not KEY.fullmatch(key):
            raise ValueError('Invalid signing-store request.')
        path = root / key
        if command == 'get':
            sys.stdout.buffer.write(path.read_bytes())
        elif command == 'has':
            if not path.is_file() or not path.stat().st_size:
                raise FileNotFoundError
        else:
            data = sys.stdin.buffer.read(MAX_SIZE + 1)
            if not data or len(data) > MAX_SIZE:
                raise ValueError('Invalid signing file size.')
            store(path, data)
    except FileNotFoundError:
        print('Signing file is missing.', file=sys.stderr)
        return 1
    except (OSError, ValueError):
        print('Signing-store request failed.', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    raise SystemExit(main(Path(sys.argv[1])))
