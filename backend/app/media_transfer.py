import hashlib
import logging
import secrets
import shutil
import time
from urllib.parse import urlencode

from anyio import from_thread
from fastapi import HTTPException

from .config import settings
from .security import digest

log = logging.getLogger(__name__)
CACHED_PREVIEW_PATH = "/api/cached-preview"
DISK_RESERVE = 512 * 1024**2


def transfer_url(path, duration, **params):
    cfg = settings()
    query = urlencode(
        sorted({**params, "expires": int(time.time()) + duration}.items())
    )
    signature = digest(f"media-transfer:{path}?{query}")
    return f"{cfg.allowed_origin.rstrip('/')}{cfg.app_base_path}{path}?{query}&signature={signature}"


def cached_preview_url(key, process, mime, expires):
    return transfer_url(CACHED_PREVIEW_PATH, expires, key=key, process=process, mime=mime)


def verify_transfer(path, expires, signature, **params):
    query = urlencode(sorted({**params, "expires": expires}.items()))
    if expires <= time.time() or not secrets.compare_digest(
        signature, digest(f"media-transfer:{path}?{query}")
    ):
        raise HTTPException(403, "传输链接无效或已过期")


class UploadPartStream:
    """Let the blocking OSS client pull a known-length body from the ASGI request."""

    def __init__(self, chunks, length, video_copy=None):
        self.chunks = chunks
        self.len = length  # The OSS SDK uses this to send Content-Length and calculate CRC.
        self.video_copy = video_copy
        self.remaining = length
        self.buffer = bytearray()

    def read(self, size=-1):
        count = self.remaining if size is None or size < 0 else min(size, self.remaining)
        while len(self.buffer) < count:
            chunk = from_thread.run(anext, self.chunks)
            available = len(self.buffer) + len(chunk)
            if not chunk or available > self.remaining:
                raise HTTPException(422, "分片大小不正确")
            # A chunked request must end before its final bytes can be committed to OSS.
            if available == self.remaining and from_thread.run(anext, self.chunks):
                raise HTTPException(422, "分片大小不正确")
            self.buffer.extend(chunk)
        data = bytes(self.buffer[:count])
        del self.buffer[:count]
        self.remaining -= count
        if self.video_copy is not None:
            self.video_copy.write(data)
        return data


def upload_directory(file):
    name = hashlib.sha256(
        f"{file.oss_bucket}/{file.oss_object_key}".encode()
    ).hexdigest()
    return settings().media_transfer_directory / "uploads" / name


def discard_upload(file):
    directory = upload_directory(file)
    try:
        shutil.rmtree(directory)
    except FileNotFoundError:
        pass
    except OSError as error:
        log.warning("Could not remove staged video: %s", type(error).__name__)


def restore_staged_video(file, destination):
    parts = sorted(
        upload_directory(file).glob("*.part"), key=lambda path: int(path.stem)
    )
    try:
        if sum(part.stat().st_size for part in parts) != file.file_size:
            return False
        with destination.open("wb") as output:
            for part in parts:
                with part.open("rb") as source:
                    shutil.copyfileobj(source, output, length=1024 * 1024)
    except FileNotFoundError:
        return False
    return True


def clean_transfer_directory():
    root = settings().media_transfer_directory
    for name, pattern, days in (
        ("uploads", "*", 7),
        ("previews", "*.partial", 1),
        ("incoming", "*", 1),
    ):
        cutoff = time.time() - days * 86400
        for path in (root / name).glob(pattern):
            try:
                if path.stat().st_mtime < cutoff:
                    if path.is_dir():
                        shutil.rmtree(path)
                    else:
                        path.unlink()
            except FileNotFoundError:
                pass
