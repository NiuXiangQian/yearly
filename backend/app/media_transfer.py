import re
import secrets
import time
from contextlib import closing
from urllib.parse import quote, urlencode

from fastapi import HTTPException, Response
from fastapi.responses import StreamingResponse

from .config import settings
from .security import digest

CACHED_PREVIEW_PATH = "/api/cached-preview"
ORIGINAL_FILE_PATH = "/api/original-files"
DISK_RESERVE = 512 * 1024**2
CHUNK = 256 * 1024


def transfer_url(path, duration, **params):
    cfg = settings()
    query = urlencode(
        sorted({**params, "expires": int(time.time()) + duration}.items())
    )
    signature = digest(f"media-transfer:{path}?{query}")
    return f"{cfg.allowed_origin.rstrip('/')}{cfg.app_base_path}{path}?{query}&signature={signature}"


def cached_preview_url(key, mime, expires):
    return transfer_url(CACHED_PREVIEW_PATH, expires, key=key, mime=mime)


def verify_transfer(path, expires, signature, **params):
    query = urlencode(sorted({**params, "expires": expires}.items()))
    if expires <= time.time() or not secrets.compare_digest(
        signature, digest(f"media-transfer:{path}?{query}")
    ):
        raise HTTPException(403, "传输链接无效或已过期")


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


def original_response(storage, file, *, download, byte_range, head):
    total = file.file_size
    headers = {"Accept-Ranges": "bytes", "X-Accel-Buffering": "no"}
    if download:
        headers["Content-Disposition"] = "attachment; filename*=UTF-8''" + quote(file.original_filename, safe="")
    status = 200
    start, end = 0, total
    upstream_range = None
    if byte_range:
        span = parse_range(byte_range, total)
        if span is None:
            return Response(status_code=416, headers={**headers, "Content-Range": f"bytes */{total}"})
        start, end = span
        upstream_range = f"bytes={start}-{end - 1}"
        headers["Content-Range"] = f"bytes {start}-{end - 1}/{total}"
        status = 206
    length = end - start
    headers["Content-Length"] = str(length)
    if head:
        return Response(status_code=status, headers=headers, media_type=file.mime_type)
    upstream_length, stream = storage.open_object(file.oss_object_key, byte_range=upstream_range)
    if upstream_length != length:
        stream.close()
        raise HTTPException(502, "原件内容长度与记录不符")

    def chunks():
        with closing(stream):
            while chunk := stream.read(CHUNK):
                yield chunk

    return StreamingResponse(chunks(), status_code=status, headers=headers, media_type=file.mime_type)


def clean_transfer_directory():
    cutoff = time.time() - 86400
    for path in (settings().media_transfer_directory / "previews").glob("*.partial"):
        try:
            if path.stat().st_mtime < cutoff:
                path.unlink(missing_ok=True)
        except FileNotFoundError:
            pass
