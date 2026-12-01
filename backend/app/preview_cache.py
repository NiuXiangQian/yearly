import hashlib
import logging
import os
import re
import shutil
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from functools import lru_cache
from pathlib import Path
from tempfile import NamedTemporaryFile
from threading import Condition

from fastapi import HTTPException, Response
from fastapi.responses import StreamingResponse

from .config import settings
from .media_transfer import DISK_RESERVE

log = logging.getLogger(__name__)
CHUNK = 256 * 1024


@dataclass
class Download:
    temporary: Path
    size: int | None = None
    available: int = 0
    done: bool = False
    failed: bool = False


class PreviewCache:
    def __init__(self, directory, max_bytes):
        self.directory = directory
        self.max_bytes = max_bytes
        self.changed = Condition()
        self.downloads = {}
        self.workers = ThreadPoolExecutor(
            max_workers=4, thread_name_prefix="oss-preview"
        )

    def _make_room(self, current, required):
        # Called with the condition held. Reserve space for other active downloads too.
        others = [
            download for download in self.downloads.values() if download is not current
        ]
        pending = sum(download.size or download.available for download in others)
        remaining = pending - sum(download.available for download in others)
        if required > self.max_bytes:
            raise OSError("Preview exceeds cache capacity")
        cached = sorted(
            [(path.stat(), path) for path in self.directory.glob("*.preview")],
            key=lambda item: item[0].st_mtime,
        )
        cached_size = sum(stat.st_size for stat, _ in cached)
        excess = max(
            cached_size + pending + required - self.max_bytes,
            DISK_RESERVE
            + remaining
            + required
            - current.available
            - shutil.disk_usage(self.directory).free,
        )
        for stat, path in cached:
            if excess <= 0:
                break
            path.unlink()
            excess -= stat.st_size
        if excess > 0:
            raise OSError("Preview cache has insufficient space")

    def _fill(self, target, download, bucket, key, process):
        try:
            upstream = bucket.get_object(
                key, params={"x-oss-process": process} if process else None
            )
            try:
                with self.changed:
                    self._make_room(download, upstream.content_length or CHUNK)
                    download.size = upstream.content_length
                    self.changed.notify_all()
                with download.temporary.open("wb", buffering=0) as output:
                    while chunk := upstream.read(CHUNK):
                        if download.size is None:
                            with self.changed:
                                self._make_room(
                                    download, download.available + len(chunk)
                                )
                        if output.write(chunk) != len(chunk):
                            raise OSError("Could not write complete preview chunk")
                        with self.changed:
                            download.available += len(chunk)
                            self.changed.notify_all()
                with self.changed:
                    if (
                        download.size is not None
                        and download.size != download.available
                    ):
                        raise OSError("Incomplete preview")
                    download.size = download.available
                    download.temporary.replace(target)
            finally:
                upstream.close()
        except Exception as error:
            log.warning("Preview cache fill failed: %s", type(error).__name__)
            with self.changed:
                download.failed = True
        finally:
            with self.changed:
                download.temporary.unlink(missing_ok=True)
                download.done = True
                self.downloads.pop(target)
                self.changed.notify_all()

    def response(self, bucket, key, process, mime, byte_range, head):
        name = hashlib.sha256(
            f"{bucket.bucket_name}\0{key}\0{process}".encode()
        ).hexdigest()
        target = self.directory / f"{name}.preview"
        with self.changed:
            if target.is_file():
                stream = target.open("rb") if not head else None
                total = target.stat().st_size
                os.utime(target)
                download = None
                cache_status = "hit"
            else:
                download = self.downloads.get(target)
                cache_status = "filling" if download else "miss"
                if download is None:
                    self.directory.mkdir(mode=0o700, parents=True, exist_ok=True)
                    with NamedTemporaryFile(
                        dir=self.directory, suffix=".partial", delete=False
                    ) as temporary:
                        download = Download(Path(temporary.name))
                    self.downloads[target] = download
                    self.workers.submit(
                        self._fill, target, download, bucket, key, process
                    )
                self.changed.wait_for(
                    lambda: download.size is not None
                    or download.done
                    or (not (byte_range or head) and download.available > 0)
                )
                if download.failed:
                    raise HTTPException(502, "预览缓存失败，请重试")
                total = download.size
                if head:
                    stream = None
                else:
                    stream = (target if target.is_file() else download.temporary).open(
                        "rb"
                    )

        headers = {
            "Accept-Ranges": "bytes",
            "X-Preview-Cache": cache_status,
            "X-Accel-Buffering": "no",
        }
        status = 200
        start, end = 0, total
        if byte_range and total is not None:
            span = parse_range(byte_range, total)
            if span is None:
                if stream:
                    stream.close()
                return Response(
                    status_code=416,
                    headers={**headers, "Content-Range": f"bytes */{total}"},
                )
            start, end = span
            status = 206
            headers["Content-Range"] = f"bytes {start}-{end - 1}/{total}"
        if end is not None:
            headers["Content-Length"] = str(end - start)
        if head:
            return Response(status_code=status, headers=headers, media_type=mime)
        return StreamingResponse(
            self._read(stream, download, start, end),
            status_code=status,
            headers=headers,
            media_type=mime,
        )

    def _read(self, stream, download, position, end):
        with stream:
            stream.seek(position)
            while end is None or position < end:
                size = CHUNK if end is None else min(CHUNK, end - position)
                if download:
                    with self.changed:
                        self.changed.wait_for(
                            lambda: download.available > position or download.done
                        )
                        if download.failed:
                            raise OSError("Preview cache read failed")
                        size = min(size, download.available - position)
                if not size or not (chunk := stream.read(size)):
                    return
                position += len(chunk)
                yield chunk


def parse_range(value, total):
    match = re.fullmatch(r"bytes=([0-9]{0,20})-([0-9]{0,20})", value)
    if not match or total <= 0:
        return None
    first, last = match.groups()
    if not first:
        return (max(0, total - int(last)), total) if last and int(last) else None
    start = int(first)
    end = min(total, int(last) + 1) if last else total
    return (start, end) if start < end else None


@lru_cache
def get_preview_cache():
    cfg = settings()
    return PreviewCache(
        cfg.media_transfer_directory / "previews", cfg.preview_cache_max_bytes
    )
